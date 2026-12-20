import Foundation
import ImageIO
import Testing

@testable import LiveEarth

@Test(arguments: [Source.sentinel, .monterey])
func sentinelCommandAndSchedule(source: Source) throws {
  #expect(Source.monterey.url != Source.sentinel.url)
  #expect(Source.monterey.rawValue == "sentinel-monterey")
  for command in ["preview", "update", "install"] {
    #expect(try Command([command, "--source", source.rawValue]).source == source)
  }
  let agent = LaunchAgent(home: FileManager.default.temporaryDirectory)
  let data = try agent.configuration(source: source)
  let plist = try #require(
    PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  #expect((plist["ProgramArguments"] as? [String])?.last == source.rawValue)
  #expect((plist["ProgramArguments"] as? [String])?[1] == "update")
  #expect(plist["KeepAlive"] == nil)
  let times = try #require(plist["StartCalendarInterval"] as? [[String: Int]])
  #expect(times == [0, 6, 12, 18].map { ["Hour": $0, "Minute": 0] })
}

@Test func sentinelTileWindow() {
  #expect(SentinelRaster.Band.reflectance.width == 5120)
  #expect(SentinelRaster.Band.classification.width == 2560)
  // Tiny two-pixel tiles make both half-tile edges and every seam visible.
  var output = [UInt16](repeating: 0, count: 100)
  for row in 0..<5 {
    for column in 0..<6 {
      let tile = (0..<4).map { pixel in
        UInt16(1000 + (2 * row + pixel / 2) * 12 + column * 2 + pixel % 2)
      }
      SentinelRaster.copy(
        tile, row: row, x: column * 2 - 1, clippedTo: 0..<10, side: 2, into: &output)
    }
  }
  for i in 0..<100 {
    #expect(output[i] == UInt16(1000 + i / 10 * 12 + i % 10 + 1))
  }
}

@Test func montereyTileJoin() {
  let windows = Sentinel.Region.monterey.windows
  for band in [SentinelRaster.Band.reflectance, .classification] {
    let west = windows[0].pixels(for: band)
    let east = windows[1].pixels(for: band)
    let resolution = band == .reflectance ? 10 : 20
    #expect(499980 + west.upperBound * resolution == 600000 + east.lowerBound * resolution)
    #expect(west.count + east.count == band.width)
    #expect(windows[0].firstRow == windows[1].firstRow)

    // The first eastern block overlaps western pixels. Preserve the western side
    // and verify every column through the cropped final block in both bands.
    var output = [UInt16](repeating: .max, count: band.width * band.side)
    for column in windows[1].columns {
      let line = (0..<band.side).map { UInt16(column * band.side + $0) }
      let tile = Array(repeating: line, count: band.side).flatMap { $0 }
      SentinelRaster.copy(
        tile, row: 0, x: west.count + column * band.side - east.lowerBound,
        clippedTo: west.count..<band.width, side: band.side, into: &output)
    }
    let expected = [UInt16](repeating: .max, count: west.count) + east.map { UInt16($0) }
    #expect(output.prefix(band.width).elementsEqual(expected))
    #expect(output.suffix(band.width).elementsEqual(expected))
  }
}

@Test func montereyRequiresMatchingAcquisitions() async throws {
  func scene(_ square: String, _ day: String, _ take: String?) -> Sentinel.Scene {
    .init(
      id: "S2B_10S\(square)_202612\(day)_0_L2A",
      properties: .init(
        datetime: "2026-12-\(day)T19:04:\(square == "EF" ? "25" : "22")Z",
        datatake: take), assets: [:])
  }
  let scenes = [
    scene("EF", "14", "a"), scene("FF", "14", "b"),
    scene("EF", "12", nil), scene("FF", "12", nil),
    scene("FF", "09", "c"), scene("EF", "09", "c"),
  ]
  let selected = try await Sentinel.select(scenes, region: .monterey, after: nil) { pass in
    #expect(pass.parts.map { $0.scene.id } == [scenes[5].id, scenes[4].id])
    return true
  }
  #expect(selected?.captured == scenes[5].properties.datetime)
  let reused = try await Sentinel.select(scenes, region: .monterey, after: selected?.captured) {
    _ in
    Issue.record("Incomplete acquisitions should require no image requests")
    return true
  }
  #expect(reused == nil)
}

@Test func sentinelCoverage() {
  #expect(Sentinel.isComplete([6, 8, 9, 10], width: 2))
  #expect(!Sentinel.isComplete([6, 8, 9], width: 2))
  #expect(!Sentinel.isComplete([6, 8, 9, 0], width: 2))
  #expect(!Sentinel.isComplete([6, 8, 9, 1], width: 2))
}

@Test(arguments: [UInt8(8), 9, 10])
func acceptsFullCloudCover(classification: UInt8) {
  #expect(Sentinel.isComplete(Array(repeating: classification, count: 4), width: 2))
}

