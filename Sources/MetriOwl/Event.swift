import Foundation

struct Event: Encodable, Sendable {
    var timestamp: Date
    var sessionId: String
    var eventName: String
    var systemProps: SystemProps
    var props: [String: AnyCodableValue]?

    struct SystemProps: Encodable, Sendable {
        var isDebug: Bool
        var locale: String
        var osName: String
        var osVersion: String
        var appVersion: String
        var appBuildNumber: String
        var sdkVersion: String
        var deviceModel: String
    }
}
