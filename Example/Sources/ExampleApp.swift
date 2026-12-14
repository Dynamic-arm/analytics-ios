import DynamicAnalytics
import SwiftUI

/// The example app: a button per SDK call, a SwiftUI screen with
/// .trackScreen, a UIKit screen (automatic screen and taps), deep links
/// (dynamicsample://open?utm_source=...) and a crash button.
@main
struct ExampleApp: App {
    init() {
        let key = Bundle.main.object(forInfoDictionaryKey: "DynamicWriteKey") as? String ?? ""
        let host = Bundle.main.object(forInfoDictionaryKey: "DynamicAPIHost") as? String ?? defaultAPIHost
        guard !key.isEmpty else {
            print("No write key: set the build setting DYNAMIC_WRITE_KEY (see project.yml)")
            return
        }
        DynamicAnalytics.setup(writeKey: key, options: Options(apiHost: host))
    }

    var body: some Scene {
        WindowGroup {
            NavigationView { ContentView() }
                .navigationViewStyle(.stack)
                .trackDeepLinks()
        }
    }
}
