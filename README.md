# MetriOwl Swift SDK

Usage analytics, in-app support, announcements and push for iOS, iPadOS and macOS apps, talking to a
[MetriOwl](https://metriowl.com) server. The analytics core is a fork of
[aptabase-swift](https://github.com/aptabase/aptabase-swift) (MIT, see `LICENSE`); the support parts are new.

Requires iOS 26, iPadOS 26 or macOS 26, Swift 6.2. The analytics product `MetriOwl` also runs on watchOS 26;
`MetriOwlSupport` and `MetriOwlSupportUI` are for iPhone, iPad and Mac.

| Product | What it is for |
| --- | --- |
| `MetriOwl` | Events and error reports (Aptabase-compatible `/api/v0/events`, `/api/v0/error`). No UI. |
| `MetriOwlSupport` | Support client without UI: registration, secret in the Keychain, conversations, offline queue, image sanitizer, announcements, push token. |
| `MetriOwlSupportUI` | SwiftUI: `SupportView`, the messenger (`.metriowlMessenger()`), the notification pre-prompt. German and English, light, dark and automatic, iPhone and iPad. |

## Install

Swift Package Manager, in Xcode (File > Add Package Dependencies) or in `Package.swift`:

```swift
.package(url: "https://github.com/entttom/metriowl-swift", from: "0.3.3")
```

## Analytics

```swift
import MetriOwl

MetriOwl.shared.initialize(appKey: "A-SH-1234567890", with: InitOptions(host: "https://metriowl.example.com"))
MetriOwl.shared.trackEvent("level_finished", with: ["score": 42])
```

The host is required: there is no hosted MetriOwl service you could reach without it. The SDK adds an `installation_id`
property to every event. It reads the id from `Application Support/analytics-installation-id`, the file the Aptabase
wrapper pattern uses, so an app moving from the Aptabase SDK keeps its installation (a test covers this).
`InitOptions(host: ..., sendsInstallationId: false)` sends events without it; MetriOwl then counts sessions instead of
installations. The id is then stored on the device only when the support modules first need it, so an app
that only sends events stores nothing.

## Support

```swift
import MetriOwlSupportUI

WindowGroup {
    ContentView()
        .metriowlMessenger(MessengerOptions(shakeToReport: true, screenshotPrompt: true, crashFollowUp: true))
}
```

- `.metriowlMessenger()` shows a speech bubble when the team has answered, opens an animated chat window (a short
  cross-fade with "Reduce Motion") and shows an announcement once per device.
- Shake, screenshot and crash follow-up are off by default; each is a switch in `MessengerOptions`.
- Users can turn off shake-to-report in `SupportView`. For your own settings screen there is `MetriOwlShakeToggle()`,
  or read and write `MetriOwlShakeSetting.isEnabled`.
- `MessengerOptions(registration: .onFirstMessage)` registers the installation only when the user sends a first message.
  Until then the SDK asks the server nothing, so the bubble and announcements reach only users who have written once.
  The default `.onLaunch` registers on the first state request at launch.
- `SupportView()` is the full list with new conversation, photos (location and EXIF are removed, areas can be blacked
  out before sending) and a diagnostics toggle. Present it in a sheet: `.sheet { SupportView(onClose: { ... }) }`.
- `.metriowlPushPrompt(isPresented:)` shows the explanation before the system prompt. It follows App Review guideline
  5.1.1(iv): one neutral "Continue" button, no way to skip, the system prompt follows immediately. After a denial it
  explains and links to Settings.
- Without UI: `MetriOwl.shared.support` (`MetriOwlSupport`) gives you `createConversation`, `send`, `conversations`
  and the rest.

Push needs the Push Notifications capability and `MetriOwlAppDelegate` (or your own forwarding of the token to
`support.registerPushToken`). Messages the user sends while offline are queued and sent later with a stable
`Idempotency-Key`.

## Example and tests

`Examples/MetriOwlExample` (generate the project with `xcodegen`) and `Examples/MockServer/server.py` (a small in-memory
support server on port 8765) let you try everything in the simulator. `swift test` runs the unit tests, including the
recorded protocol fixtures.

## Auf Deutsch

Das MetriOwl-Swift-SDK sammelt Nutzungsdaten (Fork von aptabase-swift) und bringt In-App-Support mit: Unterhaltungen,
Fotos ohne Standort- und Kameradaten (Bereiche lassen sich schwärzen), Ankündigungen und Push. Einbinden per Swift Package
Manager, `.metriowlMessenger()` an die Wurzel-View hängen, fertig. Alle Texte gibt es auf Deutsch und Englisch, die
Oberfläche folgt Hell, Dunkel oder der Systemeinstellung und läuft auf iPhone und iPad. Der Host des Servers ist Pflicht:
`InitOptions(host:)`.
