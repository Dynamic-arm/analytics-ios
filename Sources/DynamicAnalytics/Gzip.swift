import Foundation

/// Bodies under this many bytes are not worth compressing.
let gzipMinBytes = 1024

/// gzip compresses with Apple's built-in deflate (raw DEFLATE, RFC 1951)
/// and wraps it in the gzip header and trailer (RFC 1952: CRC-32 and size)
/// that the backend reads. Nil where there is no compression API (Linux):
/// the body is then sent as it is.
func gzip(_ data: Data) -> Data? {
    #if canImport(Darwin)
        guard let deflated = try? (data as NSData).compressed(using: .zlib) as Data else { return nil }
        var out = Data([0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff])
        out.append(deflated)
        var crc = crc32(data).littleEndian
        var size = UInt32(truncatingIfNeeded: data.count).littleEndian
        withUnsafeBytes(of: &crc) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        return out
    #else
        return nil
    #endif
}

private let crcTable: [UInt32] = (0..<256).map { n in
    var c = UInt32(n)
    for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    return c
}

/// CRC-32 (the gzip trailer's), as zlib computes it.
func crc32(_ data: Data) -> UInt32 {
    var c: UInt32 = 0xFFFF_FFFF
    for byte in data { c = crcTable[Int((c ^ UInt32(byte)) & 0xff)] ^ (c >> 8) }
    return c ^ 0xFFFF_FFFF
}
