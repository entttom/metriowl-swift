import Foundation
import MetriOwl
import Network

/// Shared by the protocol client and the two support editors.
package enum DraftLimits {
    package static let body = 8_000
    package static let subject = 200
    package static let images = 5
}

/// A message the user wrote that has not reached the server yet.
public struct PendingMessage: Sendable, Hashable, Identifiable {
    public let id: String
    /// `nil` for a new conversation.
    public let conversationID: String?
    public let category: ConversationCategory?
    public let subject: String?
    public let body: String
    public let imageCount: Int
    public let createdAt: Date
    /// Set when the server refused the message for good (for example a limit); the app shows it and offers to delete it.
    public let failureDetail: String?
}

/// What a draft of a new conversation contains.
public struct NewConversationDraft: Sendable {
    public var category: ConversationCategory
    public var subject: String
    public var body: String
    public var images: [DraftImage]
    public var diagnosticsConsent: Bool
    /// Overrides the analytics session (for example the session of the run that crashed).
    public var sessionID: String?

    public init(category: ConversationCategory, subject: String = "", body: String, images: [DraftImage] = [],
                diagnosticsConsent: Bool = true, sessionID: String? = nil) {
        self.category = category
        self.subject = subject
        self.body = body
        self.images = images
        self.diagnosticsConsent = diagnosticsConsent
        self.sessionID = sessionID
    }
}

/// What a draft of a message contains.
public struct MessageDraft: Sendable {
    public var body: String
    public var images: [DraftImage]
    public var diagnosticsConsent: Bool

    public init(body: String, images: [DraftImage] = [], diagnosticsConsent: Bool = false) {
        self.body = body
        self.images = images
        self.diagnosticsConsent = diagnosticsConsent
    }
}

/// A picture the user picked: the original bytes and the rectangles covered in black (normalized, top left origin).
public struct DraftImage: Sendable, Hashable {
    public var data: Data
    public var redactions: [CGRect]

    public init(data: Data, redactions: [CGRect] = []) {
        self.data = data
        self.redactions = redactions
    }
}

public enum ConversationSubmission: Sendable {
    case sent(Conversation)
    /// No connection or the server is busy: the message waits in the queue and is sent later with the same Idempotency-Key.
    case queued(PendingMessage)
}

public enum MessageSubmission: Sendable {
    case sent(SentMessage)
    case queued(PendingMessage)
}

/// Why the SDK reads the state.
public enum StateRefreshReason: Sendable {
    case launch, foreground, chatOpen, poll, manual
}

/// When an installation registers with the support server (and so sends its installation id).
public enum RegistrationMode: Sendable, Equatable {
    /// On the first state request, usually at launch: the bubble, announcements and the server's switches work for everyone.
    case onLaunch
    /// Only when the user sends a first message. Until then the SDK asks the server nothing: no bubble, no announcements,
    /// and the shake, screenshot and crash prompts use their defaults.
    case onFirstMessage
}

/// Changes the UI reacts to.
public enum SupportUpdate: Sendable, Equatable {
    case state(SupportState)
    case outbox
    case conversation(String)
}

