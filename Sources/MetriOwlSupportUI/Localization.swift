import Foundation
import MetriOwlSupport
import SwiftUI

/// Looks a text up in the SDK's strings files (`en.lproj` and `de.lproj`, `Localizable.strings`). The English text is the key.
/// Plain strings files instead of a String Catalog: every SwiftPM build system copies them, a catalog needs a compile step some do not run.
/// Apps can add languages by contributing more translations to the catalog.
func tr(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .module)
}

/// The bundle with the SDK's texts, for apps that want to read or extend them.
public let metriOwlSupportUIBundle: Bundle = .module

extension View {
    /// A cross-platform grouped background that follows light and dark mode.
    func metriowlGroupedBackground() -> some View {
        background(Palette.groupedBackground.ignoresSafeArea())
    }
}

enum Palette {
    #if os(macOS)
    static let groupedBackground = Color(nsColor: .windowBackgroundColor)
    static let secondaryBackground = Color(nsColor: .controlBackgroundColor)
    static let tertiaryBackground = Color(nsColor: .underPageBackgroundColor)
    #else
    static let groupedBackground = Color(uiColor: .systemGroupedBackground)
    static let secondaryBackground = Color(uiColor: .secondarySystemGroupedBackground)
    static let tertiaryBackground = Color(uiColor: .tertiarySystemFill)
    #endif
    static let accent = Color.accentColor
    static let userBubble = Color.accentColor
    static let teamBubble = secondaryBackground
}

extension ConversationCategory {
    var title: String {
        switch self {
        case .problem: tr("Problem")
        case .bug: tr("Bug")
        case .idea: tr("Idea")
        case .question: tr("Question")
        case let .unknown(value): value.capitalized
        }
    }

    var symbol: String {
        switch self {
        case .problem: "exclamationmark.triangle"
        case .bug: "ladybug"
        case .idea: "lightbulb"
        case .question: "questionmark.bubble"
        case .unknown: "bubble.left"
        }
    }
}

extension ConversationStatus {
    var title: String {
        switch self {
        case .open: tr("Open")
        case .waitingForUser: tr("Reply received")
        case .resolved: tr("Resolved")
        case let .unknown(value): value
        }
    }
}
