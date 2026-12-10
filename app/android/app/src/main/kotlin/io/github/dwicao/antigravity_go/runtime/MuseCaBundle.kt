package io.github.dwicao.antigravity_go.runtime

import java.io.File
import java.security.MessageDigest
import java.security.cert.CertificateFactory
import java.util.Base64

/**
 * Builds a PEM CA bundle for the `muse` CLI from Android's system trust store.
 *
 * Root cause of `muse login` failing with
 * `device flow transport error: error sending request` on-device: the
 * official Linux `muse` binary loads root CAs from Linux paths
 * (`/etc/ssl/certs/ca-certificates.crt`, `/etc/pki/...`) and
 * `SSL_CERT_FILE`/`SSL_CERT_DIR` — none of which exist on Android — so its
 * TLS handshake to `auth.meta.com` fails while the app's own Java network
 * stack (which uses the Android trust store) works fine.
 *
 * Fix: convert the entries of `/system/etc/security/cacerts` (DER) into a single PEM
 * bundle under app-private storage and export it as `SSL_CERT_FILE` for
 * every `muse` child process. Same approach as Termux's `ca-certificates`
 * package.
 */
object MuseCaBundle {
    const val BUNDLE_NAME = "muse-ca-bundle.pem"

    // In-memory cache: ensureBundle() is called from buildEnv() on
    // nearly every process spawn, so the store fingerprint scan and
    // the bundle cert-count must not be recomputed each time. Keyed by
    // (configDir path, fingerprint); invalidated when the bundle is
    // regenerated or the fingerprint changes (checked cheaply below —
    // the fingerprint itself is cached with a short TTL so the dir
    // listing isn't repeated on every spawn either).
    @Volatile
    private var cachedFingerprint: String? = null

    @Volatile
    private var cachedFingerprintAtMs: Long = 0L

    @Volatile
    private var cachedBundlePath: String? = null

    @Volatile
    private var cachedBundleCount: Int = 0

    @Volatile
    private var cachedBundleFingerprint: String? = null

    private const val FINGERPRINT_TTL_MS = 30_000L

    data class BundleResult(
        val file: File,
        val certCount: Int,
        val regenerated: Boolean,
    )

    /**
     * Returns the system CA directories worth scanning, in preference order.
     * `/system/etc/security/cacerts` is the AOSP location; some OEMs also
     * ship `/etc/security/cacerts` (often a symlink to the former).
     */
    fun systemCaDirs(): List<File> = listOf(
        File("/system/etc/security/cacerts"),
        File("/etc/security/cacerts"),
    ).filter { it.isDirectory }

    /**
     * Ensures a fresh PEM bundle exists in [configDir] (e.g.
     * `$HOME/.config/muse`). Regenerates only when the system store's
     * fingerprint (file count + names + sizes) changed since last build.
     */
    fun ensureBundle(configDir: File): BundleResult {
        configDir.mkdirs()
        val bundle = File(configDir, BUNDLE_NAME)
        val marker = File(configDir, "$BUNDLE_NAME.fingerprint")
        val fingerprint = cachedStoreFingerprint()
        // Fast path: bundle already built for this fingerprint and the
        // cert count is cached — no marker read, no PEM re-read/split.
        if (
            bundle.absolutePath == cachedBundlePath &&
            fingerprint == cachedBundleFingerprint &&
            bundle.isFile && bundle.length() > 1024
        ) {
            return BundleResult(bundle, cachedBundleCount, regenerated = false)
        }
        val prevFingerprint = runCatching { marker.readText().trim() }.getOrNull()
        if (bundle.exists() && bundle.length() > 1024 && prevFingerprint == fingerprint) {
            // Legacy marker bundles don't store the count; recover it
            // once from the marker's sibling count file if present,
            // else count markers streaming (still one pass) and cache.
            val countFile = File(configDir, "$BUNDLE_NAME.count")
            val count = runCatching { countFile.readText().trim().toInt() }.getOrNull()
                ?: countCertMarkers(bundle).also { c ->
                    runCatching { countFile.writeText(c.toString()) }
                }
            cachedBundlePath = bundle.absolutePath
            cachedBundleFingerprint = fingerprint
            cachedBundleCount = count
            return BundleResult(bundle, count, regenerated = false)
        }
        val pem = buildPemBundle()
        if (pem.first.isEmpty()) {
            throw IllegalStateException(
                "No system CA certificates found in ${systemCaDirs().map { it.absolutePath }}"
            )
        }
        bundle.writeText(pem.first)
        runCatching { marker.writeText(fingerprint) }
        runCatching {
            File(configDir, "$BUNDLE_NAME.count").writeText(pem.second.toString())
        }
        cachedBundlePath = bundle.absolutePath
        cachedBundleFingerprint = fingerprint
        cachedBundleCount = pem.second
        return BundleResult(bundle, pem.second, regenerated = true)
    }

