package io.github.dwicao.antigravity_go.concat

import org.json.JSONObject
import java.io.File

/**
 * Where the Concat editor binary is and where it may write, found next
 * to what already names it: an explicit config, then the usual places a
 * `concat` executable lives on this machine.
 */
data class ConcatConfig(
    val binary: File,
    /** Folders Concat may write in headless mode (`CONCAT_MCP_ROOTS`). */
    val roots: List<String>,
    /** The engine mode handed to the MCP server: headless, window or auto. */
    val mode: String,
    /**
     * The installed bundle's library folder, put on the server's
     * `LD_LIBRARY_PATH` so its bundled `.so` files load from app-private
     * storage. `null` for a system binary that needs none.
     */
    val libDir: File? = null,
) {
    /**
     * How the binary is invoked as an MCP server. The shipped app takes
     * `--mcp <mode>` (`concat --mcp headless`); the standalone developer
     * binary built from `crates/concat-mcp` is itself the server and
     * takes the mode alone (`concat-mcp headless`). Both are found by
     * [ConcatLocator], so the arguments follow the file name.
     */
    val mcpArgs: List<String>
        get() = if (binary.name.contains("mcp")) {
            listOf(mode)
        } else {
            listOf("--mcp", mode)
        }
}

object ConcatLocator {
    const val CONFIG_RELATIVE_PATH = ".gemini/config/concat_mcp.json"

    private val VALID_MODES = setOf("auto", "window", "headless")

    /**
     * Locates a usable Concat binary, or `null` when there is none (the
     * bridge then stays off and no MCP server is registered - video
     * editing is simply unavailable, never faked).
     *
     * An explicit `"binary"` in `$HOME/.gemini/config/concat_mcp.json`
     * wins and must itself be executable; the same file may set
     * `"roots"` (folders Concat may write in) and `"mode"`. Otherwise
     * `PATH`, the Termux prefix, per-user bin folders and a workspace
     * `.concat/concat` are tried, in that order.
     */
    fun locate(homeDir: File, workspaceDir: File): ConcatConfig? {
        val configFile = File(homeDir, CONFIG_RELATIVE_PATH)
        var configuredBinary: String? = null
        var configuredRoots: List<String>? = null
        var configuredMode = "headless"
        if (configFile.isFile) {
            runCatching {
                val cfg = JSONObject(configFile.readText())
                configuredBinary = cfg.optString("binary").trim().takeIf { it.isNotEmpty() }
                cfg.optJSONArray("roots")?.let { arr ->
                    configuredRoots = (0 until arr.length())
                        .map { arr.optString(it).trim() }
                        .filter { it.isNotEmpty() }
                }
                cfg.optString("mode").trim().lowercase().takeIf { it in VALID_MODES }
                    ?.let { configuredMode = it }
            }
        }

        // Precedence: an explicit configured binary, then the bundle
        // the installer put in app-private storage, then whatever the
        // usual places hold. The installed bundle also brings its
        // libraries with it.
        val installed = ConcatInstaller.binaryFile(homeDir)
            .takeIf { it.isFile && it.canExecute() }
        val binary = if (configuredBinary != null) {
            File(configuredBinary).takeIf { it.isFile && it.canExecute() }
        } else {
            installed ?: candidates(homeDir, workspaceDir)
                .firstOrNull { it.isFile && it.canExecute() }
        } ?: return null
        val libDir = if (installed != null && binary.absolutePath == installed.absolutePath) {
            ConcatInstaller.libDir(homeDir).takeIf { it.isDirectory }
        } else {
            null
        }

        val roots = (configuredRoots ?: defaultRoots(homeDir, workspaceDir))
            .map { it.trim() }
            .filter { it.isNotEmpty() && File(it).isDirectory }
            .distinct()
            .ifEmpty { listOf(homeDir.absolutePath) }
        return ConcatConfig(
            binary = binary,
            roots = roots,
            mode = configuredMode,
            libDir = libDir,
        )
    }

