import Foundation

public let defaultAPIHost = "https://analytics.dynamic.am"

public struct Options: Sendable {
    /// The backend's base URL.
    public var apiHost: String
    /// Events per batch, and the longest wait before a batch is sent. The
    /// remote config overrides both.
    public var flushAt: Int
    public var flushInterval: TimeInterval
    /// Plugins run in order on every event before it is queued.
    public var plugins: [Plugin]
    /// false: do not fetch GET /v1/config (the defaults and the options
    /// above apply).
    public var remoteConfig: Bool
    /// Automatic events, each kind switchable (`.none`: none). The remote
    /// config can turn kinds off too.
    public var autocapture: Autocapture
    /// Consent from the app's consent screen (see `Consent`); nil when the
    /// app does not ask (the same as `.granted`, without context.consent).
    public var consent: Consent?
    /// `.memory`: nothing is kept on the device (see `Persistence`).
    public var persistence: Persistence

    public init(
        apiHost: String = defaultAPIHost, flushAt: Int = 20, flushInterval: TimeInterval = 10,
        plugins: [Plugin] = [], remoteConfig: Bool = true, autocapture: Autocapture = Autocapture(),
        consent: Consent? = nil, persistence: Persistence = .device
    ) {
        self.apiHost = apiHost
        self.flushAt = flushAt
        self.flushInterval = flushInterval
        self.plugins = plugins
        self.remoteConfig = remoteConfig
        self.autocapture = autocapture
        self.consent = consent
        self.persistence = persistence
    }
}

/// The user's choice from the app's consent screen. `.granted`: normal.
/// `.pending`: events are kept in memory; nothing is sent or stored until
/// `setConsent(.granted)`. `.denied`: nothing is collected, sent or stored,
/// and what the SDK stored before is removed (not the opt-out).
public enum Consent: String, Sendable { case granted, pending, denied }

/// Where the SDK keeps IDs and queued events. `.device`: UserDefaults and
/// files in Application Support. `.memory`: nowhere on the device; the
/// anonymous ID lasts one launch and unsent events are lost when the app is
/// killed.
public enum Persistence: String, Sendable { case device, memory }

/// Starts the SDK: `DynamicAnalytics.setup(writeKey: "dwk_...")`.
public enum DynamicAnalytics {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var instance: Analytics?

    /// The client made by setup, or nil before it.
    public static var shared: Analytics? { lock.withLock { instance } }

    /// Makes the client once; later calls return the same one. Call it when
    /// the app starts (the App's init, or application(_:didFinishLaunchingWithOptions:)).
    @discardableResult
    public static func setup(writeKey: String, options: Options = Options()) -> Analytics {
        lock.withLock {
            if let instance { return instance }
            let hooks = SystemHooks()
            #if canImport(Network)
                let network: @Sendable () -> JSONValue? = { hooks.networkContext }
            #else
                let network: @Sendable () -> JSONValue? = { nil }
            #endif
            let client = Analytics(
                writeKey: writeKey,
                options: options,
                store: DefaultsStore(suite: "am.dynamic.analytics"),
                transport: URLSessionTransport(apiHost: options.apiHost, writeKey: writeKey),
                contextProvider: DeviceContextProvider(network: network),
                queueStore: FileQueue.forKey(writeKey),
                hooks: hooks
            )
            if options.autocapture.any { startAutocapture(client, hooks: hooks) }
            instance = client
            return client
        }
    }
}

/// Starts the automatic events: lifecycle everywhere; screens, taps (UIKit,
/// on the main thread) and crashes (MetricKit) on iOS.
private func startAutocapture(_ client: Analytics, hooks: Hooks) {
    let host = client.autocaptureHost
    LifecycleCapture(host: host).start(hooks: hooks)
    #if canImport(UIKit) && os(iOS)
        DispatchQueue.main.async { MainActor.assumeIsolated { AppleAutocapture.install(host) } }
    #endif
    #if canImport(MetricKit) && os(iOS)
        CrashReporter.install(host)
    #endif
}

/// The client. Calls are cheap and safe from any thread: an event is built
/// on the caller's thread (its time, IDs and context are those of the call),
/// then queued, stored and sent on the SDK's own serial queue, which owns
/// the queue.
public final class Analytics: @unchecked Sendable {
    public let writeKey: String
    /// The device's UserDefaults (or the test's store): not read or
    /// written before storing is allowed, except for the opt-out.
    let store: KeyValueStore
    let transport: Transport
    let contextProvider: ContextProvider
    let queueStore: QueueStore
    let hooks: Hooks
    let now: @Sendable () -> Date
    let random: @Sendable () -> Double

