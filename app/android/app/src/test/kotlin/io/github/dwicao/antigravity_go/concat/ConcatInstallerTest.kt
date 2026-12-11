package io.github.dwicao.antigravity_go.concat

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class ConcatInstallerTest {
    @Test
    fun parseLatestReleaseFindsTheBundleAndSums() {
        val doc = JSONObject()
            .put("tag_name", "v0.2.16")
            .put(
                "assets",
                JSONArray()
                    .put(
                        JSONObject()
                            .put("name", "Concat-0.2.16-android-arm64.apk")
                            .put("browser_download_url", "https://example.invalid/app.apk")
                            .put("size", 1234),
                    )
                    .put(
                        JSONObject()
                            .put("name", "Concat-0.2.16-mcp-android-arm64.zip")
                            .put("browser_download_url", "https://example.invalid/bundle.zip")
                            .put("size", 5678),
                    )
                    .put(
                        JSONObject()
                            .put("name", "SHA256SUMS")
                            .put("browser_download_url", "https://example.invalid/SHA256SUMS")
                            .put("size", 200),
                    ),
            )
        val release = ConcatInstaller.parseLatestRelease(doc.toString())
        assertEquals("0.2.16", release.version)
        assertEquals("Concat-0.2.16-mcp-android-arm64.zip", release.zipName)
        assertEquals(5678L, release.zipSize)
        assertEquals("https://example.invalid/SHA256SUMS", release.sumsUrl)
    }

    @Test
    fun parseLatestReleaseRejectsForeignTagAndMissingBundle() {
        try {
            ConcatInstaller.parseLatestRelease(
                JSONObject().put("tag_name", "nightly").put("assets", JSONArray()).toString(),
            )
            fail("expected rejection")
        } catch (_: IllegalStateException) {
        }
        try {
            ConcatInstaller.parseLatestRelease(
                JSONObject()
                    .put("tag_name", "v0.2.16")
                    .put("assets", JSONArray())
                    .toString(),
            )
            fail("expected rejection")
        } catch (_: IllegalStateException) {
        }
    }

    @Test
    fun parseSha256SumsFindsTheBundleLine() {
        val sums = """
            abc123  Concat-0.2.16-android-arm64.apk
            ${"d".repeat(64)}  Concat-0.2.16-mcp-android-arm64.zip
        """.trimIndent()
        assertEquals(
            "d".repeat(64),
            ConcatInstaller.parseSha256Sums(sums, "Concat-0.2.16-mcp-android-arm64.zip"),
        )
        try {
            ConcatInstaller.parseSha256Sums(sums, "missing.zip")
            fail("expected rejection")
        } catch (_: IllegalStateException) {
        }
    }

    @Test
    fun installFromZipExtractsBundleAndMarksExecutable() {
        val dir = Files.createTempDirectory("concat-installer-test").toFile()
        try {
            val zip = File(dir, "bundle.zip")
            ZipOutputStream(zip.outputStream().buffered()).use { out ->
                fun entry(name: String, body: String) {
                    out.putNextEntry(ZipEntry(name))
                    out.write(body.toByteArray())
                    out.closeEntry()
                }
                entry("bin/concat-mcp", "fake-binary")
                entry("lib/libc++_shared.so", "fake-lib")
                entry("VERSION", "0.2.16\n")
            }
            val dest = ConcatInstaller.installDir(dir)
            ConcatInstaller.installFromZip(zip, dest, "0.0.0")
            val bin = ConcatInstaller.binaryFile(dir)
            assertTrue(bin.isFile)
            assertTrue(bin.canExecute())
            assertEquals("fake-binary", bin.readText())
            assertTrue(File(dest, "lib/libc++_shared.so").isFile)
            val status = ConcatInstaller.status(dir)
            assertEquals(true, status["installed"])
            assertEquals("0.2.16", status["version"])
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun installFromZipRejectsTraversalAndMissingBinary() {
        val dir = Files.createTempDirectory("concat-installer-test").toFile()
        try {
            val evil = File(dir, "evil.zip")
            ZipOutputStream(evil.outputStream().buffered()).use { out ->
                out.putNextEntry(ZipEntry("../evil.txt"))
                out.write("x".toByteArray())
                out.closeEntry()
                out.putNextEntry(ZipEntry("bin/concat-mcp"))
                out.write("x".toByteArray())
                out.closeEntry()
            }
            try {
                ConcatInstaller.installFromZip(evil, ConcatInstaller.installDir(dir), "0.0.0")
                fail("expected traversal rejection")
            } catch (_: IllegalStateException) {
            }
            assertFalse(File(dir.parentFile, "evil.txt").isFile)

            val empty = File(dir, "empty.zip")
            ZipOutputStream(empty.outputStream().buffered()).use { out ->
                out.putNextEntry(ZipEntry("lib/libx.so"))
                out.write("x".toByteArray())
                out.closeEntry()
            }
            try {
                ConcatInstaller.installFromZip(empty, ConcatInstaller.installDir(dir), "0.0.0")
                fail("expected missing-binary rejection")
            } catch (_: IllegalStateException) {
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun locatorPrefersTheInstalledBundle() {
        val home = Files.createTempDirectory("concat-locator-home").toFile()
        val workspace = Files.createTempDirectory("concat-locator-ws").toFile()
        try {
            val bin = ConcatInstaller.binaryFile(home)
            bin.parentFile.mkdirs()
            bin.writeText("fake")
            bin.setExecutable(true)
            ConcatInstaller.libDir(home).mkdirs()
            val located = ConcatLocator.locate(home, workspace)
            assertEquals(bin.absolutePath, located?.binary?.absolutePath)
            assertEquals(
                ConcatInstaller.libDir(home).absolutePath,
                located?.libDir?.absolutePath,
            )
            // The installed name carries the mode alone.
            assertEquals(listOf("headless"), located?.mcpArgs)
        } finally {
            home.deleteRecursively()
            workspace.deleteRecursively()
        }
    }

    @Test
    fun locatorFindsNothingWithoutBinaryOrInstall() {
        val home = Files.createTempDirectory("concat-locator-empty").toFile()
        val workspace = Files.createTempDirectory("concat-locator-ws").toFile()
        try {
            // PATH in a unit test may still hold a real concat on some
            // machines; the installed-bundle path is what we control:
            // with no config and no install the binary must not be the
            // installed one.
            val located = ConcatLocator.locate(home, workspace)
            val installedPath = ConcatInstaller.binaryFile(home).absolutePath
            assertTrue(located?.binary?.absolutePath != installedPath)
        } finally {
            home.deleteRecursively()
            workspace.deleteRecursively()
        }
    }
}
