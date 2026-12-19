import Foundation
import ImageIO
import Testing

@testable import LiveEarth

@Test func sentinelCommandAndSchedule() throws {
  for command in ["preview", "update", "install"] {
    #expect(try Command([command, "--source", "sentinel"]).source == .sentinel)
  }
  let agent = LaunchAgent(home: FileManager.default.temporaryDirectory)
  let data = try agent.configuration(source: .sentinel)
  let plist = try #require(
    PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  #expect((plist["ProgramArguments"] as? [String])?.last == "sentinel")
  let times = try #require(plist["StartCalendarInterval"] as? [[String: Int]])
  #expect(times.compactMap { $0["Hour"] } == [0, 6, 12, 18])
  #expect(times.allSatisfy { $0["Minute"] == 0 })
}

@Test func localCloudMask() {
  var mask = Data(repeating: 6, count: 100)
  #expect(Sentinel.isClear(mask, width: 10))
  #expect(!Sentinel.isClear(mask, width: 8))
  mask[0] = 0
  #expect(!Sentinel.isClear(mask, width: 10))
  mask[0] = 4
  for cloud in [UInt8(3), 8, 9, 10] {
    for i in [33, 34, 35, 43, 44, 45] { mask[i] = cloud }
    // Only 6% overall but more than 20% of the central area.
    #expect(!Sentinel.isClear(mask, width: 10))
  }
  mask = Data(repeating: 5, count: 100)
  for i in 0..<20 { mask[i] = 8 }
  #expect(Sentinel.isClear(mask, width: 10))
  mask[20] = 8
  #expect(!Sentinel.isClear(mask, width: 10))
}

@Test func newestClearSceneAndReuse() async throws {
  func scene(_ day: String, tile: String = "10SEG") -> Sentinel.Scene {
    .init(
      id: "S2B_\(tile)_202612\(day)_0_L2A", properties: .init(datetime: "2026-12-\(day)T19:00:00Z"),
      assets: [:])
  }
  let scenes = [scene("01"), scene("09"), scene("14"), scene("15", tile: "10SEH")]
  var checked = [String]()
  let selected = try await Sentinel.select(scenes, after: nil) { candidate in
    checked.append(candidate.id)
    return candidate.id != scenes[2].id
  }
  #expect(checked == [scenes[2].id, scenes[1].id])
  #expect(selected?.id == scenes[1].id)
  let reused = try await Sentinel.select(scenes, after: scenes[2].properties.datetime) { _ in
    Issue.record("An unchanged acquisition should require no image requests")
    return true
  }
  #expect(reused == nil)
  await #expect(throws: LiveEarthError.self) {
    try await Sentinel.select(scenes, after: nil) { _ in false }
  }
}

@Test func tiffValidationAndPrediction() throws {
  for header in [
    Data(), Data([73, 73, 42, 0, 255, 255, 255, 255]), Data([73, 73, 42, 0, 8, 0, 0, 0, 0, 0]),
  ] {
    #expect(throws: LiveEarthError.self) { try SentinelRaster(header: header, band: .visual) }
  }
  // Two RGB rows encoded with horizontal differencing and DEFLATE.
  let block = Data([
    120, 156, 251, 197, 196, 194, 245, 159, 153, 149, 141, 157, 153, 137, 17, 0, 20, 207, 2, 37,
  ])
  let decoded = try SentinelRaster.decode(block, side: 2, channels: 3)
  #expect(decoded == [250, 2, 4, 4, 1, 7, 5, 6, 7, 8, 8, 8])
  #expect(throws: LiveEarthError.self) {
    try SentinelRaster.decode(block.dropLast(), side: 2, channels: 3)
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
  let imagery = Imagery()
  let fetched = try await imagery.fetch(.sentinel)
  let frame = try #require(fetched)
  #expect(frame.validators.captured != nil)
  let renderer = try Renderer(frame: frame, source: .sentinel, maximumSide: 1080)
  #expect(renderer.image.width == 4096)
  let next = try await imagery.fetch(.sentinel, matching: frame.validators)
  #expect(next == nil)
}
