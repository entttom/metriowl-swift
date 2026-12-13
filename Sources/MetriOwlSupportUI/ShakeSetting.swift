import SwiftUI

/// The user's own choice about shake-to-report on this device. It can only turn the offer off: a shake is offered when the
/// app switched it on (``MessengerOptions/shakeToReport``), the team allows it and the user has not turned it off.
public enum MetriOwlShakeSetting {
    /// The `UserDefaults` key of the choice (`Bool`); on when nothing is stored.
    public static let defaultsKey = "metriowl.shakeToReport"

    /// Whether the user wants to be asked after a shake.
    public static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }
}

/// The switch "Shake to report a problem". ``SupportView`` shows it by itself; put it into your own settings screen if you
/// want it there as well. Shaking exists on iOS only, so the view is empty elsewhere.
///
/// ```swift
/// Form { MetriOwlShakeToggle() }
/// ```
public struct MetriOwlShakeToggle: View {
    @AppStorage(MetriOwlShakeSetting.defaultsKey) private var isEnabled = true

    public init() {}

    public var body: some View {
        #if os(iOS)
        Toggle(isOn: $isEnabled) {
            Label(tr("Shake to report a problem"), systemImage: "iphone.radiowaves.left.and.right")
        }
        #else
        EmptyView()
        #endif
    }
}
