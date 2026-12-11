# Changelog

All notable changes to **Antigravity Go** are documented in this file.

## [1.0.100] - 2026-12-11

### Fixed (Concat project portability guidance)
- **Agent-built projects now stage their media inside the project folder:** Concat references media by absolute path, and the Concat APK cannot read other apps' shared-storage files (scoped storage) - a project whose pictures/sound lived outside its folder imported into the APK with titles only. The `/concat-video-editing` skill and `docs/CONCAT.md` now specify the self-contained layout (`<project>/media/...`, projects under `/storage/emulated/0/Concat`), which the APK's Import (Concat 0.2.17+) copies and repoints wholesale.

## [1.0.99] - 2026-12-11

### Fixed (Muse session collision, root-cause follow-up to 1.0.98)
- **A retry still collided with its own previous turn:** the 1.0.98 guard cancelled the stale turn tracked in memory, but (a) two spawns could race past the check-then-register window, and (b) a proot guest orphaned by a SIGKILLed proot - or by the app process dying - kept holding the session lock invisibly to that map. Cancelling now sends SIGTERM first (proot's `--kill-on-exit` only runs on a clean exit; SIGKILL-first is what orphaned the guest), the session is claimed atomically under a lock before any spawn work, and every spawn sweeps `/proc` for processes whose command line carries the session id (`MuseRuntime.killSessionProcesses`), killing orphans from earlier app runs before muse starts.
- Regression tests: `sessionPids` over a fixture /proc (self/unreadable entries skipped) and a live kill of a spawned process carrying the session id.

## [1.0.98] - 2026-12-11

### Fixed (Muse proot temp directory + stale session collision)
- **Muse turns no longer die with "can't create temporary directory: Permission denied":** proot creates its glue rootfs under `PROOT_TMP_DIR`, else `TMPDIR`, else `/tmp` - none of which the turn setup guaranteed, so on affected devices every proot spawn failed before muse started (reproduced with the bundled proot: the same Permission denied with no temp dir set, gone with it set). The spawner now creates a dedicated `runtime/proot-tmp` and passes it as `PROOT_TMP_DIR`; guest `TMPDIR` is mapped like the other app paths, and the runtime tmp dir is re-created at spawn time.
- **A retry no longer collides with its own previous turn:** a re-send reuses the chat's muse session id while the stale spawn may still hold it, and muse refused with "session ... is already in use". Starting a turn now cancels any live turn holding the same session id first.
- Regression test: `guestEnv` maps `TMPDIR` to its guest form (proot's own temp travels separately as `PROOT_TMP_DIR`).

## [1.0.97] - 2026-12-11

### Fixed (Concat installer download)
- **Install Concat no longer dies on the GitHub API rate limit:** the installer discovered the bundle through `api.github.com`, whose unauthenticated per-IP quota returned 403 on shared mobile addresses - the card spun, failed, and (because its refresh cleared the error) simply showed Install again with no explanation. Discovery now uses the stable `releases/latest/download/` URLs (no API, no quota), verifying the download against the release `SHA256SUMS` by suffix; failure messages now stay on the card until the next action.
- The Concat v0.2.16 release gained the unversioned `concat-mcp-android-arm64.zip` asset those URLs serve (identical bytes to the versioned one).

## [1.0.96] - 2026-12-11

### Added (Concat installer plugin + APK project import round-trip)
- **One-tap Concat install:** Settings -> Runtime Setup gains a Concat card (mirroring the Muse card). It downloads the standalone `concat-mcp` bundle from the Concat GitHub release, verifies it against the release `SHA256SUMS`, and installs it into app-private storage (`ConcatInstaller`, SHA-256 + size verified, zip-traversal guarded); Update/Reinstall and Remove included. `ConcatLocator` prefers the installed bundle and puts its `lib/` on the bridge subprocess's `LD_LIBRARY_PATH` (`ConcatConfig.libDir`).
- **Project round-trip with the Concat APK:** projects stay identical folders (`project.concat`) on every platform. The agent skill now defaults new projects to shared storage (`/storage/emulated/0/Concat/<Name>`), and the Concat APK's Projects screen gains an **Import** action (system folder picker; projects found are copied in and registered by the engine) - previously the APK only listed its own recents, so agent-made projects were invisible there.
- Regression tests: `ConcatInstallerTest` (release/SHA256SUMS parsing, zip extraction + traversal rejection, locator precedence for the installed bundle) alongside the bridge tests.

## [1.0.95] - 2026-12-11

### Added (Concat Video Editing over MCP)
- **Concat bridge (`ConcatMcpServer` + `ConcatMcpCoordinator`, package `concat/`):** loopback HTTP MCP server (bearer token, loopback Host/Origin guards, mirroring `PhoneMcpServer`) that proxies `tools/list`/`tools/call` to a long-lived `concat --mcp` stdio subprocess - the real Concat engine - with serialized calls, cached tool list, stderr tail diagnostics, and socket timeouts sized for `export_wait`. `ConcatLocator` finds the binary via `~/.gemini/config/concat_mcp.json` (`binary`/`roots`/`mode`), `$PATH`, the Termux prefix, per-user bin folders, or `<workspace>/.concat/concat`; no binary ⇒ bridge stays off.
- **Registration:** `CustomizationsOps.syncConcatMcpRegistration()` (called every turn beside the phone-MCP sync) writes the managed `concat` entry into `mcp_config.json` - HTTP when the bridge is live, stdio (`command`/`args`/`env` with `CONCAT_MCP_ROOTS`) as fallback - and `AcpConfigAndPromptHelper.buildMcpServersArray()` adds the same server to every ACP `session/new`, so the native `agy` agent gets Concat's tools (incl. animations, effects, transitions, captions/speech, export) directly.
- **OpenAI-compat tool loop:** `OpenAiCompatRunner` probes the bridge once per local turn (`RuntimeBridge.getConcatMcpEndpoint`, new `McpHttpClient.probeServer` timeout) and exposes its tools as `concat__*` functions (pure helpers `mcpFunctionName`/`mcpToolToOpenAiFunction` in `agy_client`); dispatch strips the prefix, checks the probed set, drops harness-only args, and formats text/structured content (images named with their dimensions). Read-only Concat tools skip the approval card; mutating ones ask first with a Concat-labelled prompt. Probe failure never fails the turn.
- **Skill + docs:** bundled `/concat-video-editing` harness skill (session shape, cutting, titles/captions incl. transcription & TTS, animations/keyframes, effects/transitions, verify-save-export) and `docs/CONCAT.md` (install locations, config, SSH-PC mode, troubleshooting).
- Regression tests: `ConcatMcpServerTest` (dispatch initialize/ping/errors; real HTTP round-trip against a fake stdio `concat` script incl. 401 on a bad token) and `mcp_http_client_test` (name folding, OpenAI conversion, loopback probe/call).

## [1.0.94] - 2026-12-11

### Performance (Full-Project Audit)
- **Streaming pipeline coalesced end-to-end:** native events are batched for 32 ms in `RuntimePlugin` (streaming kinds only; interactive kinds still flush immediately), ACP `fs/*`/`terminal/*` RPCs now run on a bounded IO pool instead of blocking the sole `agy acp` stdout reader thread, chunk notifications skip the per-token `JSONObject` parse, and Dart localizes rebuilds — only the message list, status bar, and composer watch their chat slices (`select`-based), so a streaming emit no longer rebuilds the whole screen (composer/AppBar/menus).
- **Main-thread fixes:** `museStartTurn` off the platform thread (was: workspace canonicalization + FS snapshots + two `muse exec --help` spawns inline), share-intent file copies (up to 8×20 MB) deferred to an IO executor in `MainActivity`, one shared `exec --help` capture for all flag probes, `muse --version` cached by binary mtime.
- **Per-spawn tax removed:** `buildEnv()` uses a cached base-env template (invalidated on toolchain reinstall / proxy-port change), lock-free toolchain fast path, CA bundle fingerprint + cert-count cached in memory, version file cached in `statusMap()`, and heavy channel methods (`status`, `logs`, `backgroundTasks`, `deviceInfo`, `dumpScreen`, performance `snapshot`) run off the main thread.
- **Bounded concurrency everywhere:** shared `BoundedExecutors` pool factory replaces all `newCachedThreadPool()` sites (one pool for every Muse turn instead of a fresh pool per turn), account quota probes capped at 2 concurrent, `PhoneMcpServer` gets a dedicated accept thread (was effectively a single request worker), tool definitions cached, pretty-print `toString(2)` removed from MCP responses, Muse loopback proxy relays via the pool with 64 KB buffers.
- **Render-path memoization:** completed-message markdown widgets cached by (theme, text hash, length, scaler), milestone counts/header memoized by list identity, secret masking memoized, tool strings cached by tools-list identity, `DiffHunk` row/pair/count derivation memoized in the model, terminal-output compression/save cached per output version, file reads single-pass, read-once cache bounded, repo map per-file `(size, mtime)` cache without whole-source copies, OpenAI runner lazy-rules IO made async with a canonical-path cache, SSE parser `cast` views instead of per-chunk map copies, Dextop polling backs off exponentially (450→1800 ms) with incremental lowercasing, per-token watchdog/rate-sample/index scans throttled in `ChatNotifier`.
- **Git:** `gitCommitAndPush` derives numstat/name-status from the patch it already captured (verified byte-identical vs native git incl. renames) instead of three `git show` spawns, falling back to native commands for quoted/space paths.
- **Battery:** 15-minute wakelock slices (was rolling 60), voice service `START_NOT_STICKY` with null-intent handling, network-callback change dedupe, accessibility service subscribes only to `typeWindowStateChanged` (tree is read on demand; nodes now recycled).
- **Build/release hardening:** R8 minify+shrink actually enabled with narrow keeps (was configured but never ran); release signing fails closed instead of silently falling back to the debug key; `build-apk.sh` fails fast on missing shell toolchain or signing key and exports the real versionCode for release assets; versionCode single-sourced in `tooling/build_number.py`; shell-tools downloads pinned by SHA-256 (bash/busybox/proot) and Alpine base images pinned by digest; PTY host and faccessat compat shim extracted from shell heredocs into `tooling/pty_host.c` / `tooling/seccomp_compat.c`; CI gains release-compile+lint and native-tools syntax jobs; dead deps (`connectivity_plus`, `cupertino_icons`, unused `GlassSurface`) removed, `intl` pinned, `agy_client` lockfile committed, phantom-update version fallback removed. New `SECURITY.md`/`ARCHITECTURE.md` and a local-build section in the README.
- Regression tests: `GitShowSummaryTest` (patch-derived numstat/name-status incl. rename notation), plus updated `MuseCaBundle`/proxy coverage passing under the new pools (82 JVM tests green; `agy_client` analyze + tests green).

## [1.0.93] - 2026-12-10

### Fixed (Copy/Listen Side-by-Side, Reasoning Effort in Chat UI, Model-ID Search)
- **Copy + Listen on one row:** the bottom **Copy** button wrapped itself in a full-width `Align`, so its `Wrap` parent always pushed **Listen** onto the next line. The `Align` is gone and the pair now sits in a single horizontal `Row` (Copy left, Listen right beside it).
- **Reasoning effort for External `/v1` models:** new persisted per-profile `reasoningEffort` (`OpenAiProviderConfig`, normalized: Auto/none → provider default, else `minimal|low|medium|high|xhigh|max`). Sent as `reasoning_effort` (plus OpenRouter's `reasoning: {effort}`) by `OpenAiCompatRunner`; strict providers that 400 on the parameter are retried once without it. Choose it in the chat composer **Effort pill** (persisted to the active profile), in the profile editor dropdown, or per-turn via the pinned pill / inline `!high` tags. Compaction turns for external profiles use the same effort.
- **Reasoning effort for Muse models in chat UI:** the composer now shows an **Effort** pill for the Muse backend (all `MuseEffort` tiers, persisted), not just in Settings; pinned/inline `!high`-style overrides now also apply to Muse turns (mapped through `MuseEffort`).
- **Model-ID search bar:** the external-model editor's discovered-models dropdown (unusable with hundreds of IDs) is replaced by a **Search Model IDs** field filtering the fetched `/models` list (case-insensitive, multi-token, prefix matches first) over a scrollable tap-to-select list with a clear button and match count. Also fixed profile saves dropping `subagentModelId`/`transportKind` for new profiles and resetting hybrid-fallback settings.
- Regression tests: config normalization/JSON round-trip, runner effort sending + 400-retry, Copy/Listen same-row layout, model-ID filter ranking, and notifier effort persistence.

## [1.0.92] - 2026-12-10

### Fixed (proot Guest Exec Failed on "loader was not found" — Ship the Loader)
- **On-device evidence:** 1.0.91 turns failed immediately with proot's `the loader was not found or doesn't work` / `fatal error: see proot --help` (exit 1, no muse output). Cause: bundled-mode proot extracts its embedded loader to a temp file under `TMPDIR` at runtime (`extract_loader`), and Android blocks executing code from the app tmp dir (W^X for app data), so every guest `execve` failed. Termux's proot packaging avoids this with an unbundled loader file (`$PREFIX/libexec/proot/loader`).
- **Fix:** ship proot's loader as its own jniLibs binary (`libprootloader.so`, copied from `loader/loader` in the pinned source build, verified static, functional smoke `PROOT_LOADER=/out/libprootloader.so libproot.so /bin/echo verified-proot-run` in the native CI build). Toolchain init symlinks `bin/proot-loader`; the proot launch is now gated on both `proot` and the loader being executable, and spawns set `PROOT_LOADER` to the loader symlink path (proot honours the env override even in bundled mode).

## [1.0.91] - 2026-12-10

### Fixed (Copy Twilight0/muse-code proot Mechanism for On-Device muse Turns)
- **Adopt the proven Termux mechanism:** Twilight0/muse-code runs the static `muse` binary under proot on Android because zygote seccomp blocks `openat2` et al., and canonicalizes `HOME`→`/home` and the cwd into the guest so host paths do not leak into workspace trust resolution. 1.0.89/1.0.90 turns on-device still failed with `Agent Definition filesystem source failed: IoError`, so the app now copies that mechanism instead of relying only on the minimal shim.
- **Bundled static proot (`tooling/build-shell-tools.sh` → `libproot.so`):** Termux proot fork pinned by commit (`313522956f1b`), built statically (musl + static talloc) in the existing shell-tools docker build, verified static alongside the other tools, symlink `bin/proot` during toolchain init.
- **proot launch (`MuseRuntime.wrapWithProot`/`guestPath`/`guestEnv`, `RuntimeController.startMuseTurn`):** guest root = app filesDir; binds mirror Twilight's (`/system`, `/vendor`, `/data`, `/apex`, `/storage` at themselves when present, runtime→`/usr` so the guest binary is `/usr/bin/muse`, bin→`/bin` with bash also at `/bin/sh`, HOME→`/home`, `/dev`, `/proc`); `--cwd` and `--workspace` mapped to guest paths; env guest-mapped (`HOME=/home`, XDG/CA/SHELL/PATH) with `PROOT_ACTIVE=1`. proot is preferred when executable; the seccomp shim (1.0.89/1.0.90 fixes retained) and native spawn remain fallbacks. Log line `[muse-turn] proot: …` marks the path taken.
- Regression tests: Kotlin guest-layout/env mapping tests.

## [1.0.90] - 2026-12-10

### Fixed (1.0.89 Shim Translation Never Dispatched on arm64 — NT_ARM_SYSTEM_CALL)
- **On-device evidence:** 1.0.89 turns still failed with `Agent Definition filesystem source failed: IoError`, but the shim summary showed `openat2=1` — exactly one translated call, then the loader aborted. Reproducing on arm64 showed every translated `openat2` returning `-EINVAL`: the shim correctly rewrote user registers (`regs[8]=openat`, flags/mode args), yet the kernel still dispatched the original `openat2`. arm64 caches the syscall number in a separate kernel field (`regs->syscallno`, copied from `regs[8]` before the syscall-entry stop), so `PTRACE_SETREGSET` on user regs alone cannot renumber it — x86_64 worked because it dispatches on `orig_rax` in the user regs, which is why the 1.0.89 CI smoke (native x86_64 only) passed.
- **Fix (`tooling/seccomp_shim.c`):** on arm64 also rewrite the number through the `NT_ARM_SYSTEM_CALL` regset, which exposes the kernel-cached syscall number directly (verified on a 5.15 Android kernel: GETREGSET returns 437 at the entry stop, SETREGSET to `openat` makes all probe cases match native). Applied to `openat2`→`openat`, `faccessat2`→`faccessat`, and the `-ENOSYS` emulations (`clone3`/`close_range`/`epoll_pwait2` → `getpid`).
- **Regression probe (`tooling/tests/seccomp_shim_probe.c`, wired into the `build-shell-tools.sh` native smoke):** covers dirfd-relative `RESOLVE_BENEATH` opens, `"."` directory opens, empty-path, worker-thread calls, `faccessat2` hit/miss, and ENOSYS emulation — the old shim fails 7/7 `openat2` cases on arm64, the fixed shim passes all. Locally validated end-to-end: the real `muse` binary under the fixed shim completes an echo turn (`openat2=5`, no IoError).

## [1.0.89] - 2026-12-10

### Fixed (Real Root Cause: Android Seccomp Blocks muse's openat2 — Bundled Ptrace Shim)
- **Root cause found:** Termux's own `muse` launcher runs the binary under **proot** because *"static Linux binaries trigger SIGSYS due to Android zygote seccomp blocking newer syscalls (such as openat2)"*. The app spawned `muse` natively, so its agent-definition filesystem loader (cap-std/rustix `openat2`/`faccessat2`) failed every turn with `Agent Definition filesystem source failed: IoError` — regardless of workspace, HOME, env, or sandbox settings (all eliminated on-device: echo provider, fresh HOME, `env -i`, staging cwd, `--disable-sandbox` all reproduce it in the app UID while the same binary works in Termux).
- **New bundled seccomp shim (`tooling/seccomp_shim.c` → `libmuseseccomp.so`):** a minimal proot-style ptrace translator built statically alongside `libpty.so` in `build-shell-tools.sh` (with a docker smoke test that runs a real `openat2` probe through it). It rewrites `openat2`→`openat` (flags/mode carried over), `faccessat2`→`faccessat`, and emulates `-ENOSYS` for `clone3`/`close_range`/`epoll_pwait2` so callers fall back; `PTRACE_O_EXITKILL` ensures turn cancellation still stops `muse`. It prints a `[seccomp-shim] openat2=N …` summary to stderr per turn.
- **Spawn wiring (`RuntimeController`, `MuseRuntime.wrapWithSeccompShim`):** on-device `muse exec` turns run as `<shim> <muse> exec …` when the bundled shim is executable (symlinked during toolchain init like `pty-host`), falling back to native spawn on builds without it. The release cache hash now includes `tooling/seccomp_shim.c`. Unit test added for the wrapper.

## [1.0.88] - 2026-12-10

### Fixed (Muse IoError Persists With Clean Workspace+HOME — Sandbox Layer)
- **Disable muse's bubblewrap sandbox on-device, probe-gated (`MuseRuntime.supportsExecFlag`, `--disable-sandbox`):** with workspace symlinks hidden, a clean staging cwd, HOME link hidden, and foreign personal context excluded, turns still failed on-device with `Agent Definition filesystem source failed: IoError`. The remaining layer is sandbox setup: the app UID cannot create the mount/user namespaces bubblewrap needs on Android (Termux logs `Bubblewrap is unavailable…` every run; the app UID gets a hard IoError instead of the fallback). The Android app UID sandbox is the actual boundary, so on-device turns skip in-process sandbox setup. Flag support is probed once per flag via `muse exec --help` (generalizing the 1.0.87 probe) and logged per turn (`[muse-turn] exec flags: …`). Verified on-device: a real `muse-ember-1.1` turn with `--disable-sandbox --no-foreign-personal-context` completes and the bubblewrap failure line disappears. SSH workstation turns keep the sandbox untouched.

## [1.0.87] - 2026-12-10

### Fixed (Muse IoError Persists After Workspace Hiding — HOME-Side Source)
- **Evidence:** 1.0.86 logs show `[muse-turn] restored toolchain symlink …/workspace/phone_storage` on-device yet the turn still failed with `Agent Definition filesystem source failed: IoError`, with a clean staging cwd and an emptied app workspace — so the poisoned filesystem source is HOME-side personal-context loading, not the workspace tree.
- **Hide the HOME `sdcard` toolchain symlink during on-device muse turns** (same refcounted hide/restore as `phone_storage`; on-device HOME is app-synthetic and its `sdcard` link points at all of shared storage).
- **Exclude foreign personal context on-device (`--no-foreign-personal-context`), probe-gated once per process via `muse exec --help`:** keeps agent-definition/skill/rule loading off the synthetic HOME (`.gemini/GEMINI.md`, `.config/muse` lock/credential files) while leaving SSH workstation turns untouched. Verified on-device: synthetic HOME with an `sdcard` symlink + copied auth completes a real `muse-ember-1.1` turn with the flag. Regression test added for the command flag.

## [1.0.86] - 2026-12-10

### Fixed (Muse IoError Persists on App Workspace — Clean Spawn Environment)
- **Spawn `muse` from a clean staging cwd on every on-device turn (`RuntimeController.startMuseTurn`):** tools stay rooted at the resolved workspace via the explicit `--workspace` pin, but the process cwd is now always the symlink-free staging dir (`runtime/muse-workspace`, trap symlinks purged), so cwd-based agent-source loading can never trip over the resolved tree. Verified on-device with the real binary: two successive `muse-ember-1.1` turns (session resume) from a staging cwd against a `--workspace` containing a `phone_storage` link both completed.
- **Hide the app workspace's own `phone_storage` symlink during turns (`MuseRuntime.hideSymlink`/`restoreSymlink`, refcounted in `RuntimeController`):** FS snapshots show the default App Workspace contains only that toolchain link to all of shared storage; `--workspace`-based agent/skill scanning following it walks unreadable sdcard entries and aborts with `Agent Definition filesystem source failed: IoError`. The link is renamed aside before spawn and restored on turn exit/cancel (app-owned links only; user project trees are never mutated).
- **Raw muse error in the hint (`MuseExecParser`):** the agent-source hint now appends the first 240 chars of muse's raw stderr/terminal detail so residual failures are diagnosable from the chat itself instead of a generic message.
- Regression tests: Kotlin hide/restore symlink round-trip; Dart hint raw-detail assertion.

## [1.0.85] - 2026-12-09

### Fixed (Muse IoError Residual Gaps + Live Ember/Wonder Models)
- **Workspace resolution hardening (`MuseRuntime.resolveWorkspace`, `RuntimeController.startMuseTurn`):** builds on the 1.0.81 canonicalization and 1.0.82 `--workspace` pinning. `/sdcard` and `$HOME/sdcard` aliases are rewritten to the real external root *before* canonicalization (realpath through a symlink the app UID cannot traverse previously fell back to the raw picker string), `~/`/`$HOME/` and relative paths are expanded against the app workspace instead of the process cwd, and the folder must be readable with no broken-symlink or unreadable `.muse`/`.agents`/`.codex`/`.claude` agent-source entries and no unreadable top-level symlinked folders (the toolchain `phone_storage` trap). Unusable workspaces fall back to a clean symlink-free staging workspace (`runtime/muse-workspace`) with a logged warning and in-chat notice, instead of failing every turn with `Agent Definition filesystem source failed: IoError`.
- **Live Muse model catalog (`MuseModelCatalog`, `MuseBackendState`):** the picker only offered Muse Spark models. It now mirrors the live provider catalog's visible coding rows — `muse-ember-1.1` (new default), `muse-wonder-1.0`, `muse-ember-1.0`, `muse-spark-1.3`, `muse-spark-1.2` — plus contributor variants (`muse-wonder-1.0-contributor` added; Spark contributors retained) and legacy `muse-spark-1.1` for saved preferences. The hidden `muse-image-1.0` image-generation model is intentionally excluded (not a coding model, no reasoning-effort variants). Persisted model choices are unchanged.
- **Parser hint** now also matches terminal-failure payloads and broader agent-definition phrasings, on both on-device and SSH turns.
- Regression tests: Dart catalog/Ember + workspace-hint tests and Kotlin `resolveWorkspace` canonicalization/fallback tests (alias, symlink, missing, file, root, relative, broken agent entry, unreadable symlinked folder).

## [1.0.84] - 2026-12-04

### Added (Filesystem Evidence for the Agent IoError)
- **FS snapshot instrumentation for `muse` turns (`museFsSnapshot`):** every turn logs workspace readability/writability/symlink/canonical-path plus HOME CA/data dirs and a TMPDIR write probe; a new `museFsSnapshot` channel + one-tap copy in the login sheet includes the full snapshot so an `Agent Definition filesystem source failed: IoError` can be diagnosed from facts, plus a regression test for workspace pinning.

## [1.0.83] - 2026-12-03

### Added (Offline Echo Self-Test Pinpoints the IoError Layer)
- **One-tap `muse exec --provider echo` self-test in the login sheet** (`MuseLocalProxyTest`-style, no login needed): exercises the exact native spawn path, agent-definition load, and sandbox setup. Success proves the on-device environment is fine (problem = auth/session layer); failure with `IoError` + tails pinpoints the environment layer.
- Threaded a `provider` override through `startMuseTurn` (Dart bridge → native) so echo/preset runs reuse the production turn path.

## [1.0.82] - 2026-12-03

### Fixed (Pin Explicit `--workspace` for `muse exec`)
- **Pass `--workspace <physical-path>` explicitly on every `muse exec`** (on-device + SSH) instead of relying on the child process cwd: the static binary strictly validates its agent-definition source root, and an explicit root avoids symlink/sdcardfs cwd mismatches that abort turns with `Agent Definition filesystem source failed: IoError`.
- Turn spawn now logs cwd, session, model, effort + a short cwd listing for diagnosis.
- Added `buildExecCommand` workspace-flag unit test.

## [1.0.81] - 2026-12-03

### Fixed (`muse exec` Agent Definition Filesystem IoError)
- **Canonicalize the `muse` working directory before every turn (`RuntimeController`):** `muse` strictly validates its agent-definition source root — a symlinked cwd (e.g. `/sdcard` → `/storage/emulated/0`), reparse point, or unavailable dir aborts the turn with `Agent Definition filesystem source failed: IoError`. The app now resolves to the canonical (physical) path, logs the mapping, and falls back to the app workspace when the requested dir is unusable.
- **Actionable error hint** in `MuseExecParser.exitEvent` for agent-definition/filesystem failures (retry + workspace guidance) with a unit test.

## [1.0.80] - 2026-12-03

### Fixed (Loopback CONNECT Proxy for `muse` DNS on Android)
- **Root cause cornered:** the static `muse` binary does its own libc DNS, but stock Android has no `/etc/resolv.conf` (confirmed missing on the reporter's phone) — while Java networking works. Binary forensics also confirmed reqwest honors `HTTPS_PROXY`/`HTTP_PROXY`.
- New `MuseLocalProxy`: in-app 127.0.0.1 CONNECT proxy (allowlist: `auth.meta.com:443`, `api.meta.ai:443` only; 403/405 otherwise). DNS + TCP happen in Java via Android netd; the proxy only relays TLS bytes. Auto-started for every `muse` child process unless the user already set an explicit proxy.
- Preflight reports the proxy port, login logs the effective `HTTPS_PROXY`, and the login sheet shows a proxy status row.
- Added `MuseLocalProxyTest` (start/env, 403/405 guards, full CONNECT-200 byte relay against a loopback stub).

## [1.0.79] - 2026-12-03

### Fixed (Blank Inherited CA Env Silently Killed `muse` TLS)
- **Proven by direct binary reproduction:** with an unreadable `SSL_CERT_FILE`, `muse login` fails with exactly `device flow transport error` + exit 1; with no usable CA at all it reports `error sending request`.
- `buildEnv` no longer lets a blank/stale inherited `TBH_CA_CERTIFICATES`/`SSL_CERT_FILE` shadow the PEM bundle (the CLI skips the whole platform trust store when the var is set-but-empty). Pure `MuseCaBundle.resolveEnvValue` + unit test; effective values are logged on every login.
- Preflight/login sheet now show inherited system CA env values.

## [1.0.78] - 2026-12-03

### Fixed (Corner the Real `muse login` Transport Failure)
- **Cover every remaining cause after binary forensics (`RuntimeController`, `MuseNetworkDiag`, login sheet):**
  - Feed **all** file-based CA env slots (`TBH_CA_CERTIFICATES`, `SSL_CERT_FILE`) with the PEM bundle and **log the effective values** on every login attempt, so a missing bundle is visible instead of silent.
  - New `/etc/resolv.conf` check: the static `muse` binary does libc DNS while Java uses Android netd — the diagnostic, preflight log, and login sheet now surface whether native DNS config exists, with a terminal command to confirm phone DNS.
  - One-tap **Copy full diagnosis** (preflight + network + CA bundle) in the login sheet for fast developer round-trips.

## [1.0.77] - 2026-12-03

### Fixed (Real Root Cause: `muse` Binary Can't See Android System CAs)
- **Dissected the official `muse` binary, found the smoking gun (`MuseCaBundle`):**
  - The static Linux binary loads root CAs only from Linux paths (`/etc/ssl/certs/ca-certificates.crt`, `/etc/pki/...`) plus `SSL_CERT_FILE`/`SSL_CERT_DIR` — none exist on Android — so its TLS to `auth.meta.com` fails with `transport error [tls-cert]` surfaced as `device flow transport error: error sending request`. (The app's own Java stack uses Android's trust store, which is why the in-app network diagnostic passed while `muse` failed.)
  - New `MuseCaBundle`: converts `/system/etc/security/cacerts/*` (DER) into a PEM bundle (`~/.config/muse/muse-ca-bundle.pem`, fingerprinted + cached), exported as `SSL_CERT_FILE` for **every** `muse` child process (user value still wins). Built automatically on install and lazily on every turn/login.
  - `muse login` preflight now reports the CA bundle (path, cert count, errors) with a dedicated card row; install flow logs the bundle build.
  - Proxy passthrough (`HTTPS_PROXY`/`HTTP_PROXY` from JVM props) and new hints for device-flow/transport/TLS failures.
  - Added `MuseCaBundleTest` (+ proxy-env test).

## [1.0.76] - 2026-12-03

### Fixed (Diagnose `device flow transport error` on Muse Login)
- **Staged network diagnostics for `muse login` (`MuseNetworkDiag`, login sheet):**
  - New **Run network diagnostic** button in the Muse login sheet probing each stage separately — DNS, TCP 443, TLS handshake (+ peer cert dates vs phone clock), the real device-authorization POST, and `api.meta.ai` — with per-stage detail, ms timing, copyable report, and a concrete recommendation (DNS/VPN/ad-block, wrong clock, Wi-Fi vs mobile data).
  - `muse` child processes now inherit JVM proxy vars (`HTTPS_PROXY`/`HTTP_PROXY`) when the environment lacks them, so proxy users can log in too.
  - New error hints for `device flow` / `transport` / `error sending request` and TLS/certificate failures pointing at the diagnostic + phone clock + terminal fallback.
  - Added `MuseNetworkDiagTest` (structure + proxy-env tests).

## [1.0.75] - 2026-12-03

### Fixed (Verbose `muse login` Diagnostics + Interactive Terminal Login)
- **Root-caused background `muse login` exit 1 (`RuntimeController`, `MuseLoginSheet`, `TerminalPage`):**
  - `muse login` now runs a full **preflight** first (`muse --version` executes, HOME writable, network to `api.meta.ai` reachable) — every check is logged under `[muse-auth]`, and a failed preflight aborts with the exact reason instead of a bare exit code.
  - stdout/stderr are captured **separately** (no more merged-stream evidence loss) with 40-line tails; failures emit the full tails plus a pattern-matched **Hint** (browser/TTY needed → use terminal, network, permissions, missing helper, 180s timeout).
  - New **Run preflight check** card, expandable **[muse-auth] Login logs** viewer with copy, and a full-output error card with copy in the Muse login sheet.
  - New **Open terminal for `muse login`** button: opens `TerminalPage` with `muse login` auto-typed into the PTY so Meta's browser/device approval can be completed interactively, plus `TerminalPage(initialCommand: ...)` support.
  - Added `museLoginPreflight` method channel + `MuseLoginVerboseTest` pinning the hint matrix.

## [1.0.74] - 2026-12-03

### Added (In-App `muse` Binary Installer — No Terminal Needed)
- **One-tap Muse Code CLI installer (`MuseInstaller`, `MuseInstallNotifier`):**
  - Downloads the official static `muse` binary (~400MB, `aarch64_linux`/`x86_linux`) straight from Meta's release channel (`api.meta.ai/muse-code/channels/muse-stable` → release manifest) with size + SHA-256 verification, then installs it executable as `runtime/bin/muse` — fully inside the app, no terminal/SSH required.
  - New **Install `muse` on this phone** buttons with live progress in the Muse login sheet, the Muse subscription settings section, and a dedicated **Muse Code CLI** card on the On-Device Runtime page; install state streams live over `muse_status` events and persists the version in `bin/muse-version.txt`.
  - Post-install `--version` sanity probe; clean error surfacing when the binary can't execute on a device.
  - Added `MuseInstallerTest` (channel/release manifest parsing, platform keys) alongside the existing `MuseRuntimeTest`.

## [1.0.73] - 2026-12-03

### Added (Muse Code Subscription Backend — Everyday Plan+ via `muse` CLI)
- **New Agent Backend: Muse Code subscription (`MuseRunner`, `MuseRuntime`, `ChatNotifier`):**
  - Added an **AI Agent Backend switcher** (Antigravity / Muse) in Settings plus `muse-spark` models (`1.3`, `1.3-contributor`, `1.2`, `1.2-contributor`, `1.1`) in the composer model pill and model picker, with per-backend reasoning effort (`none`–`ultra`).
  - Muse turns run headless `muse exec --json` with `--session-id` resume: full streaming text, tool-call timelines, and turn metrics reuse the existing chat UI; Turbo preset maps to `--disable-approval`, Plan mode to read-only flags.
  - Works **on-device** when a `muse` binary is present (`runtime/bin/muse`, incl. `muse login` browser/device flow and `META_API_KEY` override) and over **SSH Remote Hosts** (new per-host `muse` binary path; drives the workstation's signed-in CLI, e.g. after `muse login` on your PC/Mac).
  - `muse usage` quota probing is wired into the Usage Limits page as a synthetic Muse Subscription entry (5-hour / weekly remaining + raw output), and Muse turns never stamp Antigravity quota snapshots.
  - Subscription auth state, backend choice, model, and effort persist across restarts; git checkpoints (Rewind) and background-task cancellation work for Muse turns on both transports.
  - New `muse-spark-code-acp`-compatible JSONL envelope parser (`MuseExecParser`), `MuseModelCatalog` / `MuseAuthStatus` models, and unit tests (Dart + Kotlin).

## [1.0.72] - 2026-12-03

### Added & Fixed (Enforced `AGENTS.md` / `SKILL.md` Obedience, UI Indicators & Load `SKILL.md`)
- **Strict `AGENTS.md` & `SKILL.md` Enforcement Across All Backends (`AgentCustomizationHelper`, `ChatNotifier`):**
  - Added `AgentCustomizationHelper.resolveTurnCustomizations` with explicit `MANDATORY WORKSPACE RULES` (`<agents_instructions>`) and `MANDATORY ACTIVE SKILLS` (`<active_skills>`) framing.
  - Project `AGENTS.md`, `AGENTS.override.md`, and `CLAUDE.md` rules are now always enforced on ACP sessions (including under Quota Saver) and automatically re-injected whenever rules change on disk or on pinned Dextop Gemini Web threads.
  - Pinned skills and auto-matched discoverable skills now inject their full `SKILL.md` body directly into `<active_skills>` on every turn instead of relying solely on passive tool-read hints.
- **Load `SKILL.md` from Phone Storage & Active Skill Pinning (`PinnedSkillsNotifier`, `CustomizationsNotifier.importSkillFromFile`, `ActiveCustomizationsSheet`):**
  - Added **Load `SKILL.md` from file** (via Android file picker) in both the Chat Composer sheet and `CustomizationsPage`, automatically normalizing YAML frontmatter, saving into Project (`.agents/skills`) or Global (`~/.gemini/skills`), and pinning active in chat.
  - Added persistent skill pinning (`pinnedSkillsProvider`) so users can toggle any `SKILL.md` active for every turn.
- **Live UI Indicators for Active `AGENTS.md` & `SKILL.md` (`ChatComposerBar`, `MessageMetricsFooter`, `ChatMessage`):**
  - Added a live interactive `AGENTS.md` / `SKILL.md` status pill in `ChatComposerBar` showing active workspace rules and pinned skills (tappable to inspect rules, toggle pins, or load a `SKILL.md` file).
  - Added `appliedRules` & `appliedSkills` badges on assistant messages in `MessageMetricsFooter` showing which `AGENTS.md` and `SKILL.md` instructions were actively applied on each turn.

## [1.0.71] - 2026-12-01

### Added & Fixed (Built-in Harness Skills & Android `GIT_ASKPASS` Fix)
- **Root Fix for Termux `git` Credential Helper `Permission denied` (`GitCredentialAskpassHelper`, `RuntimeController`):**
  - Added shell-free `bin/git-askpass-gh` (`#!/system/bin/sh`) supporting `GH_TOKEN` / `GITHUB_TOKEN` / `gh auth token` and `GITLAB_TOKEN` / `glab auth token`, plus automatic `GIT_ASKPASS` and idempotent `GIT_CONFIG_COUNT` credential-helper overrides in `RuntimeController.buildEnv` and the `opt/git` `bin/git` wrapper so `git push`/`pull`/`fetch`/`clone` never invoke hardcoded Termux `/data/data/com.termux/files/usr/bin/sh -c`.
- **Bundled AI Harness Skills (`BuiltinHarnessSkills`, `CustomizationsOps`, `AgentCustomizationHelper`):**
  - Adopted core workflow skills from Claude Code / Codex / OpenCode / Antigravity harnesses — `/verify` (`verification-before-completion`), `/review` (`code-review`), `/debug` (`systematic-debugging`), `/commit-push` (Android Git + `GIT_ASKPASS`), and `/release-ci` (CI watch + AOSP APK release) — materialized into `~/.gemini/antigravity-cli/harness-skills/` (preserving user edits once the managed marker is removed) and exposed across ACP, External `/v1`, Dextop Gemini Web, and `/` autocomplete.

## [1.0.70] - 2026-12-01

### Added & Fixed (`AGENTS.md`, `CLAUDE.md`, & `SKILL.md` Full Compatibility)
- **Multiline YAML Frontmatter & Claude Code Skill Controls (`SkillFrontmatter`, `CustomizationsOps`):**
  - Fixed YAML frontmatter parsing in both Dart and Kotlin for folded (`>-`, `>`) and literal (`|-`, `|`) multiline descriptions, quoted/unquoted values, inline lists, and YAML arrays.
  - Added full support for `disable-model-invocation`, `user-invocable`, `allowed-tools`, `context: fork`, `agent`, `model`, `paths`/`globs`, and `trigger` (`always_on`, `model_decision`, `glob`, `manual`).
  - Added `$ARGUMENTS`, `$ARGUMENTS[N]` / `$0..$9`, `${CLAUDE_SKILL_DIR}` / `${SKILL_DIR}`, and `${CLAUDE_SESSION_ID}` substitution on `/<skill-name>` invocation, while surfacing Level-3 `scripts/`, `references/`, `examples/`, and `resources/` bundles.
- **Expanded Antigravity + Claude Code Discovery & `@include` Expansion (`CustomizationsOps`, `AgentCustomizationHelper`):**
  - Added `.git`-root ancestor walk, legacy `.agent/` folders, `AGENTS.override.md` directory override precedence, `CLAUDE.md`, `CLAUDE.local.md`, `.claude/CLAUDE.md`, `.claude/rules/**/*.md`, global `~/.claude/CLAUDE.md`, and `~/.claude/skills/*/SKILL.md`.
  - Added cycle-safe, root-bounded `@[label](path)` (Antigravity) and `@path/to/file` (Claude Code) include expansion.
- **Workspace Sync, Non-Tool Fallback & Lazy Subtree Injection (`CustomizationsNotifier`, `ChatNotifier`, `OpenAiCompatRunner`, `AcpFsTerminalHandler`):**
  - Replaced the stale `customizations.isEmpty` gate with `ensureForWorkspace(effectiveWorkspace)` so switching sessions/workspaces or editing `AGENTS.md`/`SKILL.md` refreshes automatically.
  - Preserved `AGENTS.md`/`CLAUDE.md` rules and `SKILL.md` progressive disclosure catalog on External `/v1` & Dextop Gemini Web even when `skipRepoMap` is true, added Level-2 auto-matching when tools are disabled, and injected Claude conventions + `.claude/skills` cleanly into ACP turns even under Quota Saver.
  - Added one-shot lazy injection of nested subtree `AGENTS.md`/`AGENTS.override.md`/`CLAUDE.md` and `paths:`-scoped rules when reading/editing files in `OpenAiCompatRunner` and `AcpFsTerminalHandler`.

## [1.0.69] - 2026-11-29

### Fixed & Improved (Mobile UI)
- **Responsive Chat Usage Limits Banner (`_TurnQuotaLimitLine` in `MessageMetricsFooter`):**
  - Replaced the single long horizontal text line with a compact mobile-friendly card: ellipsized model pool & account header row above wrapped status pills (`5h X% left`, `7d Y% left`, credits, and `Reset ...` countdown) so limits never get clipped or pushed off narrow phone screens.
- **Phone-Friendly `UsagePage` Cards (`_AccountQuotaCard`, `_QuotaWindowRow`, `_ModelQuotaCard`):**
  - Separated account plan tier pills below the name/email and moved reset timestamps onto a dedicated line above each progress bar so names, emails, percentages, and reset windows remain readable on 360px screens.
  - Wrapped model header badges (`turns` / `Not in plan`) so long model pool names stay legible without horizontal cramping.
- **Compaction Divider Overflow Guard (`MessageBubble`):**
  - Replaced the rigid compaction `Chip` between horizontal dividers with a `Flexible` pill container with ellipsis truncation for narrow mobile widths.

## [1.0.68] - 2026-11-29

### Improved
- **Gemini-Primary Usage Limit Progress Bars (`UsageOutputParser`, `UsagePage`):**
  - Updated `UsageOutputParser.parseUsageText` and `UsagePage` (`Quota Overview` hero bars & `All Accounts` cards) to prioritize Gemini model pools when computing and displaying primary 5-hour and weekly progress bars (falling back to Claude/GPT only if no Gemini quota is present), with a `Gemini primary` indicator.

## [1.0.67] - 2026-11-29

### Added & Improved
- **Multi-Account Usage Limits (`UsagePage`, `UsageNotifier`, `RuntimeController`, `MultiAccountVault`):**
  - Added `MultiAccountVault.prepareIsolatedHomeForAccount` and `RuntimeController.probeAllAccountsUsage` to probe live `/usage` & `/credits` for every saved account concurrently inside isolated temporary `HOME` directories without disrupting the active session.
  - Added `AccountQuotaReport` and an **All Accounts** card list on `UsagePage` displaying 5-hour & weekly remaining `%`, reset countdowns, model/pool breakdowns, and a 1-tap **Switch** button for inactive accounts.
  - Forced immediate quota refresh on account switch (`AuthNotifier.switchAccount`).
- **Remaining Usage Limits on Agentic Coding Results (`TurnQuotaSummary`, `MessageMetricsFooter`, `ChatNotifier`):**
  - Added `TurnQuotaSummary` on `ChatMessage` and `ChatTurnHelpers.isAgenticCodingTurn` so completed agentic coding turns (coding prompts, tool calls, or file changes) automatically display color-coded remaining 5h & weekly limits (with background post-turn refresh and tap-to-open `UsagePage`) while keeping casual conversation turns clean.

## [1.0.66] - 2026-11-29

### Added & Improved
- **Dextop Gemini Web Streaming, Stop & Thread Reuse (`DextopGeminiProtocol`, `OpenAiCompatRunner`, `ChatNotifier`):**
  - Added async `gemini_web_poll` delta streaming with partial `<tool_call>` tag buffering (`computeSafeStreamEndIndex`) for smooth live typing in Chat UI, automatic fallback to blocking `gemini_web_prompt`, and best-effort `gemini_web_stop` cancellation when the user stops generation.
  - Added `dextop:<tabId>` thread pinning via `SessionInfo.remoteConversationId` and `gemini_web_status` verification so follow-up user messages continue the live Gemini Web tab (`buildPinnedTurnPrompt`) without re-sending system prompts or trimmed history.
- **Dynamic MCP `tool_search` (`PhoneMcpServer`):**
  - Added opt-in `deferredToolSearch` mode exposing a compact 4-tool core schema (`tool_search`, `phone_device_info`, `phone_notify`, `var_inspect`) plus on-demand `tool_search` schema lookup by keyword (`shizuku`, `browser`, `screen`, `all`).
- **Cross-Session Project Memory (`.agy/memory/MEMORY.md` & `/learn`):**
  - Added `ProjectMemoryStore` (deduplicated bullet notes, strict prompt character budget) with `/learn` (`/remember`, `/memory`) slash command support and automatic `<project_memory>` context injection across native `agy`, `/v1`, and Dextop Gemini Web sessions.

## [1.0.65] - 2026-11-29

### Improved (Stability, Compatibility, Security, Privacy & Performance)
- **`PhoneMcpServer` Hardening:** Added strict loopback `Host` header + web `Origin` CSRF/DNS-rebinding rejection (`403 Forbidden`), constant-time Bearer token comparison (`MessageDigest.isEqual`), negative chunked-encoding DoS guard (`NegativeArraySizeException` prevention), `X-Content-Type-Options: nosniff` / `Cache-Control: no-store` headers, and a bounded `ThreadPoolExecutor` (`503 Service Unavailable` backpressure).
- **Dextop Gemini Web Protocol & Runner Hardening:** Replaced regex tool extraction in `DextopGeminiProtocol` with an $O(n)$ balanced-brace JSON scanner (supporting nested `{}` code edits and HTML-escaped `&lt;tool_call&gt;` tags), escaped nested `</tool_result>` markers, enforced `isSafeMcpTransport` (HTTPS for remote endpoints), masked errors with `SecretMask.mask` before Chat UI display, and capped/guarded `McpHttpClient` response reads (4 MiB max + empty `202`/`204` handling).

## [1.0.64] - 2026-11-28

### Added
- **Dextop Browser Gemini Web Backend (`http://127.0.0.1:38901/mcp`):**
  - Added `ProviderTransportKind.dextopMcpGeminiWeb` on `OpenAiProviderConfig` and a one-tap **Dextop Gemini Web** preset + Bearer token config on `CustomProvidersPage`.
  - Added `DextopGeminiProtocol` (`<tool_call>` / `<tool_results>` codec) and integrated multi-round Dextop MCP (`gemini_web_prompt` & `gemini_web_status`) inference into `OpenAiCompatRunner` so Antigravity Go's full Chat UI, `ToolApprovalCard` approvals, `$v_*` variables, RTK output compression, Read-Once dedup, and ChangeCard diffs work seamlessly on top of signed-in Gemini Web in Dextop Browser.

## [1.0.63] - 2026-11-27

### Added & Optimized
- **Modern Harness Token Engineering (RTK Filtering, Read-Once Cache, Surgical `edit_file`, Ignore Guards & Tiered Subagents):**
  - **RTK-Style Terminal Output Compression:** `CommandSafetyGuard.compressTerminalOutput` (Kotlin ACP) and `ToolVariableStore.compressTerminalOutput` (Dart `/v1`) strip ANSI/OSC color codes, collapse `\r` spinner/progress overwrites, trim blank floods, and deduplicate consecutive spam lines before context injection or variable storage.
  - **Surgical `edit_file` (`str_replace`) & Sliced `read_file` in `/v1`:** Added `edit_file(path, old_string, new_string, replace_all)` with strict unique-match validation (avoiding full-file output token rewrites on edits and integrating directly with `ChangeCard` diff views) plus `start_line`/`limit` slicing on `read_file`.
  - **Read-Once File Deduplication (`ReadOnceCache`):** Both ACP `fs/read_text_file` and `/v1` `read_file` track `(path, line, limit, mtime, contentHash)` and replace unchanged repeated reads with a 1-line `[READ-ONCE CACHE HIT]` pointer to `$v_read_*` (auto-invalidated on writes/edits or disk changes).
  - **`.agyignore` & Lockfile / Generated Asset Guards:** `RepoMapBuilder`, `/v1` `search_files`, and file read preview caps automatically skip or tightly bound lockfiles (`package-lock.json`, `Cargo.lock`, `pubspec.lock`, `yarn.lock`), `*.g.dart` / `*.freezed.dart` / `*.min.js`, and repo `.agyignore` / `.claudeignore` patterns.
  - **Tiered Subagent Model Routing (`/v1`):** Added optional **Subagent Model ID** (`subagentModelId`) on `OpenAiProviderConfig` and `CustomProvidersPage` (`delegate_subagent` `model` override) so subagents run on faster, lower-cost models while keeping frontier reasoning on the main thread.

## [1.0.62] - 2026-11-27

### Improved & Optimized
- **Prompt Cache Preservation & Deeper Token Savings Across ACP and `/v1` (`ToolVariableStore`, `OpenAiCompatRunner`, `SessionVariableStore`, `RepoMapBuilder`, `HarnessPage`):**
  - Made `<tool_variables>` system instructions **100% static** across turns (moving dynamic `Active session vars` into `<tool_variables_active>` at the tail of the latest user turn) so LLM prompt/KV-cache prefixes stay valid across consecutive turns, and skipped `<tool_variables>` on trivial chat/ack turns.
  - Added character-budget history trimming (`OpenAiCompatRunner.trimHistoryForBudget`), older-round `role: 'tool'` output collapsing during deep multi-round `/v1` loops, concise Quota Saver directive, conditional/capped `/v1` system customizations, and first-turn `<repo_map>` injection + native `search_files` tool (`grep`) for `/v1` providers.
  - Reduced native `AcpFsTerminalHandler.readBoundedFileContent` partial line-range cap from `120,000` to `24,000` chars (~6K tokens max) and synced compact `SessionVariableStore` preview sizes (`600 + 400` chars) with **Quota Saver**.
  - Added `compact` mode to `RepoMapBuilder` (~40% fewer tokens per symbol) and a configurable **Quota Saver Auto-Compact Cap** selector (`Auto 256K–800K`, `160K Balanced`, `128K Aggressive`, `96K Ultra`) on `HarnessPage`.

## [1.0.61] - 2026-11-27

### Added
- **Agent Pass-by-Reference Tool Output Variables (`$v_*`, `ToolVariableStore`, `SessionVariableStore`):**
  - Automatically stores large tool outputs across both **OpenAI-compatible `/v1`** (`OpenAiCompatRunner`) and **Native `agy acp` / `PhoneMcpServer`** (`SessionVariableStore.kt`, `AcpFsTerminalHandler.kt`) as named session variables (`$v_read_*`, `$v_cmd_*`, `$v_term_*`, `$v_phone_*`, `$v_last`, or custom `save_as`) so agents pass data by reference instead of re-typing thousands of tokens.
  - Returns compact `[VAR STORED: $name | <summary>]` cards with head/tail previews for large outputs while supporting `$var`, `${var}`, `$var.field`, `$var[0].id`, `$var[1:50]`, `.length`, `.lines`, `.keys`, `inspect_var` / `var_inspect` (line slices & regex grep), and live chunk-safe expansion during streaming via `StreamingVariableExpander`.
  - Added parallelizable `delegate_subagent` and `run_command` `stdin` piping (with base64 safe transport) in `OpenAiCompatRunner` so multi-agent fan-outs share `$v_*` context effortlessly without token duplication.
  - Added a persisted **Tool Output Variables (`$var`)** toggle in `HarnessPage` (`HarnessNotifier`) synced natively to the Android runtime bridge.

## [1.0.60] - 2026-11-27

### Added
- **Universal Recursive Self-Improvement Loop (`/rsi`):**
  - Added a bounded AlphaEvolve + Evaluator-Optimizer + RSP-inspired `/rsi` loop (`RsiEngine`, `RsiProjectProfile`, `RsiLoopNotifier`, `RsiControlSheet`, `RsiStatusBanner`) usable across **any Git project** directly from chat (`/rsi [objective | status | stop]`, `/self-improve`, `/evolve`), `HarnessPage`, and `CommandPaletteDialog`.
  - Auto-detects the project's active Git branch, version manifest (`app/pubspec.yaml + sync_version.py`, `pubspec.yaml`, `package.json`, `Cargo.toml`, `pyproject.toml`, or Git tags), local verification command (`flutter test`, `dart test`, `npm test`, `pytest`, `cargo test`, `go test`, `./gradlew test`), GitHub Actions CI workflows, and optional tag/APK release workflows.
  - Supports three `RsiReleaseMode` policies (`Auto (Detect Repo)`, `Tag + Release`, `CI / Verify Only`), bounded self-heal retries on CI or local test failures, evolutionary lineage persistence (`agy_rsi_loop_v1`), and automatic progression across generations after green CI and release verification.

## [1.0.59] - 2026-11-27

### Fixed
- **Stats & Spend Cache Hit Rate & ACP Token Accounting (`TokenUsage`, `AcpCodec`, `UsageStatsAggregator`):**
  - Added support for `agy acp`'s `cachedReadTokens` and `thoughtTokens` JSON keys (plus `cachedTokens` and nested `prompt_tokens_details` / `completion_tokens_details` fallbacks) in `TokenUsage.fromJson` so prompt-cache reads and thinking tokens are no longer dropped as `0`.
  - Handled ACP `sessionUpdate: "usage_update"` events in `AcpCodec` and `ChatNotifier`, preserved all non-zero token fields across `ChatTurnHelpers.mergeStepUsage`, and recorded merged turn usage into `UsageNotifier.recordTurn`.
  - Fixed `UsageStatsSummary.cacheHitRatePct`, `ModelUsageAggregate.cacheHitRatePct`, `uncachedInputTokens`, and `ModelPricingCatalog.estimateTurnCostUsd` to compute cache hit rate consistently over total prompt tokens (`inputTokens + cacheReadTokens`), matching the chat footer and live status bar, and normalized OpenAI `/v1` `prompt_tokens` in `OpenAiCompatRunner`.

## [1.0.58] - 2026-11-27

### Added
- **Chat Backup & Restore (`ChatBackupPage`, `ChatBackupService`, `ChatBackupBundle`):**
  - Added a dedicated **Chat Backup & Restore** screen reachable from Settings, Sessions Drawer (`Backup & Restore Chats` and per-session `Backup Chat…` menu), Command Palette, and Replay & Export (`Save Backup (.json.gz)`).
  - Supports backing up all chats or specific filtered chats, optional inclusion of archived sessions, composer drafts, and referenced workspace/project definitions, with GZip compression (`.agychats.json.gz`), plain JSON (`.agychats.json`), and readable Markdown digest (`.md`) exports.
  - Added on-device **Local Snapshots** (`agy_chat_backups/`) for instant point-in-time restore points, plus Android Downloads export, system Share Sheet (`XFile`), file picker restore (`FilePicker`), and clipboard/paste JSON import (including compatibility with single-chat Replay JSON exports).
  - Added a **Restore Preview Dialog** showing new/updated/copied/skipped counts and per-chat selection with 4 conflict strategies: `Merge (Keep Newer)`, `Skip Existing`, `Import as Copies`, and `Overwrite Existing`.

## [1.0.57] - 2026-11-27

### Added
- **Stats & Spend Analytics (`StatsPage`, `UsageStatsAggregator`, `LifetimeUsageStats`):**
  - Added a dedicated **Stats & Spend** screen reachable from Settings, Quick Panel (`Stats · $...`), Usage Limits AppBar, Sessions Drawer, and Command Palette (`Stats & Spend Analytics`).
  - Added timeframe switching (`5h`, `24h`, `7d`, `14d`, `All` lifetime), 2x2 KPI cards (Total Spend, Total Tokens, Requests, Cache Savings + Hit Rate), `Token & Cost Breakdown` stacked distribution bar + detailed category table (Uncached Input, Cache Read, Cache Write, Output, Thinking), interactive `Daily Activity` chart (`Spend`, `Tokens`, `Requests`), sortable `Models Used` breakdown, `Workspace & Account Data` summary, Markdown report copy, and reset confirmation dialog.
  - Added monotonic `LifetimeUsageStats` persistence (`agy_lifetime_usage_stats_v1`) with 90-day daily buckets and automatic seeding from existing 14-day ledger records so historical usage survives 14-day ledger pruning.

## [1.0.56] - 2026-11-27

### Improved & Optimized
- **Compact, Mobile-First Settings UI (`SettingsPage`):**
  - Tightened padding/card margins (`ConstrainedBox(maxWidth: 640)` on wide screens, zero outer card margin on narrow phones), added compact tiles, switches, action buttons, choice chips, badges, and full-width `SegmentedButton` controls (`showSelectedIcon: false`) so nothing clips or feels oversized on 360px phone screens.
- **Much Faster Usage Limits Probing & Instant Cache (`RuntimeController`, `SshAgyRunner`, `UsageNotifier`, `UsagePage`):**
  - Parallelized `agy models`, `/usage`, and `/credits` CLI probes on both Android native (`RuntimeController.probeUsage`) and SSH (`SshAgyRunner.probeUsage`), plus streaming early-exit in `runInteractiveProbe` as soon as quota metrics arrive instead of waiting out the full timeout.
  - Added persistent probe caching in `SharedPreferences` (`agy_usage_probe_cache_v1`), in-flight probe deduplication, and a 60s freshness window on auto-open (`force: true` on manual refresh) so `UsagePage` opens instantaneously.

## [1.0.55] - 2026-11-27

### Fixed
- **Accurate Previous / Next User Turn Navigation (`ChatScreen`, `ChatTurnHelpers`):**
  - Replaced blind scroll-ratio jumps and stale turn cursors with viewport-aware direction tracking (`ChatTurnHelpers.resolveTurnNavigationTarget` + `_ChatRowMountProbe`), so pressing **Previous user turn** from inside a long AI reply jumps cleanly to that turn's user bubble (then steps upward), and pressing **Next user turn** at the bottom never jumps backward to Turn #0.
  - Reset turn cursor automatically on manual scrolling, prompt submission/steering, and *Jump to latest*; locked `_isProgrammaticScroll` and waited for `_visibleLimit` expansion layout before binary-seeking across variable-height `ListView` items and aligning smoothly with `Scrollable.ensureVisible`.

## [1.0.54] - 2026-11-26

### Added & Improved
- **User-Configurable Category Effort Profiles (`EffortCategory`, `EffortCategoryProfile`):**
  - Replaced opaque automatic effort overrides with explicit per-category Thinking Effort configuration (`Simple Chat / Q&A` = `Low`, `Normal Task` = `Medium`, `Refactor & Debug` = `High`, `Deep & Audit` = `XHigh`, `Compaction` = `Low` by default).
  - Added the **Effort Per Category** editor and **Reset defaults** control under **Category Effort Routing** in `HarnessPage`, persisted via `HarnessNotifier` (`SharedPreferences`) and applied cleanly to both prompt routing and manual/auto compaction.
  - Updated `ChatComposerBar` effort pill to show live `<Category> · <Effort>` previews (e.g. `Chat · Low`, `Normal · Medium`, `Refactor · High`, `Deep · XHigh`) instead of generic `Auto` labels, while preserving 1-tap per-turn pins (`Pin · <Effort>`) and inline `!low`–`!max` tags.

## [1.0.53] - 2026-11-26

### Added & Improved
- **Context-Aware & Runtime-Escalating Thinking Effort (`HarnessTurnRouter`, `ChatNotifier`):**
  - Integrated real active session signals (`changedFiles`, `toolCalls`, and recent tool failures/loop warnings via `ChatNotifier.summarizeSessionRoutingContext`) into adaptive Thinking Effort routing so multi-file/error-recovery follow-ups automatically receive higher effort while casual acknowledgments stay `Low`.
  - Wired automatic 1-tier effort escalation (`stepUpEffort` via `forceEscalate`) into `breakLoopAndPivot` retries so stuck turns step up automatically within the selected model's capabilities.
  - Added inline quick override tags (`!low`, `!med`, `!high`, `!xhigh`/`!extra`, `!max`) stripped automatically before prompt submission (preserving markdown/inline code snippets).
- **Live Effort Preview & 1-Tap Override in Composer (`ChatComposerBar`):**
  - Effort pill now previews real-time `Auto · <Effort>` and `Tag · <Effort>` while typing via isolated `ValueListenableBuilder`, and lets users pin a 1-turn override (`Pin · <Effort>`) or return to `Auto` in a single tap.
  - Fixed `SettingsNotifier.setModel` async load guard (`_dirtyKeys`) so rapid model changes on cold start are never overwritten by initial preference loads.

## [1.0.52] - 2026-11-26

### Changed & Improved
- **Model-Preserving Adaptive Thinking Effort (`HarnessTurnRouter`):**
  - Eliminated hidden model downgrading to `gemini-3.8-flash` or `gemini-4-hydrogen` overrides across Smart Effort Routing, `Fast`/`Ultrafast` speed tiers, and `/compact`. Turns now always honor the user's selected model to prevent future deprecation breakage and unexpected model swaps.
  - Added full 5-tier Thinking Effort adaptation (`low`, `medium`, `high`, `xhigh`, `max`) using weighted semantic and structural complexity scoring with full English and Bahasa Indonesia (formal & casual/mixed) prompt detection.
  - Expanded `AgyModelInfo.availableEfforts` and `supportsMaxEffort` across Gemini 4 (`Neon`, `Carbon`, `Argon`, `Hydrogen`), Claude (`Opus 5.5`, `Sonnet 5.5`), and dynamically discovered models that support `Max` effort, and updated Harness UI copy accordingly.

## [1.0.51] - 2026-11-26

### Fixed & Improved
- **Long-Lived OAuth Token Keep-Alive & Cross-Device Export Persistence (`OAuthTokenManager`):**
  - Eliminated next-day `Authentication required` (`-32000`) expirations after importing `.agycreds.json` bundles or waking from sleep by proactively refreshing `antigravity-oauth-token` via Android's native HTTPS stack (`https://oauth2.googleapis.com/token`) whenever access tokens are expired or within 15 minutes of expiry.
  - Updated `MultiAccountVault` to refresh active and dormant accounts automatically during `exportAccount`, `importEncryptedBundle`, `switchAccount`, and periodic vault maintenance (`refreshSavedAccountsKeepAlive`), keeping exported bundles and saved multi-account slots continuously ready.
  - Wired proactive pre-spawn token refreshes before `prewarmAcpWorker`, `startTurn`, `verifyAuth`, and `probeUsage`, added transparent single-retry self-healing on `-32000 Authentication required` in `AcpSessionManager`, added 35-minute foreground keep-alive + network-recovery refresh hooks in `AgyService` and `HomeShell` resume, and prevented `logout()` from triggering remote CLI `/logout` calls that could disturb exported sessions on other devices.

## [1.0.50] - 2026-11-26

### Performance & Reliability
- **Android Native Runtime Offloading & Battery Efficiency:**
  - Offloaded shell toolchain provisioning and ACP/subprocess turn preparation off the Main Thread in `RuntimeController`, plus moved heavy `RuntimePlugin` and `PhonePlugin` IPC calls (runtime lifecycle, terminal session ops, clipboard image decoding, Shizuku commands, and browser automation) onto dedicated background executors.
  - Throttled foreground notification updates (`1500ms`) with text deduplication in `AgyService`, restricted `PARTIAL_WAKE_LOCK` to active turns only, throttled `RuntimeInstaller` progress callbacks (`>= 2%`), capped `WorkspaceOps.listWorkspace` at `600` entries, switched `PhoneControlCoordinator` history to synchronized `ArrayDeque`, and bounded `LifecycleHooksManager` / `DeviceGatewayHelper` process stdout collection with strict timeouts.
- **Flutter UI & Rendering Optimizations:**
  - Narrowed Riverpod `ref.watch` subscriptions via `.select(...)` across `app.dart`, `HomeShell`, `ChatScreen`, `OverviewPanel`, `QuickPanel`, `WorkspacePage`, and `backgroundTasksProvider` so streaming token deltas and background logs no longer trigger unrelated subtree rebuilds.
  - Added image decode bounds (`cacheWidth`/`cacheHeight`), virtualized `AttachmentPreviewStrip`, `SessionsDrawer`, and `GitHubDiffViewer` (`<= 8` files), isolated `CircularProgressIndicator` animations in `RepaintBoundary`, cached `GptMarkdownThemeData`, added 100ms console batching + async `file.exists()` in `WebPreviewPage`, and added a zero-allocation fast-path pre-check to `AgySecretMask.mask`.
- **Dart State, Persistence & Remote Runner Speedups:**
  - Buffered streaming text/thought deltas in `ChatNotifier` via `StringBuffer` within the 48ms UI coalescing window (eliminating $O(L^2)$ string/list allocations), added `HarnessContextSnapshot` value equality and `Expando`-memoized tool string token estimation in `contextBudgetProvider`, and deduplicated cold-start prewarm/customization refreshes.
  - Converted synchronous file I/O to async + background isolate JSON decoding (`>16KB`) in `ChatMessageStore`, eliminated duplicate JSON decoding via `AcpCodec.parseDecodedMessage` + capped stderr in `SshAgyRunner`, reused `http.Client` connections across tool rounds in `OpenAiCompatRunner`, and parallelized `RepoMapBuilder` file reads in batches of 8.

## [1.0.49] - 2026-11-26

### Improved
- **Smooth UI Responsiveness on Large Edits & High-Volume `Read` Turns:**
  - Coalesced rapid `AgyToolCallEvent` bursts (`48ms` window) and compact-hashed large parameters in `ChatNotifier` so high-frequency `Read` and multi-file edit events no longer rebuild the chat screen on every delta or run `jsonEncode` on raw file contents on the UI thread.
  - Debounced mid-turn persistence (`2s`) in `ChatNotifier` and added sequential per-session write queuing + background isolate `jsonEncode` (`compute`) in `ChatMessageStore` to prevent main-thread serialization freezes and `.tmp` file races.
  - Bounded `UnifiedLineDiff` Myers DP depth (`n + m <= 3000`, `maxD = 400`), passed `maxBodyLines: 240` in `AcpCodec` (skipping identical `oldText == newText` blocks), fast-pathed `ChatTurnHelpers.isFileEditTool` for read/search tools, bounded `MilestoneStackCard` collapsed preview regex masking, and virtualized large `ChangeCard` diff sheets with `ListView.builder`.
- **Clean Post-Result Mini Diff-View & Faster `arm64`-Only Releases:**
  - Removed the live mini-diff banner above the composer in `ChatScreen` so changed files appear cleanly via `ChangeCard` only after each assistant response finishes, while hardening `WorkspaceOps.gitDiff` (`statusOk`, `512KB` diff cap) and `WorkspaceDiffNotifier` refresh serialization.
  - Updated `.github/workflows/release-apk.yml` to build signed `arm64` release APKs by default (keeping `x64` optional via `include_x64` dispatch input) for faster release builds.

## [1.0.48] - 2026-11-26

### Improved
- **Smooth Mini-Diff Banner Performance During Streaming Edits:**
  - Replaced `O(N_messages * N_tools)` `_messagesSignature` scanning on every 33ms token delta with an `O(1)` latest-turn file-edit signature check in `WorkspaceDiffNotifier`.
  - Throttled mini-diff refreshes during active streaming (`1500ms` trailing debounce instead of running Myers diffs & `git diff` on every single tool event), capped secondary `gitDiffDetailed` directory checks to at most `2` recent tool directories, and skipped redundant state emissions when file summaries haven't changed.
  - Offloaded large unified diff parsing (`>48 KB`) to a background Dart isolate via `compute()` in `RuntimeBridge.gitDiffDetailed`.
  - Isolated `WorkspaceChangesBanner` with `RepaintBoundary`, `select((s) => s.files)`, and bounded fixed-height `ListView` (removing expensive `shrinkWrap: true` intrinsic layout passes).

## [1.0.47] - 2026-11-26

### Changed & Improved
- **Adaptive Auto-Compaction (256K–800K):** Raised the Quota Saver auto-compaction floor from `160K` to **`256K` tokens** and made `HarnessContextMonitor.resolveAdaptiveCompactTokens` adaptive: scales to **`512K`** for medium coding / high-effort turns and up to **`800K`** automatically for complex or large tasks (e.g., `refactor`, architecture, multi-file edits `>=4` files, or `>=20` tool calls).
- **Inference Speed Tier UI & Conversational Flash Routing:** Exposed `Regular` / `Fast` / `Ultrafast` Speed Tier selectors in `HarnessPage` and `QuickPanel`, and routed short conversational greetings/acks to `gemini-3.8-flash` (`low`) under Quota Saver mode.
- **BFS Repo Map, ACP Prewarm Alignment & OOM-Safe File Reads:** Switched `RepoMapBuilder` to breadth-first scanning (with `600`-token / `80`-file Quota Saver caps), aligned `prewarmAcpWorker` signatures (`extraDirs`, `skipPermissions`, `agent`) with `startTurn`, synchronized `configLock` around ACP config/prompt dispatch, and added bounded/streaming `fs/read_text_file` reads for files `>512 KB`.

## [1.0.46] - 2026-11-26

### Added & Optimized (Better, Cheaper & Faster Harness)
- **Quota Saver & Smart Effort Routing (`HarnessTurnRouter`):**
  - Wired `InferenceSpeedTier` (`Regular` / `Fast` / `Ultrafast`) and **Smart Effort Routing** (`smartRoutingEnabled`) so short conversational/status turns automatically use lighter models (`gemini-4-hydrogen` / `gemini-3.8-flash`) and `low` reasoning effort while keeping flagship models intact for multi-file coding and debugging.
  - Added **Quota Saver Mode** (`quotaSaverEnabled`, enabled by default): caps auto-compaction at **160K tokens** on 1M-context models instead of waiting until 800K, routes `/compact` turns to `gemini-3.8-flash` (`low` effort), skips duplicate `<agents_instructions>` Turn-1 prompt injection on native `agy` (which already loads `GEMINI.md`/`AGENTS.md`), and skips `<repo_map>` on trivial/slash turns.
  - Added **Coding Minimal MCP** mode on `PhoneMcpServer` (`phone_notify` + `phone_subagent_notify` only instead of all 16 UI/hardware/Shizuku schemas) and truncated oversized MCP tree/dump payloads >8 KB.
  - Added **Auto-Pivot Stuck Loops** (`autoPivotLoopEnabled`), tightened `CommandSafetyGuard` offload threshold to **6 KB** (`1.5 KB` head + `2.5 KB` tail), and added pagination bounds (`24 KB` / `320` lines) to unbounded ACP `fs/read_text_file` calls.
- **Latency & Speed Optimizations:**
  - **Standby ACP Pre-Warming & Delta Config RPCs:** `AcpSessionManager` pre-warms an initialized standby `agy acp` worker when the runtime becomes ready, and `AcpConfigAndPromptHelper.queueConfigOptions` skips unchanged `session/set_config_option` RPCs on warm worker reuse.
  - **Non-Blocking Pre-Turn Checkpoints & Clean Git Fast-Path:** `ChatNotifier` now dispatches `createCheckpoint` asynchronously in parallel with prompt startup (and skips it in read-only `plan` mode), while `WorkspaceOps.createCheckpoint` uses a single `git status --porcelain` fast-path on clean repos.
  - **Memoized Disk I/O, Cached Repo Map & Deterministic Auto-Verify:** Memoized `GEMINI.md`, `mcp_config.json`, and `settings.json` writes in `CustomizationsOps`, deduplicated `/sdcard` vs `/storage/emulated/0` in `--add-dir`, added a 60s TTL cache + background pre-warming to `RepoMapBuilder`, and ran `autoVerifyEnabled` locally in shell without burning an LLM turn when tests pass.

## [1.0.45] - 2026-11-26

### Fixed
- **Prevent Diff Count Inflation & Stale Post-Commit/Compaction Session Changes:**
  - Added `UnifiedLineDiff` (prefix/suffix trimming + Myers O(ND) diff + 3-line unified context hunks) in `agy_client` so `AcpCodec` emits minimal hunks instead of dumping entire files as `-old` + `+new` lines inside `diffPreview`, and shared the same algorithm with `ChatTurnHelpers` (removing the `m*n <= 40000` full-file fallback).
  - Updated `ChatTurnHelpers.extractChangedFilesFromTools` so `outStr` never overwrites accurate `Target`/`Replacement` edits, while still preferring `outStr` when tool parameters lack `oldText` (e.g. `write_to_file` `Overwrite: true`).
  - Added `ChatTurnHelpers.extractUncommittedFilesFromTools` and updated `WorkspaceDiffNotifier` to stop walking backwards across `isCompactionSummary` boundaries or successful shell `git commit` commands, and to filter out `chatFiles` already confirmed clean by real Git repositories (normalizing `/storage/emulated/0/` and `/sdcard/`).

## [1.0.44] - 2026-11-26

### Added
- **Adopted Mobile-Native Capabilities from `antigravity-android#37`:**
  - **Rich Tool Approvals (`RemoteInput`) & Subagent Cancel Notifications:** `ApprovalNotificationHelper` & `ApprovalNotificationReceiver` now include a **Deny w/ Comment** inline direct-reply action (API 31+ `FLAG_MUTABLE`) that forwards instructions directly into `ChatNotifier`, plus a low-importance `agy_subagents` progress channel with a **Cancel** action and `phone_subagent_notify` MCP tool.
  - **Gboard / Keyboard & Clipboard Image Paste (`ClipboardImageHelper`):** Added 12 MiB-capped safe `content://` image reading (`ClipboardImageHelper`), `ContentInsertionConfiguration` (`image/*`) on `ChatComposerBar` so Gboard/IME screenshots commit straight into chat attachments, and a **Paste clipboard image** action in the composer menu.
  - **Headless Offscreen Browser Subagent (`HeadlessBrowserHelper` / `phone_browser`):** Isolated offscreen WebView automation (zero `@JavascriptInterface`, strict `http`/`https` allowlist) supporting `navigate`, `eval`, `click`, `type`, `get_text`, `screenshot`, `console_logs`, and `close` via `PhoneMcpServer` & `PhoneBridge`.
  - **Voice Foreground Service (`VoiceForegroundService`):** Added `agy_voice` notification channel with bounded wake lock, gentle passive audio focus, and notification **Mute/Unmute** + **Stop Voice** controls wired into `VoicePlugin`.
  - **Expanded Terminal Extra-Keys & Localhost Live Preview:** Expanded `TerminalPage` with full shell extra-keys (`Ctrl+Z/L/A/E`, arrow keys, `Home`/`End`/`PgUp`/`PgDn`, `/`, `-`, `|`, `~`, `@`, `Paste` & toggle) and upgraded `RemoteWebPage` with `http://127.0.0.1` Localhost Preview & external browser launcher.

## [1.0.43] - 2026-11-26

### Fixed
- **Accurate Diff Removal (`-`) Tracking Across Shadow Git, Git CLI, ACP & Chat Tools:**
  - Seeded `${shadowDir}/index` (`core.bare = false` + `read-tree HEAD`) in `WorkspaceOps` so Shadow Git diffs don't misreport unmodified files as `D` + `??` phantom additions and accurately report deletions.
  - Preserved leading `' '` in Git porcelain v1 status lines (` D file` / ` M file`) instead of `.trim()` chopping the first character off removed file paths, and added `deletedPaths` fallback + Git rename (`{old => new}`) normalization in `FileChangeEntry.fromGitOutputs`.
  - Preserved `diffPreview` (`oldText`/`newText`) in `AcpCodec` even when `rawOutput` or text `content` is present, and merged `tool_call` -> `tool_call_update` parameters/outputs in `ChatNotifier`.
  - Upgraded `ChatTurnHelpers` with LCS line diffing, `delete_file`/`remove_file` recognition, multi-hunk retention per file, and a `deleted` 0-line badge in `ChangeCard`.

## [1.0.42] - 2026-11-26

### Added
- **GitHub-Style Diff Syntax Highlighter & Intraline Word Emphasis:** Added `DiffSyntaxHighlighter` & `DiffSyntaxPalette` (GitHub Light & Dark color tokens across Dart/Kotlin/JS/TS/Go/Rust/Python/Shell/JSON/YAML/SQL/XML/Markdown) inside `GitHubDiffViewer` (Unified & Split views) and `DiffLineView`, complete with GitHub-style intraline substring highlight on paired removal/addition lines.

## [1.0.41] - 2026-11-26

### Fixed
- **Sync Chat-Result File Changes to Bottom Mini-View:** `WorkspaceDiffNotifier` now merges uncommitted live Git changes with `changedFiles` / tool-edit outputs from the active chat's result (checking matched tool directories when unmatched and combining unified diffs), updates immediately as chat results arrive, and clears committed entries cleanly via `markCommitted` after Commit & Push.

## [1.0.40] - 2026-11-26

### Changed
- **Fast Chat-Switch Diff Performance:**
  - Memoized `RuntimeController.ensureShellToolchain()` so `buildEnv()` no longer re-spawns BusyBox/Bash health-check processes or re-walks 100+ applets on every `git` command.
  - Added pure-Java `.git` / `shadow_git` fast-path + single `git status --short --branch -uall` probe in `WorkspaceOps.gitDiff`, skipping `git diff` / `git diff --numstat` / `rev-parse HEAD` entirely when clean or untracked-only.
  - Added per-session & per-CWD caching, 0ms snapshot swap on chat switch, microtask coalescing, and parallel secondary repo probing in `WorkspaceDiffNotifier`.

## [1.0.39] - 2026-11-26

### Fixed
- **Exclude `phone_storage` / `sdcard` Runtime Symlinks from Git Diff & Shadow Git:** Updated `WorkspaceOps` (`gitDiff`, `ensureShadowGitInitialized`, `createCheckpoint`, `restoreCheckpoint`) to ignore runtime convenience symlinks (`phone_storage`, `sdcard`) via `info/exclude`, Git `:(exclude)` pathspecs, and symlink guards so `phone_storage` (`-/storage/emulated/0`) no longer shows up as a phantom 1-line deletion.

## [1.0.38] - 2026-11-26

### Fixed
- **Git Execution on Android (`gitDiff` / `gitCommitAndPush` / `createCheckpoint`):** Resolved bare `"git"` executable against `runtime/bin/git` (`opt/git` fallback) in `RuntimeController.runCapturedArgs` so `ProcessBuilder` finds bundled `git` instead of failing on Android Zygote `PATH`, and passed `-c safe.directory=*` across `WorkspaceOps` git commands to prevent dubious-ownership failures on `/sdcard` repositories.
- **Bottom-of-Chat Mini Diff & Turn Change Extraction:** Populated `changedFiles` directly on `AgyTurnResultEvent`, expanded `ChatTurnHelpers.extractChangedFilesFromTools` (`ReplacementChunks`, `oldText`/`newText`, `old_string`/`new_string`, ACP diff outputs) and `AcpCodec` diff hunk headers, caught `PlatformException` safely in `RuntimeBridge.gitDiffDetailed`, and searched active session, project folders, runtime root, and edited-file repo roots in `WorkspaceDiffNotifier`.

## [1.0.37] - 2026-11-26

### Changed
- **Standalone Diff Viewer Page:** Moved Git Diff review out of the Side Panel into a dedicated full-screen `DiffReviewPage` (`Scaffold` + `AppBar` with branch badge, `GitHub / Swipe / Raw` display modes, hunk revert, Commit & Push, and Ask AI Review).
- **Bottom-of-Chat Changes Mini-View:** Added `WorkspaceChangesBanner` + `workspaceDiffProvider` right below the chat thread (collapsible milestone-style card showing live changed files and `+N -M` line counts such as `+324 -126`); tapping the header or any file jumps directly into `DiffReviewPage`.
- **Diff Rendering & Parser Fixes:** Fixed `DiffHunkParser.parse` for hunk-only snippets (`fallbackFilePath`) and quoted filenames, expanded untracked directories via `git status --short -uall`, and upgraded unified/split diff rows with `SelectionArea` and distinct red/green left gutter bars for removals and additions.

## [1.0.36] - 2026-11-26

### Changed
- **Unified Composer Agent Mode Pill:** Consolidated the redundant `Auto-Dev` (permission preset), `Fast` (execution mode), and `Regular` (unused speed tier) pills below the chat composer into a single `AgentComposerMode` picker (`Auto-Dev`, `Accept Edits`, `Standard`, `Plan / Ask Only`, plus SSH `Auto (Sandbox)`) that atomically updates both permission preset and `--mode`.
- **Execution Mode Label Clarity:** Renamed `AgyExecutionMode.standard` label from `Fast` to `Standard` so it accurately reflects `default` CLI mode without colliding with inference speed labels.

## [1.0.35] - 2026-11-26

### Added
- **GitHub-Style Diff Viewer:** Added `GitHubDiffViewer` & `GitHubDiffPage` (`DiffReviewView` default mode + `ChangeCard` launcher + Command Palette) with changed-files tree/jump sheet, search & `All / Modified / Added / Deleted` filters, 5-block GitHub diffstat bars, collapsible file cards with **Viewed** checkboxes, dual-gutter line numbers, and **Unified / Split** (side-by-side) diff modes.
- **Full Working-Tree & Shadow Git Diffs:** Upgraded `WorkspaceOps.gitDiff` to combine staged/unstaged diffs, synthesize unified diffs for untracked text files, and diff non-git workspaces against their Shadow Git checkpoints.

## [1.0.34] - 2026-11-25

### Added
- **Actionable Approval Notifications:** Background tool permission prompts (`session/request_permission`) now post high-priority notifications with **Approve** and **Deny** action buttons handled directly by `ApprovalNotificationReceiver` & `ApprovalNotificationHelper`.
- **Android Share Sheet (`ACTION_SEND` / `ACTION_SEND_MULTIPLE`):** Share error logs, code snippets, images, or files from any Android app directly into the Antigravity Go chat composer (`MainActivity` + `SharedInboxNotifier`).
- **Swipe Per-Hunk Diff Review:** Added `DiffHunkParser` / `DiffHunkReverter` and swipe-to-accept / swipe-to-revert (`Dismissible` + tap controls) hunk cards inside `DiffReviewView`.
- **Extended Shizuku Developer Tools:** Added `phone_shizuku_logcat`, `phone_shizuku_install`, and `phone_shizuku_ui_dump` MCP tools and quick buttons in `PhoneControlPage`.
- **Workspace-Aware Voice & Audio Summaries:** Added `VoicePromptNormalizer` to map spoken coding phrases & workspace filenames and clean markdown replies for Android `TextToSpeech` playback (**Listen** button in `MessageBubble`).
- **Shadow Git Checkpoints & 1-Tap Undo Turn:** `WorkspaceOps.createCheckpoint` / `restoreCheckpoint` now fall back to an isolated Shadow Git repository (`shadow_git/`) when a workspace has no `.git` folder, paired with an **Undo Last Turn** button in `ChatScreen`.
- **Smart Context Repo Map, Lifecycle Hooks & Auto-Compact:** Added `RepoMapBuilder` (`<repo_map>` multi-language symbol indexer), configurable `PreToolUse` / `PostToolUse` `LifecycleHooksManager` (blocking `.env`/keystores/personal media and running post-edit formatters), and automatic post-turn `/compact` at >=80% context usage.
- **In-App WebView Preview + Mini Console:** Added `WebPreviewPage` side-panel tab with injected `AgyConsole` (`console.log`/`warn`/`error`, `window.onerror`) capture and 1-tap **Fix errors** prompt dispatch.
- **Hybrid Offline Fallback, Cost Meter, HTTP/SSE MCP & Eco Policy:** Added local LLM offline fallback in `CustomProvidersNotifier`, `ModelPricingCatalog` USD cost estimates in `MessageMetricsFooter` & `UsagePage`, `McpHttpClient` HTTP/SSE handshake & tool discovery in `CustomizationsPage`, `Plan / Ask Only · Standard · Auto-Dev` profile clarity, and `DevicePolicyNotifier` battery (<15%) & cellular eco policy warnings.

## [1.0.33] - 2026-11-25

### Fixed
- **Anchored Mobile Slash (`/`) & `@` Mention Overlays:** Moved `/` command and `@` file autocomplete popups out of the main `Column` into a `Positioned` overlay inside the chat `Stack` (`ChatScreen`), preventing the composer bar from jumping halfway up the screen with blank space below when typing `/` on mobile keyboards.

### Improved
- **Chat UI & UX Polish:** Refined `ChatComposerBar` and `ChatPickerPill` borders/radii/chevrons, polished `ChatEmptyHero` icon badge and suggestion chips, styled user message bubbles and header dividers, formatted streaming token counts `>= 1,000,000` cleanly as `M tok` (e.g. `106.8M tok`), and hid floating turn-navigation buttons while `/` or `@` menus are open.
- **Long Chat History & Streaming Performance:** Windowed initial chat rendering to the latest 40 messages with **Load earlier / Show all** controls, wrapped message rows in `RepaintBoundary`, collapsed `MilestoneStackCard` details on older messages (`globalIdx < totalCount - 4`), memoized `_StreamingAgentStatusBar` stats across 1-second timer ticks, skipped `SelectionArea` wrapping while streaming markdown, and coalesced `ChatNotifier` delta UI emits to 33ms batches.

## [1.0.32] - 2026-11-25

### Added
- **`AGENTS.md` & `SKILL.md` Full Support:** Added discovery across Global, Project, and Built-in directories (`~/.agents/`, `~/.gemini/`, `.agents/skills/`, `.gemini/skills/`, `.claude/skills/`), YAML frontmatter parsing (`name`, `description`), in-app creation & editing in `CustomizationsPage`, `/` slash command autocomplete & expansion in chat, `<agents_instructions>` context injection for new `agy`/SSH sessions, and system prompt integration for `/v1` OpenAI-compatible models.

## [1.0.31] - 2026-11-25

### Added
- **Inline Image Attachment Previews & Sent Chat Images:** Added `AttachmentPreviewStrip`, `AttachmentImageThumbnail`, and full-screen zoom preview (`showAttachmentImagePreviewDialog`) above the chat text input, multi-image gallery picking (`pickMultiImage`), empty-text image sending, and inline image rendering inside sent user chat bubbles (`MessageBubble`).

### Docs
- **Complete Feature List & Mobile Screenshot:** Expanded `README.md` with all implemented capabilities through `v1.0.31` and added a mobile screenshot (`docs/screenshots/mobile-chat.jpg`) alongside Samsung DeX.

## [1.0.30] - 2026-11-25

### Added
- **Multi-Account Vault & Multi-File Credential Import:** Added `MultiAccountVault` (`runtime/accounts/` with owner-only `0600`/`0700` permissions) and updated `GoogleLoginSheet` & `SessionsDrawer` so users can import one or multiple `.agycreds.json` backups, automatically preserve any already signed-in account, switch accounts in one tap without re-running Google OAuth, export individual saved accounts, or remove accounts cleanly.

### Improved
- **Automatic Local Runtime Startup:** Automatically starts `AgyService` when opening or resuming the app whenever the local `agy` runtime is installed and stopped (while respecting explicit manual stops), removing the `"Local runtime is stopped"` startup warning.

## [1.0.29] - 2026-11-25

### Added
- **Encrypted Credential Transfer (Export & Import):** Added `CredentialTransferHelper` (`AES-256-GCM` + `PBKDF2WithHmacSHA256`, 120,000 iterations) in Kotlin alongside `exportCredentials` / `importCredentials` bridges and UI controls inside `GoogleLoginSheet` (`Transfer Credentials`). Signed-in users can export all `.gemini` OAuth tokens (`antigravity-oauth-token`, `acp-auth-state.json`, `settings.json`, `jetski_state.pbtxt`, `antigravity-go-auth.json`), optional Gemini API keys, and account metadata into a passphrase-protected `.agycreds.json` file (Save to Downloads, Share, or Copy), and import it on any other Android phone via File Picker or paste to sign in immediately without repeating Google OAuth.

## [1.0.28] - 2026-11-25

### Improved
- **Compact & Organized Left Sidebar:** Redesigned `SessionsDrawer` (`home_shell.dart` & `sessions_drawer.dart`) so chat titles receive nearly full sidebar width (`_CompactSessionRow` with `14px` status icon, `28px` menu button, and metadata/triage badges moved cleanly to line 2), consolidated Project & Execution Host dropdowns into slim side-by-side `_CompactPickerPill` controls, streamlined bottom navigation menus (`Automations`, `Customizations`, `Usage Limits`, `Settings`) with a compact single-row account footer, and freed ~215px+ of vertical space so conversations are clearly visible on both phones and Samsung DeX.

## [1.0.27] - 2026-11-24

### Improved
- **Automatic Bottom-Follow Scrolling:** Removed the redundant bottom-right `Follow` / `Following` pill in `ChatScreen`. Being at the bottom of a conversation now auto-follows incoming messages by default; scrolling upward pauses auto-follow and shows only the **Jump to latest** arrow button (`Icons.arrow_downward_rounded`), and scrolling back to the bottom (or tapping the arrow) seamlessly resumes auto-follow.

### Fixed
- **Suppress Misleading Startup Sign-In Prompt When Logged In:** Cached signed-in auth state cleanly via `SharedPreferences` (`agy_auth_profile_json`) and deferred `ChatOnboardingBanner` until initial auth/runtime hydration completes (`auth.initialized` / `runtime.initialized`) so signed-in users no longer see a false `"Google Sign-In"` prompt on launch.

## [1.0.26] - 2026-11-24

### Added
- **Native Crash Safety & URL SSRF Guard:** Added `CrashRecorder` to capture, redact (`LogRedactor`), and expose recent uncaught JVM crashes inside Diagnostics, plus `UrlSafetyGuard` in `DeviceGatewayHelper.openUrl` to block non-HTTP schemes and cloud/link-local metadata endpoints (`169.254.*`, `metadata.google.internal`, `100.100.100.200`).
- **Context Ring, Turn Stopwatch & Session Triage:** Added a circular context-usage ring (`% ctx`) and **Inference Speed Tier (`Regular / Fast / Ultrafast`)** selector in the composer, upgraded the bottom streaming bar with a live `mm:ss` stopwatch + session stats (`rd · tools · tok · % hit`), added cache-hit % pills in `MessageMetricsFooter`, and added running/subagent/archived triage badges in `SessionsDrawer`.
- **Archive & Navigation Upgrade:** Added `archived` session filtering (`Archived (N)` chip + `Archive` / `Restore` actions), docked **Previous / Next User Turn (`↑` / `↓`)** navigation buttons, **Runtime Reconnect Banner**, and **Select & Copy Messages** multi-select export sheet in `ChatScreen`.
- **Code Save, Segmented Quota Gauges, Localization & What's New:** Added **Save** to workspace/Downloads on markdown code blocks (`_AgyCodeBlock`), replaced plain linear usage bars with 10-segment `_SegmentedQuotaBar` gauges, wired live in-app locale switching (`English`, `Bahasa Indonesia`, `中文`, `Español`), and added an in-app **What's New** dialog in Settings.

## [1.0.25] - 2026-11-24

### Added
- **Android OS Integrations (from DSH Go):** Added the **New Chat Quick Settings Tile** (`NewChatTileService`), Android Launcher **App Shortcuts** (`New Chat`, `Terminal`, `Phone Control`, `Usage Limits`), Android 12+ **Follow Wallpaper Dynamic Color**, and `agy/performance` **120Hz+ Display Refresh Rate** control (`Auto` / `Max` / `System`) with **Reduce Motion** & **Reduce Blur** switches.
- **Sessions Folders, Pinning, Full-Text Search, Replay & Export:** Added pinning and folder tags on `AgySessionSummary` and `SessionsDrawer`, cross-session transcript search (`SessionSearchPage`), interactive step-by-step **Conversation Replay**, Markdown/JSON export, styled **Reply Share Cards** (with PNG download), and **Quote in Reply** directly from message bubbles.
- **Phone Control Self-Check, Action Log & Per-App Rules:** Persisted phone control action logs and custom per-package `SafetyGate` rules (`allow` / `confirm` / `block`) alongside a 6-point **Phone Control Self-Check** card.
- **Background Alerts, Battery Keep-Alive Guide, Redacted Diagnostics & Searchable Settings:** Added background notifications for finished replies and tool approvals, an **OEM Background Keep-Alive Guide** (`BackgroundGuidePage`), redacted Markdown **Diagnostics Bundle** export (`DiagnosticsPage`), and live settings search.

## [1.0.24] - 2026-11-24

### Fixed
- **Chronological milestone cards:** Rendered `MilestoneStackCard` and markdown response segments in exact chronological order via `ChatMilestoneKind.text`, keeping follow-up milestones (including completed background task steps) positioned naturally below the preceding chat result text instead of pinned above it.
- **Pinned bottom streaming indicator:** Moved the live `[Antigravity (spinner) X tok/s]` indicator to the very bottom of the chat viewport right above the composer so active streaming speed and status stay visible without scrolling back up.
- **False 3-minute idle warning with active background tasks:** Deferred `stallWatchdog` and cleared stale idle warnings whenever running tools, active subagents, native `terminal` background processes, or CI watches are still running.

## [1.0.23] - 2026-11-24

### Added
- **Expanded Device Gateway MCP & Hardware Controls:** Added 8 new loopback MCP tools alongside screen inspection (`phone_device_info`, `phone_notify`, `phone_clipboard`, `phone_torch`, `phone_vibrate`, `phone_toast`, `phone_open_url`, and SafetyGuard-checked `phone_shizuku_exec` via `rish`), plus `TorchReceiver`, `DeviceGatewayHelper`, and quick-test controls inside **Phone Control & SafetyGate**.
- **Daemon-style Automation Triggers:** Added standard 5-field **cron expressions**, **File Watch**, **GitHub PR/Issue Watch**, **Battery Below %** triggers, and notification alerts on completion in **Automations**.
- **Runtime Shell Wrappers & Log Export:** Provisioned `torch`, `agy-notify`, `agy-fix-paths`, `xdg-open`, `open`, and `cs` helpers into `runtime/bin`, exported `TERM=xterm-256color`, `$PREFIX`, and `ANDROID_DATA=/data`, and added **Copy Logs** & **Save Logs** in **On-Device Antigravity Runtime**.
- **Workspace Layout Override & Haptic Feedback:** Added an instant **Auto / Desktop / Mobile** workspace layout toggle and reply-completion haptic feedback toggle in **Settings -> Appearance**.

## [1.0.22] - 2026-11-24

### Updated
- **Merged Gemini Models quota & catalog:** Updated `UsagePage`, `UsageOutputParser`, `UsageLedger`, and `AgyModelCatalog` for Antigravity's unified **Gemini Models** quota pool (`Neon`, `Carbon`, `Argon`, `Hydrogen`, `Orchestrator`, `3.8 Flash`) alongside **Claude and GPT models** (`Claude Opus 5.5`, `Sonnet 5.5`, `GPT-OSS 120B`), preserved clean tab-separated model display names, and surfaced the `Upgrade` link on the credits card.

### Fixed
- **Meaningful step summaries in chat milestones:** Cleaned noisy `file ../../../../../../...` paths in `MilestoneStackCard` & `FoldedToolsBar` via `ChatTurnHelpers.formatDisplayPath` so file reads, searches, and edits display concise repo-relative filenames with optional line ranges and accurate step summary headers (`Read N files`, `Completed X steps · ...`).
- **Composer vertical alignment:** Shrunk action `IconButton` tap targets to match the 36×36 Attach button and centered the single-line `TextField` vertically in `ChatComposerBar`.

## [1.0.21] - 2026-11-24

### Fixed
- **Follow button stability:** Prevented the chat **Follow / Following** toggle from unexpectedly disabling when scrolling horizontal code/diff views inside messages, when content layout shrinks, or when a new chat transitions to its created session ID. Follow now pauses only when intentionally scrolling up on the main vertical message list away from the bottom.
- **Accurate update version check:** Replaced the stale hardcoded `'1.0.14'` app version check with dynamic installed-version detection (`PackageManager` + bundled `assets/version.json`) and remote `version.json` comparison so up-to-date installs no longer show false pending updates.

### Added
- **`version.json` & in-app release notes:** Added synchronized `version.json` metadata (bundled + release asset), structured `CHANGELOG.md`, and automated GitHub Release notes rendered directly inside the in-app **UpdateSheet** (`Current vs Latest`).
- **Faster release builds:** Added `shell-tools` workflow artifact reuse (`retention-days: 90`), parallelized `x86_64` / `arm64-v8a` native builds on cold runs, and enabled Gradle parallel & build cache in `gradle.properties`.

## [1.0.20] - 2026-11-24

### Added
- **Live subagent UI feedback:** Added `SubagentsActivityBanner` above the chat composer with live elapsed timer, active/spawning status chips, Stop/Dismiss controls, background task tracking (`N bg`), inline `_SpawnedSubagentsStrip` badges on messages, and subagent verbs/targets in `MilestoneStackCard`.

## [1.0.19] - 2026-11-24

### Fixed
- **Android 13 and older compatibility (`SIGSYS` 159):** Wrapped `faccessat` in bundled static `busybox`, `bash`, and `pty_host` via `-Wl,--wrap=faccessat` (`libseccomp_compat.a`) so musl `SYS_faccessat2` never triggers seccomp kills on devices like Samsung S20 5G, plus improved shell health probes and stale ACP worker invalidation.

## [1.0.18] - 2026-11-24

### Added
- Compact **Copy** button below completed assistant responses.

### Fixed
- Accurate JSON `/usage` quota parsing (`left` vs `used`), glog noise filtering, and `PermissionsNotifier` disposal guards.

## [1.0.17] - 2026-11-23

### Added
- Support for custom OpenAI-compatible `/v1` models, custom provider persistence serialization fixes, and reliability hardening.

## [1.0.16] - 2026-11-23

### Added
- Phone MCP server, interactive PTY terminal, SSH ACP & host key reset, persistent file store, concurrent sessions, native automations, and queued prompt safeguards.

## [1.0.15] - 2026-11-23

### Fixed
- BusyBox seccomp `SIGSYS` fixes, 1M context budget counter, security hardening, and UI/UX parity updates.