    let idLock = NSLock()
    let state = NSLock()  // guards the values below, read from any thread
    var config: RemoteConfig?
    var flushAt: Int
    var flushInterval: TimeInterval
    var plugins: [Plugin]
    // Privacy (under `state`): the opt-out lives in `prefs` (the device even
    // before consent: keeping a no needs no yes; memory when `.memory`). IDs
    // and the cached config live in `ids`, queued events in `persist`:
    // memory until storing is allowed, then `store` and `queueStore`.
    var consent: Consent
    var consentGiven: Bool
    let memoryOnly: Bool
    let prefs: KeyValueStore
    var ids: KeyValueStore = MemoryStore()
    var attached = false
    var resetBeforeAttach = false
    var rename: (from: String, to: String)?
    var storageReady: [@Sendable (KeyValueStore) -> Void] = []
    var beforeBackground: [@Sendable () -> Void] = []
    let autocaptureOptions: Autocapture
    var count = 0
    var stopped = false

    let work = DispatchQueue(label: "am.dynamic.analytics")
    // On `work` only: the queue (oldest first), the batch timer, and after a
    // failed send how many in a row and when to try again. A wait the
    // backend asked for (Retry-After) is kept even by flush().
    var queue: [QueuedEvent] = []
    var persist: QueueStore = MemoryQueue()
    var queueAttached = false
    var timer: DispatchWorkItem?
    var failures = 0
    var retryAt = Date.distantPast
    var serverRetryAt = Date.distantPast

