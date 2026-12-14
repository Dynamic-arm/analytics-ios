import Foundation

/// GET /v1/config, as the backend sends it (every field set).
public struct RemoteConfig: Sendable, Equatable, Codable {
    /// false: the kill switch; nothing is collected and the queue is dropped.
    public var enabled = true
    public var flushAt = 20
    public var flushIntervalMs = 10_000
    /// Share of users whose events are sent, decided per anonymous ID.
    public var sampleRate = 1.0
    /// Automatic event kinds switched on or off; missing keys mean on.
    public var autocapture: [String: Bool] = [:]
    /// Event names never sent (a track event's name, or "screen").
    public var blockedEvents: Set<String> = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled
        case flushAt = "flush_at"
        case flushIntervalMs = "flush_interval_ms"
        case sampleRate = "sample_rate"
        case autocapture
        case blockedEvents = "blocked_events"
    }

    /// Keeps the fields that have the right type, with the backend's
    /// defaults for the rest.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        flushAt = min(max((try? c.decode(Int.self, forKey: .flushAt)) ?? 20, 1), 500)
        flushIntervalMs = min(max((try? c.decode(Int.self, forKey: .flushIntervalMs)) ?? 10_000, 1000), 300_000)
        let rate = (try? c.decode(Double.self, forKey: .sampleRate)) ?? 1
        sampleRate = rate.isFinite ? min(max(rate, 0), 1) : 1
        if let auto = try? c.decode([String: JSONValue].self, forKey: .autocapture) {
            autocapture = auto.compactMapValues { if case .bool(let b) = $0 { return b } else { return nil } }
        }
        if let blocked = try? c.decode([JSONValue].self, forKey: .blockedEvents) {
            blockedEvents = Set(blocked.compactMap { if case .string(let s) = $0 { return s } else { return nil } })
        }
    }

    static func parse(_ data: Data) -> RemoteConfig? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data), case .object = value else {
            return nil
        }
        return try? JSONDecoder().decode(RemoteConfig.self, from: data)
    }
}

/// Keeps a stable share of users: the anonymous ID's FNV-1a hash decides, so
/// a user is always in or always out (as in the web and Android SDKs).
func sampled(_ id: String, rate: Double) -> Bool {
    if rate >= 1 { return true }
    if rate <= 0 { return false }
    var hash: UInt32 = 0x811c_9dc5
    for unit in id.utf16 {
        hash ^= UInt32(unit)
        hash = hash &* 0x0100_0193
    }
    return Double(hash) / 4_294_967_296 < rate
}

/// A plugin gets each event before it is queued and returns it (changed or
/// not) or nil to drop it. Plugins run in order on the SDK's queue.
public typealias Plugin = @Sendable (Properties) -> Properties?
