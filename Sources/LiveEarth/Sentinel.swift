import Foundation

struct Sentinel {
  enum Region {
    case sanFrancisco, monterey

    var catalog: URL {
      // The search boxes identify intersecting tiles, not the full wallpaper extent.
      let bbox =
        self == .sanFrancisco ? "-122.46,37.75,-122.42,37.79" : "-121.96,36.58,-121.80,36.65"
      return URL(
        string:
          "https://earth-search.aws.element84.com/v1/search?collections=sentinel-2-l2a&bbox=\(bbox)&limit=\(12 * windows.count)"
      )!
    }

    var windows: [SentinelRaster.Window] {
      switch self {
      case .sanFrancisco:
        return [.init(square: "EG", firstRow: 0, pixels: 2560..<7680)]
      case .monterey:
        // UTM 10N origins (499980, 4100040) and (600000, 4100040) differ by
        // 10002 pixels at 10 m. Cut at EF column 10240 = FF column 238.
        return [
          .init(square: "EF", firstRow: 2, pixels: 7168..<10240),
          .init(square: "FF", firstRow: 2, pixels: 238..<2286),
        ]
      }
    }
  }

  struct Catalog: Decodable {
    let features: [Scene]
  }

  struct Scene: Decodable {
    struct Properties: Decodable {
      let datetime: String
      var datatake: String? = nil
      var offsetApplied: Bool? = nil

      enum CodingKeys: String, CodingKey {
        case datetime
        case datatake = "s2:datatake_id"
        case offsetApplied = "earthsearch:boa_offset_applied"
      }
    }
    struct Asset: Decodable {
      struct Calibration: Decodable {
        let scale: Double?
        let offset: Double?
      }
      let href: URL
      let bands: [Calibration]?

      enum CodingKeys: String, CodingKey {
        case href
        case bands = "raster:bands"
      }

      // Earth Search can list the ESA offset even on already harmonized pixels.
      func bias(offsetApplied: Bool?) throws -> UInt16 {
        guard let band = bands?.first, band.scale == 0.0001 else {
          throw LiveEarthError("Unsupported Sentinel-2 reflectance scale.")
        }
        if offsetApplied == true || (band.offset ?? 0) == 0 { return 0 }
        guard band.offset == -0.1 else {
          throw LiveEarthError("Unsupported Sentinel-2 reflectance offset.")
        }
        return 1000
      }
    }
    let id: String
    let properties: Properties
    let assets: [String: Asset]

    func asset(_ name: String, square: String) throws -> Asset {
      guard let asset = assets[name] else {
        throw LiveEarthError("Missing Sentinel-2 asset \(name).")
      }
      let url = asset.href
      guard url.scheme == "https",
        url.host == "sentinel-cogs.s3.us-west-2.amazonaws.com",
        url.path.hasPrefix("/sentinel-s2-l2a-cogs/10/S/\(square)/"),
        url.deletingLastPathComponent().lastPathComponent == id
      else { throw LiveEarthError("Missing or unexpected Sentinel-2 asset for \(id).") }
      return asset
    }
  }

  static func isComplete(_ mask: [UInt8], width: Int = SentinelRaster.Band.classification.width)
    -> Bool
  {
    // Only reject missing data (0) and saturated or defective pixels (1).
    width > 0 && mask.count == width * width && mask.allSatisfy { $0 > 1 }
  }

  struct Pass {
    let captured: String
    let parts: [(scene: Scene, window: SentinelRaster.Window)]

    func hasCoverage(session: URLSession) async throws -> Bool {
      let inputs = try parts.map { scene, window in
        (try scene.asset("scl", square: window.square).href, window, UInt8(0))
      }
      return try await isComplete(
        SentinelRaster.read(inputs, band: .classification, session: session))
    }

    func reflectance(_ channel: String, session: URLSession) async throws -> [UInt16] {
      let inputs = try parts.map { scene, window in
        let asset = try scene.asset(channel, square: window.square)
        return (asset.href, window, try asset.bias(offsetApplied: scene.properties.offsetApplied))
      }
      return try await SentinelRaster.read(inputs, band: .reflectance, session: session)
    }

    func trueColor(session: URLSession) async throws -> Data {
      async let red = reflectance("red", session: session)
      async let green = reflectance("green", session: session)
      async let blue = reflectance("blue", session: session)
      return try await SentinelColor.render(red: red, green: green, blue: blue)
    }
  }

  static func captureDate(_ timestamp: String) -> Date? {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = parser.date(from: timestamp) { return date }
    parser.formatOptions = [.withInternetDateTime]
    return parser.date(from: timestamp)
  }

  static func select(
    _ scenes: [Scene], region: Region, after previous: String?,
    capturedDuring window: ClosedRange<Date>? = nil,
    complete: (Pass) async throws -> Bool
  ) async throws -> Pass? {
    let windows = region.windows
    let candidates = scenes.filter { $0.id.contains("_10S\(windows[0].square)_") }
      .compactMap { scene -> (Scene, Date)? in
        guard let date = captureDate(scene.properties.datetime), window?.contains(date) != false
        else { return nil }
        return (scene, date)
      }
      .sorted { $0.1 > $1.1 }
    let priorDate = previous.flatMap(captureDate)
    for (scene, date) in candidates {
      if let priorDate, date <= priorDate { return nil }
      // Neighboring tiles have slightly different timestamps, even in the same pass.
      var parts = [(scene, windows[0])]
      for window in windows.dropFirst() {
        guard let datatake = scene.properties.datatake, !datatake.isEmpty,
          let neighbor = scenes.first(where: {
            $0.id.contains("_10S\(window.square)_") && $0.properties.datatake == datatake
          })
        else { break }
        parts.append((neighbor, window))
      }
      guard parts.count == windows.count else { continue }
      let pass = Pass(captured: scene.properties.datetime, parts: parts)
      if try await complete(pass) { return pass }
    }
    if previous != nil || window != nil { return nil }
    throw LiveEarthError("No complete scene in the latest Sentinel-2 passes.")
  }

  static func fetch(
    _ region: Region, session: URLSession, previous: Validators?,
    capturedDuring window: ClosedRange<Date>? = nil
  ) async throws
    -> Frame?
  {
    let (data, response) = try await session.data(from: region.catalog)
    guard (response as? HTTPURLResponse)?.statusCode == 200,
      let result = try? JSONDecoder().decode(Catalog.self, from: data), !result.features.isEmpty
    else { throw LiveEarthError("Could not load the Sentinel-2 catalog from Earth Search.") }

    let selected = try await select(
      result.features, region: region, after: previous?.captured, capturedDuring: window
    ) {
      pass in
      try await pass.hasCoverage(session: session)
    }
    guard let selected else { return nil }
    let rgb = try await selected.trueColor(session: session)
    return Frame(
      data: rgb,
      validators: Validators(etag: nil, lastModified: nil, captured: selected.captured))
  }
}
