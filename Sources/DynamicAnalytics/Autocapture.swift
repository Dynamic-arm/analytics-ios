import Foundation

/// Which automatic events are on (all, by default). The remote config can
/// turn kinds off too, by the keys in brackets.
public struct Autocapture: Sendable, Equatable {
    /// $app_installed, $app_updated, $app_opened, $app_backgrounded ["lifecycle"]
    public var lifecycle: Bool
    /// a screen view for each UIKit view controller that appears ["screen"]
    public var screens: Bool
    /// $deep_link_opened, from trackDeepLink / .trackDeepLinks() ["deep_link"]
    public var deepLinks: Bool
    /// $click on UIKit controls ["click"]
    public var clicks: Bool
    /// $crash for crashes and hangs, from MetricKit ["crash"]
    public var crashes: Bool

    public init(
        lifecycle: Bool = true, screens: Bool = true, deepLinks: Bool = true, clicks: Bool = true, crashes: Bool = true
    ) {
        self.lifecycle = lifecycle
        self.screens = screens
        self.deepLinks = deepLinks
        self.clicks = clicks
        self.crashes = crashes
    }

    /// No automatic events.
    public static let none = Autocapture(
        lifecycle: false, screens: false, deepLinks: false, clicks: false, crashes: false)

    var any: Bool { lifecycle || screens || deepLinks || clicks || crashes }

    func allows(_ kind: String) -> Bool {
        switch kind {
        case "lifecycle": lifecycle
        case "screen": screens
        case "deep_link": deepLinks
        case "click": clicks
        case "crash": crashes
        default: false
        }
    }
}

/// What automatic events need from the client.
protocol AutocaptureHost: Sendable {
    /// On in the setup options and in the remote config.
    func enabled(_ kind: String) -> Bool
    /// Queues a $ event; `timestamp` when it happened earlier (a crash),
    /// `campaign` for context.campaign.
    func capture(_ event: String, properties: Properties, timestamp: Date?, campaign: Properties?)
    func screen(_ name: String, properties: Properties)
    /// Runs `action` when the app goes to the background, before the flush.
    func beforeBackground(_ action: @escaping @Sendable () -> Void)
    /// Runs `action` with the device's storage (for the automatic events'
    /// notes: version, build) once storing is allowed: now, or when consent
    /// is given; never while denied or memory only.
    func whenStored(_ action: @escaping @Sendable (KeyValueStore) -> Void)
}

/// The campaign in a link: its utm_* parameters, as context.campaign.
func campaign(from url: URL) -> Properties? {
    guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
    let names = [
        "utm_source": "source", "utm_medium": "medium", "utm_campaign": "name", "utm_term": "term",
        "utm_content": "content",
    ]
    var out: Properties = [:]
    for item in items {
        guard let key = names[item.name], let value = item.value, !value.isEmpty else { continue }
        out[key] = .string(String(value.prefix(255)))
    }
    return out.isEmpty ? nil : out
}

/// A UIKit view controller's screen name: its title, else its class name
/// without "ViewController" / "Controller"; nil for containers and the
/// system's own (navigation, tabs, SwiftUI hosting, alerts, keyboards).
func screenName(className: String, title: String?) -> String? {
    let bare = className.components(separatedBy: ".").last ?? className
    let skipped = ["UI", "_", "SFSafari", "PU", "CN", "MF", "SK"]
    if skipped.contains(where: { bare.hasPrefix($0) }) || bare.contains("HostingController") { return nil }
    if let title, !title.trimmingCharacters(in: .whitespaces).isEmpty { return String(title.prefix(255)) }
    for suffix in ["ViewController", "Controller"] where bare.hasSuffix(suffix) && bare.count > suffix.count {
        return String(bare.dropLast(suffix.count))
    }
    return bare
}

/// What a tapped control shows (never what is typed into a field).
struct Tap: Sendable {
    var viewClass: String
    var identifier: String?
    var text: String?
    var label: String?
    var screen: String?

    var properties: Properties {
        var props: Properties = ["$view_class": .string(viewClass)]
        if let identifier, !identifier.isEmpty { props["$view_id"] = .string(String(identifier.prefix(255))) }
        let shown = (text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !shown.isEmpty { props["$text"] = .string(String(shown.prefix(255))) }
        if let label, !label.isEmpty { props["$description"] = .string(String(label.prefix(255))) }
        if let screen { props["$screen"] = .string(screen) }
        return props
    }
}

/// A crash or hang as MetricKit reports it on the next launch.
struct CrashReport: Sendable {
    enum Kind: String, Sendable { case crash, hang }
    var kind: Kind
    var time: Date
    var exceptionType: Int?
    var signal: Int?
    var reason: String?
    var hangSeconds: Double?
    var stack: String?

