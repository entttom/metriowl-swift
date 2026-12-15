import Foundation

/// A request that waits for the network (new conversation, message, announcement receipt).
struct OutboxItem: Codable, Sendable, Equatable, Identifiable {
    enum Kind: String, Codable, Sendable { case createConversation, sendMessage, receipt }

    var id: String
    /// Created once when the item is queued and kept for every retry, so the server never stores a message twice.
    var idempotencyKey: String
    var kind: Kind
    var conversationID: String?
    var category: String?
    var subject: String?
    var body: String = ""
    var diagnosticsConsent: Bool = false
    var sessionID: String?
    var appVersion: String?
    var appStateJSON: Data?
    /// File names inside the outbox directory, with their content types.
    var imageFiles: [QueuedImage] = []
    var announcementID: String?
    var receiptKind: String?
    var createdAt: Date
    var attempts: Int = 0
    var nextAttemptAt: Date?
    /// Unlike local backoff, the server's Retry-After also applies on reconnect.
    var retryNotBefore: Date?
    /// A permanent failure (4xx): kept so that the app can show it, never retried.
    var failureDetail: String?

    struct QueuedImage: Codable, Sendable, Equatable {
        var file: String
        var contentType: String
    }

    var isFailed: Bool { failureDetail != nil }
}

struct PendingPush: Codable, Sendable, Equatable {
    var token: String
    var environment: String
    var announcements: Bool?
    var synced: Bool
}

/// Everything the SDK remembers between runs. One JSON file, written atomically, excluded from backups.
struct SupportPersistence: Codable, Sendable, Equatable {
    var etag: String?
    var state: SupportState?
    var outbox: [OutboxItem] = []
    /// Announcements the user has seen. Kept locally so that they do not return after a failed receipt.
    var shownAnnouncements: [String] = []
    var push: PendingPush?
}

/// Reads and writes ``SupportPersistence`` and the queued picture files.
final class SupportStorage: @unchecked Sendable {
    let directory: URL
    private let fileURL: URL
    private let lock = NSLock()

    var outboxDirectory: URL { directory.appendingPathComponent("outbox", isDirectory: true) }

    init(directory: URL) {
        self.directory = directory
        fileURL = directory.appendingPathComponent("support.json")
        try? FileManager.default.createDirectory(at: outboxDirectory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = directory
        try? mutable.setResourceValues(values)
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("MetriOwl", isDirectory: true).appendingPathComponent("Support", isDirectory: true)
    }

    func load() -> SupportPersistence {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL),
                  let value = try? Self.decoder().decode(SupportPersistence.self, from: data) else { return SupportPersistence() }
            return value
        }
    }

    func save(_ value: SupportPersistence) {
        lock.withLock {
            guard let data = try? Self.encoder().encode(value) else { return }
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func writeImage(_ data: Data, name: String) throws {
        try data.write(to: outboxDirectory.appendingPathComponent(name), options: .atomic)
    }

    func readImage(name: String) -> Data? {
        try? Data(contentsOf: outboxDirectory.appendingPathComponent(name))
    }

    func removeImage(name: String) {
        try? FileManager.default.removeItem(at: outboxDirectory.appendingPathComponent(name))
    }

    func wipe() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: outboxDirectory, withIntermediateDirectories: true)
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = SupportJSON.parseDate(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid date"))
            }
            return date
        }
        return decoder
    }
}
