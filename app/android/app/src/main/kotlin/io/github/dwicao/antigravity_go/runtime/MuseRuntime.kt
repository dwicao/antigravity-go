package io.github.dwicao.antigravity_go.runtime

import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.nio.file.Files
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import org.json.JSONObject

/**
 * Native Muse Code (`muse`) subscription backend.
 *
 * Mirrors the `agy` runtime shape but speaks the Muse CLI contract
 * (https://dev.meta.ai/docs/muse-code):
 * - auth: `muse login` (browser OAuth, subscription) / `muse logout` /
 *   `META_API_KEY` or `muse auth set` key (pay-as-you-go)
 * - agent turns: `muse exec --json [--session-id <uuid>] [--model ...]
 *   [--reasoning-effort ...] [--disable-approval | --read-only flags...] <prompt>`
 *   with JSONL event envelopes on stdout
 * - quotas: `muse usage`
 *
 * Credentials live in the same app-private HOME as `agy`
 * (`XDG_CONFIG_HOME=$HOME/.config/muse/auth.json`), so the Android
 * credential model (vault export/import, multi-account) can be reused later.
 */
object MuseRuntime {
    const val BINARY_NAME = "muse"
    private const val MIN_BINARY_SIZE = 256L

    private val executor = BoundedExecutors.newIoPool("muse-runtime")
    private val emailRegex = Regex("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
    private val VERSION_REGEX = Regex("(\\d+\\.\\d+\\.\\d+)")
    private val PCT_REGEX = Regex("(\\d+(?:\\.\\d+)?)\\s*%")

    @Volatile
    private var cachedVersionKey: String? = null

    @Volatile
    private var cachedVersion: String? = null

    data class MuseStatus(
        val installed: Boolean,
        val binaryPath: String?,
        val version: String?,
        val workspaceRoot: String?,
    )

    fun binaryFile(binDir: File): File = File(binDir, BINARY_NAME)

    fun isInstalled(binDir: File): Boolean {
        val bin = binaryFile(binDir)
        return bin.exists() && bin.canExecute() && bin.length() > MIN_BINARY_SIZE
    }

    /**
     * `muse --version` (short timeout, never throws). Cached by binary
     * path+size+mtime: status polls previously spawned the binary on
     * every call, and read the stream before `waitFor` so a silent
     * hang blocked indefinitely — now via the capped async reader.
     */
    fun version(binary: File, homeDir: File, env: Map<String, String>): String? {
        if (!binary.canExecute()) return null
        val key = "${binary.absolutePath}:${binary.length()}:${binary.lastModified()}"
        cachedVersionKey?.let { if (it == key) return cachedVersion }
        val result = runCatching {
            val (_, out) = runCaptured(
                args = listOf(binary.absolutePath, "--version"),
                cwd = homeDir,
                env = env,
                timeoutSeconds = 10,
            )
            VERSION_REGEX.find(out)?.groupValues?.getOrNull(1)
                ?: out.trim().takeIf { it.isNotEmpty() }
        }.getOrNull()
        cachedVersionKey = key
        cachedVersion = result
        return result
    }

    /**
     * Checks Muse subscription auth state without leaking secrets.
     *
     * Detection order mirrors `muse` env precedence:
     * 1. `META_API_KEY` in env (pay-as-you-go) → method `meta-api-key`
     * 2. `$HOME/.config/muse/auth.json` browser session → method `muse-subscription`
     */
    fun checkAuthStatus(
        homeDir: File,
        env: Map<String, String>,
        metaApiKey: String? = null,
    ): Map<String, Any?> {
        val envKey = env["META_API_KEY"]?.trim().orEmpty()
        val storedKey = metaApiKey?.trim().orEmpty()
        if (envKey.isNotEmpty() || storedKey.isNotEmpty()) {
            return mapOf(
                "isAuthenticated" to true,
                "email" to null,
                "method" to "meta-api-key",
                "planTier" to "payg",
                "cliVersion" to null,
            )
        }
        val configHome = env["XDG_CONFIG_HOME"] ?: File(homeDir, ".config").absolutePath
        var foundEmail: String? = null
        var hasSession = false
        val candidates = listOf(
            File(configHome, "muse/auth.json"),
            File(homeDir, ".config/muse/auth.json"),
        )
        for (f in candidates.distinctBy { it.absolutePath }) {
            if (!f.exists() || f.length() <= 2 || f.length() > 512 * 1024) continue
            hasSession = true
            if (foundEmail == null) {
                runCatching {
                    val m = emailRegex.find(f.readText())
                    if (m != null && !m.value.endsWith(".example.com")) {
                        foundEmail = m.value
                    }
                }
            }
        }
        return mapOf(
            "isAuthenticated" to hasSession,
            "email" to foundEmail,
            "method" to "muse-subscription",
            "planTier" to if (hasSession) "everyday" else "unknown",
            "cliVersion" to null,
        )
    }

    /**
     * Verifies auth by running `muse usage` (subscription allowance probe).
     * Returns true when the CLI answers without auth errors.
     */
    fun verifyAuth(
        binary: File,
        workspaceDir: File,
        env: Map<String, String>,
        metaApiKey: String? = null,
    ): Map<String, Any?> {
        val current = checkAuthStatus(
            homeDir = File(env["HOME"] ?: workspaceDir.absolutePath).let {
                // HOME is runtime/home; env already built by controller.
                it
            },
            env = env,
            metaApiKey = metaApiKey,
        )
        if (!binary.canExecute()) return current
        val extra = mutableMapOf<String, String>()
        if (!metaApiKey.isNullOrBlank()) extra["META_API_KEY"] = metaApiKey
        val (code, out) = runCaptured(
            args = listOf(binary.absolutePath, "usage"),
            cwd = workspaceDir,
            env = env + extra,
            timeoutSeconds = 15,
        )
        val lower = out.lowercase()
        val authed = code == 0 &&
            !lower.contains("not signed in") &&
            !lower.contains("not authenticated") &&
            !lower.contains("log in") &&
            !lower.contains("unauthorized") &&
            !lower.contains("401")
        if (!authed) return current
        val email = emailRegex.find(out)?.value
            ?.takeIf { !it.endsWith(".example.com") }
            ?: current["email"] as? String
        return mapOf(
            "isAuthenticated" to true,
            "email" to email,
            "method" to (current["method"] ?: "muse-subscription"),
            "planTier" to (current["planTier"] ?: "everyday"),
            "cliVersion" to (current["cliVersion"]),
        )
    }

    fun probeUsage(
        binary: File,
        workspaceDir: File,
        env: Map<String, String>,
        metaApiKey: String? = null,
    ): String {
        if (!binary.canExecute()) return ""
        val extra = mutableMapOf<String, String>()
        if (!metaApiKey.isNullOrBlank()) extra["META_API_KEY"] = metaApiKey
        val (_, out) = runCaptured(
            args = listOf(binary.absolutePath, "usage"),
            cwd = workspaceDir,
            env = env + extra,
            timeoutSeconds = 15,
        )
        return out.trim()
    }

    fun buildExecCommand(
        binaryPath: String,
        prompt: String,
        sessionId: String? = null,
        model: String? = null,
        reasoningEffort: String? = null,
        approvalMode: String? = null,
        contributorMode: Boolean? = null,
        imagePaths: List<String> = emptyList(),
        workspacePath: String? = null,
        provider: String? = null,
        noForeignPersonalContext: Boolean = false,
        disableSandbox: Boolean = false,
    ): List<String> {
        val cmd = mutableListOf(binaryPath, "exec", "--json")
        // Echo provider: exercises the full local pipeline (agent definition
        // load, sandbox setup, session store) without Meta credentials.
        if (!provider.isNullOrBlank()) cmd.addAll(listOf("--provider", provider))
        if (!sessionId.isNullOrBlank()) cmd.addAll(listOf("--session-id", sessionId))
        // Explicit --workspace roots policy-gated tools at the physical path
        // instead of relying on the child process cwd (which may differ via
        // symlinks/sdcardfs on Android and trips the strict Agent Definition
        // source-root validation with `filesystem source failed: IoError`).
        if (!workspacePath.isNullOrBlank()) cmd.addAll(listOf("--workspace", workspacePath))
        // On-device HOME is app-synthetic (toolchain `sdcard` symlink,
        // `.gemini/GEMINI.md` from the agy side): excluding foreign
        // personal context keeps agent-definition filesystem loading off
        // those trees. Caller probe-gates this on binary support.
        if (noForeignPersonalContext) cmd.add("--no-foreign-personal-context")
        // On Android the app UID cannot create the mount/user namespaces
        // bubblewrap needs, so sandbox setup itself fails turns on-device
        // (agent-source IoError). The app UID sandbox is the boundary.
        if (disableSandbox) cmd.add("--disable-sandbox")
        if (!model.isNullOrBlank()) cmd.addAll(listOf("--model", model))
        if (!reasoningEffort.isNullOrBlank()) {
            cmd.addAll(listOf("--reasoning-effort", reasoningEffort))
        }
        // Approval modes mirror `muse --approval-mode` (default on-request,
        // bypass/auto-approve, read-only, plan). Exec backend flags per docs:
        when (approvalMode?.lowercase()?.trim()) {
            "auto-approve", "bypassapprovals", "bypass", "acceptEdits", "yolo" ->
                cmd.add("--disable-approval")
            "read-only", "readonly", "plan" -> {
                cmd.add("--disable-write")
                cmd.add("--disable-shell")
            }
            else -> Unit
        }
        if (contributorMode != null) {
            cmd.add(if (contributorMode) "--contributor-mode" else "--no-contributor-mode")
        }
        for (img in imagePaths) {
            if (img.isNotBlank()) cmd.addAll(listOf("--image", img))
        }
        cmd.add(prompt)
        return cmd
    }

    fun newSessionId(): String = UUID.randomUUID().toString()

    /**
     * Pids under [procRoot] (the real `/proc`, or a fixture in tests)
     * whose command line carries [sessionId] — the proot and muse
     * processes of earlier spawns of this session, including orphans
     * nobody tracks any more (the app process died, so its in-memory
     * turn map is gone, but proot's traced guest survived it). Our own
     * pid is never reported. Unreadable entries are skipped.
     */
    fun sessionPids(procRoot: File, sessionId: String, selfPid: Long): List<Long> {
        if (sessionId.isBlank()) return emptyList()
        val dirs = procRoot.listFiles() ?: return emptyList()
        val out = mutableListOf<Long>()
        for (dir in dirs) {
            val pid = dir.name.toLongOrNull() ?: continue
            if (pid == selfPid) continue
            val cmdline = runCatching {
                File(dir, "cmdline").readBytes().decodeToString().replace('\u0000', ' ')
            }.getOrNull() ?: continue
            if (cmdline.contains(sessionId)) out += pid
        }
        return out
    }

    /** This process's pid from /proc (Android has no ProcessHandle). */
    fun ownPid(): Long =
        runCatching {
            File("/proc/self/stat").readText().substringBefore(' ').toLong()
        }.getOrDefault(-1L)

    /**
     * Kills every live process still holding [sessionId] (see
     * [sessionPids]): graceful signal first, then a poll until they
     * are gone or [timeoutMs] passes, then SIGKILL for survivors.
     * Returns how many processes were signalled. Same-uid processes
     * only - /proc hides other apps' entries from this process anyway.
     * [signal] delivers SIGTERM (`force=false`) or SIGKILL: Android
     * has no `java.lang.ProcessHandle`, so the caller supplies its
     * bundled `kill` (busybox/toybox) invocation.
     */
    fun killSessionProcesses(
        sessionId: String,
        timeoutMs: Long = 3_000,
        signal: (pid: Long, force: Boolean) -> Unit,
    ): Int {
        val selfPid = ownPid()
        var pids = sessionPids(File("/proc"), sessionId, selfPid)
        if (pids.isEmpty()) return 0
        val signalled = pids.size
        fun send(force: Boolean) {
            for (pid in pids) runCatching { signal(pid, force) }
        }
        send(false)
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            pids = sessionPids(File("/proc"), sessionId, selfPid)
            if (pids.isEmpty()) return signalled
            Thread.sleep(100)
        }
        send(true)
        return signalled
    }

