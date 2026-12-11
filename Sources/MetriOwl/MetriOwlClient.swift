import Foundation

@MainActor
final class MetriOwlClient {
    private static let sdkVersion = "metriowl-swift@0.2.1"
    // Session expires after 1 hour of inactivity
    private static let sessionTimeout: TimeInterval = 1 * 60 * 60

    nonisolated private let sessionBox = SessionBox(MetriOwlClient.newSessionId())
    private var sessionId: String {
        get { sessionBox.value }
        set { sessionBox.value = newValue }
    }
    private let installationId: String?
    private var lastTouched = Date()
    private var flushTimer: Timer?
    private let eventDispatcher: EventDispatcher
    private let errorDispatcher: ErrorDispatcher
    private let env: EnvironmentInfo
    private let flushInterval: Double
    private var pauseFlushTimer: Bool = false

    nonisolated init(appKey: String, baseUrl: String, env: EnvironmentInfo, options: InitOptions?, installationId: String? = nil, session: URLSessionProtocol = URLSession.shared) {
        self.installationId = installationId
        flushInterval = options?.flushInterval ?? (env.isDebug ? 2.0 : 60.0)
        self.env = env

        eventDispatcher = EventDispatcher(appKey: appKey, baseUrl: baseUrl, env: env, session: session)
        errorDispatcher = ErrorDispatcher(appKey: appKey, baseUrl: baseUrl, env: env, session: session)
        
        // Extensions and clients initialized after activation may never receive
        // a foreground notification. Begin normal delivery immediately.
        Task { @MainActor [self] in startPolling() }
    }

    /// Begins tracking an event asynchronously.
    nonisolated public func trackEvent(_ eventName: String, with props: [String: AnyCodableValue] = [:]) {
        Task { @MainActor in
            await trackEvent(eventName, with: props)
        }
    }

    /// The id of the current analytics session (a new one starts after an hour of inactivity).
    nonisolated var currentSessionId: String { sessionBox.value }

    public func trackEvent(_ eventName: String, with props: [String: AnyCodableValue] = [:]) async {
        evaluateSessionId()

        var props = props
        if let installationId, props["installation_id"] == nil {
            props["installation_id"] = .string(installationId)
        }

        let evt = Event(timestamp: Date(),
                        sessionId: sessionId,
                        eventName: eventName,
                        systemProps: Event.SystemProps(
                            isDebug: env.isDebug,
                            locale: env.locale,
                            osName: env.osName,
                            osVersion: env.osVersion,
                            appVersion: env.appVersion,
                            appBuildNumber: env.appBuildNumber,
                            sdkVersion: MetriOwlClient.sdkVersion,
                            deviceModel: env.deviceModel
                        ),
                        props: props)

        await eventDispatcher.enqueue(evt)
    }
    
    /// Begins tracking an error asynchronously. The stack trace is captured here, on the caller's
    /// thread, so it points at the call site rather than at the task that delivers the report.
    nonisolated public func trackError(_ error: any Error, fatal: Bool = false) {
        let stackTrace = ErrorReport.captureStackTrace()
        Task { @MainActor in
            await trackError(error, fatal: fatal, stackTrace: stackTrace)
        }
    }

    public func trackError(_ error: any Error, fatal: Bool = false, stackTrace: String? = nil) async {
        evaluateSessionId()

        let errorReport = ErrorReport.build(error, fatal: fatal, sessionId: sessionId, sdkVersion: MetriOwlClient.sdkVersion, env: env, stackTrace: stackTrace)

        await errorDispatcher.enqueue(errorReport)

        // Errors are high-value: attempt delivery right away instead of waiting for the next
        // poll tick. Failures stay queued for the regular flushes.
        await errorDispatcher.flush()
    }

    public func startPolling() {
        stopPolling()

        flushTimer = Timer.scheduledTimer(withTimeInterval: flushInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.timerFlushSync() }
        }
    }

    public func stopPolling() {
        flushTimer?.invalidate()
        flushTimer = nil
        
        Task {
            await flush()
        }
        
    }

    public func flush() async {
        await eventDispatcher.flush()
        await errorDispatcher.flush()
    }
    
    private func evaluateSessionId() {
        let now = Date()
        if lastTouched.distance(to: now) > MetriOwlClient.sessionTimeout {
            sessionId = MetriOwlClient.newSessionId()
        }
        lastTouched = now
    }
    
    nonisolated private static func newSessionId() -> String {
        let epochInSeconds = UInt64(Date().timeIntervalSince1970)
        let random = UInt64.random(in: 0...99999999)
        return String(epochInSeconds * 100000000 + random)
    }

    private func timerFlushSync() {
        if !pauseFlushTimer {
            Task {
                self.pauseFlushTimer = true
                await self.flush()
                self.pauseFlushTimer = false
            }
        }
    }
}


/// The session id is read from other threads (support requests carry it), so it lives behind a lock.
final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: String

    init(_ value: String) { current = value }

    var value: String {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); defer { lock.unlock() }; current = newValue }
    }
}