    private fun cachedStoreFingerprint(): String {
        val now = System.currentTimeMillis()
        val cached = cachedFingerprint
        if (cached != null && now - cachedFingerprintAtMs < FINGERPRINT_TTL_MS) {
            return cached
        }
        val fresh = storeFingerprint()
        cachedFingerprint = fresh
        cachedFingerprintAtMs = now
        return fresh
    }

    /** Counts cert blocks without materializing the whole PEM as a split list. */
    private fun countCertMarkers(bundle: File): Int {
        var count = 0
        bundle.bufferedReader().use { reader ->
            val buf = CharArray(8192)
            var tail = ""
            var n: Int
            while (reader.read(buf).also { n = it } > 0) {
                val text = tail + String(buf, 0, n)
                var idx = 0
                while (true) {
                    val found = text.indexOf("-----BEGIN CERTIFICATE-----", idx)
                    if (found < 0) break
                    count++
                    idx = found + 1
                }
                tail = text.takeLast(32)
            }
        }
        return count
    }

    /** Fingerprint of the system store: names + sizes (cheap change detector). */
    fun storeFingerprint(): String {
        val entries = systemCaDirs().flatMap { dir ->
            (dir.listFiles()?.toList() ?: emptyList())
                .filter { it.isFile }
                .map { "${it.name}:${it.length()}" }
        }.sorted()
        val md = MessageDigest.getInstance("SHA-256")
        entries.forEach { md.update(it.toByteArray()) }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    /**
     * Reads every certificate in the system dirs, validates DER via
     * [CertificateFactory], and concatenates them as PEM blocks.
     * Returns (pemText, certCount).
     */
    fun buildPemBundle(): Pair<String, Int> {
        val cf = CertificateFactory.getInstance("X.509")
        val sb = StringBuilder()
        var count = 0
        val files = systemCaDirs().flatMap { dir ->
            (dir.listFiles()?.toList() ?: emptyList()).filter { it.isFile }
        }.distinctBy { it.absolutePath }.sortedBy { it.name }
        for (f in files) {
            val der = runCatching { f.readBytes() }.getOrNull() ?: continue
            if (der.isEmpty() || der.size > 16 * 1024) continue
            val parsed = runCatching {
                f.inputStream().use { cf.generateCertificate(it) }
            }.getOrNull() ?: continue
            val encoded = runCatching { parsed.encoded }.getOrNull() ?: continue
            sb.append("-----BEGIN CERTIFICATE-----\n")
            sb.append(Base64.getMimeEncoder(64, "\n".toByteArray()).encodeToString(encoded))
            sb.append("\n-----END CERTIFICATE-----\n")
            count++
        }
        return sb.toString() to count
    }

    /**
     * Decides the effective CA env value: keep the inherited one only when it
     * is non-blank AND points at a readable non-empty file; otherwise use our
     * bundle. Returns null when neither is usable (caller then leaves env
     * untouched so the CLI falls back to its OS store lookup).
     */
    fun resolveEnvValue(inherited: String?, bundle: File): String? {
        val cur = inherited?.trim().orEmpty()
        if (cur.isNotEmpty()) {
            val f = File(cur)
            if (f.isFile && f.canRead() && f.length() > 1024) return cur
        }
        return if (bundle.isFile && bundle.canRead() && bundle.length() > 1024) {
            bundle.absolutePath
        } else {
            null
        }
    }
}
