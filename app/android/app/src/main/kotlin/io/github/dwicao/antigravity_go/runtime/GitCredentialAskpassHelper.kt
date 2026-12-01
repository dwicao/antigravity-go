package io.github.dwicao.antigravity_go.runtime

import java.io.File

/**
 * Provides shell-free HTTPS Git authentication (`GIT_ASKPASS`) for Termux-compiled `git`
 * binaries on Android, avoiding hardcoded `/data/data/com.termux/files/usr/bin/sh -c` calls
 * when invoking `credential.helper` commands that fail with `Permission denied` inside
 * unprivileged app processes.
 */
object GitCredentialAskpassHelper {
    private val CREDENTIAL_BYPASS_KEYS = listOf(
        "credential.helper",
        "credential.https://github.com.helper",
        "credential.https://gist.github.com.helper",
        "credential.https://gitlab.com.helper",
    )

    fun buildAskpassScript(binDirPath: String): String {
        val cleanBin = binDirPath.trimEnd('/')
        return """#!/system/bin/sh
prompt="${'$'}{1:-}"
case "${'$'}prompt" in
  *Username*|*username*)
    case "${'$'}prompt" in
      *gitlab*)
        if [ -n "${'$'}{GITLAB_TOKEN:-}" ] || [ -x "$cleanBin/glab" ]; then
          echo "oauth2"
          exit 0
        fi
        ;;
    esac
    if [ -n "${'$'}{GH_TOKEN:-}${'$'}{GITHUB_TOKEN:-}" ] || [ -x "$cleanBin/gh" ]; then
      echo "x-access-token"
      exit 0
    fi
    exit 1
    ;;
  *Password*|*password*)
    case "${'$'}prompt" in
      *gitlab*)
        if [ -n "${'$'}{GITLAB_TOKEN:-}" ]; then
          printf '%s\n' "${'$'}GITLAB_TOKEN"
          exit 0
        elif [ -x "$cleanBin/glab" ]; then
          exec "$cleanBin/glab" auth token
        fi
        ;;
    esac
    if [ -n "${'$'}{GH_TOKEN:-}" ]; then
      printf '%s\n' "${'$'}GH_TOKEN"
      exit 0
    elif [ -n "${'$'}{GITHUB_TOKEN:-}" ]; then
      printf '%s\n' "${'$'}GITHUB_TOKEN"
      exit 0
    elif [ -x "$cleanBin/gh" ]; then
      exec "$cleanBin/gh" auth token
    fi
    exit 1
    ;;
  *)
    exit 1
    ;;
esac
"""
    }

    fun buildTermuxGitWrapper(
        optGitUsrDirPath: String,
        askpassPath: String,
        binDirPath: String,
    ): String {
        val cleanUsr = optGitUsrDirPath.trimEnd('/')
        val cleanBin = binDirPath.trimEnd('/')
        return """#!/system/bin/sh
USR="$cleanUsr"
export LD_LIBRARY_PATH="${'$'}USR/lib${'$'}{LD_LIBRARY_PATH:+:${'$'}LD_LIBRARY_PATH}"
export GIT_EXEC_PATH="${'$'}{GIT_EXEC_PATH:-${'$'}USR/libexec/git-core}"
export GIT_TEMPLATE_DIR="${'$'}{GIT_TEMPLATE_DIR:-${'$'}USR/share/git-core/templates}"
export GIT_SSL_CAINFO="${'$'}{GIT_SSL_CAINFO:-${'$'}USR/etc/tls/cert.pem}"
export GIT_CONFIG_NOSYSTEM="${'$'}{GIT_CONFIG_NOSYSTEM:-1}"
export GIT_ATTR_NOSYSTEM="${'$'}{GIT_ATTR_NOSYSTEM:-1}"
if [ -x "$askpassPath" ] && { [ -x "$cleanBin/gh" ] || [ -x "$cleanBin/glab" ] || [ -n "${'$'}{GH_TOKEN:-}${'$'}{GITHUB_TOKEN:-}${'$'}{GITLAB_TOKEN:-}" ]; }; then
  export GIT_ASKPASS="${'$'}{GIT_ASKPASS:-$askpassPath}"
  export GIT_TERMINAL_PROMPT="${'$'}{GIT_TERMINAL_PROMPT:-0}"
  if [ -z "${'$'}{_AGY_GIT_CRED_BYPASS:-}" ]; then
    export _AGY_GIT_CRED_BYPASS=1
    _cnt="${'$'}{GIT_CONFIG_COUNT:-0}"
    case "${'$'}_cnt" in ''|*[!0-9]*) _cnt=0 ;; esac
    export GIT_CONFIG_KEY_${'$'}((_cnt))="credential.helper"
    export GIT_CONFIG_VALUE_${'$'}((_cnt))=""
    export GIT_CONFIG_KEY_${'$'}((_cnt+1))="credential.https://github.com.helper"
    export GIT_CONFIG_VALUE_${'$'}((_cnt+1))=""
    export GIT_CONFIG_KEY_${'$'}((_cnt+2))="credential.https://gist.github.com.helper"
    export GIT_CONFIG_VALUE_${'$'}((_cnt+2))=""
    export GIT_CONFIG_KEY_${'$'}((_cnt+3))="credential.https://gitlab.com.helper"
    export GIT_CONFIG_VALUE_${'$'}((_cnt+3))=""
    export GIT_CONFIG_COUNT=${'$'}((_cnt+4))
  fi
fi
exec "${'$'}USR/bin/git" "${'$'}@"
"""
    }

    /**
     * Injects `GIT_ASKPASS` and `GIT_CONFIG_COUNT` credential-helper overrides into [env]
     * idempotently when `git-askpass-gh` and `gh`/`glab` (or token env vars) are present.
     */
    fun applyGitAskpassEnv(
        env: MutableMap<String, String>,
        binDir: File,
    ) {
        val askpassFile = File(binDir, "git-askpass-gh")
        if (!askpassFile.canExecute()) return
        val hasCliOrToken = File(binDir, "gh").canExecute() ||
            File(binDir, "glab").canExecute() ||
            !env["GH_TOKEN"].isNullOrBlank() ||
            !env["GITHUB_TOKEN"].isNullOrBlank() ||
            !env["GITLAB_TOKEN"].isNullOrBlank()
        if (!hasCliOrToken) return

        val existingAskpass = env["GIT_ASKPASS"]
        if (existingAskpass != null && existingAskpass != askpassFile.absolutePath) {
            return
        }
        env["GIT_ASKPASS"] = askpassFile.absolutePath

        if (env["_AGY_GIT_CRED_BYPASS"] == "1") return
        val existingCount = env["GIT_CONFIG_COUNT"]?.trim()?.toIntOrNull()?.coerceAtLeast(0) ?: 0
        val alreadyKeys = (0 until existingCount)
            .mapNotNull { idx -> env["GIT_CONFIG_KEY_$idx"]?.lowercase() }
            .toSet()

        var idx = existingCount
        for (key in CREDENTIAL_BYPASS_KEYS) {
            if (alreadyKeys.contains(key)) continue
            env["GIT_CONFIG_KEY_$idx"] = key
            env["GIT_CONFIG_VALUE_$idx"] = ""
            idx++
        }
        env["GIT_CONFIG_COUNT"] = idx.toString()
        env["_AGY_GIT_CRED_BYPASS"] = "1"
    }
}
