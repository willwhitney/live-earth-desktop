import AppKit

struct Command {
  enum Action: String {
    case preview, update, install, uninstall, watch, help
  }

  static let usage = """
    Usage
      live-earth preview [--source SOURCE] [--size WIDTHxHEIGHT] [--output FILE]
      live-earth update [--source SOURCE]
      live-earth install [--source SOURCE]
      live-earth uninstall

    Sources: goes-east (default), goes-west, goes-west-coast, sentinel
    goes-west-coast saves a fixed 6804x4419 crop as live-earth-preview.png.
    Other sources write live-earth-preview.jpg with a long edge of at least 5120 pixels.
    An explicit pixel size gives a full frame without a menu bar inset.
    Update sets the wallpaper on visible desktops. Install covers every display and
    applies the current image as each Space becomes active. Checks run every ten minutes
    for GOES or every six hours for Sentinel-2. Uninstall leaves the last wallpaper.
    """

  let action: Action
  var source: Source = .east
  var layout: Layout?
  var output = URL(fileURLWithPath: "live-earth-preview.jpg")

  init(_ arguments: [String]) throws {
    guard let first = arguments.first, !["-h", "--help"].contains(first) else {
      action = .help
      return
    }
    guard let action = Action(rawValue: first) else { throw LiveEarthError(Self.usage) }
    self.action = action
    var options = arguments.dropFirst().makeIterator()
    var seen = Set<String>()
    while let option = options.next() {
      guard let value = options.next(), !value.isEmpty, seen.insert(option).inserted else {
        throw LiveEarthError("Missing value or repeated option \(option).\n\(Self.usage)")
      }
      switch option {
      case "--source" where [.preview, .install, .update, .watch].contains(action):
        guard let source = Source(rawValue: value) else {
          throw LiveEarthError("Choose goes-east, goes-west, goes-west-coast or sentinel.")
        }
        self.source = source
      case "--size" where action == .preview:
        let parts = value.split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) else {
          throw LiveEarthError("Expected a pixel size such as 3840x2160.")
        }
        layout = try Layout(width: width, height: height)
      case "--output" where action == .preview:
        output = URL(fileURLWithPath: value)
      default:
        throw LiveEarthError("Unexpected option \(option).\n\(Self.usage)")
      }
    }
    if action == .preview {
      if let fixed = try source.fixedLayout() {
        guard layout == nil || layout == fixed else {
          throw LiveEarthError(
            "goes-west-coast is a fixed \(fixed.width)x\(fixed.height) crop. Omit --size.")
        }
        layout = fixed
      }
      if !seen.contains("--output") {
        output = URL(fileURLWithPath: "live-earth-preview.\(source.outputExtension)")
      }
      let ext = output.pathExtension.lowercased()
      guard ext == source.outputExtension || (source.outputExtension == "jpg" && ext == "jpeg")
      else {
        throw LiveEarthError(
          "Use a .\(source.outputExtension) file for \(source.rawValue) previews.")
      }
    }
  }

  @MainActor
  func run() async throws {
    let agent = LaunchAgent(home: FileManager.default.homeDirectoryForCurrentUser)
    let wallpaper = Wallpaper(directory: agent.support.appendingPathComponent("Wallpapers"))
    switch action {
    case .help:
      print(Self.usage)
    case .install:
      guard let binary = Bundle.main.executableURL else {
        throw LiveEarthError("Cannot locate the executable.")
      }
      try agent.install(from: binary, source: source)
      print(
        "Installed \(source.rawValue) on all displays. Spaces update when activated. Checks run \(source.cadence)."
      )
    case .uninstall:
      try agent.uninstall()
      print("Removed the Live Earth agent and executable. The current wallpaper is unchanged.")
    case .update:
      try await wallpaper.update(source: source)
    case .watch:
      DesktopAgent(
        source: source, restore: { try wallpaper.restore(source: source) },
        refresh: { try await wallpaper.update(source: source) }
      ).run()
    case .preview:
      let size: Layout
      if let layout {
        size = layout
      } else if let screen = NSScreen.main {
        size = try Layout(screen: screen)
      } else {
        throw LiveEarthError("No main display. Use --size WIDTHxHEIGHT.")
      }
      guard let frame = try await Imagery().fetch(source) else {
        throw LiveEarthError("No frame received.")
      }
      let renderer = try Renderer(
        frame: frame, source: source, maximumSide: Int(size.globeRect.width))
      try renderer.render(size).write(to: output, options: .atomic)
      if let captured = frame.validators.captured { print("Sentinel-2 capture: \(captured)") }
      print("Saved \(source.rawValue) preview to \(output.path) (\(size.width)x\(size.height))")
    }
  }
}

@main
enum LiveEarth {
  static func main() async {
    do {
      try await Command(Array(CommandLine.arguments.dropFirst())).run()
    } catch {
      FileHandle.standardError.write(Data("live-earth: \(error)\n".utf8))
      exit(1)
    }
  }
}