    /**
     * Wraps an exec command line through the seccomp shim
     * (`libmuseseccomp.so`, a minimal proot-style ptrace translator for
     * openat2/faccessat2) when [shimPath] is available. The shim's argv
     * is `<shim> <real-binary> <args...>`. Falls back to the raw command
     * when no shim is bundled/executable.
     */
    fun wrapWithSeccompShim(cmd: List<String>, shimPath: String?): List<String> {
        if (cmd.isEmpty() || shimPath.isNullOrBlank()) return cmd
        return listOf(shimPath, cmd.first()) + cmd.drop(1)
    }

    /**
     * Maps a host path to its guest (proot) form, mirroring
     * Twilight0/muse-code's launcher: the app HOME bind becomes `/home`,
     * other app-files paths lose the filesDir prefix (Twilight strips
     * its PROOT_ROOT the same way). Paths outside the app files dir
     * (e.g. /storage/...) pass through: the matching host roots are
     * bind-mounted at the same guest paths.
     */
    fun guestPath(hostPath: String, filesDir: File, homeDir: File): String {
        val hp = File(hostPath).absolutePath
        val home = homeDir.absolutePath
        val files = filesDir.absolutePath
        return when {
            hp == home -> "/home"
            hp.startsWith("$home/") -> "/home" + hp.drop(home.length)
            hp == files -> "/"
            hp.startsWith("$files/") -> hp.drop(files.length)
            else -> hp
        }
    }

