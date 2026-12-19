import Foundation
import zlib

// A narrow reader for Earth Search's Sentinel-2 L2A cloud-optimized TIFFs.
// Both resolutions use the same 11x11 tile grid. The 5K window spans six
// columns, with half a tile trimmed from each side to keep SF centered.
struct SentinelRaster {
  enum Band {
    case visual, classification
    var side: Int { self == .visual ? 1024 : 512 }
    var channels: Int { self == .visual ? 3 : 1 }
    var width: Int { side * 5 }
  }

  let band: Band
  let blocks: [[Range<Int>]]

  init(header: Data, band: Band) throws {
    let invalid = LiveEarthError("Unsupported Sentinel-2 TIFF layout.")
    // Classic little-endian TIFF. Read only the full-resolution directory.
    func integer(_ offset: Int, _ size: Int = 2) throws -> Int {
      guard offset >= 0, offset + size <= header.count else { throw invalid }
      return header[(header.startIndex + offset)..<(header.startIndex + offset + size)]
        .reversed().reduce(0) { ($0 << 8) | Int($1) }
    }
    guard header.starts(with: [73, 73, 42, 0]) else { throw invalid }
    let directory = try integer(4, 4)
    let count = try integer(directory)
    guard count <= 128 else { throw invalid }
    var tags = [Int: Int]()
    for i in 0..<count {
      let entry = directory + 2 + 12 * i
      tags[try integer(entry)] = entry
    }
    func values(_ tag: Int, count: Int = 1) throws -> [Int] {
      guard let entry = tags[tag], try integer(entry + 4, 4) == count else { throw invalid }
      let type = try integer(entry + 2)
      guard type == 3 || type == 4 else { throw invalid }
      let size = type == 3 ? 2 : 4
      let start = count * size <= 4 ? entry + 8 : try integer(entry + 8, 4)
      return try (0..<count).map { try integer(start + $0 * size, size) }
    }
    let dimension = band == .visual ? 10980 : 5490
    let expected = [
      256: dimension, 257: dimension, 259: 8, 262: band == .visual ? 2 : 1,
      277: band.channels, 284: 1, 317: 2, 322: band.side, 323: band.side,
    ]
    for (tag, value) in expected {
      guard try values(tag) == [value] else { throw invalid }
    }
    guard try values(258, count: band.channels) == Array(repeating: 8, count: band.channels)
    else { throw invalid }
    let offsets = try values(324, count: 121)
    let sizes = try values(325, count: 121)
    // Tile 10SEG starts at UTM 10N (499980, 4200000). SF is near pixel (5100, 1900).
    blocks = try (0..<5).map { row in
      let ranges = try (2..<8).map { column in
        let index = 11 * row + column
        guard (1...4_194_304).contains(sizes[index]) else { throw invalid }
        return offsets[index]..<(offsets[index] + sizes[index])
      }
      guard zip(ranges, ranges.dropFirst()).allSatisfy({ $0.upperBound <= $1.lowerBound }),
        ranges[5].upperBound - ranges[0].lowerBound <= 26_000_000
      else { throw invalid }
      return ranges
    }
    self.band = band
  }

  static func read(_ url: URL, band: Band, session: URLSession) async throws -> Data {
    func bytes(_ range: Range<Int>) async throws -> Data {
      var request = URLRequest(
        url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
      let interval = "\(range.lowerBound)-\(range.upperBound - 1)"
      request.setValue("bytes=\(interval)", forHTTPHeaderField: "Range")
      let (file, response) = try await session.download(for: request)
      defer { try? FileManager.default.removeItem(at: file) }
      guard let http = response as? HTTPURLResponse, http.statusCode == 206,
        http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(interval)/") == true,
        let data = try? Data(contentsOf: file), data.count == range.count
      else { throw LiveEarthError("Could not read the requested Sentinel-2 image region.") }
      return data
    }

    let raster = try await SentinelRaster(header: bytes(0..<16384), band: band)
    var output = Data(count: band.width * band.width * band.channels)
    for (row, blocks) in raster.blocks.enumerated() {
      let start = blocks[0].lowerBound
      let data = try await bytes(start..<blocks[5].upperBound)
      for (column, range) in blocks.enumerated() {
        let compressed = data[(range.lowerBound - start)..<(range.upperBound - start)]
        let tile = try decode(compressed, side: band.side, channels: band.channels)
        copy(
          tile, row: row, column: column, side: band.side, channels: band.channels, into: &output)
      }
    }
    return output
  }

  static func copy(
    _ tile: [UInt8], row: Int, column: Int, side: Int, channels: Int, into output: inout Data
  ) {
    let stride = side * channels
    let skip = column == 0 ? stride / 2 : 0
    let count = column == 0 || column == 5 ? stride / 2 : stride
    let x = max(0, column * stride - stride / 2)
    for line in 0..<side {
      let destination = (row * side + line) * 5 * stride + x
      let source = line * stride + skip
      output.replaceSubrange(
        destination..<(destination + count), with: tile[source..<(source + count)])
    }
  }

  static func decode(_ compressed: Data, side: Int, channels: Int) throws -> [UInt8] {
    let stride = side * channels
    var tile = [UInt8](repeating: 0, count: side * stride)
    var size = uLongf(tile.count)
    let status = compressed.withUnsafeBytes { buffer in
      uncompress(
        &tile, &size, buffer.bindMemory(to: UInt8.self).baseAddress, uLong(compressed.count))
    }
    guard status == Z_OK, size == tile.count else {
      throw LiveEarthError("Corrupt Sentinel-2 image block.")
    }
    // Undo horizontal differencing independently for each channel and scan line.
    for row in 0..<side {
      for i in (row * stride + channels)..<((row + 1) * stride) {
        tile[i] &+= tile[i - channels]
      }
    }
    return tile
  }
}
