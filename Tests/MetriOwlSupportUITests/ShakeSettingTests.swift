import XCTest
@testable import MetriOwlSupportUI

@MainActor
final class ShakeSettingTests: XCTestCase {
    override func setUp() async throws {
        UserDefaults.standard.removeObject(forKey: MetriOwlShakeSetting.defaultsKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: MetriOwlShakeSetting.defaultsKey)
    }

    func testIsOnUntilTheUserTurnsItOff() {
        XCTAssertTrue(MetriOwlShakeSetting.isEnabled)

        MetriOwlShakeSetting.isEnabled = false

        XCTAssertFalse(MetriOwlShakeSetting.isEnabled)
        XCTAssertEqual(UserDefaults.standard.object(forKey: "metriowl.shakeToReport") as? Bool, false)
    }

    /// Without `MessengerOptions(shakeToReport: true)` there is nothing to turn off, so `SupportView` shows no switch.
    func testIsOfferedOnlyWhenTheAppSwitchedShakeOn() {
        let model = SupportModel()
        XCTAssertFalse(model.offersShake)

        model.shakeConfigured = true

        XCTAssertTrue(model.offersShake)
    }
}
