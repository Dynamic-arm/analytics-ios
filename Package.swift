// swift-tools-version: 6.0
// Dynamic Analytics for iOS. Published from Dynamic's development repository on each release.
import PackageDescription

let package = Package(
    name: "DynamicAnalytics",
    platforms: [
        .iOS(.v15),
        // The core is plain Swift and Foundation: it also builds for macOS (and Linux).
        .macOS(.v12),
    ],
    products: [
        .library(name: "DynamicAnalytics", targets: ["DynamicAnalytics"])
    ],
    targets: [
        .target(
            name: "DynamicAnalytics",
            path: "Sources/DynamicAnalytics",
            // Apple's privacy manifest: Xcode merges it into the app's privacy report.
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
