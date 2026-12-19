import Foundation

struct LaunchAgent {
  static let label = "com.live-earth-desktop.update"
  let home: URL
  var support: URL { home.appendingPathComponent("Library/Application Support/LiveEarth") }
  var executable: URL { support.appendingPathComponent("live-earth") }
  var plist: URL { home.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist") }
  private var domain: String { "gui/\(getuid())" }

  func configuration(source: Source) throws -> Data {
    let schedule =
      source.sentinelRegion != nil
      ? [0, 6, 12, 18].map { ["Hour": $0, "Minute": 0] }
      : stride(from: 0, to: 60, by: 10).map { ["Minute": $0] }
    let properties: [String: Any] = [
      "Label": Self.label,
      "ProgramArguments": [executable.path, "update", "--source", source.rawValue],
      "RunAtLoad": true,
      "StartCalendarInterval": schedule,
      "ProcessType": "Background",
      "StandardErrorPath": support.appendingPathComponent("errors.log").path,
    ]
    return try PropertyListSerialization.data(
      fromPropertyList: properties, format: .xml, options: 0)
  }

  static func launchctl(_ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = arguments
    if arguments.first == "print" {
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
    }
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
  }

  private func unload(_ run: ([String]) throws -> Int32) throws {
    let service = "\(domain)/\(Self.label)"
    if try run(["print", service]) == 0, try run(["bootout", service]) != 0 {
      throw LiveEarthError("Could not stop the existing Live Earth agent.")
    }
  }

  func install(from binary: URL, source: Source, run: ([String]) throws -> Int32 = launchctl) throws
  {
    let fm = FileManager.default
    try fm.createDirectory(at: support, withIntermediateDirectories: true)
    try fm.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
    let config = try configuration(source: source)
    if binary.resolvingSymlinksInPath() != executable.resolvingSymlinksInPath() {
      let stage = support.appendingPathComponent(UUID().uuidString)
      try fm.copyItem(at: binary, to: stage)
      defer { try? fm.removeItem(at: stage) }
      guard rename(stage.path, executable.path) == 0 else {
        throw LiveEarthError("Failed to replace \(executable.path).")
      }
    }
    try unload(run)
    try config.write(to: plist, options: .atomic)
    guard try run(["bootstrap", domain, plist.path]) == 0 else {
      throw LiveEarthError(
        "Could not load the LaunchAgent. Check Login Items in System Settings and retry install.")
    }
  }

  func uninstall(run: ([String]) throws -> Int32 = launchctl) throws {
    try unload(run)
    for url in [plist, executable] where FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
  }
}
