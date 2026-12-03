package io.github.dwicao.antigravity_go.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
