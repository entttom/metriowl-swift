import Foundation

/// Growing waiting time after failures, with the server's `Retry-After` as a lower bound.
public struct Backoff: Sendable, Equatable {
    public var base: TimeInterval
    public var maximum: TimeInterval
    public var factor: Double

    public init(base: TimeInterval, maximum: TimeInterval, factor: Double = 2) {
        self.base = base
        self.maximum = maximum
        self.factor = factor
    }

    /// Waiting time after `failures` failures in a row (0 failures: `base`).
    /// - Parameters:
    ///   - retryAfter: What the server asked for, in seconds.
    ///   - jitter: A value in 0…1; 0.5 keeps the nominal delay, so tests can be exact. Real use passes a random value.
    public func delay(failures: Int, retryAfter: TimeInterval? = nil, jitter: Double = 0.5) -> TimeInterval {
        let exponent = Double(max(0, failures))
        let nominal = min(maximum, base * pow(factor, exponent))
        // ±10 % so that many devices do not come back at the same second.
        let spread = 1 + (jitter - 0.5) * 0.2
        let delay = min(maximum, nominal * spread)
        if let retryAfter { return max(delay, retryAfter) }
        return delay
    }

    /// Polling while a chat is open: every 45 seconds, up to 10 minutes after failures.
    public static let chat = Backoff(base: 45, maximum: 600)
    /// Retrying queued messages: 5 seconds up to 15 minutes.
    public static let outbox = Backoff(base: 5, maximum: 900)
}
