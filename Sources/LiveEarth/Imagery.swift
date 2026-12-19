import Foundation

struct LiveEarthError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

enum Source: String {
  case east = "goes-east"
  case west = "goes-west"
  case westCoast = "goes-west-coast"
  case california = "goes-west-california"
  case sfBest = "sf-best"
  case sentinel
  case monterey = "sentinel-monterey"

  var sentinelRegion: Sentinel.Region? {
    switch self {
    case .sentinel: .sanFrancisco
    case .monterey: .monterey
    case .east, .west, .westCoast, .california, .sfBest: nil
    }
  }

  var cadence: String { sentinelRegion != nil ? "every six hours" : "every ten minutes" }

  // Native crop coordinates from the top left of the 21696px GOES-West image.
  var crop: CGRect? {
    switch self {
    case .westCoast:
      // Shift the 2.25× view southwest to keep Earth in the northeast corner.
      CGRect(x: 9580, y: 1694, width: 6804, height: 4419)
    case .california:
      // Keep the San Francisco center of the 1.5× laptop view on a 5K canvas.
      CGRect(x: 10709, y: 1990, width: 5120, height: 2880)
    default:
      nil
    }
  }

  var outputExtension: String { crop != nil || self == .sfBest ? "png" : "jpg" }

  func fixedLayout() throws -> Layout? {
    guard let crop else { return nil }
    return try Layout(width: Int(crop.width), height: Int(crop.height))
  }

  var url: URL {
    if self == .sfBest { return Source.sentinel.url }
    if let sentinelRegion { return sentinelRegion.catalog }
    let satellite = self == .east ? "GOES19" : "GOES18"
    // The 5424px version overlays a caption on the southern edge of the globe.
    let side = crop == nil ? 10848 : 21696
    return URL(
      string: "https://cdn.star.nesdis.noaa.gov/\(satellite)/ABI/FD/GEOCOLOR/\(side)x\(side).jpg")!
  }
}

struct Validators: Codable {
  let etag: String?
  let lastModified: String?
  var captured: String? = nil
}

struct Frame {
  let data: Data
  let validators: Validators
}

struct Imagery {
  let session: URLSession

  init(session: URLSession = URLSession(configuration: .ephemeral)) {
    self.session = session
  }

  func request(for source: Source, matching previous: Validators?) -> URLRequest {
    var request = URLRequest(
      url: source.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
    if let etag = previous?.etag {
      request.setValue(etag, forHTTPHeaderField: "If-None-Match")
    } else if let date = previous?.lastModified {
      request.setValue(date, forHTTPHeaderField: "If-Modified-Since")
    }
    return request
  }

  // A nil frame means the previously rendered wallpapers are still current.
  func fetch(
    _ source: Source, matching previous: Validators? = nil,
    capturedDuring window: ClosedRange<Date>? = nil
  ) async throws -> Frame? {
    if let region = source.sentinelRegion {
      return try await Sentinel.fetch(
        region, session: session, previous: previous, capturedDuring: window)
    }
    guard source != .sfBest else {
      throw LiveEarthError("Select a concrete source before fetching sf-best.")
    }
    let (data, response) = try await session.data(for: request(for: source, matching: previous))
    guard let http = response as? HTTPURLResponse else {
      throw LiveEarthError("Expected an HTTP response from NOAA.")
    }
    if http.statusCode == 304, previous != nil { return nil }
    guard http.statusCode == 200, http.mimeType == "image/jpeg" else {
      throw LiveEarthError(
        "Expected a JPEG from NOAA. Received HTTP \(http.statusCode), \(http.mimeType ?? "unknown type")."
      )
    }
    return Frame(
      data: data,
      validators: Validators(
        etag: http.value(forHTTPHeaderField: "ETag"),
        lastModified: http.value(forHTTPHeaderField: "Last-Modified")
      ))
  }
}
