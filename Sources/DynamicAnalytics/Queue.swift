import Foundation

/// One queued event, ready to send: its message_id, its JSON, and the name
/// the remote config's blocked_events can match (a track event's name, or
/// the call type).
public struct QueuedEvent: Sendable, Equatable {
    public let id: String
    public let json: Data
    public let name: String

    public init(id: String, json: Data, name: String) {
        self.id = id
        self.json = json
        self.name = name
    }
}

/// Keeps queued events across launches, so events tracked offline or just
/// before the app was killed are sent later. The SDK's working queue is in
/// memory; a QueueStore mirrors it. Called on the SDK's queue only (a crash
/// report in I2 is the one exception).
public protocol QueueStore: Sendable {
    /// The events left by earlier launches, oldest first.
    func load() -> [QueuedEvent]
    func add(_ events: [QueuedEvent])
    func remove(_ ids: [String])
    func clear()
}

/// The most events kept in memory and in storage; older ones go first.
let maxQueued = 1000

public final class MemoryQueue: QueueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String: QueuedEvent] = [:]

    public init() {}

    public func load() -> [QueuedEvent] { lock.withLock { events.values.sorted { $0.id < $1.id } } }
    public func add(_ events: [QueuedEvent]) { lock.withLock { for e in events { self.events[e.id] = e } } }
    public func remove(_ ids: [String]) { lock.withLock { for id in ids { events.removeValue(forKey: id) } } }
    public func clear() { lock.withLock { events.removeAll() } }
}

/// One file per event in a folder of the app's Application Support (not
/// backed up: excluded from iCloud backups), named by message_id (UUID v7,
/// so the names sort by time). Each write is atomic: a crash leaves no half
/// event. A failing disk leaves events in memory only.
final class FileQueue: QueueStore, @unchecked Sendable {
    let folder: URL
    private let files = FileManager.default

    init(folder: URL) {
        self.folder = folder
    }

    /// <Application Support>/am.dynamic.analytics/<write key>/events
    static func forKey(_ writeKey: String) -> FileQueue {
        let base =
            (try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        let safe = writeKey.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        return FileQueue(folder: base.appendingPathComponent("am.dynamic.analytics/\(safe)/events", isDirectory: true))
    }

    func load() -> [QueuedEvent] {
        guard let names = try? files.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.filter { $0.hasSuffix(".json") }.sorted().prefix(maxQueued).compactMap { file in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else { return nil }
            // The first line is the name blocked_events can match, the rest the event.
            guard let newline = data.firstIndex(of: 0x0A) else { return nil }
            let name = String(bytes: data[data.startIndex..<newline], encoding: .utf8) ?? ""
            return QueuedEvent(id: String(file.dropLast(5)), json: Data(data[(newline + 1)...]), name: name)
        }
    }

    func add(_ events: [QueuedEvent]) {
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            #if os(iOS) || os(macOS)
                var dir = folder.deletingLastPathComponent()
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? dir.setResourceValues(values)
            #endif
            for e in events {
                var data = Data(e.name.utf8)
                data.append(0x0A)
                data.append(e.json)
                try data.write(to: folder.appendingPathComponent("\(e.id).json"), options: .atomic)
            }
        } catch {
            Log.warn("the event queue could not be stored: \(error)")
        }
    }

    func remove(_ ids: [String]) {
        for id in ids { try? files.removeItem(at: folder.appendingPathComponent("\(id).json")) }
    }

    func clear() {
        try? files.removeItem(at: folder)
    }
}
