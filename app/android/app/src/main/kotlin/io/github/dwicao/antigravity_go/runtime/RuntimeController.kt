package io.github.dwicao.antigravity_go.runtime

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.system.Os
import io.github.dwicao.antigravity_go.phone.PhoneControlCoordinator
import org.json.JSONObject
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit

enum class RuntimePhase {
    uninstalled,
    installing,
    stopped,
    starting,
    running,
    error,
}

/**
 * Process manager & state coordinator for the on-device Antigravity CLI (`agy`).
 */
class RuntimeController private constructor(private val appContext: Context) {

    companion object {
        @Volatile
        private var instance: RuntimeController? = null

        fun get(context: Context): RuntimeController {
            return instance ?: synchronized(this) {
                instance ?: RuntimeController(context.applicationContext).also { instance = it }
            }
        }

        // Precompiled once (was Regex(...) per stderr line).
        private val GLOG_NOISE_REGEX =
            Regex("^[IWEF]\\d{4}\\s+\\d{2}:\\d{2}:\\d{2}\\.\\d+.*server_zerog\\.go")
    }

    // Bounded turn pool (was newCachedThreadPool: unbounded growth,
    // and nested reader submissions could starve a fixed pool — max
    // is sized well above the nesting depth of turn+stderr+terminal).
    private val executor = BoundedExecutors.newTurnPool("agy-runtime")

    // probeAllAccountsUsage: at most 2 accounts probe at once (each
    // spawns up to 3 parallel agy captures). Was fully unbounded.
    private val accountProbeSemaphore = java.util.concurrent.Semaphore(2)
    private val listeners = CopyOnWriteArrayList<(Map<String, Any?>) -> Unit>()
    private val logs = ArrayDeque<String>()
    private val runTail = ArrayDeque<String>()
    private val activeTurns = ConcurrentHashMap<String, Process>()
    private val cancelledTurns = ConcurrentHashMap.newKeySet<String>()
    private val nonAcpTurnMeta = ConcurrentHashMap<String, Pair<String, Long>>()
    private val toolchainLock = Any()

    @Volatile
    private var busyboxHealthy: Boolean = false

    @Volatile
    private var bashHealthy: Boolean = false

    @Volatile
    private var toolchainInitialized: Boolean = false

    @Volatile
    private var lastToolchainStorageAccess: Boolean? = null

    val runtimeDir: File get() = File(appContext.filesDir, "runtime")
    val binDir: File get() = File(runtimeDir, "bin")
    val tmpDir: File get() = File(runtimeDir, "tmp")
    val binaryFile: File get() = File(runtimeDir, "bin/agy")
    val bashFile: File get() = File(binDir, "bash")
    val busyboxFile: File get() = File(binDir, "busybox")
    val ptyHostFile: File get() = File(binDir, "pty-host")
    val museSeccompShimFile: File get() = File(binDir, "muse-seccomp-shim")
    val museProotFile: File get() = File(binDir, "proot")
    val museProotLoaderFile: File get() = File(binDir, "proot-loader")
    val homeDir: File get() = File(runtimeDir, "home")
    val accountsDir: File get() = File(runtimeDir, "accounts")
    val workspaceDir: File get() = File(runtimeDir, "workspace")

    /**
     * Clean staging workspace for `muse` turns whose requested workspace
     * is unusable. Unlike [workspaceDir] it never contains toolchain
     * symlinks (`phone_storage` -> whole shared storage), so `muse`
     * agent-definition loading cannot be poisoned by linked trees.
     */
    val museWorkspaceDir: File get() = File(runtimeDir, "muse-workspace")
    val settingsFile: File get() = File(homeDir, ".gemini/antigravity-cli/settings.json")
    val authMarkerFile: File get() = File(homeDir, ".gemini/antigravity-go-auth.json")
    val museBinaryFile: File get() = File(runtimeDir, "bin/muse")
    val museAuthMarkerFile: File get() = File(homeDir, ".config/antigravity-go-muse-auth.json")

    private val acpManager = AcpSessionManager(
        executor = executor,
        emit = { payload -> handleAcpOrProcessEvent(payload) },
        log = { msg -> log(msg) },
        onTasksChanged = { emitBackgroundTasks() },
        outputOffloadDir = File(tmpDir, "tool-outputs"),
        onRefreshAuthBeforeRetry = { refreshOAuthSession(force = true) },
    )

    private val customizationsOps = CustomizationsOps(
        homeDir = homeDir,
        workspaceDir = workspaceDir,
        bashFile = bashFile,
        tmpDir = tmpDir,
        settingsFile = settingsFile,
        atomicWriteText = ::atomicWriteText,
    )

    private val workspaceOps = WorkspaceOps(
        workspaceDir = workspaceDir,
        tmpDir = tmpDir,
        atomicWriteText = ::atomicWriteText,
        runShell = ::runShell,
        runCapturedArgs = ::runCapturedArgs,
    )

    private val terminalManager = TerminalSessionManager(
        executor = executor,
        workspaceDir = workspaceDir,
        tmpDir = tmpDir,
        bashFile = bashFile,
        ptyHostFile = ptyHostFile,
        buildEnv = ::buildEnv,
        emit = ::emit,
    )

    @Volatile
    private var loginProcess: Process? = null

    @Volatile
    private var loginWriter: OutputStreamWriter? = null

    @Volatile
    private var phase: RuntimePhase = RuntimePhase.uninstalled

    @Volatile
    private var installProgress: Double = 0.0

    @Volatile
    private var statusMessage: String = "Not installed"

    @Volatile
    private var errorMessage: String? = null

    @Volatile
    private var safeMode: Boolean = false

    @Volatile
    private var safeState: SafeState = SafeState.OFF

    @Volatile
    private var consecutiveStrikes: Int = 0

    @Volatile
    private var lastFailure: RunFailure? = null

    @Volatile
    private var networkBlocked: Boolean = false

    private val turnStartedAt = ConcurrentHashMap<String, Long>()
    private val turnReceivedOutput = ConcurrentHashMap<String, Boolean>()
    private val museTurns = ConcurrentHashMap<String, MuseTurnStream>()
    private val museTurnMeta = ConcurrentHashMap<String, Pair<String, Long>>()

    // Toolchain symlinks temporarily hidden from `muse` during on-device
    // turns (see hideToolchainWorkspaceLinks), refcounted across turns.
    private val hiddenLinksLock = Any()
    private val hiddenLinkCounts = ConcurrentHashMap<String, Int>()
    private val turnHiddenLinks = ConcurrentHashMap<String, List<File>>()

    @Volatile
    private var museLoginProcess: Process? = null

    @Volatile
    private var museInstallPhase: String = "uninstalled"

    @Volatile
    private var museInstallProgress: Double = 0.0

    @Volatile
    private var museInstallMessage: String = "Not installed"

    @Volatile
    private var museInstallError: String? = null

    @Volatile
    private var phoneContextBound: Boolean = false

    @Volatile
    private var lastToolStatusNotifyMs: Long = 0L

    private val oauthRefreshLock = Any()

    @Volatile
    private var lastKeepAliveAttemptMs: Long = 0L

    private val busyboxApplets = listOf(
        "sh", "ls", "cat", "find", "grep", "egrep", "fgrep", "sed", "awk",
        "head", "tail", "wc", "sort", "uniq", "cut", "tr", "xargs",
        "mkdir", "rmdir", "rm", "cp", "mv", "touch", "chmod", "ln",
        "stat", "realpath", "readlink", "dirname", "basename", "which",
        "tar", "gzip", "gunzip", "unzip", "ps", "kill", "du", "df",
        "id", "whoami", "uname", "date", "sleep", "env", "pwd",
        "echo", "printf", "test", "[", "tee", "diff", "patch", "wget",
    )

    init {
        runtimeDir.mkdirs()
        binDir.mkdirs()
        tmpDir.mkdirs()
        homeDir.mkdirs()
        workspaceDir.mkdirs()
        refreshInitialPhase()
        executor.submit { ensureShellToolchain() }
    }

    private fun refreshInitialPhase() {
        if (binaryFile.exists() && binaryFile.canExecute()) {
            phase = RuntimePhase.stopped
            statusMessage = "Installed (ready to start)"
        } else {
            phase = RuntimePhase.uninstalled
            statusMessage = "Not installed"
        }
    }

    fun addListener(listener: (Map<String, Any?>) -> Unit) {
        listeners.add(listener)
    }

    fun removeListener(listener: (Map<String, Any?>) -> Unit) {
        listeners.remove(listener)
    }

    private fun emit(payload: Map<String, Any?>) {
        for (l in listeners) {
            runCatching { l(payload) }
        }
    }

    private fun log(msg: String) {
        val clean = LogRedactor.redact(msg)
        synchronized(logs) {
            logs.addLast(clean)
            while (logs.size > 250) logs.removeFirst()
        }
        synchronized(runTail) {
            runTail.addLast(clean)
            while (runTail.size > CrashClassifier.TAIL_LINES) runTail.removeFirst()
        }
        emit(mapOf("kind" to "log", "logLine" to clean))
    }

    fun noteNetworkChange(note: String) {
        networkBlocked = false
        log(note)
        scheduleKeepAliveCheck()
    }

    fun noteNetworkBlocked(blocked: Boolean) {
        networkBlocked = blocked
        log(if (blocked) "Android network policy blocked background access" else "Network access restored")
        if (!blocked) {
            scheduleKeepAliveCheck()
        }
    }

    private fun scheduleKeepAliveCheck() {
        val now = System.currentTimeMillis()
        if (now - lastKeepAliveAttemptMs < 60_000L) return
        lastKeepAliveAttemptMs = now
        executor.submit {
            runCatching { refreshOAuthSession(includeDormantAccounts = true) }
        }
    }

    private fun handleAcpOrProcessEvent(payload: Map<String, Any?>) {
        val kind = payload["kind"] as? String
        val turnId = payload["turnId"] as? String
        when (kind) {
            "turn_acp_line", "turn_stdout" -> {
                if (turnId != null) {
                    val line = (payload["stdoutLine"] as? String).orEmpty()
                    if (line.contains("agent_message_chunk") || line.contains("agent_thought_chunk") || line.contains("\"response\"")) {
                        turnReceivedOutput[turnId] = true
                    }
                    if (line.contains("tool_call") && AgyService.running) {
                        val now = System.currentTimeMillis()
                        if (now - lastToolStatusNotifyMs >= 1500L) {
                            lastToolStatusNotifyMs = now
                            AgyService.updateTurnStatus(appContext, "Agent running tool step…")
                        }
                    }
                }
            }
            "turn_stderr" -> {
                val err = LogRedactor.redact((payload["stderrLine"] as? String).orEmpty())
                if (err.isNotBlank()) {
                    synchronized(runTail) {
                        runTail.addLast(err)
                        while (runTail.size > CrashClassifier.TAIL_LINES) runTail.removeFirst()
                    }
                }
            }
            "turn_exit" -> {
                val exitCode = (payload["exitCode"] as? Number)?.toInt() ?: 0
                if (turnId != null) {
                    museTurns.remove(turnId)
                    museTurnMeta.remove(turnId)
                    restoreToolchainWorkspaceLinks(turnId)
                    onTurnFinished(turnId, exitCode)
                }
            }
        }
        emit(payload)
    }

    private fun onTurnFinished(turnId: String, exitCode: Int) {
        val started = turnStartedAt.remove(turnId)
        val upMs = started?.let { System.currentTimeMillis() - it }
        val receivedOut = turnReceivedOutput.remove(turnId) ?: false
        val wasCancelled = cancelledTurns.remove(turnId)
        activeTurns.remove(turnId)
        nonAcpTurnMeta.remove(turnId)
        emitBackgroundTasks()
        if (AgyService.running) {
            AgyService.updateTurnStatus(appContext, "On-device Antigravity CLI harness active")
        }
        if (exitCode == 0 || wasCancelled) {
            if (exitCode == 0) {
                if (safeState == SafeState.PROBATION && (upMs == null || upMs >= SafePolicy.HEALTHY_MS || receivedOut)) {
                    safeState = SafeState.OFF
                }
                consecutiveStrikes = 0
            }
            return
        }
        val tailSnapshot = synchronized(runTail) { runTail.toList() }
        val failure = CrashClassifier.classify(
            exitCode = exitCode,
            upMillis = upMs,
            tailLines = tailSnapshot,
            safeMode = safeMode,
            receivedAgentOutput = receivedOut,
        ) ?: return
        lastFailure = failure
        log("[classifier] ${failure.kind.wire}: ${failure.summary} | hint: ${failure.hint}")
        emit(
            mapOf(
                "kind" to "turn_stderr",
                "turnId" to turnId,
                "stderrLine" to "${failure.summary}\nHint: ${failure.hint}",
            )
        )
        val outcome = SafePolicy.onFailure(
            state = safeState,
            strikes = consecutiveStrikes,
            failure = failure,
        )
        safeState = outcome.state
        consecutiveStrikes = outcome.strikes
        if (outcome.engagedSafeMode && !safeMode) {
            safeMode = true
            statusMessage = "Safe Mode engaged automatically"
            outcome.notice?.let(::log)
            emitStatus()
        }
    }

    fun getLogs(): List<String> = synchronized(logs) { logs.toList() }

    fun listBackgroundTasks(): List<Map<String, Any?>> {
        val tasks = mutableListOf<Map<String, Any?>>()
        tasks.addAll(acpManager.listBackgroundTasks())
        for ((turnId, meta) in nonAcpTurnMeta) {
            if (activeTurns.containsKey(turnId)) {
                tasks.add(
                    mapOf(
                        "id" to "turn:$turnId",
                        "turnId" to turnId,
                        "kind" to "turn",
                        "title" to meta.first,
                        "status" to "running",
                        "startedAtMs" to meta.second,
                    )
                )
            }
        }
        for ((turnId, meta) in museTurnMeta) {
            if (museTurns.containsKey(turnId)) {
                tasks.add(
                    mapOf(
                        "id" to "muse:$turnId",
                        "turnId" to turnId,
                        "kind" to "muse-turn",
                        "title" to "Muse · ${meta.first.take(8)}",
                        "status" to "running",
                        "startedAtMs" to meta.second,
                    )
                )
            }
        }
        tasks.sortBy { (it["startedAtMs"] as? Long) ?: 0L }
        return tasks
    }

    private fun emitBackgroundTasks() {
        val tasks = listBackgroundTasks()
        emit(mapOf("kind" to "background_tasks", "tasks" to tasks))
        if (AgyService.running) {
            val terminalCount = tasks.count { it["kind"] == "terminal" }
            val turnCount = tasks.count { it["kind"] == "turn" }
            val statusText = when {
                terminalCount > 0 ->
                    "Running $terminalCount background command${if (terminalCount == 1) "" else "s"}…"
                turnCount > 0 ->
                    "Agent running ($turnCount active)…"
                else ->
                    "On-device Antigravity CLI harness active"
            }
            AgyService.updateTurnStatus(appContext, statusText)
        }
    }

    fun cancelBackgroundTask(taskId: String): Boolean {
        if (taskId.startsWith("turn:")) {
            cancelTurn(taskId.removePrefix("turn:"))
            return true
        }
        if (taskId.startsWith("muse:")) {
            cancelMuseTurn(taskId.removePrefix("muse:"))
            return true
        }
        if (acpManager.cancelTerminal(taskId)) return true
        if (activeTurns.containsKey(taskId)) {
            cancelTurn(taskId)
            return true
        }
        return forceStopAllBackgroundTasks() > 0
    }

