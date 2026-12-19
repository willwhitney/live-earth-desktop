import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import LiveEarth

private func temporaryDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("Live Earth \(UUID())")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

func jpeg(width: Int = 64, height: Int = 64, footer: Int = 0) throws -> Data {
  let context = try #require(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  context.setFillColor(gray: 0.4, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  context.setFillColor(gray: 1, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: width, height: footer))
  let data = NSMutableData()
  let destination = try #require(
    CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
  try #require(CGImageDestinationFinalize(destination))
  return data as Data
}

@Test func studioDisplayLayouts() throws {
  let studio = try Layout(width: 5120, height: 2880, top: 48)
  #expect(try studio.atLeast5K() == studio)
  #expect(try Layout(width: 2560, height: 1440, top: 24).atLeast5K() == studio)
  #expect(try Layout(width: 1440, height: 2560).atLeast5K() == Layout(width: 2880, height: 5120))
  let laptop = try Layout(width: 3600, height: 2338, top: 78).atLeast5K()
  #expect(laptop.width == 5120)
  #expect(laptop.height > 2880)
  let large = try Layout(width: 6016, height: 3384)
  #expect(try large.atLeast5K() == large)
  #expect(try Source.westCoast.fixedLayout() == Layout(width: 6804, height: 4419))
  #expect(try Source.california.fixedLayout() == Layout(width: 5120, height: 2880))
}

@Test func arguments() throws {
  #expect(try Command([]).action == .help)
  #expect(try Command(["update"]).source == .east)
  let command = try Command([
    "preview", "--size", "1920x1080", "--source", "goes-west", "--output", "a b.jpg",
  ])
  #expect(command.source == .west)
  #expect(command.output.lastPathComponent == "a b.jpg")
  #expect(command.layout == (try Layout(width: 1920, height: 1080)))
  for args in [
    ["update", "--output", "a.jpg"], ["preview", "--size", "0x2"],
    ["preview", "--size", "12345x12345"],
    ["install", "--source"], ["install", "--source", "bad"],
    ["uninstall", "--source", "goes-east"],
    ["preview", "--size", "1920x1080", "--size", "100x100"], ["unknown"],
  ] {
    #expect(throws: LiveEarthError.self) { try Command(args) }
  }
}

@Test func requests() {
  let imagery = Imagery()
  let east = imagery.request(
    for: .east, matching: Validators(etag: "v1", lastModified: "yesterday"))
  #expect(east.url?.path == "/GOES19/ABI/FD/GEOCOLOR/10848x10848.jpg")
  #expect(east.value(forHTTPHeaderField: "If-None-Match") == "v1")
  let west = imagery.request(for: .west, matching: Validators(etag: nil, lastModified: "yesterday"))
  #expect(west.url?.path == "/GOES18/ABI/FD/GEOCOLOR/10848x10848.jpg")
  #expect(west.value(forHTTPHeaderField: "If-Modified-Since") == "yesterday")
}

@Test func californiaCommandsAndSchedule() throws {
  for action in ["preview", "update", "install"] {
    let command = try Command([action, "--source", "goes-west-california"])
    #expect(command.source == .california)
    #expect(command.source.url == Source.westCoast.url)
    #expect(command.source.outputExtension == "png")
  }
  let agent = LaunchAgent(home: FileManager.default.temporaryDirectory)
  let data = try agent.configuration(source: .california)
  let plist = try #require(
    PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  #expect((plist["ProgramArguments"] as? [String])?.last == "goes-west-california")
  let times = try #require(plist["StartCalendarInterval"] as? [[String: Int]])
  #expect(times == stride(from: 0, to: 60, by: 10).map { ["Minute": $0] })
}

@Test(arguments: [Source.westCoast, .california])
func nativeGOESCrops(source: Source) throws {
  let command = try Command(["preview", "--source", source.rawValue])
  #expect(command.source == source)
  #expect(command.source.url.path == "/GOES18/ABI/FD/GEOCOLOR/21696x21696.jpg")
  #expect(command.output.lastPathComponent == "live-earth-preview.png")
  #expect(command.layout == (try source.fixedLayout()))
  #expect(throws: LiveEarthError.self) {
    try Command(["preview", "--size", "3024x1964", "--source", source.rawValue])
  }
  #expect(throws: LiveEarthError.self) {
    try Command(["preview", "--output", "coast.jpg", "--source", source.rawValue])
  }
  let small = Frame(data: try jpeg(), validators: Validators(etag: nil, lastModified: nil))
  #expect(throws: LiveEarthError.self) {
    try Renderer(frame: small, source: source, maximumSide: 64)
  }
}

