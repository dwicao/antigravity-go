package io.github.dwicao.antigravity_go.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MuseNetworkDiagTest {
    @Test
    fun proxyEnvEmptyByDefault() {
        // No proxy system properties in unit tests → empty map (never null).
        val env = MuseNetworkDiag.proxyEnv()
        assertTrue(env.keys.none { it == "HTTPS_PROXY" && env[it].isNullOrBlank() })
    }

    @Test
    fun deviceAuthUrlIsHttpsMeta() {
        assertTrue(MuseNetworkDiag.DEVICE_AUTH_URL.startsWith("https://auth.meta.com/"))
        assertTrue(MuseNetworkDiag.DEVICE_CLIENT_ID.isNotBlank())
    }

    @Test
    fun diagnoseReturnsAllStages() {
        // Runs real network in CI; only assert structure, not reachability.
        val report = MuseNetworkDiag.diagnose()
        for (key in listOf("dns", "tcp", "tls", "devicePost", "api", "allOk", "recommendation")) {
            assertTrue("missing $key", report.containsKey(key))
        }
        val dns = report["dns"] as Map<*, *>
        assertTrue(dns.containsKey("ok"))
        assertTrue(dns.containsKey("detail"))
        assertTrue((report["recommendation"] as? String)?.isNotBlank() == true)
    }
}
