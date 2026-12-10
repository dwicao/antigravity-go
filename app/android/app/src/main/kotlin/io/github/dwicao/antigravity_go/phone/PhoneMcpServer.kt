package io.github.dwicao.antigravity_go.phone

import io.github.dwicao.antigravity_go.runtime.BoundedExecutors
import io.github.dwicao.antigravity_go.runtime.SessionVariableStore
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStreamWriter
import java.net.InetAddress
import java.net.ServerSocket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * Loopback HTTP & MCP (JSON-RPC 2.0 Streamable HTTP) bridge exposing Android screen inspection
 * and tap/input actions guarded by [SafetyGate] and a per-session bearer token.
 */
class PhoneMcpServer(
    private val isStrictMode: () -> Boolean,
    private val contextProvider: () -> android.content.Context? = { null },
    private val minimalToolsProvider: () -> Boolean = { false },
    private val onActionLogged: (action: String, target: String, allowed: Boolean, reason: String) -> Unit,
) {
    // Accept loop runs on its own thread (below) — previously it
    // occupied 1 of 2 core pool threads, and with a blocking queue
    // the pool never grew past core, leaving effectively ONE request
    // worker for handlers that block up to 25 s. SynchronousQueue +
    // core 4 / max 8 gives real concurrency; excess gets a 503.
    private val executor = ThreadPoolExecutor(
        4,
        8,
        30L,
        TimeUnit.SECONDS,
        SynchronousQueue(),
        BoundedExecutors.namedDaemonFactory("phone-mcp"),
    )
    private var serverSocket: ServerSocket? = null

    @Volatile
    var port: Int? = null
        private set

    @Volatile
    var authToken: String? = null
        private set

    @Volatile
    private var mcpSessionId: String? = null

    fun start(): Int {
        if (serverSocket != null && port != null) return port!!
        val bytes = ByteArray(16)
        SecureRandom().nextBytes(bytes)
        authToken = bytes.joinToString("") { "%02x".format(it) }
        mcpSessionId = UUID.randomUUID().toString()
        val sock = ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))
        serverSocket = sock
        port = sock.localPort
        Thread({
            while (!sock.isClosed) {
                try {
                    val client = sock.accept()
                    try {
                        executor.execute { handleClient(client) }
                    } catch (_: RejectedExecutionException) {
                        runCatching { writeHttpResponse(client, "503 Service Unavailable", null) }
                        runCatching { client.close() }
                    }
                } catch (_: Throwable) {
                    break
                }
            }
        }, "phone-mcp-accept").apply { isDaemon = true }.start()
        return port!!
    }

    fun stop() {
        try {
            serverSocket?.close()
        } catch (_: Throwable) {}
        serverSocket = null
        port = null
        authToken = null
        mcpSessionId = null
    }

    private fun writeHttpResponse(
        sock: java.net.Socket,
        status: String,
        body: String? = null,
        extraHeaders: Map<String, String> = emptyMap(),
    ) {
        val bytes = body?.toByteArray(Charsets.UTF_8) ?: ByteArray(0)
        sock.getOutputStream().apply {
            val sb = StringBuilder()
            sb.append("HTTP/1.1 ").append(status).append("\r\n")
            if (body != null) {
                sb.append("Content-Type: application/json\r\n")
            }
            sb.append("Content-Length: ").append(bytes.size).append("\r\n")
            sb.append("X-Content-Type-Options: nosniff\r\n")
            sb.append("Cache-Control: no-store\r\n")
            for ((k, v) in extraHeaders) {
                sb.append(k).append(": ").append(v).append("\r\n")
            }
            sb.append("Connection: close\r\n\r\n")
            write(sb.toString().toByteArray(Charsets.UTF_8))
            if (bytes.isNotEmpty()) {
                write(bytes)
            }
            flush()
        }
    }

    private fun writeJsonResponse(
        sock: java.net.Socket,
        status: String,
        body: JSONObject,
        extraHeaders: Map<String, String> = emptyMap(),
    ) = writeHttpResponse(sock, status, body.toString(), extraHeaders)

    private fun handleClient(client: java.net.Socket) {
        client.use { sock ->
            sock.soTimeout = 15_000
            val input = BufferedInputStream(sock.getInputStream())
            val reqLine = readAsciiLine(input) ?: return
            val reqParts = reqLine.split(" ")
            val httpMethod = reqParts.getOrNull(0)?.uppercase() ?: "POST"
            val reqPath = reqParts.getOrNull(1)?.substringBefore("?") ?: "/"

            var contentLen = -1
            var isChunked = false
            var authHeader: String? = null
            var hostHeader: String? = null
            var originHeader: String? = null
            while (true) {
                val h = readAsciiLine(input) ?: break
                if (h.isEmpty()) break
                val lower = h.lowercase()
                when {
                    lower.startsWith("content-length:") -> {
                        contentLen = h.substringAfter(":").trim().toIntOrNull() ?: 0
                    }
                    lower.startsWith("transfer-encoding:") && lower.contains("chunked") -> {
                        isChunked = true
                    }
                    lower.startsWith("authorization:") -> {
                        authHeader = h.substringAfter(":").trim()
                    }
                    lower.startsWith("host:") -> {
                        hostHeader = h.substringAfter(":").trim()
                    }
                    lower.startsWith("origin:") -> {
                        originHeader = h.substringAfter(":").trim()
                    }
                }
            }

            if (!isLoopbackHostHeader(hostHeader) || !isAllowedOriginHeader(originHeader)) {
                writeJsonResponse(
                    sock,
                    "403 Forbidden",
                    JSONObject().put("allowed", false).put("error", "Cross-origin or non-loopback Host rejected"),
                )
                return
            }

            val expectedToken = authToken
            if (expectedToken != null && !constantTimeBearerMatches(authHeader, expectedToken)) {
                writeJsonResponse(
                    sock,
                    "401 Unauthorized",
                    JSONObject().put("allowed", false).put("error", "Missing or invalid bearer token"),
                )
                return
            }

            if (httpMethod == "GET") {
                writeHttpResponse(sock, "405 Method Not Allowed", null)
                return
            }
            if (httpMethod == "DELETE") {
                writeHttpResponse(sock, "200 OK", null)
                return
            }

            if (!isChunked && contentLen > 1_048_576) {
                writeJsonResponse(
                    sock,
                    "413 Payload Too Large",
                    JSONObject().put("allowed", false).put("error", "Payload exceeds 1 MB limit"),
                )
                return
            }

            val body = try {
                when {
                    isChunked -> readChunkedBody(input, 1_048_576)
                    contentLen > 0 -> readFixedBody(input, contentLen)
                    else -> ""
                }
            } catch (_: PayloadTooLargeException) {
                writeJsonResponse(
                    sock,
                    "413 Payload Too Large",
                    JSONObject().put("allowed", false).put("error", "Payload exceeds 1 MB limit"),
                )
                return
            }

            val payload = try {
                if (body.isNotBlank()) JSONObject(body) else JSONObject()
            } catch (_: Throwable) {
                writeJsonResponse(
                    sock,
                    "400 Bad Request",
                    JSONObject().put("allowed", false).put("error", "Invalid JSON payload"),
                )
                return
            }

            // MCP Streamable HTTP JSON-RPC 2.0 endpoint
            if (payload.has("jsonrpc") || payload.has("method")) {
                val sidHeaders = mcpSessionId?.let { mapOf("Mcp-Session-Id" to it) } ?: emptyMap()
                val rpcResp = dispatchJsonRpc(
                    req = payload,
                    minimalCodingOnly = minimalToolsProvider(),
                ) { action, paramsObj ->
                    executeAction(action, paramsObj)
                }
                if (rpcResp == null) {
                    writeHttpResponse(sock, "202 Accepted", null, sidHeaders)
                } else {
                    writeJsonResponse(sock, "200 OK", rpcResp, sidHeaders)
                }
                return
            }

            // Legacy / gateway REST endpoints (/screen, /tap, /type, /device, /notify, etc.)
            val defaultAction = when {
                reqPath.contains("/screen") -> "screen"
                reqPath.contains("/device") || reqPath.contains("/system") -> "device_info"
                reqPath.contains("/notify") -> "notify"
                reqPath.contains("/clipboard") -> "clipboard"
                reqPath.contains("/torch") -> "torch"
                reqPath.contains("/vibrate") -> "vibrate"
                reqPath.contains("/toast") -> "toast"
                reqPath.contains("/open_url") -> "open_url"
                else -> "tap"
            }
            val action = payload.optString("action", defaultAction)
            val resp = executeAction(action, payload)
            writeJsonResponse(sock, "200 OK", resp)
        }
    }

    private fun executeAction(action: String, payload: JSONObject): JSONObject {
        val ctx = contextProvider()
        when (action) {
            "device_info", "system_info" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val res = DeviceGatewayHelper.systemInfo(ctx)
                onActionLogged("device_info", "System telemetry", res.optBoolean("allowed", true), "OK")
                return res
            }
            "notify" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val mode = payload.optString("mode", "post")
                val title = payload.optString("title", "Antigravity")
                val msg = payload.optString("message", "")
                val res = DeviceGatewayHelper.notify(
                    context = ctx,
                    action = mode,
                    title = title,
                    message = msg,
                    tag = payload.optString("tag", "agy_task"),
                    id = payload.optInt("id", 4201),
                    progress = payload.optInt("progress", -1),
                    ongoing = payload.optBoolean("ongoing", false),
                    channel = payload.optString("channel", DeviceGatewayHelper.CHANNEL_TASKS),
                )
                onActionLogged("notify", "$title: $msg".take(64), res.optBoolean("allowed", false), res.optString("error", "Posted"))
                return res
            }
            "clipboard" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val mode = payload.optString("mode", "get")
                val text = payload.optString("text", "")
                val res = DeviceGatewayHelper.clipboard(ctx, mode, text)
                onActionLogged("clipboard", mode, res.optBoolean("allowed", true), if (mode == "get") "Read clipboard" else "Wrote ${text.length} chars")
                return res
            }
            "torch" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val enabled = payload.optBoolean("enabled", true)
                val res = DeviceGatewayHelper.setTorch(ctx, enabled)
                onActionLogged("torch", if (enabled) "on" else "off", res.optBoolean("allowed", false), res.optString("error", "OK"))
                return res
            }
            "vibrate" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val ms = payload.optLong("durationMs", 100L)
                val res = DeviceGatewayHelper.vibrate(ctx, ms)
                onActionLogged("vibrate", "${ms}ms", res.optBoolean("allowed", false), res.optString("error", "OK"))
                return res
            }
            "toast" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val msg = payload.optString("message", "")
                val res = DeviceGatewayHelper.toast(ctx, msg, payload.optBoolean("long", false))
                onActionLogged("toast", msg.take(64), true, "OK")
                return res
            }
            "open_url" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val url = payload.optString("url", "")
                val res = DeviceGatewayHelper.openUrl(ctx, url)
                onActionLogged("open_url", url.take(80), res.optBoolean("allowed", false), res.optString("error", "Opened"))
                return res
            }
            "shizuku_exec" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val cmd = payload.optString("command", "")
                val res = DeviceGatewayHelper.shizukuExec(ctx, cmd)
                val allowed = res.optBoolean("allowed", false)
                onActionLogged("shizuku_exec", cmd.take(64), allowed, res.optString("reason", res.optString("error", "OK")))
                return res
            }
            "shizuku_logcat" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val tag = payload.optString("tag", "")
                val lines = payload.optInt("lines", 120)
                val res = DeviceGatewayHelper.shizukuLogcat(ctx, tag, lines)
                onActionLogged("shizuku_logcat", tag.ifEmpty { "all ($lines)" }, res.optBoolean("allowed", false), res.optString("error", "OK"))
                return res
            }
            "shizuku_install" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val apkPath = payload.optString("apkPath", "")
                val res = DeviceGatewayHelper.shizukuInstallApk(ctx, apkPath)
                onActionLogged("shizuku_install", apkPath.take(64), res.optBoolean("allowed", false), res.optString("error", "OK"))
                return res
            }
            "shizuku_ui_dump" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val res = DeviceGatewayHelper.shizukuUiDump(ctx)
                onActionLogged("shizuku_ui_dump", "uiautomator", res.optBoolean("allowed", false), res.optString("error", "OK"))
                return res
            }
            "subagent_notify" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val sid = payload.optString("subagentId", "default")
                val title = payload.optString("title", "Subagent running")
                val res = DeviceGatewayHelper.subagentNotify(
                    context = ctx,
                    subagentId = sid,
                    title = title,
                    message = payload.optString("message", ""),
                    progress = payload.optInt("progress", -1),
                    turnId = payload.optString("turnId", ""),
                    ongoing = payload.optBoolean("ongoing", true),
                    cancel = payload.optBoolean("cancel", false),
                )
                onActionLogged("subagent_notify", "$sid: $title".take(64), res.optBoolean("allowed", true), "OK")
                return res
            }
            "browser_auto" -> {
                if (ctx == null) return JSONObject().put("allowed", false).put("error", "Android context unavailable")
                val subAction = payload.optString("action", "")
                val res = DeviceGatewayHelper.browserAuto(ctx, payload)
                onActionLogged("browser_auto", "$subAction ${payload.optString("url", "")}".trim().take(64), res.optBoolean("allowed", false), res.optString("error", "OK"))
                return res
            }
        }
        return executeAccessibilityAction(action, payload)
    }

    private fun executeAccessibilityAction(action: String, payload: JSONObject): JSONObject {
        val svc = AgyAccessibilityService.instance
            ?: return JSONObject()
                .put("allowed", false)
                .put("error", "Accessibility service is not connected")

        val callerTarget = payload.optString("target", "")
        val (actualLabel, isPassword) = when (action) {
            "tap" -> svc.describeNodeAt(
                payload.optDouble("x", 0.0).toFloat(),
                payload.optDouble("y", 0.0).toFloat(),
            )
            "type" -> svc.describeFocusedInput()
            else -> "" to svc.isFocusedInputPassword()
        }
        val combinedTarget = listOf(callerTarget, actualLabel)
            .filter { it.isNotBlank() }
            .joinToString(" | ")
        val decision = PhoneControlCoordinator.evaluateWithRules(
            packageName = svc.currentPackageName(),
            action = action,
            targetLabel = combinedTarget,
            isPasswordField = isPassword,
        )
        onActionLogged(action, combinedTarget.ifEmpty { callerTarget }, decision.allowed, decision.reason)
        if (!decision.allowed) {
            return JSONObject().put("allowed", false).put("reason", decision.reason)
        }
        return when (action) {
            "screen" -> JSONObject().put("allowed", true).put("tree", svc.dumpTree())
            "tap" -> {
                val ok = svc.tapAt(
                    payload.optDouble("x", 0.0).toFloat(),
                    payload.optDouble("y", 0.0).toFloat(),
                )
                JSONObject().put("allowed", true).put("ok", ok)
            }
            "type" -> {
                val ok = svc.inputText(payload.optString("text", ""))
                JSONObject().put("allowed", true).put("ok", ok)
            }
            else -> JSONObject().put("allowed", false).put("reason", "Unknown action: $action")
        }
    }

    private class PayloadTooLargeException : RuntimeException()

    private fun readAsciiLine(input: InputStream): String? {
        val out = ByteArrayOutputStream()
        var b = input.read()
        if (b < 0) return null
        while (b >= 0) {
            if (b == '\n'.code) break
            if (b != '\r'.code) out.write(b)
            b = input.read()
        }
        return String(out.toByteArray(), Charsets.UTF_8)
    }

    private fun readFixedBody(input: InputStream, len: Int): String {
        val buf = ByteArray(len)
        var read = 0
        while (read < len) {
            val n = input.read(buf, read, len - read)
            if (n < 0) break
            read += n
        }
        return String(buf, 0, read, Charsets.UTF_8)
    }

    private fun readChunkedBody(input: InputStream, maxBytes: Int): String {
        val out = ByteArrayOutputStream()
        while (true) {
            val sizeLine = readAsciiLine(input) ?: break
            val sizeHex = sizeLine.substringBefore(";").trim()
            val chunkSize = sizeHex.toIntOrNull(16) ?: break
            if (chunkSize < 0) throw PayloadTooLargeException()
            if (chunkSize == 0) {
                while (true) {
                    val trailer = readAsciiLine(input) ?: break
                    if (trailer.isEmpty()) break
                }
                break
            }
            if (out.size() + chunkSize > maxBytes) throw PayloadTooLargeException()
            val chunk = ByteArray(chunkSize)
            var read = 0
            while (read < chunkSize) {
                val n = input.read(chunk, read, chunkSize - read)
                if (n < 0) break
                read += n
            }
            out.write(chunk, 0, read)
            readAsciiLine(input)
        }
        return String(out.toByteArray(), Charsets.UTF_8)
    }

    companion object {
        fun isLoopbackHostHeader(hostHeader: String?): Boolean {
            if (hostHeader.isNullOrBlank()) return true
            val cleaned = hostHeader.trim().lowercase(Locale.ROOT)
            val bare = if (cleaned.startsWith("[")) {
                cleaned.substringBefore("]").removePrefix("[")
            } else {
                cleaned.substringBefore(":")
            }
            return bare == "127.0.0.1" || bare == "localhost" || bare == "::1"
        }

        fun isAllowedOriginHeader(originHeader: String?): Boolean {
            if (originHeader.isNullOrBlank()) return true
            val lower = originHeader.trim().lowercase(Locale.ROOT)
            if (lower == "null") return false
            if (lower.startsWith("moz-extension://") || lower.startsWith("chrome-extension://")) {
                return true
            }
            val uri = runCatching { java.net.URI(lower) }.getOrNull() ?: return false
            val host = uri.host?.lowercase(Locale.ROOT) ?: return false
            return host == "127.0.0.1" || host == "localhost" || host == "::1"
        }

        fun constantTimeBearerMatches(authHeader: String?, expectedToken: String): Boolean {
            if (authHeader.isNullOrBlank() || expectedToken.isBlank()) return false
            val expectedBytes = "Bearer $expectedToken".toByteArray(Charsets.UTF_8)
            val actualBytes = authHeader.toByteArray(Charsets.UTF_8)
            return MessageDigest.isEqual(expectedBytes, actualBytes)
        }

        // Built once per (minimal, deferred) combination — previously
        // ~18 JSONObject trees were rebuilt on every tools/list call.
        // Callers only read/serialize the result, never mutate it.
        private val toolDefinitionsCache = ConcurrentHashMap<String, JSONArray>()

        fun toolDefinitions(
            minimalCodingOnly: Boolean = false,
            deferredToolSearch: Boolean = false,
        ): JSONArray {
            val key = "$minimalCodingOnly|$deferredToolSearch"
            return toolDefinitionsCache.computeIfAbsent(key) {
                buildToolDefinitions(minimalCodingOnly, deferredToolSearch)
            }
        }

        private fun buildToolDefinitions(
            minimalCodingOnly: Boolean,
            deferredToolSearch: Boolean,
        ): JSONArray {
            val screenTool = JSONObject()
                .put("name", "phone_screen_tree")
                .put(
                    "description",
                    "Inspect the current Android UI accessibility hierarchy (packages, coordinates, labels, clickable elements)."
                )
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject().put(
                                "target",
                                JSONObject()
                                    .put("type", "string")
                                    .put("description", "Optional audit label"),
                            ),
                        ),
                )

            val tapTool = JSONObject()
                .put("name", "phone_tap")
                .put(
                    "description",
                    "Tap Android screen coordinates (x, y). Guarded by SafetyGate against protected apps and sensitive confirmation buttons."
                )
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject()
                                .put(
                                    "x",
                                    JSONObject()
                                        .put("type", "number")
                                        .put("description", "Screen X coordinate in pixels"),
                                )
                                .put(
                                    "y",
                                    JSONObject()
                                        .put("type", "number")
                                        .put("description", "Screen Y coordinate in pixels"),
                                )
                                .put(
                                    "target",
                                    JSONObject()
                                        .put("type", "string")
                                        .put("description", "Human-readable description of target element"),
                                ),
                        )
                        .put("required", JSONArray().put("x").put("y")),
                )

            val typeTool = JSONObject()
                .put("name", "phone_type")
                .put(
                    "description",
                    "Input text into the currently focused Android field. Blocked automatically on password inputs and protected apps."
                )
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject()
                                .put(
                                    "text",
                                    JSONObject()
                                        .put("type", "string")
                                        .put("description", "Text to insert into focused field"),
                                )
                                .put(
                                    "target",
                                    JSONObject()
                                        .put("type", "string")
                                        .put("description", "Optional description of target field"),
                                ),
                        )
                        .put("required", JSONArray().put("text")),
                )

            val deviceInfoTool = JSONObject()
                .put("name", "phone_device_info")
                .put("description", "Read Android battery level, charging state, network type, free storage, memory, ABI, and Shizuku availability.")
                .put("inputSchema", JSONObject().put("type", "object").put("properties", JSONObject()))

            val notifyTool = JSONObject()
                .put("name", "phone_notify")
                .put("description", "Post or cancel a native Android notification (supports progress bar and alert channel).")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject()
                                .put("mode", JSONObject().put("type", "string").put("description", "post or cancel"))
                                .put("title", JSONObject().put("type", "string"))
                                .put("message", JSONObject().put("type", "string"))
                                .put("tag", JSONObject().put("type", "string"))
                                .put("progress", JSONObject().put("type", "integer"))
                                .put("channel", JSONObject().put("type", "string")),
                        ),
                )

            val clipboardTool = JSONObject()
                .put("name", "phone_clipboard")
                .put("description", "Read or write the Android system clipboard.")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject()
                                .put("mode", JSONObject().put("type", "string").put("description", "get or set"))
                                .put("text", JSONObject().put("type", "string")),
                        ),
                )

            val torchTool = JSONObject()
                .put("name", "phone_torch")
                .put("description", "Turn the Android camera flashlight torch on or off.")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject().put("enabled", JSONObject().put("type", "boolean")),
                        )
                        .put("required", JSONArray().put("enabled")),
                )

            val vibrateTool = JSONObject()
                .put("name", "phone_vibrate")
                .put("description", "Trigger Android haptic vibration feedback.")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put("properties", JSONObject().put("durationMs", JSONObject().put("type", "integer"))),
                )

            val toastTool = JSONObject()
                .put("name", "phone_toast")
                .put("description", "Show a short or long native Android Toast popup.")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject()
                                .put("message", JSONObject().put("type", "string"))
                                .put("long", JSONObject().put("type", "boolean")),
                        )
                        .put("required", JSONArray().put("message")),
                )

            val openUrlTool = JSONObject()
                .put("name", "phone_open_url")
                .put("description", "Open an HTTP/HTTPS URL in Android's browser.")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put("properties", JSONObject().put("url", JSONObject().put("type", "string")))
                        .put("required", JSONArray().put("url")),
                )

            val shizukuTool = JSONObject()
                .put("name", "phone_shizuku_exec")
                .put("description", "Run an ADB-level shell command via bundled Shizuku rish when available (guarded by CommandSafetyGuard).")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put("properties", JSONObject().put("command", JSONObject().put("type", "string")))
                        .put("required", JSONArray().put("command")),
                )

            val shizukuLogcatTool = JSONObject()
                .put("name", "phone_shizuku_logcat")
                .put("description", "Capture recent Android logcat output via Shizuku rish (with optional tag filter).")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject()
                                .put("tag", JSONObject().put("type", "string"))
                                .put("lines", JSONObject().put("type", "integer")),
                        ),
                )

            val shizukuInstallTool = JSONObject()
                .put("name", "phone_shizuku_install")
                .put("description", "Install an Android APK file silently via Shizuku rish (pm install -r -d).")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put("properties", JSONObject().put("apkPath", JSONObject().put("type", "string")))
                        .put("required", JSONArray().put("apkPath")),
                )

            val shizukuUiDumpTool = JSONObject()
                .put("name", "phone_shizuku_ui_dump")
                .put("description", "Dump the current Android UIAutomator XML hierarchy via Shizuku rish.")
                .put(
                    "inputSchema",
                    JSONObject().put("type", "object").put("properties", JSONObject()),
                )

            val subagentNotifyTool = JSONObject()
                .put("name", "phone_subagent_notify")
                .put("description", "Post, update, or dismiss a low-importance Android subagent progress notification with Cancel action.")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject()
                                .put("subagentId", JSONObject().put("type", "string"))
                                .put("title", JSONObject().put("type", "string"))
                                .put("message", JSONObject().put("type", "string"))
                                .put("progress", JSONObject().put("type", "integer"))
                                .put("turnId", JSONObject().put("type", "string"))
                                .put("ongoing", JSONObject().put("type", "boolean"))
                                .put("cancel", JSONObject().put("type", "boolean")),
                        ),
                )

            val browserTool = JSONObject()
                .put("name", "phone_browser")
                .put("description", "Control an isolated offscreen Android WebView browser (navigate, eval, click, type, get_text, screenshot, console_logs, close).")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject()
                                .put("action", JSONObject().put("type", "string").put("description", "navigate|eval|click|type|get_text|screenshot|console_logs|close"))
                                .put("url", JSONObject().put("type", "string"))
                                .put("selector", JSONObject().put("type", "string"))
                                .put("text", JSONObject().put("type", "string"))
                                .put("script", JSONObject().put("type", "string"))
                                .put("path", JSONObject().put("type", "string"))
                                .put("maxChars", JSONObject().put("type", "integer"))
                                .put("clear", JSONObject().put("type", "boolean")),
                        )
                        .put("required", JSONArray().put("action")),
                )

            val varInspectTool = JSONObject()
                .put("name", "var_inspect")
                .put("description", "Inspect a stored \$v_* session variable slice, JSON field, or regex grep (or list active variables with name='list').")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject()
                                .put("name", JSONObject().put("type", "string").put("description", "Variable expression (e.g. \$v_term_1, \$v_last.items[0]) or 'list'"))
                                .put("startLine", JSONObject().put("type", "integer"))
                                .put("limit", JSONObject().put("type", "integer"))
                                .put("grep", JSONObject().put("type", "string")),
                        )
                        .put("required", JSONArray().put("name")),
                )

            val toolSearchTool = JSONObject()
                .put("name", "tool_search")
                .put("description", "Search and load full JSON schemas for deferred phone/Shizuku/browser MCP tools by keyword (e.g. 'shizuku', 'browser', 'screen', 'clipboard', or 'all').")
                .put(
                    "inputSchema",
                    JSONObject()
                        .put("type", "object")
                        .put(
                            "properties",
                            JSONObject().put(
                                "query",
                                JSONObject()
                                    .put("type", "string")
                                    .put("description", "Keyword filter or 'all' to inspect deferred tool schemas"),
                            ),
                        )
                        .put("required", JSONArray().put("query")),
                )

            if (minimalCodingOnly) {
                return JSONArray()
                    .put(notifyTool)
                    .put(subagentNotifyTool)
            }

            if (deferredToolSearch) {
                return JSONArray()
                    .put(toolSearchTool)
                    .put(deviceInfoTool)
                    .put(notifyTool)
                    .put(varInspectTool)
            }

            return JSONArray()
                .put(screenTool)
                .put(tapTool)
                .put(typeTool)
                .put(deviceInfoTool)
                .put(notifyTool)
                .put(clipboardTool)
                .put(torchTool)
                .put(vibrateTool)
                .put(toastTool)
                .put(openUrlTool)
                .put(shizukuTool)
                .put(shizukuLogcatTool)
                .put(shizukuInstallTool)
                .put(shizukuUiDumpTool)
                .put(subagentNotifyTool)
                .put(browserTool)
                .put(varInspectTool)
        }

        /**
         * Dispatches an MCP JSON-RPC 2.0 request. Returns `null` for notifications (no `id`).
         */
        fun dispatchJsonRpc(
            req: JSONObject,
            minimalCodingOnly: Boolean = false,
            deferredToolSearch: Boolean = false,
            executeAction: (action: String, args: JSONObject) -> JSONObject,
        ): JSONObject? {
            val id = req.opt("id")
            val hasId = req.has("id") && id != null && id !== JSONObject.NULL
            val method = req.optString("method", "")
            val params = req.optJSONObject("params") ?: JSONObject()

            if (!hasId) {
                return null
            }

            return when (method) {
                "initialize" -> {
                    val reqProto = params.optString("protocolVersion", "2024-11-05")
                    val proto = if (reqProto.startsWith("202")) reqProto else "2024-11-05"
                    JSONObject()
                        .put("jsonrpc", "2.0")
                        .put("id", id)
                        .put(
                            "result",
                            JSONObject()
                                .put("protocolVersion", proto)
                                .put(
                                    "capabilities",
                                    JSONObject().put(
                                        "tools",
                                        JSONObject().put("listChanged", false),
                                    ),
                                )
                                .put(
                                    "serverInfo",
                                    JSONObject()
                                        .put("name", "phone-control")
                                        .put("version", "1.0.32"),
                                ),
                        )
                }

                "ping" -> JSONObject()
                    .put("jsonrpc", "2.0")
                    .put("id", id)
                    .put("result", JSONObject())

                "tools/list" -> JSONObject()
                    .put("jsonrpc", "2.0")
                    .put("id", id)
                    .put("result", JSONObject().put("tools", toolDefinitions(minimalCodingOnly, deferredToolSearch)))

                "tools/call" -> {
                    val toolName = params.optString("name", "")
                    val rawArgs = params.optJSONObject("arguments") ?: JSONObject()
                    if (toolName == "tool_search") {
                        val query = rawArgs.optString("query", "").trim().lowercase(Locale.ROOT)
                        val fullTools = toolDefinitions(minimalCodingOnly = false, deferredToolSearch = false)
                        val matched = JSONArray()
                        for (i in 0 until fullTools.length()) {
                            val t = fullTools.optJSONObject(i) ?: continue
                            val tName = t.optString("name", "").lowercase(Locale.ROOT)
                            val tDesc = t.optString("description", "").lowercase(Locale.ROOT)
                            if (query.isEmpty() || query == "all" || query == "*" ||
                                tName.contains(query) || tDesc.contains(query)
                            ) {
                                matched.put(t)
                            }
                        }
                        JSONObject()
                            .put("jsonrpc", "2.0")
                            .put("id", id)
                            .put(
                                "result",
                                JSONObject()
                                    .put(
                                        "content",
                                        JSONArray().put(
                                            JSONObject()
                                                .put("type", "text")
                                                .put(
                                                    "text",
                                                    JSONObject()
                                                        .put("count", matched.length())
                                                        .put("tools", matched)
                                                        .toString(),
                                                ),
                                        ),
                                    )
                                    .put("isError", false),
                            )
                    } else if (toolName == "var_inspect") {
                        val name = rawArgs.optString("name", "").trim()
                        val outText = if (name == "list" || name.isEmpty()) {
                            val entries = SessionVariableStore.shared.listEntries()
                            if (entries.isEmpty()) {
                                "(no stored session variables yet)"
                            } else {
                                entries.joinToString("\n") { "\$${it.name}: ${it.summary}" }
                            }
                        } else {
                            SessionVariableStore.shared.inspect(
                                nameOrExpr = name,
                                startLine = if (rawArgs.has("startLine")) rawArgs.optInt("startLine") else null,
                                limit = if (rawArgs.has("limit")) rawArgs.optInt("limit") else null,
                                grep = rawArgs.optString("grep").takeIf { it.isNotBlank() },
                            )
                        }
                        JSONObject()
                            .put("jsonrpc", "2.0")
                            .put("id", id)
                            .put(
                                "result",
                                JSONObject()
                                    .put(
                                        "content",
                                        JSONArray().put(
                                            JSONObject()
                                                .put("type", "text")
                                                .put("text", outText),
                                        ),
                                    )
                                    .put("isError", false),
                            )
                    } else {
                        val args = if (SessionVariableStore.enabled) {
                            SessionVariableStore.shared.resolveJsonArgs(rawArgs)
                        } else {
                            rawArgs
                        }
                        val action = when (toolName) {
                            "phone_screen_tree", "screen" -> "screen"
                            "phone_tap", "tap" -> "tap"
                            "phone_type", "type" -> "type"
                            "phone_device_info", "device_info", "system_info" -> "device_info"
                            "phone_notify", "notify" -> "notify"
                            "phone_clipboard", "clipboard" -> "clipboard"
                            "phone_torch", "torch" -> "torch"
                            "phone_vibrate", "vibrate" -> "vibrate"
                            "phone_toast", "toast" -> "toast"
                            "phone_open_url", "open_url" -> "open_url"
                            "phone_shizuku_exec", "shizuku_exec" -> "shizuku_exec"
                            "phone_shizuku_logcat", "shizuku_logcat" -> "shizuku_logcat"
                            "phone_shizuku_install", "shizuku_install" -> "shizuku_install"
                            "phone_shizuku_ui_dump", "shizuku_ui_dump" -> "shizuku_ui_dump"
                            "phone_subagent_notify", "subagent_notify" -> "subagent_notify"
                            "phone_browser", "browser_auto", "phone_browser_automate" -> "browser_auto"
                            else -> ""
                        }
                        if (action.isEmpty()) {
                            JSONObject()
                                .put("jsonrpc", "2.0")
                                .put("id", id)
                                .put(
                                    "error",
                                    JSONObject()
                                        .put("code", -32602)
                                        .put("message", "Unknown tool: $toolName"),
                                )
                        } else {
                            val actionResp = executeAction(action, args)
                            val allowed = actionResp.optBoolean("allowed", false)
                            val isError = !allowed || actionResp.has("error")
                            val rawText = when {
                                action == "screen" && allowed -> actionResp.optString("tree", "")
                                // Compact: this text is embedded in a
                                // JSON-RPC response serialized again by
                                // the caller — pretty-printing only
                                // inflated the payload.
                                else -> actionResp.toString()
                            }
                            val text = if (!isError && SessionVariableStore.enabled && rawText.isNotEmpty()) {
                                val entry = SessionVariableStore.shared.save(
                                    toolName = toolName.ifBlank { action },
                                    rawOutput = rawText,
                                    target = args.optString("url", args.optString("target", action)),
                                    explicitName = rawArgs.optString("save_as").takeIf { it.isNotBlank() },
                                )
                                if (rawText.length > 1_200) {
                                    SessionVariableStore.shared.formatCompactHandle(entry = entry)
                                } else {
                                    rawText
                                }
                            } else if (rawText.length > 8_000) {
                                val omitted = rawText.length - 6_500
                                "${rawText.take(4_500)}\n\n...[MCP RESPONSE TRUNCATED: $omitted middle chars omitted for token budget]...\n\n${rawText.takeLast(2_000)}"
                            } else {
                                rawText
                            }
                            JSONObject()
                                .put("jsonrpc", "2.0")
                                .put("id", id)
                                .put(
                                    "result",
                                    JSONObject()
                                        .put(
                                            "content",
                                            JSONArray().put(
                                                JSONObject()
                                                    .put("type", "text")
                                                    .put("text", text),
                                            ),
                                        )
                                        .put("isError", isError),
                                )
                        }
                    }
                }

                else -> JSONObject()
                    .put("jsonrpc", "2.0")
                    .put("id", id)
                    .put(
                        "error",
                        JSONObject()
                            .put("code", -32601)
                            .put("message", "Method not found: $method"),
                    )
            }
        }
    }
}
