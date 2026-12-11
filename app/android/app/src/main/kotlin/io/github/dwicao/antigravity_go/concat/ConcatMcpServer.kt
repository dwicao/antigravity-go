package io.github.dwicao.antigravity_go.concat

import io.github.dwicao.antigravity_go.phone.PhoneMcpServer
import io.github.dwicao.antigravity_go.runtime.BoundedExecutors
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.InetAddress
import java.net.ServerSocket
import java.security.SecureRandom
import java.util.Locale
import java.util.UUID
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Loopback HTTP MCP (Streamable HTTP, plain-JSON responses) bridge to the
 * Concat video editor's own stdio MCP server (`concat --mcp`).
 *
 * Antigravity Go's ACP agent is handed HTTP MCP servers, and its OpenAI-compat
 * tool loop only speaks HTTP MCP (see `McpHttpClient`), while Concat speaks
 * MCP over stdio. This bridge closes that gap the same way `PhoneMcpServer`
 * serves phone control: a bearer-token-guarded server on `127.0.0.1` that
 * forwards `tools/list` / `tools/call` to a long-lived `concat --mcp`
 * subprocess and hands the results back. The subprocess is the real editor
 * engine (headless mode: projects, edits, previews and exports happen in
 * that process), so every Concat tool - animations, effects, transitions,
 * captions, speech, export - is reachable unchanged.
 *
 * Guarded like the phone server: loopback Host/Origin checks and a
 * per-session bearer token (constant-time compared).
 */
