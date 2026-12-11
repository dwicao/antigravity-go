package io.github.dwicao.antigravity_go.concat

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.nio.file.Files

class ConcatMcpServerTest {
    @Test
    fun initializePingAndNotificationsAreAnsweredLocally() {
        val initReq = JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", 1)
            .put("method", "initialize")
            .put("params", JSONObject().put("protocolVersion", "2025-06-18"))

        val initResp = ConcatMcpServer.dispatchJsonRpc(initReq) { _, _ -> JSONObject() }
        assertNotNull(initResp)
        assertEquals(1, initResp!!.getInt("id"))
        assertEquals(
            "concat",
            initResp.getJSONObject("result").getJSONObject("serverInfo").getString("name"),
        )
        assertEquals(
            "2025-06-18",
            initResp.getJSONObject("result").getString("protocolVersion"),
        )

        val pingResp = ConcatMcpServer.dispatchJsonRpc(
            JSONObject().put("jsonrpc", "2.0").put("id", 2).put("method", "ping"),
        ) { _, _ -> JSONObject() }!!
        assertEquals(2, pingResp.getInt("id"))
        assertNotNull(pingResp.getJSONObject("result"))

        val notif = JSONObject()
            .put("jsonrpc", "2.0")
            .put("method", "notifications/initialized")
        assertNull(ConcatMcpServer.dispatchJsonRpc(notif) { _, _ -> JSONObject() })
    }

    @Test
    fun toolsCallForwardsAndBackendFailureBecomesJsonRpcError() {
        val callReq = JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", 9)
            .put("method", "tools/call")
            .put(
                "params",
                JSONObject()
                    .put("name", "timeline_read")
                    .put("arguments", JSONObject().put("path", "/tmp/Cut")),
            )

        var seenMethod = ""
        var seenTool = ""
        val okResp = ConcatMcpServer.dispatchJsonRpc(callReq) { method, params ->
            seenMethod = method
            seenTool = params.optString("name")
            JSONObject().put("content", org.json.JSONArray()).put("isError", false)
        }!!
        assertEquals("tools/call", seenMethod)
        assertEquals("timeline_read", seenTool)
        assertEquals(9, okResp.getInt("id"))

        val failResp = ConcatMcpServer.dispatchJsonRpc(callReq) { _, _ ->
            throw IllegalStateException("Concat binary is not executable: /nope/concat")
        }!!
        assertEquals(
            -32000,
            failResp.getJSONObject("error").getInt("code"),
        )
        assertTrue(
            failResp.getJSONObject("error").getString("message").contains("not executable"),
        )
    }

    @Test
    fun unknownMethodIsMethodNotFound() {
        val resp = ConcatMcpServer.dispatchJsonRpc(
            JSONObject().put("jsonrpc", "2.0").put("id", 3).put("method", "resources/list"),
        ) { _, _ -> JSONObject() }!!
        assertEquals(-32601, resp.getJSONObject("error").getInt("code"))
    }

    /**
     * A fake `concat --mcp` (a shell script speaking newline JSON-RPC)
     * behind the real HTTP server: initialize, tools/list and tools/call
     * round-trip, and a bad bearer token is refused.
     */
    @Test
    fun bridgeProxiesToStdioSubprocessOverHttp() {
        assumeTrue(File("/bin/sh").exists())
        val dir = Files.createTempDirectory("concat-bridge-test").toFile()
        val fake = File(dir, "concat")
        fake.writeText(
            """
            #!/bin/sh
            while IFS= read -r line; do
              case "${'$'}line" in
                *'"method":"notifications/'*) continue ;;
              esac
              id=${'$'}(printf %s "${'$'}line" | sed -n 's/.*"id": *\([0-9][0-9]*\).*/\1/p')
              [ -n "${'$'}id" ] || continue
              case "${'$'}line" in
                *tools/call*)
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"{}"}],"structuredContent":{"timeline":{}},"isError":false}}\n' "${'$'}id" ;;
                *tools/list*)
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"tools":[{"name":"timeline_read","description":"read","inputSchema":{"type":"object"}}]}}\n' "${'$'}id" ;;
                *initialize*)
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"concat","version":"fake"}}}\n' "${'$'}id" ;;
                *)
                  printf '{"jsonrpc":"2.0","id":%s,"result":{}}\n' "${'$'}id" ;;
              esac
            done
            """.trimIndent(),
        )
        fake.setExecutable(true)

        val server = ConcatMcpServer()
        server.configure(fake, listOf(dir.absolutePath), listOf("headless"))
        val port = server.start()
        try {
            val token = server.authToken!!
            val listed = httpPost(port, token, toolsListRequest())
            assertEquals(200, listed.first)
            val tools = JSONObject(listed.second)
                .getJSONObject("result")
                .getJSONArray("tools")
            assertEquals("timeline_read", tools.getJSONObject(0).getString("name"))

            val called = httpPost(port, token, toolsCallRequest())
            assertEquals(200, called.first)
            val result = JSONObject(called.second).getJSONObject("result")
            assertTrue(result.has("structuredContent"))

            val refused = httpPost(port, "wrong-token", toolsListRequest())
            assertEquals(401, refused.first)
        } finally {
            server.stop()
            dir.deleteRecursively()
        }
    }

    private fun toolsListRequest(): String =
        JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", 2)
            .put("method", "tools/list")
            .toString()

    private fun toolsCallRequest(): String =
        JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", 3)
            .put("method", "tools/call")
            .put(
                "params",
                JSONObject()
                    .put("name", "timeline_read")
                    .put("arguments", JSONObject().put("path", "/tmp/Cut")),
            )
            .toString()

    private fun httpPost(port: Int, token: String, body: String): Pair<Int, String> {
        val conn = URL("http://127.0.0.1:$port/mcp").openConnection() as HttpURLConnection
        conn.requestMethod = "POST"
        conn.setRequestProperty("Authorization", "Bearer $token")
        conn.setRequestProperty("Content-Type", "application/json")
        conn.doOutput = true
        conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
        val code = conn.responseCode
        val stream = if (code in 200..299) conn.inputStream else conn.errorStream
        val text = stream?.readBytes()?.decodeToString() ?: ""
        conn.disconnect()
        return code to text
    }
}
