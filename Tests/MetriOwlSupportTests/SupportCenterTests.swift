import XCTest
@testable import MetriOwlSupport
@testable import MetriOwl

private func fixtureResponse(_ name: String) -> (Int, Data, [String: String]) {
    let fixture = try! Fixture.load(name)
    var headers = ["Content-Type": "application/json"]
    for (key, value) in fixture.responseHeaders where value != "<present>" { headers[key] = value }
    if fixture.responseHeaders["etag"] != nil { headers["ETag"] = "\"etag-0123456789abcdefgh\"" }
    return (fixture.status, fixture.responseData, headers)
}

final class SupportCenterTests: XCTestCase {
    // MARK: Registration

    func testRegistersOnceAndKeepsTheSecretInTheSecretStore() async throws {
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            return fixtureResponse("02_state_empty")
        }
        let (center, _, secrets) = makeCenter(transport: transport)

        _ = await center.refreshState(reason: .launch)
        _ = await center.refreshState(reason: .manual)

        XCTAssertEqual(transport.requests(path: "/register").count, 1)
        let state = transport.requests(path: "/state")
        XCTAssertEqual(state.count, 2)
        XCTAssertEqual(state.first?.value(forHTTPHeaderField: "X-Installation-Secret"), "EXAMPLE-INSTALLATION-SECRET-0123456789ab")
        XCTAssertEqual(state.first?.value(forHTTPHeaderField: "X-Installation-Id"), Placeholders.installation)
        XCTAssertEqual(secrets.secret(account: "\(Placeholders.appKey)|\(Placeholders.installation)"), "EXAMPLE-INSTALLATION-SECRET-0123456789ab")
    }

    func testOnFirstMessageAsksTheServerNothingUntilTheFirstMessage() async throws {
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            if request.url!.path.hasSuffix("/conversations") { return fixtureResponse("05_conversation_create") }
            return fixtureResponse("02_state_empty")
        }
        let (center, _, secrets) = makeCenter(transport: transport)
        await center.setRegistrationMode(.onFirstMessage)

        _ = await center.refreshState(reason: .launch)
        _ = await center.refreshState(reason: .manual)
        let list = try await center.conversations()
        XCTAssertEqual(list, [])
        XCTAssertEqual(transport.requests.count, 0)

        _ = try await center.createConversation(NewConversationDraft(category: .bug, subject: "Crash", body: "It closes."))
        XCTAssertEqual(transport.requests(path: "/register").count, 1)
        XCTAssertNotNil(secrets.secret(account: "\(Placeholders.appKey)|\(Placeholders.installation)"))

        _ = await center.refreshState(reason: .manual)
        XCTAssertEqual(transport.requests(path: "/state").count, 1)
    }

    func testOnFirstMessageKeepsAskingOnceRegistered() async throws {
        let transport = FakeTransport { _, _ in fixtureResponse("02_state_empty") }
        let secrets = InMemorySecretStore()
        try secrets.store("OLD-SECRET", account: "\(Placeholders.appKey)|\(Placeholders.installation)")
        let (center, _, _) = makeCenter(transport: transport, secrets: secrets)
        await center.setRegistrationMode(.onFirstMessage)

        _ = await center.refreshState(reason: .launch)

        XCTAssertEqual(transport.requests(path: "/state").count, 1)
        XCTAssertEqual(transport.requests(path: "/register").count, 0)
    }

    func testTheSecretIsNeverWrittenToDisk() async throws {
        let transport = FakeTransport { request, _ in
            request.url!.path.hasSuffix("/register") ? fixtureResponse("01_register") : fixtureResponse("02_state_empty")
        }
        let (center, storage, _) = makeCenter(transport: transport)
        _ = await center.refreshState(reason: .launch)
        let files = try FileManager.default.subpathsOfDirectory(atPath: storage.directory.path)
        for file in files {
            let url = storage.directory.appendingPathComponent(file)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            XCTAssertFalse(text.contains("EXAMPLE-INSTALLATION-SECRET"), file)
        }
    }

    func testRegistersAgainAfterInvalidInstallationAndRepeatsTheRequestOnce() async throws {
        let counter = Counter()
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            if counter.next() == 0 { return fixtureResponse("18_error_invalid_installation") }
            return fixtureResponse("07_conversation_list")
        }
        let secrets = InMemorySecretStore()
        try secrets.store("OLD-SECRET", account: "\(Placeholders.appKey)|\(Placeholders.installation)")
        let (center, _, _) = makeCenter(transport: transport, secrets: secrets)

        let list = try await center.conversations()

        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(transport.requests(path: "/register").count, 1)
        let calls = transport.requests(path: "/conversations")
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.first?.value(forHTTPHeaderField: "X-Installation-Secret"), "OLD-SECRET")
        XCTAssertEqual(calls.last?.value(forHTTPHeaderField: "X-Installation-Secret"), "EXAMPLE-INSTALLATION-SECRET-0123456789ab")
    }

    func testInvalidAppKeyIsNotRetried() async throws {
        let transport = FakeTransport { request, _ in
            request.url!.path.hasSuffix("/register") ? fixtureResponse("17_error_invalid_app_key") : fixtureResponse("17_error_invalid_app_key")
        }
        let (center, _, _) = makeCenter(transport: transport)
        do {
            _ = try await center.conversations()
            XCTFail("expected an error")
        } catch let error as SupportError {
            XCTAssertEqual(error.code, "invalid_app_key")
        }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testNotConfiguredWithoutInitialize() async {
        let storage = SupportStorage(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let center = SupportCenter(transport: FakeTransport { _, _ in fixtureResponse("02_state_empty") }, secrets: InMemorySecretStore(),
                                   storage: storage, configurationProvider: { nil })
        do {
            _ = try await center.conversations()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SupportError, .notConfigured)
        }
        let state = await center.refreshState(reason: .launch)
        XCTAssertNil(state)
    }

    // MARK: State, ETag

    func testSendsTheETagOfTheLastAnswerAndKeepsTheStateOn304() async throws {
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            if request.value(forHTTPHeaderField: "If-None-Match") != nil { return fixtureResponse("04_state_not_modified") }
            return fixtureResponse("03_state_with_unread_and_announcement")
        }
        let (center, _, _) = makeCenter(transport: transport)

        let first = await center.refreshState(reason: .launch)
        XCTAssertEqual(first?.unread, 1)
        let second = await center.refreshState(reason: .chatOpen)
        XCTAssertEqual(second?.unread, 1, "304 keeps the stored state")

        let states = transport.requests(path: "/state")
        XCTAssertNil(states[0].value(forHTTPHeaderField: "If-None-Match"))
        XCTAssertEqual(states[1].value(forHTTPHeaderField: "If-None-Match"), "\"etag-0123456789abcdefgh\"")
    }

    func testStateIsSurvivingARestart() async throws {
        let transport = FakeTransport { request, _ in
            request.url!.path.hasSuffix("/register") ? fixtureResponse("01_register") : fixtureResponse("03_state_with_unread_and_announcement")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("metriowl-restart-\(UUID().uuidString)")
        let secrets = InMemorySecretStore()
        let (first, _, _) = makeCenter(transport: transport, secrets: secrets, directory: directory)
        _ = await first.refreshState(reason: .launch)

        let (second, _, _) = makeCenter(transport: transport, secrets: secrets, directory: directory)
        let state = await second.currentState
        XCTAssertEqual(state?.unread, 1)
        XCTAssertEqual(state?.announcements.first?.title, "Der dunkle Modus ist da")
    }

    func testNoPollingInTheBackground() async throws {
        let transport = FakeTransport { request, _ in
            request.url!.path.hasSuffix("/register") ? fixtureResponse("01_register") : fixtureResponse("02_state_empty")
        }
        let (center, _, _) = makeCenter(transport: transport)
        await center.setForeground(false)
        _ = await center.refreshState(reason: .poll)
        XCTAssertEqual(transport.requests(path: "/state").count, 0)
        await center.setForeground(true)
        XCTAssertEqual(transport.requests(path: "/state").count, 1, "coming back reads the state once")
        await center.setForeground(false)
    }

    func testStateRequestsAreThrottledButChatOpenAlwaysReads() async throws {
        let transport = FakeTransport { request, _ in
            request.url!.path.hasSuffix("/register") ? fixtureResponse("01_register") : fixtureResponse("02_state_empty")
        }
        let (center, _, _) = makeCenter(transport: transport)
        _ = await center.refreshState(reason: .launch)
        _ = await center.refreshState(reason: .foreground)
        XCTAssertEqual(transport.requests(path: "/state").count, 1, "two foreground events within seconds read once")
        _ = await center.refreshState(reason: .chatOpen)
        XCTAssertEqual(transport.requests(path: "/state").count, 2)
    }

    // MARK: Queue

    func testMessageIsSentWithIdempotencyKeyAndNothingStaysQueued() async throws {
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            return fixtureResponse("05_conversation_create")
        }
        let (center, _, _) = makeCenter(transport: transport)

        let result = try await center.createConversation(NewConversationDraft(category: .bug, subject: "Crash", body: "It closes."))

        guard case let .sent(conversation) = result else { return XCTFail("expected .sent") }
        XCTAssertEqual(conversation.messages.first?.body, "The app closes as soon as I tap Settings.")
        let request = try XCTUnwrap(transport.requests(path: "/conversations").first)
        XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(request.value(forHTTPHeaderField: "Idempotency-Key"))))
        let pending = await center.pendingMessages()
        XCTAssertEqual(pending, [])
        let has = await center.hasPending
        XCTAssertFalse(has)
    }

    func testOfflineMessageIsQueuedAndRetriedWithTheSameIdempotencyKey() async throws {
        let counter = Counter()
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            if counter.next() < 2 { throw SupportError.transport("The Internet connection appears to be offline.") }
            return fixtureResponse("05_conversation_create")
        }
        let (center, _, _) = makeCenter(transport: transport)

        let result = try await center.createConversation(NewConversationDraft(category: .question, body: "Offline hello", diagnosticsConsent: false))
        guard case let .queued(pending) = result else { return XCTFail("expected .queued") }
        XCTAssertEqual(pending.body, "Offline hello")
        XCTAssertEqual(pending.category, .question)
        let listed = await center.pendingMessages()
        XCTAssertEqual(listed.map(\.id), [pending.id], "the app can show it in the list right away")

        // The next try: still offline once more, then it works.
        await center.flushOutbox(ignoreSchedule: true)
        await center.flushOutbox(ignoreSchedule: true)

        let keys = transport.requests(path: "/conversations").compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual(Set(keys).count, 1, "every retry carries the key created when the message was queued")
        let stillPending = await center.hasPending
        XCTAssertFalse(stillPending)
    }

    func testRateLimitKeepsTheItemAndWaitsForRetryAfter() async throws {
        let now = Counter()
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            if request.url!.path.hasSuffix("/messages") && now.next() == 0 {
                return (429, Data(#"{"error":"rate_limited","detail":"Too many requests."}"#.utf8), ["Retry-After": "120"])
            }
            return fixtureResponse("09_message_send")
        }
        let clock = Clock()
        let (center, _, _) = makeCenter(transport: transport, clock: { clock.now })

        let result = try await center.send(MessageDraft(body: "again"), in: Placeholders.conversation)
        guard case .queued = result else { return XCTFail("expected .queued") }

        await center.flushOutbox()   // scheduled for later: not sent yet
        XCTAssertEqual(transport.requests(path: "/messages").count, 1)

        clock.advance(121)
        await center.flushOutbox()
        XCTAssertEqual(transport.requests(path: "/messages").count, 2)
        let has = await center.hasPending
        XCTAssertFalse(has)
    }

    func testPermanentRefusalIsReportedAndNotRetried() async throws {
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            return fixtureResponse("21_error_invalid_category")
        }
        let (center, _, _) = makeCenter(transport: transport)
        do {
            _ = try await center.createConversation(NewConversationDraft(category: .unknown("complaint"), body: "Hello"))
            XCTFail("expected an error")
        } catch let error as SupportError {
            XCTAssertEqual(error.code, "invalid_category")
        }
        let has = await center.hasPending
        XCTAssertFalse(has)
        XCTAssertEqual(transport.requests(path: "/conversations").count, 1)
    }

    func testOrderIsKeptWhenTheFirstItemMustWait() async throws {
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            throw SupportError.transport("offline")
        }
        let (center, _, _) = makeCenter(transport: transport)
        _ = try await center.send(MessageDraft(body: "one"), in: Placeholders.conversation)
        _ = try await center.send(MessageDraft(body: "two"), in: Placeholders.conversation)
        let pending = await center.pendingMessages()
        XCTAssertEqual(pending.map(\.body), ["one", "two"])
        // The second send stopped at the first item instead of overtaking it.
        let posts = transport.requests(path: "/messages").compactMap { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
        XCTAssertFalse(posts.contains { $0.contains("\"two\"") })
    }

    func testValidationBeforeQueueing() async throws {
        let (center, _, _) = makeCenter(transport: FakeTransport { _, _ in fixtureResponse("01_register") })
        for draft in [NewConversationDraft(category: .bug, body: "   "),
                      NewConversationDraft(category: .bug, body: String(repeating: "a", count: 8001)),
                      NewConversationDraft(category: .bug, subject: String(repeating: "s", count: 201), body: "x")] {
            do {
                _ = try await center.createConversation(draft)
                XCTFail("expected a validation error")
            } catch let error as SupportError {
                XCTAssertTrue(["message_required", "message_too_long", "subject_too_long"].contains(error.code ?? ""))
            }
        }
        let has = await center.hasPending
        XCTAssertFalse(has)
    }

    func testPictureIsReencodedWithoutMetadataBeforeItIsQueuedAndUploaded() async throws {
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            return fixtureResponse("06_conversation_create_with_image")
        }
        let (center, _, _) = makeCenter(transport: transport)
        let original = makeJPEG()
        XCTAssertTrue(hasMetadata(original))

        _ = try await center.createConversation(NewConversationDraft(category: .problem, body: "See", images: [DraftImage(data: original)]))

        let request = try XCTUnwrap(transport.requests(path: "/conversations").first)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data") == true)
        let body = try XCTUnwrap(request.httpBody)
        let parts = extractJPEGs(body)
        XCTAssertEqual(parts.count, 1)
        XCTAssertFalse(hasMetadata(parts[0]), "uploaded picture carries no EXIF/GPS")
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("secret place"))
    }

    // MARK: Announcements

    func testAnnouncementIsRememberedLocallyWhenTheReceiptFails() async throws {
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            if request.url!.path.hasSuffix("/state") { return fixtureResponse("03_state_with_unread_and_announcement") }
            throw SupportError.transport("offline")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("metriowl-ann-\(UUID().uuidString)")
        let secrets = InMemorySecretStore()
        let (center, _, _) = makeCenter(transport: transport, secrets: secrets, directory: directory)
        _ = await center.refreshState(reason: .launch)
        let announcement = await center.announcementToPresent()
        let id = try XCTUnwrap(announcement?.id)

        await center.reportAnnouncement(id, kind: .shown)
        let after = await center.announcementToPresent()
        XCTAssertNil(after, "not shown twice")

        // App restarts offline: still not shown, receipt still queued.
        let (restarted, _, _) = makeCenter(transport: transport, secrets: secrets, directory: directory)
        let again = await restarted.announcementToPresent()
        XCTAssertNil(again)
        let queued = await restarted.hasPending
        XCTAssertTrue(queued)
    }

    func testReceiptIsRetriedWhenTheConnectionReturns() async throws {
        let online = Flag()
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            if request.url!.path.contains("/receipt") {
                if !online.value { throw SupportError.transport("offline") }
                return fixtureResponse("12_announcement_receipt")
            }
            return fixtureResponse("03_state_with_unread_and_announcement")
        }
        let (center, _, _) = makeCenter(transport: transport)
        _ = await center.refreshState(reason: .launch)
        await center.reportAnnouncement(Placeholders.announcement, kind: .shown)
        await center.reportAnnouncement(Placeholders.announcement, kind: .shown)
        var queued = await center.hasPending
        XCTAssertTrue(queued)
        online.value = true
        await center.flushOutbox(ignoreSchedule: true)
        queued = await center.hasPending
        XCTAssertFalse(queued)
        let sent = transport.requests(path: "/receipt")
        XCTAssertEqual(sent.last.flatMap { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }, #"{"kind":"shown"}"#)
    }

    // MARK: Push token

    func testPushTokenIsSentAsHexAndRetriedWithTheNextState() async throws {
        let online = Flag()
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            if request.url!.path.hasSuffix("/push-token") {
                if !online.value { throw SupportError.transport("offline") }
                return fixtureResponse("13_push_token_put")
            }
            return fixtureResponse("02_state_empty")
        }
        let (center, _, _) = makeCenter(transport: transport)
        await center.registerPushToken(Data(repeating: 0xAB, count: 32), environment: .production, announcements: true)
        XCTAssertEqual(transport.requests(path: "/push-token").count, 1)

        online.value = true
        _ = await center.refreshState(reason: .chatOpen)
        let puts = transport.requests(path: "/push-token")
        XCTAssertEqual(puts.count, 2)
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(puts.last?.httpBody)) as? [String: Any]
        XCTAssertEqual(body?["token"] as? String, String(repeating: "ab", count: 32))
        XCTAssertEqual(body?["provider"] as? String, "apns")
        XCTAssertEqual(body?["environment"] as? String, "production")
        XCTAssertEqual(body?["announcements"] as? Bool, true)

        _ = await center.refreshState(reason: .chatOpen)
        XCTAssertEqual(transport.requests(path: "/push-token").count, 2, "synced: not sent again")
    }

    func testDeleteEverythingWipesTheDevice() async throws {
        let transport = FakeTransport { request, _ in
            if request.url!.path.hasSuffix("/register") { return fixtureResponse("01_register") }
            if request.httpMethod == "GET" { return fixtureResponse("07_conversation_list") }
            return fixtureResponse("15_installation_delete")
        }
        let (center, _, secrets) = makeCenter(transport: transport)
        _ = try await center.conversations().count
        try await center.deleteEverything()
        XCTAssertNil(secrets.secret(account: "\(Placeholders.appKey)|\(Placeholders.installation)"))
        XCTAssertEqual(transport.requests.last?.httpMethod, "DELETE")
    }
}

// MARK: Helpers

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { defer { value += 1 }; return value } }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

func hasMetadata(_ data: Data) -> Bool {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
    if properties[kCGImagePropertyGPSDictionary] != nil { return true }
    if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
       exif[kCGImagePropertyExifUserComment] != nil || exif[kCGImagePropertyExifDateTimeOriginal] != nil { return true }
    if let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any], tiff[kCGImagePropertyTIFFMake] != nil || tiff[kCGImagePropertyTIFFModel] != nil { return true }
    return false
}

/// Finds JPEG streams (FFD8 … FFD9) in a multipart body.
func extractJPEGs(_ body: Data) -> [Data] {
    var result: [Data] = []
    let bytes = [UInt8](body)
    var index = 0
    while index + 2 < bytes.count {
        if bytes[index] == 0xFF, bytes[index + 1] == 0xD8, bytes[index + 2] == 0xFF {
            var end = bytes.count - 1
            while end > index + 1 && !(bytes[end - 1] == 0xFF && bytes[end] == 0xD9) { end -= 1 }
            result.append(Data(bytes[index ... end]))
            break
        }
        index += 1
    }
    return result
}
