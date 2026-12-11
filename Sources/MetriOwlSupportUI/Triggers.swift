import Foundation
import SwiftUI
#if os(iOS)
import ObjectiveC
import UIKit
#endif

extension Notification.Name {
    /// Posted when the device was shaken (after ``ShakeDetector`` was enabled).
    static let metriOwlDeviceDidShake = Notification.Name("com.metriowl.deviceDidShake")
}

/// Detects a shake of the device. UIKit delivers the shake to the first responder and then up the responder chain to the
/// window; the detector hooks the window so that it works wherever the focus is.
@MainActor
final class ShakeDetector {
    static let shared = ShakeDetector()
    private var enabled = false

    func enable() {
        guard !enabled else { return }
        enabled = true
        #if os(iOS)
        UIWindow.metriOwlInstallShakeHook()
        #endif
    }
}

#if os(iOS)
extension UIWindow {
    private static let hookLock = NSLock()
    nonisolated(unsafe) private static var installed = false

    static func metriOwlInstallShakeHook() {
        hookLock.lock()
        defer { hookLock.unlock() }
        guard !installed else { return }
        installed = true
        let selector = #selector(UIResponder.motionEnded(_:with:))
        guard let method = class_getInstanceMethod(UIWindow.self, selector) else { return }
        typealias MotionEnded = @convention(c) (AnyObject, Selector, Int, UIEvent?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: MotionEnded.self)
        // UIKit's implementation passes the event on to the next responder under the selector it was called with,
        // so it has to be called with the original one.
        let block: @convention(block) (UIWindow, Int, UIEvent?) -> Void = { window, motion, event in
            original(window, selector, motion, event)
            if motion == UIEvent.EventSubtype.motionShake.rawValue {
                NotificationCenter.default.post(name: .metriOwlDeviceDidShake, object: nil)
            }
        }
        let hook = imp_implementationWithBlock(block)
        // UIWindow inherits motionEnded from UIResponder: add its own method instead of changing the inherited one,
        // which every view and view controller shares.
        if !class_addMethod(UIWindow.self, selector, hook, method_getTypeEncoding(method)) {
            method_setImplementation(method, hook)
        }
    }
}
#endif