    private fun candidates(homeDir: File, workspaceDir: File): List<File> {
        val out = mutableListOf<File>()
        System.getenv("PATH")
            ?.split(File.pathSeparatorChar)
            ?.filter { it.isNotBlank() }
            ?.forEach { dir ->
                out.add(File(dir, "concat"))
                out.add(File(dir, "concat-mcp"))
            }
        out.add(File("/data/data/com.termux/files/usr/bin/concat"))
        out.add(File("/data/data/com.termux/files/usr/bin/concat-mcp"))
        out.add(File(homeDir, ".local/bin/concat"))
        out.add(File(homeDir, ".local/bin/concat-mcp"))
        out.add(File(homeDir, "concat"))
        out.add(File(homeDir, "concat-mcp"))
        out.add(File(workspaceDir, ".concat/concat"))
        out.add(File(workspaceDir, ".concat/concat-mcp"))
        out.add(File("/usr/local/bin/concat"))
        out.add(File("/usr/local/bin/concat-mcp"))
        out.add(File("/usr/bin/concat"))
        out.add(File("/usr/bin/concat-mcp"))
        return out
    }

    private fun defaultRoots(homeDir: File, workspaceDir: File): List<String> =
        listOf("/storage/emulated/0", homeDir.absolutePath, workspaceDir.absolutePath)
            .filter { File(it).isDirectory }
            .distinct()
}

/**
 * Process-wide holder for the [ConcatMcpServer] bridge and the config it
 * was last pointed at, mirroring `PhoneControlCoordinator`: the Kotlin
 * runtime starts [server] on demand (when a binary is located) and every
 * registration site - `mcp_config.json`, the ACP `session/new` server
 * list, the Dart tool loop - reads the live endpoint from here.
 */
object ConcatMcpCoordinator {
    data class McpEndpoint(
        val port: Int,
        val authToken: String,
        val url: String,
    )

    val server = ConcatMcpServer()

    @Volatile
    var lastConfig: ConcatConfig? = null
        private set

    @Volatile
    private var lastEndpoint: McpEndpoint? = null

    /**
     * Points the bridge at [config] and makes sure it is listening.
     * Returns the endpoint, or `null` when the socket could not start
     * (callers then fall back to the stdio registration).
     */
    @Synchronized
    fun ensureStarted(config: ConcatConfig): McpEndpoint? {
        lastConfig = config
        server.configure(config.binary, config.roots, config.mcpArgs, config.libDir)
        val port = runCatching { server.start() }.getOrNull() ?: return null
        val token = server.authToken ?: return null
        val endpoint = McpEndpoint(
            port = port,
            authToken = token,
            url = "http://127.0.0.1:$port/mcp",
        )
        lastEndpoint = endpoint
        return endpoint
    }

    fun currentEndpoint(): McpEndpoint? =
        if (server.isRunning()) lastEndpoint else null

    fun stop() {
        server.stop()
        lastEndpoint = null
    }

    /** Everything the Dart side needs to probe and call the bridge. */
    fun describe(): Map<String, Any?> {
        val cfg = lastConfig
        val installedVersion = cfg?.libDir?.parentFile?.let { bundleRoot ->
            File(bundleRoot, "VERSION")
                .takeIf { it.isFile }
                ?.readText()?.trim()?.takeIf { it.isNotEmpty() }
        } ?: ""
        return mapOf(
            "running" to server.isRunning(),
            "url" to (currentEndpoint()?.url ?: ""),
            "authToken" to (currentEndpoint()?.authToken ?: ""),
            "binary" to (cfg?.binary?.absolutePath ?: ""),
            "roots" to (cfg?.roots ?: emptyList<String>()),
            "mode" to (cfg?.mode ?: ""),
            "libDir" to (cfg?.libDir?.absolutePath ?: ""),
            "installedVersion" to installedVersion,
        )
    }
}
