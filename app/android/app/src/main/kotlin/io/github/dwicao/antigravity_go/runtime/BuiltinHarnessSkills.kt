package io.github.dwicao.antigravity_go.runtime

import java.io.File

/**
 * Bundles curated, cross-harness engineering skills (adopted from Claude Code,
 * Codex CLI, OpenCode, and Antigravity best practices) into
 * `$HOME/.gemini/antigravity-cli/harness-skills/<name>/SKILL.md` so every backend
 * (native `agy`, External `/v1`, Dextop Gemini Web, SSH) can auto-discover them
 * and invoke them via `/<name>`.
 */
object BuiltinHarnessSkills {
    private const val MANAGED_MARKER = "<!-- antigravity-go:managed"

    data class SkillSpec(
        val slug: String,
        val content: String,
    )

    val specs: List<SkillSpec> = listOf(
        SkillSpec(
            slug = "verify",
            content = """---
name: verify
description: >-
  Evidence-before-assertions verification gate. Use before claiming any code change,
  bugfix, refactor, or build task is fixed or complete, or when invoked with /verify.
allowed-tools: Bash Read Grep
---
$MANAGED_MARKER — Remove this marker line to customize without auto-updates -->

# Verification Before Completion

Target check or scope: ${'$'}ARGUMENTS

## Mandatory Verification Gate
Never claim tests pass, lint is clean, or a bug is fixed from memory or stale output.

1. **Identify exact checks** relevant to the change:
   - Dart package: `dart analyze && dart test`
   - Flutter app: `flutter analyze --no-pub && flutter test --no-pub`
   - Android/Kotlin: `./gradlew testArm64DebugUnitTest`
   - Version sync (if repo uses it): `python3 tooling/sync_version.py --check`
   - On Android without local SDKs: verify via `gh run list` / `gh run watch --exit-status` after push.
2. **Run fresh checks AFTER the final edit** — do not rely on a run performed before your last edit.
3. **Read the complete output & exit code**: report exact passed/failed/skipped counts and cite only observed file paths and symbol names.
4. **If any check fails or cannot run locally**, report the blocker clearly and stop instead of guessing pass status.
""",
        ),
        SkillSpec(
            slug = "review",
            content = """---
name: review
description: >-
  Diff-first code review for bugs, regressions, security issues, edge cases, and
  missing tests. Use when reviewing git diffs, PRs, or recent edits, or via /review.
allowed-tools: Bash Read Grep
---
$MANAGED_MARKER — Remove this marker line to customize without auto-updates -->

# Code Review Workflow

Focus target: ${'$'}ARGUMENTS

## Checklist
1. **Inspect scope first:** run `git status -sb`, `git diff`, and `git diff --staged` (or `gh pr diff` if a PR number is specified). Read the full context around modified functions.
2. **Correctness & Edge Cases:** verify boundary conditions, null/empty inputs, error propagation, async cancellation/lifecycle safety (`mounted`, locks, streams), and off-by-one risks.
3. **Security & Privacy:** check path traversal/canonicalization, shell quoting/injection, loopback host/origin checks, CSRF, and secret redaction.
4. **Code Quality:** flag duplicated logic that should share a helper, dead code, or silent catch blocks hiding failures.
5. **Tests:** confirm behavior changes have deterministic regression tests covering edge cases.

## Output Format
Rank findings concisely by severity (**P0 Critical**, **P1 High**, **P2 Medium/Minor**) with exact `file:line` references and concrete fixes. If clean, state explicitly what was verified and any untested assumptions.
""",
        ),
        SkillSpec(
            slug = "debug",
            content = """---
name: debug
description: >-
  Systematic root-cause debugging protocol. Use when diagnosing test failures,
  crashes, CI build errors, or unexpected behavior instead of trial-and-error edits,
  or via /debug.
allowed-tools: Bash Read Grep Edit
---
$MANAGED_MARKER — Remove this marker line to customize without auto-updates -->

# Systematic Root-Cause Debugging

Issue or log to investigate: ${'$'}ARGUMENTS

## Protocol
1. **Reproduce & capture exact failure output first:**
   - Local test/build command or CI log (`gh run view <run-id> --log-failed`).
2. **Trace dataflow backwards** from the failure point to the root cause rather than patching symptoms.
3. **Form 1–3 explicit hypotheses** and confirm/eliminate each by reading exact code/logs before editing.
4. **Write a minimal failing regression test** reproducing the root bug when practical.
5. **Apply a single targeted fix** — never stack speculative changes blindly.
6. **Re-run verification after the final edit** to confirm the failure clears cleanly without regressions.
""",
        ),
        SkillSpec(
            slug = "commit-push",
            content = """---
name: commit-push
description: >-
  Safe non-interactive Git staging, Conventional Commit creation, and GitHub push on
  Android. Uses GIT_ASKPASS (bin/git-askpass-gh) to bypass Termux shell blocks on
  credential helpers. Use when committing/pushing changes or via /commit-push.
allowed-tools: Bash Read
---
$MANAGED_MARKER — Remove this marker line to customize without auto-updates -->

# Safe Git Commit & Push (Android Harness)

Commit / branch instructions: ${'$'}ARGUMENTS

## Steps
1. **Inspect working tree before staging:**
   - Run `git status -sb` and `git diff --stat`.
   - Ensure no secrets (`.env`, tokens, keystores, credential JSONs) or stray temp files are staged.
2. **Stage & Commit non-interactively:**
   - Never use interactive flags (`git add -i`, `git rebase -i`).
   - Write a concise Conventional Commit message (`feat:`, `fix:`, `refactor:`, `test:`, `docs:`) explaining *why*.
3. **Push safely on Android:**
   - Antigravity Go preconfigures `GIT_ASKPASS` (`git-askpass-gh`) and `GIT_CONFIG_COUNT` credential overrides in the process environment to bypass Termux `git`'s hardcoded `/data/data/com.termux/files/usr/bin/sh` (`Permission denied`) bug — standard `git push origin <branch>` works directly.
   - If running from an external shell where env was cleared, push via:
     `B64=${'$'}(python3 -c "import base64,subprocess; t=subprocess.check_output(['gh','auth','token']).decode().strip(); print(base64.b64encode(('x-access-token:'+t).encode()).decode())")`
     `GIT_TERMINAL_PROMPT=0 git -c credential.helper= -c "http.https://github.com/.extraheader=Authorization: Basic ${'$'}B64" push origin <branch>`
4. **Report** the commit SHA, target branch/tag, and remote push status.
""",
        ),
        SkillSpec(
            slug = "release-ci",
            content = """---
name: release-ci
description: >-
  Monitor GitHub Actions CI, build/verify AOSP-signed release APKs, and confirm GitHub
  Release assets. Use when bumping versions, pushing tags, supervising CI runs, or
  via /release-ci.
allowed-tools: Bash Read Edit
---
$MANAGED_MARKER — Remove this marker line to customize without auto-updates -->

# CI & Signed APK Release Workflow

Release target / notes: ${'$'}ARGUMENTS

## Workflow
1. **Pre-flight & Version Sync:**
   - Update `app/pubspec.yaml` and `CHANGELOG.md` when preparing a new release.
   - Sync version manifests and verify: `python3 tooling/sync_version.py && python3 tooling/sync_version.py --check`.
2. **Commit, Tag & Push:**
   - Commit cleanly, create an annotated tag (`git tag -a vX.Y.Z -m "vX.Y.Z"`), and push both branch and tag (`git push origin main vX.Y.Z`).
3. **Watch CI & Release Workflows to completion:**
   - List runs: `gh run list --limit 6 --json databaseId,workflowName,status,conclusion,headBranch`
   - Watch both CI and Release APK (AOSP release key): `gh run watch <id> --exit-status`
   - If any job fails, inspect `gh run view --job <job-id> --log-failed`, fix cleanly, re-tag if needed, and re-verify.
4. **Verify Uploaded Release Assets:**
   - Run `gh release view <tag> --json tagName,url,assets` and confirm signed APK, `SHA256SUMS`, `update.json`, and `version.json` are uploaded before reporting success.
""",
        ),
        SkillSpec(
            slug = "concat-video-editing",
            content = """---
name: concat-video-editing
description: >-
  Edit video with the Concat editor through its MCP tools (concat__* on
  OpenAI-compat turns, concat_* on the ACP agent): cuts, titles, captions,
  animations, keyframes, effects, transitions, auto-captions, voice and
  export. Use for any video-editing request, or via /concat-video-editing.
allowed-tools: concat Bash Read Write
---
$MANAGED_MARKER — Remove this marker line to customize without auto-updates -->

# Concat Video Editing

Target: ${'$'}ARGUMENTS

Concat is a full video editor driven over MCP. On OpenAI-compat turns its
tools are named `concat__<tool>`; on the ACP (agy) agent they are the same
tools without the prefix (`concat_version`, `clip_motion`, ...). Examples
below use the `concat__` spelling - drop the prefix on ACP.

## Session shape
1. `concat__concat_version` first when unsure what is available. Its
   `mcp.mode` says "headless" (engine in the bridge process) or "window".
2. A project is a folder: `project_create` (location + name + optional
   video {width,height,rateNum,rateDen}) or `project_open`; pass the
   folder as `path` to every other tool. `project_list` shows recents.
   Default location: `/storage/emulated/0/Concat` - shared storage the
   Concat APK can reach - so the project can be opened in the Concat app
   afterwards (its Projects screen Import button copies it in). Never
   create projects inside the agent's app-private home: the APK cannot
   read another app's private folders. Stage every media file INSIDE
   the project folder (e.g. `<project>/media/`) before importing it:
   Concat references media by absolute path, the APK cannot read other
   apps' shared-storage files, and its Import rewrites paths only to
   files copied inside the project - external media opens as missing
   (titles still show, pictures and sound do not).
3. `media_probe` a source file, `media_import` it (its id is the reply's
   `createdId`), then `timeline_read` for lane ids.
4. Edits are in memory until `project_save`. Every edit is one undoable
   step (`edit_undo`/`edit_redo`); `edit_apply` with a batch command
   makes several edits atomic, and reaches commands with no dedicated
   tool (addFont, consolidateClips, fillSlot).

## Cutting
- `clip_add` (mediaId, trackId, start), `clips_add_sequence` for several
  end to end, `clip_trim` (edge + delta seconds, ripple), `clips_split`
  (clipIds + time), `clips_move`, `clips_move_to_new_lane`, `clips_remove`
  (ripple to close gaps), `clips_duplicate`, `clips_merge`,
  `clips_freeze`, `clips_replace` (point a clip at
  another file), `clip_detach_audio`/`clip_reattach_audio`,
  `clip_speed` and `clip_speed_curve` (drawn speed ramps),
  `clip_transform` (scale/offset/rotation/stretch), `clip_frame`
  (fit/fill), track/timeline tools (`track_add`, `track_remove`,
  `track_set_flag`, `timeline_add/select/rename/move/remove`,
  `timeline_background`, `timeline_linkage`).

## Titles, shapes, captions
- `title_add` (style fields differ-from-default only), `title_style_words`
  (per-word colour/weight/size by character range), `shape_add` +
  `shapes_list` for the Stickers cards.
- Hand captions: `captions_add` (start/end/text list). From speech:
  `models_list` -> `models_download` if needed -> `captions_transcribe`
  (clipId + model) -> `job_wait` -> `captions_place` (segments from the
  job; optionally a `captions_styles` id). From a file: `captions_import`
  (.srt). Revise with `captions_list` + `captions_edit`.
- Read text aloud: `speech_speak` (text + model + voice from
  `models_list`) -> `job_wait` -> the finished file's path is the job
  status's `output`; `media_import` it and `clip_add` it.

## Animation (the part most agents miss)
- `animations_list` names every entrance/exit move (fade, slide-*, zoom-in,
  zoom-out, pop, drop, rise, spin, flip, swing, squash) and every loop
  (pulse, heartbeat, float, wiggle, sway, jitter, spin, flicker, breathe),
  plus caption word motions.
- `clip_motion` sets a clip's `in`/`out`/`loop` ({kind, seconds} /
  {kind, seconds, amount}); works on video, stills, titles and shapes.
  `timeline_read` shows it back as the clip's `motion`.
- `keyframe_set` animates scale, offsetX/Y, rotation, stretchX/Y, opacity,
  volume at a fraction `at` 0-1 with an optional cubic-bezier `ease`;
  `effect_key_set` animates effect parameters, `mask_key_set` mask
  numbers. Clear with `keyframe_clear(_all)`, `effect_key_clear(s)`,
  `mask_key_clear(_all)`.

## Effects, filters, transitions, looks
- `effects_list` is the catalogue: 150+ packages (effects, filters,
  audio treatments, transitions, generators) each with parameter keys,
  ranges and defaults. Never guess a parameter - read it here first.
- On one clip: `clip_update` with patch `videoEffects`/`filters`
  ([{id, params}] whole chain), `transitionIn` ({id, duration} on the
  cut into the clip), `blend`, `crop`, flips, `volume`, `fadeIn/Out`,
  `opacity`, `muted`. Over a span: `effect_layer_add` (a layer treating
  everything beneath; `sound: true` for an audio layer). A transition
  as its own clip: `transition_add`.
- Picture tools: `clip_masks` + `mask_key_set` (shapes linear/mirror/
  circle/rectangle/heart/star, add/subtract/intersect/none, feather,
  invert), `clip_cutout` background removal (+ `cutout_stroke_add`),
  `clip_stabilize`, `clip_enhance` (AI restore), `clip_voice` (voice
  isolation), `timeline_background` (none/blur/color/image).

## Verify, save, export
1. `preview_frame` at the interesting times and LOOK at the picture
   (titles, motion mid-flight, effect strength) before exporting.
   With `output` it writes a PNG instead of returning one.
2. `project_save` (edits are memory-only until then).
3. `export_start` (output .mp4; codec h264/hevc/av1, crf, preset,
   width/height, tenBit, hdr) then `export_wait` (or `job_wait` /
   `job_status` for any job kind). Report the output path, duration
   and frame size from the finished status - never claim success
   without `state: done`.

## Units and traps
- Times are seconds on the timeline; keyframe `at` is a fraction of
  the clip (0-1); sizes/offsets are fractions of the frame; title
  `fontSize` is a share of frame height; caption `offsetY` 0.35 sits
  near the bottom.
- A refused edit changes nothing and answers with the window's own
  sentence - read it and correct the call, do not retry blindly.
- Writes are confined to the bridge's roots (device shared storage
  and the agent home by default); a refused path is a roots problem,
  see docs/CONCAT.md in the antigravity-go repo.
""",
        ),
    )

    @Volatile
    private var syncedHomePath: String? = null

    fun syncBuiltins(
        homeDir: File,
        atomicWriteText: (File, String) -> Unit,
        force: Boolean = false,
    ) {
        val homePath = homeDir.absolutePath
        if (!force && syncedHomePath == homePath) {
            val allExist = specs.all {
                File(homeDir, ".gemini/antigravity-cli/harness-skills/${it.slug}/SKILL.md").isFile
            }
            if (allExist) return
        }
        val root = File(homeDir, ".gemini/antigravity-cli/harness-skills")
        for (spec in specs) {
            val file = File(root, "${spec.slug}/SKILL.md")
            try {
                if (file.exists()) {
                    val existing = file.readText()
                    if (!existing.contains(MANAGED_MARKER) || existing == spec.content) {
                        continue
                    }
                }
                file.parentFile?.mkdirs()
                atomicWriteText(file, spec.content)
            } catch (_: Throwable) {}
        }
        syncedHomePath = homePath
    }
}
