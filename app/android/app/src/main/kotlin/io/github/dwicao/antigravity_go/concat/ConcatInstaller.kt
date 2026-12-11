package io.github.dwicao.antigravity_go.concat

import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.zip.ZipFile

/**
 * Downloads and installs the standalone Concat MCP server bundle
 * (`Concat-<version>-mcp-android-arm64.zip`: `bin/concat-mcp`, the
 * libraries it needs in `lib/`, and a `VERSION` file) from the Concat
 * GitHub releases into app-private storage, SHA-256 verified against
 * the release's `SHA256SUMS` — the same on-demand pattern as the Muse
 * (`MuseInstaller`) runtime, so the APK itself stays small and Concat
 * updates without an Antigravity Go release.
 *
 * The bundle is a separate AGPL program invoked over MCP stdio, exactly
 * as `agy` and `muse` are separate programs this app installs.
 */
object ConcatInstaller {
    const val RELEASES_LATEST_API =
        "https://api.github.com/repos/dwicao/Concat/releases/latest"
    private const val USER_AGENT = "antigravity-go/concat-installer"
    private const val ASSET_SUFFIX = "-mcp-android-arm64.zip"
    private const val SUMS_ASSET = "SHA256SUMS"

    /** Where the bundle lives under the runtime home: `concat/bin`, `concat/lib`. */
    fun installDir(homeDir: File): File = File(homeDir, "concat")

    fun binaryFile(homeDir: File): File = File(installDir(homeDir), "bin/concat-mcp")

    fun libDir(homeDir: File): File = File(installDir(homeDir), "lib")

    data class ReleaseAsset(
        val version: String,
        val zipName: String,
        val zipUrl: String,
        val zipSize: Long,
        val sumsUrl: String,
    )

    /**
     * Parses the GitHub latest-release document for the MCP bundle
     * asset. The asset must be the arm64 zip; its checksum comes from
     * the release's `SHA256SUMS`, fetched separately.
     */
    fun parseLatestRelease(raw: String): ReleaseAsset {
        val doc = JSONObject(raw)
        val tag = doc.optString("tag_name")
        if (!tag.matches(Regex("^v[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.]+)?$"))) {
            throw IllegalStateException("Unexpected Concat release tag: $tag")
        }
        val assets = doc.optJSONArray("assets")
            ?: throw IllegalStateException("Concat release $tag has no assets")
        var zipName: String? = null
        var zipUrl: String? = null
        var zipSize = -1L
        var sumsUrl: String? = null
        for (i in 0 until assets.length()) {
            val asset = assets.optJSONObject(i) ?: continue
            val name = asset.optString("name")
            val url = asset.optString("browser_download_url")
            if (name.endsWith(ASSET_SUFFIX) && url.startsWith("https://")) {
                zipName = name
                zipUrl = url
                zipSize = asset.optLong("size", -1)
            } else if (name == SUMS_ASSET && url.startsWith("https://")) {
                sumsUrl = url
            }
        }
        if (zipName == null || zipUrl == null || sumsUrl == null) {
            throw IllegalStateException(
                "Concat release $tag has no MCP bundle asset ($ASSET_SUFFIX) or $SUMS_ASSET",
            )
        }
        if (zipSize <= 0) {
            throw IllegalStateException("Invalid MCP bundle size in release $tag")
        }
        return ReleaseAsset(
            version = tag.removePrefix("v"),
            zipName = zipName,
            zipUrl = zipUrl,
            zipSize = zipSize,
            sumsUrl = sumsUrl,
        )
    }

    /** The SHA-256 [fileName] is listed under in a `SHA256SUMS` document. */
    fun parseSha256Sums(raw: String, fileName: String): String {
        for (line in raw.lineSequence()) {
            val parts = line.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
            if (parts.size >= 2 && parts[1].removePrefix("*") == fileName) {
                val hex = parts[0].lowercase()
                if (hex.matches(Regex("^[0-9a-f]{64}$"))) return hex
                break
            }
        }
        throw IllegalStateException("$SUMS_ASSET has no SHA-256 for $fileName")
    }

