# Narrow keeps for R8 release builds (isMinifyEnabled=true).
# Previously this kept every app class, which disabled shrinking
# entirely. Only framework-instantiated entry points (manifest
# components) and the manually registered Flutter plugins below are
# kept; everything else is reachable from MainActivity and kept by
# usage. Flutter engine classes are kept by its consumer rules.
-keep class io.github.dwicao.antigravity_go.MainActivity { *; }
-keep class io.github.dwicao.antigravity_go.runtime.RuntimePlugin { *; }
-keep class io.github.dwicao.antigravity_go.runtime.AutomationPlugin { *; }
-keep class io.github.dwicao.antigravity_go.phone.PhonePlugin { *; }
-keep class io.github.dwicao.antigravity_go.voice.VoicePlugin { *; }
-keep class io.github.dwicao.antigravity_go.update.UpdatePlugin { *; }
-keep class io.github.dwicao.antigravity_go.theme.DynamicColorPlugin { *; }
-keep class io.github.dwicao.antigravity_go.performance.PerformancePlugin { *; }
-keep class io.github.dwicao.antigravity_go.permissions.PermissionsPlugin { *; }
-keep class io.github.dwicao.antigravity_go.runtime.AgyService { *; }
-keep class io.github.dwicao.antigravity_go.voice.VoiceForegroundService { *; }
-keep class io.github.dwicao.antigravity_go.phone.AgyAccessibilityService { *; }
-keep class io.github.dwicao.antigravity_go.tile.NewChatTileService { *; }
-keep class io.github.dwicao.antigravity_go.runtime.AutomationAlarmReceiver { *; }
-keep class io.github.dwicao.antigravity_go.runtime.TorchReceiver { *; }
-keep class io.github.dwicao.antigravity_go.runtime.ApprovalNotificationReceiver { *; }
