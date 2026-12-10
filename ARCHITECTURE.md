# Architecture

## Layout

- `packages/agy_client` — pure-Dart library (no Flutter imports):
  ACP/OpenAI-SSE/Dextop/Muse-exec protocol codecs, model catalog,
  usage ledger/stats, harness engine (repo map, tool variables,
  RSI, lifecycle hooks), diff models. Tested with plain `dart test`.
- `app/lib` — Flutter UI + Riverpod state (`state/`), remote
  runners (SSH/OpenAI-compat/Muse), runtime bridge.
- `app/android/.../kotlin` — native runtime: `RuntimeController`
  (process/env/toolchain coordination) delegating to
  `AcpSessionManager`, `WorkspaceOps`, `CustomizationsOps`,
  `TerminalSessionManager`; `MuseRuntime`/`MuseTurnStream` for the
  Muse backend; phone control (`PhoneMcpServer`, accessibility
  service, `SafetyGate`); MethodChannel plugins per feature.
- `tooling/` — `build-shell-tools.sh` (Docker build of static
  bash/busybox/pty/proot + `seccomp_shim.c`/`seccomp_compat.c`/
  `pty_host.c` into `jniLibs/<abi>/`), `build-apk.sh`,
  `build_number.py` (single versionCode source), `sync_version.py`,
  `release_assets.py`.

## Boundaries worth knowing

- Dart ↔ Kotlin is MethodChannel + `Map<String, Any?>` payloads
  (`runtime_bridge.dart` ↔ `RuntimePlugin.kt`, ~71 methods). There
  is no generated contract; keep method names and map keys in sync
  on both sides.
- Some logic intentionally exists twice (Dart harness vs Kotlin
  native counterparts: tool variables, secret redaction,
  customizations). Change both or neither.
- Streaming path: Kotlin emits per-line events (coalesced 32 ms in
  `RuntimePlugin` for streaming kinds) → Dart `ChatNotifier`
  coalesces again (48 ms) → message list `Consumer` rebuilds;
  chrome widgets watch narrow `select` slices.

## Known large files (refactor targets, see audit history)

`chat_state.dart`, `RuntimeController.kt`, `chat_screen.dart` are
god-files. Extract along existing seams (event reducer, turn
runners, delegating ops classes) rather than big-bang rewrites,
and add characterization tests before moving code.
