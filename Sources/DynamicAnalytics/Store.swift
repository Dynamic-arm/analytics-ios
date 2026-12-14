import Foundation

/// Where the SDK keeps small values that must survive a restart: IDs and
/// the opt-out.
public protocol KeyValueStore: Sendable {
    func get(_ key: String) -> String?
    func set(_ key: String, _ value: String)
    func remove(_ key: String)
}

public final class MemoryStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: [String: String] = [:]

    public init() {}

    public func get(_ key: String) -> String? { lock.withLock { data[key] } }
    public func set(_ key: String, _ value: String) { lock.withLock { data[key] = value } }
    public func remove(_ key: String) { _ = lock.withLock { data.removeValue(forKey: key) } }
}

/// UserDefaults in its own suite (not the Keychain: IDs must not survive
/// the app being deleted). UserDefaults is safe to use from any thread.
final class DefaultsStore: KeyValueStore, @unchecked Sendable {
    private let defaults: UserDefaults

    init(suite: String) {
        defaults = UserDefaults(suiteName: suite) ?? .standard
    }

    func get(_ key: String) -> String? { defaults.string(forKey: key) }
    func set(_ key: String, _ value: String) { defaults.set(value, forKey: key) }
    func remove(_ key: String) { defaults.removeObject(forKey: key) }
}
