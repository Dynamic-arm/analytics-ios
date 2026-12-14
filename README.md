# Dynamic Analytics for iOS

The iOS SDK for [Dynamic Analytics](https://analytics.dynamic.am): product
analytics with live events, charts, funnels, retention and dashboards. Add
it to your app, and installs, app opens, screens, taps and crashes start
arriving on their own.

- **Automatic events**: installs and updates, app opens, UIKit screens and
  taps, deep links, crashes and hangs (MetricKit).
- **Reliable**: events are batched, gzipped, kept on disk while offline and
  sent when the app goes to the background.
- **Privacy first**: consent modes, opt-out, no IDFA, and a privacy manifest
  (`PrivacyInfo.xcprivacy`) for the App Store's privacy report.
- **Swift 6** with strict concurrency, safe from any thread. iOS 15+, no
  dependencies.

## Install

In Xcode: **File → Add Package Dependencies…**, enter

```
https://github.com/Dynamic-arm/analytics-ios
```

choose **Up to Next Major Version**, and add the `DynamicAnalytics` library
to your app target. Or, in a `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/Dynamic-arm/analytics-ios", from: "0.1.0")
],
targets: [
    .target(name: "MyApp", dependencies: [.product(name: "DynamicAnalytics", package: "analytics-ios")])
]
```

## Quick start

You need your project's **write key** (`dwk_...`), from the project's
install page. It is safe to ship in the app: it can only send events.

```swift
import DynamicAnalytics

// Once, when the app starts (for example in your App's init()).
let analytics = DynamicAnalytics.setup(writeKey: "dwk_...")

analytics.track("Purchase Completed", properties: ["price": 19.99, "currency": "USD"])
analytics.identify("user_123", traits: ["plan": "pro"]) // when someone signs in
analytics.reset() // when they sign out
```

SwiftUI screens and deep links need one modifier each:

```swift
ContentView()
    .trackScreen("Home")
    .trackDeepLinks()
```

The full guide, with consent, privacy labels, automatic events and every
option, is in [docs/integration.md](docs/integration.md). `Example/` holds a
small SwiftUI app that uses every call.

## About this repository

This repository is published from Dynamic's own development repository
on each release; its tags (`0.1.0`, ...) are the SDK's versions. Questions
and problems: open an issue here.

## Licence

MIT, see [LICENSE](LICENSE).