    var properties: Properties {
        var props: Properties = ["$error_type": .string(kind.rawValue), "$fatal": .bool(kind == .crash)]
        var name: [String] = []
        if let exceptionType { name.append(Self.exceptionNames[exceptionType] ?? "exception \(exceptionType)") }
        if let signal { name.append("(\(Self.signalNames[signal] ?? "signal \(signal)"))") }
        if !name.isEmpty { props["$error_name"] = .string(name.joined(separator: " ")) }
        if let reason, !reason.isEmpty {
            props["$message"] = .string(String(reason.prefix(1000)))
        } else if let hangSeconds {
            props["$message"] = .string(String(format: "The main thread did not respond for %.1f s", hangSeconds))
        }
        if let hangSeconds { props["$hang_seconds"] = .double((hangSeconds * 10).rounded() / 10) }
        if let stack { props["$stack"] = .string(String(stack.prefix(4000))) }
        return props
    }

    /// Mach exception types (mach/exception_types.h).
    static let exceptionNames = [
        1: "EXC_BAD_ACCESS", 2: "EXC_BAD_INSTRUCTION", 3: "EXC_ARITHMETIC", 5: "EXC_SOFTWARE", 6: "EXC_BREAKPOINT",
        10: "EXC_CRASH", 11: "EXC_RESOURCE", 12: "EXC_GUARD",
    ]
    static let signalNames = [
        4: "SIGILL", 5: "SIGTRAP", 6: "SIGABRT", 8: "SIGFPE", 9: "SIGKILL", 10: "SIGBUS", 11: "SIGSEGV",
    ]
}

/// The automatic events every platform shares: install, update, open and
/// background. Apple's own sources (screens, taps, crashes) feed `host`
/// through `AppleAutocapture`.
final class LifecycleCapture: @unchecked Sendable {
    private let host: AutocaptureHost
    private let version: String?
    private let build: String?
    private let lock = NSLock()
    private var coldStart = true

    static let keyBuild = "app_build"
    static let keyVersion = "app_version"

    init(host: AutocaptureHost, bundle: Bundle = .main) {
        self.host = host
        version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String
        build = bundle.infoDictionary?["CFBundleVersion"] as? String
    }

    init(host: AutocaptureHost, version: String?, build: String?) {
        self.host = host
        self.version = version
        self.build = build
    }

    private var versionProperties: Properties {
        var props: Properties = [:]
        if let version { props["$version"] = .string(version) }
        if let build { props["$build"] = .string(build) }
        return props
    }

    /// At launch: installed or updated (from the build seen last time), then
    /// opened (a cold start).
    func start(hooks: Hooks) {
        // Install and update need what the last launch noted: they wait for
        // storage (consent).
        host.whenStored { store in if self.host.enabled("lifecycle") { self.installOrUpdate(store) } }
        opened()
        // The handlers keep this object alive (nothing else holds it), for
        // as long as the app runs.
        hooks.onForeground { self.opened() }
        host.beforeBackground {
            guard self.host.enabled("lifecycle") else { return }
            self.host.capture("$app_backgrounded", properties: [:], timestamp: nil, campaign: nil)
        }
    }

    func installOrUpdate(_ store: KeyValueStore) {
        guard let build else { return }
        let lastBuild = store.get(Self.keyBuild)
        let lastVersion = store.get(Self.keyVersion)
        store.set(Self.keyBuild, build)
        if let version { store.set(Self.keyVersion, version) }
        if lastBuild == nil {
            host.capture("$app_installed", properties: versionProperties, timestamp: nil, campaign: nil)
        } else if lastBuild != build {
            var props = versionProperties
            props["$previous_build"] = .string(lastBuild ?? "")
            if let lastVersion { props["$previous_version"] = .string(lastVersion) }
            host.capture("$app_updated", properties: props, timestamp: nil, campaign: nil)
        }
    }

    func opened() {
        let cold = lock.withLock {
            defer { coldStart = false }
            return coldStart
        }
        guard host.enabled("lifecycle") else { return }
        var props = versionProperties
        props["$cold_start"] = .bool(cold)
        host.capture("$app_opened", properties: props, timestamp: nil, campaign: nil)
    }
}
