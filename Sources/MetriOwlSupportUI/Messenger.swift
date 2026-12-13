import MetriOwl
import MetriOwlSupport
import SwiftUI

/// Which parts of the messenger are on. The three triggers are off unless you switch them on, and the team can still
/// switch each of them off in the MetriOwl settings of the app. The user can turn off the shake offer in ``SupportView``
/// (see ``MetriOwlShakeSetting``).
public struct MessengerOptions: Sendable, Equatable {
    /// Show the speech bubble when the team has answered.
    public var showsBubble: Bool
    /// Show announcements once as a popup.
    public var showsAnnouncements: Bool
    /// Offer to report a problem after the device was shaken.
    public var shakeToReport: Bool
    /// Offer to report a problem after the user took a screenshot.
    public var screenshotPrompt: Bool
    /// Offer to describe what happened after the app ended with a fatal error in its last run.
    public var crashFollowUp: Bool
    /// When the installation registers with the server; see ``RegistrationMode``.
    public var registration: RegistrationMode

    public init(showsBubble: Bool = true, showsAnnouncements: Bool = true, shakeToReport: Bool = false,
                screenshotPrompt: Bool = false, crashFollowUp: Bool = false, registration: RegistrationMode = .onLaunch) {
        self.registration = registration
        self.showsBubble = showsBubble
        self.showsAnnouncements = showsAnnouncements
        self.shakeToReport = shakeToReport
        self.screenshotPrompt = screenshotPrompt
        self.crashFollowUp = crashFollowUp
    }
}

extension View {
    /// Adds the MetriOwl messenger to the app's main screen: a speech bubble for new replies of the team, the animated chat
    /// window, announcements and, if switched on, the shake, screenshot and crash follow-up prompts.
    ///
    /// ```swift
    /// ContentView().metriowlMessenger(MessengerOptions(shakeToReport: true))
    /// ```
    public func metriowlMessenger(_ options: MessengerOptions = MessengerOptions()) -> some View {
        modifier(MessengerModifier(options: options))
    }
}

struct MessengerModifier: ViewModifier {
    let options: MessengerOptions
    @Bindable private var model = SupportModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var bubbleDismissedAt = 0
    @State private var announcement: Announcement?
    @State private var reportOffer: ReportOffer?
    @State private var shownAnnouncementThisRun = false

    func body(content: Content) -> some View {
        content
            .overlay { overlays }
            .task {
                await SupportCenter.shared.setRegistrationMode(options.registration)
                model.shakeConfigured = options.shakeToReport
                model.start()
                if options.crashFollowUp { MetriOwl.shared.installUncaughtExceptionMarker() }
                if options.shakeToReport { ShakeDetector.shared.enable() }
                await checkCrashFollowUp()
                await presentAnnouncementIfDue()
            }
            .onChange(of: scenePhase) { _, phase in
                Task {
                    await SupportCenter.shared.setForeground(phase == .active)
                    if phase == .active {
                        await model.refreshState(.foreground)
                        await presentAnnouncementIfDue()
                    }
                }
            }
            .onChange(of: model.state) { _, _ in Task { await presentAnnouncementIfDue() } }
            .onReceive(NotificationCenter.default.publisher(for: .metriOwlDeviceDidShake)) { _ in
                guard model.offersShake, MetriOwlShakeSetting.isEnabled else { return }
                offerReport(kind: .shake)
            }
            .modifier(ScreenshotObserver(enabled: options.screenshotPrompt && (model.state?.settings.screenshotEnabled ?? true)) {
                offerReport(kind: .screenshot)
            })
            .alert(item: $reportOffer) { offer in
                Alert(title: Text(offer.title), message: Text(offer.message),
                      primaryButton: .default(Text(tr("Report a problem"))) { acceptOffer(offer) },
                      secondaryButton: .cancel(Text(tr("Not now"))))
            }
    }

    // MARK: Overlays