    /**
     * Wraps an exec command line through proot, copying Twilight0/
     * muse-code's Android mechanism: guest root = app filesDir,
     * runtime/ bound at /usr (guest binary /usr/bin/muse), bin/ at /bin
     * (bash also bound as /bin/sh), HOME bound at /home, host roots
     * (/system, /data, /storage, ...) bound at themselves, cwd mapped
     * into the guest. Returns null when proot is unavailable so the
     * caller can fall back to the seccomp shim / native spawn.
     */
    fun wrapWithProot(
        cmd: List<String>,
        prootPath: String?,
        filesDir: File,
        runtimeDir: File,
        binDir: File,
        homeDir: File,
        hostCwd: File,
        hostDirExists: (String) -> Boolean = { File(it).exists() },
    ): List<String>? {
        if (cmd.isEmpty() || prootPath.isNullOrBlank()) return null
        val out = mutableListOf(prootPath, "--kill-on-exit")
        for (root in listOf("/system", "/vendor", "/data", "/apex", "/storage")) {
            if (hostDirExists(root)) out.addAll(listOf("-b", "$root:$root"))
        }
        out.addAll(listOf("-b", "${runtimeDir.absolutePath}:/usr"))
        out.addAll(listOf("-b", "${binDir.absolutePath}:/bin"))
        val bash = File(binDir, "bash")
        if (bash.exists()) out.addAll(listOf("-b", "${bash.absolutePath}:/bin/sh"))
        out.addAll(listOf("-b", "${homeDir.absolutePath}:/home"))
        out.addAll(listOf("-b", "/dev:/dev", "-b", "/proc:/proc"))
        out.addAll(listOf("-r", filesDir.absolutePath))
        out.addAll(listOf("--cwd=${guestPath(hostCwd.absolutePath, filesDir, homeDir)}"))
        out.add("/usr/bin/muse")
        out.addAll(cmd.drop(1))
        return out
    }

