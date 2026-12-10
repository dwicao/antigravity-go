# Security Notes & Accepted Tradeoffs

This app runs third-party agent binaries on-device by design. The
items below are deliberate, documented tradeoffs — read them before
building on top of this codebase.

## Release signing (CI)

GitHub release APKs are signed with the public AOSP `testkey`
(the key is publicly known; the workflow pins and verifies its
SHA-256 fingerprint `a40da80a…745ba71bf5dc`). Anyone with that key
can produce an APK that Android will accept as an update to an
official release. This is acceptable only because distribution is
GitHub Releases only. **Do not ship this signing setup to any
channel where update trust matters.** Local release builds fail
closed without `android/key.properties` (see README build section);
`build.gradle.kts` never silently falls back to the debug key.

## `targetSdk = 28`

Required so the app can execute downloaded binaries (`agy`, `muse`)
from app-private storage: from API 29+, `targetSdk`-gated W^X
enforcement blocks executing files written to app data directories.
Bundled tools (bash/busybox/pty/proot) already execute from
`nativeLibraryDir` symlinks. Unblocking API 34+ requires running
downloaded binaries through a loader in `nativeLibraryDir` (the
proot path is a step in that direction). Side effects to be aware
of: `requestLegacyExternalStorage`, broad storage permissions, and
not being Play-distributable.

## Cleartext traffic

`network_security_config.xml` permits cleartext globally. This is
needed for user-configured LAN OpenAI-compatible servers
(Ollama/LM Studio/vLLM at arbitrary private IPs, which cannot be
enumerated as `<domain-config>` entries at build time) — restricting
it would break that feature. HTTPS is used everywhere else by
default. Treat any `http://` provider you add as untrusted-network
traffic (no confidentiality for API keys sent to it).

## Credentials

- BYOK API keys and SSH/provider secrets: `FlutterSecureStorage`.
- Credential export/import (`.agycreds.json`): AES-256-GCM,
  PBKDF2-HMAC-SHA256 at 120,000 iterations.
- Downloaded `agy`/`muse` binaries and self-update APKs are
  SHA-256/SHA-512 verified before use/install.
- `android:allowBackup="false"`; runtime logs are secret-redacted
  (`LogRedactor.kt`) before entering buffers, crash tails, or UI.

## Phone control

The Accessibility Service + loopback Phone MCP server are guarded
by bearer token, password-field blocking, per-app
allow/confirm/block rules (`SafetyGate`), and an action log.
`phone_accessibility_service.xml` subscribes only to
`typeWindowStateChanged`; the UI tree is read on demand.
