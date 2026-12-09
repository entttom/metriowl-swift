import Foundation

// Wire models of the support protocol (docs/SUPPORT_PROTOCOL.md of the MetriOwl server).
// Unknown values of enumerations decode to `.unknown` and unknown fields are ignored, so a newer server never
// breaks an older SDK.

/// The kind of a conversation.
public enum ConversationCategory: Sendable, Hashable, Codable, CaseIterable {
    case problem, bug, idea, question
    case unknown(String)

    public static let allCases: [ConversationCategory] = [.problem, .bug, .idea, .question]

    public var rawValue: String {
        switch self {
        case .problem: "problem"
        case .bug: "bug"
        case .idea: "idea"
        case .question: "question"
        case let .unknown(value): value
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "problem": self = .problem
        case "bug": self = .bug
        case "idea": self = .idea
        case "question": self = .question
        default: self = .unknown(rawValue)
        }
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// The state of a conversation.
public enum ConversationStatus: Sendable, Hashable, Codable {
    case open, waitingForUser, resolved
    case unknown(String)

    public var rawValue: String {
        switch self {
        case .open: "open"
        case .waitingForUser: "waiting_for_user"
        case .resolved: "resolved"
        case let .unknown(value): value
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "open": self = .open
        case "waiting_for_user": self = .waitingForUser
        case "resolved": self = .resolved
        default: self = .unknown(rawValue)
        }
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Who wrote a message.
public enum MessageAuthor: Sendable, Hashable, Codable {
    case user, team, system
    case unknown(String)

    public init(from decoder: any Decoder) throws {
        switch try decoder.singleValueContainer().decode(String.self) {
        case "user": self = .user
        case "team": self = .team
        case "system": self = .system
        case let other: self = .unknown(other)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .user: try container.encode("user")
        case .team: try container.encode("team")
        case .system: try container.encode("system")
        case let .unknown(value): try container.encode(value)
        }
    }
}

/// How the user rated a resolved conversation.
public enum ConversationRating: String, Sendable, Hashable, Codable {
    case helpful
    case notHelpful = "not_helpful"
}

/// A picture on a message, already cleaned by the server.
public struct Attachment: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let contentType: String
    public let bytes: Int
    public let width: Int?
    public let height: Int?
    /// Path relative to the server; fetch it with the same headers (``SupportCenter/attachmentData(for:)``).
    public let url: String
}

/// One message of a conversation.
public struct Message: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let author: MessageAuthor
    public let body: String
    public let createdAt: Date
    public let attachments: [Attachment]
}

/// A conversation. The list endpoint fills `preview`, the detail endpoint `messages`.
public struct Conversation: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let category: ConversationCategory
    public let subject: String?
    public let status: ConversationStatus
    public let rating: ConversationRating?
    public let createdAt: Date
    public let lastMessageAt: Date
    public let unread: Int
    public let preview: String?
    public let messages: [Message]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        category = try c.decode(ConversationCategory.self, forKey: .category)
        subject = try c.decodeIfPresent(String.self, forKey: .subject)
        status = try c.decode(ConversationStatus.self, forKey: .status)
        rating = try? c.decodeIfPresent(ConversationRating.self, forKey: .rating)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        lastMessageAt = try c.decode(Date.self, forKey: .lastMessageAt)
        unread = try c.decodeIfPresent(Int.self, forKey: .unread) ?? 0
        preview = try c.decodeIfPresent(String.self, forKey: .preview)
        messages = try c.decodeIfPresent([Message].self, forKey: .messages) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case id, category, subject, status, rating, createdAt, lastMessageAt, unread, preview, messages
    }
}

/// The answer of `POST …/messages`.
public struct SentMessage: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let author: MessageAuthor
    public let body: String
    public let createdAt: Date
    public let attachments: [Attachment]
    public let conversationId: String
    public let conversationStatus: ConversationStatus
}

/// A conversation with unread replies, as listed in the state.
public struct ConversationPreview: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let subject: String?
    public let category: ConversationCategory
    public let status: ConversationStatus
    public let unread: Int
    public let preview: String?
    public let lastTeamMessageAt: Date?
}