@Test func newestCompleteSceneAndReuse() async throws {
  func scene(_ day: String, tile: String = "10SEG") -> Sentinel.Scene {
    .init(
      id: "S2B_\(tile)_202612\(day)_0_L2A", properties: .init(datetime: "2026-12-\(day)T19:00:00Z"),
      assets: [:])
  }
  let scenes = [scene("01"), scene("09"), scene("14"), scene("15", tile: "10SEH")]
  var checked = [String]()
  let selected = try await Sentinel.select(scenes, region: .sanFrancisco, after: nil) { candidate in
    checked.append(candidate.parts[0].scene.id)
    return candidate.parts[0].scene.id != scenes[2].id
  }
  #expect(checked == [scenes[2].id, scenes[1].id])
  #expect(selected?.parts[0].scene.id == scenes[1].id)
  let reused = try await Sentinel.select(
    scenes, region: .sanFrancisco, after: scenes[2].properties.datetime
  ) { _ in
    Issue.record("An unchanged acquisition should require no image requests")
    return true
  }
  #expect(reused == nil)
  await #expect(throws: LiveEarthError.self) {
    try await Sentinel.select(scenes, region: .sanFrancisco, after: nil) { _ in false }
  }
}

@Test func tiffValidationAndPrediction() throws {
  for header in [
    Data(), Data([73, 73, 42, 0, 255, 255, 255, 255]), Data([73, 73, 42, 0, 8, 0, 0, 0, 0, 0]),
  ] {
    #expect(throws: LiveEarthError.self) {
      try SentinelRaster(
        header: header, band: .reflectance, window: Sentinel.Region.sanFrancisco.windows[0])
    }
  }
  // Two rows per block. Check byte carry, unsigned wraparound and row resets.
  let mask = Data([120, 156, 251, 197, 197, 202, 12, 0, 4, 23, 1, 13])
  let classes: [UInt8] = try SentinelRaster.decode(mask, side: 2)
  #expect(classes == [250, 4, 5, 8])
  let block = Data([120, 156, 251, 197, 192, 197, 192, 200, 242, 239, 63, 0, 11, 31, 3, 7])
  let samples: [UInt16] = try SentinelRaster.decode(block, side: 2)
  #expect(samples == [250, 260, 1025, 1023])
  #expect(throws: LiveEarthError.self) {
    try SentinelRaster.decode(block.dropLast(), side: 2) as [UInt16]
  }
}

@Test func sentinelCalibration() throws {
  let json = #"""
    {"id":"S2C_10SEG_20261219_0_L2A",
     "properties":{"datetime":"2026-12-19T19:04:10Z","earthsearch:boa_offset_applied":true},
     "assets":{"red":{"href":"https://example.org/B04.tif",
                       "raster:bands":[{"scale":0.0001,"offset":-0.1}]}}}
    """#
  let scene = try JSONDecoder().decode(Sentinel.Scene.self, from: Data(json.utf8))
  let red = try #require(scene.assets["red"])
  #expect(try red.bias(offsetApplied: scene.properties.offsetApplied) == 0)
  #expect(try red.bias(offsetApplied: false) == 1000)
}

@Test func sentinelOptimizedTrueColor() throws {
  // Reference RGB values from Copernicus Browser's optimized True Color script.
  let rgb = try SentinelColor.render(
    red: [0, 1, 500, 3500, 2500, 4000, 6000, 10000, 30000],
    green: [0, 5, 1100, 200, 2500, 4000, 6000, 10000, 32000],
    blue: [0, 10, 2400, 700, 2500, 4000, 6000, 10000, 65535])
  #expect(
    rgb
      == Data([
        0, 0, 0, 0, 1, 2, 75, 140, 196, 219, 0, 105,
        191, 191, 191, 215, 215, 215, 230, 230, 230, 244, 244, 244, 255, 255, 255,
      ]))
  #expect(throws: LiveEarthError.self) {
    try SentinelColor.render(red: [0], green: [], blue: [0])
  }
}

@Test func sentinelFillsDisplay() throws {
  let renderer = try Renderer(rgb: Data(repeating: 180, count: 32 * 32 * 3), width: 32)
  for (w, h) in [(128, 64), (64, 128)] {
    let data = try renderer.render(Layout(width: w, height: h, top: 8))
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == w)
    #expect(image.height == h)
    let context = try #require(
      CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    #expect((0..<(w * h)).allSatisfy { pixels[$0] > 100 })
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_EARTH_NETWORK_TESTS"] == "1"))
func liveSentinel() async throws {
  for source in [Source.sentinel, .monterey] {
    let imagery = Imagery()
    let fetched = try await imagery.fetch(source)
    let frame = try #require(fetched)
    #expect(frame.validators.captured != nil)
    let renderer = try Renderer(frame: frame, source: source, maximumSide: 1080)
    #expect(renderer.image.width == 5120)
    let next = try await imagery.fetch(source, matching: frame.validators)
    #expect(next == nil)
  }
}
