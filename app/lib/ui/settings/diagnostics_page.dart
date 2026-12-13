import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../runtime/runtime_bridge.dart';
import '../../state/hosts_state.dart';
import '../../state/performance_state.dart';
import '../../state/permissions_state.dart';
import '../../state/phone_state.dart';
import '../../state/runtime_state.dart';
import '../../state/session_export_helper.dart';
import '../../state/sessions_state.dart';
import '../../state/settings_state.dart';
import '../../state/update_state.dart';
import '../chat/secret_mask.dart';

/// Redacted diagnostics report generator & exporter adopted from DSH Go.
class DiagnosticsPage extends ConsumerStatefulWidget {
  const DiagnosticsPage({super.key});

  @override
  ConsumerState<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends ConsumerState<DiagnosticsPage> {
  String _report = '';
  bool _building = true;
  bool _hasCrashLog = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(_buildReport);
  }

  Future<void> _buildReport() async {
    setState(() => _building = true);
    Map<String, Object?> diag = const {};
    try {
      diag = await RuntimeBridge.instance.diagnoseRuntime();
    } catch (_) {}
    await ref.read(performanceProvider.notifier).refreshSnapshot();
    if (!mounted) return;

    final perf = ref.read(performanceProvider);
    final snap = perf.snapshot;
    final runtime = ref.read(runtimeProvider);
    final perms = ref.read(permissionsProvider);
    final hosts = ref.read(hostsProvider);
    final phone = ref.read(phoneProvider);
    final settings = ref.read(settingsProvider);
    final sessions = ref.read(sessionsProvider);
    final update = ref.read(appUpdateProvider);

    final buf = StringBuffer()
      ..writeln('# Antigravity Go 诊断报告')
      ..writeln('- **生成时间：** ${DateTime.now().toIso8601String()}')
      ..writeln('- **App 版本：** v${update.currentVersion}')
      ..writeln('- **设备：** ${snap.manufacturer} ${snap.model}（SDK ${snap.sdkInt}）')
      ..writeln('- **硬件档位：** ${snap.tier}（${snap.ramMb} MB 内存，${snap.cpuCores} 核，最高 ${snap.maxRefreshHz.round()} Hz）')
      ..writeln('- **温度状态：** status=${snap.thermalStatus}，lightweight=${snap.thermalLightweight}')
      ..writeln('- **电池不受限：** ${snap.ignoringBatteryOptimizations}')
      ..writeln()
      ..writeln('## Runtime')
      ..writeln('- **阶段：** ${runtime.status.phase.name}')
      ..writeln('- **CLI 版本：** ${runtime.status.agyVersion ?? "未知"}')
      ..writeln('- **当前主机：** ${hosts.activeSshHost?.name ?? "本机"}')
      ..writeln('- **模型：** ${settings.selectedModelId}（${settings.reasoningEffort}）')
      ..writeln('- **会话数：** ${sessions.sessions.length}')
      ..writeln()
      ..writeln('## 权限与手机操控')
      ..writeln('- **所有文件访问：** ${perms.allFilesAccess}')
      ..writeln('- **通知权限：** ${perms.notifications}')
      ..writeln('- **无障碍服务：** ${perms.accessibility}')
      ..writeln('- **手机 MCP 端口：** ${phone.status.mcpPort ?? "未启动"}（Shizuku：${phone.status.shizukuAvailable}）');

    if (diag.isNotEmpty) {
      buf.writeln('\n## 运行时诊断');
      for (final e in diag.entries) {
        buf.writeln('- `${e.key}`：${AgySecretMask.mask(e.value.toString())}');
      }
    }
    if (runtime.logs.isNotEmpty) {
      buf.writeln('\n## 最近的运行时日志（已脱敏）');
      buf.writeln('```text');
      for (final line in runtime.logs.reversed.take(40).toList().reversed) {
        buf.writeln(AgySecretMask.mask(line));
      }
      buf.writeln('```');
    }

    final crashLog = await SessionExportHelper.getRecentCrashLog();
    if (crashLog.trim().isNotEmpty) {
      buf.writeln();
      buf.writeln('## 最近的原生崩溃日志（已脱敏）');
      buf.writeln('```');
      buf.writeln(AgySecretMask.mask(crashLog.trim()));
      buf.writeln('```');
    }

    if (!mounted) return;
    setState(() {
      _report = buf.toString();
      _hasCrashLog = crashLog.trim().isNotEmpty;
      _building = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('诊断包'),
        actions: [
          IconButton(
            tooltip: '刷新诊断',
            onPressed: _building ? null : _buildReport,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _building
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: _report));
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('脱敏诊断已复制'),
                              ),
                            );
                          },
                          icon: const Icon(Icons.copy_all_outlined, size: 18),
                          label: const Text('复制'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => SessionExportHelper.shareText(
                            'Antigravity Go 诊断',
                            _report,
                          ),
                          icon: const Icon(Icons.share_outlined, size: 18),
                          label: const Text('分享'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () async {
                            final saved =
                                await SessionExportHelper.saveTextToDownloads(
                              filename:
                                  'antigravity-diag-${DateTime.now().millisecondsSinceEpoch}.md',
                              content: _report,
                            );
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  saved != null
                                      ? '已保存到 $saved'
                                      : '本机不支持保存',
                                ),
                              ),
                            );
                          },
                          icon: const Icon(Icons.download_rounded, size: 18),
                          label: const Text('保存 .md'),
                        ),
                      ),
                      if (_hasCrashLog) ...[
                        const SizedBox(width: 8),
                        IconButton(
                          tooltip: '清除已保存的崩溃日志',
                          onPressed: () async {
                            await SessionExportHelper.clearCrashLog();
                            await _buildReport();
                          },
                          icon: const Icon(Icons.delete_sweep_outlined),
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: SelectableText(
                      _report,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