    /** Guest-form environment for a proot spawn (HOME=/home etc.). */
    fun guestEnv(
        env: Map<String, String>,
        filesDir: File,
        homeDir: File,
    ): Map<String, String> {
        val out = LinkedHashMap(env)
        out["HOME"] = "/home"
        out["PROOT_ACTIVE"] = "1"
        // TMPDIR is mapped like the other app paths: the guest muse
        // process creates its own temp files there (via the runtime
        // bind at /usr and the guest root). Proot's own glue-rootfs
        // temp directory no longer rides on TMPDIR - the spawner sets
        // PROOT_TMP_DIR (host form) explicitly, which proot prefers;
        // leaving temp creation to the TMPDIR//tmp fallback is what
        // failed with "can't create temporary directory: Permission
        // denied" on device.
        for (key in listOf(
            "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME",
            "SSL_CERT_FILE", "TBH_CA_CERTIFICATES", "SHELL", "CONFIG_SHELL",
            "PREFIX", "TMPDIR",
        )) {
            out[key]?.let { out[key] = guestPath(it, filesDir, homeDir) }
        }
        out["PATH"]?.let { path ->
            out["PATH"] = path.split(':').joinToString(":") { segment ->
                if (segment.isBlank()) segment else guestPath(segment, filesDir, homeDir)
            }
        }
        return out
    }

