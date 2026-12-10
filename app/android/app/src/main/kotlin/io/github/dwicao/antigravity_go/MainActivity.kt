package io.github.dwicao.antigravity_go

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.github.dwicao.antigravity_go.performance.PerformancePlugin
import io.github.dwicao.antigravity_go.performance.RefreshRateCoordinator
import io.github.dwicao.antigravity_go.permissions.PermissionsPlugin
import io.github.dwicao.antigravity_go.phone.PhonePlugin
import io.github.dwicao.antigravity_go.runtime.AutomationPlugin
import io.github.dwicao.antigravity_go.runtime.CrashRecorder
import io.github.dwicao.antigravity_go.runtime.RuntimePlugin
import io.github.dwicao.antigravity_go.runtime.BoundedExecutors
import io.github.dwicao.antigravity_go.theme.DynamicColorPlugin
import io.github.dwicao.antigravity_go.update.UpdatePlugin
import io.github.dwicao.antigravity_go.voice.VoicePlugin
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val permissionsPlugin = PermissionsPlugin()
    private var systemChannel: MethodChannel? = null
    private var pendingRouteAction: String? = null
    private var pendingSharePayload: Map<String, Any?>? = null
    private var inForeground = false
    private var votedView: SurfaceView? = null

    // Share-intent file copies (up to 8 x 20 MB) must never run on the
    // main thread: onCreate/onNewIntent previously blocked first frame.
    private val shareCopyExecutor = Executors.newSingleThreadExecutor(
        BoundedExecutors.namedDaemonFactory("agy-share"),
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        CrashRecorder.install(applicationContext)
        captureRouteAction(intent)
        captureShareIntent(intent)
        RefreshRateCoordinator.onModeChanged = {
            runOnUiThread { applyRefreshRate() }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val action = intent.getStringExtra(EXTRA_ROUTE_ACTION)
        if (!action.isNullOrBlank()) {
            pendingRouteAction = action
            systemChannel?.invokeMethod("onShortcutAction", action)
        }
        val parsed = parseShareIntent(intent) ?: return
        shareCopyExecutor.submit {
            val shared = copySharePayload(parsed)
            runOnUiThread {
                if (shared != null) {
                    pendingSharePayload = shared
                    systemChannel?.invokeMethod("onSharedContent", shared)
                }
            }
        }
    }

    override fun onDestroy() {
        RefreshRateCoordinator.onModeChanged = null
        shareCopyExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun captureRouteAction(intent: Intent?) {
        val action = intent?.getStringExtra(EXTRA_ROUTE_ACTION)
        if (!action.isNullOrBlank()) {
            pendingRouteAction = action
        }
    }

    private fun captureShareIntent(intent: Intent?) {
        val parsed = parseShareIntent(intent) ?: return
        shareCopyExecutor.submit {
            val shared = copySharePayload(parsed)
            if (shared != null) {
                runOnUiThread { pendingSharePayload = shared }
            }
        }
    }

    private data class ParsedShare(
        val subject: String,
        val text: String,
        val uris: List<Uri>,
    )

    /** Cheap intent parse only — safe on the main thread. */
    @Suppress("DEPRECATION")
    private fun parseShareIntent(intent: Intent?): ParsedShare? {
        if (intent == null) return null
        val act = intent.action ?: return null
        if (act != Intent.ACTION_SEND && act != Intent.ACTION_SEND_MULTIPLE) {
            return null
        }
        val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)?.trim().orEmpty()
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim().orEmpty()
        val uris = mutableListOf<Uri>()
        if (act == Intent.ACTION_SEND) {
            val single = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            if (single != null) uris.add(single)
        } else {
            val multi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }
            if (multi != null) uris.addAll(multi)
        }
        if (subject.isEmpty() && text.isEmpty() && uris.isEmpty()) return null
        return ParsedShare(subject, text, uris)
    }

    /** Expensive stream copies — IO executor only, never main. */
    private fun copySharePayload(parsed: ParsedShare): Map<String, Any?>? {
        val copiedPaths = mutableListOf<String>()
        if (parsed.uris.isNotEmpty()) {
            val inboxDir = File(cacheDir, "shared_inbox").apply { mkdirs() }
            for ((idx, uri) in parsed.uris.take(8).withIndex()) {
                copySharedUriToCache(uri, inboxDir, idx)?.let { copiedPaths.add(it) }
            }
        }
        if (parsed.subject.isEmpty() && parsed.text.isEmpty() && copiedPaths.isEmpty()) {
            return null
        }
        return mapOf(
            "subject" to parsed.subject,
            "text" to parsed.text,
            "files" to copiedPaths,
        )
    }

    private fun copySharedUriToCache(uri: Uri, dir: File, index: Int): String? {
        return runCatching {
            val rawName = resolveDisplayName(uri) ?: "shared_${System.currentTimeMillis()}_$index"
            val safeName = SAFE_NAME_REGEX.replace(rawName, "_")
            val dest = File(dir, "${System.currentTimeMillis()}_$safeName")
            contentResolver.openInputStream(uri)?.use { input ->
                dest.outputStream().use { output ->
                    val buf = ByteArray(8192)
                    var total = 0L
                    var read: Int
                    while (input.read(buf).also { read = it } >= 0) {
                        total += read
                        if (total > 20L * 1024L * 1024L) break
                        output.write(buf, 0, read)
                    }
                }
            } ?: return null
            dest.absolutePath
        }.getOrNull()
    }

    private fun resolveDisplayName(uri: Uri): String? {
        runCatching {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) return c.getString(idx)
                }
            }
        }
        return uri.lastPathSegment
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(RuntimePlugin())
        flutterEngine.plugins.add(AutomationPlugin())
        flutterEngine.plugins.add(PhonePlugin())
        flutterEngine.plugins.add(VoicePlugin())
        flutterEngine.plugins.add(UpdatePlugin())
        flutterEngine.plugins.add(DynamicColorPlugin())
        flutterEngine.plugins.add(PerformancePlugin())
        flutterEngine.plugins.add(permissionsPlugin)

        systemChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "agy/system").also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumePendingAction" -> {
                        val next = pendingRouteAction
                        pendingRouteAction = null
                        result.success(next)
                    }
                    "consumePendingShare" -> {
                        val next = pendingSharePayload
                        pendingSharePayload = null
                        result.success(next)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        inForeground = true
        applyRefreshRate()
        permissionsPlugin.notifyStatusChanged()
    }

    override fun onPause() {
        inForeground = false
        applyRefreshRate()
        super.onPause()
    }

    /**
     * Votes on preferred display refresh rate (`auto` / `max` / `system`) cleanly on Android
     * so 120Hz+ screens stay fluid while active without forcing peak refresh while paused.
     */
    private fun applyRefreshRate() {
        val mode = RefreshRateCoordinator.mode
        val want = if (mode == "max" || (mode == "auto" && inForeground)) {
            @Suppress("DEPRECATION")
            val display = windowManager.defaultDisplay
            val now = display.mode
            display.supportedModes
                .filter { it.physicalWidth == now.physicalWidth && it.physicalHeight == now.physicalHeight }
                .maxByOrNull { it.refreshRate }
        } else {
            null
        }
        val targetId = want?.modeId ?: 0
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            window.attributes.preferredDisplayModeId != targetId
        ) {
            window.attributes = window.attributes.apply { preferredDisplayModeId = targetId }
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val view = flutterSurfaceView(findViewById<View>(FLUTTER_VIEW_ID)) ?: return
        if (view !== votedView) {
            votedView = view
            view.holder.addCallback(object : SurfaceHolder.Callback {
                override fun surfaceCreated(holder: SurfaceHolder) = applyRefreshRate()
                override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
                override fun surfaceDestroyed(holder: SurfaceHolder) {}
            })
        }
        val surface = view.holder.surface
        if (surface.isValid) {
            surface.setFrameRate(
                want?.refreshRate ?: 0f,
                Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
            )
        }
    }

    private fun flutterSurfaceView(view: View?): SurfaceView? {
        if (view is SurfaceView) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                flutterSurfaceView(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }

    companion object {
        const val ACTION_SHORTCUT = "io.github.dwicao.antigravity_go.SHORTCUT"
        const val EXTRA_ROUTE_ACTION = "agy_action"
        private val SAFE_NAME_REGEX = Regex("""[^a-zA-Z0-9._-]""")
    }
}
