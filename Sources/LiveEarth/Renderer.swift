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
    self = try Layout(
      width: Int((screen.frame.width * scale).rounded()),
      height: Int((screen.frame.height * scale).rounded()),
      top: Int((inset * scale).rounded(.up))
    ).atLeast5K()
  }

  // Respect the screen's aspect ratio and menu bar, including scaled Retina modes.
  func atLeast5K() throws -> Layout {
    let longest = max(width, height)
    guard longest < 5120 else { return self }
    let factor = 5120.0 / Double(longest)
    return try Layout(
      width: Int((Double(width) * factor).rounded()),
      height: Int((Double(height) * factor).rounded()),
      top: Int((Double(top) * factor).rounded(.up)))
  }

  var key: String { "\(width)x\(height)-\(top)" }

  var globeRect: CGRect {
    let side = min(width, height - top)
    // Core Graphics uses a bottom-left origin.
    return CGRect(x: (width - side) / 2, y: (height - top - side) / 2, width: side, height: side)
  }
}

struct Renderer {
  static let cacheVersion = 5
  let image: CGImage
  private enum Framing: Equatable {
    case globe
    case fill(Sentinel.Region)
    case nativeCrop
  }
  private let framing: Framing

  init(frame: Frame, source: Source, maximumSide: Int) throws {
    if let trueColor = source.trueColor {
      try self.init(
        rgb: frame.data, width: Int(trueColor.bounds.width), height: Int(trueColor.bounds.height),
        framing: source.crop == nil ? .globe : .nativeCrop)
    } else if let region = source.sentinelRegion {
      try self.init(rgb: frame.data, width: SentinelRaster.Band.reflectance.width, region: region)
    } else {
      try self.init(jpeg: frame.data, maximumSide: maximumSide, crop: source.crop)
    }
  }

  init(rgb: Data, width: Int, region: Sentinel.Region = .sanFrancisco) throws {
    try self.init(rgb: rgb, width: width, height: width, framing: .fill(region))
  }

  private init(rgb: Data, width: Int, height: Int, framing: Framing) throws {
    guard rgb.count == width * height * 3,
      let provider = CGDataProvider(data: rgb as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
        bytesPerRow: width * 3, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: true,
        intent: .defaultIntent)
    else { throw LiveEarthError("Invalid RGB image.") }
    self.image = image
    self.framing = framing
  }

  init(jpeg: Data, maximumSide: Int, crop: CGRect? = nil) throws {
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
    if let crop {
      // Leave decoding lazy and crop the original pixel grid before any thumbnailing.
      let options = [kCGImageSourceShouldCache: false] as CFDictionary
      guard width == 21696, let disk = CGImageSourceCreateImageAtIndex(source, 0, options),
        let region = disk.cropping(to: crop), region.width == Int(crop.width),
        region.height == Int(crop.height),
        CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
      else { throw LiveEarthError("Expected the full 21696x21696 GOES-West image for this crop.") }
      image = region
      framing = .nativeCrop
      return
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
    self.image = image
    framing = .globe
  }

  func render(_ layout: Layout, as format: UTType = .jpeg) throws -> Data {
    if framing == .nativeCrop {
      return try encode(image, as: .png)
    }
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
    if case .fill(let region) = framing {
      let side = max(layout.width, layout.height)
      // SF sits 40% down its square. The Monterey Peninsula is near the center.
      let focusFromBottom = region == .sanFrancisco ? side * 3 / 5 : side / 2
      let y = max(layout.height - side, layout.height / 2 - focusFromBottom)
      context.draw(
        image,
        in: CGRect(
          x: (layout.width - side) / 2, y: y,
          width: side, height: side))
    } else {
      context.draw(image, in: layout.globeRect)
    }

    guard let bitmap = context.makeImage() else {
      throw LiveEarthError("Could not render wallpaper.")
    }
    return try encode(bitmap, as: format)
  }

  private func encode(_ image: CGImage, as type: UTType) throws -> Data {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, type.identifier as CFString, 1, nil)
    else {
      throw LiveEarthError("Could not create a wallpaper image.")
    }
    let quality = [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary
    CGImageDestinationAddImage(destination, image, type == .jpeg ? quality : nil)
    guard CGImageDestinationFinalize(destination) else {
      throw LiveEarthError("Could not encode the wallpaper.")
    }
    return data as Data
  }
}