    /**
     * Moves a symlink aside (rename) so `muse` agent/skill scanning of its
     * workspace cannot follow it into a huge/unreadable tree (the toolchain
     * `phone_storage` -> whole shared-storage link). Returns true only when
     * [link] was a symlink and is now parked at [stash]. Never throws.
     */
    fun hideSymlink(link: File, stash: File): Boolean {
        if (!runCatching { Files.isSymbolicLink(link.toPath()) }.getOrDefault(false)) {
            return false
        }
        runCatching {
            if (stash.exists() || Files.isSymbolicLink(stash.toPath())) {
                stash.delete()
            }
        }
        return runCatching { link.renameTo(stash) }.getOrDefault(false)
    }

    private val execFlagSupport = ConcurrentHashMap<String, Boolean>()

    // One `exec --help` capture per binary version serves every flag
    // probe; previously each flag spawned its own --help process.
    @Volatile
    private var cachedHelpKey: String? = null

    @Volatile
    private var cachedHelpText: String? = null

    private fun execHelpText(binary: File, cwd: File, env: Map<String, String>): String {
        val key = "${binary.absolutePath}:${binary.length()}:${binary.lastModified()}"
        cachedHelpKey?.let { if (it == key) return cachedHelpText.orEmpty() }
        val text = runCatching {
            val (_, out) = runCaptured(
                args = listOf(binary.absolutePath, "exec", "--help"),
                cwd = cwd,
                env = env,
                timeoutSeconds = 10,
            )
            out
        }.getOrDefault("")
        cachedHelpKey = key
        cachedHelpText = text
        return text
    }

    /**
     * Whether this `muse` binary accepts [flag] on `exec` (probed once via
     * `muse exec --help`, then cached per flag+binary). Never throws;
     * unknown flags simply stay off instead of failing every turn exit 2.
     */
    fun supportsExecFlag(
        binary: File,
        cwd: File,
        env: Map<String, String>,
        flag: String,
    ): Boolean {
        val cacheKey = "${binary.absolutePath}:${binary.length()}:${binary.lastModified()}:$flag"
        execFlagSupport[cacheKey]?.let { return it }
        val ok = execHelpText(binary, cwd, env).contains(flag)
        execFlagSupport[cacheKey] = ok
        return ok
    }

    fun supportsNoForeignPersonalContext(
        binary: File,
        cwd: File,
        env: Map<String, String>,
    ): Boolean = supportsExecFlag(binary, cwd, env, "--no-foreign-personal-context")

