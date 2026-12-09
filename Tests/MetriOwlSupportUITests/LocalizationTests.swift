import XCTest
@testable import MetriOwlSupportUI

/// Every text of the UI exists in German and English.
final class LocalizationTests: XCTestCase {
    private func sourceKeys() throws -> Set<String> {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MetriOwlSupportUI")
        let regex = try NSRegularExpression(pattern: #"tr\("((?:[^"\\]|\\.)*)"\)"#)
        var keys = Set<String>()
        for url in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) { keys.insert(String(text[range])) }
            }
        }
        return keys
    }

    private func strings(_ language: String) throws -> [String: String] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MetriOwlSupportUI/Resources/\(language).lproj/Localizable.strings")
        let table = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: String]
        return try XCTUnwrap(table, "\(language).lproj/Localizable.strings does not parse")
    }

    func testEveryKeyHasGermanAndEnglish() throws {
        let english = try strings("en")
        let german = try strings("de")
        let keys = try sourceKeys()
        XCTAssertGreaterThan(keys.count, 40)
        for key in keys {
            XCTAssertEqual(english[key].map { !$0.isEmpty }, true, "en: \(key)")
            let de = german[key]
            XCTAssertEqual(de.map { !$0.isEmpty }, true, "de: \(key)")
            if key.count > 12 { XCTAssertNotEqual(de, key, "German text must be translated: \(key)") }
        }
        XCTAssertEqual(Set(english.keys), Set(german.keys), "both languages have the same keys")
    }

    func testBundleResolvesGermanAndEnglish() throws {
        for (language, expected) in [("de", "Weiter"), ("en", "Continue")] {
            let path = try XCTUnwrap(metriOwlSupportUIBundle.path(forResource: language, ofType: "lproj"), "\(language).lproj missing in the built bundle")
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(bundle.localizedString(forKey: "Continue", value: nil, table: nil), expected)
        }
    }

    func testPushPromptUsesOnlyTheNeutralContinueText() throws {
        // Apple 5.1.1(iv): the pre-prompt button never tells the user how to answer.
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MetriOwlSupportUI/PushPrompt.swift"), encoding: .utf8)
        let promptStart = try XCTUnwrap(source.range(of: "public struct PushPromptView"))
        let promptEnd = try XCTUnwrap(source.range(of: "/// The notification row"))
        let prompt = String(source[promptStart.lowerBound ..< promptEnd.lowerBound])
        XCTAssertEqual(prompt.components(separatedBy: "Button").count - 1, 1, "exactly one button")
        XCTAssertTrue(prompt.contains(#"tr("Continue")"#))
        for forbidden in ["Allow", "Erlauben", "Enable", "Later", "Später", "Skip", "Not now", "Nicht jetzt", "xmark", "dismiss", "Cancel"] {
            XCTAssertFalse(prompt.contains(forbidden), "pre-prompt must not contain \(forbidden)")
        }
        XCTAssertTrue(prompt.contains("interactiveDismissDisabled"))
        XCTAssertTrue(prompt.contains("requestSystemPermission"))
    }
}