class ConcatMcpServer {
    // One bridge worker can block for a whole Concat `export_wait`
    // (up to its 600 s cap), so the pool is small but the socket read
    // timeout must outlast the longest legitimate call.
    private val executor = ThreadPoolExecutor(
        2,
        4,
        30L,
        TimeUnit.SECONDS,
        SynchronousQueue(),
        BoundedExecutors.namedDaemonFactory("concat-mcp"),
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

    // ---- subprocess side -------------------------------------------------

    @Volatile
    private var binary: File? = null

    @Volatile
    private var roots: List<String> = emptyList()

    @Volatile
    private var args: List<String> = listOf("--mcp", "headless")

    @Volatile
    private var libDir: File? = null

    /** Serializes subprocess calls: the stdio server answers one at a time. */
    private val callLock = ReentrantLock()

    private var proc: Process? = null
    private var procWriter: OutputStreamWriter? = null
    private val incoming = LinkedBlockingQueue<String>()
    private var nextId: Long = 100

    @Volatile
    private var cachedTools: JSONArray? = null

    private val stderrTail = ArrayDeque<String>()

    /**
     * Points the bridge at a Concat binary. A changed binary, roots list or
     * mode kills the subprocess (respawned on the next call) and drops the
     * cached tool list; the HTTP socket and token are untouched.
     */
    fun configure(binary: File, roots: List<String>, args: List<String>, libDir: File? = null) {
        val changed = this.binary?.absolutePath != binary.absolutePath ||
            this.roots != roots ||
            this.args != args ||
            this.libDir?.absolutePath != libDir?.absolutePath
        this.binary = binary
        this.roots = roots
        this.args = args
        this.libDir = libDir
        if (changed) {
            synchronized(stderrTail) { stderrTail.clear() }
            cachedTools = null
            stopProcess()
        }
    }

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
        }, "concat-mcp-accept").apply { isDaemon = true }.start()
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
        stopProcess()
    }

    fun isRunning(): Boolean = serverSocket != null && port != null

    /** The last lines the Concat subprocess wrote to stderr (diagnostics). */
    fun lastStderrLines(): List<String> = synchronized(stderrTail) { stderrTail.toList() }

    private fun stopProcess() {
        val p = proc
        proc = null
        procWriter = null
        incoming.clear()
        try {
            p?.destroyForcibly()
        } catch (_: Throwable) {}
    }

    /**
     * Spawns `concat --mcp <mode>` (once) and speaks the MCP handshake to
     * it. Throws [IllegalStateException] with a human-readable reason when
     * no binary is configured or the process will not start - the bridge
     * surfaces that as the tool call's error instead of hanging.
     */
    private fun ensureProcess() {
        val running = proc
        if (running != null && running.isAlive && procWriter != null) return
        val bin = binary
            ?: throw IllegalStateException(
                "No Concat binary is configured. Install Concat or set \"binary\" in " +
                    "~/.gemini/config/concat_mcp.json.",
            )
        if (!bin.isFile || !bin.canExecute()) {
            throw IllegalStateException("Concat binary is not executable: ${bin.absolutePath}")
        }
        stopProcess()
        val pb = ProcessBuilder(listOf(bin.absolutePath) + args)
        pb.environment()["CONCAT_MCP_ROOTS"] =
            roots.joinToString(File.pathSeparator)
        // The installed bundle's libraries ride along in app-private
        // storage; the OS supplies the rest.
        libDir?.let { pb.environment()["LD_LIBRARY_PATH"] = it.absolutePath }
        val workDir = roots.firstOrNull { File(it).isDirectory }
        if (workDir != null) pb.directory(File(workDir))
        val process = pb.start()
        proc = process
        val writer = OutputStreamWriter(process.outputStream, Charsets.UTF_8)
        procWriter = writer
        Thread({
            try {
                BufferedReader(InputStreamReader(process.inputStream, Charsets.UTF_8)).use { reader ->
                    reader.forEachLine { line -> incoming.put(line) }
                }
            } catch (_: Throwable) {}
        }, "concat-mcp-stdout").apply { isDaemon = true }.start()
        Thread({
            try {
                BufferedReader(InputStreamReader(process.errorStream, Charsets.UTF_8)).use { reader ->
                    reader.forEachLine { line ->
                        synchronized(stderrTail) {
                            stderrTail.addLast(line)
                            while (stderrTail.size > 20) stderrTail.removeFirst()
                        }
                    }
                }
            } catch (_: Throwable) {}
        }, "concat-mcp-stderr").apply { isDaemon = true }.start()
        // MCP handshake (legacy era; the engine serves it in every mode).
        val initParams = JSONObject()
            .put("protocolVersion", "2025-06-18")
            .put("capabilities", JSONObject())
            .put(
                "clientInfo",
                JSONObject()
                    .put("name", "antigravity-go-concat-bridge")
                    .put("version", "1"),
            )
        rpcLocked("initialize", initParams, INIT_TIMEOUT_MS)
        writeLine(
            JSONObject()
                .put("jsonrpc", "2.0")
                .put("method", "notifications/initialized"),
        )
    }

    private fun writeLine(message: JSONObject) {
        val writer = procWriter ?: throw IllegalStateException("Concat subprocess is not running")
        writer.write(message.toString())
        writer.write("\n")
        writer.flush()
    }

    /**
     * One request/response round trip against the subprocess. Notifications
     * (progress and the like) are read past - an HTTP caller that wants
     * progress asks with `job_wait` / `export_wait` instead.
     */
    private fun rpcLocked(method: String, params: JSONObject, timeoutMs: Long): JSONObject {
        val id = nextId++
        writeLine(
            JSONObject()
                .put("jsonrpc", "2.0")
                .put("id", id)
                .put("method", method)
                .put("params", params),
        )
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        while (true) {
            if (proc?.isAlive != true) {
                stopProcess()
                throw IllegalStateException(
                    "Concat subprocess exited while handling $method. " +
                        lastStderrLines().lastOrNull()?.let { "Last log: $it" } ?: "",
                )
            }
            val remainingMs = TimeUnit.NANOSECONDS.toMillis(deadline - System.nanoTime())
            if (remainingMs <= 0) {
                stopProcess()
                throw IllegalStateException("Concat subprocess did not answer $method in time")
            }
            val line = incoming.poll(minOf(remainingMs, 500L), TimeUnit.MILLISECONDS) ?: continue
            val msg = runCatching { JSONObject(line) }.getOrNull() ?: continue
            if (msg.optLong("id", -1L) != id) continue
            msg.optJSONObject("error")?.let { error ->
                throw IllegalStateException(
                    "Concat $method failed: ${error.optString("message", "unknown error")}",
                )
            }
            return msg.optJSONObject("result") ?: JSONObject()
        }
    }

    /**
     * Forwards one MCP method to the subprocess and returns its `result`.
     * `tools/list` is cached (the tool set cannot change under a fixed
     * binary); everything else goes through uncached, serialized.
     */
    private fun forwardToConcat(method: String, params: JSONObject): JSONObject =
        callLock.withLock {
            ensureProcess()
            when (method) {
                "tools/list" -> {
                    cachedTools?.let { return@withLock JSONObject().put("tools", it) }
                    val result = rpcLocked(method, params, CALL_TIMEOUT_MS)
                    result.optJSONArray("tools")?.let { cachedTools = it }
                    result
                }
                "tools/call" -> rpcLocked(method, params, CALL_TIMEOUT_MS)
                else -> rpcLocked(method, params, CALL_TIMEOUT_MS)
            }
        }

    // ---- HTTP side --------------------------------------------------------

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
            // Long: a legitimate `export_wait` tool call blocks for minutes.
            sock.soTimeout = 700_000
            val input = BufferedInputStream(sock.getInputStream())
            val reqLine = readAsciiLine(input) ?: return
            val reqParts = reqLine.split(" ")
            val httpMethod = reqParts.getOrNull(0)?.uppercase() ?: "POST"

            var contentLen = -1
            var isChunked = false
            var authHeader: String? = null
            var hostHeader: String? = null
            var originHeader: String? = null
            while (true) {
                val h = readAsciiLine(input) ?: break
                if (h.isEmpty()) break
                val lower = h.lowercase(Locale.ROOT)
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

            if (!PhoneMcpServer.isLoopbackHostHeader(hostHeader) ||
                !PhoneMcpServer.isAllowedOriginHeader(originHeader)
            ) {
                writeJsonResponse(
                    sock,
                    "403 Forbidden",
                    JSONObject().put("error", "Cross-origin or non-loopback Host rejected"),
                )
                return
            }

            val expectedToken = authToken
            if (expectedToken != null &&
                !PhoneMcpServer.constantTimeBearerMatches(authHeader, expectedToken)
            ) {
                writeJsonResponse(
                    sock,
                    "401 Unauthorized",
                    JSONObject().put("error", "Missing or invalid bearer token"),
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
                    JSONObject().put("error", "Payload exceeds 1 MB limit"),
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
                    JSONObject().put("error", "Payload exceeds 1 MB limit"),
                )
                return
            }

            val payload = try {
                if (body.isNotBlank()) JSONObject(body) else JSONObject()
            } catch (_: Throwable) {
                writeJsonResponse(
                    sock,
                    "400 Bad Request",
                    JSONObject().put("error", "Invalid JSON payload"),
                )
                return
            }

            val sidHeaders = mcpSessionId?.let { mapOf("Mcp-Session-Id" to it) } ?: emptyMap()
            val rpcResp = dispatchJsonRpc(payload) { method, params ->
                forwardToConcat(method, params)
            }
            if (rpcResp == null) {
                writeHttpResponse(sock, "202 Accepted", null, sidHeaders)
            } else {
                writeJsonResponse(sock, "200 OK", rpcResp, sidHeaders)
            }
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
        private const val INIT_TIMEOUT_MS = 30_000L

        // Above Concat's own longest wait (`export_wait` caps at 600 s).
        private const val CALL_TIMEOUT_MS = 660_000L

        const val SERVER_NAME = "concat"

        /**
         * Dispatches one MCP JSON-RPC request. `initialize` and `ping` are
         * answered locally (the bridge is the HTTP endpoint the client
         * connected to); `tools/list` and `tools/call` go to [backend],
         * which returns the `result` object or throws with the reason to
         * show. Returns `null` for notifications (no `id`).
         */
        fun dispatchJsonRpc(
            req: JSONObject,
            backend: (method: String, params: JSONObject) -> JSONObject,
        ): JSONObject? {
            val id = req.opt("id")
            val hasId = req.has("id") && id != null && id !== JSONObject.NULL
            val method = req.optString("method", "")
            val params = req.optJSONObject("params") ?: JSONObject()

            if (!hasId) return null

            fun error(code: Int, message: String): JSONObject =
                JSONObject()
                    .put("jsonrpc", "2.0")
                    .put("id", id)
                    .put(
                        "error",
                        JSONObject().put("code", code).put("message", message),
                    )

            return when (method) {
                "initialize" -> {
                    val reqProto = params.optString("protocolVersion", "2025-06-18")
                    val proto = if (reqProto.startsWith("202")) reqProto else "2025-06-18"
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
                                        .put("name", SERVER_NAME)
                                        .put("version", "antigravity-go-bridge"),
                                )
                                .put(
                                    "instructions",
                                    "Concat is a video editor; these tools edit its projects. " +
                                        "Call concat_version first when unsure, timeline_read for " +
                                        "the ids of lanes, clips and media, animations_list and " +
                                        "effects_list for movement and looks (effects, transitions, " +
                                        "audio treatments), preview_frame to check a frame, and " +
                                        "export_start then export_wait to render. Edits live in " +
                                        "memory until project_save.",
                                ),
                        )
                }

                "ping" -> JSONObject()
                    .put("jsonrpc", "2.0")
                    .put("id", id)
                    .put("result", JSONObject())

                "tools/list", "tools/call" -> try {
                    val result = backend(method, params)
                    JSONObject()
                        .put("jsonrpc", "2.0")
                        .put("id", id)
                        .put("result", result)
                } catch (e: Throwable) {
                    error(-32000, e.message ?: "Concat bridge backend failed")
                }

                else -> error(-32601, "Method not found: $method")
            }
        }
    }
}
