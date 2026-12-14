import Foundation

#if canImport(UIKit) && os(iOS)
    import ObjectiveC
    import UIKit

    /// Screens and taps from UIKit: our own viewDidAppear and sendAction are
    /// swapped in once per process and call the originals first. They only
    /// read what a control shows (never a text field), then hand plain
    /// values to the shared code (Autocapture.swift).
    @MainActor
    enum AppleAutocapture {
        private static var host: AutocaptureHost?
        private static var installed = false
        private static var lastTap: (control: ObjectIdentifier, time: TimeInterval)?

        static func install(_ host: AutocaptureHost) {
            Self.host = host
            guard !installed else { return }
            installed = true
            swap(
                UIViewController.self, #selector(UIViewController.viewDidAppear(_:)),
                #selector(UIViewController.dynViewDidAppear(_:)))
            swap(
                UIApplication.self, #selector(UIApplication.sendAction(_:to:from:for:)),
                #selector(UIApplication.dynSendAction(_:to:from:for:)))
        }

        private static func swap(_ cls: AnyClass, _ original: Selector, _ replacement: Selector) {
            guard let a = class_getInstanceMethod(cls, original), let b = class_getInstanceMethod(cls, replacement)
            else { return }
            method_exchangeImplementations(a, b)
        }

        static func viewAppeared(_ controller: UIViewController) {
            guard let host, host.enabled("screen") else { return }
            let className = NSStringFromClass(type(of: controller))
            guard let name = screenName(className: className, title: controller.title) else { return }
            host.screen(name, properties: ["$view_controller": .string(className)])
        }

        static func tapped(_ control: UIControl, event: UIEvent?) {
            guard let host, host.enabled("click"), !(control is UITextField) else { return }
            // One tap reaches every target of a control: record it once.
            let key = (control: ObjectIdentifier(control), time: event?.timestamp ?? 0)
            if let last = lastTap, last.control == key.control, last.time == key.time { return }
            lastTap = key
            var text: String?
            if let button = control as? UIButton {
                text = button.currentTitle ?? button.configuration?.title ?? button.titleLabel?.text
            } else if let segments = control as? UISegmentedControl, segments.selectedSegmentIndex >= 0 {
                text = segments.titleForSegment(at: segments.selectedSegmentIndex)
            }
            let tap = Tap(
                viewClass: String(describing: type(of: control)), identifier: control.accessibilityIdentifier,
                text: text, label: control.accessibilityLabel, screen: screen(of: control))
            host.capture("$click", properties: tap.properties, timestamp: nil, campaign: nil)
        }

        /// The screen a view is on: the nearest view controller with a name.
        private static func screen(of view: UIView) -> String? {
            var responder: UIResponder? = view
            while let current = responder {
                if let controller = current as? UIViewController,
                    let name = screenName(className: NSStringFromClass(type(of: controller)), title: controller.title)
                {
                    return name
                }
                responder = current.next
            }
            return nil
        }
    }

    extension UIViewController {
        @objc func dynViewDidAppear(_ animated: Bool) {
            dynViewDidAppear(animated)  // the original, after the swap
            AppleAutocapture.viewAppeared(self)
        }
    }

    extension UIApplication {
        @objc func dynSendAction(_ action: Selector, to target: Any?, from sender: Any?, for event: UIEvent?) -> Bool {
            let handled = dynSendAction(action, to: target, from: sender, for: event)  // the original
            if let control = sender as? UIControl, event?.type == .touches {
                AppleAutocapture.tapped(control, event: event)
            }
            return handled
        }
    }
#endif

#if canImport(MetricKit) && os(iOS)
    import MetricKit

    /// Crashes and hangs from MetricKit: iOS delivers them on the next launch
    /// (on iOS 15 and newer), each sent as $crash with the time it happened.
    final class CrashReporter: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
        private let host: AutocaptureHost
        nonisolated(unsafe) private static var current: CrashReporter?

        private init(host: AutocaptureHost) {
            self.host = host
        }

        static func install(_ host: AutocaptureHost) {
            guard current == nil else { return }
            let reporter = CrashReporter(host: host)
            current = reporter
            MXMetricManager.shared.add(reporter)
        }

        func didReceive(_ payloads: [MXDiagnosticPayload]) {
            guard host.enabled("crash") else { return }
            for payload in payloads {
                for crash in payload.crashDiagnostics ?? [] {
                    report(
                        CrashReport(
                            kind: .crash, time: payload.timeStampBegin, exceptionType: crash.exceptionType?.intValue,
                            signal: crash.signal?.intValue, reason: crash.terminationReason, hangSeconds: nil,
                            stack: String(bytes: crash.callStackTree.jsonRepresentation(), encoding: .utf8)))
                }
                for hang in payload.hangDiagnostics ?? [] {
                    report(
                        CrashReport(
                            kind: .hang, time: payload.timeStampBegin, exceptionType: nil, signal: nil, reason: nil,
                            hangSeconds: hang.hangDuration.converted(to: .seconds).value,
                            stack: String(bytes: hang.callStackTree.jsonRepresentation(), encoding: .utf8)))
                }
            }
        }

        private func report(_ crash: CrashReport) {
            host.capture("$crash", properties: crash.properties, timestamp: crash.time, campaign: nil)
        }
    }
#endif
