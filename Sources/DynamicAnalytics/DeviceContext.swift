import Foundation

#if canImport(UIKit)
    import UIKit
#endif

/// Builds each event's context.
protocol ContextProvider: Sendable {
    func context() -> Properties
}

let libraryName = "ios-sdk"
let libraryVersion = "0.1.0"

func library() -> JSONValue { ["name": .string(libraryName), "version": .string(libraryVersion)] }

/// The app (from its Info.plist), the device and the OS are read once; the
/// locale and time zone for every event. Nothing here needs the main
/// thread: the model comes from the system (utsname), the screen size is
/// read once on the main thread when setup runs there.
final class DeviceContextProvider: ContextProvider, @unchecked Sendable {
    private let fixed: Properties
    private let network: @Sendable () -> JSONValue?

    /// `network`: wifi / cellular now (from NWPathMonitor), or nil.
    init(bundle: Bundle = .main, network: @escaping @Sendable () -> JSONValue? = { nil }) {
        self.network = network
        var app: Properties = [:]
        let info = bundle.infoDictionary ?? [:]
        if let v = info["CFBundleShortVersionString"] as? String { app["version"] = .string(String(v.prefix(64))) }
        if let b = info["CFBundleVersion"] as? String { app["build"] = .string(String(b.prefix(64))) }
        if let id = bundle.bundleIdentifier { app["namespace"] = .string(String(id.prefix(255))) }
        if let name = (info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String {
            app["name"] = .string(String(name.prefix(255)))
        }
        let model = Self.machine()
        var fixed: Properties = [
            "library": library(),
            "platform": "ios",
            "app": .object(app),
            "device": [
                "type": .string(model.hasPrefix("iPad") ? "tablet" : "mobile"),
                "manufacturer": "Apple",
                "model": .string(String(model.prefix(64))),
            ],
            "os": ["name": .string(Self.osName(model)), "version": .string(Self.osVersion())],
        ]
        if let screen = Self.screen() { fixed["screen"] = screen }
        self.fixed = fixed
    }

    func context() -> Properties {
        var ctx = fixed
        ctx["locale"] = .string(Locale.current.identifier.replacingOccurrences(of: "_", with: "-"))
        ctx["timezone"] = .string(TimeZone.current.identifier)
        if let net = network() { ctx["network"] = net }
        return ctx
    }

    /// The hardware model, such as iPhone16,2 (the simulator's own on a simulator).
    static func machine() -> String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim }
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { raw in
            String(bytes: raw.prefix(while: { $0 != 0 }), encoding: .utf8) ?? "unknown"
        }
    }

    static func osName(_ model: String) -> String {
        #if os(iOS)
            return model.hasPrefix("iPad") ? "iPadOS" : "iOS"
        #elseif os(macOS)
            return "macOS"
        #else
            return "Linux"
        #endif
    }

    static func osVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion > 0
            ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)"
    }

    /// The screen in pixels, when called on the main thread (UIScreen is main-thread only).
    static func screen() -> JSONValue? {
        #if canImport(UIKit) && !os(watchOS)
            guard Thread.isMainThread else { return nil }
            return MainActor.assumeIsolated {
                let s = UIScreen.main
                return [
                    "width": .int(Int(s.nativeBounds.width)), "height": .int(Int(s.nativeBounds.height)),
                    "density": .double(Double(s.nativeScale)),
                ]
            }
        #else
            return nil
        #endif
    }
}