    @ViewBuilder private var overlays: some View {
        ZStack {
            if options.showsBubble, !model.isChatOpen, let bubble = bubbleContent {
                SpeechBubble(title: bubble.title, text: bubble.text, count: model.unread,
                             onOpen: { open(conversation: bubble.conversationID) },
                             onDismiss: { bubbleDismissedAt = model.unread })
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }

            if model.isChatOpen {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture { close() }
                    .transition(.opacity)
                    .accessibilityHidden(true)
                ChatWindow(onClose: close)
                    .transition(MessengerMotion.chatTransition(reduceMotion: reduceMotion))
                    .zIndex(2)
            }

            if let announcement, !model.isChatOpen {
                AnnouncementPopup(announcement: announcement) { kind in
                    Task { await finish(announcement, kind: kind) }
                }
                .zIndex(3)
            }
        }
        .animation(MessengerMotion.chatAnimation(reduceMotion: reduceMotion), value: model.isChatOpen)
        .animation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(duration: 0.4, bounce: 0.2), value: bubbleContent?.conversationID)
        .animation(.easeInOut(duration: reduceMotion ? 0.18 : 0.25), value: announcement?.id)
    }

    private struct BubbleContent: Equatable {
        var title: String
        var text: String
        var conversationID: String?
    }

    private var bubbleContent: BubbleContent? {
        guard let state = model.state, state.unread > 0, state.unread != bubbleDismissedAt else { return nil }
        let latest = state.conversations.max { ($0.lastTeamMessageAt ?? .distantPast) < ($1.lastTeamMessageAt ?? .distantPast) }
        return BubbleContent(title: tr("New reply from the team"), text: latest?.preview ?? "", conversationID: latest?.id)
    }

    private func open(conversation id: String?) {
        model.requestedConversationID = id
        model.isChatOpen = true
        bubbleDismissedAt = 0
    }

    private func close() {
        model.isChatOpen = false
        Task { await model.refreshState(.manual) }
    }

    // MARK: Announcements

    private func presentAnnouncementIfDue() async {
        guard options.showsAnnouncements, announcement == nil else { return }
        guard let due = await SupportCenter.shared.announcementToPresent() else { return }
        announcement = due
        shownAnnouncementThisRun = true
        // "Shown" is reported and remembered locally right away; the receipt waits in the queue when offline.
        await SupportCenter.shared.reportAnnouncement(due.id, kind: .shown)
    }

    private func finish(_ announcement: Announcement, kind: AnnouncementReceiptKind) async {
        self.announcement = nil
        await SupportCenter.shared.reportAnnouncement(announcement.id, kind: kind)
    }

    // MARK: Reports (shake, screenshot, crash)

    struct ReportOffer: Identifiable {
        enum Kind { case shake, screenshot, crash }
        let id = UUID()
        let kind: Kind
        let title: String
        let message: String
        var screenshot: Data?
        var sessionID: String?
        var text: String = ""
    }

    private func offerReport(kind: ReportOffer.Kind) {
        guard !model.isChatOpen, reportOffer == nil else { return }
        let screenshot = snapshotOfKeyWindow()
        reportOffer = ReportOffer(kind: kind, title: tr("Do you want to report a problem?"),
                                  message: tr("A picture of this screen is attached. You can cover areas before you send it."),
                                  screenshot: screenshot)
    }

    private func checkCrashFollowUp() async {
        guard options.crashFollowUp, let marker = MetriOwl.shared.takeFatalErrorMarker() else { return }
        await model.refreshState(.launch)
        guard model.state?.settings.crashPromptEnabled ?? true else { return }
        reportOffer = ReportOffer(kind: .crash, title: tr("The app ended unexpectedly"),
                                  message: tr("Do you want to describe what happened? The report is connected to the error."),
                                  sessionID: marker.sessionID.isEmpty ? nil : marker.sessionID,
                                  text: "")
    }

    private func acceptOffer(_ offer: ReportOffer) {
        model.preparedReport = SupportModel.PreparedReport(
            category: offer.kind == .crash ? .bug : .problem, screenshot: offer.screenshot, sessionID: offer.sessionID, message: offer.text)
        model.isChatOpen = true
    }
}

