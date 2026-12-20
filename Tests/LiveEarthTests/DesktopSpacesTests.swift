import Foundation
import Testing

@testable import LiveEarth

@MainActor
private final class TestSpaces: SpaceService {
  var managedDisplays: [Any] = []
  var images: [String: URL] = [:]
  var failures: Set<String> = []
  var writes: [String] = []
  var reads: [String] = []

  func image(for space: String, displayID: UInt32) -> URL? {
    reads.append("\(displayID):\(space)")
    return images[space]
  }

  func apply(_ image: URL, to space: String, displayID: UInt32) -> Bool {
    writes.append("\(displayID):\(space)")
    if failures.contains(space) { return false }
    images[space] = image
    return true
  }
}

@Test @MainActor func updatesRegularSpacesOnTheirOwnDisplay() throws {
  let service = TestSpaces()
  let desktops = DesktopSpaces(service: service)
  let first = URL(fileURLWithPath: "/first.jpg")
  let second = URL(fileURLWithPath: "/second.jpg")
  service.managedDisplays = [
    [
      "Display Identifier": "AAA",
      "Spaces": [
        ["type": 0, "uuid": ""], ["type": 4, "uuid": "fullscreen"],
        ["type": 0, "uuid": "other"], ["type": 0, "uuid": "other"],
      ],
    ],
    ["Display Identifier": "BBB", "Spaces": [["type": 0, "uuid": "external"]]],
  ]
  service.images[""] = first
  try desktops.apply(first, displayID: 1, identifier: "aaa") { Issue.record("Unexpected fallback") }
  try desktops.apply(second, displayID: 2, identifier: "BBB") {
    Issue.record("Unexpected fallback")
  }
  #expect(service.reads == ["1:", "1:other", "2:external"])
  #expect(service.writes == ["1:other", "2:external"])
  #expect(service.images == ["": first, "other": first, "external": second])

  // A cached frame still has to reach a Space created since the last update.
  service.managedDisplays = [
    [
      "Display Identifier": "AAA",
      "Spaces": [
        ["type": 0, "uuid": ""], ["type": 0, "uuid": "other"], ["type": 0, "uuid": "new"],
      ],
    ]
  ]
  try desktops.apply(first, displayID: 1, identifier: "AAA") { Issue.record("Unexpected fallback") }
  #expect(service.writes == ["1:other", "2:external", "1:new"])
}

@Test @MainActor func refreshesDefaultsWhenTheLeftmostSpaceIsFullScreen() throws {
  let service = TestSpaces()
  let desktops = DesktopSpaces(service: service)
  let url = URL(fileURLWithPath: "/current.png")
  service.images[""] = url
  service.images["left"] = URL(fileURLWithPath: "/stale.jpg")
  service.managedDisplays = [
    [
      "Display Identifier": "A",
      "Spaces": [
        ["type": 4, "uuid": "left"], ["type": 0, "uuid": ""],
        ["type": 4, "uuid": "otherApp"], ["type": 0, "uuid": "desktop"],
      ],
    ]
  ]
  for _ in 0..<2 {
    try desktops.apply(url, displayID: 1, identifier: "A") { Issue.record("Unexpected fallback") }
  }
  #expect(service.writes == ["1:left", "1:desktop"])
  #expect(service.images == ["left": url, "": url, "desktop": url])
  #expect(!service.reads.contains("1:otherApp"))
}

@Test @MainActor func fallsBackForUnavailableOrUnknownSpaces() throws {
  let url = URL(fileURLWithPath: "/image.jpg")
  let service = TestSpaces()
  let desktops = DesktopSpaces(service: service)
  var fallbacks = 0
  try DesktopSpaces(service: nil).apply(url, displayID: 1, identifier: "A") { fallbacks += 1 }
  let lists: [[Any]] = [
    [], ["unexpected"],
    [["Display Identifier": "B", "Spaces": [["type": 0, "uuid": "elsewhere"]]]],
    [["Display Identifier": "A", "Spaces": [["type": 0]]]],
    [["Display Identifier": "A", "Spaces": [["type": 99, "uuid": "unknown"]]]],
  ]
  for list in lists {
    service.managedDisplays = list
    try desktops.apply(url, displayID: 1, identifier: "A") { fallbacks += 1 }
  }
  #expect(fallbacks == 1 + lists.count)
  #expect(service.writes.isEmpty)
  #expect(throws: LiveEarthError.self) {
    try desktops.apply(url, displayID: nil, identifier: nil) {
      throw LiveEarthError("Disconnected")
    }
  }
}

@Test @MainActor func continuesAfterSpaceFailureAndFallsBackOnce() throws {
  let service = TestSpaces()
  service.managedDisplays = [
    [
      "Display Identifier": "A",
      "Spaces": [
        ["type": 0, "uuid": ""], ["type": 0, "uuid": "failed"], ["type": 0, "uuid": "last"],
      ],
    ]
  ]
  service.failures = ["", "failed"]
  let url = URL(fileURLWithPath: "/image.png")
  var fallbacks = 0
  try DesktopSpaces(service: service).apply(url, displayID: 1, identifier: "A") { fallbacks += 1 }
  #expect(service.writes == ["1:", "1:failed", "1:last"])
  #expect(service.images == ["last": url])
  #expect(fallbacks == 1)
}

@Test @MainActor func sharedSpacesUseEachDisplaysOwnImage() throws {
  let service = TestSpaces()
  service.managedDisplays = [
    ["Display Identifier": "Main", "Spaces": [["type": 0, "uuid": "shared"]]]
  ]
  let desktops = DesktopSpaces(service: service)
  for id: UInt32 in [1, 2] {
    try desktops.apply(
      URL(fileURLWithPath: "/screen-\(id).jpg"), displayID: id, identifier: "physical-\(id)"
    ) {
      Issue.record("Unexpected fallback")
    }
  }
  #expect(service.writes == ["1:shared", "2:shared"])
}

@Test @MainActor func partialFailurePreservesAcceptedImage() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let service = TestSpaces()
  service.managedDisplays = [
    [
      "Display Identifier": "A",
      "Spaces": [
        ["type": 0, "uuid": "ok"], ["type": 0, "uuid": "failed"],
      ],
    ]
  ]
  service.failures = ["failed"]
  let desktops = DesktopSpaces(service: service)
  let wallpaper = Wallpaper(directory: root)
  let frame = Frame(data: try jpeg(), validators: Validators(etag: "test", lastModified: nil))
  do {
    try await wallpaper.update(
      source: .east, layouts: [try Layout(width: 96, height: 64)],
      fetch: { _ in frame }
    ) { _, url, _ in
      try desktops.apply(url, displayID: 1, identifier: "A") {
        throw LiveEarthError("Disconnected")
      }
    }
    Issue.record("Expected public fallback to fail")
  } catch is LiveEarthError {}
  let accepted = try #require(service.images["ok"])
  #expect(FileManager.default.isReadableFile(atPath: accepted.path))
  #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("current.json").path))
}
