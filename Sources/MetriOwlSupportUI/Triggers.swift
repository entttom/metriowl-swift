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
        let original = #selector(UIResponder.motionEnded(_:with:))
        let replacement = #selector(UIWindow.metriOwl_motionEnded(_:with:))
        guard let originalMethod = class_getInstanceMethod(UIWindow.self, original),
              let replacementMethod = class_getInstanceMethod(UIWindow.self, replacement) else { return }
        method_exchangeImplementations(originalMethod, replacementMethod)
    }

    @objc func metriOwl_motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        // After the exchange this name runs the original implementation.
        metriOwl_motionEnded(motion, with: event)
        if motion == .motionShake {
            NotificationCenter.default.post(name: .metriOwlDeviceDidShake, object: nil)
        }
    }
}
#endif
