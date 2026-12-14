import Foundation

#if canImport(UIKit) && !os(watchOS)
    import UIKit
#endif
#if canImport(Network)
    import Network
#endif

/// What the client needs to hear from the app and the system: the app going
/// to the background or the foreground, and the network coming back.
protocol Hooks: Sendable {
    var inForeground: Bool { get }
    func onBackground(_ action: @escaping @Sendable () -> Void)
    func onForeground(_ action: @escaping @Sendable () -> Void)
    func onOnline(_ action: @escaping @Sendable () -> Void)
    /// Runs `work` so that it may finish after the app went to the
    /// background (a background task on iOS). `work` calls `done` at the end.
    func whileInBackground(_ work: @escaping @Sendable (_ done: @escaping @Sendable () -> Void) -> Void)
}

/// A fake for tests: call background(), foreground(), online() by hand.
final class ManualHooks: Hooks, @unchecked Sendable {
    private let lock = NSLock()
    private var backgroundActions: [@Sendable () -> Void] = []
    private var foregroundActions: [@Sendable () -> Void] = []
    private var onlineActions: [@Sendable () -> Void] = []
    private var foreground = true

    init(inForeground: Bool = true) { foreground = inForeground }

    var inForeground: Bool { lock.withLock { foreground } }
    func onBackground(_ action: @escaping @Sendable () -> Void) { lock.withLock { backgroundActions.append(action) } }
    func onForeground(_ action: @escaping @Sendable () -> Void) { lock.withLock { foregroundActions.append(action) } }
    func onOnline(_ action: @escaping @Sendable () -> Void) { lock.withLock { onlineActions.append(action) } }
    func whileInBackground(_ work: @escaping @Sendable (_ done: @escaping @Sendable () -> Void) -> Void) {
        work {}
    }

    func background() {
        let fns = lock.withLock {
            foreground = false
            return backgroundActions
        }
        fns.forEach { $0() }
    }

    func toForeground() {
        let fns = lock.withLock {
            foreground = true
            return foregroundActions
        }
        fns.forEach { $0() }
    }

    func online() { lock.withLock { onlineActions }.forEach { $0() } }
}

/// The app's lifecycle from UIApplication's notifications, the network from
/// NWPathMonitor (which also tells the context wifi or cellular).
final class SystemHooks: Hooks, @unchecked Sendable {
    private let lock = NSLock()
    private var backgroundActions: [@Sendable () -> Void] = []
    private var foregroundActions: [@Sendable () -> Void] = []
    private var onlineActions: [@Sendable () -> Void] = []
    private var foreground = true
    private var observers: [NSObjectProtocol] = []
    #if canImport(Network)
        private let monitor = NWPathMonitor()
        private var satisfied = true
        private(set) var network: (wifi: Bool, cellular: Bool)?
    #endif

    init() {
        #if canImport(UIKit) && !os(watchOS)
            // UIApplication's notification names, spelled out: the constants are
            // main-actor isolated in Swift 6, and this may run on any thread.
            let center = NotificationCenter.default
            let background = Notification.Name("UIApplicationDidEnterBackgroundNotification")
            let foreground = Notification.Name("UIApplicationWillEnterForegroundNotification")
            observers.append(
                center.addObserver(forName: background, object: nil, queue: nil) { [weak self] _ in
                    self?.changed(foreground: false)
                })
            observers.append(
                center.addObserver(forName: foreground, object: nil, queue: nil) { [weak self] _ in
                    self?.changed(foreground: true)
                })
        #endif
        #if canImport(Network)
            monitor.pathUpdateHandler = { [weak self] path in self?.path(path) }
            monitor.start(queue: DispatchQueue(label: "am.dynamic.analytics.network"))
        #endif
    }

    var inForeground: Bool { lock.withLock { foreground } }
    func onBackground(_ action: @escaping @Sendable () -> Void) { lock.withLock { backgroundActions.append(action) } }
    func onForeground(_ action: @escaping @Sendable () -> Void) { lock.withLock { foregroundActions.append(action) } }
    func onOnline(_ action: @escaping @Sendable () -> Void) { lock.withLock { onlineActions.append(action) } }

    func whileInBackground(_ work: @escaping @Sendable (_ done: @escaping @Sendable () -> Void) -> Void) {
        #if canImport(UIKit) && !os(watchOS)
            // Background tasks are begun on the main thread; iOS gives about 30 s.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let box = TaskBox()
                    box.id = UIApplication.shared.beginBackgroundTask(withName: "am.dynamic.analytics.flush") {
                        MainActor.assumeIsolated { box.end() }  // iOS calls this on the main thread
                    }
                    work { DispatchQueue.main.async { MainActor.assumeIsolated { box.end() } } }
                }
            }
        #else
            work {}
        #endif
    }

    private func changed(foreground now: Bool) {
        let fns = lock.withLock {
            foreground = now
            return now ? foregroundActions : backgroundActions
        }
        fns.forEach { $0() }
    }

    #if canImport(Network)
        private func path(_ path: NWPath) {
            let ok = path.status == .satisfied
            let fns: [@Sendable () -> Void] = lock.withLock {
                network = ok ? (path.usesInterfaceType(.wifi), path.usesInterfaceType(.cellular)) : nil
                defer { satisfied = ok }
                return ok && !satisfied ? onlineActions : []
            }
            fns.forEach { $0() }
        }

        /// wifi / cellular for the event context (nil when offline or unknown).
        var networkContext: JSONValue? {
            lock.withLock { network.map { ["wifi": .bool($0.wifi), "cellular": .bool($0.cellular)] } }
        }
    #endif
}

#if canImport(UIKit) && !os(watchOS)
    /// A background task's ID, ended once (by the work or by iOS).
    @MainActor private final class TaskBox {
        var id: UIBackgroundTaskIdentifier = .invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
#endif