/// Switches of the team for the triggers in the SDK.
public struct SupportSettings: Sendable, Hashable, Codable {
    public let shakeEnabled: Bool
    public let screenshotEnabled: Bool
    public let crashPromptEnabled: Bool

    public init(shakeEnabled: Bool = true, screenshotEnabled: Bool = true, crashPromptEnabled: Bool = true) {
        self.shakeEnabled = shakeEnabled
        self.screenshotEnabled = screenshotEnabled
        self.crashPromptEnabled = crashPromptEnabled
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shakeEnabled = try c.decodeIfPresent(Bool.self, forKey: .shakeEnabled) ?? true
        screenshotEnabled = try c.decodeIfPresent(Bool.self, forKey: .screenshotEnabled) ?? true
        crashPromptEnabled = try c.decodeIfPresent(Bool.self, forKey: .crashPromptEnabled) ?? true
    }
}

/// The call to action button of an announcement.
public struct AnnouncementAction: Sendable, Hashable, Codable {
    public let label: String
    public let url: String
}

/// An announcement that is due.
public struct Announcement: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let language: String
    public let title: String
    /// Markdown.
    public let body: String
    /// Path of the image relative to the server, or `nil`.
    public let imagePath: String?
    public let cta: AnnouncementAction?
    public let publishedAt: Date?
}

/// The state that drives the bubble, the chat header and announcements.
public struct SupportState: Sendable, Hashable, Codable {
    public let unread: Int
    public let conversations: [ConversationPreview]
    /// `""`, `few_minutes`, `few_hours`, `one_day` or `few_days`.
    public let expectedResponse: String
    public let expectedResponseText: String?
    public let awayText: String?
    public let settings: SupportSettings
    public let announcements: [Announcement]

    public init(unread: Int = 0, conversations: [ConversationPreview] = [], expectedResponse: String = "",
                expectedResponseText: String? = nil, awayText: String? = nil, settings: SupportSettings = SupportSettings(),
                announcements: [Announcement] = []) {
        self.unread = unread
        self.conversations = conversations
        self.expectedResponse = expectedResponse
        self.expectedResponseText = expectedResponseText
        self.awayText = awayText
        self.settings = settings
        self.announcements = announcements
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        unread = try c.decodeIfPresent(Int.self, forKey: .unread) ?? 0
        conversations = try c.decodeIfPresent([ConversationPreview].self, forKey: .conversations) ?? []
        expectedResponse = try c.decodeIfPresent(String.self, forKey: .expectedResponse) ?? ""
        expectedResponseText = try c.decodeIfPresent(String.self, forKey: .expectedResponseText)
        awayText = try c.decodeIfPresent(String.self, forKey: .awayText)
        settings = try c.decodeIfPresent(SupportSettings.self, forKey: .settings) ?? SupportSettings()
        announcements = try c.decodeIfPresent([Announcement].self, forKey: .announcements) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case unread, conversations, expectedResponse, expectedResponseText, awayText, settings, announcements
    }
}

/// What the user did with an announcement.
public enum AnnouncementReceiptKind: String, Sendable, Hashable, Codable {
    case shown, dismissed, clicked
}

struct RegistrationResponse: Decodable {
    let installationId: String
    let secret: String
}

struct ReceiptResponse: Decodable {
    let id: String
    let kind: String
    let recorded: Bool
}

struct ReadResponse: Decodable {
    let id: String
    let unread: Int
}

struct RatingResponse: Decodable {
    let id: String
    let rating: ConversationRating?
}

struct ConversationListResponse: Decodable {
    let conversations: [Conversation]
}

/// How the SDK configures the JSON decoder: snake_case keys and ISO 8601 times with microseconds.
enum SupportJSON {
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = parseDate(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid date \(text)"))
        }
        return decoder
    }

    static func parseDate(_ text: String) -> Date? {
        let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let date = try? withFraction.parse(text) { return date }
        return try? Date.ISO8601FormatStyle().parse(text)
    }
}
