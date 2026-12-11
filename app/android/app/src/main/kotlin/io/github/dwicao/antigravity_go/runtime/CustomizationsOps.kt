package io.github.dwicao.antigravity_go.runtime

import android.os.Environment
import io.github.dwicao.antigravity_go.concat.ConcatLocator
import io.github.dwicao.antigravity_go.concat.ConcatMcpCoordinator
import io.github.dwicao.antigravity_go.phone.PhoneControlCoordinator
import org.json.JSONObject
import java.io.File

/**
 * Manages `GEMINI.md`, `AGENTS.md`, `CLAUDE.md`, `SKILL.md` agent skills,
 * `settings.json`, customizations discovery/scaffolding, and
 * `$HOME/.gemini/config/mcp_config.json`.
 */
class CustomizationsOps(
    private val homeDir: File,
    private val workspaceDir: File,
    private val bashFile: File,
    private val tmpDir: File,
    private val settingsFile: File,
    private val atomicWriteText: (File, String) -> Unit,
) {
    private val mcpConfigFile: File get() = File(homeDir, ".gemini/config/mcp_config.json")

    @Volatile
    private var lastSyncedGeminiAllowStorage: Boolean? = null

    @Volatile
    private var lastSyncedMcpKey: String? = null

    @Volatile
    private var lastSyncedConcatKey: String? = null

    @Volatile
    private var lastWrittenSettingsSig: String? = null

    data class SkillFrontmatterMeta(
        val name: String,
        val description: String,
        val disableModelInvocation: Boolean = false,
        val userInvocable: Boolean = true,
    )

    companion object {
        private val BLOCK_HEADER_REGEX = Regex("""^([>|])([+-]|\d+)?\s*$""")
        private val ANTIGRAVITY_INCLUDE_REGEX = Regex("""@\[[^\]]+\]\(([^)\s]+)\)""")
        private val CLAUDE_AT_INCLUDE_REGEX = Regex("""(?:^|\s)@([~./A-Za-z0-9_-]+(?:/[A-Za-z0-9._-]+|\.[A-Za-z0-9]{1,8}))""")
        private val RESOURCE_DIRS = listOf("scripts", "references", "examples", "resources")
        private val FRONTMATTER_CLOSE_REGEX = Regex("""^---\s*$""", RegexOption.MULTILINE)
        private val NON_SLUG_CHARS_REGEX = Regex("[^a-z0-9_-]+")

        private fun unquoteYaml(raw: String): String {
            val v = raw.trim()
            if (v.length >= 2 && ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith('\'') && v.endsWith('\'')))) {
                return v.substring(1, v.length - 1)
            }
            return v
        }

        private fun leadingSpaces(line: String): Int {
            var c = 0
            while (c < line.length && (line[c] == ' ' || line[c] == '\t')) c++
            return c
        }

        private fun joinFoldedLines(lines: List<String>): String {
            val paragraphs = mutableListOf<String>()
            val current = mutableListOf<String>()
            for (l in lines) {
                val t = l.trim()
                if (t.isEmpty()) {
                    if (current.isNotEmpty()) {
                        paragraphs.add(current.joinToString(" "))
                        current.clear()
                    }
                } else {
                    current.add(t)
                }
            }
            if (current.isNotEmpty()) paragraphs.add(current.joinToString(" "))
            return paragraphs.joinToString("\n").trim()
        }

        private fun parseYamlBool(raw: String?): Boolean? = when (raw?.trim()?.lowercase()) {
            "true", "yes", "1" -> true
            "false", "no", "0" -> false
            else -> null
        }

        fun parseSkillFrontmatter(raw: String, fallbackName: String): SkillFrontmatterMeta {
            val normalized = raw.replace("\r\n", "\n").trimStart()
            if (!normalized.startsWith("---")) {
                val firstLine = normalized.lineSequence()
                    .map { it.trim() }
                    .firstOrNull { it.isNotEmpty() && !it.startsWith("#") }
                    ?: "SKILL.md loaded"
                return SkillFrontmatterMeta(name = fallbackName, description = firstLine)
            }
            val afterOpen = normalized.indexOf('\n')
            if (afterOpen < 0) {
                return SkillFrontmatterMeta(name = fallbackName, description = "SKILL.md loaded")
            }
            val rest = normalized.substring(afterOpen + 1)
            val closeMatch = FRONTMATTER_CLOSE_REGEX.find(rest)
                ?: return SkillFrontmatterMeta(name = fallbackName, description = "SKILL.md loaded")
            val yamlLines = rest.substring(0, closeMatch.range.first).split('\n')

            val fields = mutableMapOf<String, String>()
            var i = 0
            while (i < yamlLines.size) {
                val line = yamlLines[i]
                val trimmed = line.trim()
                if (trimmed.isEmpty() || trimmed.startsWith("#")) {
                    i++
                    continue
                }
                val keyIndent = leadingSpaces(line)
                val idx = line.indexOf(':')
                if (idx <= keyIndent) {
                    i++
                    continue
                }
                val key = line.substring(keyIndent, idx).trim().lowercase()
                val rawVal = line.substring(idx + 1).trim()
                val blockMatch = BLOCK_HEADER_REGEX.matchEntire(rawVal)
                if (blockMatch != null) {
                    val folded = blockMatch.groupValues[1] == ">"
                    val collected = mutableListOf<String>()
                    var blockIndent: Int? = null
                    i++
                    while (i < yamlLines.size) {
                        val next = yamlLines[i]
                        if (next.trim().isEmpty()) {
                            collected.add("")
                            i++
                            continue
                        }
                        val nextIndent = leadingSpaces(next)
                        if (nextIndent <= keyIndent) break
                        if (blockIndent == null) blockIndent = nextIndent
                        collected.add(next.substring(minOf(blockIndent, next.length)))
                        i++
                    }
                    fields[key] = if (folded) joinFoldedLines(collected) else collected.joinToString("\n").trim()
                    continue
                }
                if (rawVal.isEmpty()) {
                    val parts = mutableListOf<String>()
                    var j = i + 1
                    while (j < yamlLines.size) {
                        val next = yamlLines[j]
                        val nextTrim = next.trim()
                        if (nextTrim.isEmpty() || nextTrim.startsWith("#")) {
                            j++
                            continue
                        }
                        if (leadingSpaces(next) <= keyIndent) break
                        parts.add(unquoteYaml(nextTrim))
                        j++
                    }
                    if (parts.isNotEmpty()) {
                        fields[key] = parts.joinToString(" ")
                    }
                    i = j
                    continue
                }
                fields[key] = unquoteYaml(rawVal)
                i++
            }

            val parsedName = fields["name"]?.takeIf { it.isNotEmpty() }
            val parsedDesc = fields["description"]?.takeIf { it.isNotEmpty() }
            val disableModel = parseYamlBool(fields["disable-model-invocation"])
                ?: parseYamlBool(fields["disable_model_invocation"])
                ?: false
            val userInvocable = parseYamlBool(fields["user-invocable"])
                ?: parseYamlBool(fields["user_invocable"])
                ?: true
            return SkillFrontmatterMeta(
                name = parsedName ?: fallbackName,
                description = parsedDesc ?: "SKILL.md loaded",
                disableModelInvocation = disableModel,
                userInvocable = userInvocable,
            )
        }

        private fun isInsideRoots(candidate: File, allowedCanonicalRoots: List<String>): Boolean {
            val candPath = runCatching { candidate.canonicalPath }.getOrNull() ?: return false
            return allowedCanonicalRoots.any { root ->
                candPath == root || candPath.startsWith("$root${File.separator}")
            }
        }

        internal fun collectAncestorDirsToGitRoot(projectDir: File): List<File> {
            val stopCanonical = setOf(
                "/",
                "/sdcard",
                "/storage",
                "/storage/emulated",
                "/storage/emulated/0",
            )
            val chain = mutableListOf<File>()
            var cur: File? = runCatching { projectDir.canonicalFile }.getOrDefault(projectDir)
            var foundGit = false
            for (step in 0 until 12) {
                if (cur == null) break
                val path = cur.absolutePath
                if (step > 0 && stopCanonical.contains(path)) break
                chain.add(cur)
                if (File(cur, ".git").exists()) {
                    foundGit = true
                    break
                }
                cur = cur.parentFile
            }
            return if (foundGit) chain.reversed() else listOf(projectDir)
        }

        internal fun expandRuleIncludes(
            ruleFile: File,
            rawContent: String,
            homeDir: File,
            allowedCanonicalRoots: List<String>,
            visited: MutableSet<String> = mutableSetOf(),
            depth: Int = 0,
            maxTotalChars: Int = 24_000,
        ): String {
            if (depth >= 2 || rawContent.isBlank()) return rawContent
            val selfCanon = runCatching { ruleFile.canonicalPath }.getOrDefault(ruleFile.absolutePath)
            visited.add(selfCanon)

            val includes = LinkedHashSet<String>()
            var inFence = false
            for (line in rawContent.lineSequence()) {
                val trimmed = line.trim()
                if (trimmed.startsWith("```")) {
                    inFence = !inFence
                    continue
                }
                if (inFence) continue
                for (m in ANTIGRAVITY_INCLUDE_REGEX.findAll(line)) {
                    includes.add(m.groupValues[1].trim())
                }
                for (m in CLAUDE_AT_INCLUDE_REGEX.findAll(line)) {
                    val ref = m.groupValues[1].trim()
                    if (ref.contains('/') || ref.endsWith(".md") || ref.endsWith(".txt")) {
                        includes.add(ref)
                    }
                }
            }
            if (includes.isEmpty()) return rawContent

            val sb = StringBuilder(rawContent.trimEnd())
            for (ref in includes) {
                if (sb.length >= maxTotalChars) break
                val resolved = when {
                    ref.startsWith("~/") -> File(homeDir, ref.substring(2))
                    File(ref).isAbsolute -> File(ref)
                    else -> File(ruleFile.parentFile ?: homeDir, ref)
                }
                if (!resolved.isFile) continue
                if (!isInsideRoots(resolved, allowedCanonicalRoots)) continue
                val canon = runCatching { resolved.canonicalPath }.getOrDefault(resolved.absolutePath)
                if (!visited.add(canon)) continue
                val incText = runCatching { resolved.readText() }.getOrNull()?.trim().orEmpty()
                if (incText.isEmpty()) continue
                val nested = expandRuleIncludes(
                    ruleFile = resolved,
                    rawContent = incText,
                    homeDir = homeDir,
                    allowedCanonicalRoots = allowedCanonicalRoots,
                    visited = visited,
                    depth = depth + 1,
                    maxTotalChars = (maxTotalChars - sb.length).coerceAtLeast(1024),
                )
                val room = (maxTotalChars - sb.length - 64).coerceAtMost(8000)
                if (room <= 128) break
                val trimmedInc = if (nested.length > room) "${nested.take(room)}\n...[truncated]" else nested
                sb.append("\n\n### Included from `$ref`\n").append(trimmedInc)
            }
            return sb.toString()
        }

        internal fun collectSkillResources(skillDir: File, maxFiles: Int = 20): List<String> {
            val out = mutableListOf<String>()
            fun walk(dir: File, prefix: String, depth: Int) {
                if (depth > 3 || out.size >= maxFiles) return
                val entries = dir.listFiles()?.sortedBy { it.name } ?: return
                for (f in entries) {
                    if (out.size >= maxFiles) break
                    val rel = "$prefix/${f.name}"
                    if (f.isFile) {
                        out.add(rel)
                    } else if (f.isDirectory) {
                        walk(f, rel, depth + 1)
                    }
                }
            }
            for (sub in RESOURCE_DIRS) {
                val subDir = File(skillDir, sub)
                if (subDir.isDirectory) {
                    walk(subDir, sub, 1)
                }
            }
            return out
        }

        internal fun collectMarkdownFilesBounded(root: File, maxDepth: Int = 3): List<File> {
            if (!root.exists() || !root.isDirectory) return emptyList()
            val out = mutableListOf<File>()
            fun walk(dir: File, depth: Int) {
                if (depth > maxDepth) return
                val entries = dir.listFiles()?.sortedBy { it.name } ?: return
                for (f in entries) {
                    if (f.isFile && (f.name.endsWith(".md", ignoreCase = true) || depth == 0)) {
                        out.add(f)
                    } else if (f.isDirectory) {
                        walk(f, depth + 1)
                    }
                }
            }
            walk(root, 0)
            return out
        }
    }

    fun syncManagedGeminiMd(allowStorage: Boolean) {
        try {
            val geminiMd = File(homeDir, ".gemini/GEMINI.md")
            if (lastSyncedGeminiAllowStorage == allowStorage && geminiMd.exists()) {
                return
            }
            val marker = "<!-- antigravity-go:managed"
            if (geminiMd.exists()) {
                val existing = geminiMd.readText()
                if (!existing.startsWith(marker)) {
                    lastSyncedGeminiAllowStorage = allowStorage
                    return
                }
            }
            geminiMd.parentFile?.mkdirs()
            val storageSection = if (allowStorage) {
                val extRoot = Environment.getExternalStorageDirectory()?.absolutePath
                    ?: "/storage/emulated/0"
                "- Phone Storage (All Files Access GRANTED): Internal storage is directly accessible at `/sdcard`, `$extRoot`, and `~/sdcard` (Downloads: `/sdcard/Download`, Photos: `/sdcard/DCIM`). Explain changes before editing or deleting personal user files."
            } else {
                "- Phone Storage: All Files Access is not currently granted. Only workspace files (`${workspaceDir.absolutePath}`) are writable; if the user asks for `/sdcard` or Downloads, remind them to enable All Files Access in Settings."
            }
            val managedContent = """
                |$marker — Remove this line to stop Antigravity Go from auto-updating runtime context -->
                |# Antigravity Go — Android Runtime Context
                |
                |- You are running natively on Android (no root required). There is **no OS terminal sandbox** (bubblewrap/landlock); never select or require `auto` sandbox mode.
                |- Shell commands run via bundled `bash` and BusyBox POSIX tools (`ls`, `find`, `grep`, `sed`, `awk`, `cat`, `head`, `tail`, `wc`, `tar`, `gzip`, `unzip`, etc.) preloaded in `${'$'}PATH` (`SHELL=${bashFile.absolutePath}`, `TMPDIR=${tmpDir.absolutePath}`).
                |- Default workspace: `${workspaceDir.absolutePath}`.
                |$storageSection
                |- Keep replies well-structured for mobile and Samsung DeX screens.
                |""".trimMargin()
            if (!geminiMd.exists() || geminiMd.readText() != managedContent) {
                geminiMd.writeText(managedContent)
            }
            lastSyncedGeminiAllowStorage = allowStorage
        } catch (_: Throwable) {}
    }

    fun readSettings(): Map<String, Any?> {
        if (!settingsFile.exists()) return emptyMap()
        return try {
            val obj = JSONObject(settingsFile.readText())
            val map = mutableMapOf<String, Any?>()
            for (k in obj.keys()) {
                map[k] = obj.get(k)
            }
            map
        } catch (_: Throwable) {
            emptyMap()
        }
    }

    fun writeSettings(patch: Map<String, Any?>) {
        val sig = patch.entries.sortedBy { it.key }.joinToString("|") { "${it.key}=${it.value}" }
        if (lastWrittenSettingsSig == sig && settingsFile.exists()) return
        settingsFile.parentFile?.mkdirs()
        val obj = if (settingsFile.exists()) {
            try {
                JSONObject(settingsFile.readText())
            } catch (_: Throwable) {
                JSONObject()
            }
        } else {
            JSONObject()
        }
        var changed = !settingsFile.exists()
        for ((k, v) in patch) {
            if (v == null) {
                if (obj.has(k)) {
                    obj.remove(k)
                    changed = true
                }
            } else {
                val wrapped = JSONObject.wrap(v)
                if (obj.opt(k)?.toString() != wrapped?.toString()) {
                    obj.put(k, wrapped)
                    changed = true
                }
            }
        }
        if (changed) {
            atomicWriteText(settingsFile, obj.toString(2))
        }
        lastWrittenSettingsSig = sig
    }

    /**
     * Synchronizes `$HOME/.gemini/config/mcp_config.json` with the live local
     * [PhoneControlCoordinator] HTTP MCP server when enabled, preserving user entries.
     */
    fun syncPhoneMcpRegistration() {
        try {
            val endpoint = PhoneControlCoordinator.currentMcpEndpoint()
            val epKey = if (endpoint != null) "${endpoint.url}|${endpoint.authToken}" else "off"
            if (lastSyncedMcpKey == epKey && mcpConfigFile.exists()) return
            val root = if (mcpConfigFile.exists()) {
                runCatching { JSONObject(mcpConfigFile.readText()) }.getOrElse { JSONObject() }
            } else {
                JSONObject()
            }
            val servers = root.optJSONObject("mcpServers") ?: JSONObject()
            if (endpoint != null) {
                servers.put(
                    "phone-control",
                    JSONObject()
                        .put("disabled", false)
                        .put("serverUrl", endpoint.url)
                        .put(
                            "headers",
                            JSONObject().put("Authorization", "Bearer ${endpoint.authToken}"),
                        ),
                )
            } else {
                servers.remove("phone-control")
            }
            root.put("mcpServers", servers)
            atomicWriteText(mcpConfigFile, root.toString(2))
            lastSyncedMcpKey = epKey
        } catch (_: Throwable) {}
    }

    /**
     * Synchronizes `$HOME/.gemini/config/mcp_config.json`'s `concat` entry
     * with the Concat video editor, mirroring [syncPhoneMcpRegistration]:
     * when the loopback HTTP bridge is live the entry is HTTP (what the
     * ACP agent and the OpenAI-compat tool loop can both call), otherwise
     * a located `concat` binary is registered directly as the stdio server
     * `concat --mcp <mode>` (what a Claude-Code-style client or a desktop
     * `agy` spawns itself), and with no binary the managed entry is
     * removed. Other servers' entries are preserved.
     */
    fun syncConcatMcpRegistration() {
        try {
            val config = ConcatLocator.locate(homeDir, workspaceDir)
            val endpoint = config?.let { ConcatMcpCoordinator.ensureStarted(it) }
            val epKey = when {
                endpoint != null -> "http|${endpoint.url}|${endpoint.authToken}"
                config != null -> "stdio|${config.binary.absolutePath}|${config.mode}|" +
                    config.roots.joinToString(":")
                else -> "off"
            }
            if (lastSyncedConcatKey == epKey && mcpConfigFile.exists()) return
            val root = if (mcpConfigFile.exists()) {
                runCatching { JSONObject(mcpConfigFile.readText()) }.getOrElse { JSONObject() }
            } else {
                JSONObject()
            }
            val servers = root.optJSONObject("mcpServers") ?: JSONObject()
            when {
                endpoint != null -> {
                    servers.put(
                        "concat",
                        JSONObject()
                            .put("disabled", false)
                            .put("type", "http")
                            .put("serverUrl", endpoint.url)
                            .put(
                                "headers",
                                JSONObject().put("Authorization", "Bearer ${endpoint.authToken}"),
                            ),
                    )
                }
                config != null -> {
                    servers.put(
                        "concat",
                        JSONObject()
                            .put("disabled", false)
                            .put("command", config.binary.absolutePath)
                            .put(
                                "args",
                                org.json.JSONArray().apply {
                                    config.mcpArgs.forEach { put(it) }
                                },
                            )
                            .put(
                                "env",
                                JSONObject().put(
                                    "CONCAT_MCP_ROOTS",
                                    config.roots.joinToString(":"),
                                ),
                            ),
                    )
                }
                else -> servers.remove("concat")
            }
            root.put("mcpServers", servers)
            atomicWriteText(mcpConfigFile, root.toString(2))
            lastSyncedConcatKey = epKey
        } catch (_: Throwable) {}
    }

    fun addHttpMcpServer(
        name: String,
        url: String,
        authHeader: String? = null,
    ): Boolean {
        val cleanName = name.trim()
        val cleanUrl = url.trim()
        if (cleanName.isEmpty() || cleanUrl.isEmpty()) return false
        return try {
            val root = if (mcpConfigFile.exists()) {
                runCatching { JSONObject(mcpConfigFile.readText()) }.getOrElse { JSONObject() }
            } else {
                JSONObject()
            }
            val servers = root.optJSONObject("mcpServers") ?: JSONObject()
            val entry = JSONObject()
                .put("disabled", false)
                .put("type", "http")
                .put("serverUrl", cleanUrl)
                .put("url", cleanUrl)
            if (!authHeader.isNullOrBlank()) {
                entry.put("headers", JSONObject().put("Authorization", authHeader.trim()))
            }
            servers.put(cleanName, entry)
            root.put("mcpServers", servers)
            atomicWriteText(mcpConfigFile, root.toString(2))
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun createSkill(
        name: String,
        description: String,
        scope: String,
        cwd: String?,
        content: String? = null,
    ): String {
        val slug = name.trim()
            .lowercase()
            .replace(NON_SLUG_CHARS_REGEX, "-")
            .trim('-')
            .ifEmpty { "custom-skill" }
        val projectDir = if (!cwd.isNullOrBlank()) File(cwd) else workspaceDir
        val skillsRoot = if (scope.equals("Global", ignoreCase = true)) {
            File(homeDir, ".gemini/skills")
        } else {
            File(projectDir, ".agents/skills")
        }
        val skillFile = File(skillsRoot, "$slug/SKILL.md")
        skillFile.parentFile?.mkdirs()
        val body = content?.takeIf { it.isNotBlank() } ?: """
            |---
            |name: $slug
            |description: ${description.trim().ifEmpty { "Describe when and how the agent should use this skill." }}
            |---
            |
            |# $slug
            |
            |## Instructions
            |1. Inspect relevant files in the workspace first.
            |2. Follow instructions in `AGENTS.md` and `GEMINI.md`.
            |3. Verify changes before concluding.
            |""".trimMargin()
        atomicWriteText(skillFile, body)
        return skillFile.absolutePath
    }

    fun listCustomizations(cwd: String?): List<Map<String, Any?>> {
        BuiltinHarnessSkills.syncBuiltins(homeDir, atomicWriteText)
        val items = mutableListOf<Map<String, Any?>>()
        val projectDir = if (!cwd.isNullOrBlank()) File(cwd) else workspaceDir
        val ancestors = collectAncestorDirsToGitRoot(projectDir)
        val gitRootOrProject = ancestors.firstOrNull() ?: projectDir
        val allowedRoots = listOf(homeDir, workspaceDir, gitRootOrProject, projectDir)
            .mapNotNull { runCatching { it.canonicalPath }.getOrNull() }
            .distinct()
        val seenPaths = HashSet<String>()

        fun addRuleFile(
            file: File,
            name: String,
            scope: String,
            description: String,
            includeWhenMissing: Boolean = false,
            expandIncludes: Boolean = true,
        ) {
            val canonical = runCatching { file.canonicalPath }.getOrDefault(file.absolutePath)
            if (!seenPaths.add(canonical)) return
            val exists = file.isFile
            if (!exists && !includeWhenMissing) return
            val raw = if (exists) runCatching { file.readText() }.getOrDefault("") else ""
            val content = if (exists && expandIncludes) {
                expandRuleIncludes(file, raw, homeDir, allowedRoots)
            } else {
                raw
            }
            items.add(
                mapOf(
                    "kind" to "rule",
                    "name" to name,
                    "scope" to scope,
                    "path" to file.absolutePath,
                    "description" to description,
                    "enabled" to exists,
                    "content" to content,
                )
            )
        }

        // Global rules (GEMINI.md, AGENTS.md, CLAUDE.md, and global rule dirs)
        addRuleFile(
            file = File(homeDir, ".gemini/GEMINI.md"),
            name = "Global Rules (GEMINI.md)",
            scope = "Global",
            description = "Global Antigravity instructions applied to every conversation",
            includeWhenMissing = true,
            expandIncludes = false,
        )
        val globalAgentsCandidates = listOf(
            File(homeDir, ".agents/AGENTS.md"),
            File(homeDir, ".gemini/AGENTS.md"),
            File(homeDir, ".gemini/antigravity-cli/AGENTS.md"),
        )
        val hasAnyGlobalAgents = globalAgentsCandidates.any { it.isFile }
        addRuleFile(
            file = globalAgentsCandidates.first(),
            name = "Global Agents (AGENTS.md)",
            scope = "Global",
            description = "Cross-agent global instructions (AGENTS.md)",
            includeWhenMissing = !hasAnyGlobalAgents,
        )
        for (extraGlobalAgents in globalAgentsCandidates.drop(1)) {
            addRuleFile(
                file = extraGlobalAgents,
                name = "Global Agents (AGENTS.md)",
                scope = "Global",
                description = "Cross-agent global instructions (AGENTS.md)",
            )
        }
        addRuleFile(
            file = File(homeDir, ".claude/CLAUDE.md"),
            name = "Global Claude (CLAUDE.md)",
            scope = "Global",
            description = "Claude Code global instructions (~/.claude/CLAUDE.md)",
        )
        for (globalRulesRoot in listOf(
            File(homeDir, ".gemini/config/rules"),
            File(homeDir, ".claude/rules"),
        )) {
            for (f in collectMarkdownFilesBounded(globalRulesRoot)) {
                addRuleFile(
                    file = f,
                    name = f.name,
                    scope = "Global",
                    description = "Global modular rule",
                )
            }
        }

        // Hierarchical workspace rules (walked from git root down to current cwd)
        val projectCanon = runCatching { projectDir.canonicalPath }.getOrNull()
        for (dir in ancestors) {
            val isLeaf = dir == projectDir ||
                (projectCanon != null && runCatching { dir.canonicalPath }.getOrNull() == projectCanon)
            addRuleFile(
                file = File(dir, "AGENTS.md"),
                name = if (isLeaf) "Project Agents (AGENTS.md)" else "${dir.name}/AGENTS.md",
                scope = "Project",
                description = "Repository-level agent instructions & conventions (AGENTS.md)",
                includeWhenMissing = isLeaf,
            )
            addRuleFile(
                file = File(dir, "AGENTS.override.md"),
                name = if (isLeaf) "Project Agents Override (AGENTS.override.md)" else "${dir.name}/AGENTS.override.md",
                scope = "Project",
                description = "Local override instructions (AGENTS.override.md)",
            )
            addRuleFile(
                file = File(dir, "GEMINI.md"),
                name = if (isLeaf) "Project GEMINI.md" else "${dir.name}/GEMINI.md",
                scope = "Project",
                description = "Project Antigravity instructions (GEMINI.md)",
            )
            addRuleFile(
                file = File(dir, "CLAUDE.md"),
                name = if (isLeaf) "Project Claude (CLAUDE.md)" else "${dir.name}/CLAUDE.md",
                scope = "Project",
                description = "Claude Code project instructions (CLAUDE.md)",
            )
            addRuleFile(
                file = File(dir, "CLAUDE.local.md"),
                name = if (isLeaf) "Project Claude Local (CLAUDE.local.md)" else "${dir.name}/CLAUDE.local.md",
                scope = "Project",
                description = "Local non-committed Claude instructions (CLAUDE.local.md)",
            )
            addRuleFile(
                file = File(dir, ".claude/CLAUDE.md"),
                name = "Workspace .claude/CLAUDE.md",
                scope = "Project",
                description = "Workspace Claude instructions (.claude/CLAUDE.md)",
            )
            addRuleFile(
                file = File(dir, ".agents/AGENTS.md"),
                name = "Workspace .agents/AGENTS.md",
                scope = "Project",
                description = "Workspace agent instructions (.agents/AGENTS.md)",
            )
            addRuleFile(
                file = File(dir, ".agent/AGENTS.md"),
                name = "Workspace .agent/AGENTS.md",
                scope = "Project",
                description = "Legacy workspace agent instructions (.agent/AGENTS.md)",
            )
            addRuleFile(
                file = File(dir, ".gemini/AGENTS.md"),
                name = "Workspace .gemini/AGENTS.md",
                scope = "Project",
                description = "Workspace agent instructions (.gemini/AGENTS.md)",
            )

            for (rulesDir in listOf(
                File(dir, ".agents/rules"),
                File(dir, ".agent/rules"),
                File(dir, ".gemini/rules"),
                File(dir, ".claude/rules"),
            )) {
                for (f in collectMarkdownFilesBounded(rulesDir)) {
                    val relName = runCatching {
                        f.relativeTo(rulesDir).path.replace('\\', '/')
                    }.getOrDefault(f.name)
                    addRuleFile(
                        file = f,
                        name = relName,
                        scope = "Project",
                        description = "Workspace rule (${rulesDir.parentFile?.name}/${rulesDir.name})",
                    )
                }
            }
        }

        // Skills (SKILL.md) across Project (deepest -> git root), Global, and Built-in directories
        val seenSkills = HashSet<String>()
        val skillRoots = mutableListOf<Pair<String, File>>()
        for (dir in ancestors.reversed()) {
            skillRoots.add("Project" to File(dir, ".agents/skills"))
            skillRoots.add("Project" to File(dir, ".agent/skills"))
            skillRoots.add("Project" to File(dir, ".gemini/skills"))
            skillRoots.add("Project" to File(dir, ".claude/skills"))
        }
        skillRoots.add("Global" to File(homeDir, ".gemini/antigravity-cli/skills"))
        skillRoots.add("Global" to File(homeDir, ".gemini/skills"))
        skillRoots.add("Global" to File(homeDir, ".agents/skills"))
        skillRoots.add("Global" to File(homeDir, ".claude/skills"))
        skillRoots.add("Built-in" to File(homeDir, ".gemini/antigravity-cli/harness-skills"))
        skillRoots.add("Built-in" to File(homeDir, ".gemini/antigravity-cli/builtin/skills"))

        for ((scope, root) in skillRoots) {
            if (!root.exists() || !root.isDirectory) continue
            root.listFiles()?.filter { it.isDirectory }?.sortedBy { it.name }?.forEach { dir ->
                val skillMd = File(dir, "SKILL.md")
                val canonical = runCatching { skillMd.canonicalPath }.getOrDefault(skillMd.absolutePath)
                if (!seenPaths.add(canonical)) return@forEach
                val exists = skillMd.isFile
                val rawContent = if (exists) runCatching { skillMd.readText() }.getOrDefault("") else ""
                val meta = if (exists) {
                    parseSkillFrontmatter(rawContent, dir.name)
                } else {
                    SkillFrontmatterMeta(name = dir.name, description = "Skill folder (missing SKILL.md)")
                }
                val dedupKey = "${scope.lowercase()}:${meta.name.lowercase()}"
                if (!seenSkills.add(dedupKey)) return@forEach
                val resources = if (exists) collectSkillResources(dir) else emptyList()
                items.add(
                    mapOf(
                        "kind" to "skill",
                        "name" to meta.name,
                        "scope" to scope,
                        "path" to skillMd.absolutePath,
                        "description" to meta.description,
                        "enabled" to exists,
                        "content" to rawContent,
                        "resources" to resources,
                        "disableModelInvocation" to meta.disableModelInvocation,
                        "userInvocable" to meta.userInvocable,
                    )
                )
            }
        }

        // Collect MCP servers from both settings.json and ~/.gemini/config/mcp_config.json
        val seenMcp = HashSet<String>()
        fun addMcpFromObj(mcpObj: JSONObject?, scopeLabel: String) {
            if (mcpObj == null) return
            for (key in mcpObj.keys()) {
                if (!seenMcp.add(key)) continue
                val cfg = mcpObj.optJSONObject(key)
                items.add(
                    mapOf(
                        "kind" to "mcpServer",
                        "name" to key,
                        "scope" to scopeLabel,
                        "path" to (
                            cfg?.optString("command")?.takeIf { it.isNotBlank() }
                                ?: cfg?.optString("serverUrl")?.takeIf { it.isNotBlank() }
                                ?: cfg?.optString("url")?.takeIf { it.isNotBlank() }
                                ?: "configured"
                            ),
                        "description" to "Model Context Protocol server",
                        "enabled" to !(cfg?.optBoolean("disabled", false) ?: false),
                    )
                )
            }
        }

        if (mcpConfigFile.exists()) {
            runCatching {
                val cfg = JSONObject(mcpConfigFile.readText())
                addMcpFromObj(cfg.optJSONObject("mcpServers"), "Global")
            }
        }
        val settings = readSettings()
        addMcpFromObj(settings["mcpServers"] as? JSONObject, "Global")
        return items
    }
}
