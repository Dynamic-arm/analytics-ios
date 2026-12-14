# Add Dynamic Analytics to an iOS app

This guide takes an app from nothing to events in your dashboard. App
installs and opens, UIKit screens and taps, and crashes are collected on
their own; you add one line for deep links and SwiftUI screens, `identify`
when people sign in, and `track` for the events that matter to your
product.

You need your project's **write key** (`dwk_...`), one of the project's API
keys. It is safe to ship in the app: it can only send events.

Requirements: iOS 15 or newer, Xcode 16 or newer (Swift 6 or 5 mode both
work). No other dependencies.

## 1. Install (Swift Package Manager)

In Xcode: **File → Add Package Dependencies…**, enter

```
https://github.com/Dynamic-arm/analytics-ios
```

choose **Up to Next Major Version** from `0.1.0`, and add the
`DynamicAnalytics` library to your app target.

Or, in a `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/Dynamic-arm/analytics-ios", from: "0.1.0")
],
targets: [
    .target(name: "MyApp", dependencies: [.product(name: "DynamicAnalytics", package: "analytics-ios")])
]
```

CocoaPods is not offered (its trunk became read-only on 2 December 2026).

## 2. Start it

Once, when the app starts. SwiftUI:

```swift
import DynamicAnalytics

@main
struct ShopApp: App {
    init() {
        DynamicAnalytics.setup(writeKey: "YOUR_WRITE_KEY")
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .trackDeepLinks()  // links that open the app
        }
    }
}
```

UIKit: call `DynamicAnalytics.setup(writeKey:)` in
`application(_:didFinishLaunchingWithOptions:)`. Elsewhere, use
`DynamicAnalytics.shared` (or keep the client `setup` returns).

## 3. Check it works

Run the app, then open **Live events** in your project: `$app_installed`,
`$app_opened` and your first screen arrive within seconds (events are sent
every 10 seconds, and when the app goes to the background).

Nothing arrives? Look in Xcode's console (subsystem `am.dynamic.analytics`):

| You see                           | It means                                                |
| --------------------------------- | ------------------------------------------------------- |
| nothing at all                    | `setup` was not called, or consent is pending           |
| `... is not an event name`        | the `track` name is empty or starts with `$`            |
| `the backend refused ... events`  | a wrong write key, or a secret key (`dsk_...`) was used |
| events stay queued (`queued` > 0) | no network: they are kept and sent when it comes back   |

`flush()` sends at once.

## 4. Tell us who people are

When someone signs in or signs up:

```swift
DynamicAnalytics.shared?.identify("user_123", traits: ["email": "ana@example.com", "plan": "pro"])
```

Use your own stable user ID. Everything the person did before signing in
joins their profile. When they sign out, call `reset()`. For companies or
accounts: `group("acme", traits: ["name": "Acme Inc."])`.

## 5. Track what matters

```swift
DynamicAnalytics.shared?.track("Purchase Completed", properties: ["price": 19.99, "currency": "USD"])
```

Properties are written as plain literals. Names starting with `$` are
reserved for automatic events.

## Screens, taps and links

- **UIKit:** each view controller that appears is a screen (its title,
  else its class name), and taps on buttons and other controls are
  recorded, never what is typed.
- **SwiftUI:** add `.trackScreen("Checkout")` to each screen's root view.
  SwiftUI taps are not automatic (use `track`).
- **Deep links:** `.trackDeepLinks()` on the SwiftUI root view, or with
  UIKit call `DynamicAnalytics.shared?.trackDeepLink(url)` in
  `scene(_:openURLContexts:)` and `scene(_:continue:)`. Their `utm_*`
  parameters become the event's campaign.
- **Crashes and hangs** come from MetricKit on the next launch.

## Privacy and consent

With a consent screen, start with consent pending and pass the user's
choice on. While pending, nothing is sent or stored on the device; events
wait in memory and are sent once consent is granted.

```swift
DynamicAnalytics.setup(writeKey: "YOUR_WRITE_KEY", options: Options(consent: .pending))
// later, from your consent screen:
DynamicAnalytics.shared?.setConsent(.granted)  // or .denied
```

The SDK does not remember consent: pass the stored choice on every launch.
Other switches: `setOptOut(true)` (kept across launches) and
`Options(persistence: .memory)` (nothing stored on the device).

The SDK never reads the IDFA, so it needs no App Tracking Transparency
prompt. Its privacy manifest (`PrivacyInfo.xcprivacy`) comes with the
package and appears in Xcode's privacy report (**Product → Archive →
Generate Privacy Report**). For the App Store's privacy questions, see the
SDK's README ("Privacy manifest and App Store privacy labels").

## Options

| Option                     | Default                        | What it does                                     |
| -------------------------- | ------------------------------ | ------------------------------------------------ |
| `apiHost`                  | `https://analytics.dynamic.am` | where events go                                  |
| `autocapture`              | all on                         | `Autocapture(clicks: false, ...)`, or `.none`    |
| `consent`                  | not asked                      | `.pending`, `.granted` or `.denied`              |
| `persistence`              | `.device`                      | `.memory`: nothing kept on the device            |
| `flushAt`, `flushInterval` | 20 events, 10 s                | batching (your project's settings override them) |
| `plugins`                  | none                           | closures that change or drop events (README)     |
| `remoteConfig`             | `true`                         | `false`: do not read your project's settings     |

Your project's settings can switch automatic events off, block event names,
sample users or stop collection; the SDK picks them up within five minutes
while the app is open.

## Example app

`Example/` in the repository is a small SwiftUI app with a button
per call, consent buttons, a SwiftUI and a UIKit screen, deep links
(`dynamicsample://open?utm_source=...`) and a crash button. Generate its
project with XcodeGen (`xcodegen generate --spec Example/project.yml`),
set the build setting `DYNAMIC_WRITE_KEY`, and run it.
