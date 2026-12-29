import CoreGraphics
import Foundation
import simd
import Synchronization

/// Paints the green glass as one whole ring, lit from the upper left like the grey glass: rounded edges that
/// catch or lose the light, a bright rim, and light gathering on the far side as it does in
/// real glass. It is see-through, so the wallpaper still shows. Each version is painted once;
/// after that it is only moved.
enum GreenGlass {
  struct Art: @unchecked Sendable {
    /// The whole donut.
    let ring: CGImage
    /// Light on the front edge, drawn as if that edge were at 12 o'clock.
    let edge: CGImage
    /// Light falling ahead of that edge.
    let glow: CGImage
    /// A bead of the same glass with a glow around it, as wide as the whole picture.
    let spark: CGImage
  }

  private static let painted = Mutex<[Bool: Art]>([:])

  static func art(isDark: Bool) -> Art {
    painted.withLock { known in
      if let art = known[isDark] { return art }
      let art = paint(isDark: isDark)
      known[isDark] = art
      return art
    }
  }

  static func prepare(isDark: Bool) {
    Task.detached(priority: .userInitiated) { _ = art(isDark: isDark) }
  }

  private static let side = 420
  private static let scale = 2
  private static let inner = Float(WheelGeometry.innerRadius)
  private static let outer = Float(WheelGeometry.outerRadius)

  private static func paint(isDark: Bool) -> Art {
    let body: SIMD3<Float> = isDark ? [0.05, 0.86, 0.38] : [0.00, 0.74, 0.30]
    let lit: SIMD3<Float> = isDark ? [0.56, 1.00, 0.68] : [0.52, 0.97, 0.62]
    let shade: SIMD3<Float> = isDark ? [0.00, 0.50, 0.25] : [0.00, 0.52, 0.24]
    let sun = simd_normalize(SIMD3<Float>(-0.40, 0.80, 0.80))
    let half = simd_normalize(sun + [0, 0, 1])
    let across = simd_normalize(SIMD2(sun.x, sun.y))
    /// How far the rounded edges reach in.
    let bevel: Float = 10

    let ring = image { x, y in
      let r = simd_length(SIMD2(x, y))
      let out = SIMD2(x, y) / r
      let toRim = outer - r, toHole = r - inner
      let depth = max(min(toRim, toHole), 0)
      let facingOut = toRim < toHole ? out : -out
      let steep = pow(max(1 - depth / bevel, 0), 1.7) * 1.15
      let normal = simd_normalize(SIMD3(facingOut.x * sin(steep), facingOut.y * sin(steep), cos(steep)))
      let facing = simd_dot(facingOut, across)

      var color = body
      let light = simd_dot(normal, sun) - sun.z
      color = light > 0 ? mix(color, lit, min(light / (1 - sun.z), 1) * 0.5) : mix(color, shade, min(-light / sun.z, 1) * 0.55)
      // The top of the wheel is a little brighter than the bottom.
      color += (lit - body) * 0.22 * (y / outer)
      // Light that passed through gathers just inside the far edges.
      color = mix(color, lit, exp(-pow((depth - 7) / 6, 2)) * max(-facing, 0) * 0.30)
      color += SIMD3(repeating: pow(max(simd_dot(normal, half), 0), 60) * min(steep * 3, 1) * 0.12)
      // A thin bright rim, strongest towards the light.
      let line = exp(-pow((min(toRim, toHole) - 0.6) / 0.6, 2))
      color = mix(color, [1, 1, 1], line * (0.22 + 0.48 * max(facing, 0) + 0.16 * max(-facing, 0)))
      // Clear in the middle and denser at the edges, like thick glass.
      let clear = min(depth / 30, 1)
      return SIMD4(color, 0.94 - (isDark ? 0.20 : 0.18) * clear)
    }
    let edge = image { x, y in
      guard y > 0, x < 1 else { return .zero }
      let behind = max(-x, 0)
      let line = 0.75 * exp(-pow((behind - 0.8) / 0.9, 2)), soft = 0.45 * exp(-behind / 7)
      return SIMD4(mix(lit, [1, 1, 1], line), min(line + soft, 1))
    }
    let glow = image { x, y in
      guard y > 0, x > -4 else { return .zero }
      return SIMD4(isDark ? lit : body, (isDark ? 0.45 : 0.40) * exp(-max(x, 0) / 10))
    }
    let spark = image(side: 24, within: 0...12) { x, y in
      let r = simd_length(SIMD2(x, y)) / 6
      let bead = simd_clamp((1 - r) * 6 + 0.5, 0, 1)
      let light = exp(-simd_length_squared(SIMD2(x + 1.8, y - 2.2)) / 7)
      let around = 0.5 * exp(-max(r - 1, 0) * 3.2) * simd_clamp((2 - r) * 2, 0, 1)
      return SIMD4(mix(mix(body, lit, 0.35), [1, 1, 1], light * 0.75 * bead), max(bead * 0.96, around))
    }
    return Art(ring: ring, edge: edge, glow: glow, spark: spark)
  }

  private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

  /// `pixel` gets a point measured from the centre, y up, and returns a colour and its opacity.
  /// It is only asked for points at a distance `within` these.
  private static func image(side: Int = side, within: ClosedRange<Float> = (inner - 2)...(outer + 2), _ pixel: (Float, Float) -> SIMD4<Float>) -> CGImage {
    let count = side * scale, middle = Float(side) / 2
    var bytes = [UInt8](repeating: 0, count: count * count * 4)
    for row in 0..<count {
      let y = middle - (Float(row) + 0.5) / Float(scale)
      for column in 0..<count {
        let x = (Float(column) + 0.5) / Float(scale) - middle
        guard within.contains((x * x + y * y).squareRoot()) else { continue }
        let value = simd_clamp(pixel(x, y), .zero, .one)
        let at = (row * count + column) * 4
        for channel in 0..<3 { bytes[at + channel] = UInt8(value[channel] * value.w * 255 + 0.5) }
        bytes[at + 3] = UInt8(value.w * 255 + 0.5)
      }
    }
    return CGImage(
      width: count, height: count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: count * 4,
      space: CGColorSpace(name: CGColorSpace.displayP3)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
  }
}
