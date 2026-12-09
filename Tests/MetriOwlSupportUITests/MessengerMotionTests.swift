import SwiftUI
import XCTest
@testable import MetriOwlSupportUI

final class MessengerMotionTests: XCTestCase {
    func testReduceMotionUsesAShortCrossFade() {
        XCTAssertEqual(MessengerMotion.chatAnimation(reduceMotion: true), .easeInOut(duration: 0.18))
        XCTAssertTrue(MessengerMotion.isCrossFade(reduceMotion: true))
    }

    func testNormalMotionUsesTheSpring() {
        XCTAssertNotEqual(MessengerMotion.chatAnimation(reduceMotion: false), MessengerMotion.chatAnimation(reduceMotion: true))
        XCTAssertFalse(MessengerMotion.isCrossFade(reduceMotion: false))
    }
}