/// Observes the system screenshot notification (iOS).
private struct ScreenshotObserver: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        content.onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            if enabled { action() }
        }
        #else
        content
        #endif
    }
}

#if os(iOS)
import UIKit
#endif

/// How the chat window opens. With "Reduce Motion" the window only fades in and out: no scaling, no spring.
enum MessengerMotion {
    static func chatTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.15, anchor: .bottomTrailing).combined(with: .opacity)
    }

    static func chatAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .spring(duration: 0.5, bounce: 0.22)
    }

    /// For tests: whether the opening is a plain cross-fade.
    static func isCrossFade(reduceMotion: Bool) -> Bool { reduceMotion }
}

// MARK: Speech bubble

struct SpeechBubble: View {
    let title: String
    let text: String
    let count: Int
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "bubble.left.and.text.bubble.right.fill")
                            .font(.title2)
                            .foregroundStyle(Color.accentColor)
                        Text("\(count)")
                            .font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.red, in: Capsule())
                            .offset(x: 10, y: -8)
                    }
                    .frame(width: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.subheadline.bold()).foregroundStyle(.primary)
                        if !text.isEmpty {
                            Text(text).font(.footnote).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                        }
                    }
                }
                .padding(.vertical, 12)
                .padding(.leading, 14)
                .padding(.trailing, 6)
            }
            .buttonStyle(.plain)
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.caption.bold()).foregroundStyle(.secondary).padding(10)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Hide"))
        }
        .frame(maxWidth: 340)
        .background(BubbleShape().fill(Palette.secondaryBackground))
        .overlay(BubbleShape().stroke(Color.primary.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
    }
}

/// A rounded rectangle with a small tail at the bottom right.
struct BubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let tail: CGFloat = 8
        let body = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - tail)
        path.addRoundedRect(in: body, cornerSize: CGSize(width: 18, height: 18), style: .continuous)
        path.move(to: CGPoint(x: body.maxX - 36, y: body.maxY - 1))
        path.addLine(to: CGPoint(x: body.maxX - 22, y: rect.maxY))
        path.addLine(to: CGPoint(x: body.maxX - 18, y: body.maxY - 1))
        path.closeSubpath()
        return path
    }
}

// MARK: Chat window

struct ChatWindow: View {
    let onClose: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let compact = sizeClass == .compact || proxy.size.width < 600
            SupportView(onClose: onClose)
                .clipShape(RoundedRectangle(cornerRadius: compact ? 22 : 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: compact ? 22 : 18, style: .continuous).stroke(Color.primary.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
                .frame(width: compact ? nil : min(520, proxy.size.width - 32), height: compact ? proxy.size.height * 0.92 : min(720, proxy.size.height - 48))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: compact ? .bottom : .bottomTrailing)
                .padding(compact ? 8 : 24)
        }
        .accessibilityAddTraits(.isModal)
    }
}

// MARK: Announcement popup

struct AnnouncementPopup: View {
    let announcement: Announcement
    let onFinish: (AnnouncementReceiptKind) -> Void
    @Environment(\.openURL) private var openURL
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea().accessibilityHidden(true)
            VStack(spacing: 0) {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(height: 150).frame(maxWidth: .infinity).clipped()
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(announcement.title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                    // A ScrollView always claims its maximum height, so short texts are laid out without one.
                    if announcement.body.count > 400 {
                        ScrollView {
                            Text(markdown(announcement.body)).font(.body).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 220)
                    } else {
                        Text(markdown(announcement.body)).font(.body).frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button(tr("Close")) { onFinish(.dismissed) }
                        Spacer()
                        if let cta = announcement.cta, let url = URL(string: cta.url) {
                            Button {
                                openURL(url)
                                onFinish(.clicked)
                            } label: { Text(cta.label) }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(18)
            }
            .frame(maxWidth: 420)
            .background(Palette.secondaryBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.3), radius: 20, y: 6)
            .padding(24)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .task {
            guard let path = announcement.imagePath else { return }
            if let data = try? await SupportCenter.shared.data(atPath: path) { image = uprightImage(from: data) }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }

    private func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
