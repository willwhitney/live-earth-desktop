import Foundation
import ImageIO
import Testing

@testable import LiveEarth

@Test func trueColorPresets() throws {
  let pairs: [(Source, Source)] = [
    (.east, .trueEast), (.west, .trueWest), (.westCoast, .trueCoast),
    (.california, .trueCalifornia), (.sfBest, .sfBestTrueColor),
  ]
  for (original, daylight) in pairs {
    let name = original.rawValue + "-truecolor"
    for action in ["preview", "update", "install"] {
      let command = try Command([action, "--source", name])
      #expect(command.source == daylight)
      if action == "preview" {
        let standard = try Command([action, "--source", original.rawValue])
        #expect(command.layout == standard.layout)
        #expect(command.output == standard.output)
      }
    }
    let agent = LaunchAgent(home: FileManager.default.temporaryDirectory)
    let plist =
      try PropertyListSerialization.propertyList(
        from: agent.configuration(source: daylight), format: nil) as? [String: Any]
    #expect((plist?["ProgramArguments"] as? [String])?.last == name)
    #expect((plist?["StartCalendarInterval"] as? [[String: Int]])?.count == 6)
  }
  let keys = [Source.trueEast, .trueWest, .trueCalifornia, .trueCoast, .california].map(\.url)
  #expect(Set(keys).count == keys.count)
}

@Test @MainActor func sfBestTrueColorPreservesSentinelPriority() async throws {
  let now = try #require(Sentinel.captureDate("2026-12-21T01:00:00Z"))
  for available in [true, false] {
    var requests = [Source]()
    let result = try await Source.sfBestTrueColor.select(now: now) { request in
      requests.append(request.source)
      if request.source == .sentinel {
        #expect(request.window == now.addingTimeInterval(-86400)...now)
        if available {
          return Frame(
            data: Data(),
            validators: .init(
              etag: nil, lastModified: nil,
              captured: "2026-12-20T19:00:00Z"))
        }
      }
      return nil
    }
    #expect(requests == (available ? [.sentinel] : [.sentinel, .trueCalifornia]))
    #expect(result.source == (available ? .sentinel : .trueCalifornia))
  }
}

@Test func matchingTrueColorScans() throws {
  let time: Int64 = 20_261_221_000_022
  let earlier: Int64 = 20_261_220_235_022
  let scan = try GOESTrueColor.Scan(
    red: [time, earlier], blue: [earlier, time], vegetation: [earlier])
  #expect(scan.captured == "2026-12-20T23:50:22Z")
  #expect(scan.day == "2026/12/20")
  #expect(throws: LiveEarthError.self) {
    try GOESTrueColor.Scan(red: [time], blue: [earlier], vegetation: [time])
  }
  let invalid: Int64 = 20_260_231_000_000
  #expect(throws: LiveEarthError.self) {
    try GOESTrueColor.Scan(red: [invalid], blue: [invalid], vegetation: [invalid])
  }
}

@Test func trueColorTileCoverage() throws {
  let t: Int64 = 20_261_220_210_022
  let scan = try GOESTrueColor.Scan(red: [t], blue: [t], vegetation: [t])
  for source in [Source.trueWest, .trueEast, .trueCoast, .trueCalifornia] {
    let product = try #require(source.trueColor)
    let area = CGRect(origin: .zero, size: product.bounds.size)
    for band in GOESTrueColor.Band.allCases {
      let tiles = product.tiles(band, scan: scan)
      let first = try #require(tiles.first)
      let zoom = source.crop == nil ? "03" : (band == .red ? "05" : "04")
      let satellite = source == .trueEast ? "goes-19" : "goes-18"
      #expect(
        first.url.path.contains("/2026/12/20/\(satellite)---full_disk/\(band.key)/\(t)/\(zoom)/"))
      #expect(Set(tiles.map(\.url)).count == tiles.count)
      var pixels: CGFloat = 0
      for tile in tiles {
        let visible = tile.rect.intersection(area)
        #expect(!visible.isEmpty)
        pixels += visible.width * visible.height
      }
      #expect(pixels == area.width * area.height)
      if source == .trueCalifornia && band == .red {
        #expect(first.url.lastPathComponent == "002_015.png")
        #expect(first.rect.minX == -539)
        #expect(first.rect.maxY == 3514)
      }
    }
  }
}

@Test func trueColorSunlightOnly() throws {
  let rgb = GOESTrueColor.combine(
    red: [0, 255, 200, 40], blue: [0, 255, 40, 0],
    vegetation: [0, 255, 100, 0])
  #expect(rgb == Data([0, 0, 0, 255, 255, 255, 200, 118, 40, 40, 18, 0]))
  #expect(throws: LiveEarthError.self) { try GOESTrueColor.decode(Data()) }
  #expect(throws: LiveEarthError.self) { try GOESTrueColor.decode(jpeg()) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_EARTH_NETWORK_TESTS"] == "1"))
func liveGOESTrueColor() async throws {
  let imagery = Imagery()
  let source = Source.trueCoast
  let result = try await imagery.fetch(source)
  let frame = try #require(result)
  let capture = try #require(frame.validators.captured)
  #expect(Sentinel.captureDate(capture) != nil)
  let renderer = try Renderer(frame: frame, source: source, maximumSide: 2880)
  #expect(renderer.image.width == 6804)
  #expect(renderer.image.height == 4419)
  // Later than any catalog entry, even if a scan is published mid-test.
  let newer = Validators(etag: nil, lastModified: nil, captured: "2099-01-01T00:00:00Z")
  let reused = try await imagery.fetch(source, matching: newer)
  #expect(reused == nil)
}
