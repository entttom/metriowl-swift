import XCTest
@testable import MetriOwlSupport

/// Parsers are fed with `response.body` and the requests the SDK builds are compared to `request` of the recorded protocol files.
final class ProtocolFixtureTests: XCTestCase {
    private let api = SupportAPI(baseURL: URL(string: "https://app.metriowl.example")!, appKey: Placeholders.appKey,
                                 installationID: Placeholders.installation, language: "en")

    func testAllTwentyFourFixturesAreCopied() throws {
        XCTAssertEqual(try Fixture.all().count, 24)
    }

    // MARK: Responses

    func testResponsesDecode() throws {
        let decoder = SupportJSON.decoder()
        for fixture in try Fixture.all() where fixture.status < 300 && fixture.response["body"] != nil {
            let data = fixture.responseData
            switch fixture.name {
            case "01_register":
                let value = try decoder.decode(RegistrationResponse.self, from: data)
                XCTAssertEqual(value.installationId, "sdk-demo-installation-01")
                XCTAssertFalse(value.secret.isEmpty)
            case "02_state_empty", "03_state_with_unread_and_announcement":
                let state = try decoder.decode(SupportState.self, from: data)
                if fixture.name.hasPrefix("03") {
                    XCTAssertEqual(state.unread, 1)
                    XCTAssertEqual(state.conversations.first?.status, .waitingForUser)
                    XCTAssertEqual(state.conversations.first?.category, .bug)
                    XCTAssertEqual(state.expectedResponse, "few_hours")
                    XCTAssertEqual(state.announcements.count, 1)
                    XCTAssertEqual(state.announcements.first?.cta?.label, "Open settings")
                    XCTAssertNotNil(state.announcements.first?.imagePath)
                    XCTAssertTrue(state.settings.shakeEnabled)
                } else {
                    XCTAssertEqual(state.unread, 0)
                    XCTAssertTrue(state.announcements.isEmpty)
                }
            case "05_conversation_create", "06_conversation_create_with_image", "08_conversation_get":
                let conversation = try decoder.decode(Conversation.self, from: data)
                XCTAssertFalse(conversation.messages.isEmpty)
                XCTAssertEqual(conversation.messages.first?.author, .user)
                if fixture.name.hasPrefix("06") { XCTAssertEqual(conversation.messages.first?.attachments.first?.contentType, "image/jpeg") }
                if fixture.name.hasPrefix("08") {
                    XCTAssertEqual(conversation.messages.last?.author, .team)
                    XCTAssertEqual(conversation.unread, 1)
                    XCTAssertEqual(conversation.messages.last?.attachments.first?.url.hasPrefix("/api/v0/support/attachments/"), true)
                }
            case "07_conversation_list":
                let list = try decoder.decode(ConversationListResponse.self, from: data)
                XCTAssertEqual(list.conversations.first?.preview, "We are looking into it.")
                XCTAssertEqual(list.conversations.first?.lastMessageAt, SupportJSON.parseDate("2026-12-09T10:00:00.000000Z"))
            case "09_message_send":
                let message = try decoder.decode(SentMessage.self, from: data)
                XCTAssertEqual(message.conversationStatus, .open)
            case "10_conversation_read":
                XCTAssertEqual(try decoder.decode(ReadResponse.self, from: data).unread, 0)
            case "11_conversation_rating":
                XCTAssertEqual(try decoder.decode(RatingResponse.self, from: data).rating, .helpful)
            case "12_announcement_receipt":
                XCTAssertTrue(try decoder.decode(ReceiptResponse.self, from: data).recorded)
            case "13_push_token_put":
                break
            default:
                XCTFail("unhandled fixture \(fixture.name)")
            }
        }
    }

