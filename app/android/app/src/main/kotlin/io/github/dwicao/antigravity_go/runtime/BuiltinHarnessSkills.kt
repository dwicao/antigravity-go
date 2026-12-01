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
