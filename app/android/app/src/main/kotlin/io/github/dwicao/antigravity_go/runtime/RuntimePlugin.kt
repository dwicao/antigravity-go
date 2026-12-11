package io.github.dwicao.antigravity_go.runtime

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
class RuntimePlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var appContext: Context
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = BoundedExecutors.newIoPool("agy-runtime")

    private var eventSink: EventChannel.EventSink? = null
    private var controllerListener: ((Map<String, Any?>) -> Unit)? = null

    // Streaming kinds are coalesced for 32 ms before hitting the main
    // looper + Flutter codec; all other kinds flush immediately (and
    // flush any pending queue first, preserving order).
    private val pendingEvents = mutableListOf<Map<String, Any?>>()
    private var pendingFlushScheduled = false
    private val flushPending = Runnable {
        pendingFlushScheduled = false
        val batch = synchronized(pendingEvents) {
            if (pendingEvents.isEmpty()) null else ArrayList(pendingEvents).also { pendingEvents.clear() }
        } ?: return@Runnable
        val sink = eventSink ?: return@Runnable
        for (payload in batch) sink.success(payload)
    }

    private fun postEvent(payload: Map<String, Any?>) {
        val kind = payload["kind"] as? String
        if (kind !in STREAMING_KINDS) {
            mainHandler.removeCallbacks(flushPending)
            pendingFlushScheduled = false
            val batch = synchronized(pendingEvents) {
                ArrayList(pendingEvents).also { pendingEvents.clear() }
            }
            val sink = eventSink
            mainHandler.post {
                if (sink != null) {
                    for (p in batch) sink.success(p)
                    sink.success(payload)
                }
            }
            return
        }
        val schedule: Boolean
        synchronized(pendingEvents) {
            pendingEvents.add(payload)
            schedule = !pendingFlushScheduled
            if (schedule) pendingFlushScheduled = true
        }
        if (schedule) mainHandler.postDelayed(flushPending, STREAMING_COALESCE_MS)
    }

    private fun clearPendingEvents() {
        mainHandler.removeCallbacks(flushPending)
        pendingFlushScheduled = false
        synchronized(pendingEvents) { pendingEvents.clear() }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        methodChannel = MethodChannel(binding.binaryMessenger, "agy/runtime")
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, "agy/runtime/events")
        eventChannel.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        controllerListener?.let { RuntimeController.get(appContext).removeListener(it) }
        controllerListener = null
        clearPendingEvents()
        ioExecutor.shutdownNow()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        controllerListener?.let { RuntimeController.get(appContext).removeListener(it) }
        eventSink = events
        val listener: (Map<String, Any?>) -> Unit = { payload -> postEvent(payload) }
        controllerListener = listener
        RuntimeController.get(appContext).addListener(listener)
    }

    private inline fun <T> runAsync(
        result: MethodChannel.Result,
        crossinline block: () -> T,
    ) {
        ioExecutor.submit {
            try {
                val res = block()
                mainHandler.post { result.success(res) }
            } catch (t: Throwable) {
                mainHandler.post {
                    result.error("runtime_error", t.message ?: t.toString(), null)
                }
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        controllerListener?.let { RuntimeController.get(appContext).removeListener(it) }
        controllerListener = null
        clearPendingEvents()
        eventSink = null
    }

    @Suppress("UNCHECKED_CAST")
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctrl = RuntimeController.get(appContext)
        when (call.method) {
            // statusMap()/getLogs() do file IO + redaction; keep them off
            // the platform thread like every other heavy method.
            "status" -> runAsync(result) { ctrl.statusMap() }
            "logs" -> runAsync(result) { ctrl.getLogs() }
            "install" -> {
                val url = call.argument<String>("manifestUrl")
                runAsync(result) {
                    ctrl.install(url)
                    null
                }
            }
            "start" -> runAsync(result) {
                ctrl.startService()
                null
            }
            "stop" -> runAsync(result) {
                ctrl.stopService()
                null
            }
            "reset" -> runAsync(result) {
                ctrl.resetRuntime()
                null
            }
            "setSafeMode" -> {
                ctrl.setSafeMode(call.argument<Boolean>("enabled") ?: false)
                result.success(null)
            }
            "setGuardrailsEnabled" -> {
                ctrl.setGuardrailsEnabled(call.argument<Boolean>("enabled") ?: true)
                result.success(null)
            }
            "setToolVariablesEnabled" -> {
                ctrl.setToolVariablesEnabled(call.argument<Boolean>("enabled") ?: true)
                result.success(null)
            }
            "setPhoneMcpMinimalMode" -> {
                ctrl.setPhoneMcpMinimalMode(call.argument<Boolean>("minimal") ?: true)
                result.success(null)
            }
            "prewarmAcpWorker" -> {
                val cwd = call.argument<String>("cwd")
                val extraDirs = call.argument<List<String>>("extraDirs") ?: emptyList()
                val skipPermissions = call.argument<Boolean>("skipPermissions") ?: true
                val agent = call.argument<String>("agent")
                runAsync(result) {
                    ctrl.prewarmAcpWorker(
                        cwd = cwd,
                        extraDirs = extraDirs,
                        skipPermissions = skipPermissions,
                        agent = agent,
                    )
                    null
                }
            }
            "setLifecycleHooks" -> {
                ctrl.setLifecycleHooks(call.argument<String>("hooksJson") ?: "[]")
                result.success(null)
            }
            "readSettings" -> runAsync(result) { ctrl.readSettings() }
            "writeSettings" -> {
                val settings = call.argument<Map<String, Any?>>("settings") ?: emptyMap()
                runAsync(result) {
                    ctrl.writeSettings(settings)
                    null
                }
            }
            "authStatus" -> runAsync(result) { ctrl.checkAuthStatus() }
            "verifyAuth" -> runAsync(result) { ctrl.verifyAuth() }
            "refreshOAuthSession" -> {
                val force = call.argument<Boolean>("force") ?: false
                runAsync(result) { ctrl.refreshOAuthSessionStatus(force = force) }
            }
            "probeUsage" -> runAsync(result) { ctrl.probeUsage() }
            "probeAllAccountsUsage" -> runAsync(result) { ctrl.probeAllAccountsUsage() }
            "startLogin" -> {
                ctrl.startGoogleLogin(call.argument<Boolean>("enterprise") ?: false)
                result.success(null)
            }
            "submitLoginCode" -> {
                ctrl.submitLoginCode(call.argument<String>("code") ?: "")
                result.success(null)
            }
            "logout" -> runAsync(result) {
                ctrl.logout()
                null
            }
            "museStatus" -> runAsync(result) { ctrl.museStatus() }
            "museInstall" -> {
                val channel = call.argument<String>("channel")
                runAsync(result) {
                    ctrl.installMuse(channel)
                    null
                }
            }
            "museAuthStatus" -> {
                val apiKey = call.argument<String>("metaApiKey")
                runAsync(result) { ctrl.museCheckAuthStatus(apiKey) }
            }
            "museVerifyAuth" -> {
                val apiKey = call.argument<String>("metaApiKey")
                runAsync(result) { ctrl.museVerifyAuth(apiKey) }
            }
            "museProbeUsage" -> {
                val apiKey = call.argument<String>("metaApiKey")
                runAsync(result) { ctrl.museProbeUsage(apiKey) }
            }
            "museStartLogin" -> {
                ctrl.museStartLogin()
                result.success(null)
            }
            "museLoginPreflight" -> runAsync(result) { ctrl.museLoginPreflight() }
            "museNetworkDiag" -> runAsync(result) { ctrl.museNetworkDiag() }
            "museCaBundleStatus" -> runAsync(result) { ctrl.museCaBundleStatus() }
            "museFsSnapshot" -> {
                val path = call.argument<String>("path")
                runAsync(result) {
                    val dir = if (path.isNullOrBlank()) ctrl.workspaceDir else java.io.File(path)
                    ctrl.museFsSnapshot(dir)
                }
            }
            "museLogout" -> runAsync(result) {
                ctrl.museLogout()
                null
            }
            "museStartTurn" -> {
                // startMuseTurn does workspace canonicalization, FS
                // snapshots, env building and (first turn) `muse exec
                // --help` process probes — it must never run on the
                // platform thread. Reply immediately (as before); any
                // setup failure surfaces as a turn_exit event.
                val turnId = call.argument<String>("turnId") ?: ""
                val prompt = call.argument<String>("prompt") ?: ""
                val cwd = call.argument<String>("cwd")
                val museSessionId = call.argument<String>("museSessionId")
                val model = call.argument<String>("model")
                val reasoningEffort = call.argument<String>("reasoningEffort")
                val approvalMode = call.argument<String>("approvalMode")
                val contributorMode = call.argument<Boolean>("contributorMode")
                val metaApiKey = call.argument<String>("metaApiKey")
                val attachments = call.argument<List<String>>("attachments") ?: emptyList()
                val provider = call.argument<String>("provider")
                ioExecutor.submit {
                    runCatching {
                        ctrl.startMuseTurn(
                            turnId = turnId,
                            prompt = prompt,
                            cwd = cwd,
                            museSessionId = museSessionId,
                            model = model,
                            reasoningEffort = reasoningEffort,
                            approvalMode = approvalMode,
                            contributorMode = contributorMode,
                            metaApiKey = metaApiKey,
                            attachments = attachments,
                            provider = provider,
                        )
                    }.onFailure { t ->
                        postEvent(
                            mapOf(
                                "kind" to "turn_stderr",
                                "turnId" to turnId,
                                "stderrLine" to (t.message ?: t.toString()),
                            ),
                        )
                        postEvent(
                            mapOf("kind" to "turn_exit", "turnId" to turnId, "exitCode" to 1),
                        )
                    }
                }
                result.success(null)
            }
            "museCancelTurn" -> {
                val turnId = call.argument<String>("turnId") ?: ""
                runAsync(result) {
                    ctrl.cancelMuseTurn(turnId)
                    null
                }
            }
            "exportCredentials" -> {
                val passphrase = call.argument<String>("passphrase") ?: ""
                val apiKey = call.argument<String>("geminiApiKey")
                val authProfile = call.argument<String>("authProfileJson")
                val accountId = call.argument<String>("accountId")
                runAsync(result) { ctrl.exportCredentials(passphrase, apiKey, authProfile, accountId) }
            }
            "importCredentials" -> {
                val bundleJson = call.argument<String>("bundleJson") ?: ""
                val passphrase = call.argument<String>("passphrase") ?: ""
                val activate = call.argument<Boolean>("activate") ?: true
                val authProfile = call.argument<String>("authProfileJson")
                val apiKey = call.argument<String>("geminiApiKey")
                runAsync(result) {
                    ctrl.importCredentials(bundleJson, passphrase, activate, authProfile, apiKey)
                }
            }
            "listAccounts" -> {
                val authProfile = call.argument<String>("authProfileJson")
                val apiKey = call.argument<String>("geminiApiKey")
                runAsync(result) { ctrl.listAccounts(authProfile, apiKey) }
            }
            "syncActiveAccount" -> {
                val authProfile = call.argument<String>("authProfileJson")
                val apiKey = call.argument<String>("geminiApiKey")
                runAsync(result) { ctrl.syncActiveAccount(authProfile, apiKey) }
            }
            "switchAccount" -> {
                val accountId = call.argument<String>("accountId") ?: ""
                val authProfile = call.argument<String>("authProfileJson")
                val apiKey = call.argument<String>("geminiApiKey")
                runAsync(result) { ctrl.switchAccount(accountId, authProfile, apiKey) }
            }
            "removeAccount" -> {
                val accountId = call.argument<String>("accountId") ?: ""
                runAsync(result) { ctrl.removeAccount(accountId) }
            }
            "runCapture" -> {
                val args = call.argument<List<String>>("args") ?: emptyList()
                val cwd = call.argument<String>("cwd")
                val env = call.argument<Map<String, String>>("env") ?: emptyMap()
                val timeout = call.argument<Int>("timeoutSeconds") ?: 20
                runAsync(result) { ctrl.runCapture(args, cwd, env, timeout) }
            }
            "runShell" -> {
                val command = call.argument<String>("command") ?: ""
                val cwd = call.argument<String>("cwd")
                runAsync(result) { ctrl.runShell(command, cwd) }
            }
            "startTurn" -> {
                ctrl.startTurn(
                    turnId = call.argument<String>("turnId") ?: "",
                    prompt = call.argument<String>("prompt") ?: "",
                    cwd = call.argument<String>("cwd"),
                    extraDirs = call.argument<List<String>>("extraDirs") ?: emptyList(),
                    conversationId = call.argument<String>("conversationId"),
                    model = call.argument<String>("model"),
                    effort = call.argument<String>("effort"),
                    mode = call.argument<String>("mode"),
                    skipPermissions = call.argument<Boolean>("skipPermissions") ?: false,
                    allowNonWorkspaceAccess = call.argument<Boolean>("allowNonWorkspaceAccess") ?: true,
                    useAcp = call.argument<Boolean>("useAcp") ?: true,
                    geminiApiKey = call.argument<String>("geminiApiKey"),
                    agent = call.argument<String>("agent"),
                    printTimeoutSeconds = call.argument<Int>("printTimeoutSeconds"),
                    disableSlashCommands = call.argument<Boolean>("disableSlashCommands") ?: false,
                    continueLast = call.argument<Boolean>("continueLast") ?: false,
                    remoteAgent = call.argument<String>("remoteAgent"),
                    attachments = call.argument<List<String>>("attachments") ?: emptyList(),
                )
                result.success(null)
            }
            "startTerminalSession" -> {
                val sid = call.argument<String>("sessionId") ?: ""
                val cwd = call.argument<String>("cwd")
                val cols = call.argument<Int>("cols") ?: 80
                val rows = call.argument<Int>("rows") ?: 24
                runAsync(result) {
                    ctrl.startTerminalSession(sid, cwd, cols, rows)
                    null
                }
            }
            "resizeTerminalSession" -> {
                val sid = call.argument<String>("sessionId") ?: ""
                val cols = call.argument<Int>("cols") ?: 80
                val rows = call.argument<Int>("rows") ?: 24
                runAsync(result) { ctrl.resizeTerminalSession(sid, cols, rows) }
            }
            "writeTerminalInput" -> {
                val sid = call.argument<String>("sessionId") ?: ""
                val input = call.argument<String>("input") ?: ""
                runAsync(result) { ctrl.writeTerminalInput(sid, input) }
            }
            "closeTerminalSession" -> {
                val sid = call.argument<String>("sessionId") ?: ""
                runAsync(result) {
                    ctrl.closeTerminalSession(sid)
                    null
                }
            }
            "respondPermission" -> {
                val turnId = call.argument<String>("turnId") ?: ""
                val reqId = call.argument<Any>("requestId")
                val optId = call.argument<String>("optionId") ?: ""
                if (reqId != null) {
                    ctrl.respondPermission(turnId, reqId, optId)
                }
                result.success(null)
            }
            "cancelTurn" -> {
                val turnId = call.argument<String>("turnId") ?: ""
                runAsync(result) {
                    ctrl.cancelTurn(turnId)
                    null
                }
            }
            "closeSessionWorker" -> {
                val sid = call.argument<String>("sessionId") ?: ""
                runAsync(result) { ctrl.closeSessionWorker(sid) }
            }
            "backgroundTasks" -> runAsync(result) { ctrl.listBackgroundTasks() }
            "cancelBackgroundTask" -> {
                val taskId = call.argument<String>("taskId") ?: ""
                runAsync(result) { ctrl.cancelBackgroundTask(taskId) }
            }
            "forceStopAllBackgroundTasks" -> runAsync(result) {
                ctrl.forceStopAllBackgroundTasks()
            }
            "writeFile" -> {
                val path = call.argument<String>("path") ?: ""
                val content = call.argument<String>("content") ?: ""
                runAsync(result) { ctrl.writeTextFile(path, content) }
            }
            "listCustomizations" -> {
                val cwd = call.argument<String>("cwd")
                runAsync(result) { ctrl.listCustomizations(cwd) }
            }
            "createSkill" -> {
                val name = call.argument<String>("name") ?: "custom-skill"
                val description = call.argument<String>("description") ?: ""
                val scope = call.argument<String>("scope") ?: "Project"
                val cwd = call.argument<String>("cwd")
                val content = call.argument<String>("content")
                runAsync(result) { ctrl.createSkill(name, description, scope, cwd, content) }
            }
            "addHttpMcpServer" -> {
                val name = call.argument<String>("name") ?: ""
                val url = call.argument<String>("url") ?: ""
                val authHeader = call.argument<String>("authHeader")
                runAsync(result) { ctrl.addHttpMcpServer(name, url, authHeader) }
            }
            "getConcatMcpEndpoint" -> runAsync(result) { ctrl.getConcatMcpEndpoint() }
            "concatInstallStatus" -> runAsync(result) { ctrl.concatInstallStatus() }
            "concatInstall" -> runAsync(result) { ctrl.installConcat() }
            "concatRemove" -> runAsync(result) { ctrl.removeConcat() }
            "gitDiff" -> {
                val cwd = call.argument<String>("cwd")
                runAsync(result) { ctrl.gitDiff(cwd) }
            }
            "gitCommitAndPush" -> {
                val cwd = call.argument<String>("cwd")
                val message = call.argument<String>("message") ?: ""
                val stageAll = call.argument<Boolean>("stageAll") ?: true
                val push = call.argument<Boolean>("push") ?: true
                runAsync(result) { ctrl.gitCommitAndPush(cwd, message, stageAll, push) }
            }
            "diagnoseRuntime" -> runAsync(result) { ctrl.diagnoseRuntime() }
            "listWorkspace" -> {
                val path = call.argument<String>("path")
                runAsync(result) { ctrl.listWorkspace(path) }
            }
            "readFile" -> {
                val path = call.argument<String>("path") ?: ""
                runAsync(result) { ctrl.readFile(path) }
            }
            "createDirectory" -> {
                val path = call.argument<String>("path") ?: ""
                runAsync(result) { ctrl.createDirectory(path) }
            }
            "deleteWorkspaceEntry" -> {
                val path = call.argument<String>("path") ?: ""
                runAsync(result) { ctrl.deleteWorkspaceEntry(path) }
            }
            "createCheckpoint" -> {
                val cwd = call.argument<String>("cwd")
                runAsync(result) { ctrl.createCheckpoint(cwd) }
            }
            "restoreCheckpoint" -> {
                val cwd = call.argument<String>("cwd")
                val ref = call.argument<String>("ref") ?: ""
                runAsync(result) { ctrl.restoreCheckpoint(cwd, ref) }
            }
            "revertPatch" -> {
                val cwd = call.argument<String>("cwd")
                val patchText = call.argument<String>("patchText") ?: ""
                runAsync(result) { ctrl.revertPatch(cwd, patchText) }
            }
            "initHarnessFiles" -> {
                val cwd = call.argument<String>("cwd")
                val featureJson = call.argument<String>("featureJson") ?: ""
                val progressTxt = call.argument<String>("progressTxt") ?: ""
                runAsync(result) { ctrl.initHarnessFiles(cwd, featureJson, progressTxt) }
            }
            "readHarnessFiles" -> {
                val cwd = call.argument<String>("cwd")
                runAsync(result) { ctrl.readHarnessFiles(cwd) }
            }
            "writeHarnessFile" -> {
                val cwd = call.argument<String>("cwd")
                val name = call.argument<String>("name") ?: ""
                val content = call.argument<String>("content") ?: ""
                runAsync(result) { ctrl.writeHarnessFile(cwd, name, content) }
            }
            else -> result.notImplemented()
        }
    }

    companion object {
        private const val STREAMING_COALESCE_MS = 32L
        private val STREAMING_KINDS = setOf(
            "turn_stdout",
            "turn_acp_line",
            "turn_stderr",
            "log",
            "muse_auth_log",
            "terminal_output",
        )
    }
}