@Test func framingAndDecoding() throws {
  let wide = try Layout(width: 160, height: 100, top: 10)
  let portrait = try Layout(width: 90, height: 160, top: 10)
  #expect(wide.globeRect == CGRect(x: 35, y: 0, width: 90, height: 90))
  #expect(portrait.globeRect == CGRect(x: 0, y: 30, width: 90, height: 90))
  let image = try jpeg()
  let renderer = try Renderer(jpeg: image, maximumSide: 32)
  #expect(renderer.image.width == 32)
  let rendered = try renderer.render(wide)
  let source = try #require(CGImageSourceCreateWithData(rendered as CFData, nil))
  let result = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(result.width == 160)
  #expect(result.height == 100)
  for data in [Data("no image".utf8), Data(image.dropLast()), try jpeg(width: 32)] {
    #expect(throws: LiveEarthError.self) { try Renderer(jpeg: data, maximumSide: 32) }
  }
}

@Test func preservesSouthernEdgeWhenDownsampling() throws {
  // Mark the bottom of the source so the test catches both cropping and masking.
  let image = try jpeg(width: 904, height: 904, footer: 8)
  for side in [904, 452] {
    let renderer = try Renderer(jpeg: image, maximumSide: side)
    let rows = side == 904 ? 8 : 4
    #expect(renderer.image.height == side)
    let data = try renderer.render(Layout(width: side, height: side))
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let result = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let context = try #require(
      CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    context.draw(result, in: CGRect(x: 0, y: 0, width: side, height: side))
    let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    let column = (0..<side).map { pixels[$0 * side + side / 2] }
    #expect(column.dropLast(rows).allSatisfy { (60...155).contains($0) })
    #expect(column.suffix(rows).allSatisfy { $0 > 200 })
  }
}

@Test @MainActor func cacheAndDisplays() async throws {
  let root = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let wallpaper = Wallpaper(directory: root)
  let small = try Layout(width: 96, height: 64)
  let large = try Layout(width: 192, height: 128)
  let frame = Frame(data: try jpeg(), validators: Validators(etag: "one", lastModified: nil))
  var files: [URL] = []
  try await wallpaper.update(source: .east, layouts: [small, large, small]) { request in
    #expect(request.previous == nil)
    return frame
  } apply: { _, url, _ in
    files.append(url)
  }
  #expect(files.count == 3)
  #expect(files[0] == files[2])
  #expect(files[0] != files[1])
  var remaining: [URL] = []
  do {
    try await wallpaper.update(source: .east, layouts: [small, large], fetch: { _ in nil }) {
      index, url, _ in
      if index == 0 { throw LiveEarthError("Display disconnected") }
      remaining.append(url)
    }
    Issue.record("The disconnected screen should be reported")
  } catch is LiveEarthError {}
  #expect(remaining == [files[1]])
  try await wallpaper.update(source: .east, layouts: [large, small]) { request in
    #expect(request.previous?.etag == "one")
    return nil
  } apply: { index, url, _ in
    #expect(url == files[1 - index])
  }

  try FileManager.default.removeItem(at: files[0])
  try await wallpaper.update(source: .east, layouts: [small, large]) { request in
    #expect(request.previous == nil)
    return frame
  } apply: { _, _, _ in
  }
  try await wallpaper.update(source: .west, layouts: [small, large]) { request in
    #expect(request.previous == nil)
    return frame
  } apply: { _, _, _ in
  }
  try await wallpaper.update(source: .west, layouts: [large]) { request in
    #expect(request.previous == nil)
    return frame
  } apply: { _, _, _ in
  }
  #expect(!FileManager.default.fileExists(atPath: files[1].path))
}

@Test @MainActor func failedUpdatesPreserveLastGoodFrame() async throws {
  let root = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let wallpaper = Wallpaper(directory: root)
  let layouts = [try Layout(width: 96, height: 64)]
  let good = Frame(data: try jpeg(), validators: Validators(etag: "good", lastModified: nil))
  let bad = Frame(
    data: Data("truncated".utf8), validators: Validators(etag: "bad", lastModified: nil))
  var current: URL?
  try await wallpaper.update(source: .east, layouts: layouts, fetch: { _ in good }) { _, url, _ in
    current = url
  }
  let original = try #require(current)
  let bytes = try Data(contentsOf: original)
  for failure in ["network", "decode", "OS"] {
    do {
      try await wallpaper.update(source: .east, layouts: layouts) { request in
        #expect(request.previous?.etag == "good")
        if failure == "network" { throw LiveEarthError("offline") }
        return failure == "decode" ? bad : good
      } apply: { _, _, _ in
        #expect(failure == "OS")
        throw LiveEarthError("display unavailable")
      }
      Issue.record("Expected update to fail")
    } catch is LiveEarthError {}
    #expect(try Data(contentsOf: original) == bytes)
  }
  try await wallpaper.update(source: .east, layouts: layouts, fetch: { _ in nil }) { _, url, _ in
    #expect(url == original)
  }
}

