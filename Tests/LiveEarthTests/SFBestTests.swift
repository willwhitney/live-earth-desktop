import Foundation
import Testing

@testable import LiveEarth

@Test func sfBestCommands() throws {
  for action in ["preview", "update", "install"] {
    let command = try Command([action, "--source", "sf-best"])
    #expect(command.source == .sfBest)
    if action == "preview" {
      #expect(command.layout == (try Layout(width: 5120, height: 2880)))
      #expect(command.output.lastPathComponent == "live-earth-preview.png")
    }
  }
  let agent = LaunchAgent(home: FileManager.default.temporaryDirectory)
  let data = try agent.configuration(source: .sfBest)
  let plist = try #require(
    PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  #expect((plist["ProgramArguments"] as? [String])?.last == "sf-best")
  let times = try #require(plist["StartCalendarInterval"] as? [[String: Int]])
  #expect(times == stride(from: 0, to: 60, by: 10).map { ["Minute": $0] })
}

@Test func sfBestFiltersBeforeReadingCloudMasks() async throws {
  let now = try #require(Sentinel.captureDate("2026-12-15T19:00:00Z"))
  let dates = [
    "2026-12-15T19:00:01Z", "2026-12-15T18:00:00.123456Z",
    "2026-12-14T19:00:00Z", "2026-12-14T18:59:59.999Z", "bad",
  ]
  let scenes = dates.map {
    Sentinel.Scene(id: "S2B_10SEG_test", properties: .init(datetime: $0), assets: [:])
  }
  var checked = [String]()
  let pass = try await Sentinel.select(
    scenes, region: .sanFrancisco, after: nil, capturedDuring: now.addingTimeInterval(-86400)...now
  ) { pass in
    checked.append(pass.captured)
    return pass.captured != dates[1]  // The newer scene is too cloudy.
  }
  #expect(checked == [dates[1], dates[2]])
  #expect(pass?.captured == dates[2])

}

@Test @MainActor func sfBestFallbackAndCache() async throws {
  let now = try #require(Sentinel.captureDate("2026-12-15T19:00:00Z"))
  let goes = Validators(etag: "noaa", lastModified: nil)
  for outage in [true, false] {
    var requested = [Source]()
    let result = try await Source.sfBest.select(
      now: now, cached: { $0 == .california ? goes : nil }
    ) {
      request in
      requested.append(request.source)
      if request.source == .sentinel {
        #expect(request.previous == nil)
        #expect(request.window == now.addingTimeInterval(-86400)...now)
        if outage { throw LiveEarthError("Catalog unavailable") }
        return nil
      }
      #expect(request.previous?.etag == "noaa")
      #expect(request.window == nil)
      return nil
    }
    #expect(requested == [.sentinel, .california])
    #expect(result.source == .california)
    #expect(result.frame == nil)
  }
}

@Test @MainActor func sfBestExpiryUsesCaptureTime() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let wallpaper = Wallpaper(directory: root)
  let capture = "2026-12-14T19:04:11.280000Z"
  let captured = try #require(Sentinel.captureDate(capture))
  let layouts = [try Layout(width: 128, height: 80)]
  var files = [URL]()
  // Simulate a late publication. The image is already 23 hours old on first download.
  try await wallpaper.update(
    source: .sfBest, layouts: layouts, now: captured.addingTimeInterval(23 * 3600)
  ) {
    request in
    #expect(request.source == .sentinel)
    let side = SentinelRaster.Band.visual.width
    return Frame(
      data: Data(repeating: 128, count: side * side * 3),
      validators: .init(etag: nil, lastModified: nil, captured: capture))
  } apply: { _, url, source in
    #expect(source == .sentinel)
    #expect(url.pathExtension == "jpg")
    files.append(url)
  }
  try await wallpaper.update(
    source: .sfBest, layouts: layouts, now: captured.addingTimeInterval(86400)
  ) {
    request in
    #expect(request.previous?.captured == capture)
    throw LiveEarthError("Catalog unavailable")
  } apply: { _, url, source in
    #expect(source == .sentinel)
    files.append(url)
  }
  try #require(files.count == 2)
  #expect(files[0] == files[1])

  var requests = [Source]()
  do {
    try await wallpaper.update(
      source: .sfBest, layouts: layouts, now: captured.addingTimeInterval(86401)
    ) {
      request in
      requests.append(request.source)
      #expect(request.previous == nil)
      if request.source == .sentinel { return nil }
      throw LiveEarthError("NOAA unavailable")
    } apply: { _, _, _ in
      Issue.record("Both sources unavailable")
    }
    Issue.record("Expected NOAA error")
  } catch let error as LiveEarthError {
    #expect(error.description == "NOAA unavailable")
  }
  #expect(requests == [.sentinel, .california])
  #expect(FileManager.default.isReadableFile(atPath: files[0].path))
}
