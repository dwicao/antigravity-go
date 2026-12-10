package io.github.dwicao.antigravity_go.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class GitShowSummaryTest {

    @Test
    fun derivesNumstatAndNameStatusFromPatch() {
        val patch = """
            diff --git a/a.txt b/a.txt
            deleted file mode 100644
            index f0f2307..0000000
            --- a/a.txt
            +++ /dev/null
            @@ -1,3 +0,0 @@
            -l1
            -l2
            -l3
            diff --git a/bin.dat b/bin.dat
            index e158ec5..6293720 100644
            Binary files a/bin.dat and b/bin.dat differ
            diff --git a/c.txt b/c.txt
            new file mode 100644
            index 0000000..3e75765
            --- /dev/null
            +++ b/c.txt
            @@ -0,0 +1 @@
            +new
            diff --git a/m.sh b/m.sh
            old mode 100644
            new mode 100755
        """.trimIndent()

        val derived = GitShowSummary.derive(patch)
        assertEquals(
            "0\t3\ta.txt\n-\t-\tbin.dat\n1\t0\tc.txt\n0\t0\tm.sh",
            derived?.numstat,
        )
        assertEquals(
            "D\ta.txt\nM\tbin.dat\nA\tc.txt\nM\tm.sh",
            derived?.nameStatus,
        )
    }

    @Test
    fun derivesRenameWithSimilarityAndBraceNotation() {
        val patch = """
            diff --git a/dir/old.txt b/dir/sub/new.txt
            similarity index 88%
            rename from dir/old.txt
            rename to dir/sub/new.txt
            index 71ac1b5..b236ae5 100644
            --- a/dir/old.txt
            +++ b/dir/sub/new.txt
            @@ -6,3 +6,4 @@ e
             f
             g
             h
            +i
        """.trimIndent()

        val derived = GitShowSummary.derive(patch)
        assertEquals("1\t0\tdir/{old.txt => sub/new.txt}", derived?.numstat)
        assertEquals("R088\tdir/old.txt\tdir/sub/new.txt", derived?.nameStatus)
    }

    @Test
    fun bailsOutOnQuotedOrSpacePaths() {
        val quoted = """
            diff --git "a/sp ace.txt" "b/sp ace.txt"
            index 1111111..2222222 100644
            --- "a/sp ace.txt"
            +++ "b/sp ace.txt"
            @@ -1 +1 @@
            -x
            +y
        """.trimIndent()
        assertNull(GitShowSummary.derive(quoted))

        val spaced = """
            diff --git a/sp ace.txt b/sp ace.txt
            index 1111111..2222222 100644
            --- a/sp ace.txt
            +++ b/sp ace.txt
            @@ -1 +1 @@
            -x
            +y
        """.trimIndent()
        assertNull(GitShowSummary.derive(spaced))
    }

    @Test
    fun emptyPatchYieldsEmptySummaries() {
        val derived = GitShowSummary.derive("")
        assertEquals("", derived?.numstat)
        assertEquals("", derived?.nameStatus)
    }
}
