import Foundation

/// A picture ready for upload (already re-encoded without metadata).
struct PreparedImage: Sendable, Equatable {
    var data: Data
    var contentType: String
    var filename: String
}

/// The fields of a conversation or a message.
struct MessagePayload: Sendable, Equatable {
    var category: String?
    var subject: String?
    var body: String
    var diagnosticsConsent: Bool
    var sessionID: String?
    var appVersion: String?
    var appState: JSONValue?
    var images: [PreparedImage] = []
}

/// Builds the requests of the support protocol and reads the answers. Pure: no network, no state.
struct SupportAPI: Sendable {
    let baseURL: URL
    let appKey: String
    let installationID: String
    var language: String = "en"

    static let basePath = "/api/v0/support"

    // MARK: Requests

    func register(platform: String) throws -> URLRequest {
        var request = makeRequest("POST", "/register")
        try setJSON(&request, ["installation_id": .string(installationID), "locale": .string(language), "platform": .string(platform)])
        return request
    }

    func state(secret: String, etag: String?) -> URLRequest {
        var request = authed("GET", "/state", secret: secret)
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        return request
    }

    func conversations(secret: String) -> URLRequest { authed("GET", "/conversations", secret: secret) }

    func conversation(id: String, secret: String) -> URLRequest { authed("GET", "/conversations/\(id)", secret: secret) }

    func createConversation(_ payload: MessagePayload, idempotencyKey: String, secret: String) throws -> URLRequest {
        var request = authed("POST", "/conversations", secret: secret)
        request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        try setBody(&request, payload)
        return request
    }

    func sendMessage(conversationID: String, _ payload: MessagePayload, idempotencyKey: String, secret: String) throws -> URLRequest {
        var request = authed("POST", "/conversations/\(conversationID)/messages", secret: secret)
        request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        try setBody(&request, payload)
        return request
    }

    func markRead(conversationID: String, secret: String) -> URLRequest {
        authed("POST", "/conversations/\(conversationID)/read", secret: secret)
    }

    func rate(conversationID: String, rating: ConversationRating, secret: String) throws -> URLRequest {
        var request = authed("POST", "/conversations/\(conversationID)/rating", secret: secret)
        try setJSON(&request, ["rating": .string(rating.rawValue)])
        return request
    }

    /// `path` is the relative path from the server (attachment `url` or announcement `image_path`).
    func resource(path: String, secret: String) -> URLRequest? {
        guard path.hasPrefix(Self.basePath + "/"), !path.contains("..") else { return nil }
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        applyAuth(&request, secret: secret)
        return request
    }

    func receipt(announcementID: String, kind: AnnouncementReceiptKind, secret: String) throws -> URLRequest {
        var request = authed("POST", "/announcements/\(announcementID)/receipt", secret: secret)
        try setJSON(&request, ["kind": .string(kind.rawValue)])
        return request
    }

    func putPushToken(token: String, environment: String, announcements: Bool?, secret: String) throws -> URLRequest {
        var request = authed("PUT", "/push-token", secret: secret)
        var body: [String: JSONValue] = ["provider": "apns", "token": .string(token), "environment": .string(environment)]
        if let announcements { body["announcements"] = .bool(announcements) }
        try setJSON(&request, .object(body))
        return request
    }

    func deletePushToken(secret: String) -> URLRequest { authed("DELETE", "/push-token", secret: secret) }

    func deleteInstallation(secret: String) -> URLRequest { authed("DELETE", "/installation", secret: secret) }

    // MARK: Answers

    /// Throws ``SupportError/api(status:code:detail:retryAfter:)`` for every status outside 200…299.
    func check(_ data: Data, _ response: HTTPURLResponse) throws {
        guard !(200 ..< 300).contains(response.statusCode) else { return }
        throw Self.error(data, response)
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data, _ response: HTTPURLResponse) throws -> T {
        try check(data, response)
        do {
            return try SupportJSON.decoder().decode(T.self, from: data)
        } catch {
            throw SupportError.invalidResponse("The answer of the server could not be read.")
        }
    }

    static func error(_ data: Data, _ response: HTTPURLResponse) -> SupportError {
        struct Body: Decodable { var error: String?; var detail: String? }
        let body = try? JSONDecoder().decode(Body.self, from: data)
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
        return .api(status: response.statusCode, code: body?.error ?? "http_\(response.statusCode)",
                    detail: body?.detail ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode), retryAfter: retryAfter)
    }

    // MARK: Helpers

    private func makeRequest(_ method: String, _ path: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: Self.basePath + path))
        request.httpMethod = method
        request.setValue(appKey, forHTTPHeaderField: "App-Key")
        request.setValue(language, forHTTPHeaderField: "Accept-Language")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    private func authed(_ method: String, _ path: String, secret: String) -> URLRequest {
        var request = makeRequest(method, path)
        applyAuth(&request, secret: secret)
        return request
    }

    private func applyAuth(_ request: inout URLRequest, secret: String) {
        request.setValue(appKey, forHTTPHeaderField: "App-Key")
        request.setValue(installationID, forHTTPHeaderField: "X-Installation-Id")
        request.setValue(secret, forHTTPHeaderField: "X-Installation-Secret")
        request.setValue(language, forHTTPHeaderField: "Accept-Language")
    }

    private func setJSON(_ request: inout URLRequest, _ value: JSONValue) throws {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        request.httpBody = try encoder.encode(value)
    }

    private func setJSON(_ request: inout URLRequest, _ object: [String: JSONValue]) throws {
        try setJSON(&request, .object(object))
    }

    private func setBody(_ request: inout URLRequest, _ payload: MessagePayload) throws {
        if payload.images.isEmpty {
            var object: [String: JSONValue] = ["body": .string(payload.body), "diagnostics_consent": .bool(payload.diagnosticsConsent)]
            if let category = payload.category { object["category"] = .string(category) }
            if let subject = payload.subject, !subject.isEmpty { object["subject"] = .string(subject) }
            if let sessionID = payload.sessionID { object["session_id"] = .string(sessionID) }
            if let appVersion = payload.appVersion { object["app_version"] = .string(appVersion) }
            if payload.diagnosticsConsent, let appState = payload.appState { object["app_state"] = appState }
            try setJSON(&request, object)
            return
        }

        var form = MultipartForm()
        if let category = payload.category { form.field("category", category) }
        if let subject = payload.subject, !subject.isEmpty { form.field("subject", subject) }
        form.field("body", payload.body)
        form.field("diagnostics_consent", payload.diagnosticsConsent ? "true" : "false")
        if let sessionID = payload.sessionID { form.field("session_id", sessionID) }
        if let appVersion = payload.appVersion { form.field("app_version", appVersion) }
        if payload.diagnosticsConsent, let appState = payload.appState {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            form.field("app_state", String(decoding: try encoder.encode(appState), as: UTF8.self))
        }
        for image in payload.images {
            form.file("images[]", filename: image.filename, contentType: image.contentType, data: image.data)
        }
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.body
    }
}

/// `multipart/form-data` writer.
struct MultipartForm {
    let boundary = "metriowl-\(UUID().uuidString)"
    private var parts = Data()

    /// All parts followed by the closing boundary.
    var body: Data { parts + Data("--\(boundary)--\r\n".utf8) }

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    mutating func field(_ name: String, _ value: String) {
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        append(value)
        append("\r\n")
    }

    mutating func file(_ name: String, filename: String, contentType: String, data: Data) {
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(contentType)\r\n\r\n")
        parts.append(data)
        append("\r\n")
    }

    private mutating func append(_ string: String) { parts.append(Data(string.utf8)) }
}
