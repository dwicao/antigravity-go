package io.github.dwicao.antigravity_go.runtime

import java.io.File
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.URL
import java.security.MessageDigest
import java.security.cert.X509Certificate
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLHandshakeException

/**
 * Staged network diagnostics for Muse Code subscription login from Android.
 *
 * `muse login` fails with `device flow transport error: error sending request`
 * when the phone cannot complete even the first HTTPS request to
 * `auth.meta.com`. That message alone says nothing about WHICH stage broke,
 * so this probes each stage separately — DNS, TCP connect, TLS handshake
 * (+ peer certificate dates, to catch wrong phone clock), and the real
 * device-authorization POST — and returns a structured report for the UI.
 */
object MuseNetworkDiag {
    const val DEVICE_AUTH_URL = "https://auth.meta.com/oidc/device/authorization/"
    const val DEVICE_CLIENT_ID = "1031625952748946"
    const val API_PING_URL = "https://api.meta.ai/muse-code/channels/muse-stable"

    data class StageResult(
        val ok: Boolean,
        val detail: String,
        val millis: Long = -1,
    )

    fun diagnose(): Map<String, Any?> {
        val report = LinkedHashMap<String, Any?>()
        val host = runCatching { URL(DEVICE_AUTH_URL).host }.getOrDefault("auth.meta.com")

        // Stage 1: DNS.
        var dnsOk = false
        var dnsDetail = ""
        var dnsMs = -1L
        try {
            val t0 = android.os.SystemClock.elapsedRealtime()
            val addrs = InetAddress.getAllByName(host)
            dnsMs = android.os.SystemClock.elapsedRealtime() - t0
            dnsOk = addrs.isNotEmpty()
            dnsDetail = if (dnsOk) {
                "resolved ${addrs.size} addr(s): ${addrs.take(3).joinToString { it.hostAddress ?: "?" }} (${dnsMs}ms)"
            } else {
                "no addresses"
            }
        } catch (t: Throwable) {
            dnsDetail = "DNS failed: ${(t.message ?: t.toString()).take(300)}"
        }
        report["dns"] = mapOf("ok" to dnsOk, "detail" to dnsDetail, "ms" to dnsMs)

        // Stage 2: TCP connect to 443.
        var tcpOk = false
        var tcpDetail = ""
        var tcpMs = -1L
        try {
            val t0 = android.os.SystemClock.elapsedRealtime()
            val socket = java.net.Socket()
            socket.connect(java.net.InetSocketAddress(host, 443), 10_000)
            tcpMs = android.os.SystemClock.elapsedRealtime() - t0
            socket.close()
            tcpOk = true
            tcpDetail = "TCP 443 connected (${tcpMs}ms)"
        } catch (t: Throwable) {
            tcpDetail = "TCP connect failed: ${(t.message ?: t.toString()).take(300)}"
        }
        report["tcp"] = mapOf("ok" to tcpOk, "detail" to tcpDetail, "ms" to tcpMs)

        // Stage 3: TLS handshake + peer cert validity window.
        var tlsOk = false
        var tlsDetail = ""
        var tlsMs = -1L
        try {
            val t0 = android.os.SystemClock.elapsedRealtime()
            val conn = (URL("https://$host/").openConnection() as HttpsURLConnection).apply {
                connectTimeout = 10_000
                readTimeout = 10_000
            }
            try {
                conn.connect()
                tlsMs = android.os.SystemClock.elapsedRealtime() - t0
                val certs = runCatching { conn.serverCertificates }.getOrNull()
                val leaf = certs?.firstOrNull() as? X509Certificate
                tlsOk = true
                tlsDetail = if (leaf != null) {
                    "TLS OK (${tlsMs}ms), leaf CN=${leaf.subjectX500Principal.name.take(80)}, valid ${leaf.notBefore}..${leaf.notAfter}, phone time=${java.util.Date()}"
                } else {
                    "TLS OK (${tlsMs}ms), no peer cert inspected"
                }
            } finally {
                conn.disconnect()
            }
        } catch (t: Throwable) {
            val kind = when (t) {
                is SSLHandshakeException -> "TLS handshake failed"
                is java.security.cert.CertificateException -> "certificate rejected"
                else -> "TLS failed"
            }
            tlsDetail = "$kind: ${(t.message ?: t.toString()).take(300)} — check phone date/time (Settings → System → Date & time → Automatic) and VPN/ad-blocker"
        }
        report["tls"] = mapOf("ok" to tlsOk, "detail" to tlsDetail, "ms" to tlsMs)

        // Stage 4: real device-authorization POST (same call the login starts with).
        var postOk = false
        var postDetail = ""
        var postMs = -1L
        if (tlsOk) {
            try {
                val t0 = android.os.SystemClock.elapsedRealtime()
                val conn = (URL(DEVICE_AUTH_URL).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 15_000
                    readTimeout = 15_000
                    requestMethod = "POST"
                    doOutput = true
                    setRequestProperty("Accept", "application/json")
                    setRequestProperty("Content-Type", "application/x-www-form-urlencoded")
                    setRequestProperty("User-Agent", "muse-code/launcher-4")
                }
                try {
                    val body = "client_id=$DEVICE_CLIENT_ID"
                    conn.outputStream.use { it.write(body.toByteArray()) }
                    val code = conn.responseCode
                    postMs = android.os.SystemClock.elapsedRealtime() - t0
                    postOk = code in 200..299
                    postDetail = if (postOk) {
                        val snippet = runCatching {
                            conn.inputStream.bufferedReader().readText().take(160)
                        }.getOrDefault("")
                        "HTTP $code (${postMs}ms): $snippet"
                    } else {
                        val err = runCatching {
                            (conn.errorStream ?: conn.inputStream).bufferedReader().readText().take(300)
                        }.getOrDefault("")
                        "HTTP $code (${postMs}ms): $err"
                    }
                } finally {
                    conn.disconnect()
                }
            } catch (t: Throwable) {
                postDetail = "POST failed (transport): ${(t.message ?: t.toString()).take(300)}"
            }
        } else {
            postDetail = "skipped (TLS failed)"
        }
        report["devicePost"] = mapOf("ok" to postOk, "detail" to postDetail, "ms" to postMs)

        // Stage 5: api.meta.ai reachability (turns/usage path).
        var apiOk = false
        var apiDetail = ""
        try {
            val conn = (URL(API_PING_URL).openConnection() as HttpURLConnection).apply {
                connectTimeout = 10_000
                readTimeout = 10_000
                setRequestProperty("User-Agent", "muse-code/launcher-4")
            }
            try {
                val code = conn.responseCode
                apiOk = code in 200..299
                apiDetail = "HTTP $code $API_PING_URL"
            } finally {
                conn.disconnect()
            }
        } catch (t: Throwable) {
            apiDetail = "unreachable: ${(t.message ?: t.toString()).take(300)}"
        }
        report["api"] = mapOf("ok" to apiOk, "detail" to apiDetail)
        report["resolvConf"] = resolvConfStatus()

        val resolvOk = (report["resolvConf"] as? Map<*, *>)?.get("ok") == true
        report["allOk"] = dnsOk && tcpOk && tlsOk && postOk
        report["recommendation"] = when {
            !dnsOk -> "DNS cannot resolve $host. Check Wi-Fi/mobile data, disable private-DNS/VPN/ad-blocker, or try the other network (Wi-Fi ↔ mobile data)."
            !tcpOk -> "TCP to $host:443 is blocked. A firewall, VPN, or captive portal is likely — try mobile data or another Wi-Fi."
            !tlsOk -> "TLS fails. Fix phone date/time (automatic), disable TLS-intercepting VPN/ad-block, then retry."
            !postOk -> "TLS works but the device-flow request fails ($postDetail). Retry; if stable, your network may proxy/filter POSTs — try mobile data."
            !apiOk -> "Login endpoint OK but api.meta.ai unreachable ($apiDetail) — turns/usage may fail; same network advice applies."
            !resolvOk -> "Java networking works, but /etc/resolv.conf is missing/unreadable, so libc DNS inside the static muse binary will fail. Run in the in-app terminal: cat /etc/resolv.conf ; getprop net.dns1, then report the output."
            else -> "All network stages pass — the login failure is not the network. See the error tails for the CLI-side cause."
        }
        return report
    }

