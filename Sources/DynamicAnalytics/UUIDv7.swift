import Foundation

/// UUID version 7 (RFC 9562): a millisecond timestamp, then random bits, so
/// message IDs sort by time. Within one millisecond the 12 bits after the
/// time are a counter (RFC 9562 section 6.2, method 1), so IDs made in the
/// same millisecond keep their order; the time never goes back. As in the
/// web and Android SDKs.
enum UUIDv7 {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastMs: UInt64 = 0
    nonisolated(unsafe) private static var seq: UInt16 = 0

    static func make(now: Date = Date()) -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        let wanted = UInt64(max(0, now.timeIntervalSince1970 * 1000))
        let (ms, counter): (UInt64, UInt16) = lock.withLock {
            var ms = max(wanted, lastMs)
            if ms == lastMs {
                seq += 1
                if seq > 0xfff {  // 4,096 in one millisecond: borrow the next one
                    ms += 1
                    seq = UInt16.random(in: 0..<0x800)
                }
            } else {
                seq = UInt16.random(in: 0..<0x800)  // start low, leaving room to count
            }
            lastMs = ms
            return (ms, seq)
        }
        for i in 0..<6 { bytes[i] = UInt8((ms >> (8 * (5 - UInt64(i)))) & 0xff) }
        bytes[6] = 0x70 | UInt8(counter >> 8)  // version 7 + counter
        bytes[7] = UInt8(counter & 0xff)
        bytes[8] = (bytes[8] & 0x3f) | 0x80  // variant 10
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let parts = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { r in
            String(
                hex[
                    hex.index(
                        hex.startIndex, offsetBy: r.lowerBound)..<hex.index(hex.startIndex, offsetBy: r.upperBound)])
        }
        return parts.joined(separator: "-")
    }
}
