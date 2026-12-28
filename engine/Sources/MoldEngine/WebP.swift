import CoreGraphics
import Foundation

/// Lossless WebP (VP8L) writer. macOS can read WebP but has no encoder for it.
/// Uses the subtract-green and predictor transforms, run-length matches and
/// one set of Huffman codes.
enum WebP {
  static func encode(_ image: CGImage) throws -> Data {
    let w = image.width, h = image.height
    guard w <= 16384, h <= 16384 else { throw Failure("This image is too large for WebP. The limit is 16,384 pixels on each side.") }
    let context = try Images.canvas(w, h)
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let row = context.bytesPerRow
    let bytes = context.data!.bindMemory(to: UInt8.self, capacity: row * h)

    // Straight-alpha ARGB.
    var pixels = [UInt32](repeating: 0, count: w * h)
    var alphaUsed = false
    for y in 0..<h {
      for x in 0..<w {
        let p = bytes + y * row + x * 4
        let a = UInt32(p[3])
        var r = UInt32(p[0]), g = UInt32(p[1]), b = UInt32(p[2])
        if a != 255 {
          alphaUsed = true
          if a == 0 { r = 0; g = 0; b = 0 } else {
            r = min(255, (r * 255 + a / 2) / a); g = min(255, (g * 255 + a / 2) / a); b = min(255, (b * 255 + a / 2) / a)
          }
        }
        // Subtract green.
        pixels[y * w + x] = a << 24 | ((r &- g) & 255) << 16 | g << 8 | ((b &- g) & 255)
      }
    }

    let modes = [1, 7, 11]  // left, average of left and top, select
    let sampled = modes.map { residuals(pixels, w, h, mode: $0, everyRow: max(1, h / 64)) }
    let best = modes[sampled.indices.min { entropy(sampled[$0]) < entropy(sampled[$1]) }!]
    let symbols = residuals(pixels, w, h, mode: best, everyRow: 1)

    var bits = BitWriter()
    bits.put(0x2F, 8)
    bits.put(w - 1, 14); bits.put(h - 1, 14)
    bits.put(alphaUsed ? 1 : 0, 1); bits.put(0, 3)
    bits.put(1, 1); bits.put(2, 2)  // subtract green
    bits.put(1, 1); bits.put(0, 2)  // predictor, 512-pixel blocks, one mode everywhere
    bits.put(7, 3)
    bits.put(0, 1)  // no colour cache
    bits.single(best)
    for _ in 0..<4 { bits.single(0) }
    bits.put(0, 1)  // end of transforms
    bits.put(0, 1)  // no colour cache
    bits.put(0, 1)  // one code group
    writePixels(symbols, &bits)

    var payload = bits.finish()
    let size = payload.count
    if size % 2 == 1 { payload.append(0) }
    var out = Data("RIFF".utf8)
    out.appendLE32(UInt32(12 + payload.count))
    out.append(Data("WEBPVP8L".utf8))
    out.appendLE32(UInt32(size))
    out.append(contentsOf: payload)
    return out
  }

  private static func residuals(_ p: [UInt32], _ w: Int, _ h: Int, mode: Int, everyRow: Int) -> [UInt32] {
    var out: [UInt32] = []
    out.reserveCapacity(w * (h / everyRow + 1))
    p.withUnsafeBufferPointer { p in
      for y in stride(from: 0, to: h, by: everyRow) {
        for x in 0..<w {
          let i = y * w + x
          let guess: UInt32
          if y == 0 { guess = x == 0 ? 0xFF00_0000 : p[i - 1] }
          else if x == 0 { guess = p[i - w] }
          else {
            let l = p[i - 1], t = p[i - w]
            switch mode {
            case 1: guess = l
            case 7: guess = (((l ^ t) & 0xFEFE_FEFE) >> 1) &+ (l & t)
            default: guess = select(l, t, p[i - w - 1])
            }
          }
          let v = p[i]
          // Per-channel subtraction, two channels at a time.
          let ag = (0x00FF_00FF &+ (v & 0xFF00_FF00)) &- (guess & 0xFF00_FF00)
          let rb = (0xFF00_FF00 &+ (v & 0x00FF_00FF)) &- (guess & 0x00FF_00FF)
          out.append((ag & 0xFF00_FF00) | (rb & 0x00FF_00FF))
        }
      }
    }
    return out
  }

