package io.github.dwicao.antigravity_go.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MuseInstallerTest {
    @Test
    fun platformKeyMapsAbisCorrectly() {
        assertEquals("aarch64_linux", MuseInstaller.platformKey(arrayOf("arm64-v8a")))
        assertEquals("aarch64_linux", MuseInstaller.platformKey(arrayOf("armeabi-v7a", "arm64-v8a")))
        assertEquals("x86_linux", MuseInstaller.platformKey(arrayOf("x86_64")))
        // Unknown ABI falls back to arm64 (all modern Android phones).
        assertEquals("aarch64_linux", MuseInstaller.platformKey(arrayOf("mips")))
    }

    @Test
    fun parseChannelManifestExtractsVersionAndUrl() {
        val raw = """{"channel":"muse-stable","version":"1.4.25-R9361.1","manifest_url":"https://example.com/manifest.json","urgency":"none"}"""
        val (version, url) = MuseInstaller.parseChannelManifest(raw, "muse-stable")
        assertEquals("1.4.25-R9361.1", version)
        assertEquals("https://example.com/manifest.json", url)
    }

    @Test(expected = IllegalStateException::class)
    fun parseChannelManifestRejectsWrongChannel() {
        MuseInstaller.parseChannelManifest(
            """{"channel":"muse-beta","version":"1.0.0-R1","manifest_url":"https://example.com/m.json"}""",
            "muse-stable",
        )
    }

    @Test(expected = IllegalStateException::class)
    fun parseChannelManifestRejectsBadVersion() {
        MuseInstaller.parseChannelManifest(
            """{"channel":"muse-stable","version":"not-a-version","manifest_url":"https://example.com/m.json"}""",
            "muse-stable",
        )
    }

    @Test
    fun parseReleaseManifestExtractsArtifact() {
        val raw = """{
          "version":"1.4.25-R9361.1","checksum_algorithm":"sha256",
          "artifacts":{
            "aarch64_linux":{"url":"https://example.com/muse-aarch64-linux","checksum":"${"a".repeat(64)}","size":415897832},
            "x86_linux":{"url":"https://example.com/muse-x86-linux","checksum":"${"b".repeat(64)}","size":468724056}
          }
        }"""
        val art = MuseInstaller.parseReleaseManifest(raw, "1.4.25-R9361.1", "aarch64_linux")
        assertEquals("1.4.25-R9361.1", art.version)
        assertEquals("https://example.com/muse-aarch64-linux", art.url)
        assertEquals("a".repeat(64), art.sha256)
        assertEquals(415897832L, art.size)
    }

    @Test(expected = IllegalStateException::class)
    fun parseReleaseManifestRejectsMissingPlatform() {
        val raw = """{"version":"1.0.0-R1","checksum_algorithm":"sha256","artifacts":{}}"""
        MuseInstaller.parseReleaseManifest(raw, "1.0.0-R1", "aarch64_linux")
    }

    @Test
    fun formatSizeRendersHumanSizes() {
        assertEquals("512 B", MuseInstaller.formatSize(512))
        assertEquals("397 MB", MuseInstaller.formatSize(415_897_832))
        assertTrue(MuseInstaller.formatSize(415_897_832).contains("MB"))
    }
}