    fun forceStopAllBackgroundTasks(): Int {
        var count = acpManager.forceStopAll()
        for (tid in activeTurns.keys.toList()) {
            val proc = activeTurns.remove(tid)
            nonAcpTurnMeta.remove(tid)
            if (proc != null) {
                count++
                runCatching { proc.destroyForcibly() }
                emit(mapOf("kind" to "turn_exit", "turnId" to tid, "exitCode" to 137))
            }
        }
        for (tid in museTurns.keys.toList()) {
            museTurns.remove(tid)?.cancel()
            museTurnMeta.remove(tid)
            count++
            emit(mapOf("kind" to "turn_exit", "turnId" to tid, "exitCode" to 137))
        }
        emitBackgroundTasks()
        return count
    }

    // version.txt only changes on install; cache it (keyed by mtime)
    // instead of re-reading the file on every status poll.
    @Volatile
    private var cachedVersionText: String? = null

    @Volatile
    private var cachedVersionMtime: Long = -1L

    private fun cachedAgyVersion(): String? {
        val versionFile = File(runtimeDir, "version.txt")
        val mtime = if (versionFile.exists()) versionFile.lastModified() else -1L
        if (mtime == cachedVersionMtime) return cachedVersionText
        val text = if (mtime >= 0) runCatching { versionFile.readText().trim() }.getOrNull() else null
        cachedVersionText = text
        cachedVersionMtime = mtime
        return text
    }

    fun statusMap(): Map<String, Any?> {
        val version = cachedAgyVersion()
        return mapOf(
            "phase" to phase.name,
            "agyVersion" to version,
            "binaryPath" to if (binaryFile.exists()) binaryFile.absolutePath else null,
            "workspaceRoot" to workspaceDir.absolutePath,
            "installProgress" to installProgress,
            "statusMessage" to statusMessage,
            "errorMessage" to errorMessage,
            "safeMode" to safeMode,
        )
    }

    private fun emitStatus() {
        emit(mapOf("kind" to "status", "status" to statusMap()))
    }

    fun install(customManifestUrl: String? = null) {
        if (phase == RuntimePhase.installing) return
        phase = RuntimePhase.installing
        installProgress = 0.0
        errorMessage = null
        statusMessage = "Installing Antigravity CLI…"
        emitStatus()

        executor.submit {
            try {
                val res = RuntimeInstaller.install(
                    runtimeDir = runtimeDir,
                    abis = Build.SUPPORTED_ABIS,
                    customManifestUrl = customManifestUrl,
                ) { prog, msg ->
                    installProgress = prog
                    statusMessage = msg
                    log(msg)
                    emitStatus()
                }
                phase = RuntimePhase.stopped
                statusMessage = "Installed agy ${res.version}"
                emitStatus()
            } catch (t: Throwable) {
                phase = RuntimePhase.error
                errorMessage = t.message ?: t.toString()
                statusMessage = "Install failed"
                log("Install error: $errorMessage")
                emitStatus()
            }
        }
    }

