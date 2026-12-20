import AppKit
import SpaceBridge

@MainActor
protocol SpaceService {
  var managedDisplays: [Any] { get }
  func image(for space: String, displayID: UInt32) -> URL?
  func apply(_ image: URL, to space: String, displayID: UInt32) -> Bool
}

extension LESpaceClient: SpaceService {}

@MainActor
struct DesktopSpaces {
  // Keep a rendered file alive if a different Space already accepted it.
  struct PartialFailure: Error {
    let underlying: Error
  }

  // Capture the list when applying the first image, after the network request.
  let service: (any SpaceService)?

  init(service: (any SpaceService)? = LESpaceClient.connect()) {
    self.service = service
  }

  func apply(_ url: URL, to screen: NSScreen, source: Source) throws {
    let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    let displayID = number?.uint32Value
    let uuid = displayID.flatMap { CGDisplayCreateUUIDFromDisplayID($0)?.takeRetainedValue() }
    let identifier = uuid.map { CFUUIDCreateString(nil, $0) as String }
    try apply(url, displayID: displayID, identifier: identifier) {
      let workspace = NSWorkspace.shared
      if workspace.desktopImageURL(for: screen)?.standardizedFileURL != url.standardizedFileURL {
        let options: [NSWorkspace.DesktopImageOptionKey: Any] =
          source.crop != nil ? [.allowClipping: true] : [:]
        try workspace.setDesktopImageURL(url, for: screen, options: options)
      }
    }
  }

  func apply(
    _ url: URL, displayID: UInt32?, identifier: String?, fallback: () throws -> Void
  ) throws {
    guard let service, let displayID, let identifier,
      let groups = service.managedDisplays as? [[String: Any]]
    else { return try fallback() }

    // Even with separate Spaces disabled, a single display may use its UUID.
    // Match the reported group, allowing "Main" only as a shared group.
    let display = groups.first { group in
      guard let name = group["Display Identifier"] as? String else { return false }
      return name.caseInsensitiveCompare(identifier) == .orderedSame
        || (groups.count == 1 && name == "Main")
    }
    guard let spaces = display?["Spaces"] as? [[String: Any]] else { return try fallback() }

    var seen = Set<String>()
    var failed = false
    var changed = false
    for (index, space) in spaces.enumerated() {
      guard let type = space["type"] as? Int else {
        failed = true
        continue
      }
      // macOS derives wallpaper defaults from the leftmost Space, even when
      // it's a full-screen app (type 4). Other full-screen apps stay untouched.
      guard type == 0 || (index == 0 && type == 4) else { continue }
      // The first regular desktop can have an empty UUID.
      guard let id = space["uuid"] as? String else {
        failed = true
        continue
      }
      guard seen.insert(id).inserted else { continue }
      if service.image(for: id, displayID: displayID)?.standardizedFileURL
        == url.standardizedFileURL
      {
        continue
      }
      if service.apply(url, to: id, displayID: displayID) {
        changed = true
      } else {
        failed = true
      }
    }
    // A failed Space must not prevent updates to the others on this screen.
    if seen.isEmpty || failed {
      do { try fallback() } catch {
        if changed { throw PartialFailure(underlying: error) }
        throw error
      }
    }
  }
}
