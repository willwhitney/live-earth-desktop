import AppKit

struct Command {
  enum Action: String {
    case preview, update, install, uninstall, help
  }

  static let usage = """
    Usage
      live-earth preview [--source SOURCE] [--size WIDTHxHEIGHT] [--output FILE]
      live-earth update [--source SOURCE]
      live-earth install [--source SOURCE]
      live-earth uninstall

    GOES sources: goes-east (default), goes-west, goes-west-coast, goes-west-california
    sf-best uses San Francisco Sentinel-2 imagery captured in the last 24 hours,
    otherwise goes-west-california. It checks every ten minutes.
    Append -truecolor to any GOES source or sf-best to use sunlight-only GOES
    imagery with a dark night side. Example: goes-west-truecolor.
    sentinel covers San Francisco. sentinel-monterey covers Pacific Grove and Monterey.
    goes-west-coast (6804x4419) and goes-west-california (5120x2880) save a
    native crop as live-earth-preview.png. sf-best previews are 5120x2880 PNGs.
    Other sources write live-earth-preview.jpg with a long edge of at least 5120 pixels.
    An explicit pixel size gives a full frame without a menu bar inset.
    Update sets all desktop Spaces on connected displays and exits. If per-Space
    access is unavailable, it updates the visible desktop on that display.
    Install runs update immediately, at login, and every ten minutes for GOES and sf-best
    or every six hours for Sentinel-2. Uninstall leaves the last wallpaper.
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
      case "--source" where [.preview, .install, .update].contains(action):
        guard let source = Source(rawValue: value) else {
          throw LiveEarthError(
            "Choose one of " + Source.allCases.map(\.rawValue).joined(separator: ", ") + "."
          )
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
      let previewSource = source.sfFallback ?? source
      if let fixed = try previewSource.fixedLayout() {
        guard layout == nil || layout == fixed else {
          throw LiveEarthError(
            "\(source.rawValue) is a fixed \(fixed.width)x\(fixed.height) crop. Omit --size.")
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
        "Installed \(source.rawValue). Updates run \(source.cadence)."
      )
    case .uninstall:
      try agent.uninstall()
      print("Removed the Live Earth agent and executable. The current wallpaper is unchanged.")
    case .update:
      try await wallpaper.update(source: source)
    case .preview:
      let size: Layout
      if let layout {
        size = layout
      } else if let screen = NSScreen.main {
        size = try Layout(screen: screen)
      } else {
        throw LiveEarthError("No main display. Use --size WIDTHxHEIGHT.")
      }
      let imagery = Imagery()
      let (selected, fetched) = try await source.select { try await $0.fetch(using: imagery) }
      guard let frame = fetched else {
        throw LiveEarthError("No frame received.")
      }
      let renderer = try Renderer(
        frame: frame, source: selected, maximumSide: Int(size.globeRect.width))
      try renderer.render(size, as: source.outputExtension == "png" ? .png : .jpeg).write(
        to: output, options: .atomic)
      if source.sfFallback != nil { print("Selected \(selected.rawValue)") }
      if let captured = frame.validators.captured {
        let name = selected.trueColor.map { "GOES-\($0.satellite)" } ?? "Sentinel-2"
        print("\(name) capture: \(captured)")
      }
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
