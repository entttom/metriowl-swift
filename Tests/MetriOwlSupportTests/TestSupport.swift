import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import MetriOwlSupport
@testable import MetriOwl

/// A recorded request/response pair of the server's protocol tests (docs/SUPPORT_PROTOCOL.md).
struct Fixture {
    let name: String
    let json: [String: Any]

    var request: [String: Any] { json["request"] as! [String: Any] }
    var response: [String: Any] { json["response"] as! [String: Any] }
    var method: String { request["method"] as! String }
    var path: String { request["path"] as! String }
    var requestHeaders: [String: String] { (request["headers"] as? [String: String]) ?? [:] }
    var requestBody: [String: Any]? { request["body"] as? [String: Any] }
    var status: Int { response["status"] as! Int }
    var responseHeaders: [String: String] { (response["headers"] as? [String: String]) ?? [:] }

    var responseData: Data {
        guard let body = response["body"] else { return Data() }
        return try! JSONSerialization.data(withJSONObject: body)
    }

    static func load(_ file: String) throws -> Fixture {
        let url = try XCTUnwrap(Bundle.module.url(forResource: file, withExtension: "json", subdirectory: "Fixtures/support_protocol"))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return Fixture(name: file, json: json)
    }

    static func all() throws -> [Fixture] {
        let dir = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/support_protocol", withExtension: nil))
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        return try files.sorted { $0.lastPathComponent < $1.lastPathComponent }.map {
            Fixture(name: $0.deletingPathExtension().lastPathComponent, json: try JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as! [String: Any])
        }
    }

    func httpResponse(url: URL) -> HTTPURLResponse {
        var headers: [String: String] = [:]
        for (key, value) in responseHeaders { headers[key] = value == "<present>" ? "\"etag-value-0123456789\"" : value }
        if headers["retry-after"] != nil { headers["retry-after"] = "37" }
        return HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
    }
}

enum Placeholders {
    static let appKey = "A-SH-TESTKEYTESTKEYTESTKEY"
    static let installation = "sdk-demo-installation-01"
    static let secret = "EXAMPLE-INSTALLATION-SECRET-0123456789ab"
    static let conversation = "00000000-0000-4000-8000-000000000001"
    static let announcement = "00000000-0000-4000-8000-000000000001"
    static let etag = "\"abcdefghijklmnopqrstuv\""
    static let apnsToken = String(repeating: "ab", count: 32)

    static func replace(_ text: String) -> String {
        text.replacingOccurrences(of: "{app_key}", with: appKey)
            .replacingOccurrences(of: "{installation_id}", with: installation)
            .replacingOccurrences(of: "{installation_secret}", with: secret)
            .replacingOccurrences(of: "{conversation_id}", with: conversation)
            .replacingOccurrences(of: "{announcement_id}", with: announcement)
            .replacingOccurrences(of: "{etag}", with: etag)
            .replacingOccurrences(of: "{apns_token}", with: apnsToken)
    }
}

/// Answers requests from a script and records them.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Int) async throws -> (Int, Data, [String: String])

    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let handler: Handler

    init(_ handler: @escaping Handler) { self.handler = handler }

    var requests: [URLRequest] { lock.withLock { recorded } }

    func requests(path suffix: String) -> [URLRequest] {
        requests.filter { $0.url!.path.hasSuffix(suffix) }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let index = lock.withLock { () -> Int in recorded.append(request); return recorded.count - 1 }
        let (status, data, headers) = try await handler(request, index)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }

    static func json(_ status: Int, _ object: Any, headers: [String: String] = [:]) -> (Int, Data, [String: String]) {
        (status, try! JSONSerialization.data(withJSONObject: object), headers.merging(["Content-Type": "application/json"]) { a, _ in a })
    }
}

func makeCenter(transport: any HTTPTransport, secrets: InMemorySecretStore = InMemorySecretStore(),
                directory: URL? = nil, clock: @escaping @Sendable () -> Date = { Date() }) -> (SupportCenter, SupportStorage, InMemorySecretStore) {
    let dir = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("metriowl-support-\(UUID().uuidString)")
    let storage = SupportStorage(directory: dir)
    let configuration = MetriOwlConfiguration(appKey: Placeholders.appKey, baseURL: URL(string: "https://app.metriowl.example")!,
                                              installationID: Placeholders.installation, appVersion: "2.4.1", appBuildNumber: "7", locale: "en")
    let center = SupportCenter(transport: transport, secrets: secrets, storage: storage,
                               configurationProvider: { configuration }, sessionProvider: { "1765270800123456" },
                               languageProvider: { "en" }, clock: clock)
    return (center, storage, secrets)
}

/// A small valid JPEG with EXIF and GPS metadata.
func makeJPEG(width: Int = 64, height: Int = 48, withMetadata: Bool = true, color: CGColor = CGColor(red: 1, green: 1, blue: 1, alpha: 1)) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = context.makeImage()!
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)!
    var properties: [CFString: Any] = [:]
    if withMetadata {
        properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 48.2082, kCGImagePropertyGPSLatitudeRef: "N",
                                                     kCGImagePropertyGPSLongitude: 16.3738, kCGImagePropertyGPSLongitudeRef: "E"]
        properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifUserComment: "secret place", kCGImagePropertyExifDateTimeOriginal: "2026:12:09 10:00:00"]
        properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "Acme", kCGImagePropertyTIFFModel: "Phone 1"]
    }
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    CGImageDestinationFinalize(destination)
    return output as Data
}
