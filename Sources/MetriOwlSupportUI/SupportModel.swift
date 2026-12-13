import Foundation
import MetriOwl
import MetriOwlSupport
import Observation
import SwiftUI

/// What the support views show. One shared instance reads the state from ``SupportCenter`` and keeps the views up to date.
@MainActor
@Observable
public final class SupportModel {
    public static let shared = SupportModel()

    public private(set) var state: SupportState?
    public private(set) var conversations: [Conversation] = []
    public private(set) var pending: [PendingMessage] = []
    public private(set) var isLoading = false
    public private(set) var loadError: String?
    /// A conversation the app should open (tap on a push, bubble).
    public var requestedConversationID: String?
    /// A report the triggers (shake, screenshot, crash) prepared; the messenger opens the compose screen with it.
    public var preparedReport: PreparedReport?
    /// Whether the chat window of the messenger is open.
    public var isChatOpen = false
    /// Whether the app switched shake-to-report on in its ``MessengerOptions``.
    var shakeConfigured = false

    /// Whether a shake can lead to the report offer at all (the user's own choice comes on top).
    var offersShake: Bool { shakeConfigured && (state?.settings.shakeEnabled ?? true) }

    private let center: SupportCenter
    private var updatesTask: Task<Void, Never>?
    private var started = false

    public init(center: SupportCenter = .shared) {
        self.center = center
    }

    /// A report that starts with a screenshot or a note about a crash.
    public struct PreparedReport: Identifiable, Equatable {
        public let id = UUID()
        public var category: ConversationCategory
        public var screenshot: Data?
        public var sessionID: String?
        public var message: String
    }

    public var unread: Int { state?.unread ?? 0 }

    /// Starts listening to the support client. Safe to call more than once.
    public func start() {
        guard !started else { return }
        started = true
        updatesTask = Task { [weak self, center] in
            let stream = await center.updates()
            await center.startMonitoringNetwork()
            for await update in stream {
                guard let self else { return }
                switch update {
                case let .state(state): self.state = state
                case .outbox: await self.reloadPending()
                case .conversation: await self.reloadConversations()
                }
            }
        }
        Task {
            state = await center.currentState
            await reloadPending()
            await center.refreshState(reason: .launch)
            state = await center.currentState
        }
    }

    public func reloadPending() async {
        pending = await center.pendingMessages()
    }

    /// Loads the conversations from the server. Keeps the old list when the server cannot be reached.
    public func reloadConversations() async {
        isLoading = conversations.isEmpty
        defer { isLoading = false }
        do {
            conversations = try await center.conversations()
            loadError = nil
        } catch let error as SupportError {
            loadError = error.errorDescription
        } catch {
            loadError = error.localizedDescription
        }
        await reloadPending()
    }

    public func refreshState(_ reason: StateRefreshReason) async {
        await center.refreshState(reason: reason)
        state = await center.currentState
    }

    public func discard(_ pendingID: String) async {
        await center.discardPending(id: pendingID)
        await reloadPending()
    }

    func conversationPreview(id: String) -> ConversationPreview? {
        state?.conversations.first { $0.id == id }
    }
}
