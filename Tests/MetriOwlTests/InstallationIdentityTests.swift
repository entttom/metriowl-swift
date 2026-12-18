import XCTest
@testable import MetriOwl

final class InstallationIdentityTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("metriowl-id-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var file: URL { directory.appendingPathComponent(InstallationIdentity.fileName) }

    /// The file the Aptabase integration guide (docs/PRODUCT_ANALYTICS_SDK.md) tells apps to write.
    func testKeepsTheIdWrittenByTheAptabaseWrapper() throws {
        let legacy = "3f2b8c1e-5a77-4d0e-9b53-0c1d2e3f4a5b"
        try Data(legacy.utf8).write(to: file)

        XCTAssertEqual(InstallationIdentity.resolve(fileURL: file), legacy)
        XCTAssertEqual(InstallationIdentity.resolve(fileURL: file), legacy)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), legacy, "the file is not rewritten")
    }

    func testFileNameMatchesTheWrapperConvention() {
        XCTAssertEqual(InstallationIdentity.fileName, "analytics-installation-id")
        XCTAssertEqual(InstallationIdentity.defaultFileURL().lastPathComponent, "analytics-installation-id")
    }

    func testTrimsWhitespaceAroundTheStoredId() throws {
        try Data("sdk-demo-installation-01\n".utf8).write(to: file)
        XCTAssertEqual(InstallationIdentity.resolve(fileURL: file), "sdk-demo-installation-01")
    }

    func testCreatesAndPersistsALowercaseUUID() throws {
        let first = InstallationIdentity.resolve(fileURL: file)
        XCTAssertEqual(first, first.lowercased())
        XCTAssertNotNil(UUID(uuidString: first))
        XCTAssertEqual(InstallationIdentity.resolve(fileURL: file), first)
        let values = try file.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testInvalidStoredIdIsReplaced() throws {
        try Data("short".utf8).write(to: file)
        let id = InstallationIdentity.resolve(fileURL: file)
        XCTAssertNotEqual(id, "short")
        XCTAssertTrue(InstallationIdentity.isValid(id))
    }

    func testExplicitIdWinsAndIsStored() {
        XCTAssertEqual(InstallationIdentity.resolve(fileURL: file, override: "my-own-installation-id"), "my-own-installation-id")
        XCTAssertEqual(InstallationIdentity.resolve(fileURL: file), "my-own-installation-id")
    }

    func testValidation() {
        XCTAssertTrue(InstallationIdentity.isValid("abcdefgh"))
        XCTAssertTrue(InstallationIdentity.isValid(String(repeating: "a", count: 64)))
        XCTAssertFalse(InstallationIdentity.isValid("abcdefg"))
        XCTAssertFalse(InstallationIdentity.isValid(String(repeating: "a", count: 65)))
        XCTAssertFalse(InstallationIdentity.isValid("has space in it"))
        XCTAssertFalse(InstallationIdentity.isValid("umlaut-\u{00E4}-installation"))
    }

    func testResetForgetsTheId() {
        let first = InstallationIdentity.resolve(fileURL: file)
        InstallationIdentity.reset(fileURL: file)
        XCTAssertNotEqual(InstallationIdentity.resolve(fileURL: file), first)
    }

    func testInitOptionsIgnoresAnInvalidInstallationId() {
        XCTAssertNil(InitOptions(installationId: "x").installationId)
        XCTAssertEqual(InitOptions(installationId: "valid-installation-id").installationId, "valid-installation-id")
        XCTAssertTrue(InitOptions().sendsInstallationId)
        XCTAssertFalse(InitOptions(sendsInstallationId: false).sendsInstallationId)
    }

    func testStoresNothingWhileEventsGoWithoutTheId() {
        let client = MetriOwl(installationFileURL: file)
        client.initialize(appKey: "A-SH-0000000000", with: InitOptions(host: "https://invalid.invalid", sendsInstallationId: false))

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "an app that only sends events stores no id")

        let id = client.configuration?.installationID
        XCTAssertNotNil(id, "the support modules still get an id when they ask")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), id, "and it is stored from then on")
        XCTAssertEqual(client.configuration?.installationID, id)
    }

    func testStoresTheIdAtStartWhenEventsCarryIt() {
        let client = MetriOwl(installationFileURL: file)
        client.initialize(appKey: "A-SH-0000000000", with: InitOptions(host: "https://invalid.invalid"))

        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), client.configuration?.installationID)
    }
}

final class FatalErrorMarkerTests: XCTestCase {
    func testRecordAndTakeOnce() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("marker-\(UUID().uuidString).json")
        FatalErrorMarker.record(sessionID: "1765270800123456", message: "Crash", fileURL: url)
        let marker = FatalErrorMarker.take(fileURL: url)
        XCTAssertEqual(marker?.sessionID, "1765270800123456")
        XCTAssertEqual(marker?.message, "Crash")
        XCTAssertNil(FatalErrorMarker.take(fileURL: url), "offered once")
    }

    func testMessageIsShortened() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("marker-\(UUID().uuidString).json")
        FatalErrorMarker.record(sessionID: "s", message: String(repeating: "x", count: 1000), fileURL: url)
        XCTAssertEqual(FatalErrorMarker.take(fileURL: url)?.message.count, 300)
    }

}