    func testDatesWithMicrosecondsAndWithoutFractionParse() {
        XCTAssertEqual(SupportJSON.parseDate("2026-12-09T10:00:00.000000Z")?.timeIntervalSince1970, 1_796_810_400)
        XCTAssertEqual(SupportJSON.parseDate("2026-12-09T10:00:00Z")?.timeIntervalSince1970, 1_796_810_400)
        XCTAssertNotNil(SupportJSON.parseDate("2026-12-09T10:00:00.123456Z"))
        XCTAssertNil(SupportJSON.parseDate("yesterday"))
    }

    func testUnknownValuesAndFieldsAreTolerated() throws {
        let json = """
        {"id":"x","category":"future_kind","subject":null,"status":"snoozed","rating":"meh","created_at":"2026-12-09T10:00:00.000000Z",
         "last_message_at":"2026-12-09T10:00:00.000000Z","unread":0,"preview":null,"new_field":{"a":1}}
        """
        let conversation = try SupportJSON.decoder().decode(Conversation.self, from: Data(json.utf8))
        XCTAssertEqual(conversation.category, .unknown("future_kind"))
        XCTAssertEqual(conversation.status, .unknown("snoozed"))
        XCTAssertNil(conversation.rating)
        XCTAssertEqual(conversation.messages, [])
    }

    func testErrorFixturesMapToErrors() throws {
        for fixture in try Fixture.all() where fixture.status >= 400 {
            let url = URL(string: "https://app.metriowl.example\(fixture.path)")!
            let response = fixture.httpResponse(url: url)
            XCTAssertThrowsError(try api.check(fixture.responseData, response), fixture.name) { error in
                guard case let SupportError.api(status, code, detail, retryAfter) = error else { return XCTFail("\(error)") }
                XCTAssertEqual(status, fixture.status)
                XCTAssertEqual(code, (fixture.response["body"] as? [String: Any])?["error"] as? String)
                XCTAssertFalse(detail.isEmpty)
                XCTAssertEqual(retryAfter, fixture.status == 429 ? 37 : nil)
            }
        }
    }

    func testRetryabilityOfErrors() {
        func error(_ status: Int, _ code: String = "x") -> SupportError { .api(status: status, code: code, detail: "", retryAfter: nil) }
        XCTAssertTrue(error(429).isRetryable)
        XCTAssertTrue(error(500).isRetryable)
        XCTAssertTrue(error(503).isRetryable)
        XCTAssertTrue(error(408).isRetryable)
        XCTAssertTrue(SupportError.transport("offline").isRetryable)
        XCTAssertFalse(error(422).isRetryable)
        XCTAssertFalse(error(404).isRetryable)
        XCTAssertFalse(error(401).isRetryable)
        XCTAssertTrue(error(401, "invalid_installation").isInvalidInstallation)
    }

    // MARK: Requests

    private func assertMatches(_ request: URLRequest, _ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(request.httpMethod, fixture.method, fixture.name, file: file, line: line)
        XCTAssertEqual(request.url?.path, Placeholders.replace(fixture.path), fixture.name, file: file, line: line)
        for (key, value) in fixture.requestHeaders {
            XCTAssertEqual(request.value(forHTTPHeaderField: key), Placeholders.replace(value), "\(fixture.name) header \(key)", file: file, line: line)
        }
    }

