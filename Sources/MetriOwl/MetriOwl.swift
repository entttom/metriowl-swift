import Foundation
import os

#if os(iOS) || os(visionOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ObserverTokens: @unchecked Sendable {
    var list: [any NSObjectProtocol] = []
}

/// What the other MetriOwl modules need to know about the running client.
public struct MetriOwlConfiguration: Sendable, Equatable {
    /// The public App Key (`A-SH-…`).
    public let appKey: String
    /// The base URL of the MetriOwl server, without a trailing slash.
    public let baseURL: URL
    /// The random id of this installation (see ``InstallationIdentity``).
    public let installationID: String
    /// The app version sent with events.
    public let appVersion: String
    /// The build number sent with events.
    public let appBuildNumber: String
    /// The device language (`de`, `en`, …).
    public let locale: String
}

/// The MetriOwl client used to track events.
public final class MetriOwl: NSObject, @unchecked Sendable {
    private struct State {
        var env = EnvironmentInfo.current()
        var client: MetriOwlClient?
        var configuration: MetriOwlConfiguration?
        /// Set instead of `configuration` while events go without `installation_id` and nobody asked for the id yet.
        var pendingConfiguration: PendingConfiguration?
        var observers = ObserverTokens()
    }

    /// Everything of a ``MetriOwlConfiguration`` except the installation id, which is resolved on first use.
    private struct PendingConfiguration {
        let appKey: String
        let baseURL: URL
        let installationIDOverride: String?
        let appVersion: String
        let appBuildNumber: String
        let locale: String
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let installationFileURL: URL

    /// The shared client instance.
    @objc public static let shared = MetriOwl()

    override convenience init() {
        self.init(installationFileURL: InstallationIdentity.defaultFileURL())
    }

    init(installationFileURL: URL) {
        self.installationFileURL = installationFileURL
        super.init()
    }

    /// The settings the client was initialized with, or `nil` while tracking is disabled.
    ///
    /// With `InitOptions(sendsInstallationId: false)` the installation id is stored on the device only when this is
    /// read for the first time (the support modules do that), so an app that only sends events stores nothing.
    public var configuration: MetriOwlConfiguration? {
        state.withLock { state in
            if state.configuration == nil, let pending = state.pendingConfiguration {
                state.configuration = MetriOwlConfiguration(
                    appKey: pending.appKey, baseURL: pending.baseURL,
                    installationID: InstallationIdentity.resolve(fileURL: installationFileURL,
                                                                 override: pending.installationIDOverride),
                    appVersion: pending.appVersion, appBuildNumber: pending.appBuildNumber, locale: pending.locale
                )
                state.pendingConfiguration = nil
            }
            return state.configuration
        }
    }

    /// The id of the current analytics session, or `nil` while tracking is disabled.
    public var sessionID: String? { state.withLock { $0.client?.currentSessionId } }