/// The protocol client: registration, state polling with ETag, conversations, offline queue, announcements and push token.
///
/// Create no instances in an app; use ``shared``. The client needs `MetriOwl.shared.initialize(appKey:with:)` first.
public actor SupportCenter {
    public static let shared = SupportCenter()

    // MARK: Dependencies

    private let transport: any HTTPTransport
    private let secrets: any SecretStore
    private let storage: SupportStorage
    private let configurationProvider: @Sendable () -> MetriOwlConfiguration?
    private let sessionProvider: @Sendable () -> String?
    private let languageProvider: @Sendable () -> String
    private let clock: @Sendable () -> Date
    private let platform: String
    private let monitorNetwork: Bool

    // MARK: State

    private var persistence: SupportPersistence
    private var loaded = true
    private var registrationTask: Task<String, any Error>?
    private var lastStateRefresh: Date?
    private var stateFailures = 0
    private var foreground = true
    private var chatOpen = false
    private var pollTask: Task<Void, Never>?
    private var outboxTask: Task<[String: ItemOutcome], Never>?
    private var continuations: [UUID: AsyncStream<SupportUpdate>.Continuation] = [:]
    private var monitor: NWPathMonitor?
    private var appStateProvider: (@Sendable () -> JSONValue?)?
    private var offline = false
    private var registrationMode: RegistrationMode = .onLaunch

    /// The minimum time between two state requests triggered by the app (foreground changes are cheap with ETag, but counted).
    static let minimumStateInterval: TimeInterval = 5

    public init() {
        self.init(
            transport: URLSessionTransport(),
            secrets: KeychainSecretStore(),
            storage: SupportStorage(directory: SupportStorage.defaultDirectory()),
            configurationProvider: { MetriOwl.shared.configuration },
            sessionProvider: { MetriOwl.shared.sessionID },
            languageProvider: { Locale.current.language.languageCode?.identifier ?? "en" },
            clock: { Date() },
            monitorNetwork: true
        )
    }

    init(transport: any HTTPTransport, secrets: any SecretStore, storage: SupportStorage,
         configurationProvider: @escaping @Sendable () -> MetriOwlConfiguration?,
         sessionProvider: @escaping @Sendable () -> String? = { nil },
         languageProvider: @escaping @Sendable () -> String = { "en" },
         clock: @escaping @Sendable () -> Date = { Date() },
         monitorNetwork: Bool = false) {
        self.transport = transport
        self.secrets = secrets
        self.storage = storage
        self.configurationProvider = configurationProvider
        self.sessionProvider = sessionProvider
        self.languageProvider = languageProvider
        self.clock = clock
        self.monitorNetwork = monitorNetwork
        persistence = storage.load()
        #if os(macOS)
        platform = "macos"
        #else
        platform = "ios"
        #endif
    }

    // MARK: Configuration

    /// Gives the SDK the app's own state to attach to a report. Called only when the user agreed to send diagnostics.
    /// Keep it small and free of personal data (at most 16 KB; the server masks e-mail addresses and tokens).
    public func setAppStateProvider(_ provider: (@Sendable () -> JSONValue?)?) {
        appStateProvider = provider
    }

    /// The last known state (from this run or the previous one).
    public var currentState: SupportState? { persistence.state }

    /// Whether the SDK is initialized and can talk to the server.
    public var isConfigured: Bool { configurationProvider() != nil }

    private func api() throws -> (SupportAPI, MetriOwlConfiguration) {
        guard let configuration = configurationProvider() else { throw SupportError.notConfigured }
        return (SupportAPI(baseURL: configuration.baseURL, appKey: configuration.appKey,
                           installationID: configuration.installationID, language: languageProvider()), configuration)
    }

    private func account(_ configuration: MetriOwlConfiguration) -> String {
        "\(configuration.appKey)|\(configuration.installationID)"
    }

    private func save() { storage.save(persistence) }

    // MARK: Updates

    /// A stream of changes (new state, queue changes). Each call returns an independent stream.
    public func updates() -> AsyncStream<SupportUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<SupportUpdate>.makeStream(bufferingPolicy: .bufferingNewest(8))
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    private func removeContinuation(_ id: UUID) { continuations[id] = nil }

    private func publish(_ update: SupportUpdate) {
        for continuation in continuations.values { continuation.yield(update) }
    }

    // MARK: Registration and authenticated requests

    /// When the installation registers with the server. Set it before the first state request (the messenger does so from
    /// ``MessengerOptions``).
    public func setRegistrationMode(_ mode: RegistrationMode) { registrationMode = mode }

    /// Whether requests that only look for news can be left out: the installation registers on its first message and has not yet.
    private var staysUnregistered: Bool {
        guard registrationMode == .onFirstMessage, registrationTask == nil, persistence.outbox.isEmpty,
              let configuration = try? api().1 else { return false }
        return secrets.secret(account: account(configuration)) == nil
    }

    private func ensureSecret() async throws -> String {
        let (api, configuration) = try api()
        if let secret = secrets.secret(account: account(configuration)) { return secret }
        if let registrationTask { return try await registrationTask.value }
        let task = Task<String, any Error> { [transport, secrets, platform] in
            let request = try api.register(platform: platform)
            let (data, response) = try await transport.send(request)
            let registration = try api.decode(RegistrationResponse.self, data, response)
            try secrets.store(registration.secret, account: "\(configuration.appKey)|\(configuration.installationID)")
            return registration.secret
        }
        registrationTask = task
        defer { registrationTask = nil }
        return try await task.value
    }

    /// Sends an authenticated request. A 401 `invalid_installation` (secret lost or replaced) registers again and repeats once.
    private func authenticated(_ build: @Sendable (SupportAPI, String) throws -> URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            let secret = try await ensureSecret()
            let (api, configuration) = try api()
            let request = try build(api, secret)
            let (data, response) = try await transport.send(request)
            if response.statusCode == 401, attempt == 0,
               SupportAPI.error(data, response).isInvalidInstallation {
                secrets.removeSecret(account: account(configuration))
                attempt += 1
                continue
            }
            return (data, response)
        }
    }

    // MARK: State

    /// Reads the state (bubble, expected response time, announcements) with `If-None-Match`.
    /// Does nothing in the background and never more often than every few seconds unless forced.
    @discardableResult
    public func refreshState(reason: StateRefreshReason = .manual) async -> SupportState? {
        if !foreground, reason == .poll { return persistence.state }
        if staysUnregistered { return persistence.state }
        let now = clock()
        if let floor = nextPollFloor, now < floor { return persistence.state }
        if reason != .manual, reason != .chatOpen, let last = lastStateRefresh, now.timeIntervalSince(last) < Self.minimumStateInterval {
            return persistence.state
        }
        lastStateRefresh = now
        do {
            let etag = persistence.etag
            let (data, response) = try await authenticated { api, secret in api.state(secret: secret, etag: etag) }
            if response.statusCode != 304 {
                let (api, _) = try api()
                let state = try api.decode(SupportState.self, data, response)
                persistence.state = state
                persistence.etag = response.value(forHTTPHeaderField: "ETag")
                save()
                publish(.state(state))
            }
            // An unchanged state is also a successful poll. Local work can still be due.
            stateFailures = 0
            nextPollFloor = nil
            await syncPushTokenIfNeeded()
            await flushOutbox()
            return persistence.state
        } catch let error as SupportError {
            stateFailures += 1
            if case let .api(_, _, _, retryAfter) = error, let retryAfter { nextPollFloor = clock().addingTimeInterval(retryAfter) }
            return persistence.state
        } catch {
            stateFailures += 1
            return persistence.state
        }
    }

    private var nextPollFloor: Date?

    /// Tells the SDK whether the app is in the foreground. In the background nothing is polled.
    public func setForeground(_ active: Bool) async {
        foreground = active
        if active {
            await refreshState(reason: .foreground)
            await flushOutbox()
            restartPolling()
        } else {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    /// While a chat is open the SDK polls every 45 seconds (longer after failures).
    public func setChatOpen(_ open: Bool) async {
        chatOpen = open
        if open { await refreshState(reason: .chatOpen) }
        restartPolling()
    }

    private func restartPolling() {
        pollTask?.cancel()
        pollTask = nil
        guard chatOpen, foreground else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let wait = await self.nextPollDelay()
                try? await Task.sleep(for: .seconds(wait))
                if Task.isCancelled { return }
                await self.refreshState(reason: .poll)
            }
        }
    }

    func nextPollDelay() -> TimeInterval {
        let delay = Backoff.chat.delay(failures: stateFailures, jitter: Double.random(in: 0 ... 1))
        if let floor = nextPollFloor { return max(delay, floor.timeIntervalSince(clock())) }
        return delay
    }

    /// Starts the network monitor so that a queued message goes out as soon as there is a connection again.
    public func startMonitoringNetwork() {
        guard monitorNetwork, monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        let stream = AsyncStream<NWPath.Status> { continuation in
            monitor.pathUpdateHandler = { continuation.yield($0.status) }
            monitor.start(queue: DispatchQueue(label: "com.metriowl.support.path"))
            continuation.onTermination = { _ in monitor.cancel() }
        }
        Task { [weak self] in
            for await status in stream {
                guard let self else { return }
                await self.networkChanged(satisfied: status == .satisfied)
            }
        }
    }

    private func networkChanged(satisfied: Bool) async {
        let wasOffline = offline
        offline = !satisfied
        if satisfied, wasOffline || hasPending {
            await flushOutbox(ignoreSchedule: true)
        }
    }

    // MARK: Conversations

    public func conversations() async throws -> [Conversation] {
        if staysUnregistered { return [] }
        let (data, response) = try await authenticated { api, secret in api.conversations(secret: secret) }
        let (api, _) = try api()
        return try api.decode(ConversationListResponse.self, data, response).conversations
    }

    public func conversation(id: String) async throws -> Conversation {
        let (data, response) = try await authenticated { api, secret in api.conversation(id: id, secret: secret) }
        let (api, _) = try api()
        return try api.decode(Conversation.self, data, response)
    }

    /// Marks the team's replies as read.
    public func markRead(conversationID: String) async {
        _ = try? await authenticated { api, secret in api.markRead(conversationID: conversationID, secret: secret) }
        persistence.etag = nil
        save()
        publish(.conversation(conversationID))
    }

    public func rate(conversationID: String, rating: ConversationRating) async throws {
        let (data, response) = try await authenticated { api, secret in try api.rate(conversationID: conversationID, rating: rating, secret: secret) }
        let (api, _) = try api()
        try api.check(data, response)
        publish(.conversation(conversationID))
    }

    /// Downloads a picture of a conversation or an announcement (`Attachment.url` or `Announcement.imagePath`).
    public func data(atPath path: String) async throws -> Data {
        let (data, response) = try await authenticated { api, secret in
            guard let request = api.resource(path: path, secret: secret) else { throw SupportError.invalidResponse("Invalid path") }
            return request
        }
        let (api, _) = try api()
        try api.check(data, response)
        return data
    }

    public func attachmentData(for attachment: Attachment) async throws -> Data { try await data(atPath: attachment.url) }

    // MARK: Sending (queue)

    /// Writes a new conversation. The message is stored first and sent right away; when that does not work (offline, busy server),
    /// it stays queued and goes out later with the same Idempotency-Key.
    public func createConversation(_ draft: NewConversationDraft) async throws -> ConversationSubmission {
        try validate(body: draft.body, subject: draft.subject, hasImages: !draft.images.isEmpty)
        var item = try makeItem(.createConversation, conversationID: nil, body: draft.body, images: draft.images,
                                diagnostics: draft.diagnosticsConsent, sessionOverride: draft.sessionID)
        item.category = draft.category.rawValue
        item.subject = draft.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let outcome = try await enqueueAndSend(item)
        switch outcome {
        case let .sent(result):
            guard let conversation = result.conversation else { throw SupportError.invalidResponse("No conversation") }
            return .sent(conversation)
        case .queued:
            return .queued(pendingMessage(for: item.id) ?? pending(item))
        case let .failed(error):
            throw error
        }
    }

    /// Sends a message into a conversation; same queueing as ``createConversation(_:)``.
    public func send(_ draft: MessageDraft, in conversationID: String) async throws -> MessageSubmission {
        try validate(body: draft.body, subject: "", hasImages: !draft.images.isEmpty)
        let item = try makeItem(.sendMessage, conversationID: conversationID, body: draft.body, images: draft.images,
                                diagnostics: draft.diagnosticsConsent, sessionOverride: nil)
        let outcome = try await enqueueAndSend(item)
        switch outcome {
        case let .sent(result):
            guard let message = result.message else { throw SupportError.invalidResponse("No message") }
            return .sent(message)
        case .queued:
            return .queued(pendingMessage(for: item.id) ?? pending(item))
        case let .failed(error):
            throw error
        }
    }

    /// Messages that wait for the network or failed for good, oldest first.
    public func pendingMessages() -> [PendingMessage] {
        persistence.outbox.filter { $0.kind != .receipt }.map(pending)
    }

    /// Whether anything waits to be sent.
    public var hasPending: Bool { persistence.outbox.contains { !$0.isFailed } }

    /// Deletes a queued message (also a failed one).
    public func discardPending(id: String) {
        guard let index = persistence.outbox.firstIndex(where: { $0.id == id }) else { return }
        let item = persistence.outbox.remove(at: index)
        item.imageFiles.forEach { storage.removeImage(name: $0.file) }
        save()
        publish(.outbox)
    }

    private func validate(body: String, subject: String, hasImages: Bool) throws {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, !hasImages {
            throw SupportError.api(status: 422, code: "message_required", detail: "Write a message or add a picture.", retryAfter: nil)
        }
        if body.count > DraftLimits.body {
            throw SupportError.api(status: 422, code: "message_too_long", detail: "The message is too long.", retryAfter: nil)
        }
        if subject.count > DraftLimits.subject {
            throw SupportError.api(status: 422, code: "subject_too_long", detail: "The subject is too long.", retryAfter: nil)
        }
    }

    private func makeItem(_ kind: OutboxItem.Kind, conversationID: String?, body: String, images: [DraftImage],
                          diagnostics: Bool, sessionOverride: String?) throws -> OutboxItem {
        guard images.count <= DraftLimits.images else {
            throw SupportError.api(status: 413, code: "too_many_attachments", detail: "At most 5 pictures per message.", retryAfter: nil)
        }
        let id = UUID().uuidString.lowercased()
        var item = OutboxItem(id: id, idempotencyKey: UUID().uuidString.lowercased(), kind: kind, conversationID: conversationID,
                              body: body.trimmingCharacters(in: .whitespacesAndNewlines), createdAt: clock())
        item.diagnosticsConsent = diagnostics
        item.appVersion = configurationProvider()?.appVersion
        if diagnostics {
            item.sessionID = sessionOverride ?? sessionProvider()
            if let state = appStateProvider?(), let data = try? JSONEncoder().encode(state), data.count <= 16_384 {
                item.appStateJSON = data
            }
        }
        // Every picture is re-encoded here, before it is written to disk: no metadata, covered areas really black.
        do {
            for (index, image) in images.enumerated() {
                let clean = try ImageSanitizer.sanitize(image.data, redactions: image.redactions)
                let name = "\(id)-\(index).\(clean.filenameExtension)"
                try storage.writeImage(clean.data, name: name)
                item.imageFiles.append(.init(file: name, contentType: clean.contentType))
            }
        } catch {
            // No outbox item owns these files if a later image fails.
            item.imageFiles.forEach { storage.removeImage(name: $0.file) }
            throw error
        }
        return item
    }

    private func pending(_ item: OutboxItem) -> PendingMessage {
        PendingMessage(id: item.id, conversationID: item.conversationID, category: item.category.map(ConversationCategory.init(rawValue:)),
                       subject: item.subject, body: item.body, imageCount: item.imageFiles.count, createdAt: item.createdAt,
                       failureDetail: item.failureDetail)
    }

    private func pendingMessage(for id: String) -> PendingMessage? {
        persistence.outbox.first { $0.id == id }.map(pending)
    }

    struct SentResult: Sendable {
        var conversation: Conversation?
        var message: SentMessage?
    }

    enum ItemOutcome: Sendable {
        case sent(SentResult)
        case queued
        case failed(SupportError)
    }

    private func enqueueAndSend(_ item: OutboxItem) async throws -> ItemOutcome {
        persistence.outbox.append(item)
        save()
        publish(.outbox)
        let outcomes = await flushOutbox()
        let outcome = outcomes[item.id] ?? .queued
        if case .queued = outcome, !persistence.outbox.contains(where: { $0.id == item.id }) {
            throw CancellationError() // discarded while the request was in flight
        }
        // An immediate refusal goes back to the editor. A later refusal must
        // remain visible in the outbox because there is no waiting editor.
        if case .failed = outcome { discardPending(id: item.id) }
        return outcome
    }

    // MARK: Outbox

    /// Sends what waits in the queue, oldest first. Stops at the first item that must wait (no connection, 429, 5xx) to keep the order.
    @discardableResult
    func flushOutbox(ignoreSchedule: Bool = false) async -> [String: ItemOutcome] {
        // The worker picks up messages added during delivery. All callers
        // must see the same results, including the ones for those messages.
        if let outboxTask { return await outboxTask.value }
        guard configurationProvider() != nil, hasPending else { return [:] }
        let task = Task { await processOutbox(ignoreSchedule: ignoreSchedule) }
        outboxTask = task
        return await task.value
    }

    private func processOutbox(ignoreSchedule: Bool) async -> [String: ItemOutcome] {
        defer { outboxTask = nil }
        var outcomes: [String: ItemOutcome] = [:]
        while var item = persistence.outbox.first(where: { !$0.isFailed }) {
            if let floor = item.retryNotBefore, floor > clock() { break }
            if !ignoreSchedule, let next = item.nextAttemptAt, next > clock() { break }
            do {
                let result = try await deliver(item)
                outcomes[item.id] = .sent(result)
                discardPending(id: item.id)
                if let conversationID = result.conversation?.id ?? result.message?.conversationId { publish(.conversation(conversationID)) }
            } catch let error as SupportError {
                // While delivery was suspended, the user may have discarded
                // this item or another one before it. Never reuse an index.
                guard let index = persistence.outbox.firstIndex(where: { $0.id == item.id }) else { continue }
                if error.isRetryable {
                    item.attempts += 1
                    let now = clock()
                    item.retryNotBefore = error.retryAfter.map { now.addingTimeInterval($0) }
                    let delay = Backoff.outbox.delay(failures: item.attempts - 1, retryAfter: error.retryAfter, jitter: Double.random(in: 0 ... 1))
                    item.nextAttemptAt = now.addingTimeInterval(delay)
                    persistence.outbox[index] = item
                    outcomes[item.id] = .queued
                    save()
                    publish(.outbox)
                    break
                }
                if item.kind == .receipt {
                    // Unknown or withdrawn announcement: nothing to report any more.
                    discardPending(id: item.id)
                    continue
                }
                item.failureDetail = error.errorDescription ?? "Failed"
                persistence.outbox[index] = item
                outcomes[item.id] = .failed(error)
                save()
                publish(.outbox)
            } catch {
                break
            }
        }
        return outcomes
    }

    private func deliver(_ item: OutboxItem) async throws -> SentResult {
        switch item.kind {
        case .receipt:
            guard let announcementID = item.announcementID, let kind = item.receiptKind.flatMap(AnnouncementReceiptKind.init(rawValue:)) else {
                return SentResult()
            }
            let (data, response) = try await authenticated { api, secret in try api.receipt(announcementID: announcementID, kind: kind, secret: secret) }
            let (api, _) = try api()
            try api.check(data, response)
            return SentResult()
        case .createConversation, .sendMessage:
            let payload = try makePayload(item)
            let (data, response) = try await authenticated { api, secret in
                switch item.kind {
                case .createConversation:
                    try api.createConversation(payload, idempotencyKey: item.idempotencyKey, secret: secret)
                default:
                    try api.sendMessage(conversationID: item.conversationID ?? "", payload, idempotencyKey: item.idempotencyKey, secret: secret)
                }
            }
            let (api, _) = try api()
            if item.kind == .createConversation {
                return SentResult(conversation: try api.decode(Conversation.self, data, response))
            }
            return SentResult(message: try api.decode(SentMessage.self, data, response))
        }
    }

    private func makePayload(_ item: OutboxItem) throws -> MessagePayload {
        var images: [PreparedImage] = []
        for (index, queued) in item.imageFiles.enumerated() {
            guard let data = storage.readImage(name: queued.file) else { throw SupportError.invalidImage }
            let ext = queued.contentType == "image/png" ? "png" : "jpg"
            images.append(PreparedImage(data: data, contentType: queued.contentType, filename: "image-\(index + 1).\(ext)"))
        }
        let appState = item.appStateJSON.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        return MessagePayload(category: item.category, subject: item.subject, body: item.body, diagnosticsConsent: item.diagnosticsConsent,
                              sessionID: item.sessionID, appVersion: item.appVersion, appState: appState, images: images)
    }

    // MARK: Announcements

    /// The announcement to show now: the one in the state that the user has not seen on this device.
    public func announcementToPresent() -> Announcement? {
        let seen = Set(persistence.shownAnnouncements)
        return persistence.state?.announcements.first { !seen.contains($0.id) }
    }

    /// Remembers that the user saw an announcement (so that it never returns, even when the receipt fails) and reports it.
    public func reportAnnouncement(_ id: String, kind: AnnouncementReceiptKind) async {
        if !persistence.shownAnnouncements.contains(id) {
            persistence.shownAnnouncements.append(id)
            if persistence.shownAnnouncements.count > 200 { persistence.shownAnnouncements.removeFirst(100) }
        }
        let duplicate = persistence.outbox.contains { $0.kind == .receipt && $0.announcementID == id && $0.receiptKind == kind.rawValue }
        if !duplicate {
            var item = OutboxItem(id: UUID().uuidString.lowercased(), idempotencyKey: UUID().uuidString.lowercased(), kind: .receipt,
                                  createdAt: clock())
            item.announcementID = id
            item.receiptKind = kind.rawValue
            persistence.outbox.append(item)
        }
        save()
        await flushOutbox()
    }

    // MARK: Push token

    /// Sends the APNs device token. Call it from `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`.
    /// - Parameters:
    ///   - deviceToken: The token the system delivered.
    ///   - environment: `sandbox` for development builds, `production` for TestFlight and App Store.
    ///   - announcements: `true` if the user wants announcements as push too; `nil` keeps the earlier choice.
    public func registerPushToken(_ deviceToken: Data, environment: PushEnvironment = .automatic, announcements: Bool? = nil) async {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        persistence.push = PendingPush(token: hex, environment: environment.resolved.rawValue, announcements: announcements, synced: false)
        save()
        await syncPushTokenIfNeeded()
    }

    /// Sets the choice for announcement pushes and reports it with the next token call.
    public func setAnnouncementPush(_ enabled: Bool) async {
        guard var push = persistence.push else { return }
        push.announcements = enabled
        push.synced = false
        persistence.push = push
        save()
        await syncPushTokenIfNeeded()
    }

    private func syncPushTokenIfNeeded() async {
        guard var push = persistence.push, !push.synced else { return }
        let snapshot = push
        do {
            let (data, response) = try await authenticated { api, secret in
                try api.putPushToken(token: snapshot.token, environment: snapshot.environment, announcements: snapshot.announcements, secret: secret)
            }
            let (api, _) = try api()
            try api.check(data, response)
            push.synced = true
            persistence.push = push
            save()
        } catch {
            // Retried with the next state request.
        }
    }

    /// Removes the token and the announcement consent on the server (user turned push off or signed out).
    public func removePushToken() async throws {
        persistence.push = nil
        save()
        let (data, response) = try await authenticated { api, secret in api.deletePushToken(secret: secret) }
        let (api, _) = try api()
        try api.check(data, response)
    }

    // MARK: Deletion

    /// Deletes everything the installation has in the support area, on the server and on this device.
    public func deleteEverything() async throws {
        let (data, response) = try await authenticated { api, secret in api.deleteInstallation(secret: secret) }
        let (api, configuration) = try api()
        try api.check(data, response)
        secrets.removeSecret(account: account(configuration))
        storage.wipe()
        persistence = SupportPersistence()
        publish(.outbox)
    }
}

/// Which APNs environment the app's push token belongs to.
public enum PushEnvironment: String, Sendable {
    case sandbox, production
    /// Debug builds use the sandbox, everything else production.
    case automatic

    var resolved: PushEnvironment {
        guard self == .automatic else { return self }
        #if DEBUG
        return .sandbox
        #else
        return .production
        #endif
    }
}

extension MetriOwl {
    /// The support client (conversations, queue, announcements, push token).
    public var support: SupportCenter { SupportCenter.shared }
}
