import AppKit
import ImageIO
import UniformTypeIdentifiers

struct Layout: Hashable {
  let width: Int
  let height: Int
  let top: Int

  init(width: Int, height: Int, top: Int = 0) throws {
    guard (1...16384).contains(width), (1...16384).contains(height),
      width * height <= 64_000_000, (0..<height).contains(top)
    else {
      throw LiveEarthError(
        "Invalid wallpaper size. Use at most 16,384 pixels per side and 64 megapixels total.")
    }
    self.width = width
    self.height = height
    self.top = top
  }

  @MainActor init(screen: NSScreen) throws {
    let scale = screen.backingScaleFactor
    let inset = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
    try self.init(
      width: Int((screen.frame.width * scale).rounded()),
      height: Int((screen.frame.height * scale).rounded()),
      top: Int((inset * scale).rounded(.up)))
  }

  var key: String { "\(width)x\(height)-\(top)" }

  var globeRect: CGRect {
    let side = min(width, height - top)
    // Core Graphics uses a bottom-left origin.
    return CGRect(x: (width - side) / 2, y: (height - top - side) / 2, width: side, height: side)
  }
}

struct Renderer {
  static let cacheVersion = 2
  let globe: CGImage

  init(jpeg: Data, maximumSide: Int) throws {
    guard jpeg.starts(with: [0xff, 0xd8]), jpeg.suffix(2) == Data([0xff, 0xd9]),
      let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
      CGImageSourceGetStatus(source) == .statusComplete,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width == height, width <= 21696
    else {
      throw LiveEarthError("Expected a complete square JPEG of Earth.")
    }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: min(maximumSide, width),
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else {
      throw LiveEarthError("Failed to decode the satellite image.")
    }
    // Both 5424px GOES GeoColor feeds have a 42-row caption at the bottom.
    // Round up after thumbnailing so a blended white edge doesn't survive.
    let footer = min(image.height - 1, Int(ceil(Double(image.height) * 42 / 5424)))
    guard
      let cropped = image.cropping(
        to: CGRect(
          x: 0, y: 0, width: image.width, height: image.height - footer))
    else { throw LiveEarthError("Could not crop the NOAA caption.") }
    globe = cropped
  }

  func render(_ layout: Layout) throws -> Data {
    guard
      let context = CGContext(
        data: nil, width: layout.width, height: layout.height,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else {
      throw LiveEarthError("Could not allocate a wallpaper bitmap.")
    }
    context.setFillColor(gray: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: layout.width, height: layout.height))
    context.interpolationQuality = .high
    // Keep the original scale and let the black background fill the removed rows.
    var rect = layout.globeRect
    let height = (rect.width * CGFloat(globe.height) / CGFloat(globe.width)).rounded()
    rect.origin.y = rect.maxY - height
    rect.size.height = height
    context.draw(globe, in: rect)

    let data = NSMutableData()
    guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithData(
        data, UTType.jpeg.identifier as CFString, 1, nil)
    else {
      throw LiveEarthError("Could not create a JPEG.")
    }
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw LiveEarthError("Could not encode the wallpaper.")
    }
    return data as Data
  }
}