  private static func select(_ l: UInt32, _ t: UInt32, _ tl: UInt32) -> UInt32 {
    var toLeft = 0, toTop = 0
    for shift in stride(from: 0, to: 32, by: 8) {
      let a = Int(l >> shift & 255), b = Int(t >> shift & 255), c = Int(tl >> shift & 255)
      toLeft += abs(b - c)
      toTop += abs(a - c)
    }
    return toLeft < toTop ? l : t
  }

  private static func entropy(_ pixels: [UInt32]) -> Double {
    var counts = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 4)
    for v in pixels { for c in 0..<4 { counts[c][Int(v >> (c * 8) & 255)] += 1 } }
    let n = Double(max(pixels.count, 1))
    return counts.joined().reduce(0) { $1 == 0 ? $0 : $0 - Double($1) * log2(Double($1) / n) }
  }

  private static func writePixels(_ p: [UInt32], _ bits: inout BitWriter) {
    // Tokens: a literal pixel, or a run that repeats the previous one.
    var tokens: [(literal: UInt32, run: Int)] = []
    var i = 0
    while i < p.count {
      var run = 0
      if i > 0 { while run < 4096, i + run < p.count, p[i + run] == p[i - 1] { run += 1 } }
      if run >= 3 { tokens.append((0, run)); i += run } else { tokens.append((p[i], 0)); i += 1 }
    }
    var green = [Int](repeating: 0, count: 280), red = [Int](repeating: 0, count: 256), blue = red, alpha = red
    var distance = [Int](repeating: 0, count: 40)
    for t in tokens {
      if t.run > 0 { green[256 + prefix(t.run).code] += 1; distance[1] += 1 } else {
        green[Int(t.literal >> 8 & 255)] += 1; red[Int(t.literal >> 16 & 255)] += 1
        blue[Int(t.literal & 255)] += 1; alpha[Int(t.literal >> 24)] += 1
      }
    }
    let g = bits.code(green), r = bits.code(red), b = bits.code(blue), a = bits.code(alpha), d = bits.code(distance)
    for t in tokens {
      if t.run > 0 {
        let (code, extra, count) = prefix(t.run)
        bits.put(g[256 + code]); bits.put(extra, count)
        bits.put(d[1])  // distance code 2: the pixel to the left
      } else {
        bits.put(g[Int(t.literal >> 8 & 255)]); bits.put(r[Int(t.literal >> 16 & 255)])
        bits.put(b[Int(t.literal & 255)]); bits.put(a[Int(t.literal >> 24)])
      }
    }
  }

  private static func prefix(_ value: Int) -> (code: Int, extra: Int, bits: Int) {
    let v = value - 1
    if v < 4 { return (v, 0, 0) }
    let high = Int.bitWidth - 1 - v.leadingZeroBitCount
    let second = v >> (high - 1) & 1
    return (2 * high + second, v & ((1 << (high - 1)) - 1), high - 1)
  }
}

private struct BitWriter {
  private var out: [UInt8] = []
  private var buffer: UInt64 = 0
  private var used = 0

  mutating func put(_ value: Int, _ count: Int) {
    buffer |= UInt64(value) << UInt64(used)
    used += count
    while used >= 8 { out.append(UInt8(truncatingIfNeeded: buffer)); buffer >>= 8; used -= 8 }
  }
  mutating func put(_ code: (bits: Int, length: Int)) { put(code.bits, code.length) }
  mutating func finish() -> [UInt8] {
    if used > 0 { out.append(UInt8(truncatingIfNeeded: buffer)); buffer = 0; used = 0 }
    return out
  }

  /// A code with one symbol: it takes no bits to write that symbol.
  mutating func single(_ symbol: Int) {
    put(1, 1); put(0, 1)
    if symbol < 2 { put(0, 1); put(symbol, 1) } else { put(1, 1); put(symbol, 8) }
  }

