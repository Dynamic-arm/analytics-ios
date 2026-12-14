import Foundation

#if canImport(os)
    import os
#endif

/// What the backend refuses, checked before an event is queued, so a bad
/// call is dropped with a warning instead of failing a whole batch later.
/// Kept in line with the web and Android SDKs.
enum Rules {
    /// $defs/id: placeholder values SDK bugs often send.
    static let placeholderIDs: Set<String> = ["null", "undefined", "anonymous", "0", "-1", "none", "nil"]

    /// $defs/autocaptured_event: the only $ names; the SDK sends them itself.
    static let autocaptured: Set<String> = [
        "$app_installed", "$app_updated", "$app_opened", "$app_backgrounded", "$deep_link_opened",
        "$click", "$form_submit", "$scroll_depth", "$redirect", "$error", "$crash", "$web_vitals", "$performance",
    ]

    static func validID(_ id: String?) -> Bool {
        guard let id else { return false }
        return !id.isEmpty && id.count <= 255 && !placeholderIDs.contains(id)
    }

    /// An event name an app may send: 1 to 255 characters, not starting with $.
    static func validEventName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 255 && !name.hasPrefix("$")
    }
}

/// Warnings go to the unified log (subsystem am.dynamic.analytics), or to
/// standard error where there is none (Linux, for the tests).
enum Log {
    #if canImport(os)
        private static let logger = Logger(subsystem: "am.dynamic.analytics", category: "sdk")
    #endif

    static func warn(_ message: String) {
        #if canImport(os)
            logger.warning("\(message, privacy: .public)")
        #else
            FileHandle.standardError.write(Data("[DynamicAnalytics] \(message)\n".utf8))
        #endif
    }
}
