import MetriOwlSupport
import SwiftUI
import UserNotifications

#if os(iOS)
import UIKit

/// Optional app delegate that connects push to the SDK. Use it with a SwiftUI app:
///
/// ```swift
/// @UIApplicationDelegateAdaptor(MetriOwlAppDelegate.self) private var appDelegate
/// ```
///
/// If your app already has an app delegate, call the same three SDK functions from yours.
open class MetriOwlAppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    open func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    open func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await SupportCenter.shared.registerPushToken(deviceToken) }
    }

    open func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        // A push may wake the app: read the state once (the only background request the SDK makes).
        await SupportCenter.shared.refreshState(reason: .manual)
        return .newData
    }

    open func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    open func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let conversationID = info["conversation_id"] as? String
        await MainActor.run {
            SupportModel.shared.requestedConversationID = conversationID
            SupportModel.shared.isChatOpen = true
        }
    }
}
#elseif os(macOS)
import AppKit

/// Optional app delegate that connects push to the SDK (see the iOS variant).
open class MetriOwlAppDelegate: NSObject, NSApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    open func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    open func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await SupportCenter.shared.registerPushToken(deviceToken) }
    }

    open func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
#endif
