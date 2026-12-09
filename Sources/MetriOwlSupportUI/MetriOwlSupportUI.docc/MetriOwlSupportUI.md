# ``MetriOwlSupportUI``

SwiftUI for in-app support, announcements and the notification pre-prompt.

## Overview

Add `.metriowlMessenger()` to your root view for the speech bubble, the chat window and announcements. Use
``SupportView`` for the full conversation list. Every text exists in German and English; the views follow light, dark
and automatic appearance and adapt to iPhone and iPad.

The notification pre-prompt (`.metriowlPushPrompt(isPresented:)`) has one neutral "Continue" button and no way to skip it
(App Review guideline 5.1.1(iv)); after a denial it points to Settings instead of asking again.

## Topics

### Views
- ``SupportView``
- ``PushPromptView``
- ``MessengerOptions``
