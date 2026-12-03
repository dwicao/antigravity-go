package io.github.dwicao.antigravity_go.runtime

import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import org.json.JSONObject

/**
 * Downloads and SHA-256 verifies the official Muse Code (`muse`) CLI binary
 * for Android (aarch64/x86_64 Linux static builds) into app-private storage.
 *
 * Distribution protocol mirrors the official installer
 * (`https://dev.meta.ai/install.sh` → `muse-launcher.sh`):
 * 1. `GET https://api.meta.ai/muse-code/channels/<channel>` → `{version, manifest_url}`
 * 2. `GET <manifest_url>` → `{version, checksum_algorithm: "sha256",
 *    artifacts: {aarch64_linux: {url, checksum, size}, x86_linux: {...}}}`
 * 3. Download artifact, verify size + SHA-256, install as `bin/muse`.
 *
 * The Linux arm64 binary is fully static (no PT_INTERP), so it executes
 * directly under Android's bionic kernel without a glibc loader.
 */
object MuseInstaller {
    const val DEFAULT_CHANNEL = "muse-stable"
    private const val CHANNEL_BASE_URL = "https://api.meta.ai/muse-code/channels/"
    private const val USER_AGENT = "muse-code/launcher-4"
    private const val VERSION_PATTERN = "^[0-9]+\\.[0-9]+\\.[0-9]+-R[0-9]+(\\.[0-9]+)?\$"

    data class ResolvedArtifact(
        val version: String,
        val url: String,
        val sha256: String,
        val size: Long,
    )

    fun platformKey(abis: Array<String>): String {
        return if (abis.any { it.contains("x86_64") }) {
            "x86_linux"
        } else {
            "aarch64_linux"
        }
    }

    fun channelUrl(channel: String = DEFAULT_CHANNEL): String =
        "$CHANNEL_BASE_URL$channel"

    /** Parses `{version, manifest_url}` from a channel manifest document. */
    fun parseChannelManifest(raw: String, expectedChannel: String): Pair<String, String> {
        val doc = JSONObject(raw)
        val channel = doc.optString("channel")
        if (channel != expectedChannel) {
            throw IllegalStateException("Unexpected muse channel: $channel")
        }
        val version = doc.optString("version")
        if (!Regex(VERSION_PATTERN).matches(version)) {
            throw IllegalStateException("Invalid muse version: $version")
        }
        val manifestUrl = doc.optString("manifest_url")
        if (!manifestUrl.startsWith("https://")) {
            throw IllegalStateException("Unsafe muse manifest URL: $manifestUrl")
        }
        return version to manifestUrl
    }

    /** Parses `{url, checksum, size}` for [platform] from a release manifest. */
    fun parseReleaseManifest(raw: String, version: String, platform: String): ResolvedArtifact {
        val doc = JSONObject(raw)
        if (doc.optString("version") != version) {
            throw IllegalStateException("Muse manifest version mismatch: ${doc.optString("version")}")
        }
        if (doc.optString("checksum_algorithm") != "sha256") {
            throw IllegalStateException("Unsupported muse checksum algorithm: ${doc.optString("checksum_algorithm")}")
        }
        val artifacts = doc.optJSONObject("artifacts")
            ?: throw IllegalStateException("Muse manifest has no artifacts")
        val entry = artifacts.optJSONObject(platform)
            ?: throw IllegalStateException("No muse artifact for platform $platform")
        val url = entry.optString("url")
        val checksum = entry.optString("checksum").lowercase()
        val size = entry.optLong("size", -1)
        if (!url.startsWith("https://")) {
            throw IllegalStateException("Unsafe muse artifact URL: $url")
        }
        if (!checksum.matches(Regex("^[0-9a-f]{64}\$"))) {
            throw IllegalStateException("Invalid muse artifact checksum")
        }
        if (size <= 0) {
            throw IllegalStateException("Invalid muse artifact size: $size")
        }
        return ResolvedArtifact(version = version, url = url, sha256 = checksum, size = size)
    }

    data class InstallResult(
        val version: String,
        val binaryFile: File,
    )