    /// Initializes the client with given App Key.
    /// - Parameters:
    ///   - appKey: The App Key to use.
    ///   - options: Initialization options. `InitOptions(host:)` is required.
    public func initialize(appKey: String, with options: InitOptions? = nil) {
        let parts = appKey.components(separatedBy: "-")
        if parts.count != 3 || hosts[parts[1]] == nil {
            debugPrint("The MetriOwl App Key \(appKey) is invalid. Tracking will be disabled.")
            return
        }

        guard let baseUrl = getBaseUrl(parts[1], options?.host) else {
            return
        }
        let trimmedBase = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
        guard let baseURL = URL(string: trimmedBase) else {
            debugPrint("MetriOwl: The host \(baseUrl) is not a valid URL. Tracking will be disabled.")
            return
        }

        let sendsInstallationID = options?.sendsInstallationId ?? true
        let installationID: String? = sendsInstallationID
            ? InstallationIdentity.resolve(fileURL: installationFileURL, override: options?.installationId)
            : nil

        let (env, oldObservers, oldClient): (EnvironmentInfo, ObserverTokens, MetriOwlClient?) = state.withLock { state in
            if let trackingMode = options?.trackingMode, trackingMode != .readFromEnvironment {
                state.env.isDebug = trackingMode.isDebug
            }
            if let appVersion = options?.appVersion {
                state.env.appVersion = appVersion
            }
            let old = (state.env, state.observers, state.client)
            state.observers = ObserverTokens()
            return old
        }
        for observer in oldObservers.list { NotificationCenter.default.removeObserver(observer) }

        let pending = PendingConfiguration(
            appKey: appKey, baseURL: baseURL, installationIDOverride: options?.installationId,
            appVersion: env.appVersion, appBuildNumber: env.appBuildNumber, locale: env.locale
        )
        let configuration = installationID.map { id in
            MetriOwlConfiguration(
                appKey: appKey, baseURL: baseURL, installationID: id,
                appVersion: env.appVersion, appBuildNumber: env.appBuildNumber, locale: env.locale
            )
        }

        if let oldClient { Task { @MainActor in oldClient.stopPolling() } }
        let client = MetriOwlClient(appKey: appKey, baseUrl: trimmedBase, env: env, options: options,
                                    installationId: installationID)
        state.withLock { state in
            state.client = client
            state.configuration = configuration
            state.pendingConfiguration = configuration == nil ? pending : nil
        }

        let center = NotificationCenter.default
        var observers = ObserverTokens()
        #if os(iOS) || os(visionOS)
        observers.list.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in self?.startPolling() })
        observers.list.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in self?.stopPolling() })
        #elseif os(macOS)
        observers.list.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.startPolling() })
        observers.list.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.stopPolling() })
        #endif
        let tokens = observers
        state.withLock { $0.observers = tokens }
    }

    /// Track an event using given properties.
    /// - Parameters:
    ///   - eventName: The name of the event to track.
    ///   - props: Additional given properties.
    public func trackEvent(_ eventName: String, with props: [String: Value] = [:]) {
        guard let codable = toCodableProps(from: props) else {
            return
        }

        enqueueEvent(eventName, with: codable)
    }

    /// Track errors you've caught and handled.
    /// - Parameters:
    ///   - error: The error to report.
    ///   - fatal: Whether the app can recover from the error. Fatal errors are reported with severity `fatal` and kind `crash`.
    public func trackError(_ error: Error, fatal: Bool = false) {
        enqueueErrorReport(error, fatal: fatal)
    }

    /// Initializes the client with given App Key.
    /// - Parameter appKey: The App Key to use.
    @objc public func initialize(appKey: String) {
        initialize(appKey: appKey, with: nil)
    }

    /// Initializes the client with given App Key.
    /// - Parameters:
    ///   - appKey: The App Key to use.
    ///   - options: Optional initialization options.
    @objc public func initialize(appKey: String, options: InitOptions?) {
        initialize(appKey: appKey, with: options)
    }

    /// Track an event using given properties.
    /// - Parameters:
    ///   - eventName: The name of the event to track.
    ///   - props: Additional given properties.
    @objc public func trackEvent(_ eventName: String, with props: [String: Any] = [:]) {
        guard let codable = toCodableProps(from: props) else {
            return
        }

        enqueueEvent(eventName, with: codable)
    }

    /// Track errors you've caught and handled.
    /// - Parameters:
    ///   - error: The error to report.
    ///   - fatal: Whether the app can recover from the error. Fatal errors are reported with severity `fatal` and kind `crash`.
    @objc public func trackError(_ error: NSError, fatal: Bool = false) {
        enqueueErrorReport(error, fatal: fatal)
    }

    /// Forces all queued events to be sent to the server asynchronously. Returns before the events have been sent.
    @objc public func flush() {
        Task {
            await self.flush()
        }
    }

    /// Forces all queued events to be sent to the server. Returns after the events have been sent.
    public func flush() async {
        let client = state.withLock { $0.client }
        await client?.flush()
    }

    private func enqueueEvent(_ eventName: String, with props: [String: AnyCodableValue] = [:]) {
        guard let client = state.withLock({ $0.client }) else {
            return
        }

        client.trackEvent(eventName, with: props)
    }

    private func enqueueErrorReport(_ error: Error, fatal: Bool = false) {
        guard let client = state.withLock({ $0.client }) else {
            return
        }
        if fatal {
            FatalErrorMarker.record(sessionID: client.currentSessionId, message: "\(type(of: error)): \(error.localizedDescription)")
        }

        client.trackError(error, fatal: fatal)
    }

    private func startPolling() {
        let client = state.withLock { $0.client }
        Task { @MainActor in client?.startPolling() }
    }

    private func stopPolling() {
        let client = state.withLock { $0.client }
        Task { @MainActor in client?.stopPolling() }
    }

    private let hosts = [
        "DEV": "http://localhost:3000",
        "SH": ""
    ]

    private func getBaseUrl(_ region: String, _ host: String?) -> String? {
        guard var baseURL = hosts[region] else { return nil }
        if region == "SH" {
            guard let host, !host.isEmpty else {
                debugPrint("MetriOwl: Host parameter must be defined (InitOptions(host:)). Tracking will be disabled.")
                return nil
            }
            baseURL = host
        } else if let host, !host.isEmpty {
            baseURL = host
        }

        return baseURL
    }

    private func toCodableProps(from props: [String: Value]) -> [String: AnyCodableValue]? {
        toCodableProps(from: props as [String: Any])
    }

    private func toCodableProps(from props: [String: Any]) -> [String: AnyCodableValue]? {
        var codableProps: [String: AnyCodableValue] = [:]
        for (key, value) in props {
            if let intValue = value as? Int {
                codableProps[key] = .integer(intValue)
            } else if let doubleValue = value as? Double {
                codableProps[key] = .double(doubleValue)
            } else if let stringValue = value as? String {
                codableProps[key] = .string(stringValue)
            } else if let floatValue = value as? Float {
                codableProps[key] = .float(floatValue)
            } else if let boolValue = value as? Bool {
                codableProps[key] = .boolean(boolValue)
            } else {
                debugPrint("MetriOwl: Props with key \(key) has an unsupported value type. Supported types are: String, Int, Double, Float and Boolean. Event will be discarded")
                return nil
            }
        }
        return codableProps
    }
}
