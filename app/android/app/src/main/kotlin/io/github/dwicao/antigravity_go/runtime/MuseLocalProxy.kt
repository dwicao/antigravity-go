package io.github.dwicao.antigravity_go.runtime

import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Loopback HTTP CONNECT proxy that lets the static `muse` binary reach the
 * internet even when its own libc DNS cannot work on Android.
 *
 * Why this exists: the official `muse` binary is a fully static Linux build.
 * On stock Android there is no `/etc/resolv.conf` (bionic uses netd), so the
 * binary's libc resolver fails and `muse login` dies with
 * `device flow transport error: error sending request` — while the app's own
 * Java networking (which uses Android DNS) works fine. reqwest inside `muse`
 * honors `HTTPS_PROXY`/`HTTP_PROXY`, including plain-HTTP CONNECT proxies,
 * so we run a tiny loopback proxy, do DNS + TCP via Java, and hand the
 * connected socket to `muse` after the CONNECT handshake.
 *
 * Only `auth.meta.com:443` and `api.meta.ai:443` are allowed through
 * (CONNECT allowlist). Everything else gets `403 Forbidden`. The proxy binds
 * 127.0.0.1 on an ephemeral port, so nothing leaves the device except the
 * relayed TLS streams themselves.
 */
object MuseLocalProxy {
    private val allowedHosts = setOf("auth.meta.com", "api.meta.ai")

    /**
     * Test-only allowlist override (e.g. 127.0.0.1 in unit tests).
     * Never set from production code.
     */
    @Volatile
    var allowedHostsOverride: Set<String>? = null

    private val executor = BoundedExecutors.newPool(
        name = "muse-local-proxy",
        core = 2,
        max = 16,
        queueCapacity = 64,
    )
    private val running = AtomicBoolean(false)

    @Volatile
    private var server: ServerSocket? = null

    @Volatile
    var port: Int = -1
        private set

    @Volatile
    var lastError: String? = null
        private set

    /** Starts the proxy if not running; returns the loopback port, or -1. */
    @Synchronized
    fun ensureStarted(): Int {
        if (running.get() && port > 0) return port
        return try {
            val srv = ServerSocket()
            srv.reuseAddress = true
            srv.bind(InetSocketAddress("127.0.0.1", 0))
            server = srv
            port = srv.localPort
            running.set(true)
            lastError = null
            executor.submit { acceptLoop(srv) }
            port
        } catch (t: Throwable) {
            lastError = (t.message ?: t.toString()).take(300)
            running.set(false)
            port = -1
            -1
        }
    }

    @Synchronized
    fun stop() {
        running.set(false)
        runCatching { server?.close() }
        server = null
        port = -1
    }

    fun proxyEnv(): Map<String, String> {
        val p = if (running.get()) port else ensureStarted()
        if (p <= 0) return emptyMap()
        val url = "http://127.0.0.1:$p"
        return mapOf(
            "HTTPS_PROXY" to url,
            "HTTP_PROXY" to url,
            "https_proxy" to url,
            "http_proxy" to url,
            "NO_PROXY" to "localhost,127.0.0.1",
            "no_proxy" to "localhost,127.0.0.1",
        )
    }

    private fun acceptLoop(srv: ServerSocket) {
        while (running.get()) {
            try {
                val client = srv.accept()
                executor.submit { handleClient(client) }
            } catch (_: Throwable) {
                if (!running.get()) return
            }
        }
    }

    private fun handleClient(client: Socket) {
        var upstream: Socket? = null
        try {
            client.soTimeout = 30_000
            val reader = client.getInputStream().bufferedReader()
            val out = client.getOutputStream()
            val requestLine = reader.readLine() ?: return
            val parts = requestLine.split(" ")
            if (parts.size < 2 || !parts[0].equals("CONNECT", ignoreCase = true)) {
                out.write("HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\n\r\n".toByteArray())
                out.flush()
                return
            }
            // Consume headers.
            var line: String?
            do {
                line = reader.readLine()
            } while (line != null && line.isNotEmpty())

            val authority = parts[1]
            val host = authority.substringBefore(":").lowercase()
            val portNum = authority.substringAfter(":", "443").toIntOrNull() ?: 443
            val allowed = allowedHostsOverride ?: allowedHosts
            // Test override may allow loopback with any port.
            val portOk = portNum == 443 || (allowedHostsOverride != null && host == "127.0.0.1")
            if (host !in allowed || !portOk) {
                out.write("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n".toByteArray())
                out.flush()
                return
            }
            // DNS + TCP via Java (Android netd) — this is the whole point.
            val addr = InetAddress.getByName(host)
            val up = Socket()
            upstream = up
            up.soTimeout = 30_000
            up.connect(InetSocketAddress(addr, portNum), 15_000)
            out.write("HTTP/1.1 200 Connection Established\r\n\r\n".toByteArray())
            out.flush()
            relay(client, up)
        } catch (_: Throwable) {
            // Best-effort relay; failures just close the tunnel.
        } finally {
            runCatching { upstream?.close() }
            runCatching { client.close() }
        }
    }

    private fun relay(a: Socket, b: Socket) {
        // One direction on the pool (was: a raw Thread per connection),
        // both with 64 KB buffers (was: copyTo's 8 KB default).
        val future = runCatching {
            executor.submit {
                copyBuffered(a.getInputStream(), b.getOutputStream())
                runCatching { a.close() }
                runCatching { b.close() }
            }
        }.getOrNull()
        try {
            copyBuffered(b.getInputStream(), a.getOutputStream())
        } catch (_: Throwable) {}
        runCatching { a.close() }
        runCatching { b.close() }
        runCatching { future?.get(1000, java.util.concurrent.TimeUnit.MILLISECONDS) }
    }

    private fun copyBuffered(input: InputStream, output: OutputStream) {
        val buf = ByteArray(64 * 1024)
        var n: Int
        while (input.read(buf).also { n = it } >= 0) {
            if (n == 0) continue
            output.write(buf, 0, n)
        }
        output.flush()
    }
}
