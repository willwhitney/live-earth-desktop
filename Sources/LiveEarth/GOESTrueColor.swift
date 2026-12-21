import Foundation
import ImageIO
import UniformTypeIdentifiers

// CIRA SLIDER supplies separate map layers and time-stamped, display-stretched
// ABI tiles. Only the three reflected-sunlight layers are used here.
struct GOESTrueColor {
  let satellite: Int
  let crop: CGRect?
  static let tileSide = 678

  enum Band: Int, CaseIterable {
    case blue = 1
    case red, vegetation
    var key: String { "band_0\(rawValue)" }
  }

  var bounds: CGRect {
    crop ?? CGRect(x: 0, y: 0, width: 5424, height: 5424)
  }

  func catalog(_ band: Band) -> URL {
    URL(
      string:
        "https://slider.cira.colostate.edu/data/json/goes-\(satellite)/full_disk/\(band.key)/latest_times.json"
    )!
  }

  private func load(_ url: URL, session: URLSession) async throws -> Data {
    let request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      throw LiveEarthError("Could not load GOES-\(satellite) imagery from CIRA at \(url.path).")
    }
    return data
  }

  private func times(_ band: Band, session: URLSession) async throws -> [Int64] {
    struct Catalog: Decodable { let timestamps_int: [Int64] }
    let data = try await load(catalog(band), session: session)
    return try JSONDecoder().decode(Catalog.self, from: data).timestamps_int
  }

  struct Scan {
    let stamp: String
    let captured: String
    let day: String

    init(red: [Int64], blue: [Int64], vegetation: [Int64]) throws {
      // Bands can finish publishing at different times. Never mix scans.
      guard let newest = Set(red).intersection(blue).intersection(vegetation).max() else {
        throw LiveEarthError("No matching GOES scan across all three daylight bands.")
      }
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(secondsFromGMT: 0)
      formatter.dateFormat = "yyyyMMddHHmmss"
      stamp = String(newest)
      guard stamp.count == 14, let date = formatter.date(from: stamp),
        formatter.string(from: date) == stamp
      else {
        throw LiveEarthError("Invalid GOES scan time.")
      }
      captured = ISO8601DateFormatter().string(from: date)
      day = captured.prefix(10).replacingOccurrences(of: "-", with: "/")
    }
  }

  func fetch(session: URLSession, previous: Validators?) async throws -> Frame? {
    async let red = times(.red, session: session)
    async let blue = times(.blue, session: session)
    async let vegetation = times(.vegetation, session: session)
    let scan = try await Scan(red: red, blue: blue, vegetation: vegetation)
    if let last = previous?.captured, last >= scan.captured { return nil }
    return try await frame(scan, session: session)
  }

  func frame(_ scan: Scan, session: URLSession) async throws -> Frame {
    let red = try await mosaic(.red, scan: scan, session: session)
    let blue = try await mosaic(.blue, scan: scan, session: session)
    let vegetation = try await mosaic(.vegetation, scan: scan, session: session)
    return Frame(
      data: Self.combine(red: red, blue: blue, vegetation: vegetation),
      validators: Validators(etag: nil, lastModified: nil, captured: scan.captured))
  }

  static func combine(red: [UInt8], blue: [UInt8], vegetation: [UInt8]) -> Data {
    // Unidata's ABI pseudo-green weights. SLIDER has already applied a
    // brightness stretch, so do not gamma-correct the individual bands again.
    var rgb = Data(count: red.count * 3)
    rgb.withUnsafeMutableBytes { buffer in
      let pixels = buffer.bindMemory(to: UInt8.self)
      for i in red.indices {
        let green = (9 * (Int(red[i]) + Int(blue[i])) + 2 * Int(vegetation[i]) + 10) / 20
        pixels[3 * i] = red[i]
        pixels[3 * i + 1] = UInt8(green)
        pixels[3 * i + 2] = blue[i]
      }
    }
    return rgb
  }

  struct Tile: Sendable {
    let url: URL
    let rect: CGRect
  }

  func tiles(_ band: Band, scan: Scan) -> [Tile] {
    // Level 3 is a 5424px globe. Regional crops use the native 0.5 km
    // red grid and the 1 km blue and near-IR grids.
    let zoom = crop == nil ? 3 : (band == .red ? 5 : 4)
    let side = Self.tileSide * (crop != nil && band != .red ? 2 : 1)
    let base =
      "https://slider.cira.colostate.edu/data/imagery/\(scan.day)/goes-\(satellite)---full_disk/\(band.key)/\(scan.stamp)"
    var tiles = [Tile]()
    for row in (Int(bounds.minY) / side)...((Int(bounds.maxY) - 1) / side) {
      for column in (Int(bounds.minX) / side)...((Int(bounds.maxX) - 1) / side) {
        let path = String(format: "/%02d/%03d_%03d.png", zoom, row, column)
        let rect = CGRect(
          x: column * side - Int(bounds.minX), y: Int(bounds.maxY) - (row + 1) * side,
          width: side, height: side)
        tiles.append(Tile(url: URL(string: base + path)!, rect: rect))
      }
    }
    return tiles
  }

  static func decode(_ data: Data) throws -> CGImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetType(source) == UTType.png.identifier as CFString,
      CGImageSourceGetStatus(source) == .statusComplete,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      properties[kCGImagePropertyPixelWidth] as? Int == tileSide,
      properties[kCGImagePropertyPixelHeight] as? Int == tileSide,
      let image = CGImageSourceCreateImageAtIndex(
        source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw LiveEarthError("Incomplete or unexpected GOES True Color tile.") }
    return image
  }

  func mosaic(_ band: Band, scan: Scan, session: URLSession) async throws -> [UInt8] {
    let width = Int(bounds.width)
    let height = Int(bounds.height)
    guard
      let canvas = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
        bitmapInfo: 0)
    else { throw LiveEarthError("Could not allocate the GOES band bitmap.") }
    canvas.interpolationQuality = .low
    var remaining = tiles(band, scan: scan).makeIterator()
    try await withThrowingTaskGroup(of: (CGRect, Data).self) { group in
      func enqueue(_ tile: Tile) {
        group.addTask { (tile.rect, try await load(tile.url, session: session)) }
      }
      for _ in 0..<6 {
        if let tile = remaining.next() { enqueue(tile) }
      }
      while let (rect, data) = try await group.next() {
        try Task.checkCancellation()
        try autoreleasepool { canvas.draw(try Self.decode(data), in: rect) }
        if let tile = remaining.next() { enqueue(tile) }
      }
    }
    guard let bytes = canvas.data else {
      throw LiveEarthError("Could not read the GOES band bitmap.")
    }
    return withExtendedLifetime(canvas) {
      Array(
        UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: width * height)
      )
    }
  }
}