    init(
        writeKey: String,
        options: Options,
        store: KeyValueStore,
        transport: Transport,
        contextProvider: ContextProvider,
        queueStore: QueueStore = MemoryQueue(),
        hooks: Hooks = ManualHooks(),
        now: @escaping @Sendable () -> Date = { Date() },
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }
    ) {
        self.writeKey = writeKey
        self.store = store
        self.transport = transport
        self.contextProvider = contextProvider
        self.queueStore = queueStore
        self.hooks = hooks
        self.now = now
        self.random = random
        flushAt = min(max(options.flushAt, 1), Limits.batchEvents)
        flushInterval = min(max(options.flushInterval, 1), 300)
        plugins = options.plugins
        autocaptureOptions = options.autocapture

        consent = options.consent ?? .granted
        consentGiven = options.consent != nil
        memoryOnly = options.persistence == .memory
        prefs = memoryOnly ? MemoryStore() : store

        // Denied: remove what an earlier launch stored. Otherwise move to the
        // device's storage when allowed (now, or when consent is given).
        if consent == .denied {
            sdk { self.clearStored() }
        } else if attachIDs() {
            sdk { self.attachQueue() }
        }
        if options.remoteConfig {
            sdk { self.refreshConfig() }
            scheduleConfig()
        }
        // Going to the background may be the last chance to send: flush in a
        // background task, so iOS lets the requests finish.
        hooks.onBackground { [weak self] in
            guard let self else { return }
            self.state.withLock { self.beforeBackground }.forEach { $0() }  // $app_backgrounded goes with this flush
            self.hooks.whileInBackground { done in
                self.sdk(
                    {
                        self.retryAt = .distantPast
                        self.sendAll()
                        done()
                    }, orElse: { done() })
            }
        }
        hooks.onOnline { [weak self] in
            guard let self else { return }
            self.sdk {
                self.failures = 0
                self.retryAt = .distantPast
                self.sendAll()
            }
        }
    }

    // MARK: - Public API

    /// Records something the user did, such as "Purchase Completed".
    public func track(_ event: String, properties: Properties? = nil) {
        guard Rules.validEventName(event) else {
            Log.warn("track: \"\(event)\" is not an event name (1 to 255 characters, not starting with $)")
            return
        }
        enqueue(["type": "track", "event": .string(event), "properties": properties.map(JSONValue.object)])
    }

    /// Says who the user is (their ID in the app) and sets person
    /// properties. Without a user ID it sets properties on the anonymous user.
    public func identify(_ userID: String? = nil, traits: Properties? = nil) {
        if let userID {
            guard Rules.validID(userID) else {
                Log.warn("identify: \"\(userID)\" is not a user ID")
                return
            }
            currentIDs.set(Keys.user, userID)
        }
        enqueue(["type": "identify", "traits": traits.map(JSONValue.object)])
    }

    /// Records a screen view.
    public func screen(_ name: String, properties: Properties? = nil) {
        guard !name.isEmpty else {
            Log.warn("screen: a screen name is required")
            return
        }
        enqueue(["type": "screen", "name": .string(name), "properties": properties.map(JSONValue.object)])
    }

    /// Puts the user in an account or company and sets its properties.
    public func group(_ groupID: String, traits: Properties? = nil) {
        guard Rules.validID(groupID) else {
            Log.warn("group: \"\(groupID)\" is not a group ID")
            return
        }
        enqueue(["type": "group", "group_id": .string(groupID), "traits": traits.map(JSONValue.object)])
    }

    /// Merges the current ID (or previousID) into a new user ID.
    public func alias(_ userID: String, previousID: String? = nil) {
        let previous = previousID ?? self.userID ?? anonymousID
        guard Rules.validID(userID), Rules.validID(previous) else {
            Log.warn("alias: a user ID and a previous ID are required")
            return
        }
        currentIDs.set(Keys.user, userID)
        enqueue(["type": "alias", "previous_id": .string(previous)], user: userID)
    }

    /// Forgets the user (sign out): a new anonymous ID starts.
    public func reset() {
        idLock.withLock {
            let ids = currentIDs
            ids.remove(Keys.user)
            ids.remove(Keys.anon)
            state.withLock { if !attached { resetBeforeAttach = true } }
        }
    }

    /// Stops (true) or resumes (false) sending; queued events are dropped
    /// when opting out. Kept across launches.
    public func setOptOut(_ optOut: Bool) {
        if optOut {
            prefs.set(Keys.optOut, "1")
            sdk { self.dropQueue() }
        } else {
            prefs.remove(Keys.optOut)
            sdk { self.refreshConfig() }
        }
    }

    public var optedOut: Bool { prefs.get(Keys.optOut) == "1" }

    public var anonymousID: String {
        idLock.withLock {
            let ids = currentIDs
            if let id = ids.get(Keys.anon) { return id }
            let id = UUIDv7.make(now: now())
            ids.set(Keys.anon, id)
            return id
        }
    }

    public var userID: String? { currentIDs.get(Keys.user) }

    var currentIDs: KeyValueStore { state.withLock { ids } }

    /// Adds a plugin (see `Plugin`).
    public func use(_ plugin: @escaping Plugin) {
        state.withLock { plugins.append(plugin) }
    }

    /// Whether an automatic event kind is on in the remote config; missing
    /// keys mean on.
    public func autocapture(_ kind: String) -> Bool { state.withLock { config?.autocapture[kind] } != false }

    /// The number of events in the queue (a call's event gets there a moment
    /// later, on the SDK's queue). Never waits for a send.
    public var queued: Int { state.withLock { count } }

    /// Sends every queued event now (on the SDK's queue), unless the backend
    /// asked to wait.
    public func flush() {
        sdk {
            self.retryAt = .distantPast
            self.sendAll()
        }
    }

    /// Stops the client; queued events stay stored for the next launch, and
    /// later calls are ignored.
    public func shutdown() {
        let first = state.withLock {
            defer { stopped = true }
            return !stopped
        }
        guard first else { return }
        work.sync {
            timer?.cancel()
            timer = nil
        }
    }

    /// Records a link that opened the app ($deep_link_opened, with its
    /// utm_* campaign). With SwiftUI, `.trackDeepLinks()` on the root view
    /// calls this; with UIKit, call it from scene(_:openURLContexts:) and
    /// scene(_:continue:) (universal links).
    public func trackDeepLink(_ url: URL, referrer: String? = nil) {
        guard autocaptureHost.enabled("deep_link") else { return }
        var props: Properties = ["$url": .string(String(url.absoluteString.prefix(2048)))]
        if let referrer { props["$referrer"] = .string(referrer) }
        autocaptureHost.capture("$deep_link_opened", properties: props, timestamp: nil, campaign: campaign(from: url))
    }

    /// Sends one of the SDK's own automatic events ($app_opened, ...).
    func capture(_ event: String, properties: Properties = [:]) {
        guard Rules.autocaptured.contains(event) else { return }
        enqueue(["type": "track", "event": .string(event), "properties": .object(properties)])
    }

    /// What automatic events need from the client, without public API.
    var autocaptureHost: AutocaptureHost { Host(client: self) }

    private struct Host: AutocaptureHost {
        let client: Analytics

        func enabled(_ kind: String) -> Bool { client.autocaptureOptions.allows(kind) && client.autocapture(kind) }

        func capture(_ event: String, properties: Properties, timestamp: Date?, campaign: Properties?) {
            guard Rules.autocaptured.contains(event) else { return }
            client.enqueue(
                ["type": "track", "event": .string(event), "properties": .object(properties)], timestamp: timestamp,
                campaign: campaign)
        }

        func screen(_ name: String, properties: Properties) { client.screen(name, properties: properties) }

        func beforeBackground(_ action: @escaping @Sendable () -> Void) {
            client.state.withLock { client.beforeBackground.append(action) }
        }

        func whenStored(_ action: @escaping @Sendable (KeyValueStore) -> Void) {
            client.sdk {
                if client.queueAttached {
                    action(client.store)
                } else {
                    client.state.withLock { client.storageReady.append(action) }
                }
            }
        }
    }

    /// flush for tests: returns once the send is done.
    func flushAndWait() {
        guard !isStopped else { return }
        work.sync {
            retryAt = .distantPast
            sendAll()
        }
    }

    /// Waits for the SDK's queue to finish what was asked of it (tests).
    func idle() {
        guard !isStopped else { return }
        work.sync {}
    }

    // MARK: - Queue

    var isStopped: Bool { state.withLock { stopped } }

    /// Runs a task on the SDK's queue, or `orElse` once shut down: a late
    /// call never reaches a stopped client.
    func sdk(_ task: @escaping @Sendable () -> Void, orElse: @escaping @Sendable () -> Void = {}) {
        guard !isStopped else { return orElse() }
        work.async { [weak self] in
            guard let self, !self.isStopped else { return orElse() }
            task()
        }
    }

    /// Builds the event on the caller's thread and hands it to the SDK's queue.
    /// `timestamp`: when it happened, if earlier (a crash). `campaign`: for
    /// context.campaign (a deep link's).
    func enqueue(
        _ fields: [String: JSONValue?], user: String? = nil, timestamp: Date? = nil, campaign: Properties? = nil
    ) {
        guard collecting() else { return }
        let anon = anonymousID
        guard sampled(anon, rate: state.withLock { config?.sampleRate } ?? 1) else { return }
        let date = timestamp ?? now()
        var event: Properties = [:]
        for (k, v) in fields { if let v { event[k] = v } }
        event["message_id"] = .string(UUIDv7.make(now: date))
        event["timestamp"] = .string(iso(date))
        event["anonymous_id"] = .string(anon)
        if let u = user ?? userID { event["user_id"] = .string(u) }
        var context = contextProvider.context()
        if let campaign { context["campaign"] = .object(campaign) }
        // Sent only once consent is granted, so true whenever it is sent.
        if state.withLock({ consentGiven }) { context["consent"] = ["analytics": true] }
        event["context"] = .object(context)
        sdk { [event] in self.accept(event) }
    }

    func accept(_ original: Properties) {
        guard collecting() else { return }  // opted out or switched off since the call
        var event = original
        for plugin in state.withLock({ plugins }) {
            guard let changed = plugin(event) else { return }
            event = changed
        }
        guard case .string(let id) = event["message_id"], case .string(let type) = event["type"] else { return }
        var name = type
        if type == "track" {
            guard case .string(let n) = event["event"] else { return }
            name = n
        }
        if blocked(name) { return }
        let queued = QueuedEvent(id: id, json: JSONValue.object(event).encoded(), name: name)
        guard queued.json.count <= Limits.eventBytes else {
            Log.warn("\(name): the event is over 32 KB and was dropped")
            return
        }
        queue.append(queued)
        persist.add([queued])
        trim()
        schedule()
    }

    /// A track event's name, or "screen", can be blocked; identity calls never are.
    func blocked(_ name: String) -> Bool {
        !["identify", "group", "alias"].contains(name)
            && state.withLock { config?.blockedEvents.contains(name) } == true
    }

    func loadStored() {
        let stored = persist.load()
        guard !stored.isEmpty else { return }
        guard collecting() else { return persist.clear() }
        let seen = Set(queue.map(\.id))
        queue.insert(contentsOf: stored.filter { !seen.contains($0.id) }.sorted { $0.id < $1.id }, at: 0)
        trim()
        schedule()
    }

    /// Drops the oldest events past `maxQueued`.
    func trim() {
        let over = queue.count - maxQueued
        if over > 0 {
            let gone = queue.prefix(over).map(\.id)
            queue.removeFirst(over)
            persist.remove(gone)
            Log.warn("the queue is full; \(over) old events were dropped")
        }
        counted()
    }

    func counted() {
        let n = queue.count
        state.withLock { count = n }
    }

    func dropQueue() {
        queue.removeAll()
        counted()
        persist.clear()
        timer?.cancel()
        timer = nil
    }

    /// Sends at once when a batch is full, or arms the timer.
    func schedule() {
        counted()
        guard !queue.isEmpty, sendable() else { return }
        let wait = max(retryAt, serverRetryAt).timeIntervalSince(now())
        if wait > 0 {
            arm(wait)
        } else if queue.count >= state.withLock({ flushAt }) {
            sendAll()
        } else if timer == nil {
            arm(state.withLock { flushInterval })
        }
    }

    func arm(_ seconds: TimeInterval) {
        timer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped else { return }
            self.timer = nil
            self.sendAll()
        }
        timer = item
        work.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    /// Sends batches until the queue is empty or a send fails; on `work` only.
    func sendAll() {
        guard !queue.isEmpty, sendable(), serverRetryAt <= now() else { return }
        timer?.cancel()
        timer = nil
        while !queue.isEmpty && sendable() {
            let batch = nextBatch()
            var body = Data(#"{"batch":["#.utf8)
            for (i, e) in batch.enumerated() {
                if i > 0 { body.append(0x2C) }
                body.append(e.json)
            }
            body.append(Data(#"],"sent_at":"\#(iso(now()))"}"#.utf8))
            let res = transport.send(body)
            if !collecting() {
                remove(batch)  // opted out or switched off meanwhile
                return
            }
            if !res.ok && res.retry {
                backOff(res.retryAfter)
                return
            }
            // Sent, or refused for good: either way done with these events.
            if !res.ok {
                Log.warn(
                    "the backend refused \(batch.count) events (a wrong write key, or a bad batch); they were dropped")
            }
            failures = 0
            retryAt = .distantPast
            serverRetryAt = .distantPast
            remove(batch)
        }
        schedule()
    }

    /// The oldest events, at most flushAt of them and 450 KB.
    func nextBatch() -> [QueuedEvent] {
        let most = state.withLock { flushAt }
        var out: [QueuedEvent] = []
        var bytes = 64  // the envelope
        for e in queue {
            if out.count >= most || (!out.isEmpty && bytes + e.json.count + 1 > Limits.batchBytes) { break }
            out.append(e)
            bytes += e.json.count + 1
        }
        return out
    }

    func remove(_ batch: [QueuedEvent]) {
        let done = Set(batch.map(\.id))
        queue.removeAll { done.contains($0.id) }
        persist.remove(Array(done))
        counted()
    }

    /// Waits Retry-After when the backend said, else 1 s doubling up to 5
    /// minutes, with jitter so many devices do not retry together.
    func backOff(_ retryAfter: TimeInterval?) {
        failures += 1
        if let retryAfter {
            serverRetryAt = now().addingTimeInterval(retryAfter)
            arm(retryAfter)
            return
        }
        let base = min(pow(2, Double(min(failures - 1, 20))), 300)
        let wait = base * (0.75 + random() * 0.5)
        retryAt = now().addingTimeInterval(wait)
        arm(wait)
    }

    // MARK: - Config

    /// Every 5 minutes while the app is in the foreground.
    func scheduleConfig() {
        work.asyncAfter(deadline: .now() + 300) { [weak self] in
            guard let self, !self.isStopped else { return }
            if self.hooks.inForeground { self.refreshConfig() }
            self.scheduleConfig()
        }
    }

    /// On the SDK's queue: a failed request keeps the last config.
    func refreshConfig() {
        // Nothing leaves the device without consent or after an opt-out. (A
        // kill switch does not stop this: it is how sending comes back.)
        guard state.withLock({ consent == .granted }), !optedOut else { return }
        guard let c = transport.config() else { return }
        if let json = try? JSONEncoder().encode(c), let text = String(bytes: json, encoding: .utf8) {
            currentIDs.set(Keys.config, text)
        }
        apply(c)
        // The kill switch drops the queue; newly blocked events already queued go.
        guard c.enabled else { return dropQueue() }
        let gone = queue.filter { blocked($0.name) }
        if !gone.isEmpty { remove(gone) }
        schedule()
    }

    func apply(_ c: RemoteConfig) {
        state.withLock {
            config = c
            flushAt = min(max(c.flushAt, 1), Limits.batchEvents)
            flushInterval = min(max(Double(c.flushIntervalMs) / 1000, 1), 300)
        }
    }

    enum Keys {
        static let anon = "anonymous_id"
        static let user = "user_id"
        static let optOut = "opt_out"
        static let config = "config"
    }

    /// The backend's limits: 500 events and 500 KB per batch (kept under,
    /// for the envelope), 32 KB per event.
    private enum Limits {
        static let batchEvents = 500
        static let batchBytes = 450_000
        static let eventBytes = 32 * 1024
    }
}

/// RFC 3339 in UTC with milliseconds, such as 2026-11-27T10:00:00.123Z.
func iso(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    f.timeZone = TimeZone(identifier: "UTC")
    return f.string(from: date)
}
