import MetriOwlSupport
import SwiftUI
import UserNotifications
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The state of the notification permission and the way to ask for it.
///
/// Apple's rule for a screen shown before the system prompt (App Review 5.1.1(iv)): its only button is neutral
/// ("Continue"), it cannot be postponed or skipped, and continuing triggers the system prompt right away.
/// ``requestSystemPermission()`` is therefore only reachable from ``PushPromptView``'s Continue button, and
/// ``PushPromptView`` has no other control. After a denial the SDK explains and links to Settings instead of asking again.
@MainActor
@Observable
public final class PushPermissionModel {
    public static let shared = PushPermissionModel()

    public enum Status: Sendable, Equatable {
        case unknown, notDetermined, denied, authorized
    }

    public private(set) var status: Status = .unknown

    public init() {}

    /// Reads the current permission. When it is already granted, registers for remote notifications (no prompt involved).
    public func refresh() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: status = .notDetermined
        case .denied: status = .denied
        case .authorized, .provisional, .ephemeral:
            status = .authorized
            registerForRemoteNotifications()
        @unknown default: status = .unknown
        }
    }

    /// Shows the system prompt. Only the Continue button of ``PushPromptView`` calls this.
    fileprivate func requestSystemPermission() async {
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])) ?? false
        status = granted ? .authorized : .denied
        if granted { registerForRemoteNotifications() }
    }

    private func registerForRemoteNotifications() {
        #if os(iOS)
        UIApplication.shared.registerForRemoteNotifications()
        #elseif os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
        #endif
    }
}

/// The explanation before the system prompt. One neutral button, no way to skip or postpone.
public struct PushPromptView: View {
    @Bindable private var model: PushPermissionModel
    private let onFinished: () -> Void
    @State private var isWorking = false

    public init(model: PushPermissionModel = .shared, onFinished: @escaping () -> Void) {
        self.model = model
        self.onFinished = onFinished
    }

    public var body: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 0)
            Image(systemName: "bell.badge")
                .font(.system(size: 56))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text(tr("Replies as notifications"))
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(tr("When the team answers you or has news about the app, a notification tells you. You can change this at any time in the Settings app."))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: 0)
            Button {
                isWorking = true
                Task {
                    await model.requestSystemPermission()
                    isWorking = false
                    onFinished()
                }
            } label: {
                Text(tr("Continue")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isWorking)
        }
        .padding(24)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
        .interactiveDismissDisabled()
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 360)
        #endif
    }
}

/// The notification row of the support list: set up, explain after a denial with a link to Settings, or switch the news push.
struct PushSettingsSection: View {
    @Bindable var model: PushPermissionModel = .shared
    @State private var showPrompt = false
    // Off until the user switches it on: the server sends announcement pushes only after this opt-in.
    @AppStorage("metriowl.announcementPush") private var announcementPush = false

    var body: some View {
        Section {
            switch model.status {
            case .unknown:
                EmptyView()
            case .notDetermined:
                Button {
                    showPrompt = true
                } label: {
                    Label(tr("Get replies as notifications"), systemImage: "bell")
                }
            case .denied:
                VStack(alignment: .leading, spacing: 8) {
                    Label(tr("Notifications are off"), systemImage: "bell.slash")
                    Text(tr("To be notified about replies, turn on notifications for this app in the Settings app."))
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(tr("Open Settings")) { openSystemSettings() }
                }
            case .authorized:
                Toggle(isOn: $announcementPush) {
                    Label(tr("Also tell me about news"), systemImage: "megaphone")
                }
                .onChange(of: announcementPush) { _, value in
                    Task { await SupportCenter.shared.setAnnouncementPush(value) }
                }
            }
        }
        .task { await model.refresh() }
        .sheet(isPresented: $showPrompt) {
            PushPromptView(model: model) { showPrompt = false }
        }
    }
}

extension View {
    /// Presents the explanation before the system prompt for notifications. The sheet has one "Continue" button and no way to skip it.
    ///
    /// The sheet looks at the permission first: only while the system has not asked yet does it show the explanation (whose
    /// Continue button triggers the system prompt). After a denial it explains and links to Settings instead of asking
    /// again; when notifications are already on, it closes by itself.
    public func metriowlPushPrompt(isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented) {
            PushPromptRouter { isPresented.wrappedValue = false }
        }
    }
}

/// Picks the right screen for the current permission.
struct PushPromptRouter: View {
    @Bindable private var model = PushPermissionModel.shared
    let onFinished: () -> Void

    var body: some View {
        Group {
            switch model.status {
            case .notDetermined:
                PushPromptView(model: model, onFinished: onFinished)
            case .denied:
                PushDeniedView(onFinished: onFinished)
            case .authorized:
                Color.clear.onAppear { onFinished() }
            case .unknown:
                ProgressView()
            }
        }
        .task { if model.status == .unknown { await model.refresh() } }
    }
}

/// Shown instead of the explanation when the permission was already denied: nothing to ask, so a way to Settings and a way out.
struct PushDeniedView: View {
    let onFinished: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 0)
            Image(systemName: "bell.slash")
                .font(.system(size: 56))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text(tr("Notifications are off")).font(.title2.bold()).multilineTextAlignment(.center)
                Text(tr("To be notified about replies, turn on notifications for this app in the Settings app."))
                    .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Spacer(minLength: 0)
            VStack(spacing: 12) {
                Button { openSystemSettings() } label: { Text(tr("Open Settings")).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button(tr("Close")) { onFinished() }
            }
        }
        .padding(24)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 360)
        #endif
    }
}
