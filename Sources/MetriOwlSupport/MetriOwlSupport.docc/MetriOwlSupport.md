# ``MetriOwlSupport``

The support client without any UI.

## Overview

``SupportCenter`` registers the installation, stores the secret in the Keychain, polls the state with ETag and backoff,
sends messages through an offline queue (every message has a stable `Idempotency-Key`), and removes location and camera
data from pictures with ``ImageSanitizer`` before they leave the device.

## Topics

### Talking to the team
- ``SupportCenter``
- ``Conversation``
- ``Message``

### Pictures
- ``ImageSanitizer``
