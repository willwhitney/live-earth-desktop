import Foundation

struct Sentinel {
  // A small search box in San Francisco identifies the orbit and tile. The actual
  // wallpaper covers 40.96 km square before fitting it to each display.
  static let catalog = URL(
    string:
      "https://earth-search.aws.element84.com/v1/search?collections=sentinel-2-l2a&bbox=-122.46,37.75,-122.42,37.79&limit=12"
  )!

  struct Catalog: Decodable {
    let features: [Scene]
  }

  struct Scene: Decodable {
    struct Properties: Decodable { let datetime: String }
    struct Asset: Decodable { let href: URL }
    let id: String
    let properties: Properties
    let assets: [String: Asset]

    func asset(_ name: String) throws -> URL {
      guard let url = assets[name]?.href, url.scheme == "https",
        url.host == "sentinel-cogs.s3.us-west-2.amazonaws.com",
        url.path.hasPrefix("/sentinel-s2-l2a-cogs/10/S/EG/"),
        url.deletingLastPathComponent().lastPathComponent == id
      else { throw LiveEarthError("Missing or unexpected Sentinel-2 asset for \(id).") }
      return url
    }
  }

  // Use the 20 m classification mask over this window, not the cloud percentage
  // of the entire 110 km granule. Check the central 20 km separately for coastal fog.
  static func isClear(_ mask: Data, width: Int = SentinelRaster.Band.classification.width) -> Bool {
    guard mask.count == width * width, width > 0 else { return false }
    var clouds = 0
    var centralClouds = 0
    let center = (width / 4)..<(3 * width / 4)
    for (index, value) in mask.enumerated() {
      switch value {
      case 0, 1: return false  // no data or defective pixel
      case 3, 8, 9, 10:  // cloud shadow, cloud or cirrus
        clouds += 1
        if center.contains(index / width) && center.contains(index % width) { centralClouds += 1 }
      default: break
      }
    }
    return clouds * 5 <= mask.count && centralClouds * 5 <= center.count * center.count
  }

  static func select(
    _ scenes: [Scene], after previous: String?,
    clear: (Scene) async throws -> Bool
  ) async throws -> Scene? {
    let candidates = scenes.filter { $0.id.contains("_10SEG_") }
      .sorted { $0.properties.datetime > $1.properties.datetime }
    for scene in candidates {
      if let previous, scene.properties.datetime <= previous { return nil }
      if try await clear(scene) { return scene }
    }
    if previous != nil { return nil }
    throw LiveEarthError(
      "No sufficiently clear San Francisco scene in the latest Sentinel-2 passes.")
  }

  static func fetch(session: URLSession, previous: Validators?) async throws -> Frame? {
    let (data, response) = try await session.data(from: catalog)
    guard (response as? HTTPURLResponse)?.statusCode == 200,
      let result = try? JSONDecoder().decode(Catalog.self, from: data), !result.features.isEmpty
    else { throw LiveEarthError("Could not load the Sentinel-2 catalog from Earth Search.") }

    let selected = try await select(result.features, after: previous?.captured) { scene in
      let mask = try await SentinelRaster.read(
        scene.asset("scl"), band: .classification, session: session)
      return isClear(mask)
    }
    guard let selected else { return nil }
    let rgb = try await SentinelRaster.read(
      selected.asset("visual"), band: .visual, session: session)
    return Frame(
      data: rgb,
      validators: Validators(etag: nil, lastModified: nil, captured: selected.properties.datetime))
  }
}
