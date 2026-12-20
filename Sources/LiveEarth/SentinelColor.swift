import Foundation

// Swift implementation of Sentinel Hub's Sentinel-2 L2A True Color Optimized curve.
// https://custom-scripts.sentinel-hub.com/sentinel-2/l2a_optimized/
enum SentinelColor {
  // Apply the contrast curve and gamma once for each possible 16-bit sample.
  private static let linear: [Double] = {
    let maxReflectance = 3.0
    let mid = 0.13 / maxReflectance
    let black = pow(0.01, 1.8)
    let range = pow(1.01, 1.8) - black
    return (0...Int(UInt16.max)).map { sample in
      let x = min(Double(sample) / 10000 / maxReflectance, 1)
      let contrast = x * (1 - mid * x) / (mid + (1 - 2 * mid) * x)
      return (pow(contrast + 0.01, 1.8) - black) / range
    }
  }()

  private static func sRGB(_ value: Double) -> UInt8 {
    let c = min(max(value, 0), 1)
    let encoded = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
    return UInt8((encoded * 255).rounded())
  }

  static func render(red: [UInt16], green: [UInt16], blue: [UInt16]) throws -> Data {
    guard red.count == green.count, green.count == blue.count else {
      throw LiveEarthError("Mismatched Sentinel-2 band sizes.")
    }
    var rgb = Data(count: red.count * 3)
    rgb.withUnsafeMutableBytes { buffer in
      let pixels = buffer.bindMemory(to: UInt8.self)
      let saturation = 1.2
      for i in red.indices {
        let r = linear[Int(red[i])]
        let g = linear[Int(green[i])]
        let b = linear[Int(blue[i])]
        let neutral = (r + g + b) / 3 * (1 - saturation)
        pixels[3 * i] = sRGB(neutral + r * saturation)
        pixels[3 * i + 1] = sRGB(neutral + g * saturation)
        pixels[3 * i + 2] = sRGB(neutral + b * saturation)
      }
    }
    return rgb
  }
}
