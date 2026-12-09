# ``MetriOwl``

Events and error reports for a MetriOwl server.

## Overview

Call `initialize(appKey:with:)` with ``InitOptions`` once at launch, then `trackEvent(_:with:)` and `trackError(_:fatal:)`.
The host of your server is required. The SDK adds an `installation_id` to every event and keeps it in
`Application Support/analytics-installation-id`.
