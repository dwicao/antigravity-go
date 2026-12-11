package io.github.dwicao.antigravity_go.runtime

import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MuseRuntimeTest {
    @Test
    fun buildExecCommandMapsApprovalModesCorrectly() {
        val auto = MuseRuntime.buildExecCommand(
            binaryPath = "/bin/muse",
            prompt = "hi",
            model = "muse-spark-1.3",
            reasoningEffort = "high",
            approvalMode = "turbo",
        )
        assertTrue(auto.contains("exec"))
        assertTrue(auto.contains("--json"))
        assertTrue(auto.contains("--model"))
        assertTrue(auto.contains("muse-spark-1.3"))
        assertTrue(auto.contains("--reasoning-effort"))
        assertFalse(auto.contains("--disable-write"))

        val bypass = MuseRuntime.buildExecCommand(
            binaryPath = "/bin/muse",
            prompt = "hi",
            approvalMode = "auto-approve",
        )
        assertTrue(bypass.contains("--disable-approval"))

        val readOnly = MuseRuntime.buildExecCommand(
            binaryPath = "/bin/muse",
            prompt = "hi",
            approvalMode = "plan",
        )
        assertTrue(readOnly.contains("--disable-write"))
        assertTrue(readOnly.contains("--disable-shell"))
        assertFalse(readOnly.contains("--disable-approval"))
    }

    @Test
    fun buildExecCommandPinsExplicitWorkspace() {
        val cmd = MuseRuntime.buildExecCommand(
            binaryPath = "/bin/muse",
            prompt = "hi",
            workspacePath = "/storage/emulated/0/project",
        )
        val wsIdx = cmd.indexOf("--workspace")
        assertTrue(wsIdx >= 0)
        assertEquals("/storage/emulated/0/project", cmd[wsIdx + 1])
        // No workspace → no flag (cwd default applies).
        val noWs = MuseRuntime.buildExecCommand(
            binaryPath = "/bin/muse",
            prompt = "hi",
        )
        assertTrue(!noWs.contains("--workspace"))
        // Foreign personal context exclusion is opt-in (probe-gated by caller).
        val clean = MuseRuntime.buildExecCommand(
            binaryPath = "/bin/muse",
            prompt = "hi",
            workspacePath = "/storage/emulated/0/project",
            noForeignPersonalContext = true,
        )
        assertTrue(clean.contains("--no-foreign-personal-context"))
        assertFalse(noWs.contains("--no-foreign-personal-context"))
        val noSandbox = MuseRuntime.buildExecCommand(
            binaryPath = "/bin/muse",
            prompt = "hi",
            disableSandbox = true,
        )
        assertTrue(noSandbox.contains("--disable-sandbox"))
        assertFalse(noWs.contains("--disable-sandbox"))
    }

    @Test
    fun buildExecCommandResumesSessionsAndAttachesImages() {
        val cmd = MuseRuntime.buildExecCommand(
            binaryPath = "/bin/muse",
            prompt = "continue",
            sessionId = "abc-123",
            imagePaths = listOf("/tmp/a.png"),
        )
        assertTrue(cmd.contains("--session-id"))
        assertTrue(cmd.contains("abc-123"))
        assertTrue(cmd.contains("--image"))
        assertEquals("continue", cmd.last())
    }

    @Test
    fun resolveWorkspaceCanonicalizesAndFallsBack() {
        val root = Files.createTempDirectory("muse-ws-test").toFile()
        val fallback = File(root, "app-workspace").apply { mkdirs() }
        val external = File(root, "sdcard-root").apply { mkdirs() }
        val home = File(root, "home").apply { mkdirs() }
        val proj = File(external, "proj").apply { mkdirs() }

        fun resolve(req: String?) = MuseRuntime.resolveWorkspace(
            requested = req,
            fallbackDir = fallback,
            homeDir = home,
            externalRoot = external.absolutePath,
        )

        // Blank -> app workspace fallback.
        val blank = resolve("  ")
        assertTrue(blank.fellBack)
        assertEquals(fallback.canonicalPath, blank.dir.canonicalPath)

        // /sdcard alias -> external storage root (no /sdcard on test host).
        val alias = resolve("/sdcard/proj")
        assertFalse(alias.fellBack)
        assertEquals(proj.canonicalPath, alias.dir.canonicalPath)

        // Symlink path -> canonical target.
        val link = File(root, "link-proj")
        Files.createSymbolicLink(link.toPath(), proj.toPath())
        val viaLink = resolve(link.absolutePath)
        assertFalse(viaLink.fellBack)
        assertEquals(proj.canonicalPath, viaLink.dir.canonicalPath)

        // Missing path -> fallback, never passed to muse as cwd.
        assertTrue(resolve("/sdcard/does-not-exist-xyz").fellBack)

        // A regular file is not a workspace.
        val file = File(root, "file.txt").apply { writeText("x") }
        assertTrue(resolve(file.absolutePath).fellBack)

        // Filesystem root is never a usable agent-source workspace.
        assertTrue(resolve("/").fellBack)

        // Relative paths resolve against the app workspace, not process cwd.
        val relDir = File(fallback, "rel-proj").apply { mkdirs() }
        val rel = resolve("rel-proj")
        assertFalse(rel.fellBack)
        assertEquals(relDir.canonicalPath, rel.dir.canonicalPath)

        // Broken symlink in a known agent-source dir -> fallback.
        val broken = File(root, "broken-proj").apply { mkdirs() }
        val museDir = File(broken, ".muse").apply { mkdirs() }
        Files.createSymbolicLink(
            File(museDir, "agents").toPath(),
            File(root, "no-such-target").toPath(),
        )
        assertTrue(resolve(broken.absolutePath).fellBack)

        // Top-level symlinked folder the app cannot read (phone_storage
        // trap) -> fallback.
        val trapped = File(root, "trapped-proj").apply { mkdirs() }
        val secret = File(root, "secret-dir").apply { mkdirs() }
        Files.createSymbolicLink(
            File(trapped, "phone_storage").toPath(),
            secret.toPath(),
        )
        secret.setReadable(false, false)
        try {
            assertTrue(resolve(trapped.absolutePath).fellBack)
        } finally {
            secret.setReadable(true, false)
        }
    }

    @Test
    fun wrapWithSeccompShimPrependsShim() {
        val cmd = listOf("/bin/muse", "exec", "--json", "hi")
        assertEquals(
            listOf("/bin/muse-seccomp-shim", "/bin/muse", "exec", "--json", "hi"),
            MuseRuntime.wrapWithSeccompShim(cmd, "/bin/muse-seccomp-shim"),
        )
        assertEquals(cmd, MuseRuntime.wrapWithSeccompShim(cmd, null))
        assertEquals(cmd, MuseRuntime.wrapWithSeccompShim(cmd, "  "))
        assertEquals(emptyList<String>(), MuseRuntime.wrapWithSeccompShim(emptyList(), "/bin/shim"))
    }

    @Test
    fun wrapWithProotMirrorsTwilightGuestLayout() {
        val files = File("/data/user/0/pkg/files")
        val runtime = File(files, "runtime")
        val bin = File(runtime, "bin")
        val home = File(runtime, "home")
        val cwd = File(runtime, "muse-workspace")
        val cmd = listOf("/host/bin/muse", "exec", "--workspace", "/w", "hi")
        val wrapped = MuseRuntime.wrapWithProot(
            cmd = cmd,
            prootPath = "/host/bin/proot",
            filesDir = files,
            runtimeDir = runtime,
            binDir = bin,
            homeDir = home,
            hostCwd = cwd,
            hostDirExists = { it == "/data" || it == "/storage" },
        )
        assertNotNull(wrapped)
        val binds = wrapped!!.mapIndexedNotNull { i, a ->
            if (a == "-b") wrapped.getOrNull(i + 1) else null
        }
        assertTrue(wrapped.first() == "/host/bin/proot")
        assertTrue("--kill-on-exit" in wrapped)
        assertTrue("${runtime.absolutePath}:/usr" in binds)
        assertTrue("${bin.absolutePath}:/bin" in binds)
        assertTrue("${home.absolutePath}:/home" in binds)
        assertTrue("/data:/data" in binds)
        assertTrue("/storage:/storage" in binds)
        assertTrue("/system:/system" !in binds)
        assertTrue("/dev:/dev" in binds && "/proc:/proc" in binds)
        assertTrue("-r" in wrapped && wrapped[wrapped.indexOf("-r") + 1] == files.absolutePath)
        assertTrue("--cwd=/runtime/muse-workspace" in wrapped)
        // Guest binary then the original exec args (host binary dropped).
        val gi = wrapped.indexOf("/usr/bin/muse")
        assertEquals(listOf("exec", "--workspace", "/w", "hi"), wrapped.drop(gi + 1))
        assertTrue("/host/bin/muse" !in wrapped)
        // Fallbacks.
        assertEquals(
            null,
            MuseRuntime.wrapWithProot(cmd, null, files, runtime, bin, home, cwd),
        )
        assertEquals(
            null,
            MuseRuntime.wrapWithProot(emptyList(), "/host/bin/proot", files, runtime, bin, home, cwd),
        )
    }

    @Test
    fun guestPathAndEnvMapHomeAndFilesDir() {
        val files = File("/data/user/0/pkg/files")
        val home = File(files, "runtime/home")
        assertEquals("/home", MuseRuntime.guestPath(home.absolutePath, files, home))
        assertEquals(
            "/home/.config/muse",
            MuseRuntime.guestPath("${home.absolutePath}/.config/muse", files, home),
        )
        assertEquals(
            "/runtime/workspace",
            MuseRuntime.guestPath("${files.absolutePath}/runtime/workspace", files, home),
        )
        assertEquals(
            "/storage/emulated/0/proj",
            MuseRuntime.guestPath("/storage/emulated/0/proj", files, home),
        )
        val env = MuseRuntime.guestEnv(
            mapOf(
                "HOME" to "/whatever",
                "XDG_CONFIG_HOME" to "${home.absolutePath}/.config",
                "TMPDIR" to "${files.absolutePath}/runtime/tmp",
                "PATH" to "${files.absolutePath}/runtime/bin:/system/bin",
            ),
            files,
            home,
        )
        assertEquals("/home", env["HOME"])
        assertEquals("1", env["PROOT_ACTIVE"])
        assertEquals("/home/.config", env["XDG_CONFIG_HOME"])
        // TMPDIR is guest-form like the other app paths; proot's own
        // temp directory travels separately as PROOT_TMP_DIR (host
        // form, set by the spawner), so the guest value is safe.
        assertEquals("/runtime/tmp", env["TMPDIR"])
        assertEquals("/runtime/bin:/system/bin", env["PATH"])
    }

    @Test
    fun hideAndRestoreSymlinkRoundTrip() {
        val root = Files.createTempDirectory("muse-hide-link").toFile()
        val target = File(root, "storage-root").apply { mkdirs() }
        val ws = File(root, "workspace").apply { mkdirs() }
        val link = File(ws, "phone_storage")
        Files.createSymbolicLink(link.toPath(), target.toPath())
        val stash = File(root, "phone_storage.muse-hidden")

        // Non-symlink files are never hidden.
        val regular = File(ws, "regular.txt").apply { writeText("x") }
        assertFalse(MuseRuntime.hideSymlink(regular, stash))
        assertTrue(regular.exists())

        assertTrue(MuseRuntime.hideSymlink(link, stash))
        assertFalse(Files.isSymbolicLink(link.toPath()))
        assertTrue(Files.isSymbolicLink(stash.toPath()))

        assertTrue(MuseRuntime.restoreSymlink(link, stash))
        assertTrue(Files.isSymbolicLink(link.toPath()))
        assertEquals(target.canonicalPath, link.canonicalPath)
        assertFalse(Files.isSymbolicLink(stash.toPath()))

        // Restoring again is a no-op failure, never throws.
        assertFalse(MuseRuntime.restoreSymlink(link, stash))
    }

    @Test
    fun sessionPidsMatchesCmdlineAndSkipsSelfAndUnreadable() {
        val proc = Files.createTempDirectory("fake-proc").toFile()
        try {
            fun procEntry(pid: String, cmdline: String?) {
                val dir = File(proc, pid).apply { mkdirs() }
                if (cmdline != null) {
                    File(dir, "cmdline").writeBytes(
                        cmdline.replace(' ', '\u0000').toByteArray(Charsets.UTF_8),
                    )
                }
            }
            val session = "554903ca-1033-4286-9b72-88547f2e518c"
            procEntry("4242", "proot --kill-on-exit -r /root /usr/bin/muse exec --session-id $session")
            procEntry("4243", "muse exec --session-id $session")
            procEntry("4244", "some other process")
            procEntry("4245", null)
            procEntry("self", "muse exec --session-id $session")
            procEntry("9999", "muse exec --session-id $session")
            // Own pid (9999 here) and non-numeric names are excluded;
            // the unreadable entry (no cmdline) is skipped, not fatal.
            assertEquals(
                listOf(4242L, 4243L),
                MuseRuntime.sessionPids(proc, session, selfPid = 9999L).sorted(),
            )
            assertEquals(emptyList<Long>(), MuseRuntime.sessionPids(proc, " ", selfPid = 1))
        } finally {
            proc.deleteRecursively()
        }
    }

    @Test
    fun killSessionProcessesTerminatesMatchingProcess() {
        val sh = File("/bin/sh")
        org.junit.Assume.assumeTrue(sh.exists())
        val killBin = listOf("/bin/kill", "/usr/bin/kill")
            .map { File(it) }.firstOrNull { it.canExecute() }
        org.junit.Assume.assumeTrue(killBin != null)
        val session = "kill-test-${System.nanoTime()}"
        // Compound command: a bare `sleep 60` would exec-replace the
        // shell and take the session id out of its command line.
        val proc = ProcessBuilder("/bin/sh", "-c", "sleep 60 & wait", session).start()
        try {
            // Let /proc settle so the sweep can see the child.
            val deadline = System.currentTimeMillis() + 5_000
            var killed = 0
            while (System.currentTimeMillis() < deadline && killed == 0) {
                killed = MuseRuntime.killSessionProcesses(session, timeoutMs = 500) { pid, force ->
                    ProcessBuilder(
                        killBin!!.absolutePath,
                        if (force) "-9" else "-TERM",
                        pid.toString(),
                    ).start().waitFor()
                }
            }
            assertTrue("expected the sweep to signal the sleeper", killed >= 1)
            val exited = proc.waitFor(5, java.util.concurrent.TimeUnit.SECONDS)
            assertTrue("sleeper should be dead", exited)
        } finally {
            runCatching { proc.destroyForcibly() }
        }
    }

    @Test
    fun parseUsageToMapExtractsPercentages() {
        val parsed = MuseRuntime.parseUsageToMap(
            "Muse Usage\n5-hour allowance: 34% used\nWeekly allowance: 12% used",
        )
        assertEquals(34.0, parsed["fiveHourPct"])
        assertEquals(12.0, parsed["weeklyPct"])
        val empty = MuseRuntime.parseUsageToMap("")
        assertEquals("", empty["rawOutput"])
    }
}
