#if canImport(SwiftUI)
    import Foundation
    import SwiftUI

    extension View {
        /// Records a screen view each time this view appears. SwiftUI screens
        /// are not automatic: put this on each screen's root view.
        public func trackScreen(_ name: String, properties: Properties = [:]) -> some View {
            onAppear { DynamicAnalytics.shared?.screen(name, properties: properties) }
        }

        /// Records links that open the app ($deep_link_opened, with the link's
        /// utm_* campaign): custom URL schemes and universal links. Put it on
        /// the app's root view, once.
        public func trackDeepLinks() -> some View {
            onOpenURL { url in DynamicAnalytics.shared?.trackDeepLink(url) }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { DynamicAnalytics.shared?.trackDeepLink(url) }
                }
        }
    }
#endif