  /// Writes a Huffman code for these counts and returns it, ready to use.
  mutating func code(_ counts: [Int]) -> [(bits: Int, length: Int)] {
    let used = counts.indices.filter { counts[$0] > 0 }
    if used.count <= 1, (used.first ?? 0) < 256 {
      single(used.first ?? 0)
      return counts.map { _ in (0, 0) }
    }
    var lengths = Huffman.lengths(counts, limit: 15)
    if used.count == 1 { lengths[used[0]] = 1; lengths[used[0] == 0 ? 1 : 0] = 1 }
    put(0, 1)
    // Lengths are themselves Huffman coded: 0-15 literal, 17 and 18 are zero runs.
    var tokens: [(Int, Int, Int)] = []
    var i = 0
    while i < lengths.count {
      var run = 0
      while i + run < lengths.count, lengths[i + run] == 0, run < 138 { run += 1 }
      if run >= 11 { tokens.append((18, run - 11, 7)); i += run }
      else if run >= 3 { tokens.append((17, run - 3, 3)); i += run }
      else { tokens.append((lengths[i], 0, 0)); i += 1 }
    }
    var lengthCounts = [Int](repeating: 0, count: 19)
    for t in tokens { lengthCounts[t.0] += 1 }
    var lengthLengths = Huffman.lengths(lengthCounts, limit: 7)
    let kinds = lengthCounts.indices.filter { lengthCounts[$0] > 0 }
    if kinds.count == 1 { lengthLengths[kinds[0]] = 1; lengthLengths[kinds[0] == 0 ? 1 : 0] = 1 }
    let order = [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    put(15, 4)  // all 19
    for symbol in order { put(lengthLengths[symbol], 3) }
    put(0, 1)  // every length is present
    let lengthCodes = Huffman.codes(lengthLengths)
    for t in tokens { put(lengthCodes[t.0]); put(t.1, t.2) }
    return Huffman.codes(lengths)
  }
}

private enum Huffman {
  /// Code lengths no longer than `limit`.
  static func lengths(_ counts: [Int], limit: Int) -> [Int] {
    var floor = 1
    while true {
      var nodes: [(weight: Int, left: Int, right: Int)] = []
      var symbols: [Int] = []
      for (s, c) in counts.enumerated() where c > 0 { symbols.append(s); nodes.append((max(c, floor), -1, -1)) }
      var result = [Int](repeating: 0, count: counts.count)
      guard symbols.count > 1 else { if let s = symbols.first { result[s] = 1 }; return result }
      // Two sorted queues: leaves, then merged nodes (made in rising order).
      let leaves = nodes.indices.sorted { nodes[$0].weight < nodes[$1].weight }
      var a = 0, b = leaves.count
      func pop() -> Int {
        if a < leaves.count, b >= nodes.count || nodes[leaves[a]].weight <= nodes[b].weight { a += 1; return leaves[a - 1] }
        b += 1
        return b - 1
      }
      for _ in 1..<leaves.count {
        let x = pop(), y = pop()
        nodes.append((nodes[x].weight + nodes[y].weight, x, y))
      }
      var stack = [(nodes.count - 1, 0)], deepest = 0
      while let (n, depth) = stack.popLast() {
        if nodes[n].left < 0 { result[symbols[n]] = depth; deepest = max(deepest, depth) }
        else { stack.append((nodes[n].left, depth + 1)); stack.append((nodes[n].right, depth + 1)) }
      }
      if deepest <= limit { return result }
      floor *= 2  // flatten rare symbols and try again
    }
  }

  /// Canonical codes, bit-reversed because WebP reads from the low bit.
  static func codes(_ lengths: [Int]) -> [(bits: Int, length: Int)] {
    var count = [Int](repeating: 0, count: 17), next = count
    for l in lengths where l > 0 { count[l] += 1 }
    for l in 1...16 { next[l] = l == 1 ? 0 : (next[l - 1] + count[l - 1]) << 1 }
    return lengths.map { l in
      guard l > 0 else { return (0, 0) }
      var code = next[l], reversed = 0
      next[l] += 1
      for _ in 0..<l { reversed = reversed << 1 | code & 1; code >>= 1 }
      return (reversed, l)
    }
  }
}

extension Data {
  mutating func appendLE16(_ v: UInt16) { append(contentsOf: [UInt8(v & 255), UInt8(v >> 8)]) }
  mutating func appendLE32(_ v: UInt32) { for s in [0, 8, 16, 24] { append(UInt8(v >> UInt32(s) & 255)) } }
  mutating func appendBE32(_ v: UInt32) { for s in [24, 16, 8, 0] { append(UInt8(v >> UInt32(s) & 255)) } }
}