    /** Restores a symlink parked by [hideSymlink]. Never throws. */
    fun restoreSymlink(link: File, stash: File): Boolean {
        if (!runCatching { Files.isSymbolicLink(stash.toPath()) }.getOrDefault(false)) {
            return false
        }
        runCatching {
            if (link.exists() || Files.isSymbolicLink(link.toPath())) {
                link.delete()
            }
        }
        return runCatching { stash.renameTo(link) }.getOrDefault(false)
    }

    /** Result of [resolveWorkspace]: the directory `muse` may safely use. */
    data class ResolvedWorkspace(
        val dir: File,
        val requested: String?,
        val fellBack: Boolean,
        val reason: String? = null,
    )

    // Agent-definition source locations `muse` loads from the workspace
    // folder. A broken symlink or unreadable directory at any of these
    // makes the whole turn fail before any output ("Agent Definition
    // filesystem source failed: IoError") on Android shared storage.
    private val agentSourceEntries = listOf(
        ".muse",
        ".muse/agents",
        ".agents",
        ".codex",
        ".codex/agents",
        ".claude",
        ".claude/agents",
    )

    /**
     * Resolves the workspace folder handed to `muse exec` as its cwd.
     *
     * Session/project workspace strings come from pickers and typed paths:
     * they may use the `/sdcard` alias, `~/sdcard/...`, a relative path, a
     * symlink, or a folder the app UID cannot read. Passing any of those
     * to `muse` verbatim (or silently inheriting the app process cwd when
     * [ProcessBuilder] directory is missing) makes `muse` fail the turn
     * with "could not use the workspace folder as its agent source:
     * Agent Definition filesystem source failed: IoError".
     *
     * This canonicalizes the request (resolving symlinks, expanding
     * aliases), verifies it is a readable directory without broken or
     * unreadable agent-source entries, and otherwise falls back to the
     * app-private [fallbackDir] so the turn can still run. Never throws.
     */
    fun resolveWorkspace(
        requested: String?,
        fallbackDir: File,
        homeDir: File,
        externalRoot: String,
    ): ResolvedWorkspace {
        fun fallback(reason: String): ResolvedWorkspace {
            runCatching { fallbackDir.mkdirs() }
            val dir = runCatching { fallbackDir.canonicalFile }
                .getOrDefault(fallbackDir)
            return ResolvedWorkspace(
                dir = dir,
                requested = requested?.trim()?.takeIf { it.isNotEmpty() },
                fellBack = true,
                reason = reason,
            )
        }

        val raw = requested?.trim().orEmpty()
        if (raw.isEmpty()) return fallback("no workspace selected")

        var expanded = raw
        when {
            expanded == "~" -> expanded = homeDir.absolutePath
            expanded.startsWith("~/") ->
                expanded = homeDir.absolutePath + expanded.substring(1)
            expanded == "\$HOME" -> expanded = homeDir.absolutePath
            expanded.startsWith("\$HOME/") ->
                expanded = homeDir.absolutePath + expanded.substring(5)
        }
        // `/sdcard` is a symlink on most devices and may not exist/resolve
        // for the app UID; rewrite it (and the `$HOME/sdcard` toolchain
        // link) onto the real external storage root before canonicalizing.
        val homeSdcard = File(homeDir, "sdcard").absolutePath
        expanded = when {
            expanded == "/sdcard" -> externalRoot
            expanded.startsWith("/sdcard/") ->
                externalRoot + expanded.substring("/sdcard".length)
            expanded == homeSdcard -> externalRoot
            expanded.startsWith("$homeSdcard/") ->
                externalRoot + expanded.substring(homeSdcard.length)
            else -> expanded
        }

        val candidate = runCatching {
            val base = File(expanded)
            (if (base.isAbsolute) base else File(fallbackDir, expanded))
                .canonicalFile
        }.getOrNull() ?: return fallback("workspace path cannot be resolved")

        if (candidate.path == "/") {
            return fallback("workspace is the filesystem root")
        }
        if (!candidate.exists()) {
            return fallback("workspace folder does not exist")
        }
        if (!candidate.isDirectory) {
            return fallback("workspace is not a folder")
        }
        if (!candidate.canRead()) {
            return fallback("workspace folder is not readable")
        }
        for (entry in agentSourceEntries) {
            val f = File(candidate, entry)
            if (Files.isSymbolicLink(f.toPath()) && !f.exists()) {
                return fallback("broken symlink at $entry")
            }
            if (f.isDirectory && !f.canRead()) {
                return fallback("unreadable agent folder $entry")
            }
        }
        // Top-level symlinked folders the app cannot read (e.g. the
        // toolchain `phone_storage` -> shared-storage link inside the app
        // workspace) poison agent/skill scanning the same way.
        val topEntries = runCatching { candidate.listFiles()?.asList() }
            .getOrNull().orEmpty()
        for (entryFile in topEntries) {
            if (Files.isSymbolicLink(entryFile.toPath()) &&
                entryFile.isDirectory && !entryFile.canRead()
            ) {
                return fallback("unreadable symlinked folder ${entryFile.name}")
            }
        }
        return ResolvedWorkspace(dir = candidate, requested = raw, fellBack = false)
    }

