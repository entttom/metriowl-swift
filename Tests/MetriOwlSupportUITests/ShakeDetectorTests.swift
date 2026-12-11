#if os(iOS)
import os
import UIKit
import XCTest
@testable import MetriOwlSupportUI

@MainActor
final class ShakeDetectorTests: XCTestCase {
    private let shakes = OSAllocatedUnfairLock(initialState: 0)
    private var observer: (any NSObjectProtocol)?

    override func setUp() async throws {
        ShakeDetector.shared.enable()
        observer = NotificationCenter.default.addObserver(forName: .metriOwlDeviceDidShake, object: nil, queue: nil) { [shakes] _ in
            shakes.withLock { $0 += 1 }
        }
    }

    override func tearDown() async throws {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
    }

    /// The shake starts at the first responder and travels up to the window.
    func testShakeFromAViewReachesTheWindowOnce() {
        let window = UIWindow(frame: .zero)
        let view = UIView()
        window.addSubview(view)

        view.motionEnded(.motionShake, with: nil)

        XCTAssertEqual(shakes.withLock { $0 }, 1)
    }

    /// Only the window is hooked: other responders keep UIKit's own implementation.
    func testRespondersOutsideAWindowAreUntouched() {
        UIViewController().motionEnded(.motionShake, with: nil)
        UIView().motionEnded(.motionShake, with: nil)

        XCTAssertEqual(shakes.withLock { $0 }, 0)
    }

    func testOtherMotionsPostNothing() {
        UIWindow(frame: .zero).motionEnded(.none, with: nil)

        XCTAssertEqual(shakes.withLock { $0 }, 0)
    }
}
#endif
