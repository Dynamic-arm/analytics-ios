import DynamicAnalytics
import SwiftUI
import UIKit

struct ContentView: View {
    @State private var event = "Example Button Tapped"
    @State private var user = "example-user-1"
    @State private var status = ""

    var body: some View {
        Form {
            if let analytics = DynamicAnalytics.shared {
                Section("Calls") {
                    TextField("Event name", text: $event)
                    TextField("User ID", text: $user)
                    Button("track") { analytics.track(event, properties: ["source": "example"]) }
                    Button("identify") { analytics.identify(user, traits: ["example": true]) }
                    Button("flush") { analytics.flush() }
                    Button("reset") { analytics.reset() }
                }
                Section("Privacy") {
                    Button("opt out") { analytics.setOptOut(true) }
                    Button("opt in") { analytics.setOptOut(false) }
                    Button("grant consent") { analytics.setConsent(.granted) }
                    Button("deny consent") { analytics.setConsent(.denied) }
                }
                Section("Automatic events") {
                    NavigationLink("A SwiftUI screen (.trackScreen)") { DetailsView() }
                    NavigationLink("A UIKit screen (automatic screen and taps)") {
                        UIKitScreen().navigationTitle("UIKit")
                    }
                    Button("crash (shows after the next launch)", role: .destructive) {
                        fatalError("Example crash")
                    }
                }
                Section {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("No write key: set the build setting DYNAMIC_WRITE_KEY (see project.yml).")
            }
        }
        .navigationTitle("Dynamic Analytics")
        .trackScreen("Example Home")
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            guard let a = DynamicAnalytics.shared else { return }
            status =
                "Queued: \(a.queued) · opted out: \(a.optedOut) · consent: \(a.consentState.rawValue)\n"
                + "Anonymous ID: \(a.anonymousID)\nUser ID: \(a.userID ?? "-")"
        }
    }
}

struct DetailsView: View {
    var body: some View {
        Text("Details").trackScreen("Details")
    }
}

/// A plain UIKit view controller: the SDK records it as the screen
/// "Checkout" and the button's taps as $click on its own.
final class CheckoutViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let button = UIButton(type: .system)
        button.setTitle("Pay now", for: .normal)
        button.accessibilityIdentifier = "pay"
        button.addAction(UIAction { _ in }, for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            button.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }
}

struct UIKitScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> CheckoutViewController { CheckoutViewController() }
    func updateUIViewController(_ controller: CheckoutViewController, context: Context) {}
}