    private fun runCaptured(
        args: List<String>,
        cwd: File,
        env: Map<String, String>,
        timeoutSeconds: Long,
    ): Pair<Int, String> {
        if (args.isEmpty()) return 1 to ""
        return try {
            val pb = ProcessBuilder(args)
            pb.directory(if (cwd.exists()) cwd else null)
            pb.environment().putAll(env)
            pb.redirectErrorStream(true)
            val proc = pb.start()
            val future = executor.submit<String> {
                proc.inputStream.bufferedReader().use { br ->
                    val sb = StringBuilder()
                    val chunk = CharArray(8192)
                    while (sb.length < 256 * 1024) {
                        val n = br.read(chunk)
                        if (n <= 0) break
                        sb.append(chunk, 0, minOf(n, 256 * 1024 - sb.length))
                    }
                    sb.toString()
                }
            }
            val finished = proc.waitFor(timeoutSeconds, TimeUnit.SECONDS)
            val code = if (finished) proc.exitValue() else {
                proc.destroyForcibly()
                124
            }
            val out = runCatching { future.get(2, TimeUnit.SECONDS) }.getOrDefault("")
            code to out
        } catch (t: Throwable) {
            127 to (t.message ?: t.toString())
        }
    }

    /** Parses `muse usage` output into quota fields (tolerant, never throws). */
    fun parseUsageToMap(raw: String): Map<String, Any?> {
        val text = raw.trim()
        if (text.isEmpty()) return mapOf("rawOutput" to "")
        var fiveHour: Double? = null
        var weekly: Double? = null
        val pctRe = PCT_REGEX
        var sawWeekly = false
        for (line in text.split("\n")) {
            val lower = line.lowercase()
            val isFive = lower.contains("5-hour") || lower.contains("5 hour") || lower.contains("five-hour")
            val isWeekly = lower.contains("week")
            if (isWeekly) sawWeekly = true
            val m = pctRe.find(line) ?: continue
            val v = m.groupValues.getOrNull(1)?.toDoubleOrNull() ?: continue
            if (isFive && fiveHour == null) fiveHour = v
            else if (isWeekly && weekly == null) weekly = v
            else if (fiveHour == null && !sawWeekly) fiveHour = v
            else if (weekly == null) weekly = v
        }
        if (fiveHour == null && weekly == null) {
            val all = pctRe.findAll(text).toList()
            if (all.isNotEmpty()) fiveHour = all.first().groupValues.getOrNull(1)?.toDoubleOrNull()
            if (all.size > 1) weekly = all[1].groupValues.getOrNull(1)?.toDoubleOrNull()
        }
        return mapOf(
            "fiveHourPct" to fiveHour,
            "weeklyPct" to weekly,
            "rawOutput" to text,
        )
    }
}

