import Foundation
import zlib

// A narrow reader for Earth Search's Sentinel-2 L2A cloud-optimized TIFFs.
// Both resolutions use the same 11x11 grid of compressed blocks.
struct SentinelRaster {
  enum Band {
    case reflectance, classification
    var side: Int { self == .reflectance ? 1024 : 512 }
    var bits: Int { self == .reflectance ? 16 : 8 }
    var width: Int { side * 5 }
  }

  struct Window {
    let square: String
    let firstRow: Int
    let pixels: Range<Int>  // Horizontal extent in native 10 m pixels.

    var columns: Range<Int> {
      let side = Band.reflectance.side
      return (pixels.lowerBound / side)..<((pixels.upperBound + side - 1) / side)
    }

    func pixels(for band: Band) -> Range<Int> {
      let scale = Band.reflectance.side / band.side
      return (pixels.lowerBound / scale)..<(pixels.upperBound / scale)
    }
  }

  let blocks: [[Range<Int>]]

  init(header: Data, band: Band, window: Window) throws {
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
    let dimension = band == .reflectance ? 10980 : 5490
    let expected = [
      256: dimension, 257: dimension, 258: band.bits, 259: 8, 262: 1,
      277: 1, 284: 1, 317: 2, 322: band.side, 323: band.side,
    ]
    for (tag, value) in expected {
      guard try values(tag) == [value] else { throw invalid }
    }
    if tags[339] != nil, try values(339) != [1] { throw invalid }
    let offsets = try values(324, count: 121)
    let sizes = try values(325, count: 121)
    blocks = try (window.firstRow..<(window.firstRow + 5)).map { row in
      let ranges = try window.columns.map { column in
        let index = 11 * row + column
        guard (1...4_194_304).contains(sizes[index]) else { throw invalid }
        return offsets[index]..<(offsets[index] + sizes[index])
      }
      guard zip(ranges, ranges.dropFirst()).allSatisfy({ $0.upperBound <= $1.lowerBound }),
        let last = ranges.last, last.upperBound - ranges[0].lowerBound <= 26_000_000
      else { throw invalid }
      return ranges
    }
  }

  static func read<Sample: FixedWidthInteger & UnsignedInteger>(
    _ inputs: [(url: URL, window: Window, bias: Sample)], band: Band, session: URLSession
  ) async throws -> [Sample] {
    guard Sample.bitWidth == band.bits,
      inputs.reduce(0, { $0 + $1.window.pixels(for: band).count }) == band.width
    else { throw LiveEarthError("Invalid Sentinel-2 band layout.") }

    func bytes(_ url: URL, _ range: Range<Int>) async throws -> Data {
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

    var output = [Sample](repeating: 0, count: band.width * band.width)
    var offset = 0
    for (url, window, bias) in inputs {
      let raster = try await SentinelRaster(
        header: bytes(url, 0..<16384), band: band, window: window)
      let pixels = window.pixels(for: band)
      let destination = offset..<(offset + pixels.count)
      for (row, blocks) in raster.blocks.enumerated() {
        let start = blocks[0].lowerBound
        let data = try await bytes(url, start..<blocks[blocks.count - 1].upperBound)
        for (column, range) in zip(window.columns, blocks) {
          let compressed = data[(range.lowerBound - start)..<(range.upperBound - start)]
          var tile: [Sample] = try decode(compressed, side: band.side)
          if bias != 0 {
            for i in tile.indices { tile[i] = max(tile[i], bias) - bias }
          }
          let x = offset + column * band.side - pixels.lowerBound
          copy(
            tile, row: row, x: x, clippedTo: destination, side: band.side, into: &output)
        }
      }
      offset = destination.upperBound
    }
    return output
  }

  static func copy<Sample>(
    _ tile: [Sample], row: Int, x: Int, clippedTo destination: Range<Int>,
    side: Int, into output: inout [Sample]
  ) {
    let visible = (x..<(x + side)).clamped(to: destination)
    for line in 0..<side {
      let start = (row * side + line) * 5 * side + visible.lowerBound
      let source = line * side + visible.lowerBound - x
      output.replaceSubrange(
        start..<(start + visible.count), with: tile[source..<(source + visible.count)])
    }
  }

  static func decode<Sample: FixedWidthInteger & UnsignedInteger>(
    _ compressed: Data, side: Int
  ) throws -> [Sample] {
    var tile = [Sample](repeating: 0, count: side * side)
    let byteCount = tile.count * MemoryLayout<Sample>.stride
    var size = uLongf(byteCount)
    let status = compressed.withUnsafeBytes { input in
      tile.withUnsafeMutableBytes { output in
        uncompress(
          output.bindMemory(to: UInt8.self).baseAddress, &size,
          input.bindMemory(to: UInt8.self).baseAddress, uLong(input.count))
      }
    }
    guard status == Z_OK, size == byteCount else {
      throw LiveEarthError("Corrupt Sentinel-2 image block.")
    }
    // TIFF predictor 2 differences whole little-endian samples, resetting each row.
    for row in 0..<side {
      let start = row * side
      tile[start] = Sample(littleEndian: tile[start])
      for i in (start + 1)..<(start + side) {
        tile[i] = Sample(littleEndian: tile[i]) &+ tile[i - 1]
      }
    }
    return tile
  }
}
