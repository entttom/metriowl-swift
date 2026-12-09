import Foundation

/// A note the SDK leaves when the last run ended with a fatal error, so that the next start can offer to describe what
/// happened (see `MetriOwlSupportUI`). The note holds the analytics session of that run: the server connects the new
/// conversation to the errors of that session.
public struct FatalErrorMarker: Codable, Sendable, Equatable {
    public let sessionID: String
    public let message: String
    public let date: Date

    public static func fileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("MetriOwl", isDirectory: true).appendingPathComponent("last-fatal-error.json")
    }

    /// Writes the note. Synchronous and without allocation-heavy work, because it may run while the app is going down.
    public static func record(sessionID: String, message: String, date: Date = Date(), fileURL: URL = FatalErrorMarker.fileURL()) {
        let marker = FatalErrorMarker(sessionID: sessionID, message: String(message.prefix(300)), date: date)
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(marker) { try? data.write(to: fileURL, options: .atomic) }
    }

    /// Reads and removes the note: it is offered once.
    public static func take(fileURL: URL = FatalErrorMarker.fileURL()) -> FatalErrorMarker? {
        defer { try? FileManager.default.removeItem(at: fileURL) }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(FatalErrorMarker.self, from: data)
    }
}

extension MetriOwl {
    /// Leaves a ``FatalErrorMarker`` when the app ends because of an uncaught Objective-C exception. Swift runtime traps and
    /// signals are not caught; for those call `trackError(_:fatal:)` where you can.
    public func installUncaughtExceptionMarker() {
        NSSetUncaughtExceptionHandler { exception in
            FatalErrorMarker.record(sessionID: MetriOwl.shared.sessionID ?? "", message: "\(exception.name.rawValue): \(exception.reason ?? "")")
        }
    }

    /// The note of the last run's fatal error, if any. Returns it once.
    public func takeFatalErrorMarker() -> FatalErrorMarker? { FatalErrorMarker.take() }
}