    private func jsonBody(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func assertSubset(_ expected: [String: Any], of actual: [String: Any], _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        for (key, value) in expected {
            XCTAssertEqual(NSDictionary(dictionary: [key: value]), NSDictionary(dictionary: [key: actual[key] as Any]), "\(name) field \(key)", file: file, line: line)
        }
    }

    func testRegisterRequest() throws {
        let fixture = try Fixture.load("01_register")
        let request = try api.register(platform: "ios")
        assertMatches(request, fixture)
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Installation-Secret"))
        let body = try jsonBody(request)
        XCTAssertEqual(body["installation_id"] as? String, Placeholders.installation)
        XCTAssertEqual(body["platform"] as? String, "ios")
        XCTAssertEqual(body["locale"] as? String, "en")
    }

    func testStateRequests() throws {
        assertMatches(api.state(secret: Placeholders.secret, etag: nil), try Fixture.load("02_state_empty"))
        let fixture = try Fixture.load("04_state_not_modified")
        let request = api.state(secret: Placeholders.secret, etag: Placeholders.etag)
        assertMatches(request, fixture)
        XCTAssertNil(api.state(secret: Placeholders.secret, etag: nil).value(forHTTPHeaderField: "If-None-Match"))
    }

    func testConversationRequests() throws {
        assertMatches(api.conversations(secret: Placeholders.secret), try Fixture.load("07_conversation_list"))
        assertMatches(api.conversation(id: Placeholders.conversation, secret: Placeholders.secret), try Fixture.load("08_conversation_get"))
        assertMatches(api.markRead(conversationID: Placeholders.conversation, secret: Placeholders.secret), try Fixture.load("10_conversation_read"))
        let rating = try Fixture.load("11_conversation_rating")
        let request = try api.rate(conversationID: Placeholders.conversation, rating: .helpful, secret: Placeholders.secret)
        assertMatches(request, rating)
        assertSubset(try XCTUnwrap(rating.requestBody), of: try jsonBody(request), rating.name)
        assertMatches(api.conversation(id: "00000000-0000-4000-8000-000000000000", secret: Placeholders.secret), try Fixture.load("19_error_not_found"))
    }

    private func payload(from body: [String: Any]) -> MessagePayload {
        var appState: JSONValue?
        if let object = body["app_state"], let data = try? JSONSerialization.data(withJSONObject: object) {
            appState = try? JSONDecoder().decode(JSONValue.self, from: data)
        }
        return MessagePayload(category: body["category"] as? String, subject: body["subject"] as? String, body: body["body"] as? String ?? "",
                              diagnosticsConsent: body["diagnostics_consent"] as? Bool ?? false, sessionID: body["session_id"] as? String,
                              appVersion: body["app_version"] as? String, appState: appState)
    }

    func testCreateConversationRequestsMatchTheRecordedOnes() throws {
        for name in ["05_conversation_create", "20_error_message_required", "21_error_invalid_category"] {
            let fixture = try Fixture.load(name)
            var localized = api
            localized.language = fixture.requestHeaders["Accept-Language"] ?? "en"
            let request = try localized.createConversation(payload(from: try XCTUnwrap(fixture.requestBody)),
                                                    idempotencyKey: fixture.requestHeaders["Idempotency-Key"] ?? "k", secret: Placeholders.secret)
            assertMatches(request, fixture)
            assertSubset(try XCTUnwrap(fixture.requestBody), of: try jsonBody(request), name)
        }
    }

    func testMessageRequestMatchesTheRecordedOne() throws {
        for name in ["09_message_send", "23_error_rate_limited"] {
            let fixture = try Fixture.load(name)
            let request = try api.sendMessage(conversationID: Placeholders.conversation, payload(from: try XCTUnwrap(fixture.requestBody)),
                                              idempotencyKey: fixture.requestHeaders["Idempotency-Key"] ?? "k", secret: Placeholders.secret)
            assertMatches(request, fixture)
            assertSubset(try XCTUnwrap(fixture.requestBody), of: try jsonBody(request), name)
        }
    }

    func testAppStateIsOnlySentWithConsent() throws {
        var p = MessagePayload(category: "bug", subject: nil, body: "x", diagnosticsConsent: false, appState: ["screen": "settings"])
        XCTAssertNil(try jsonBody(api.createConversation(p, idempotencyKey: "k", secret: "s"))["app_state"])
        p.diagnosticsConsent = true
        XCTAssertNotNil(try jsonBody(api.createConversation(p, idempotencyKey: "k", secret: "s"))["app_state"])
    }

    func testMultipartRequestWithImageMatchesTheRecordedOne() throws {
        let fixture = try Fixture.load("06_conversation_create_with_image")
        let multipart = try XCTUnwrap(fixture.request["multipart"] as? [String: Any])
        let fields = try XCTUnwrap(multipart["fields"] as? [String: String])
        let file = try XCTUnwrap((multipart["files"] as? [[String: String]])?.first)
        var p = payload(from: fields.mapValues { $0 as Any })
        p.diagnosticsConsent = fields["diagnostics_consent"] == "true"
        p.images = [PreparedImage(data: Data([0xFF, 0xD8, 0xFF, 0xD9]), contentType: file["content_type"]!, filename: "image-1.jpg")]
        let request = try api.createConversation(p, idempotencyKey: fixture.requestHeaders["Idempotency-Key"]!, secret: Placeholders.secret)
        assertMatches(request, fixture)

        let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.hasSuffix("--\(boundary)--\r\n"))
        for (name, value) in fields {
            XCTAssertTrue(body.contains("name=\"\(name)\"\r\n\r\n\(value)\r\n"), "field \(name)")
        }
        XCTAssertTrue(body.contains("name=\"\(file["field"]!)\"; filename=\""))
        XCTAssertTrue(body.contains("Content-Type: image/jpeg"))
    }