    fun status(homeDir: File): Map<String, Any?> {
        val bin = binaryFile(homeDir)
        val installed = bin.isFile && bin.canExecute()
        val version = if (installed) {
            val versionFile = File(installDir(homeDir), "VERSION")
            if (versionFile.isFile) versionFile.readText().trim().takeIf { it.isNotEmpty() } else null
        } else {
            null
        }
        val size = if (installed) {
            installDir(homeDir).walkTopDown().filter { it.isFile }.sumOf { it.length() }
        } else {
            0L
        }
        return mapOf(
            "installed" to installed,
            "version" to (version ?: ""),
            "binaryPath" to if (installed) bin.absolutePath else "",
            "sizeBytes" to size,
        )
    }

    fun install(
        homeDir: File,
        onProgress: (Double, String) -> Unit = { _, _ -> },
    ): Map<String, Any?> {
        onProgress(0.03, "Finding the latest Concat release…")
        val release = parseLatestRelease(downloadText(RELEASES_LATEST_API))

        onProgress(0.08, "Fetching checksums for Concat ${release.version}…")
        val expectedSha = parseSha256Sums(downloadText(release.sumsUrl), release.zipName)

        val dest = installDir(homeDir)
        dest.parentFile?.mkdirs()
        val tmpZip = File(dest.parentFile, "concat-bundle.tmp.zip")
        if (tmpZip.exists()) tmpZip.delete()
        try {
            onProgress(0.12, "Downloading Concat ${release.version} (${formatSize(release.zipSize)})…")
            downloadFile(release.zipUrl, tmpZip, release.zipSize) { fraction ->
                onProgress(0.12 + fraction * 0.7, "Downloading Concat ${release.version}… ${(fraction * 100).toInt()}%")
            }
            onProgress(0.85, "Verifying SHA-256 checksum…")
            if (tmpZip.length() != release.zipSize) {
                throw IllegalStateException(
                    "Size mismatch for ${release.zipName}: expected ${release.zipSize}, got ${tmpZip.length()}",
                )
            }
            val actualSha = sha256Hex(tmpZip)
            if (actualSha != expectedSha) {
                throw IllegalStateException(
                    "SHA-256 mismatch for ${release.zipName}: expected $expectedSha, got $actualSha",
                )
            }
            onProgress(0.92, "Installing Concat ${release.version}…")
            installFromZip(tmpZip, dest, release.version)
        } finally {
            tmpZip.delete()
        }
        onProgress(1.0, "Installed Concat ${release.version}")
        return status(homeDir)
    }

    fun remove(homeDir: File): Map<String, Any?> {
        installDir(homeDir).deleteRecursively()
        return status(homeDir)
    }

    /**
     * Extracts a verified bundle zip into [destDir] (replacing it):
     * entries must stay inside the destination, `bin/concat-mcp` must
     * be present and ends executable, and `VERSION` (the zip's own, or
     * [fallbackVersion]) names the install.
     */
    fun installFromZip(zipFile: File, destDir: File, fallbackVersion: String) {
        val staging = File(destDir.parentFile, destDir.name + ".tmp-install")
        staging.deleteRecursively()
        staging.mkdirs()
        try {
            ZipFile(zipFile).use { zip ->
                val entries = zip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    val target = File(staging, entry.name).canonicalFile
                    val root = staging.canonicalFile
                    if (target.path != root.path && !target.path.startsWith(root.path + File.separator)) {
                        throw IllegalStateException("Unsafe bundle entry: ${entry.name}")
                    }
                    if (entry.isDirectory) {
                        target.mkdirs()
                    } else {
                        target.parentFile?.mkdirs()
                        zip.getInputStream(entry).use { input ->
                            FileOutputStream(target).use { out -> input.copyTo(out) }
                        }
                    }
                }
            }
            val bin = File(staging, "bin/concat-mcp")
            if (!bin.isFile) {
                throw IllegalStateException("Bundle has no bin/concat-mcp")
            }
            bin.setExecutable(true, false)
            val versionFile = File(staging, "VERSION")
            if (!versionFile.isFile || versionFile.readText().isBlank()) {
                versionFile.writeText(fallbackVersion.trim())
            }
            destDir.deleteRecursively()
            if (!staging.renameTo(destDir)) {
                staging.copyRecursively(destDir, overwrite = true)
                staging.deleteRecursively()
            }
        } catch (t: Throwable) {
            staging.deleteRecursively()
            throw t
        }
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
            readTimeout = 30_000
            setRequestProperty("User-Agent", USER_AGENT)
            setRequestProperty("Accept", "application/json, text/plain")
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
            val total = if (expectedSize > 0) expectedSize else conn.contentLengthLong.coerceAtLeast(1L)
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
