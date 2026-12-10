package io.github.dwicao.antigravity_go.runtime

/**
 * Pure derivation of `git show --numstat` / `--name-status` output
 * from the unified patch of the same commit, so `gitCommitAndPush`
 * needs one `git show` spawn instead of three.
 *
 * Returns null for anything the parser cannot handle exactly
 * (quoted paths, spaces in paths, malformed headers) — callers must
 * fall back to the native git commands in that case.
 */
internal object GitShowSummary {

    data class Summaries(val numstat: String, val nameStatus: String)

    fun derive(patch: String): Summaries? {
        if (patch.isBlank()) return Summaries("", "")
        val numstatLines = mutableListOf<String>()
        val nameStatusLines = mutableListOf<String>()

        var oldPath: String? = null
        var newPath: String? = null
        var status: String? = null
        var similarity: Int? = null
        var added = 0
        var deleted = 0
        var binary = false
        var inHunks = false

        fun flush() {
            val o = oldPath ?: return
            val n = newPath ?: return
            val st = status ?: "M"
            val displayPath = when (st) {
                "R", "C" -> renameNotation(o, n)
                "D" -> o
                else -> n
            }
            numstatLines.add(
                if (binary) "-\t-\t$displayPath" else "$added\t$deleted\t$displayPath",
            )
            nameStatusLines.add(
                when (st) {
                    "R", "C" -> "$st${similarity?.let { "%03d".format(it) } ?: "100"}\t$o\t$n"
                    "D" -> "D\t$o"
                    else -> "$st\t$n"
                },
            )
            oldPath = null
            newPath = null
            status = null
            similarity = null
            added = 0
            deleted = 0
            binary = false
            inHunks = false
        }

        for (rawLine in patch.lineSequence()) {
            val line = rawLine.trimEnd('\r')
            if (line.startsWith("diff --git ")) {
                flush()
                val rest = line.removePrefix("diff --git ")
                // Git quotes unusual paths; spaces in a path make
                // a/<old> b/<new> ambiguous (>2 parts). Bail out and
                // let the caller use native git in those cases.
                if (rest.contains('"')) return null
                val parts = rest.split(" ")
                if (parts.size != 2) return null
                oldPath = parts[0].removePrefix("a/")
                newPath = parts[1].removePrefix("b/")
                continue
            }
            if (oldPath == null) {
                // Commit header / preamble before the first file.
                continue
            }
            when {
                line.startsWith("new file mode ") -> status = "A"
                line.startsWith("deleted file mode ") -> status = "D"
                line.startsWith("rename from ") -> {
                    status = "R"
                    oldPath = line.removePrefix("rename from ").trim()
                }
                line.startsWith("rename to ") -> {
                    status = "R"
                    newPath = line.removePrefix("rename to ").trim()
                }
                line.startsWith("copy from ") -> {
                    status = "C"
                    oldPath = line.removePrefix("copy from ").trim()
                }
                line.startsWith("copy to ") -> {
                    status = "C"
                    newPath = line.removePrefix("copy to ").trim()
                }
                line.startsWith("similarity index ") -> {
                    similarity = line.removePrefix("similarity index ").trim().removeSuffix("%").toIntOrNull()
                }
                line.startsWith("old mode ") -> {
                    // Mode-only or type change; refined below when the
                    // new mode line arrives (still just M unless the
                    // file type bits change, which the patch marks by
                    // a delete+add pair rather than old/new mode).
                    if (status == null) status = "M"
                }
                line.startsWith("Binary files ") -> binary = true
                line.startsWith("GIT binary patch") -> binary = true
                line.startsWith("@@ ") -> inHunks = true
                inHunks && line.startsWith("+") && !line.startsWith("+++") -> added++
                inHunks && line.startsWith("-") && !line.startsWith("---") -> deleted++
            }
        }
        flush()
        return Summaries(
            numstat = numstatLines.joinToString("\n"),
            nameStatus = nameStatusLines.joinToString("\n"),
        )
    }

    /** Git numstat rename notation: `dir/{old => new}/rest`. */
    internal fun renameNotation(oldPath: String, newPath: String): String {
        var prefixLen = 0
        val maxPrefix = minOf(oldPath.length, newPath.length)
        while (prefixLen < maxPrefix && oldPath[prefixLen] == newPath[prefixLen]) {
            prefixLen++
        }
        // Trim prefix back to a '/' boundary (keep the slash).
        val slash = oldPath.lastIndexOf('/', prefixLen - 1)
        val prefix = if (slash >= 0) oldPath.substring(0, slash + 1) else ""
        var suffixLen = 0
        val maxSuffix = minOf(oldPath.length, newPath.length) - prefix.length
        while (
            suffixLen < maxSuffix &&
            oldPath[oldPath.length - 1 - suffixLen] == newPath[newPath.length - 1 - suffixLen]
        ) {
            suffixLen++
        }
        val suffixStartOld = oldPath.length - suffixLen
        val slashSuffix = oldPath.indexOf('/', suffixStartOld)
        val suffix = if (slashSuffix >= 0) oldPath.substring(slashSuffix) else ""
        if (prefix.isEmpty() && suffix.isEmpty()) return "$oldPath => $newPath"
        val midOld = oldPath.substring(prefix.length, oldPath.length - suffix.length)
        val midNew = newPath.substring(prefix.length, newPath.length - suffix.length)
        return "$prefix{$midOld => $midNew}$suffix"
    }
}