    fun install(
        binDir: File,
        abis: Array<String>,
        channel: String? = null,
        onProgress: (Double, String) -> Unit,
    ): InstallResult {
        binDir.mkdirs()
        val channelName = channel?.takeIf { it.isNotBlank() } ?: DEFAULT_CHANNEL
        val platform = platformKey(abis)

        onProgress(0.03, "Contacting Muse release channel ($platform)…")
        val channelRaw = downloadText(channelUrl(channelName))
        val (version, manifestUrl) = parseChannelManifest(channelRaw, channelName)

        onProgress(0.08, "Resolving muse $version manifest…")
        val manifestRaw = downloadText(manifestUrl)
        val artifact = parseReleaseManifest(manifestRaw, version, platform)

        val tmpFile = File(binDir, "muse.tmp")
        val targetBin = File(binDir, "muse")
        if (tmpFile.exists()) tmpFile.delete()

        onProgress(0.10, "Downloading muse $version (${formatSize(artifact.size)})…")
        downloadFile(artifact.url, tmpFile, artifact.size) { fraction ->
            onProgress(0.10 + fraction * 0.72, "Downloading muse $version… ${(fraction * 100).toInt()}%")
        }

        onProgress(0.85, "Verifying SHA-256 checksum…")
        val actualSize = tmpFile.length()
        if (actualSize != artifact.size) {
            tmpFile.delete()
            throw IllegalStateException(
                "Size mismatch for muse $version: expected ${artifact.size}, got $actualSize"
            )
        }
        val actualSha256 = sha256Hex(tmpFile)
        if (actualSha256 != artifact.sha256) {
            tmpFile.delete()
            throw IllegalStateException(
                "SHA-256 mismatch for muse $version: expected ${artifact.sha256}, got $actualSha256"
            )
        }

        onProgress(0.94, "Installing muse $version…")
        tmpFile.setExecutable(true, false)
        if (targetBin.exists()) targetBin.delete()
        if (!tmpFile.renameTo(targetBin)) {
            tmpFile.copyTo(targetBin, overwrite = true)
            tmpFile.delete()
        }
        targetBin.setExecutable(true, false)
        File(binDir, "muse-version.txt").writeText(version)

        onProgress(1.0, "Installed muse $version (${formatSize(actualSize)})")
        return InstallResult(version = version, binaryFile = targetBin)
    }

    fun formatSize(bytes: Long): String {
        if (bytes < 1024) return "$bytes B"
        val kb = bytes / 1024.0
        if (kb < 1024) return "%.1f KB".format(kb)
        val mb = kb / 1024.0
        if (mb < 1024) return "%.0f MB".format(mb)
        return "%.2f GB".format(mb / 1024.0)
    }

    private fun downloadText(urlStr: String): String {
        val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15_000
            readTimeout = 20_000
            setRequestProperty("User-Agent", USER_AGENT)
            setRequestProperty("Accept", "application/json")
        }
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IllegalStateException("HTTP $code fetching $urlStr")
            }
            return conn.inputStream.bufferedReader().use { it.readText() }
        } finally {
            conn.disconnect()
        }
    }

    private fun downloadFile(
        urlStr: String,
        dest: File,
        expectedSize: Long,
        onFraction: (Double) -> Unit,
    ) {
        val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
            connectTimeout = 20_000
            readTimeout = 60_000
            setRequestProperty("User-Agent", USER_AGENT)
        }
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IllegalStateException("HTTP $code downloading $urlStr")
            }
            val total = conn.contentLengthLong.coerceAtLeast(1L).let {
                // Prefer the manifest size; fall back to Content-Length.
                if (expectedSize > 0) expectedSize else it
            }
            var downloaded = 0L
            var lastReported = -1.0
            conn.inputStream.use { input ->
                FileOutputStream(dest).use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                        downloaded += n
                        val frac = (downloaded.toDouble() / total.toDouble()).coerceIn(0.0, 1.0)
                        if (frac - lastReported >= 0.01 || frac >= 1.0) {
                            lastReported = frac
                            onFraction(frac)
                        }
                    }
                }
            }
        } finally {
            conn.disconnect()
        }
    }

    private fun sha256Hex(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { fis ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = fis.read(buf)
                if (n <= 0) break
                md.update(buf, 0, n)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }
}
