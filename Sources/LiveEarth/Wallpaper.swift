import AppKit

struct Wallpaper {
  let directory: URL

  private struct State: Codable {
    let rendererVersion: Int
    let sourceURL: URL
    let validators: Validators
    let generation: UUID
    let layouts: Set<String>
  }

  private var stateFile: URL { directory.appendingPathComponent("current.json") }

  private func file(_ generation: UUID, _ key: String, _ source: Source) -> URL {
    directory.appendingPathComponent("\(generation.uuidString)-\(key).\(source.outputExtension)")
  }

  // A display may disconnect while a frame downloads. Still update the other desktops.
  @MainActor
  private func applyAll(_ urls: [URL], apply: (Int, URL) throws -> Void) throws {
    var failure: Error?
    for (index, url) in urls.enumerated() {
      do { try apply(index, url) } catch { failure = error }
    }
    if let failure { throw failure }
  }

  // Space switches must work offline, including while the next frame is downloading.
  // If a display was just connected, use the previous image until its own is ready.
  @MainActor
  func restore(source: Source, layouts: [Layout], apply: (Int, URL) throws -> Void) throws -> Bool {
    guard let state = try? JSONDecoder().decode(State.self, from: Data(contentsOf: stateFile)),
      state.sourceURL == source.url, state.rendererVersion == Renderer.cacheVersion
    else { return false }
    let fixed = try source.fixedLayout()
    var available = [String: URL]()
    for key in state.layouts where key.wholeMatch(of: /[0-9]+x[0-9]+-[0-9]+/) != nil {
      let url = file(state.generation, key, source)
      if FileManager.default.isReadableFile(atPath: url.path) { available[key] = url }
    }
    guard let fallback = available.values.first else { return false }
    let matches = layouts.map { available[(fixed ?? $0).key] }
    try applyAll(matches.map { $0 ?? fallback }, apply: apply)
    return !matches.contains(nil)
  }

  // Only record validators once every display has a usable wallpaper.
  @MainActor
  func update(
    source: Source, layouts displays: [Layout],
    fetch: (Validators?) async throws -> Frame?,
    apply: (Int, URL) throws -> Void
  ) async throws {
    func file(_ generation: UUID, _ layout: Layout) -> URL {
      self.file(generation, layout.key, source)
    }
    // A native crop is shared by every connected screen, regardless of display scale.
    let fixed = try source.fixedLayout()
    let layouts = displays.map { fixed ?? $0 }
    guard let side = layouts.map({ Int($0.globeRect.width) }).max() else {
      throw LiveEarthError("No displays available in this login session.")
    }
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    // A manual update can overlap the scheduled agent. Serialize cache writes and pruning.
    let lock = open(directory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
    guard lock >= 0 else {
      throw LiveEarthError("Cannot open the wallpaper lock in \(directory.path).")
    }
    defer { close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
      throw LiveEarthError("An update is already running.")
    }
    let previous = try? JSONDecoder().decode(State.self, from: Data(contentsOf: stateFile))
    let keys = Set(layouts.map(\.key))
    let reusable = previous.flatMap { state -> State? in
      guard state.rendererVersion == Renderer.cacheVersion,
        state.sourceURL == source.url, state.layouts == keys,
        layouts.allSatisfy({ fm.isReadableFile(atPath: file(state.generation, $0).path) })
      else { return nil }
      return state
    }

    guard let frame = try await fetch(reusable?.validators) else {
      guard let reusable else {
        throw LiveEarthError("No local wallpaper for the unchanged frame.")
      }
      try applyAll(layouts.map { file(reusable.generation, $0) }, apply: apply)
      return
    }

    let renderer = try Renderer(frame: frame, source: source, maximumSide: side)
    let generation = UUID()
    var applied = Set<URL>()
    defer {
      for layout in Set(layouts) {
        let url = file(generation, layout)
        if !applied.contains(url) { try? fm.removeItem(at: url) }
      }
    }
    for layout in Set(layouts) {
      try autoreleasepool {
        try renderer.render(layout).write(to: file(generation, layout), options: .atomic)
      }
    }
    try applyAll(layouts.map { file(generation, $0) }) { index, url in
      try apply(index, url)
      applied.insert(url)
    }

    let state = State(
      rendererVersion: Renderer.cacheVersion, sourceURL: source.url,
      validators: frame.validators, generation: generation, layouts: keys)
    try JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    // Retain the previous generation and never prune files outside our naming scheme.
    for url in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
      guard
        url.lastPathComponent.wholeMatch(of: /[A-F0-9-]{36}-[0-9]+x[0-9]+-[0-9]+\.(?:jpg|png)/)
          != nil,
        let id = UUID(uuidString: String(url.lastPathComponent.prefix(36))),
        id != generation, id != previous?.generation
      else { continue }
      try? fm.removeItem(at: url)
    }
  }

  @MainActor
  private func apply(_ url: URL, to screen: NSScreen, source: Source) throws {
    let workspace = NSWorkspace.shared
    if workspace.desktopImageURL(for: screen)?.standardizedFileURL != url.standardizedFileURL {
      let options: [NSWorkspace.DesktopImageOptionKey: Any] =
        source == .westCoast ? [.allowClipping: true] : [:]
      try workspace.setDesktopImageURL(url, for: screen, options: options)
    }
  }

  @MainActor
  func restore(source: Source) throws -> Bool {
    let screens = NSScreen.screens
    return try restore(source: source, layouts: screens.map(Layout.init(screen:))) { index, url in
      try apply(url, to: screens[index], source: source)
    }
  }

  @MainActor
  func update(source: Source) async throws {
    let screens = NSScreen.screens
    let imagery = Imagery()
    try await update(source: source, layouts: screens.map(Layout.init(screen:))) { validators in
      try await imagery.fetch(source, matching: validators)
    } apply: { index, url in
      try apply(url, to: screens[index], source: source)
    }
  }
}