    fun startService() {
        if (!binaryFile.exists()) {
            phase = RuntimePhase.uninstalled
            emitStatus()
            return
        }
        if (phase == RuntimePhase.running && AgyService.running) {
            emitStatus()
            return
        }
        phase = RuntimePhase.starting
        statusMessage = "Starting Antigravity foreground harness…"
        emitStatus()

        val intent = Intent(appContext, AgyService::class.java)
        val started = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                appContext.startForegroundService(intent)
            } else {
                appContext.startService(intent)
            }
        }
        if (started.isFailure) {
            phase = RuntimePhase.stopped
            errorMessage = started.exceptionOrNull()?.message
            statusMessage = "Tap Start to launch foreground service"
            log("Deferred foreground service start: ${errorMessage ?: "not allowed"}")
            emitStatus()
            return
        }
        errorMessage = null
        phase = RuntimePhase.running
        statusMessage = if (safeMode) "Running (Safe Mode)" else "Running on device"
        log(statusMessage)
        emitStatus()
    }

    fun stopService() {
        acpManager.forceStopAll()
        runCatching { loginProcess?.destroyForcibly() }
        loginProcess = null
        loginWriter = null
        runCatching { museLoginProcess?.destroyForcibly() }
        museLoginProcess = null
        for ((_, stream) in museTurns) {
            runCatching { stream.cancel() }
        }
        runCatching { MuseLocalProxy.stop() }
        museTurns.clear()
        museTurnMeta.clear()
        for ((_, proc) in activeTurns) {
            runCatching { proc.destroyForcibly() }
        }
        activeTurns.clear()
        nonAcpTurnMeta.clear()
        terminalManager.closeAll()
        appContext.stopService(Intent(appContext, AgyService::class.java))
        phase = if (binaryFile.exists()) RuntimePhase.stopped else RuntimePhase.uninstalled
        statusMessage = "Stopped"
        log("Runtime stopped")
        emitBackgroundTasks()
        emitStatus()
    }

    fun resetRuntime() {
        stopService()
        File(runtimeDir, "bin").deleteRecursively()
        File(runtimeDir, "staging").deleteRecursively()
        File(runtimeDir, "version.txt").delete()
        phase = RuntimePhase.uninstalled
        installProgress = 0.0
        errorMessage = null
        statusMessage = "Runtime reset"
        log("Runtime reset")
        emitStatus()
    }

    fun setSafeMode(enabled: Boolean) {
        safeMode = enabled
        safeState = SafePolicy.onManualModeChange(safeState, enabled)
        if (!enabled) consecutiveStrikes = 0
        log("Safe mode ${if (enabled) "enabled" else "disabled"} (state=${safeState.wire})")
        emitStatus()
    }

    private fun atomicWriteText(target: File, content: String) {
        target.parentFile?.mkdirs()
        val tmp = File(target.parentFile, ".${target.name}.agy-tmp")
        try {
            tmp.writeText(content)
            if (!tmp.renameTo(target)) {
                tmp.copyTo(target, overwrite = true)
            }
        } finally {
            if (tmp.exists()) tmp.delete()
        }
    }

    private fun isBusyboxHealthy(busyboxBin: File): Boolean {
        if (!busyboxBin.isFile) return false
        val busyboxLink = File(binDir, "busybox")
        return try {
            // BusyBox resolves applets from argv[0]; invoke via the `busybox` symlink
            // rather than `libbusybox.so` directly so applet dispatch succeeds.
            ensureSymlink(busyboxLink, busyboxBin.absolutePath)
            val probe = ProcessBuilder(busyboxLink.absolutePath, "true")
                .directory(tmpDir)
                .redirectErrorStream(true)
                .start()
            if (!probe.waitFor(3, TimeUnit.SECONDS)) {
                probe.destroyForcibly()
                return false
            }
            if (probe.exitValue() != 0) return false

            val lsProbe = ProcessBuilder(busyboxLink.absolutePath, "ls", tmpDir.absolutePath)
                .directory(tmpDir)
                .redirectErrorStream(true)
                .start()
            if (!lsProbe.waitFor(3, TimeUnit.SECONDS)) {
                lsProbe.destroyForcibly()
                return false
            }
            lsProbe.exitValue() == 0
        } catch (_: Throwable) {
            false
        }
    }

    private fun isBashHealthy(bashBin: File): Boolean {
        if (!bashBin.isFile) return false
        return try {
            // Exercise PATH lookup (`command -v sh`) and `test -d` so Android seccomp
            // issues (e.g. SIGSYS / 159 on faccessat2) are caught before wiring SHELL.
            val pb = ProcessBuilder(
                bashBin.absolutePath,
                "-c",
                "command -v sh >/dev/null && test -d \"\$1\"",
                "bash",
                tmpDir.absolutePath,
            )
            pb.directory(tmpDir)
            pb.environment()["PATH"] = "${binDir.absolutePath}:/system/bin:/system/xbin"
            pb.redirectErrorStream(true)
            val probe = pb.start()
            if (!probe.waitFor(3, TimeUnit.SECONDS)) {
                probe.destroyForcibly()
                return false
            }
            probe.exitValue() == 0
        } catch (_: Throwable) {
            false
        }
    }

    private fun writeFallbackShWrapper() {
        val currentTarget = runCatching { Os.readlink(bashFile.absolutePath) }.getOrNull()
        if (currentTarget != null) {
            runCatching { bashFile.delete() }
        }
        bashFile.writeText("#!/system/bin/sh\nexec /system/bin/sh \"\$@\"\n")
        bashFile.setExecutable(true, false)
    }

    private fun clearBusyboxSymlinks() {
        for (name in (busyboxApplets + "busybox")) {
            if (name == "agy" || name == "bash" || name == "pty-host") continue
            val linkFile = File(binDir, name)
            val target = runCatching { Os.readlink(linkFile.absolutePath) }.getOrNull()
            if (target != null && (target.contains("libbusybox.so") || target.endsWith("/busybox"))) {
                runCatching { linkFile.delete() }
            }
        }
    }

    fun ensureShellToolchain(force: Boolean = false) {
        // Lock-free fast path (fields are @Volatile): buildEnv() calls
        // this on every process spawn, so don't serialize all spawns
        // behind toolchainLock (held across forced recheck probes).
        if (
            !force && toolchainInitialized && bashFile.exists() &&
            hasStorageAccess() == lastToolchainStorageAccess
        ) {
            return
        }
        synchronized(toolchainLock) {
            val storageAccessNow = hasStorageAccess()
            if (!force &&
                toolchainInitialized &&
                lastToolchainStorageAccess == storageAccessNow &&
                bashFile.exists()
            ) {
                return
            }
            try {
                binDir.mkdirs()
                tmpDir.mkdirs()
                val nativeLibDir = appContext.applicationInfo?.nativeLibraryDir
                val bundledBash = nativeLibDir?.let { File(it, "libbash.so") }?.takeIf { it.isFile }
                val bundledBusybox = nativeLibDir?.let { File(it, "libbusybox.so") }?.takeIf { it.isFile }
                val bundledPty = nativeLibDir?.let { File(it, "libpty.so") }?.takeIf { it.isFile }
                val bundledShim = nativeLibDir?.let { File(it, "libmuseseccomp.so") }?.takeIf { it.isFile }

                if (bundledBash != null && isBashHealthy(bundledBash)) {
                    bashHealthy = true
                    ensureSymlink(bashFile, bundledBash.absolutePath)
                } else {
                    bashHealthy = false
                    writeFallbackShWrapper()
                }

                if (bundledPty != null) {
                    ensureSymlink(ptyHostFile, bundledPty.absolutePath)
                }

                if (bundledShim != null) {
                    ensureSymlink(museSeccompShimFile, bundledShim.absolutePath)
                }

                val bundledProot = nativeLibDir?.let { File(it, "libproot.so") }?.takeIf { it.isFile }
                if (bundledProot != null) {
                    ensureSymlink(museProotFile, bundledProot.absolutePath)
                }

                val bundledProotLoader =
                    nativeLibDir?.let { File(it, "libprootloader.so") }?.takeIf { it.isFile }
                if (bundledProotLoader != null) {
                    ensureSymlink(museProotLoaderFile, bundledProotLoader.absolutePath)
                }

                if (bundledBusybox != null && isBusyboxHealthy(bundledBusybox)) {
                    busyboxHealthy = true
                    ensureSymlink(File(binDir, "busybox"), bundledBusybox.absolutePath)
                    for (applet in busyboxApplets) {
                        if (applet == "agy" || applet == "bash" || applet == "pty-host") continue
                        ensureSymlink(File(binDir, applet), bundledBusybox.absolutePath)
                    }
                } else {
                    busyboxHealthy = false
                    clearBusyboxSymlinks()
                }

                ensureHelperScripts()

                val sdcardLink = File(homeDir, "sdcard")
                val wsStorageLink = File(workspaceDir, "phone_storage")
                if (hasStorageAccess()) {
                    val extRoot = Environment.getExternalStorageDirectory()?.absolutePath
                        ?: "/storage/emulated/0"
                    if (File(extRoot).canRead()) {
                        ensureSymlink(sdcardLink, extRoot)
                        ensureSymlink(wsStorageLink, extRoot)
                    }
                } else {
                    runCatching { if (sdcardLink.exists()) sdcardLink.delete() }
                    runCatching { if (wsStorageLink.exists()) wsStorageLink.delete() }
                }
                toolchainInitialized = true
                lastToolchainStorageAccess = storageAccessNow
                // Toolchain (re)installed: env template may be stale.
                cachedBaseEnv = null
            } catch (_: Throwable) {}
        }
    }

    private fun writeHelperScript(name: String, content: String) {
        val target = File(binDir, name)
        runCatching {
            if (!target.exists() || target.readText() != content) {
                target.writeText(content)
            }
            target.setExecutable(true, false)
        }
    }

    private fun ensureHelperScripts() {
        val shBang = if (bashFile.canExecute()) "#!${bashFile.absolutePath}" else "#!/system/bin/sh"
        writeHelperScript(
            "cs",
            "$shBang\n# Placeholder stub for CLI environment probes\nexit 0\n",
        )
        writeHelperScript(
            "torch",
            """$shBang
state="${'$'}{1:-on}"
case "${'$'}state" in
  off|0|false) en=false ;;
  on|1|true) en=true ;;
  *) echo "usage: torch [on|off]" >&2; exit 2 ;;
esac
am broadcast -n ${appContext.packageName}/.runtime.TorchReceiver -a ${TorchReceiver.ACTION_TORCH} --ez enabled "${'$'}en" >/dev/null 2>&1 || true
echo "torch: ${'$'}state"
""",
        )
        writeHelperScript(
            "agy-notify",
            """$shBang
TITLE="Antigravity"
MESSAGE=""
TAG="agy_cli"
while [ "${'$'}#" -gt 0 ]; do
  case "${'$'}1" in
    post) shift ;;
    -t|--title) TITLE="${'$'}{2:-Antigravity}"; shift 2 ;;
    -m|--message) MESSAGE="${'$'}{2:-}"; shift 2 ;;
    --tag) TAG="${'$'}{2:-agy_cli}"; shift 2 ;;
    *) [ -z "${'$'}MESSAGE" ] && MESSAGE="${'$'}1"; shift ;;
  esac
done
if [ -n "${'$'}{AGY_PHONE_MCP_URL:-}" ] && command -v curl >/dev/null 2>&1; then
  payload="{\"action\":\"notify\",\"title\":\"${'$'}TITLE\",\"message\":\"${'$'}MESSAGE\",\"tag\":\"${'$'}TAG\"}"
  curl -fsSL -H "Authorization: Bearer ${'$'}{AGY_PHONE_MCP_TOKEN:-}" -H "Content-Type: application/json" -d "${'$'}payload" "${'$'}AGY_PHONE_MCP_URL" >/dev/null 2>&1 && exit 0
fi
cmd notification post -S bigtext -t "${'$'}TITLE" "${'$'}TAG" "${'$'}MESSAGE" >/dev/null 2>&1 || echo "[agy-notify] ${'$'}TITLE: ${'$'}MESSAGE"
""",
        )
        writeHelperScript(
            "agy-fix-paths",
            """$shBang
PREFIX_DIR="${'$'}{PREFIX:-${runtimeDir.absolutePath}}"
SH_PATH="${'$'}{SHELL:-/system/bin/sh}"
count=0
for root in "${'$'}{@:-${'$'}PREFIX_DIR}"; do
  [ -e "${'$'}root" ] || continue
  while IFS= read -r f; do
    [ -f "${'$'}f" ] || continue
    tmp="${'$'}f.agyfix.$$"
    sed -E "1s@^#! */usr/bin/env[[:space:]]+([^[:space:]]+)@#!${'$'}PREFIX_DIR/bin/\\1@" "${'$'}f" > "${'$'}tmp" 2>/dev/null || { rm -f "${'$'}tmp"; continue; }
    if cmp -s "${'$'}f" "${'$'}tmp"; then rm -f "${'$'}tmp"; else mv -f "${'$'}tmp" "${'$'}f"; chmod +x "${'$'}f" 2>/dev/null || true; count=$((count + 1)); fi
  done < <(grep -rl '^#! */usr/bin/env' "${'$'}root" 2>/dev/null || true)
done
echo "agy-fix-paths: updated ${'$'}count file(s) -> ${'$'}PREFIX_DIR"
""",
        )
        val browserShim = """$shBang
url="${'$'}{1:-}"
[ -n "${'$'}url" ] || exit 0
am start -a android.intent.action.VIEW -d "${'$'}url" >/dev/null 2>&1 || echo "[open] ${'$'}url"
"""
        writeHelperScript("xdg-open", browserShim)
        writeHelperScript("open", browserShim)

        val askpassScript = GitCredentialAskpassHelper.buildAskpassScript(binDir.absolutePath)
        writeHelperScript("git-askpass-gh", askpassScript)

        val optGitBin = File(runtimeDir, "opt/git/data/data/com.termux/files/usr/bin/git")
        val optGitUsr = File(runtimeDir, "opt/git/data/data/com.termux/files/usr")
        if (optGitBin.canExecute()) {
            val currentGitWrapper = File(binDir, "git")
            val shouldWriteGitWrapper = !currentGitWrapper.exists() ||
                runCatching { currentGitWrapper.readText() }
                    .getOrDefault("")
                    .contains("/opt/git/data/data/com.termux/files/usr")
            if (shouldWriteGitWrapper) {
                writeHelperScript(
                    "git",
                    GitCredentialAskpassHelper.buildTermuxGitWrapper(
                        optGitUsrDirPath = optGitUsr.absolutePath,
                        askpassPath = File(binDir, "git-askpass-gh").absolutePath,
                        binDirPath = binDir.absolutePath,
                    ),
                )
            }
        }
    }

    private fun ensureSymlink(linkFile: File, targetPath: String) {
        try {
            val currentTarget = runCatching { Os.readlink(linkFile.absolutePath) }.getOrNull()
            if (currentTarget == targetPath) return
            if (linkFile.exists() || currentTarget != null) {
                linkFile.delete()
            }
            Os.symlink(targetPath, linkFile.absolutePath)
        } catch (_: Throwable) {
            try {
                val src = File(targetPath)
                if (src.isFile && (!linkFile.exists() || linkFile.length() != src.length())) {
                    src.copyTo(linkFile, overwrite = true)
                    linkFile.setExecutable(true, false)
                }
            } catch (_: Throwable) {}
        }
    }

    fun syncPhoneMcpRegistration() = customizationsOps.syncPhoneMcpRegistration()

    fun syncConcatMcpRegistration() = customizationsOps.syncConcatMcpRegistration()

    /**
     * The Concat bridge endpoint for the Dart tool loop (empty `url` when
     * no Concat binary was located): syncs the registration first, so a
     * binary installed since the last turn is picked up.
     */
    fun getConcatMcpEndpoint(): Map<String, Any?> {
        customizationsOps.syncConcatMcpRegistration()
        return io.github.dwicao.antigravity_go.concat.ConcatMcpCoordinator.describe()
    }

    /** Installed-bundle status for the Settings card (no download). */
    fun concatInstallStatus(): Map<String, Any?> =
        io.github.dwicao.antigravity_go.concat.ConcatInstaller.status(homeDir)

    /**
     * Downloads, verifies and installs the Concat MCP bundle, then
     * re-syncs the bridge registration so this install is what the
     * locator finds. Blocking (network + extraction); callers run it
     * off the platform thread.
     */
    fun installConcat(): Map<String, Any?> {
        val result = io.github.dwicao.antigravity_go.concat.ConcatInstaller.install(homeDir)
        customizationsOps.syncConcatMcpRegistration()
        return result
    }

    /** Removes the installed bundle and stops its bridge. */
    fun removeConcat(): Map<String, Any?> {
        io.github.dwicao.antigravity_go.concat.ConcatMcpCoordinator.stop()
        val result = io.github.dwicao.antigravity_go.concat.ConcatInstaller.remove(homeDir)
        customizationsOps.syncConcatMcpRegistration()
        return result
    }

    // Cached base-env template: buildEnv() runs on every process
    // spawn (every git invocation, probe, status poll). Everything
    // except the phone-MCP endpoint and caller extras is process-
    // static; invalidated on toolchain (re)install and when the
    // loopback proxy port changes.
    @Volatile
    private var cachedBaseEnv: Map<String, String>? = null

    @Volatile
    private var cachedBaseEnvProxyPort: Int = Int.MIN_VALUE

    private val baseEnvLock = Any()

    private fun buildEnv(extra: Map<String, String> = emptyMap()): Map<String, String> {
        if (!phoneContextBound) {
            PhoneControlCoordinator.bindContext(appContext)
            phoneContextBound = true
        }
        ensureShellToolchain()
        val base = cachedBaseEnv?.takeIf {
            MuseLocalProxy.port == cachedBaseEnvProxyPort
        } ?: synchronized(baseEnvLock) {
            cachedBaseEnv?.takeIf { MuseLocalProxy.port == cachedBaseEnvProxyPort }
                ?: buildBaseEnv().also { built ->
                    cachedBaseEnvProxyPort = MuseLocalProxy.port
                    cachedBaseEnv = built
                }
        }
        val env = LinkedHashMap<String, String>(base)
        PhoneControlCoordinator.currentMcpEndpoint()?.let { ep ->
            env["AGY_PHONE_MCP_URL"] = ep.url
            env["AGY_PHONE_MCP_TOKEN"] = ep.authToken
        }
        env.putAll(extra)
        return env
    }

    private fun buildBaseEnv(): Map<String, String> {
        val env = LinkedHashMap<String, String>()
        env.putAll(System.getenv())
        for ((k, v) in MuseNetworkDiag.proxyEnv()) {
            env.putIfAbsent(k, v)
        }
        // `muse` is a Linux static binary: it never sees Android's trust
        // store, so point it at our PEM bundle built from system cacerts.
        // Its native client checks TBH_CA_CERTIFICATES, SSL_CERT_FILE,
        // SSL_CERT_DIR, ca_bundle, then the OS store — feed all file-based
        // slots with the same bundle.
        //
        // A user-provided value wins ONLY when it is non-blank AND points at
        // a readable non-empty file. A blank/stale inherited value must NOT
        // shadow our bundle: the CLI explicitly skips the whole platform
        // trust store when SSL_CERT_FILE is set-but-empty, which surfaces as
        // `device flow transport error: error sending request` with zero
        // further detail.
        // Loopback CONNECT proxy: lets the static `muse` binary reach Meta
        // even when its own libc DNS cannot work (no /etc/resolv.conf on
        // Android). DNS+TCP happen in Java (Android netd); the proxy only
        // relays TLS to auth.meta.com/api.meta.ai. An explicit user proxy
        // (HTTPS_PROXY/HTTP_PROXY already in env) always wins.
        val hasUserProxy = !env["HTTPS_PROXY"].isNullOrBlank() ||
            !env["HTTP_PROXY"].isNullOrBlank() ||
            !env["https_proxy"].isNullOrBlank() ||
            !env["http_proxy"].isNullOrBlank()
        if (!hasUserProxy) {
            val p = runCatching { MuseLocalProxy.ensureStarted() }.getOrDefault(-1)
            if (p > 0) {
                val url = "http://127.0.0.1:$p"
                env.putIfAbsent("HTTPS_PROXY", url)
                env.putIfAbsent("HTTP_PROXY", url)
                env.putIfAbsent("https_proxy", url)
                env.putIfAbsent("http_proxy", url)
                env.putIfAbsent("NO_PROXY", "localhost,127.0.0.1")
                env.putIfAbsent("no_proxy", "localhost,127.0.0.1")
            }
        }
        runCatching { museCaBundleFile() }.getOrNull()?.let { bundle ->
            MuseCaBundle.resolveEnvValue(env["TBH_CA_CERTIFICATES"], bundle)?.let { v ->
                if (env["TBH_CA_CERTIFICATES"] != v) {
                    log("[muse-auth] CA env TBH_CA_CERTIFICATES=${env["TBH_CA_CERTIFICATES"]} -> $v")
                }
                env["TBH_CA_CERTIFICATES"] = v
            }
            MuseCaBundle.resolveEnvValue(env["SSL_CERT_FILE"], bundle)?.let { v ->
                if (env["SSL_CERT_FILE"] != v) {
                    log("[muse-auth] CA env SSL_CERT_FILE=${env["SSL_CERT_FILE"]} -> $v")
                }
                env["SSL_CERT_FILE"] = v
            }
        }
        env["HOME"] = homeDir.absolutePath
        env["PREFIX"] = runtimeDir.absolutePath
        env["XDG_CONFIG_HOME"] = File(homeDir, ".config").absolutePath
        env["XDG_CACHE_HOME"] = File(homeDir, ".cache").absolutePath
        env["TMPDIR"] = tmpDir.absolutePath
        env["TERM"] = env["TERM"]?.takeIf { it.isNotBlank() } ?: "xterm-256color"
        env["ANDROID_DATA"] = env["ANDROID_DATA"]?.takeIf { it.isNotBlank() } ?: "/data"
        env["RISH_APPLICATION_ID"] = appContext.packageName
        env["SHELL"] = if (bashFile.canExecute()) bashFile.absolutePath else "/system/bin/sh"
        env["CONFIG_SHELL"] = env["SHELL"]!!
        env["ANDROID_STORAGE"] = Environment.getExternalStorageDirectory()?.absolutePath ?: "/sdcard"
        val basePath = System.getenv("PATH") ?: "/system/bin:/system/xbin"
        env["PATH"] = "${binDir.absolutePath}:$basePath"
        GitCredentialAskpassHelper.applyGitAskpassEnv(env, binDir)
        return env
    }

    fun readSettings(): Map<String, Any?> = customizationsOps.readSettings()
    fun writeSettings(patch: Map<String, Any?>) = customizationsOps.writeSettings(patch)

    private fun writeAuthMarker(
        authenticated: Boolean,
        email: String? = null,
        method: String = "oauth-personal",
    ) {
        authMarkerFile.parentFile?.mkdirs()
        if (!authenticated) {
            authMarkerFile.delete()
            return
        }
        val existingEmail = if (email.isNullOrBlank() && authMarkerFile.exists()) {
            runCatching {
                JSONObject(authMarkerFile.readText()).optString("email").takeIf { it.isNotBlank() }
            }.getOrNull()
        } else {
            email
        }
        val obj = JSONObject()
            .put("isAuthenticated", true)
            .put("method", method)
            .put("updatedAt", System.currentTimeMillis())
        if (!existingEmail.isNullOrBlank()) {
            obj.put("email", existingEmail)
        }
        authMarkerFile.writeText(obj.toString(2))
    }

    fun checkAuthStatus(): Map<String, Any?> {
        val geminiDir = File(homeDir, ".gemini")
        val configDir = File(homeDir, ".config")
        val localShareDir = File(homeDir, ".local/share")
        val emailRegex = Regex("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")

        var foundEmail: String? = null
        var hasCreds = false

        if (authMarkerFile.exists()) {
            runCatching {
                val marker = JSONObject(authMarkerFile.readText())
                if (marker.optBoolean("isAuthenticated", false)) {
                    hasCreds = true
                    foundEmail = marker.optString("email").takeIf { it.isNotBlank() }
                }
            }
        }

        for (root in listOf(geminiDir, configDir, localShareDir)) {
            if (!root.exists()) continue
            root.walkTopDown().maxDepth(3).forEach { f ->
                if (!f.isFile || f.length() <= 2 || f.length() > 512 * 1024) return@forEach
                val lower = f.name.lowercase()
                val looksLikeAuth = lower.contains("cred") ||
                    lower.contains("oauth") ||
                    lower.contains("token") ||
                    lower.contains("account") ||
                    lower.contains("auth") ||
                    lower == "antigravity_state.pbtxt"
                if (looksLikeAuth) hasCreds = true
                if (foundEmail == null &&
                    (looksLikeAuth || lower == "settings.json" || lower == "config.json")
                ) {
                    runCatching {
                        val match = emailRegex.find(f.readText())
                        if (match != null && !match.value.endsWith(".example.com")) {
                            foundEmail = match.value
                        }
                    }
                }
            }
        }

        val settings = readSettings()
        val gcp = settings["gcp"] as? JSONObject
        return mapOf(
            "isAuthenticated" to hasCreds,
            "email" to foundEmail,
            "method" to if (gcp != null) "oauth-business" else "oauth-personal",
            "gcpProject" to gcp?.optString("project"),
            "gcpLocation" to gcp?.optString("location"),
        )
    }

    fun refreshOAuthSession(
        force: Boolean = false,
        includeDormantAccounts: Boolean = false,
    ): OAuthTokenManager.RefreshOutcome = synchronized(oauthRefreshLock) {
        val outcome = if (includeDormantAccounts) {
            MultiAccountVault.refreshSavedAccountsKeepAlive(
                homeDir = homeDir,
                accountsDir = accountsDir,
                forceActive = force,
            )
        } else {
            val res = OAuthTokenManager.ensureFreshTokenInHome(
                homeDir = homeDir,
                binaryFile = binaryFile,
                force = force,
            )
            if (res is OAuthTokenManager.RefreshOutcome.Refreshed) {
                MultiAccountVault.syncActiveAccount(homeDir, accountsDir)
            }
            res
        }
        when (outcome) {
            is OAuthTokenManager.RefreshOutcome.Refreshed -> {
                writeAuthMarker(true, email = outcome.email)
                log("Refreshed OAuth token cleanly (${outcome.email ?: "account"})")
            }
            is OAuthTokenManager.RefreshOutcome.PermanentError -> {
                log("Google OAuth refresh rejected (${outcome.errorCode}): ${outcome.description}")
            }
            else -> Unit
        }
        outcome
    }

    fun refreshOAuthSessionStatus(force: Boolean = false): Map<String, Any?> {
        val outcome = refreshOAuthSession(force = force, includeDormantAccounts = true)
        return when (outcome) {
            is OAuthTokenManager.RefreshOutcome.Refreshed -> mapOf(
                "status" to "refreshed",
                "email" to outcome.email,
                "expiresAtMs" to outcome.expiresAtMs,
            )
            OAuthTokenManager.RefreshOutcome.NotNeeded -> mapOf(
                "status" to "fresh",
                "expiresAtMs" to OAuthTokenManager.resolveTokenExpiryMillis(homeDir),
            )
            OAuthTokenManager.RefreshOutcome.NoRefreshToken -> mapOf("status" to "no_refresh_token")
            is OAuthTokenManager.RefreshOutcome.PermanentError -> mapOf(
                "status" to "permanent_error",
                "error" to outcome.errorCode,
                "description" to outcome.description,
            )
            is OAuthTokenManager.RefreshOutcome.TransientError -> mapOf(
                "status" to "transient_error",
                "error" to outcome.detail,
            )
        }
    }

    fun verifyAuth(): Map<String, Any?> {
        refreshOAuthSession()
        val current = checkAuthStatus()
        if (!binaryFile.exists()) return current
        return try {
            val out = runCapture(listOf("models"), null, emptyMap(), 12)
            val lower = out.lowercase()
            val unauth = lower.contains("authentication required") ||
                lower.contains("not signed in") ||
                lower.contains("please sign in")
            val hasModelSlugs = lower.contains("gemini-") ||
                lower.contains("claude-") ||
                lower.contains("orchestrator")
            if (!unauth && hasModelSlugs) {
                val emailMatch = Regex("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}").find(out)
                writeAuthMarker(true, email = emailMatch?.value ?: (current["email"] as? String))
                checkAuthStatus()
            } else {
                current
            }
        } catch (_: Throwable) {
            current
        }
    }

    private fun isGlogBootstrapNoise(line: String): Boolean {
        val t = line.trim()
        return t.startsWith("ERROR: logging before google.Init:") ||
            GLOG_NOISE_REGEX.containsMatchIn(t)
    }

    private fun stripGlogNoise(text: String): String =
        text.lineSequence()
            .filterNot { isGlogBootstrapNoise(it) }
            .joinToString("\n")
            .trim()

    private fun runStdoutPreferringCapture(
        args: List<String>,
        timeoutSeconds: Int,
        extraEnv: Map<String, String> = emptyMap(),
    ): String {
        if (!binaryFile.exists()) return ""
        val pb = ProcessBuilder(listOf(binaryFile.absolutePath) + args)
        pb.directory(workspaceDir)
        pb.environment().putAll(buildEnv(extraEnv))
        pb.redirectErrorStream(false)
        val proc = pb.start()
        val outFuture = executor.submit<String> { readBoundedInput(proc, 2 * 1024 * 1024) }
        val errFuture = executor.submit<String> { readBoundedStream(proc.errorStream, 2 * 1024 * 1024) }
        if (!proc.waitFor(timeoutSeconds.toLong(), TimeUnit.SECONDS)) proc.destroyForcibly()
        val stdout = runCatching { stripGlogNoise(outFuture.get(2, TimeUnit.SECONDS)) }.getOrDefault("")
        if (stdout.isNotBlank()) return stdout
        return runCatching { stripGlogNoise(errFuture.get(2, TimeUnit.SECONDS)) }.getOrDefault("")
    }

    private fun hasQuotaSummary(text: String): Boolean {
        val lower = text.lowercase()
        return lower.contains("remaining_fraction") ||
            (lower.contains("%") &&
                (lower.contains("5-hour") ||
                    lower.contains("5 hour") ||
                    lower.contains("weekly") ||
                    lower.contains("gemini")))
    }

    fun probeUsage(): String = probeUsageWithEnv()

    private fun probeUsageWithEnv(
        extraEnv: Map<String, String> = emptyMap(),
        useInteractiveFallback: Boolean = true,
        includeModels: Boolean = true,
    ): String {
        if (!binaryFile.exists()) return ""
        if (extraEnv.isEmpty()) {
            refreshOAuthSession()
        }

        // Launch models, /usage, and /credits concurrently so cold CLI startups overlap.
        val modelsFut = if (includeModels) {
            executor.submit<String> {
                runCatching { runStdoutPreferringCapture(listOf("models"), 8, extraEnv) }.getOrDefault("")
            }
        } else {
            null
        }
        val usageFut = executor.submit<String> {
            var out = runCatching {
                runStdoutPreferringCapture(listOf("-p", "/usage", "--output-format", "json"), 9, extraEnv)
            }.getOrDefault("")
            if (!out.contains("remaining_fraction") && !out.contains("%")) {
                out = runCatching {
                    runStdoutPreferringCapture(listOf("-p", "/usage", "--output-format", "text"), 7, extraEnv)
                }.getOrDefault("")
            }
            out
        }
        val creditsFut = executor.submit<String> {
            var out = runCatching {
                runStdoutPreferringCapture(listOf("-p", "/credits", "--output-format", "json"), 7, extraEnv)
            }.getOrDefault("")
            if (!out.contains("remaining_credits") && !out.lowercase().contains("credit")) {
                out = runCatching {
                    runStdoutPreferringCapture(listOf("-p", "/credits", "--output-format", "text"), 6, extraEnv)
                }.getOrDefault("")
            }
            out
        }

        val modelsOut = modelsFut?.let { runCatching { it.get(10, TimeUnit.SECONDS) }.getOrDefault("") }.orEmpty()
        val printUsage = runCatching { usageFut.get(17, TimeUnit.SECONDS) }.getOrDefault("")
        val printCredits = runCatching { creditsFut.get(14, TimeUnit.SECONDS) }.getOrDefault("")

        val sb = StringBuilder()
        if (modelsOut.isNotBlank()) sb.append(modelsOut).append("\n")
        if (printUsage.isNotBlank()) sb.append(printUsage).append("\n")
        if (printCredits.isNotBlank()) sb.append(printCredits).append("\n")

        if (!hasQuotaSummary(sb.toString()) && useInteractiveFallback) {
            val interactiveOut = stripGlogNoise(runInteractiveProbe("/usage\n/exit\n", 9, extraEnv))
            if (interactiveOut.isNotBlank()) sb.append(interactiveOut).append("\n")
        }
        return sb.toString().trim()
    }

    /**
     * Probes live usage quotas for every saved account in [MultiAccountVault] concurrently.
     * Dormant accounts are probed in temporary isolated HOME directories so the active account
     * and running chat turns are never disrupted.
     */
    fun probeAllAccountsUsage(): List<Map<String, Any?>> {
        if (!binaryFile.exists()) return emptyList()
        val accounts = MultiAccountVault.listAccounts(
            homeDir = homeDir,
            accountsDir = accountsDir,
        )
        if (accounts.isEmpty()) {
            val raw = probeUsage()
            if (raw.isBlank()) return emptyList()
            return listOf(
                mapOf(
                    "accountId" to "active",
                    "displayName" to "Active Account",
                    "email" to null,
                    "planTier" to "free",
                    "method" to "oauth-personal",
                    "isActive" to true,
                    "rawOutput" to raw,
                    "error" to null,
                ),
            )
        }

        val futures = accounts.map { acct ->
            executor.submit<Map<String, Any?>> {
                accountProbeSemaphore.acquire()
                try {
                val id = acct["id"]?.toString().orEmpty()
                val displayName = acct["displayName"]?.toString() ?: "Google Account"
                val email = acct["email"]?.toString()
                val planTier = acct["planTier"]?.toString() ?: "free"
                val method = acct["method"]?.toString() ?: "oauth-personal"
                val isActive = acct["isActive"] as? Boolean ?: false
                val fileCount = (acct["fileCount"] as? Number)?.toInt() ?: 0

                if (isActive) {
                    val res = runCatching { probeUsage() }
                    return@submit mapOf(
                        "accountId" to id,
                        "displayName" to displayName,
                        "email" to email,
                        "planTier" to planTier,
                        "method" to method,
                        "isActive" to true,
                        "rawOutput" to res.getOrDefault(""),
                        "error" to res.exceptionOrNull()?.message,
                    )
                }

                if (method == "gemini-api-key" && fileCount == 0) {
                    return@submit mapOf(
                        "accountId" to id,
                        "displayName" to displayName,
                        "email" to email,
                        "planTier" to planTier,
                        "method" to method,
                        "isActive" to false,
                        "rawOutput" to "",
                        "error" to "API Key (BYOK) account — no Google OAuth quota pool.",
                    )
                }

                val tempHome = File(tmpDir, "agy-usage-${java.util.UUID.randomUUID().toString().take(8)}")
                try {
                    val prep = MultiAccountVault.prepareIsolatedHomeForAccount(
                        homeDir = homeDir,
                        accountsDir = accountsDir,
                        accountId = id,
                        tempHomeDir = tempHome,
                    )
                    if (prep == null) {
                        return@submit mapOf(
                            "accountId" to id,
                            "displayName" to displayName,
                            "email" to email,
                            "planTier" to planTier,
                            "method" to method,
                            "isActive" to false,
                            "rawOutput" to "",
                            "error" to "Saved credentials missing for $displayName",
                        )
                    }
                    val isoEnv = mapOf(
                        "HOME" to tempHome.absolutePath,
                        "XDG_CONFIG_HOME" to File(tempHome, ".config").absolutePath,
                        "XDG_CACHE_HOME" to File(tempHome, ".cache").absolutePath,
                    )
                    val res = runCatching {
                        probeUsageWithEnv(
                            extraEnv = isoEnv,
                            useInteractiveFallback = true,
                            includeModels = false,
                        )
                    }
                    mapOf(
                        "accountId" to id,
                        "displayName" to displayName,
                        "email" to email,
                        "planTier" to planTier,
                        "method" to method,
                        "isActive" to false,
                        "rawOutput" to res.getOrDefault(""),
                        "error" to res.exceptionOrNull()?.message,
                    )
                } finally {
                    runCatching { tempHome.deleteRecursively() }
                }
                } finally {
                    accountProbeSemaphore.release()
                }
            }
        }

        return futures.mapIndexed { idx, f ->
            runCatching { f.get(28, TimeUnit.SECONDS) }.getOrElse { err ->
                val acct = accounts[idx]
                mapOf(
                    "accountId" to (acct["id"]?.toString().orEmpty()),
                    "displayName" to (acct["displayName"]?.toString() ?: "Google Account"),
                    "email" to acct["email"]?.toString(),
                    "planTier" to (acct["planTier"]?.toString() ?: "free"),
                    "method" to (acct["method"]?.toString() ?: "oauth-personal"),
                    "isActive" to (acct["isActive"] as? Boolean ?: false),
                    "rawOutput" to "",
                    "error" to (err.message ?: "Quota probe timed out"),
                )
            }
        }
    }

    private fun runInteractiveProbe(
        stdinCommands: String,
        timeoutSeconds: Int,
        extraEnv: Map<String, String> = emptyMap(),
    ): String {
        if (!binaryFile.exists()) return ""
        return try {
            val pb = ProcessBuilder(listOf(binaryFile.absolutePath))
            pb.directory(workspaceDir)
            pb.environment().putAll(
                buildEnv(
                    extraEnv + mapOf("COLUMNS" to "120", "LINES" to "40", "TERM" to "xterm-256color"),
                )
            )
            pb.redirectErrorStream(true)
            val proc = pb.start()
            OutputStreamWriter(proc.outputStream).use { writer ->
                writer.write(stdinCommands)
                writer.flush()
            }
            val collected = StringBuilder()
            val streamLock = Any()
            val eof = java.util.concurrent.atomic.AtomicBoolean(false)
            val readerFuture = executor.submit {
                try {
                    BufferedReader(InputStreamReader(proc.inputStream)).use { reader ->
                        val buf = CharArray(1024)
                        while (true) {
                            val n = reader.read(buf)
                            if (n < 0) break
                            synchronized(streamLock) { collected.appendRange(buf, 0, n) }
                        }
                    }
                } catch (_: Throwable) {
                } finally {
                    eof.set(true)
                }
            }
            val deadline = System.currentTimeMillis() + timeoutSeconds * 1000L
            var firstQuotaSeenAt = 0L
            // Only the newly appended suffix is lowercased+scanned per
            // poll (was: whole-buffer copy + lowercase every 100 ms).
            // A 128-char overlap guards markers split across appends.
            var checkedLength = 0
            while (!eof.get() && System.currentTimeMillis() < deadline) {
                val newPiece: String? = synchronized(streamLock) {
                    if (collected.length > checkedLength) {
                        val from = maxOf(0, checkedLength - 128)
                        val piece = collected.substring(from, collected.length)
                        checkedLength = collected.length
                        piece
                    } else {
                        null
                    }
                }
                if (newPiece != null && hasQuotaSummary(newPiece)) {
                    if (firstQuotaSeenAt == 0L) {
                        firstQuotaSeenAt = System.currentTimeMillis()
                    } else if (System.currentTimeMillis() - firstQuotaSeenAt >= 350L) {
                        break
                    }
                }
                Thread.sleep(100)
            }
            if (proc.isAlive) proc.destroyForcibly()
            runCatching { readerFuture.get(500, TimeUnit.MILLISECONDS) }
            synchronized(streamLock) { collected.toString() }
        } catch (_: Throwable) {
            ""
        }
    }

    fun startGoogleLogin(enterprise: Boolean) {
        if (!binaryFile.exists()) {
            emit(mapOf("kind" to "auth_error", "logLine" to "agy binary is not installed"))
            return
        }
        executor.submit {
            try {
                loginProcess?.destroyForcibly()
                val cmd = mutableListOf(binaryFile.absolutePath, "acp", "--login")
                log(if (enterprise) "Starting Gemini Enterprise login…" else "Starting Google Account login via `agy acp --login`…")
                val pb = ProcessBuilder(cmd)
                pb.directory(workspaceDir)
                pb.environment().putAll(buildEnv())
                pb.redirectErrorStream(true)
                val proc = pb.start()
                loginProcess = proc
                loginWriter = OutputStreamWriter(proc.outputStream)

                val reader = BufferedReader(InputStreamReader(proc.inputStream))
                val urlRegex = Regex("https://accounts\\.google\\.com/[^\\s\\)\\]>\"']+")
                val emailRegex = Regex("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
                var capturedEmail: String? = null
                var line: String?
                while (reader.readLine().also { line = it } != null) {
                    val l = line ?: continue
                    log("[auth] $l")
                    urlRegex.find(l)?.value?.let { url ->
                        emit(mapOf("kind" to "auth_oauth_url", "logLine" to url))
                    }
                    if (capturedEmail == null) {
                        val m = emailRegex.find(l)
                        if (m != null && !m.value.endsWith(".example.com")) capturedEmail = m.value
                    }
                }
                val code = proc.waitFor()
                if (code == 0) {
                    writeAuthMarker(
                        authenticated = true,
                        email = capturedEmail,
                        method = if (enterprise) "oauth-business" else "oauth-personal",
                    )
                    emit(mapOf("kind" to "auth_completed"))
                } else {
                    emit(mapOf("kind" to "auth_error", "logLine" to "Login exited with code $code"))
                }
            } catch (t: Throwable) {
                emit(mapOf("kind" to "auth_error", "logLine" to (t.message ?: t.toString())))
            } finally {
                loginProcess = null
                loginWriter = null
            }
        }
    }

    fun submitLoginCode(code: String) {
        executor.submit {
            try {
                loginWriter?.apply {
                    write(code)
                    write("\n")
                    flush()
                }
            } catch (t: Throwable) {
                log("Failed writing auth code: ${t.message}")
            }
        }
    }

    fun logout() {
        acpManager.closeAllLiveWorkers()
        MultiAccountVault.clearActiveAccountOnLogout(homeDir, accountsDir)
        writeAuthMarker(false)
        log("Cleared local cached Google credentials (remote export sessions untouched)")
    }

    fun exportCredentials(
        passphrase: String,
        geminiApiKey: String? = null,
        authProfileJson: String? = null,
        accountId: String? = null,
    ): String {
        val bundle = MultiAccountVault.exportAccount(
            homeDir = homeDir,
            accountsDir = accountsDir,
            accountId = accountId,
            passphrase = passphrase,
            fallbackGeminiApiKey = geminiApiKey,
            fallbackAuthProfileJson = authProfileJson,
        )
        log("Exported encrypted credentials bundle")
        return bundle
    }

    fun importCredentials(
        bundleJson: String,
        passphrase: String,
        activate: Boolean = true,
        currentAuthProfileJson: String? = null,
        currentGeminiApiKey: String? = null,
    ): Map<String, Any?> {
        val res = MultiAccountVault.importEncryptedBundle(
            homeDir = homeDir,
            accountsDir = accountsDir,
            bundleJson = bundleJson,
            passphrase = passphrase,
            activate = activate,
            currentAuthProfileJson = currentAuthProfileJson,
            currentGeminiApiKey = currentGeminiApiKey,
        )
        if (activate) {
            acpManager.closeAllLiveWorkers()
        }
        val count = res["restoredFiles"] ?: 0
        log("Imported encrypted credentials bundle ($count file(s) restored, activate=$activate)")
        return res
    }

    fun listAccounts(
        currentAuthProfileJson: String? = null,
        currentGeminiApiKey: String? = null,
    ): List<Map<String, Any?>> =
        MultiAccountVault.listAccounts(
            homeDir = homeDir,
            accountsDir = accountsDir,
            currentAuthProfileJson = currentAuthProfileJson,
            currentGeminiApiKey = currentGeminiApiKey,
        )

    fun syncActiveAccount(
        authProfileJson: String? = null,
        geminiApiKey: String? = null,
    ): Map<String, Any?>? =
        MultiAccountVault.syncActiveAccount(
            homeDir = homeDir,
            accountsDir = accountsDir,
            authProfileJson = authProfileJson,
            geminiApiKey = geminiApiKey,
        )

    fun switchAccount(
        accountId: String,
        currentAuthProfileJson: String? = null,
        currentGeminiApiKey: String? = null,
    ): Map<String, Any?> {
        val res = MultiAccountVault.switchAccount(
            homeDir = homeDir,
            accountsDir = accountsDir,
            accountId = accountId,
            currentAuthProfileJson = currentAuthProfileJson,
            currentGeminiApiKey = currentGeminiApiKey,
        )
        acpManager.closeAllLiveWorkers()
        val acct = res["account"] as? Map<*, *>
        log("Switched active account to ${acct?.get("displayName") ?: accountId}")
        return res
    }

    fun removeAccount(accountId: String): Map<String, Any?> {
        val res = MultiAccountVault.removeAccount(
            homeDir = homeDir,
            accountsDir = accountsDir,
            accountId = accountId,
        )
        if (res["wasActive"] == true) {
            acpManager.closeAllLiveWorkers()
        }
        log("Removed saved account $accountId")
        return res
    }

    /**
     * Reads a process stream fully (draining past the cap so the
     * child never blocks on a full pipe) but only retains the first
     * [maxChars] — chatty commands can't allocate unbounded strings.
     */
    private fun readBoundedInput(proc: Process, maxChars: Int): String =
        readBoundedStream(proc.inputStream, maxChars)

    private fun readBoundedStream(input: java.io.InputStream, maxChars: Int): String {
        val sb = StringBuilder()
        input.bufferedReader().use { br ->
            val chunk = CharArray(8192)
            var n: Int
            while (br.read(chunk).also { n = it } > 0) {
                if (sb.length < maxChars) {
                    sb.append(chunk, 0, minOf(n, maxChars - sb.length))
                }
            }
        }
        return sb.toString()
    }

    fun runCapture(
        args: List<String>,
        cwd: String?,
        extraEnv: Map<String, String>,
        timeoutSeconds: Int,
    ): String {
        if (!binaryFile.exists()) return ""
        val pb = ProcessBuilder(listOf(binaryFile.absolutePath) + args)
        pb.directory(if (!cwd.isNullOrBlank()) File(cwd) else workspaceDir)
        pb.environment().putAll(buildEnv(extraEnv))
        pb.redirectErrorStream(true)
        val proc = pb.start()
        val readFuture = executor.submit<String> { readBoundedInput(proc, 4 * 1024 * 1024) }
        if (!proc.waitFor(timeoutSeconds.toLong(), TimeUnit.SECONDS)) proc.destroyForcibly()
        return runCatching { readFuture.get(2, TimeUnit.SECONDS) }.getOrDefault("")
    }

    fun runHeadlessPrompt(prompt: String, modelId: String?, cwd: String?): Pair<Int, String> {
        if (!binaryFile.exists()) return 127 to "agy not installed"
        val cmd = mutableListOf(binaryFile.absolutePath, "-p", prompt, "--output-format", "text")
        if (!modelId.isNullOrBlank()) cmd.addAll(listOf("--model", modelId))
        val dir = if (!cwd.isNullOrBlank()) File(cwd) else workspaceDir
        return runCapturedArgs(cmd, dir, emptyMap(), 120)
    }

    fun runShell(command: String, cwd: String?): String {
        val env = buildEnv()
        val shell = if (bashFile.canExecute()) bashFile.absolutePath else "/system/bin/sh"
        val pb = ProcessBuilder(shell, "-c", command)
        val dir = if (!cwd.isNullOrBlank()) File(cwd) else workspaceDir
        if (!dir.exists()) dir.mkdirs()
        pb.directory(dir)
        pb.environment().putAll(env)
        pb.redirectErrorStream(true)
        val proc = pb.start()
        val readFuture = executor.submit<String> { readBoundedInput(proc, 4 * 1024 * 1024) }
        if (!proc.waitFor(30, TimeUnit.SECONDS)) proc.destroyForcibly()
        return runCatching { readFuture.get(2, TimeUnit.SECONDS) }.getOrDefault("")
    }

    private fun resolveExecutable(cmd: String): String {
        if (cmd.contains('/')) return cmd
        val inBin = File(binDir, cmd)
        if (inBin.canExecute()) return inBin.absolutePath
        if (cmd == "git") {
            val optGit = File(runtimeDir, "opt/git/data/data/com.termux/files/usr/bin/git")
            if (optGit.canExecute()) return optGit.absolutePath
        }
        return cmd
    }

    private fun runCapturedArgs(
        args: List<String>,
        cwd: File,
        extraEnv: Map<String, String> = emptyMap(),
        timeoutSeconds: Long = 30,
    ): Pair<Int, String> {
        if (args.isEmpty()) return 1 to ""
        if (!cwd.exists() || !cwd.isDirectory) return 1 to ""
        val resolvedCmd = resolveExecutable(args.first())
        val effectiveArgs = listOf(resolvedCmd) + args.drop(1)
        return try {
            val pb = ProcessBuilder(effectiveArgs)
            pb.directory(cwd)
            val env = buildEnv(extraEnv).toMutableMap()
            if (args.first() == "git" && resolvedCmd.contains("/opt/git/")) {
                val usr = File(runtimeDir, "opt/git/data/data/com.termux/files/usr")
                val ld = env["LD_LIBRARY_PATH"].orEmpty()
                val usrLib = File(usr, "lib").absolutePath
                env["LD_LIBRARY_PATH"] = if (ld.isBlank()) usrLib else "$usrLib:$ld"
                env.putIfAbsent("GIT_EXEC_PATH", File(usr, "libexec/git-core").absolutePath)
                env.putIfAbsent("GIT_TEMPLATE_DIR", File(usr, "share/git-core/templates").absolutePath)
                env.putIfAbsent("GIT_CONFIG_NOSYSTEM", "1")
                env.putIfAbsent("GIT_ATTR_NOSYSTEM", "1")
            }
            pb.environment().putAll(env)
            pb.redirectErrorStream(true)
            val proc = pb.start()
            val readFuture = executor.submit<String> {
                readBoundedInput(proc, 4 * 1024 * 1024)
            }
            val finished = proc.waitFor(timeoutSeconds, TimeUnit.SECONDS)
            val code = if (finished) proc.exitValue() else {
                proc.destroyForcibly()
                124
            }
            val out = runCatching { readFuture.get(2, TimeUnit.SECONDS) }.getOrDefault("")
            code to out
        } catch (t: Throwable) {
            127 to (t.message ?: t.toString())
        }
    }

    fun startTerminalSession(sessionId: String, cwd: String?, cols: Int = 80, rows: Int = 24) =
        terminalManager.startSession(sessionId, cwd, cols, rows)

    fun resizeTerminalSession(sessionId: String, cols: Int, rows: Int): Boolean =
        terminalManager.resizeSession(sessionId, cols, rows)

    fun writeTerminalInput(sessionId: String, input: String): Boolean =
        terminalManager.writeInput(sessionId, input)

    fun closeTerminalSession(sessionId: String) =
        terminalManager.closeSession(sessionId)

    fun diagnoseRuntime(): Map<String, Any?> {
        ensureShellToolchain(force = true)
        val env = buildEnv()
        val bashWorks = runCatching {
            runShell(
                "for t in bash ls find grep sed awk; do p=\$(command -v \"\$t\" 2>/dev/null || true); echo \"\$t: \${p:-MISSING}\"; done",
                null,
            ).trim()
        }.getOrElse { "error: ${it.message}" }
        val storageProbe = if (hasStorageAccess()) {
            runCatching { runShell("ls -la /sdcard/Download 2>&1 | /system/bin/head -n 10", null).trim() }
                .getOrElse { "error: ${it.message}" }
        } else {
            "All Files Access not granted"
        }
        val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val batteryExempt = pm?.isIgnoringBatteryOptimizations(appContext.packageName) ?: false
        return mapOf(
            "agyExists" to (binaryFile.exists() && binaryFile.canExecute()),
            "bashPath" to bashFile.absolutePath,
            "bashExecutable" to bashFile.canExecute(),
            "bashHealthy" to bashHealthy,
            "ptyHostExecutable" to ptyHostFile.canExecute(),
            "busyboxExecutable" to File(binDir, "busybox").canExecute(),
            "busyboxHealthy" to busyboxHealthy,
            "allFilesAccess" to hasStorageAccess(),
            "batteryOptimizationExempt" to batteryExempt,
            "shizukuAvailable" to io.github.dwicao.antigravity_go.phone.DeviceGatewayHelper.isShizukuAvailable(appContext),
            "safeState" to safeState.wire,
            "networkBlocked" to networkBlocked,
            "lastFailure" to lastFailure?.toMap(),
            "tmpDir" to env["TMPDIR"],
            "shellProbe" to bashWorks,
            "downloadProbe" to storageProbe,
        )
    }

    private fun hasStorageAccess(): Boolean {
        return if (Build.VERSION.SDK_INT >= 30) {
            Environment.isExternalStorageManager()
        } else {
            appContext.checkSelfPermission(android.Manifest.permission.READ_EXTERNAL_STORAGE) ==
                android.content.pm.PackageManager.PERMISSION_GRANTED &&
                appContext.checkSelfPermission(android.Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
                android.content.pm.PackageManager.PERMISSION_GRANTED
        }
    }

    private fun defaultExtraDirs(requested: List<String>): List<String> {
        val out = LinkedHashSet<String>()
        val seenCanonical = HashSet<String>()
        fun addUnique(raw: String) {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return
            val canonical = runCatching { File(trimmed).canonicalPath }.getOrDefault(trimmed)
            if (seenCanonical.add(canonical)) {
                out.add(trimmed)
            }
        }
        for (d in requested) addUnique(d)
        if (hasStorageAccess()) {
            val ext = Environment.getExternalStorageDirectory()?.absolutePath ?: "/storage/emulated/0"
            addUnique(ext)
            addUnique("/sdcard")
        }
        return out.toList()
    }

    fun setGuardrailsEnabled(enabled: Boolean) {
        CommandSafetyGuard.enabled = enabled
    }

    fun setToolVariablesEnabled(enabled: Boolean) {
        SessionVariableStore.enabled = enabled
    }

    fun setPhoneMcpMinimalMode(minimal: Boolean) {
        PhoneControlCoordinator.minimalCodingMcp = minimal
        SessionVariableStore.compactPreviewMode = minimal
    }

    fun prewarmAcpWorker(
        cwd: String? = null,
        extraDirs: List<String> = emptyList(),
        skipPermissions: Boolean = true,
        agent: String? = null,
    ) {
        if (!binaryFile.exists() || !binaryFile.canExecute()) return
        refreshOAuthSession()
        val dir = if (!cwd.isNullOrBlank() && File(cwd).isDirectory) File(cwd) else workspaceDir
        if (!dir.exists()) runCatching { dir.mkdirs() }
        acpManager.prewarm(
            binaryPath = binaryFile.absolutePath,
            cwd = dir,
            env = buildEnv(),
            extraDirs = defaultExtraDirs(extraDirs),
            skipPermissions = skipPermissions,
            agent = agent?.takeIf { it.isNotBlank() },
            clientVersion = appVersionName(),
            onAuthenticated = {
                if (!authMarkerFile.exists()) {
                    writeAuthMarker(true)
                    emit(mapOf("kind" to "auth_completed"))
                }
            },
        )
    }

    private fun appVersionName(): String = runCatching {
        appContext.packageManager.getPackageInfo(appContext.packageName, 0).versionName ?: "1.0.32"
    }.getOrDefault("1.0.32")

    private data class PreparedTurnSetup(
        val effectiveCwd: File,
        val mergedDirs: List<String>,
        val safeCliMode: String?,
        val env: Map<String, String>,
    )

    private fun prepareTurnSetup(
        cwd: String?,
        extraDirs: List<String>,
        mode: String?,
        skipPermissions: Boolean,
        safeMode: Boolean,
        allowNonWorkspaceAccess: Boolean,
        geminiApiKey: String?,
    ): PreparedTurnSetup {
        refreshOAuthSession()
        val storageGranted = hasStorageAccess()
        val storageEnabled = allowNonWorkspaceAccess && storageGranted
        if (!safeMode) {
            customizationsOps.syncManagedGeminiMd(allowStorage = storageEnabled)
        }
        customizationsOps.syncPhoneMcpRegistration()
        customizationsOps.syncConcatMcpRegistration()
        try {
            val currentSettings = readSettings()
            val patch = mutableMapOf<String, Any?>("allowNonWorkspaceAccess" to storageEnabled)
            if (skipPermissions) {
                patch["toolPermission"] = "always-proceed"
                patch["permissions"] = mapOf(
                    "allow" to listOf("command(*)", "read_file(*)", "write_file(*)"),
                )
            } else {
                val curPerm = currentSettings["toolPermission"]?.toString()
                if (curPerm == "auto" || curPerm == "always-proceed") {
                    patch["toolPermission"] = "default"
                }
                if (currentSettings.containsKey("permissions")) {
                    patch["permissions"] = null
                }
            }
            writeSettings(patch)
        } catch (_: Throwable) {}

        val effectiveCwd = if (!cwd.isNullOrBlank()) File(cwd) else workspaceDir
        if (!effectiveCwd.exists()) runCatching { effectiveCwd.mkdirs() }
        val mergedDirs = defaultExtraDirs(extraDirs)
        val safeCliMode = when (mode?.lowercase()?.trim()) {
            null, "", "auto" -> if (skipPermissions) null else "default"
            else -> mode
        }
        val extraEnv = mutableMapOf<String, String>()
        if (!geminiApiKey.isNullOrBlank()) {
            extraEnv["GEMINI_API_KEY"] = geminiApiKey
        }
        return PreparedTurnSetup(
            effectiveCwd = effectiveCwd,
            mergedDirs = mergedDirs,
            safeCliMode = safeCliMode,
            env = buildEnv(extraEnv),
        )
    }

    fun startTurn(
        turnId: String,
        prompt: String,
        cwd: String?,
        extraDirs: List<String>,
        conversationId: String?,
        model: String?,
        effort: String?,
        mode: String?,
        skipPermissions: Boolean,
        allowNonWorkspaceAccess: Boolean,
        useAcp: Boolean,
        geminiApiKey: String?,
        agent: String? = null,
        printTimeoutSeconds: Int? = null,
        disableSlashCommands: Boolean = false,
        continueLast: Boolean = false,
        remoteAgent: String? = null,
        attachments: List<String> = emptyList(),
    ) {
        if (!binaryFile.exists()) {
            emit(mapOf("kind" to "turn_exit", "turnId" to turnId, "exitCode" to 127))
            return
        }

        cancelledTurns.remove(turnId)
        turnStartedAt[turnId] = System.currentTimeMillis()
        turnReceivedOutput[turnId] = false
        synchronized(runTail) { runTail.clear() }
        AgyService.refreshWakeLock(appContext)
        if (AgyService.running) {
            AgyService.updateTurnStatus(appContext, "Agent thinking…")
        }

        val useAcpForTurn = useAcp &&
            printTimeoutSeconds == null &&
            !disableSlashCommands &&
            !continueLast &&
            remoteAgent.isNullOrBlank()

        if (useAcpForTurn) {
            executor.submit {
                val setup = prepareTurnSetup(
                    cwd = cwd,
                    extraDirs = extraDirs,
                    mode = mode,
                    skipPermissions = skipPermissions,
                    safeMode = safeMode,
                    allowNonWorkspaceAccess = allowNonWorkspaceAccess,
                    geminiApiKey = geminiApiKey,
                )
                acpManager.startTurn(
                    turnId = turnId,
                    binaryPath = binaryFile.absolutePath,
                    cwd = setup.effectiveCwd,
                    env = setup.env,
                    prompt = prompt,
                    extraDirs = setup.mergedDirs,
                    existingSessionId = conversationId,
                    modelId = model,
                    effort = effort,
                    modeCli = setup.safeCliMode,
                    skipPermissions = skipPermissions,
                    agent = agent?.takeIf { it.isNotBlank() },
                    attachments = attachments,
                    clientVersion = appVersionName(),
                    onAuthenticated = {
                        if (!authMarkerFile.exists()) {
                            writeAuthMarker(true)
                            emit(mapOf("kind" to "auth_completed"))
                        }
                    },
                )
            }
            return
        }

        executor.submit {
            val setup = prepareTurnSetup(
                cwd = cwd,
                extraDirs = extraDirs,
                mode = mode,
                skipPermissions = skipPermissions,
                safeMode = safeMode,
                allowNonWorkspaceAccess = allowNonWorkspaceAccess,
                geminiApiKey = geminiApiKey,
            )
            try {
                val cmd = mutableListOf(
                    binaryFile.absolutePath,
                    "-p",
                    prompt,
                    "--output-format",
                    "stream-json",
                )
                for (dir in setup.mergedDirs) {
                    if (File(dir).exists()) cmd.addAll(listOf("--add-dir", dir))
                }
                if (!setup.safeCliMode.isNullOrBlank()) cmd.addAll(listOf("--mode", setup.safeCliMode))
                if (!model.isNullOrBlank()) cmd.addAll(listOf("--model", model))
                if (!effort.isNullOrBlank() && !(model?.lowercase()?.contains("orchestrator") == true)) {
                    cmd.addAll(listOf("--effort", effort))
                }
                if (!conversationId.isNullOrBlank()) cmd.addAll(listOf("--conversation", conversationId))
                if (!agent.isNullOrBlank()) cmd.addAll(listOf("--agent", agent))
                if (printTimeoutSeconds != null && printTimeoutSeconds > 0) {
                    cmd.addAll(listOf("--print-timeout", printTimeoutSeconds.toString()))
                }
                if (disableSlashCommands) cmd.add("--disable-slash-commands")
                if (continueLast) cmd.add("--continue")
                if (!remoteAgent.isNullOrBlank()) cmd.addAll(listOf("--remote-agent", remoteAgent))
                if (skipPermissions) cmd.add("--dangerously-skip-permissions")

                val pb = ProcessBuilder(cmd)
                pb.directory(setup.effectiveCwd)
                pb.environment().putAll(setup.env)
                val proc = pb.start()
                activeTurns[turnId] = proc
                nonAcpTurnMeta[turnId] = Pair(
                    AcpSessionManager.summarizeCommand(prompt, maxLen = 64),
                    System.currentTimeMillis(),
                )
                emitBackgroundTasks()

                val errFuture = executor.submit {
                    val redactor = LogRedactor()
                    BufferedReader(InputStreamReader(proc.errorStream)).use { errReader ->
                        var errLine: String?
                        while (errReader.readLine().also { errLine = it } != null) {
                            val rawErr = errLine ?: ""
                            if (isGlogBootstrapNoise(rawErr)) continue
                            handleAcpOrProcessEvent(
                                mapOf(
                                    "kind" to "turn_stderr",
                                    "turnId" to turnId,
                                    "stderrLine" to redactor.line(rawErr),
                                )
                            )
                        }
                    }
                }

                BufferedReader(InputStreamReader(proc.inputStream)).use { outReader ->
                    var outLine: String?
                    while (outReader.readLine().also { outLine = it } != null) {
                        handleAcpOrProcessEvent(
                            mapOf(
                                "kind" to "turn_stdout",
                                "turnId" to turnId,
                                "stdoutLine" to (outLine ?: ""),
                            )
                        )
                    }
                }

                runCatching { errFuture.get(5, TimeUnit.SECONDS) }
                val code = proc.waitFor()
                if (code == 0 && !authMarkerFile.exists()) {
                    writeAuthMarker(true)
                    emit(mapOf("kind" to "auth_completed"))
                }
                handleAcpOrProcessEvent(mapOf("kind" to "turn_exit", "turnId" to turnId, "exitCode" to code))
            } catch (t: Throwable) {
                handleAcpOrProcessEvent(
                    mapOf(
                        "kind" to "turn_stderr",
                        "turnId" to turnId,
                        "stderrLine" to (t.message ?: t.toString()),
                    )
                )
                handleAcpOrProcessEvent(mapOf("kind" to "turn_exit", "turnId" to turnId, "exitCode" to 1))
            } finally {
                activeTurns.remove(turnId)?.let { p ->
                    if (p.isAlive) runCatching { p.destroyForcibly() }
                }
                nonAcpTurnMeta.remove(turnId)
                emitBackgroundTasks()
            }
        }
    }

    fun respondPermission(turnId: String, requestId: Any, optionId: String) =
        acpManager.respondToPermission(turnId, requestId, optionId)

    fun handleNotificationPermissionAction(
        turnId: String,
        requestId: Any,
        optionId: String,
        approved: Boolean,
        comment: String? = null,
    ) {
        acpManager.respondToPermission(turnId, requestId, optionId)
        emit(
            mapOf(
                "kind" to "notification_permission_action",
                "turnId" to turnId,
                "requestId" to requestId.toString(),
                "optionId" to optionId,
                "approved" to approved,
                "comment" to comment,
            )
        )
    }

    fun handleNotificationCancelTurn(turnId: String, subagentId: String) {
        if (turnId.isNotBlank()) {
            cancelTurn(turnId)
        }
        emit(
            mapOf(
                "kind" to "notification_cancel_turn",
                "turnId" to turnId,
                "subagentId" to subagentId,
            )
        )
    }

    fun setLifecycleHooks(rawJson: String) {
        LifecycleHooksManager.updateFromJson(rawJson)
    }

    fun revertPatch(cwd: String?, patchText: String): Map<String, Any?> =
        workspaceOps.revertPatch(cwd, patchText)

    fun cancelTurn(turnId: String) {
        cancelledTurns.add(turnId)
        acpManager.cancel(turnId)
        activeTurns.remove(turnId)?.destroyForcibly()
        nonAcpTurnMeta.remove(turnId)
        museTurns.remove(turnId)?.cancel()
        museTurnMeta.remove(turnId)
        emitBackgroundTasks()
    }

    fun closeSessionWorker(sessionId: String): Boolean = acpManager.closeWorker(sessionId)

    fun writeTextFile(path: String, content: String): Boolean = workspaceOps.writeTextFile(path, content)
    fun listCustomizations(cwd: String?): List<Map<String, Any?>> = customizationsOps.listCustomizations(cwd)
    fun createSkill(
        name: String,
        description: String,
        scope: String,
        cwd: String?,
        content: String? = null,
    ): String = customizationsOps.createSkill(name, description, scope, cwd, content)
    fun addHttpMcpServer(name: String, url: String, authHeader: String? = null): Boolean =
        customizationsOps.addHttpMcpServer(name, url, authHeader)
    fun gitDiff(cwd: String?): Map<String, String> = workspaceOps.gitDiff(cwd)
    fun gitCommitAndPush(cwd: String?, message: String, stageAll: Boolean, push: Boolean): Map<String, Any?> =
        workspaceOps.gitCommitAndPush(cwd, message, stageAll, push)
    fun listWorkspace(path: String?): List<Map<String, String>> = workspaceOps.listWorkspace(path)
    fun readFile(path: String): String = workspaceOps.readFile(path)
    fun createDirectory(path: String): Boolean = workspaceOps.createDirectory(path)
    fun deleteWorkspaceEntry(path: String): Boolean = workspaceOps.deleteWorkspaceEntry(path)
    fun createCheckpoint(cwd: String?): Map<String, Any?> = workspaceOps.createCheckpoint(cwd)
    fun restoreCheckpoint(cwd: String?, ref: String): Map<String, Any?> = workspaceOps.restoreCheckpoint(cwd, ref)
    fun initHarnessFiles(cwd: String?, featureJson: String, progressTxt: String): Map<String, Any?> =
        workspaceOps.initHarnessFiles(cwd, featureJson, progressTxt)
    fun readHarnessFiles(cwd: String?): Map<String, Any?> = workspaceOps.readHarnessFiles(cwd)
    fun writeHarnessFile(cwd: String?, relativeName: String, content: String): Boolean =
        workspaceOps.writeHarnessFile(cwd, relativeName, content)

    // ------------------------------------------------------------------
    // Muse Code (`muse`) subscription backend
    // ------------------------------------------------------------------

    private fun writeMuseAuthMarker(authenticated: Boolean, email: String? = null, method: String = "muse-subscription") {
        museAuthMarkerFile.parentFile?.mkdirs()
        if (!authenticated) {
            museAuthMarkerFile.delete()
            return
        }
        val obj = JSONObject()
            .put("isAuthenticated", true)
            .put("method", method)
            .put("updatedAt", System.currentTimeMillis())
        if (!email.isNullOrBlank()) obj.put("email", email)
        museAuthMarkerFile.writeText(obj.toString(2))
    }

    fun museStatus(): Map<String, Any?> {
        val bin = museBinaryFile
        val installed = MuseRuntime.isInstalled(binDir)
        val env = buildEnv()
        val version = if (installed) {
            versionFileText(File(binDir, "muse-version.txt"))
                ?: MuseRuntime.version(bin, homeDir, env)
        } else {
            null
        }
        val phase = when {
            museInstallPhase == "installing" -> "installing"
            installed -> "ready"
            museInstallError != null -> "error"
            else -> "uninstalled"
        }
        return mapOf(
            "installed" to installed,
            "binaryPath" to if (bin.exists()) bin.absolutePath else null,
            "museVersion" to version,
            "workspaceRoot" to workspaceDir.absolutePath,
            "phase" to phase,
            "installProgress" to museInstallProgress,
            "statusMessage" to museInstallMessage,
            "errorMessage" to museInstallError,
        )
    }

    private fun versionFileText(f: File): String? =
        runCatching { f.readText().trim().takeIf { it.isNotEmpty() } }.getOrNull()

    private fun emitMuseStatus() {
        emit(mapOf("kind" to "muse_status", "museStatus" to museStatus()))
    }

    fun installMuse(channel: String? = null) {
        if (museInstallPhase == "installing") return
        museInstallPhase = "installing"
        museInstallProgress = 0.0
        museInstallError = null
        museInstallMessage = "Installing Muse Code CLI…"
        emitMuseStatus()

        executor.submit {
            try {
                val res = MuseInstaller.install(
                    binDir = binDir,
                    abis = android.os.Build.SUPPORTED_ABIS,
                    channel = channel,
                ) { prog, msg ->
                    museInstallProgress = prog
                    museInstallMessage = msg
                    log(msg)
                    emitMuseStatus()
                }
                val caStatus = museCaBundleStatus()
                log("Muse CA bundle: ${caStatus["certCount"]} certs at ${caStatus["path"]} ${caStatus["error"] ?: ""}")
                // Sanity: the installed binary must execute (`--version`).
                val probe = MuseRuntime.version(res.binaryFile, homeDir, buildEnv())
                museInstallPhase = "ready"
                museInstallProgress = 1.0
                museInstallMessage = if (probe != null) {
                    "Installed muse ${res.version} (probe: $probe)"
                } else {
                    "Installed muse ${res.version} (probe inconclusive — binary may not execute on this device)"
                }
                log(museInstallMessage)
                emitMuseStatus()
            } catch (t: Throwable) {
                museInstallPhase = "error"
                museInstallError = t.message ?: t.toString()
                museInstallMessage = "Muse install failed"
                log("Muse install error: $museInstallError")
                emitMuseStatus()
            }
        }
    }

    fun museCheckAuthStatus(metaApiKey: String? = null): Map<String, Any?> {
        val env = buildEnv()
        val res = MuseRuntime.checkAuthStatus(homeDir, env, metaApiKey).toMutableMap()
        if (res["isAuthenticated"] != true && museAuthMarkerFile.exists()) {
            runCatching {
                val marker = JSONObject(museAuthMarkerFile.readText())
                if (marker.optBoolean("isAuthenticated", false)) {
                    res["isAuthenticated"] = true
                    res["email"] = res["email"]
                        ?: marker.optString("email").takeIf { it.isNotBlank() }
                    res["method"] = res["method"] ?: marker.optString("method").takeIf { it.isNotBlank() }
                        ?: "muse-subscription"
                }
            }
        }
        val bin = museBinaryFile
        if (bin.canExecute()) {
            res["cliVersion"] = MuseRuntime.version(bin, homeDir, env)
        }
        return res
    }

    fun museVerifyAuth(metaApiKey: String? = null): Map<String, Any?> {
        val env = buildEnv()
        val bin = museBinaryFile
        val verified = MuseRuntime.verifyAuth(bin, workspaceDir, env, metaApiKey).toMutableMap()
        if (bin.canExecute()) {
            verified["cliVersion"] = MuseRuntime.version(bin, homeDir, env)
        }
        if (verified["isAuthenticated"] == true) {
            writeMuseAuthMarker(
                true,
                email = verified["email"] as? String,
                method = (verified["method"] as? String) ?: "muse-subscription",
            )
        }
        return verified
    }

    fun museProbeUsage(metaApiKey: String? = null): Map<String, Any?> {
        val env = buildEnv()
        val raw = MuseRuntime.probeUsage(museBinaryFile, workspaceDir, env, metaApiKey)
        val parsed = MuseRuntime.parseUsageToMap(raw)
        return mapOf(
            "fiveHourPct" to parsed["fiveHourPct"],
            "weeklyPct" to parsed["weeklyPct"],
            "rawOutput" to raw,
        )
    }

    private val museUrlRegex = Regex("https://[^\\s\\)\\]>\"']+")

    /**
     * Verbose preflight for `muse login`: verifies the binary actually executes
     * (`--version`), HOME/config writability, and network reachability before
     * attempting the interactive browser flow. Every check is logged so a
     * failure is diagnosable from the runtime logs alone.
     */
    fun museNetworkDiag(): Map<String, Any?> = MuseNetworkDiag.diagnose()
    /**
     * Captures a filesystem snapshot relevant to `muse` agent-definition
     * loading: the requested workspace (readable? writable? listable?
     * canonical path? symlink?), plus the HOME tree muse needs
     * (~/.config/muse, ~/.local/share/muse) and TMPDIR. Attached to turn
     * failures so an `IoError` can be diagnosed from logs, not guessed.
     */
    fun museFsSnapshot(workspace: File): Map<String, Any?> {
        fun snapDir(label: String, dir: File, depth: Int = 1): Map<String, Any?> {
            val m = LinkedHashMap<String, Any?>()
            m["path"] = dir.absolutePath
            m["exists"] = dir.exists()
            m["isDir"] = dir.isDirectory
            m["canRead"] = runCatching { dir.canRead() }.getOrDefault(false)
            m["canWrite"] = runCatching { dir.canWrite() }.getOrDefault(false)
            m["isSymlink"] = runCatching {
                java.nio.file.Files.isSymbolicLink(dir.toPath())
            }.getOrDefault(false)
            m["canonical"] = runCatching { dir.canonicalPath }.getOrDefault("?")
            m["entries"] = runCatching {
                dir.listFiles()?.take(12)?.map {
                    (if (it.isDirectory) "d:" else if (java.nio.file.Files.isSymbolicLink(it.toPath())) "l:" else "f:") + it.name
                }
            }.getOrDefault(null)
            if (depth > 0) {
                m["children"] = runCatching {
                    dir.listFiles()
                        ?.filter { it.isDirectory && !java.nio.file.Files.isSymbolicLink(it.toPath()) }
                        ?.take(4)
                        ?.associate { it.name to snapDir(it.name, it, depth - 1) }
                }.getOrDefault(null)
            }
            m["label"] = label
            return m
        }
        val home = homeDir
        return mapOf(
            "workspace" to snapDir("workspace", workspace, 1),
            "workspaceParent" to snapDir("workspaceParent", workspace.parentFile ?: workspace, 0),
            "home" to snapDir("home", home, 1),
            "museConfig" to snapDir("museConfig", File(home, ".config/muse"), 1),
            "museData" to snapDir("museData", File(home, ".local/share/muse"), 1),
            "tmpDir" to snapDir("tmpDir", tmpDir, 0),
            "tmpWritableProbe" to runCatching {
                val probe = File(tmpDir, ".muse-write-probe")
                probe.writeText("ok")
                val ok = probe.exists()
                probe.delete()
                ok
            }.getOrDefault(false),
        )
    }


    private fun museConfigDir(): File =
        File(homeDir, ".config/muse").apply { mkdirs() }

    /** Lazily (re)builds the PEM CA bundle; safe to call on every turn. */
    fun museCaBundleFile(): File {
        return try {
            MuseCaBundle.ensureBundle(museConfigDir()).file
        } catch (t: Throwable) {
            log("[muse-auth] CA bundle build failed: ${t.message ?: t.toString()}")
            File(museConfigDir(), MuseCaBundle.BUNDLE_NAME)
        }
    }

    fun museCaBundleStatus(): Map<String, Any?> {
        return try {
            val res = MuseCaBundle.ensureBundle(museConfigDir())
            mapOf(
                "path" to res.file.absolutePath,
                "certCount" to res.certCount,
                "size" to res.file.length(),
                "regenerated" to res.regenerated,
                "systemDirs" to MuseCaBundle.systemCaDirs().map { it.absolutePath },
            )
        } catch (t: Throwable) {
            mapOf("error" to (t.message ?: t.toString()))
        }
    }

    fun museLoginPreflight(): Map<String, Any?> {
        val bin = museBinaryFile
        val report = LinkedHashMap<String, Any?>()
        report["binaryPath"] = if (bin.exists()) bin.absolutePath else null
        report["binaryExists"] = bin.exists()
        report["binaryExecutable"] = bin.canExecute()
        report["binarySize"] = if (bin.exists()) bin.length() else 0L
        val home = homeDir
        report["homeDir"] = home.absolutePath
        report["homeWritable"] = try {
            home.mkdirs()
            val probe = File(home, ".muse-write-probe")
            probe.writeText("ok")
            val ok = probe.exists()
            probe.delete()
            ok
        } catch (t: Throwable) {
            report["homeWriteError"] = (t.message ?: t.toString())
            false
        }
        val env = buildEnv()
        var versionOut = ""
        var versionCode = -1
        if (bin.canExecute()) {
            try {
                val pb = ProcessBuilder(listOf(bin.absolutePath, "--version"))
                pb.directory(workspaceDir)
                pb.environment().putAll(env)
                pb.redirectErrorStream(true)
                val proc = pb.start()
                val finished = proc.waitFor(20, java.util.concurrent.TimeUnit.SECONDS)
                versionOut = try {
                    proc.inputStream.bufferedReader().readText()
                } catch (_: Throwable) {
                    ""
                }.trim().take(2000)
                versionCode = if (finished) proc.exitValue() else {
                    proc.destroyForcibly()
                    124
                }
            } catch (t: Throwable) {
                versionOut = (t.message ?: t.toString()).take(500)
            }
        }
        report["versionExitCode"] = versionCode
        report["versionOutput"] = versionOut
        report["versionOk"] = versionCode == 0 && versionOut.isNotBlank()
        var netOk = false
        var netDetail = ""
        try {
            val conn = (java.net.URL(MuseInstaller.channelUrl()).openConnection() as java.net.HttpURLConnection).apply {
                connectTimeout = 10_000
                readTimeout = 10_000
                setRequestProperty("User-Agent", "muse-code/launcher-4")
            }
            try {
                val code = conn.responseCode
                netOk = code in 200..299
                netDetail = "HTTP $code ${MuseInstaller.channelUrl()}"
            } finally {
                conn.disconnect()
            }
        } catch (t: Throwable) {
            netDetail = (t.message ?: t.toString()).take(300)
        }
        val proxyPort = runCatching { MuseLocalProxy.ensureStarted() }.getOrDefault(-1)
        report["proxyPort"] = proxyPort
        report["proxyError"] = MuseLocalProxy.lastError
        report["proxyOk"] = proxyPort > 0
        report["networkOk"] = netOk
        report["networkDetail"] = netDetail
        val caStatus = museCaBundleStatus()
        report["caBundlePath"] = caStatus["path"]
        report["caBundleCerts"] = caStatus["certCount"]
        report["caBundleError"] = caStatus["error"]
        report["caBundleOk"] = (caStatus["certCount"] as? Number)?.toInt()?.let { it > 0 } ?: false
        val resolv = MuseNetworkDiag.resolvConfStatus()
        log("[muse-auth] preflight: resolv.conf path=${resolv["path"]} readable=${resolv["readable"]} nameservers=${resolv["nameservers"]}")
        log("[muse-auth] preflight: CA bundle path=${caStatus["path"]} certs=${caStatus["certCount"]} error=${caStatus["error"]}")
        report["recommendation"] = when {
            !bin.canExecute() -> "Install the muse binary first (Settings → Muse Code Subscription → Install)."
            !(report["versionOk"] as Boolean) -> "The muse binary exists but does not execute (exit=$versionCode). Reinstall it; output: $versionOut"
            !netOk -> "No network to api.meta.ai ($netDetail). Check connectivity/VPN, then retry."
            else -> "Ready for `muse login`. NOTE: Meta's browser sign-in needs an interactive terminal — if background login fails, use the in-app Terminal instead."
        }
        return report
    }

    /**
     * Builds the verbose, actionable error message for a failed `muse login`,
     * including stdout/stderr tails and a next-step hint matched on patterns.
     */
    fun buildMuseLoginError(
        code: Int,
        stdoutTail: List<String>,
        stderrTail: List<String>,
        timedOut: Boolean,
    ): String {
        val combined = (stdoutTail + stderrTail).joinToString("\n")
        val lower = combined.lowercase()
        val hint = when {
            timedOut -> "Timed out after 180s waiting for the interactive browser approval. `muse login` needs a browser + TTY: open the in-app Terminal and run `muse login` there instead."
            lower.contains("already") && lower.contains("log") -> "Meta reports an existing session — tap Verify to confirm, or run `muse logout` in the terminal first."
            lower.contains("browser") || lower.contains("tty") || lower.contains("terminal") || lower.contains("interactive") -> "The CLI needs an interactive browser/terminal it cannot open in the background. Open the in-app Terminal and run `muse login` there."
            lower.contains("network") || lower.contains("econn") || lower.contains("timeout") || lower.contains("dns") || lower.contains("enotfound") || lower.contains("socket") -> "Network error reaching Meta. Check connectivity/VPN and retry."
            lower.contains("device flow") || lower.contains("transport") || lower.contains("error sending request") || lower.contains("sending request") -> "Device-flow request never left the phone (transport error). Run the network diagnostic below: usually DNS/VPN/ad-block, wrong phone clock (TLS), or Wi-Fi vs mobile data."
            lower.contains("certificate") || lower.contains("tls") || lower.contains("ssl") || lower.contains("handshake") -> "TLS/certificate failure. Fix phone date/time (automatic date & time), disable VPN/ad-block that intercepts TLS, then retry."
            lower.contains("permission") || lower.contains("eacces") || lower.contains("denied") -> "Filesystem permission error. Reinstall `muse` from Settings (fresh binary + home perms)."
            lower.contains("not found") || lower.contains("enoent") || lower.contains("no such file") -> "A helper/binary is missing inside the CLI install. Reinstall `muse` from Settings."
            else -> "No actionable pattern matched — full output is in Runtime Logs (filter [muse-auth]). If this persists, log in via the in-app Terminal (`muse login`) where you can interact with it."
        }
        val tailOut = if (stdoutTail.isNotEmpty()) {
            "\n--- stdout (last ${stdoutTail.size}) ---\n" + stdoutTail.joinToString("\n").take(3000)
        } else {
            ""
        }
        val tailErr = if (stderrTail.isNotEmpty()) {
            "\n--- stderr (last ${stderrTail.size}) ---\n" + stderrTail.joinToString("\n").take(3000)
        } else {
            ""
        }
        return "muse login exited with code $code.$tailOut$tailErr\nHint: $hint"
    }

    fun museStartLogin() {
        val bin = museBinaryFile
        if (!bin.canExecute()) {
            val msg = "muse binary is not installed or not executable: ${bin.absolutePath}"
            log("[muse-auth] $msg")
            emit(mapOf("kind" to "muse_auth_error", "logLine" to msg))
            return
        }
        executor.submit {
            try {
                museLoginProcess?.destroyForcibly()
                // --- Preflight (all verbose, all logged) ---
                log("[muse-auth] Starting Muse Code subscription login via `muse login`…")
                val pre = museLoginPreflight()
                log("[muse-auth] preflight: binary=${pre["binaryPath"]} executable=${pre["binaryExecutable"]} size=${pre["binarySize"]}")
                log("[muse-auth] preflight: home=${pre["homeDir"]} writable=${pre["homeWritable"]}")
                log("[muse-auth] preflight: --version exit=${pre["versionExitCode"]} output=${pre["versionOutput"]}")
                log("[muse-auth] preflight: network ok=${pre["networkOk"]} (${pre["networkDetail"]})")
                val effEnv = buildEnv()
                log("[muse-auth] env for muse: TBH_CA_CERTIFICATES=${effEnv["TBH_CA_CERTIFICATES"]} SSL_CERT_FILE=${effEnv["SSL_CERT_FILE"]} HOME=${effEnv["HOME"]} PATH_HEAD=${effEnv["PATH"]?.take(120)}")
                emit(mapOf("kind" to "muse_auth_log", "logLine" to "env: TBH_CA_CERTIFICATES=${effEnv["TBH_CA_CERTIFICATES"]} SSL_CERT_FILE=${effEnv["SSL_CERT_FILE"]} HTTPS_PROXY=${effEnv["HTTPS_PROXY"]}"))
                if (pre["versionOk"] != true) {
                    val msg = "muse preflight FAILED: ${pre["recommendation"]}"
                    log("[muse-auth] $msg")
                    emit(mapOf("kind" to "muse_auth_error", "logLine" to msg))
                    return@submit
                }
                emit(mapOf("kind" to "muse_auth_log", "logLine" to "preflight OK: ${pre["versionOutput"]} | net=${pre["networkDetail"]}"))
                val pb = ProcessBuilder(listOf(bin.absolutePath, "login"))
                pb.directory(workspaceDir)
                val env = buildEnv()
                pb.environment().putAll(env)
                // Keep stdout/stderr SEPARATE so error text is never lost in merging.
                pb.redirectErrorStream(false)
                val proc = pb.start()
                museLoginProcess = proc
                val stdoutTail = ArrayDeque<String>()
                val stderrTail = ArrayDeque<String>()
                fun pushTail(q: ArrayDeque<String>, line: String) {
                    q.addLast(line)
                    while (q.size > 40) q.removeFirst()
                }
                val outReader = executor.submit {
                    try {
                        BufferedReader(InputStreamReader(proc.inputStream)).use { r ->
                            var line: String?
                            while (r.readLine().also { line = it } != null) {
                                val l = line ?: continue
                                pushTail(stdoutTail, l)
                                log("[muse-auth|out] $l")
                                museUrlRegex.find(l)?.value?.let { url ->
                                    emit(mapOf("kind" to "muse_auth_url", "logLine" to url))
                                }
                            }
                        }
                    } catch (_: Throwable) {}
                }
                val errReader = executor.submit {
                    try {
                        BufferedReader(InputStreamReader(proc.errorStream)).use { r ->
                            var line: String?
                            while (r.readLine().also { line = it } != null) {
                                val l = line ?: continue
                                pushTail(stderrTail, l)
                                log("[muse-auth|err] $l")
                                museUrlRegex.find(l)?.value?.let { url ->
                                    emit(mapOf("kind" to "muse_auth_url", "logLine" to url))
                                }
                            }
                        }
                    } catch (_: Throwable) {}
                }
                // `muse login` needs an interactive browser/TTY; bound the wait
                // so a headless stall becomes a clear error instead of a hang.
                val finished = proc.waitFor(180, java.util.concurrent.TimeUnit.SECONDS)
                if (!finished) {
                    proc.destroyForcibly()
                    runCatching { outReader.get(2, java.util.concurrent.TimeUnit.SECONDS) }
                    runCatching { errReader.get(2, java.util.concurrent.TimeUnit.SECONDS) }
                    val msg = buildMuseLoginError(
                        code = 124,
                        stdoutTail = stdoutTail.toList(),
                        stderrTail = stderrTail.toList(),
                        timedOut = true,
                    )
                    log("[muse-auth] $msg")
                    emit(mapOf("kind" to "muse_auth_error", "logLine" to msg))
                    return@submit
                }
                runCatching { outReader.get(5, java.util.concurrent.TimeUnit.SECONDS) }
                runCatching { errReader.get(5, java.util.concurrent.TimeUnit.SECONDS) }
                val code = proc.exitValue()
                if (code == 0) {
                    val status = museVerifyAuth()
                    if (status["isAuthenticated"] == true) {
                        writeMuseAuthMarker(true, email = status["email"] as? String)
                        emit(mapOf("kind" to "muse_auth_completed"))
                    } else {
                        emit(mapOf("kind" to "muse_auth_completed"))
                    }
                } else {
                    val msg = buildMuseLoginError(
                        code = code,
                        stdoutTail = stdoutTail.toList(),
                        stderrTail = stderrTail.toList(),
                        timedOut = false,
                    )
                    log("[muse-auth] $msg")
                    emit(mapOf("kind" to "muse_auth_error", "logLine" to msg))
                }
            } catch (t: Throwable) {
                val msg = "muse login crashed before/during spawn: ${t.message ?: t.toString()}"
                log("[muse-auth] $msg")
                emit(mapOf("kind" to "muse_auth_error", "logLine" to msg))
            } finally {
                museLoginProcess = null
            }
        }
    }

    fun museLogout() {
        museTurns.keys.toList().forEach { cancelMuseTurn(it) }
        runCatching { museLoginProcess?.destroyForcibly() }
        museLoginProcess = null
        val bin = museBinaryFile
        if (bin.canExecute()) {
            runCatching {
                val pb = ProcessBuilder(listOf(bin.absolutePath, "logout"))
                pb.directory(workspaceDir)
                pb.environment().putAll(buildEnv())
                pb.redirectErrorStream(true)
                val proc = pb.start()
                proc.waitFor(15, java.util.concurrent.TimeUnit.SECONDS)
            }
        }
        writeMuseAuthMarker(false)
        log("Signed out of Muse Code subscription (local CLI session cleared)")
    }

    /**
     * Hides toolchain-created symlinks inside the app workspace itself
     * (`phone_storage` -> whole shared storage) for the duration of a
     * `muse` turn: `muse` agent/skill scanning follows top-level symlinked
     * folders, and walking all of `/storage/emulated/0` hits unreadable
     * entries and aborts with `Agent Definition filesystem source
     * failed: IoError`. Refcounted across concurrent turns; restored on
     * turn exit/cancel. App-owned links only — user project trees are
     * never mutated. Returns the links hidden for [turnId].
     */
    private fun hideToolchainWorkspaceLinks(turnId: String, effectiveDir: File): List<File> {
        val isAppWorkspace = runCatching {
            effectiveDir.canonicalPath == workspaceDir.canonicalPath
        }.getOrDefault(false)
        // Workspace-side link (app workspace only) plus HOME-side link
        // (always): on-device HOME is app-synthetic and its `sdcard`
        // symlink to all of shared storage is traversed by the same
        // personal-context/agent scanning that the workspace link hit.
        val candidates = mutableListOf(File(homeDir, "sdcard"))
        if (isAppWorkspace) candidates.add(File(effectiveDir, "phone_storage"))
        val hidden = mutableListOf<File>()
        synchronized(hiddenLinksLock) {
            for (link in candidates) {
                val isLink = runCatching {
                    java.nio.file.Files.isSymbolicLink(link.toPath())
                }.getOrDefault(false)
                if (!isLink) continue
                val key = link.absolutePath
                val prev = hiddenLinkCounts[key] ?: 0
                var hidOk = prev > 0
                if (prev == 0) {
                    val stash = File(runtimeDir, "${link.name}.muse-hidden")
                    hidOk = MuseRuntime.hideSymlink(link, stash)
                    if (hidOk) {
                        log("[muse-turn] hid toolchain symlink ${link.absolutePath} for turn $turnId")
                    }
                }
                if (hidOk) {
                    hiddenLinkCounts[key] = prev + 1
                    hidden.add(link)
                }
            }
        }
        if (hidden.isNotEmpty()) turnHiddenLinks[turnId] = hidden
        return hidden
    }

    private fun restoreToolchainWorkspaceLinks(turnId: String) {
        val links = turnHiddenLinks.remove(turnId) ?: return
        synchronized(hiddenLinksLock) {
            for (link in links) {
                val key = link.absolutePath
                val next = ((hiddenLinkCounts[key] ?: 1) - 1).coerceAtLeast(0)
                hiddenLinkCounts[key] = next
                if (next == 0) {
                    val stash = File(runtimeDir, "${link.name}.muse-hidden")
                    if (MuseRuntime.restoreSymlink(link, stash)) {
                        log("[muse-turn] restored toolchain symlink ${link.absolutePath}")
                    }
                }
            }
        }
    }

    fun startMuseTurn(
        turnId: String,
        prompt: String,
        cwd: String?,
        museSessionId: String?,
        model: String?,
        reasoningEffort: String?,
        approvalMode: String?,
        contributorMode: Boolean? = null,
        metaApiKey: String? = null,
        attachments: List<String> = emptyList(),
        provider: String? = null,
    ) {
        val bin = museBinaryFile
        if (!bin.canExecute()) {
            emit(mapOf("kind" to "turn_exit", "turnId" to turnId, "exitCode" to 127))
            return
        }
        cancelledTurns.remove(turnId)
        turnStartedAt[turnId] = System.currentTimeMillis()
        turnReceivedOutput[turnId] = false
        // `muse` validates its Agent Definition source root strictly:
        // a symlinked cwd (e.g. /sdcard -> /storage/emulated/0), a reparse
        // point, or a cwd escaping its repository aborts the turn with
        // `Agent Definition filesystem source failed: IoError`. Canonicalize
        // (resolving symlinks, expanding /sdcard + ~/sdcard aliases and
        // relative paths), verify readability and agent-source sanity, and
        // fall back to the clean staging workspace when unusable — never
        // pass the raw picker string (or a missing cwd) to the binary.
        val resolved = MuseRuntime.resolveWorkspace(
            requested = cwd,
            fallbackDir = museWorkspaceDir,
            homeDir = homeDir,
            externalRoot = Environment.getExternalStorageDirectory()?.absolutePath
                ?: "/storage/emulated/0",
        )
        val effectiveCwd = resolved.dir
        if (resolved.fellBack && !resolved.requested.isNullOrBlank()) {
            val msg =
                "muse: workspace '${resolved.requested}' is not usable " +
                    "(${resolved.reason}); using app workspace " +
                    "'${effectiveCwd.absolutePath}' for this turn"
            log("[muse-turn] $msg")
            emit(
                mapOf(
                    "kind" to "turn_stderr",
                    "turnId" to turnId,
                    "stderrLine" to msg,
                ),
            )
        } else if (effectiveCwd.absolutePath != cwd) {
            log("[muse-turn] canonical cwd: $cwd -> ${effectiveCwd.absolutePath}")
        }
        // Spawn `muse` from the clean staging workspace (never from the
        // resolved workspace itself): tools stay rooted at the resolved
        // workspace via --workspace, but any cwd-based agent-source
        // loading sees a plain app-owned directory with no toolchain
        // symlinks. Hide the app workspace's own `phone_storage` link
        // for the turn as well, for --workspace-based scanning.
        val spawnCwd = museWorkspaceDir.apply { mkdirs() }
        for (trap in listOf("phone_storage", "sdcard")) {
            val trapFile = File(spawnCwd, trap)
            runCatching {
                if (java.nio.file.Files.isSymbolicLink(trapFile.toPath())) {
                    trapFile.delete()
                }
            }
        }
        hideToolchainWorkspaceLinks(turnId, effectiveCwd)
        runCatching {
            val snap = museFsSnapshot(effectiveCwd)
            @Suppress("UNCHECKED_CAST")
            val ws = snap["workspace"] as? Map<String, Any?>
            log("[muse-turn] fs: exists=${ws?.get("exists")} isDir=${ws?.get("isDir")} readable=${ws?.get("canRead")} writable=${ws?.get("canWrite")} symlink=${ws?.get("isSymlink")} canonical=${ws?.get("canonical")} tmpWritable=${snap["tmpWritableProbe"]}")
        }
        val env = buildEnv()
        if (!metaApiKey.isNullOrBlank()) {
            // pay-as-you-go override; subscription flow ignores this.
        }
        val fullEnv = if (!metaApiKey.isNullOrBlank()) {
            env + mapOf("META_API_KEY" to metaApiKey)
        } else {
            env
        }
        val sessionId = museSessionId?.takeIf { it.isNotBlank() } ?: MuseRuntime.newSessionId()
        // Claim the session atomically, then evict any stale holder.
        // A retry (or a second send while the first is still starting)
        // reuses the chat's session id; muse refuses a concurrent exec
        // of it with "session ... is already in use" and the turn dies
        // before any output. Claiming under the lock closes the race
        // where two spawns both pass a check-then-register guard.
        val staleTurnId = synchronized(museTurnMeta) {
            val stale = museTurnMeta.entries
                .firstOrNull { it.key != turnId && it.value.first == sessionId }?.key
            museTurnMeta[turnId] = Pair(sessionId, System.currentTimeMillis())
            stale
        }
        if (staleTurnId != null) {
            log("[muse-turn] cancelling stale turn $staleTurnId holding session $sessionId")
            cancelMuseTurn(staleTurnId)
        }
        // Orphans no turn map can see: a proot guest that outlived the
        // app process (or a SIGKILLed proot that never ran its
        // --kill-on-exit) still holds the session lock in /proc.
        // Sweep by session id in the command line before spawning.
        val swept = MuseRuntime.killSessionProcesses(sessionId) { pid, force ->
            // Android has no ProcessHandle; signal through the bundled
            // busybox kill (toybox's as a fallback).
            val kill = if (busyboxFile.canExecute()) {
                listOf(busyboxFile.absolutePath, "kill")
            } else {
                listOf("/system/bin/kill")
            }
            runCatching {
                ProcessBuilder(kill + if (force) listOf("-9", pid.toString()) else listOf("-TERM", pid.toString()))
                    .start().waitFor()
            }
        }
        if (swept > 0) {
            log("[muse-turn] killed $swept stale process(es) holding session $sessionId")
        }
        log("[muse-turn] spawn: cwd=${spawnCwd.absolutePath} workspace=${effectiveCwd.absolutePath} session=$sessionId model=${model ?: "(default)"} effort=${reasoningEffort ?: "(default)"}")
        runCatching {
            val ls = effectiveCwd.listFiles()?.map { (if (it.isDirectory) "d:" else "f:") + it.name }?.sorted()?.take(12)
            log("[muse-turn] cwd listing (${effectiveCwd.listFiles()?.size ?: -1} entries): $ls")
        }
        val noForeignOk = MuseRuntime.supportsNoForeignPersonalContext(bin, spawnCwd, fullEnv)
        val disableSandboxOk = MuseRuntime.supportsExecFlag(
            bin, spawnCwd, fullEnv, "--disable-sandbox",
        )
        log("[muse-turn] exec flags: noForeignPersonalContext=$noForeignOk disableSandbox=$disableSandboxOk")
        // Preferred on-device launch (Twilight0/muse-code mechanism):
        // run muse under proot with a guest VFS (HOME=/home, cwd and
        // workspace mapped into the guest) when the bundled proot is
        // executable. The seccomp shim remains the fallback.
        val prootPath = museProotFile.absolutePath.takeIf { museProotFile.canExecute() }
        // proot needs its loader: the bundled (wrapped) loader is
        // extracted to a temp file at runtime, and Android blocks
        // executing code from the app tmp dir (W^X), which fails every
        // guest exec ("the loader was not found or doesn't work").
        // Ship the loader as its own jniLibs binary (like Termux's
        // libexec/proot/loader) and point PROOT_LOADER at the symlink.
        val prootLoaderPath =
            museProotLoaderFile.absolutePath.takeIf { museProotLoaderFile.canExecute() }
        val useProot = prootPath != null && prootLoaderPath != null
        val workspaceArg = if (useProot) {
            MuseRuntime.guestPath(effectiveCwd.absolutePath, appContext.filesDir, homeDir)
        } else {
            effectiveCwd.absolutePath
        }
        val cmd = MuseRuntime.buildExecCommand(
            binaryPath = bin.absolutePath,
            prompt = prompt,
            sessionId = sessionId,
            model = model,
            reasoningEffort = reasoningEffort,
            approvalMode = approvalMode,
            contributorMode = contributorMode,
            imagePaths = attachments,
            workspacePath = workspaceArg,
            provider = provider,
            noForeignPersonalContext = noForeignOk,
            disableSandbox = disableSandboxOk,
        )
        emitBackgroundTasks()
        // Run the static binary through the bundled ptrace shim when
        // present: Android seccomp blocks openat2/faccessat2 for app
        // processes, which aborts muse's agent-definition loading with
        // IoError on every turn (Termux avoids this via proot).
        val shimPath = museSeccompShimFile.absolutePath.takeIf {
            museSeccompShimFile.canExecute()
        }
        val prootCmd = MuseRuntime.wrapWithProot(
            cmd = cmd,
            prootPath = if (useProot) prootPath else null,
            filesDir = appContext.filesDir,
            runtimeDir = runtimeDir,
            binDir = binDir,
            homeDir = homeDir,
            hostCwd = spawnCwd,
        )
        val spawnCmd = prootCmd ?: MuseRuntime.wrapWithSeccompShim(cmd, shimPath)
        val spawnEnv = if (prootCmd != null) {
            // Proot creates its glue rootfs under PROOT_TMP_DIR (else
            // TMPDIR, else /tmp): give it a dedicated directory this
            // process just created, instead of whichever fallback the
            // device environment happens to offer - the fallback is
            // what failed turns with "can't create temporary
            // directory: Permission denied".
            val prootTmpDir = File(runtimeDir, "proot-tmp").apply { mkdirs() }
            tmpDir.mkdirs()
            MuseRuntime.guestEnv(fullEnv, appContext.filesDir, homeDir) +
                mapOf(
                    "PROOT_LOADER" to prootLoaderPath.orEmpty(),
                    "PROOT_TMP_DIR" to prootTmpDir.absolutePath,
                )
        } else {
            fullEnv
        }
        if (prootCmd != null) {
            log("[muse-turn] proot: $prootPath loader=$prootLoaderPath workspaceArg=$workspaceArg")
        } else if (shimPath != null) {
            log("[muse-turn] seccomp shim: $shimPath")
        }
        val stream = MuseTurnStream { payload -> handleAcpOrProcessEvent(payload) }
        museTurns[turnId] = stream
        stream.start(
            turnId = turnId,
            binaryPath = bin.absolutePath,
            cwd = spawnCwd,
            env = spawnEnv,
            args = spawnCmd,
        )
        // Report the backing muse session id so Dart can resume it next turn.
        emit(
            mapOf(
                "kind" to "turn_stdout",
                "turnId" to turnId,
                "stdoutLine" to "",
                "museExec" to true,
                "sessionId" to sessionId,
            ),
        )
    }

    fun cancelMuseTurn(turnId: String) {
        cancelledTurns.add(turnId)
        museTurns.remove(turnId)?.cancel()
        restoreToolchainWorkspaceLinks(turnId)
        museTurnMeta.remove(turnId)
        turnStartedAt.remove(turnId)
        emit(mapOf("kind" to "turn_exit", "turnId" to turnId, "exitCode" to 137))
        emitBackgroundTasks()
    }
}