@Test func installAndUninstall() throws {
  let root = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let agent = LaunchAgent(home: root)
  let source = root.appendingPathComponent("binary")
  try Data("test".utf8).write(to: source)
  var calls: [[String]] = []
  func run(_ arguments: [String]) -> Int32 {
    calls.append(arguments)
    return calls.count == 1 ? 113 : 0
  }
  try agent.install(from: source, source: .east, run: run)
  try agent.install(from: agent.executable, source: .west, run: run)
  #expect(try Data(contentsOf: agent.executable) == Data("test".utf8))
  let config = try PropertyListSerialization.propertyList(
    from: Data(contentsOf: agent.plist), format: nil)
  let plist = try #require(config as? [String: Any])
  #expect(
    plist["ProgramArguments"] as? [String] == [
      agent.executable.path, "update", "--source", "goes-west",
    ])
  #expect(plist["RunAtLoad"] as? Bool == true)
  #expect(plist["KeepAlive"] == nil)
  #expect(throws: LiveEarthError.self) { try Command(["watch"]) }
  let times = try #require(plist["StartCalendarInterval"] as? [[String: Int]])
  #expect(times == [0, 10, 20, 30, 40, 50].map { ["Minute": $0] })
  try agent.uninstall(run: run)
  #expect(
    calls.compactMap(\.first) == [
      "print", "bootstrap", "print", "bootout", "bootstrap", "print", "bootout",
    ])
  #expect(!FileManager.default.fileExists(atPath: agent.plist.path))
  #expect(!FileManager.default.fileExists(atPath: agent.executable.path))
  #expect(FileManager.default.fileExists(atPath: source.path))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_EARTH_NETWORK_TESTS"] == "1"))
@MainActor func liveNativeGOESCrops() async throws {
  let root = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let frame = try #require(try await Imagery().fetch(.westCoast))
  let layouts = [try Layout(width: 3024, height: 1964), try Layout(width: 1080, height: 1920)]
  let original = try #require(CGImageSourceCreateWithData(frame.data as CFData, nil))
  let disk = try #require(CGImageSourceCreateImageAtIndex(original, 0, nil))

  func sample(_ image: CGImage, _ x: Int, _ y: Int) throws -> Data {
    let patch = try #require(image.cropping(to: CGRect(x: x, y: y, width: 16, height: 16)))
    let context = try #require(
      CGContext(
        data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(patch, in: CGRect(x: 0, y: 0, width: 16, height: 16))
    return Data(bytes: try #require(context.data), count: 16 * 64)
  }
  let crops: [(Source, Int, Int, Int, Int)] = [
    (.westCoast, 9580, 1694, 6804, 4419),
    (.california, 10709, 1990, 5120, 2880),
  ]
  for (source, left, top, width, height) in crops {
    var files: [URL] = []
    try await Wallpaper(directory: root).update(source: source, layouts: layouts) { request in
      // The presets share a download URL, but changing crop must invalidate the cache.
      #expect(request.previous == nil)
      return frame
    } apply: { _, url, _ in
      files.append(url)
    }
    try #require(files.count == 2)
    #expect(files[0] == files[1])
    #expect(files[0].pathExtension == "png")
    let saved = try #require(CGImageSourceCreateWithURL(files[0] as CFURL, nil))
    #expect(CGImageSourceGetType(saved) == UTType.png.identifier as CFString)
    let crop = try #require(CGImageSourceCreateImageAtIndex(saved, 0, nil))
    #expect(crop.width == width)
    #expect(crop.height == height)
    for (x, y) in [(0, 0), (width / 2, height / 2), (width - 16, height - 16)] {
      let expected = try sample(disk, left + x, top + y)
      #expect(try sample(crop, x, y) == expected)
    }
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_EARTH_NETWORK_TESTS"] == "1"))
@MainActor func liveNOAA() async throws {
  let root = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let wallpaper = Wallpaper(directory: root)
  let imagery = Imagery()
  for source in [Source.east, .west] {
    var previousURL: URL?
    for attempt in 0...1 {
      var unchanged = false
      try await wallpaper.update(
        source: source, layouts: [try Layout(width: 5120, height: 2880, top: 48)]
      ) { request in
        let validators = request.previous
        #expect((validators != nil) == (attempt == 1))
        let frame = try await imagery.fetch(source, matching: validators)
        if let frame {
          #expect(frame.validators.etag != nil)
          if attempt == 1 {
            // NOAA may publish a new frame between requests.
            #expect(frame.validators.etag != validators?.etag)
          }
        } else {
          unchanged = true
        }
        return frame
      } apply: { _, url, _ in
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect((url == previousURL) == unchanged)
        previousURL = url
      }
    }
  }
}