    /**
     * Proxy env passthrough for every `muse` child process. Android apps don't
     * inherit shell proxy vars; JVM system properties may carry them (e.g.
     * when set programmatically), so mirror them into env vars `muse`/reqwest
     * honor. Existing env values win.
     */
    fun proxyEnv(): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        fun sysProp(name: String): String? =
            runCatching { System.getProperty(name)?.takeIf { it.isNotBlank() } }.getOrNull()
        val httpsHost = sysProp("https.proxyHost")
        val httpsPort = sysProp("https.proxyPort") ?: "8080"
        val httpHost = sysProp("http.proxyHost") ?: httpsHost
        val httpPort = sysProp("http.proxyPort") ?: httpsPort
        if (!httpsHost.isNullOrBlank() && System.getenv("HTTPS_PROXY").isNullOrBlank() && System.getenv("https_proxy").isNullOrBlank()) {
            out["HTTPS_PROXY"] = "http://$httpsHost:$httpsPort"
        }
        if (!httpHost.isNullOrBlank() && System.getenv("HTTP_PROXY").isNullOrBlank() && System.getenv("http_proxy").isNullOrBlank()) {
            out["HTTP_PROXY"] = "http://$httpHost:$httpPort"
        }
        runCatching { System.getenv("NO_PROXY") ?: System.getenv("no_proxy") }?.getOrNull()?.let { noProxy ->
            if (noProxy.isNotBlank() && System.getenv("NO_PROXY").isNullOrBlank()) {
                out["NO_PROXY"] = noProxy
            }
        }
        return out
    }

    /**
     * What the *native* `muse` binary sees for DNS: glibc/musl resolvers read
     * /etc/resolv.conf, which does not exist on stock Android (bionic uses
     * netd). If this file is missing or has no nameserver, libc-based DNS
     * inside `muse` fails even while Java networking works fine.
     */
    fun resolvConfStatus(): Map<String, Any?> {
        val candidates = listOf("/etc/resolv.conf", "/system/etc/resolv.conf")
        for (path in candidates) {
            val f = java.io.File(path)
            if (!f.isFile || !f.canRead()) continue
            val content = runCatching { f.readText() }.getOrDefault("")
            val servers = content.lines()
                .map { it.trim() }
                .filter { it.startsWith("nameserver") }
                .mapNotNull { it.split(Regex("\\s+")).getOrNull(1) }
            return mapOf(
                "path" to path,
                "readable" to true,
                "nameserverCount" to servers.size,
                "nameservers" to servers.take(4),
                "ok" to servers.isNotEmpty(),
            )
        }
        return mapOf(
            "path" to null,
            "readable" to false,
            "nameserverCount" to 0,
            "nameservers" to emptyList<String>(),
            "ok" to false,
            "detail" to "no readable resolv.conf — libc DNS inside muse will fail; use the terminal (`getprop net.dns1`) to confirm phone DNS",
        )
    }

    fun sha256Hex(bytes: ByteArray): String {
        val md = MessageDigest.getInstance("SHA-256")
        return md.digest(bytes).joinToString("") { "%02x".format(it) }
    }
}
