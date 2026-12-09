import MetriOwl
import MetriOwlSupport
import MetriOwlSupportUI
import SwiftUI

/// A small app that shows how to add the MetriOwl SDK. Start `Examples/MockServer/server.py` first, or pass your own server
/// with the launch argument `-metriowlHost https://app.metriowl.example` and your key with `-metriowlKey A-SH-…`.
@main
struct ExampleApp: App {
    @UIApplicationDelegateAdaptor(MetriOwlAppDelegate.self) private var appDelegate
    @AppStorage("appearance") private var appearance = Appearance.automatic

    init() {
        let defaults = UserDefaults.standard
        MetriOwl.shared.initialize(
            appKey: defaults.string(forKey: "metriowlKey") ?? "A-SH-EXAMPLEKEYEXAMPLEKEY00",
            with: InitOptions(host: defaults.string(forKey: "metriowlHost") ?? "http://localhost:8765")
        )
        MetriOwl.shared.trackEvent("app_started")
        Task {
            // Optional: attach the app's own state to a report (only sent when the user agrees to diagnostics).
            await SupportCenter.shared.setAppStateProvider { ["screen": "home", "signed_in": true] }
        }
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .metriowlMessenger(MessengerOptions(shakeToReport: true, screenshotPrompt: true, crashFollowUp: true))
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}

enum Appearance: String, CaseIterable {
    case automatic, light, dark

    var colorScheme: ColorScheme? {
        switch self {
        case .automatic: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

struct HomeView: View {
    @AppStorage("appearance") private var appearance = Appearance.automatic
    @State private var showSupport = UserDefaults.standard.bool(forKey: "openSupport")
    @State private var showPush = UserDefaults.standard.bool(forKey: "openPush")

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("Support") {
                    Button("Help & Feedback") { showSupport = true }
                    Button("Notifications") { showPush = true }
                }
                Section("Try the triggers") {
                    Button("Simulate a screenshot") {
                        NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
                    }
                    Button("Simulate a crash (marker for the next start)") {
                        MetriOwl.shared.trackError(NSError(domain: "Example", code: 1, userInfo: [NSLocalizedDescriptionKey: "Simulated crash"]), fatal: true)
                    }
                    Text("Shake the device (Simulator: Device > Shake) to report a problem.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("MetriOwl Example")
        }
        .sheet(isPresented: $showSupport) { SupportView { showSupport = false } }
        .metriowlPushPrompt(isPresented: $showPush)
    }
}
