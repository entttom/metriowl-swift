import XCTest
@testable import MetriOwl

private actor Capture: URLSessionProtocol {
    let received: XCTestExpectation
    private(set) var requests: [URLRequest] = []
    init(_ received: XCTestExpectation) { self.received = received }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        received.fulfill()
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil)!)
    }
}

final class HostTests: XCTestCase {
    private let env = EnvironmentInfo(isDebug: true, osName: "iOS", osVersion: "26.0", appVersion: "1.0", deviceModel: "iPhone")

    @MainActor func testEventsWithoutInstallationIdCarryNone() async throws {
        let received = expectation(description: "events request")
        let capture = Capture(received)
        let client = MetriOwlClient(appKey: "A-SH-TESTKEY", baseUrl: "https://app.metriowl.example", env: env,
                                    options: InitOptions(flushInterval: 3600, sendsInstallationId: false), installationId: nil, session: capture)
        defer { client.stopPolling() }
        await client.trackEvent("opened", with: ["screen": .string("home")])
        await client.flush()
        await fulfillment(of: [received], timeout: 2)

        let captured = await capture.requests
        let request = try XCTUnwrap(captured.first)
        let events = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [[String: Any]])
        let props = try XCTUnwrap(events.first?["props"] as? [String: Any])
        XCTAssertNil(props["installation_id"])
        XCTAssertEqual(props["screen"] as? String, "home")
    }

    @MainActor func testEventsGoToTheConfiguredMetriOwlHostWithAppKeyAndInstallationId() async throws {
        let received = expectation(description: "events request")
        let capture = Capture(received)
        let client = MetriOwlClient(appKey: "A-SH-TESTKEY", baseUrl: "https://app.metriowl.example", env: env,
                                    options: InitOptions(flushInterval: 3600), installationId: "install-0123456789", session: capture)
        defer { client.stopPolling() }
        await client.trackEvent("opened", with: ["screen": .string("home")])
        await client.flush()
        await fulfillment(of: [received], timeout: 2)

        let captured = await capture.requests
        let request = try XCTUnwrap(captured.first)
        XCTAssertEqual(request.url?.absoluteString, "https://app.metriowl.example/api/v0/events")
        XCTAssertEqual(request.value(forHTTPHeaderField: "App-Key"), "A-SH-TESTKEY")
        let events = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [[String: Any]])
        let props = try XCTUnwrap(events.first?["props"] as? [String: Any])
        XCTAssertEqual(props["installation_id"] as? String, "install-0123456789")
        XCTAssertEqual(props["screen"] as? String, "home")
        let system = try XCTUnwrap(events.first?["systemProps"] as? [String: Any])
        XCTAssertEqual((system["sdkVersion"] as? String)?.hasPrefix("metriowl-swift@"), true)
    }

    @MainActor func testExplicitInstallationIdPropWins() async throws {
        let received = expectation(description: "events request")
        let capture = Capture(received)
        let client = MetriOwlClient(appKey: "A-SH-TESTKEY", baseUrl: "https://x.example", env: env,
                                    options: InitOptions(flushInterval: 3600), installationId: "install-0123456789", session: capture)
        defer { client.stopPolling() }
        await client.trackEvent("opened", with: ["installation_id": .string("explicit-installation-id")])
        await client.flush()
        await fulfillment(of: [received], timeout: 2)
        let captured = await capture.requests
        let request = try XCTUnwrap(captured.first)
        let events = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [[String: Any]])
        XCTAssertEqual((events.first?["props"] as? [String: Any])?["installation_id"] as? String, "explicit-installation-id")
    }

    func testInitializeWithoutHostDisablesTracking() {
        let instance = MetriOwl()
        instance.initialize(appKey: "A-SH-TESTKEY")
        XCTAssertNil(instance.configuration)
    }

    func testInvalidKeyDisablesTracking() {
        let instance = MetriOwl()
        instance.initialize(appKey: "nonsense", with: InitOptions(host: "https://x.example"))
        XCTAssertNil(instance.configuration)
    }
}
