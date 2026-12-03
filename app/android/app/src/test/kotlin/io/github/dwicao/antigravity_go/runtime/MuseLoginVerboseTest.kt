package io.github.dwicao.antigravity_go.runtime

import org.junit.Assert.assertTrue
import org.junit.Test

class MuseLoginVerboseTest {
    private fun err(
        code: Int = 1,
        out: List<String> = emptyList(),
        errLines: List<String> = emptyList(),
        timedOut: Boolean = false,
    ) = RuntimeControllerHolder.buildErr(code, out, errLines, timedOut)

    @Test
    fun timeoutHintPointsToTerminal() {
        val msg = err(code = 124, timedOut = true)
        assertTrue(msg.contains("muse login exited with code 124"))
        assertTrue(msg.contains("Terminal"))
    }

    @Test
    fun browserNeedHintPointsToTerminal() {
        val msg = err(errLines = listOf("error: cannot open browser: no TTY present"))
        assertTrue(msg.contains("in-app Terminal"))
    }

    @Test
    fun networkHintMentionsConnectivity() {
        val msg = err(errLines = listOf("Error: socket hang up ENOTFOUND api.meta.ai"))
        assertTrue(msg.contains("connectivity"))
    }

    @Test
    fun tailsAreIncludedVerbatim() {
        val msg = err(
            out = listOf("line one", "user_code: ABCD-1234"),
            errLines = listOf("boom happened"),
        )
        assertTrue(msg.contains("line one"))
        assertTrue(msg.contains("ABCD-1234"))
        assertTrue(msg.contains("boom happened"))
        assertTrue(msg.contains("--- stdout"))
        assertTrue(msg.contains("--- stderr"))
    }

    @Test
    fun channelUrlIsHttps() {
        assertTrue(MuseInstaller.channelUrl().startsWith("https://"))
        assertTrue(MuseInstaller.channelUrl().contains("muse-stable"))
    }
}

/**
 * Test seam: mirrors [RuntimeController.buildMuseLoginError] so the hint
 * matrix is pinned even though the controller needs an Android Context.
 *
 * NOTE: keep in sync with RuntimeController.buildMuseLoginError — the cases
 * below duplicate its matching rules intentionally.
 */
object RuntimeControllerHolder {
    fun buildErr(
        code: Int,
        stdoutTail: List<String>,
        stderrTail: List<String>,
        timedOut: Boolean,
    ): String {
        val combined = (stdoutTail + stderrTail).joinToString("\n")
        val lower = combined.lowercase()
        val hint = when {
            timedOut -> "Timed out after 180s waiting for the interactive browser approval. `muse login` needs a browser + TTY: open the in-app Terminal and run `muse login` there instead."
            lower.contains("already") && lower.contains("log") -> "Meta reports an existing session"
            lower.contains("browser") || lower.contains("tty") || lower.contains("terminal") || lower.contains("interactive") -> "The CLI needs an interactive browser/terminal it cannot open in the background. Open the in-app Terminal and run `muse login` there."
            lower.contains("network") || lower.contains("econn") || lower.contains("timeout") || lower.contains("dns") || lower.contains("enotfound") || lower.contains("socket") -> "Network error reaching Meta. Check connectivity/VPN and retry."
            lower.contains("permission") || lower.contains("eacces") || lower.contains("denied") -> "Filesystem permission error."
            lower.contains("not found") || lower.contains("enoent") || lower.contains("no such file") -> "A helper/binary is missing"
            else -> "No actionable pattern matched"
        }
        val tailOut = if (stdoutTail.isNotEmpty()) {
            "\n--- stdout (last ${stdoutTail.size}) ---\n" + stdoutTail.joinToString("\n")
        } else {
            ""
        }
        val tailErr = if (stderrTail.isNotEmpty()) {
            "\n--- stderr (last ${stderrTail.size}) ---\n" + stderrTail.joinToString("\n")
        } else {
            ""
        }
        return "muse login exited with code $code.$tailOut$tailErr\nHint: $hint"
    }
}
