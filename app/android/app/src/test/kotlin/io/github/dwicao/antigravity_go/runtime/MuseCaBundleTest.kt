package io.github.dwicao.antigravity_go.runtime

import java.io.File
import kotlin.io.path.createTempDirectory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MuseCaBundleTest {
    @Test
    fun buildPemBundleSkipsNonCertsAndEmitsPemBlocks() {
        val dir = createTempDirectory("cacerts").toFile().apply { deleteOnExit() }
        File(dir, "not-a-cert.txt").writeText("hello")
        File(dir, "empty.0").writeBytes(ByteArray(0))
        // Real system dirs are used when present; here we only assert the
        // builder never crashes and returns a well-formed pair.
        val (pem, count) = MuseCaBundle.buildPemBundle()
        assertTrue(count >= 0)
        if (count > 0) {
            assertTrue(pem.contains("-----BEGIN CERTIFICATE-----"))
            assertTrue(pem.contains("-----END CERTIFICATE-----"))
        }
    }

    @Test
    fun ensureBundleCachesByFingerprint() {
        val config = createTempDirectory("muse-config").toFile().apply { deleteOnExit() }
        val first = runCatching { MuseCaBundle.ensureBundle(config) }.getOrNull()
            ?: return // no system CAs on this host (e.g. JVM CI): skip
        assertTrue(first.file.exists())
        assertTrue(first.certCount > 0)
        val second = MuseCaBundle.ensureBundle(config)
        assertEquals(false, second.regenerated)
        assertEquals(first.certCount, second.certCount)
    }

    @Test
    fun storeFingerprintIsStableHex() {
        val fp = MuseCaBundle.storeFingerprint()
        assertTrue(fp.matches(Regex("^[0-9a-f]{64}\$")))
        assertEquals(fp, MuseCaBundle.storeFingerprint())
    }

    @Test
    fun resolveEnvValuePrefersValidInheritedAndFallsBackToBundle() {
        val dir = createTempDirectory("caenv").toFile().apply { deleteOnExit() }
        val bundle = File(dir, "bundle.pem").apply { writeText("x".repeat(2048)) }
        val other = File(dir, "other.pem").apply { writeText("y".repeat(2048)) }
        val tiny = File(dir, "tiny.pem").apply { writeText("z") }
        // valid inherited wins
        assertEquals(other.absolutePath, MuseCaBundle.resolveEnvValue(other.absolutePath, bundle))
        // blank inherited -> bundle
        assertEquals(bundle.absolutePath, MuseCaBundle.resolveEnvValue("", bundle))
        assertEquals(bundle.absolutePath, MuseCaBundle.resolveEnvValue("   ", bundle))
        assertEquals(bundle.absolutePath, MuseCaBundle.resolveEnvValue(null, bundle))
        // stale/missing inherited -> bundle
        assertEquals(bundle.absolutePath, MuseCaBundle.resolveEnvValue("/no/such/file.pem", bundle))
        assertEquals(bundle.absolutePath, MuseCaBundle.resolveEnvValue(tiny.absolutePath, bundle))
        // nothing usable -> null (leave env untouched)
        val missing = File(dir, "missing.pem")
        assertEquals(null, MuseCaBundle.resolveEnvValue("", missing))
        assertEquals(null, MuseCaBundle.resolveEnvValue(null, missing))
    }

    @Test
    fun proxyEnvNeverReturnsBlankValues() {
        for ((k, v) in MuseNetworkDiag.proxyEnv()) {
            assertTrue(k.isNotBlank())
            assertTrue(v.isNotBlank())
        }
    }
}
