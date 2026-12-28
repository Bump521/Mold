import Compression
import Foundation

enum Checksum {
  private static let table: [UInt32] = (0..<256).map { n in
    (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
  }
  static func crc32(_ data: Data) -> UInt32 {
    var c: UInt32 = 0xFFFF_FFFF
    data.withUnsafeBytes { for b in $0 { c = table[Int((c ^ UInt32(b)) & 255)] ^ (c >> 8) } }
    return c ^ 0xFFFF_FFFF
  }
  static func adler32(_ data: Data) -> UInt32 {
    var a: UInt32 = 1, b: UInt32 = 0
    data.withUnsafeBytes { for byte in $0 { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 } }
    return b << 16 | a
  }
}

enum Deflate {
  /// Raw deflate, or nil when it wouldn't be smaller.
  static func pack(_ data: Data) -> Data? {
    guard data.count > 16 else { return nil }
    var out = Data(count: data.count)
    let n = out.withUnsafeMutableBytes { o in
      data.withUnsafeBytes { i in
        compression_encode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, data.count, i.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
      }
    }
    return n == 0 ? nil : out.prefix(n)
  }
  static func unpack(_ data: Data, size: Int) -> Data? {
    guard size > 0, !data.isEmpty else { return size == 0 ? Data() : nil }
    var out = Data(count: size)
    let n = out.withUnsafeMutableBytes { o in
      data.withUnsafeBytes { i in
        compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, size, i.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
      }
    }
    return n == size ? out : nil
  }
}

/// Small in-memory ZIP writer for XLSX and EPUB, which need exact layouts.
struct ZipWriter {
  private var body = Data(), directory = Data(), count: UInt16 = 0

  mutating func add(_ name: String, _ data: Data, store: Bool = false) throws {
    let packed = store ? nil : Deflate.pack(data)
    let stored = packed ?? data
    guard body.count + stored.count < 0xFFFF_0000, count < 65000 else { throw Failure("The result is too large for this format. Try another one.") }
    let offset = UInt32(body.count)
    var header = Data()
    header.appendLE16(20); header.appendLE16(0x0800); header.appendLE16(packed == nil ? 0 : 8)
    header.appendLE16(0); header.appendLE16(0x21)  // 1 January 1980
    header.appendLE32(Checksum.crc32(data)); header.appendLE32(UInt32(stored.count)); header.appendLE32(UInt32(data.count))
    header.appendLE16(UInt16(name.utf8.count)); header.appendLE16(0)
    body.appendLE32(0x0403_4B50); body.append(header); body.append(Data(name.utf8)); body.append(stored)
    directory.appendLE32(0x0201_4B50); directory.appendLE16(20); directory.append(header)
    directory.appendLE16(0); directory.appendLE16(0); directory.appendLE16(0); directory.appendLE32(0); directory.appendLE32(offset)
    directory.append(Data(name.utf8))
    count += 1
  }
  mutating func add(_ name: String, _ text: String, store: Bool = false) throws { try add(name, Data(text.utf8), store: store) }

  func finish() -> Data {
    var out = body + directory
    out.appendLE32(0x0605_4B50); out.appendLE16(0); out.appendLE16(0); out.appendLE16(count); out.appendLE16(count)
    out.appendLE32(UInt32(directory.count)); out.appendLE32(UInt32(body.count)); out.appendLE16(0)
    return out
  }
}
