import Foundation

/// Initialization options for the client.
public final class InitOptions: NSObject, Sendable {
    let host: String?
    let flushInterval: Double?
    let trackingMode: TrackingMode
    let appVersion: String?
    let installationId: String?
    let sendsInstallationId: Bool

    /// - Parameters:
    ///   - host: The base URL of your MetriOwl server, for example `https://app.metriowl.com`. Required: without it tracking is disabled.
    ///   - flushInterval: Defines a custom interval for flushing events.
    ///   - trackingMode: Use TrackingMode.asDebug for debug events, TrackingMode.asRelease for release events, or TrackingMode.readFromEnvironment to use the environment setting. Defaults to .readFromEnvironment if omitted.
    ///   - appVersion: Override the app version. If none (or an empty string) provided will use the version from the app bundle.
    ///   - installationId: Use this installation id instead of the stored one (8 to 64 characters of `A-Z a-z 0-9 _ -`). Pass the id your app used with the Aptabase SDK if you kept it somewhere else than the default file; see ``InstallationIdentity``.
    ///   - sendsInstallationId: Adds the installation id to every event as `installation_id` (the default). Pass `false` for anonymous events:
    ///     MetriOwl then counts sessions instead of installations. Support still uses the id, but only once the installation registers.
    @objc public init(host: String? = nil, flushInterval: NSNumber? = nil, trackingMode: TrackingMode = .readFromEnvironment, appVersion: String? = nil, installationId: String? = nil, sendsInstallationId: Bool = true) {
        self.sendsInstallationId = sendsInstallationId
        self.host = host
        self.flushInterval = flushInterval?.doubleValue
        self.trackingMode = trackingMode
        if let appVersion, !appVersion.trimmingCharacters(in: .whitespaces).isEmpty {
            self.appVersion = appVersion
        } else {
            self.appVersion = nil
        }
        if let installationId, InstallationIdentity.isValid(installationId) {
            self.installationId = installationId
        } else {
            self.installationId = nil
        }
    }

    /// Kept so existing Objective-C callers of `initWithHost:flushInterval:trackingMode:` keep compiling.
    @objc public convenience init(host: String?, flushInterval: NSNumber?, trackingMode: TrackingMode) {
        self.init(host: host, flushInterval: flushInterval, trackingMode: trackingMode, appVersion: nil, installationId: nil)
    }
}
