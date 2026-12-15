import MetriOwlSupport
import SwiftUI

/// "Help & Feedback": the list of conversations and the way to write a new one. Put it into the app's settings.
///
/// ```swift
/// NavigationLink("Help & Feedback") { SupportView() }          // or .sheet { SupportView() }
/// ```
public struct SupportView: View {
    enum Route: Hashable {
        case conversation(String)
        case new
    }

    @Bindable private var model: SupportModel
    private let closeAction: (() -> Void)?
    @State private var selection: Route?
    @State private var visibility: NavigationSplitViewVisibility = .all

    /// - Parameter onClose: Adds a close button (use it when the view is shown in a sheet or in the messenger window).
    public init(onClose: (() -> Void)? = nil) {
        model = .shared
        closeAction = onClose
    }

    init(model: SupportModel, onClose: (() -> Void)? = nil) {
        self.model = model
        closeAction = onClose
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            list
                .navigationTitle(tr("Help & Feedback"))
                .toolbar {
                    if let closeAction {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(tr("Close"), systemImage: "xmark", action: closeAction)
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button(tr("New conversation"), systemImage: "square.and.pencil") { selection = .new }
                    }
                }
        } detail: {
            NavigationStack {
                detail
            }
        }
        .navigationSplitViewStyle(.balanced)
        .task {
            model.start()
            await model.reloadConversations()
            applyRequested()
            applyPrepared()
        }
        .onAppear { Task { await SupportCenter.shared.setChatOpen(true) } }
        .onDisappear { Task { await SupportCenter.shared.setChatOpen(false) } }
        .onChange(of: model.state?.unread) { _, _ in Task { await model.reloadConversations() } }
        .onChange(of: model.requestedConversationID) { _, _ in applyRequested() }
        .onChange(of: model.preparedReport) { _, _ in applyPrepared() }
    }

    private func applyRequested() {
        guard let id = model.requestedConversationID else { return }
        selection = .conversation(id)
        model.requestedConversationID = nil
    }

    private func applyPrepared() {
        if model.preparedReport != nil { selection = .new }
    }

    @ViewBuilder private var detail: some View {
        switch selection {
        case let .conversation(id):
            // Switching rows must not carry a previous thread's messages,
            // draft, selected photos or preview into the next conversation.
            ConversationView(conversationID: id, model: model)
                .id(id)
        case .new:
            ComposeView(prepared: model.preparedReport) { result in
                model.preparedReport = nil
                switch result {
                case let .sent(id): selection = .conversation(id)
                case .queued, .cancelled: selection = nil
                }
            }
            .id(model.preparedReport?.id)
        case nil:
            ContentUnavailableView {
                Label(tr("Help & Feedback"), systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text(tr("Choose a conversation or write a new one."))
            }
        }
    }

    private var list: some View {
        List(selection: $selection) {
            if let state = model.state, hasHeader(state) {
                Section {
                    if let expected = state.expectedResponseText, !expected.isEmpty {
                        Label(expected, systemImage: "clock").font(.footnote)
                    }
                    if let away = state.awayText, !away.isEmpty {
                        Label(away, systemImage: "moon.zzz").font(.footnote)
                    }
                }
            }

            if !model.pending.filter({ $0.conversationID == nil }).isEmpty {
                Section(tr("Waiting to be sent")) {
                    ForEach(model.pending.filter { $0.conversationID == nil }) { pending in
                        PendingConversationRow(pending: pending)
                            .swipeActions { Button(tr("Delete"), role: .destructive) { Task { await model.discard(pending.id) } } }
                    }
                }
            }

            Section {
                if model.conversations.isEmpty && model.pending.isEmpty && !model.isLoading {
                    emptyRow
                }
                ForEach(model.conversations) { conversation in
                    ConversationRow(conversation: conversation).tag(Route.conversation(conversation.id))
                }
                if let error = model.loadError, model.conversations.isEmpty {
                    Label(error, systemImage: "wifi.exclamationmark").font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                if !model.conversations.isEmpty { Text(tr("Your conversations")) }
            }

            PushSettingsSection()

            #if os(iOS)
            if model.offersShake {
                Section { MetriOwlShakeToggle() }
            }
            #endif
        }
        .refreshable { await model.reloadConversations(); await model.refreshState(.manual) }
        .overlay {
            if model.isLoading && model.conversations.isEmpty { ProgressView() }
        }
    }

    private func hasHeader(_ state: SupportState) -> Bool {
        !(state.expectedResponseText ?? "").isEmpty || !(state.awayText ?? "").isEmpty
    }

    private var emptyRow: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.text.bubble.right").font(.largeTitle).foregroundStyle(.secondary)
            Text(tr("No conversations yet")).font(.headline)
            Text(tr("Something not working or an idea for the app? Write to the team."))
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(tr("New conversation")) { selection = .new }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

private struct ConversationRow: View {
    let conversation: Conversation

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: conversation.category.symbol)
                .frame(width: 28).foregroundStyle(Color.accentColor).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(conversation.subject?.isEmpty == false ? conversation.subject! : conversation.category.title)
                        .font(.headline).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(conversation.lastMessageAt, format: .dateTime.day().month())
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let preview = conversation.preview, !preview.isEmpty {
                    Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(conversation.status.title).font(.caption2).foregroundStyle(.secondary)
            }
            if conversation.unread > 0 {
                Text("\(conversation.unread)")
                    .font(.caption.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
                    .accessibilityLabel(tr("Unread replies") + ": \(conversation.unread)")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct PendingConversationRow: View {
    let pending: PendingMessage

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: pending.failureDetail == nil ? "clock.arrow.circlepath" : "exclamationmark.circle")
                .frame(width: 28).foregroundStyle(pending.failureDetail == nil ? Color.secondary : Color.red).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(pending.subject?.isEmpty == false ? pending.subject! : (pending.category?.title ?? tr("Conversation")))
                    .font(.headline).lineLimit(1)
                Text(pending.body.isEmpty ? tr("Picture") : pending.body).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                Text(pending.failureDetail ?? tr("Waiting for a connection")).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