    func testReceiptAndPushRequests() throws {
        let receipt = try Fixture.load("12_announcement_receipt")
        let receiptRequest = try api.receipt(announcementID: Placeholders.announcement, kind: .shown, secret: Placeholders.secret)
        assertMatches(receiptRequest, receipt)
        assertSubset(try XCTUnwrap(receipt.requestBody), of: try jsonBody(receiptRequest), receipt.name)

        let put = try Fixture.load("13_push_token_put")
        let putRequest = try api.putPushToken(token: Placeholders.apnsToken, environment: "production", announcements: true, secret: Placeholders.secret)
        assertMatches(putRequest, put)
        let expected = try XCTUnwrap(put.requestBody).mapValues { ($0 as? String).map(Placeholders.replace) ?? $0 }
        assertSubset(expected, of: try jsonBody(putRequest), put.name)

        XCTAssertNil(try jsonBody(api.putPushToken(token: "aa", environment: "sandbox", announcements: nil, secret: "s"))["announcements"])

        assertMatches(api.deletePushToken(secret: Placeholders.secret), try Fixture.load("14_push_token_delete"))
        assertMatches(api.deleteInstallation(secret: Placeholders.secret), try Fixture.load("15_installation_delete"))
    }

    func testMissingHeadersFixtureShowsWhyTheAppKeyIsAlwaysSent() throws {
        let fixture = try Fixture.load("16_error_missing_app_key")
        XCTAssertTrue(fixture.requestHeaders.isEmpty)
        XCTAssertEqual(api.conversations(secret: "s").value(forHTTPHeaderField: "App-Key"), Placeholders.appKey)
    }

    func testResourcePathsAreRestrictedToTheSupportArea() {
        XCTAssertNotNil(api.resource(path: "/api/v0/support/attachments/abc", secret: "s"))
        XCTAssertNotNil(api.resource(path: "/api/v0/support/announcements/abc/image", secret: "s"))
        XCTAssertNil(api.resource(path: "https://evil.example/x", secret: "s"))
        XCTAssertNil(api.resource(path: "/api/v1/other", secret: "s"))
        XCTAssertNil(api.resource(path: "/api/v0/support/../../x", secret: "s"))
    }

    func testBackoff() {
        let backoff = Backoff(base: 45, maximum: 600)
        XCTAssertEqual(backoff.delay(failures: 0), 45)
        XCTAssertEqual(backoff.delay(failures: 1), 90)
        XCTAssertEqual(backoff.delay(failures: 2), 180)
        XCTAssertEqual(backoff.delay(failures: 10), 600)
        XCTAssertEqual(backoff.delay(failures: 0, retryAfter: 120), 120, "Retry-After is a lower bound")
        XCTAssertEqual(backoff.delay(failures: 3, retryAfter: 10), 360)
        XCTAssertEqual(backoff.delay(failures: 0, jitter: 0), 45 * 0.9, accuracy: 0.001)
        XCTAssertEqual(backoff.delay(failures: 0, jitter: 1), 45 * 1.1, accuracy: 0.001)
    }
}
