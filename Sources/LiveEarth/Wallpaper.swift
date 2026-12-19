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

  // A display may disconnect while a frame downloads. Still update the other desktops.
  @MainActor
  private func applyAll(_ urls: [URL], apply: (Int, URL) throws -> Void) throws {
    var failure: Error?
    for (index, url) in urls.enumerated() {
      do { try apply(index, url) } catch { failure = error }
    }
    if let failure { throw failure }
  }

  // Only record validators once every display has a usable wallpaper.
  @MainActor
  func update(
    source preset: Source, layouts displays: [Layout], now: Date = Date(),
    fetch: (ImageRequest) async throws -> Frame?,
    apply: (Int, URL, Source) throws -> Void
  ) async throws {
    guard !displays.isEmpty else {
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
    let stateFile = directory.appendingPathComponent("current.json")
    let previous = try? JSONDecoder().decode(State.self, from: Data(contentsOf: stateFile))
    func file(_ generation: UUID, _ layout: Layout, _ source: Source) -> URL {
      directory.appendingPathComponent(
        "\(generation.uuidString)-\(layout.key).\(source.outputExtension)")
    }
    func layouts(for source: Source) throws -> [Layout] {
      let fixed = try source.fixedLayout()
      return displays.map { fixed ?? $0 }
    }
    func cached(_ source: Source) throws -> Validators? {
      guard let previous, previous.rendererVersion == Renderer.cacheVersion,
        previous.sourceURL == source.url
      else { return nil }
      let expected = try layouts(for: source)
      guard previous.layouts == Set(expected.map(\.key)),
        expected.allSatisfy({
          fm.isReadableFile(atPath: file(previous.generation, $0, source).path)
        })
      else { return nil }
      return previous.validators
    }
    let (source, frame) = try await preset.select(now: now, cached: cached, fetch: fetch)
    let layouts = try layouts(for: source)
    guard let frame else {
      guard let previous, try cached(source) != nil else {
        throw LiveEarthError("No local wallpaper for the unchanged frame.")
      }
      try applyAll(layouts.map { file(previous.generation, $0, source) }) { index, url in
        try apply(index, url, source)
      }
      return
    }

    let side = layouts.reduce(0) { max($0, Int($1.globeRect.width)) }
    let renderer = try Renderer(frame: frame, source: source, maximumSide: side)
    let generation = UUID()
    var applied = Set<URL>()
    defer {
      for layout in Set(layouts) {
        let url = file(generation, layout, source)
        if !applied.contains(url) { try? fm.removeItem(at: url) }
      }
    }
    for layout in Set(layouts) {
      try autoreleasepool {
        try renderer.render(layout).write(to: file(generation, layout, source), options: .atomic)
      }
    }
    try applyAll(layouts.map { file(generation, $0, source) }) { index, url in
      do {
        try apply(index, url, source)
      } catch let failure as DesktopSpaces.PartialFailure {
        applied.insert(url)
        throw failure.underlying
      }
      applied.insert(url)
    }

    let state = State(
      rendererVersion: Renderer.cacheVersion, sourceURL: source.url,
      validators: frame.validators, generation: generation, layouts: Set(layouts.map(\.key)))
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
  func update(source: Source) async throws {
    let screens = NSScreen.screens
    let imagery = Imagery()
    lazy var desktops = DesktopSpaces()
    try await update(source: source, layouts: screens.map(Layout.init(screen:))) { request in
      try await request.fetch(using: imagery)
    } apply: { index, url, selected in
      try desktops.apply(url, to: screens[index], source: selected)
    }
  }
}
