package io.github.dwicao.antigravity_go.runtime

import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MuseLocalProxyTest {
    @Test
    fun startsOnLoopbackAndPublishesEnv() {
        val port = MuseLocalProxy.ensureStarted()
        try {
            assertTrue(port > 0)
            val env = MuseLocalProxy.proxyEnv()
            assertEquals("http://127.0.0.1:$port", env["HTTPS_PROXY"])
            assertEquals("http://127.0.0.1:$port", env["HTTP_PROXY"])
            // Only loopback bypasses.
            assertTrue((env["NO_PROXY"] ?: "").contains("127.0.0.1"))
        } finally {
            MuseLocalProxy.stop()
        }
    }

    @Test
    fun rejectsNonAllowlistedHostsWith403() {
        val port = MuseLocalProxy.ensureStarted()
        try {
            Socket().use { s ->
                s.connect(InetSocketAddress("127.0.0.1", port), 5_000)
                s.soTimeout = 5_000
                s.getOutputStream().write(
                    "CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n".toByteArray(),
                )
                s.getOutputStream().flush()
                val status = BufferedReader(InputStreamReader(s.getInputStream())).readLine()
                assertTrue(status?.contains("403") == true)
            }
        } finally {
            MuseLocalProxy.stop()
        }
    }

    @Test
    fun rejectsNonConnectMethodsWith405() {
        val port = MuseLocalProxy.ensureStarted()
        try {
            Socket().use { s ->
                s.connect(InetSocketAddress("127.0.0.1", port), 5_000)
                s.soTimeout = 5_000
                s.getOutputStream().write("GET http://auth.meta.com/ HTTP/1.1\r\n\r\n".toByteArray())
                s.getOutputStream().flush()
                val status = BufferedReader(InputStreamReader(s.getInputStream())).readLine()
                assertTrue(status?.contains("405") == true)
            }
        } finally {
            MuseLocalProxy.stop()
        }
    }

    @Test
    fun relaysBytesThroughEstablishedTunnel() {
        val received = java.util.concurrent.CountDownLatch(1)
        val got = StringBuilder()
        val upstream = ServerSocket(0, 50, java.net.InetAddress.getByName("127.0.0.1"))
        val upstreamPort = upstream.localPort
        val acceptThread = Thread {
            try {
                upstream.accept().use { u ->
                    val buf = ByteArray(5)
                    var read = 0
                    while (read < 5) {
                        val n = u.getInputStream().read(buf, read, 5 - read)
                        if (n < 0) break
                        read += n
                    }
                    got.append(String(buf, 0, read))
                    u.getOutputStream().write("WORLD".toByteArray())
                    u.getOutputStream().flush()
                    received.countDown()
                }
            } catch (_: Throwable) {
            }
        }.apply { isDaemon = true; start() }
        MuseLocalProxy.allowedHostsOverride = setOf("127.0.0.1")
        try {
            val port = MuseLocalProxy.ensureStarted()
            Socket().use { s ->
                s.connect(InetSocketAddress("127.0.0.1", port), 5_000)
                s.soTimeout = 10_000
                val out = s.getOutputStream()
                out.write(
                    "CONNECT 127.0.0.1:$upstreamPort HTTP/1.1\r\nHost: 127.0.0.1:$upstreamPort\r\n\r\n".toByteArray(),
                )
                out.flush()
                val reader = BufferedReader(InputStreamReader(s.getInputStream()))
                val status = reader.readLine()
                assertTrue(status?.contains("200") == true)
                // blank line ends headers
                assertEquals("", reader.readLine())
                out.write("HELLO".toByteArray())
                out.flush()
                // Fixed-length ping-pong: no half-close. The upstream echoes
                // WORLD after reading HELLO, then closes; relay threads are
                // daemon and end when the test closes the sockets.
                val reply = CharArray(5)
                var read = 0
                while (read < 5) {
                    val n = reader.read(reply, read, 5 - read)
                    if (n < 0) break
                    read += n
                }
                assertTrue(received.await(10, TimeUnit.SECONDS))
                assertEquals("HELLO", got.toString())
                assertEquals("WORLD", String(reply))
            }
        } finally {
            MuseLocalProxy.allowedHostsOverride = null
            runCatching { upstream.close() }
            MuseLocalProxy.stop()
        }
    }
}
