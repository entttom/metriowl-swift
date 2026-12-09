import Foundation

/// Errors of the support client.
public enum SupportError: Error, Sendable, Equatable, LocalizedError {
    /// `MetriOwl.shared.initialize(appKey:with:)` was not called (or tracking is disabled because of a bad key or host).
    case notConfigured
    /// The server answered with an error (`error` is the machine readable code, `detail` a text for people).
    case api(status: Int, code: String, detail: String, retryAfter: TimeInterval?)
    /// No connection, timeout, TLS problem.
    case transport(String)
    /// The answer could not be read.
    case invalidResponse(String)
    /// The picture could not be read or re-encoded.
    case invalidImage

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "MetriOwl is not initialized."
        case let .api(_, _, detail, _): detail
        case let .transport(message): message
        case let .invalidResponse(message): message
        case .invalidImage: "The picture could not be read."
        }
    }

    /// The server's machine readable code, if the server answered.
    public var code: String? {
        if case let .api(_, code, _, _) = self { return code }
        return nil
    }

    /// Whether repeating the same request later can succeed (no connection, 408, 429, 5xx).
    public var isRetryable: Bool {
        switch self {
        case .transport: true
        case let .api(status, _, _, _): status == 408 || status == 429 || status >= 500
        default: false
        }
    }

    var retryAfter: TimeInterval? {
        if case let .api(_, _, _, retryAfter) = self { return retryAfter }
        return nil
    }

    var isInvalidInstallation: Bool { code == "invalid_installation" }
}