/**
 * Streams a headless `muse exec --json` turn, forwarding stdout JSONL lines
 * as `turn_stdout` events so the existing Dart `MuseExecParser` decodes them.
 */
class MuseTurnStream(
    private val emit: (Map<String, Any?>) -> Unit,
) {
    @Volatile
    private var proc: Process? = null

    companion object {
        // One shared bounded pool for all turns (was: a fresh unbounded
        // cached pool per turn, never shut down). Long-lived by design:
        // a turn occupies 2 threads (stdout reader + stderr reader).
        val sharedExecutor = BoundedExecutors.newTurnPool("muse-turn")
    }

    private val executor = sharedExecutor

    fun start(
        turnId: String,
        binaryPath: String,
        cwd: File,
        env: Map<String, String>,
        args: List<String>,
    ) {
        executor.submit {
            try {
                val pb = ProcessBuilder(args)
                pb.directory(if (cwd.exists()) cwd else null)
                pb.environment().putAll(env)
                // Keep stdout clean JSONL: merge ONLY glog-style noise filtering
                // on stderr; stdout lines pass through untouched.
                pb.redirectErrorStream(false)
                val p = pb.start()
                proc = p

                val errFuture = executor.submit {
                    try {
                        java.io.BufferedReader(java.io.InputStreamReader(p.errorStream)).use { r ->
                            var line: String?
                            while (r.readLine().also { line = it } != null) {
                                val raw = line ?: continue
                                if (isBootstrapNoise(raw)) continue
                                emit(
                                    mapOf(
                                        "kind" to "turn_stderr",
                                        "turnId" to turnId,
                                        "stderrLine" to raw,
                                    ),
                                )
                            }
                        }
                    } catch (_: Throwable) {}
                }

                try {
                    java.io.BufferedReader(java.io.InputStreamReader(p.inputStream)).use { r ->
                        var line: String?
                        while (r.readLine().also { line = it } != null) {
                            emit(
                                mapOf(
                                    "kind" to "turn_stdout",
                                    "turnId" to turnId,
                                    "stdoutLine" to (line ?: ""),
                                    "museExec" to true,
                                ),
                            )
                        }
                    }
                } catch (_: Throwable) {}

                runCatching { errFuture.get(5, TimeUnit.SECONDS) }
                val code = try {
                    p.waitFor()
                } catch (_: Throwable) {
                    137
                }
                emit(mapOf("kind" to "turn_exit", "turnId" to turnId, "exitCode" to code))
            } catch (t: Throwable) {
                emit(
                    mapOf(
                        "kind" to "turn_stderr",
                        "turnId" to turnId,
                        "stderrLine" to (t.message ?: t.toString()),
                    ),
                )
                emit(mapOf("kind" to "turn_exit", "turnId" to turnId, "exitCode" to 1))
            } finally {
                proc = null
            }
        }
    }

    fun cancel() {
        val p = proc ?: return
        proc = null
        // Graceful first: proot's --kill-on-exit terminates the traced
        // muse only when proot exits cleanly, so a SIGKILL-first cancel
        // (destroyForcibly) orphans the guest muse, which keeps holding
        // its session lock and refuses the next spawn of that session
        // with "session ... is already in use". SIGTERM, then escalate.
        runCatching { p.destroy() }
        executor.submit {
            runCatching {
                val deadline = System.currentTimeMillis() + 800
                while (p.isAlive && System.currentTimeMillis() < deadline) {
                    Thread.sleep(50)
                }
                if (p.isAlive) p.destroyForcibly()
            }
        }
    }

    private fun isBootstrapNoise(line: String): Boolean {
        val t = line.trim()
        if (t.isEmpty()) return true
        // `muse:` startup preamble goes to stderr per adapter research.
        if (t.startsWith("muse:")) return true
        if (t.startsWith("ERROR: logging before")) return true
        return false
    }
}
