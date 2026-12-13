import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../runtime/runtime_bridge.dart';
import '../../runtime/runtime_models.dart';
import '../../state/muse_backend_state.dart';
import '../../state/runtime_state.dart';
import '../../theme/app_theme.dart';

class RuntimeSetupPage extends ConsumerStatefulWidget {
  const RuntimeSetupPage({super.key});

  @override
  ConsumerState<RuntimeSetupPage> createState() => _RuntimeSetupPageState();
}

class _RuntimeSetupPageState extends ConsumerState<RuntimeSetupPage> {
  Map<String, Object?>? _diag;
  bool _probing = false;

  Future<void> _runDiagnostics() async {
    setState(() => _probing = true);
    final res = await RuntimeBridge.instance.diagnoseRuntime();
    if (!mounted) return;
    setState(() {
      _diag = res;
      _probing = false;
    });
  }

  String _formatDiagnosticReport(RuntimeStatus status, List<String> logs) {
    final buf = StringBuffer()
      ..writeln('Phase: ${status.phase.name}')
      ..writeln('Message: ${status.statusMessage}')
      ..writeln('agyVersion: ${status.agyVersion ?? "unknown"}')
      ..writeln('Binary: ${status.binaryPath ?? "none"}')
      ..writeln('Workspace: ${status.workspaceRoot ?? "none"}');
    if (status.errorMessage != null) {
      buf.writeln('Error: ${status.errorMessage}');
    }
    if (_diag != null && _diag!.isNotEmpty) {
      buf.writeln('\n--- Diagnostics ---');
      _diag!.forEach((k, v) => buf.writeln('$k: $v'));
    }
    if (logs.isNotEmpty) {
      buf.writeln('\n--- 运行时日志 ---');
      for (final l in logs) {
        buf.writeln(l);
      }
    }
    return buf.toString();
  }

  Future<void> _copyLogs(RuntimeStatus status, List<String> logs) async {
    final report = _formatDiagnosticReport(status, logs);
    await Clipboard.setData(ClipboardData(text: report));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('运行时日志已复制')));
  }

  Future<void> _saveLogs(RuntimeStatus status, List<String> logs) async {
    final report = _formatDiagnosticReport(status, logs);
    final ts = DateTime.now().millisecondsSinceEpoch;
    try {
      final downloads = Directory('/sdcard/Download');
      if (downloads.existsSync()) {
        final out = File('${downloads.path}/antigravity-go-logs-$ts.txt');
        await out.writeAsString(report);
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('日志已保存到 ${out.path}')),
          );
        return;
      }
    } catch (_) {}
    await SharePlus.instance.share(
      ShareParams(text: report, subject: 'Antigravity Go 运行时日志'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final runtime = ref.watch(runtimeProvider);
    final status = runtime.status;
    final theme = Theme.of(context);
    final semantic = AgySemanticColors.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('本机 Antigravity 运行时'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: () => ref.read(runtimeProvider.notifier).refresh(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        status.phase == RuntimePhase.running
                            ? Icons.check_circle
                            : status.phase == RuntimePhase.error
                                ? Icons.error_outline
                                : Icons.memory,
                        color: status.phase == RuntimePhase.running
                            ? Colors.green
                            : theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '状态：${status.phase.name.toUpperCase()}',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (status.agyVersion != null)
                        Chip(label: Text('agy ${status.agyVersion}')),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(status.statusMessage),
                  if (status.phase == RuntimePhase.installing) ...[
                    const SizedBox(height: 10),
                    LinearProgressIndicator(value: status.installProgress),
                  ],
                  if (status.errorMessage != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      status.errorMessage!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ],
                  if (status.binaryPath != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      '可执行文件：${status.binaryPath}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  if (status.workspaceRoot != null) ...[
                    Text(
                      '工作区：${status.workspaceRoot}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: runtime.busy
                            ? null
                            : () => ref
                                .read(runtimeProvider.notifier)
                                .installAndStart(),
                        icon: const Icon(Icons.download),
                        label: Text(
                          status.isReady ? '重新安装 / 启动' : '安装并启动',
                        ),
                      ),
                      if (status.phase == RuntimePhase.running)
                        OutlinedButton.icon(
                          onPressed: runtime.busy
                              ? null
                              : () => ref.read(runtimeProvider.notifier).stop(),
                          icon: const Icon(Icons.stop),
                          label: const Text('停止服务'),
                        )
                      else if (status.isReady)
                        OutlinedButton.icon(
                          onPressed: runtime.busy
                              ? null
                              : () =>
                                  ref.read(runtimeProvider.notifier).start(),
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('启动服务'),
                        ),
                      TextButton.icon(
                        onPressed: runtime.busy
                            ? null
                            : () => ref.read(runtimeProvider.notifier).reset(),
                        icon: const Icon(Icons.restart_alt),
                        label: const Text('重置运行时'),
                      ),
                    ],
                  ),
                  const Divider(height: 24),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('安全模式'),
                    subtitle: const Text(
                      '启动 agy 时不加载插件、MCP 服务器与手机操控',
                    ),
                    value: status.safeMode,
                    onChanged: (v) =>
                        ref.read(runtimeProvider.notifier).setSafeMode(v),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _probing ? null : _runDiagnostics,
                    icon: const Icon(Icons.health_and_safety_outlined, size: 18),
                    label: Text(
                      _probing
                          ? '正在检查 bash、busybox 与 /sdcard…'
                          : '运行 Shell 与存储自检',
                    ),
                  ),
                  if (_diag != null && _diag!.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: semantic.codeWellBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: semantic.codeWellBorder),
                      ),
                      child: SelectableText(
                        'agy 就绪：${_diag!['agyExists']}\n'
                        'bash 就绪：${_diag!['bashExecutable']} | 健康：${_diag!['bashHealthy']}（${_diag!['bashPath']}）\n'
                        '内置 busybox：${_diag!['busyboxExecutable']} | 健康：${_diag!['busyboxHealthy']}\n'
                        '所有文件访问：${_diag!['allFilesAccess']}\n'
                        '电池豁免：${_diag!['batteryOptimizationExempt']}\n'
                        '安全状态：${_diag!['safeState']} | 网络已阻断：${_diag!['networkBlocked']}\n'
                        'TMPDIR：${_diag!['tmpDir']}\n'
                        '${_diag!['lastFailure'] != null ? '最近失败：${_diag!['lastFailure']}\n' : ''}'
                        '工具：\n${_diag!['shellProbe']}\n\n'
                        '/sdcard/Download：\n${_diag!['downloadProbe']}',
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11.5,
                          color: semantic.codeWellFg,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Text(
                  '运行时日志',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => _copyLogs(status, runtime.logs),
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('复制日志'),
              ),
              TextButton.icon(
                onPressed: () => _saveLogs(status, runtime.logs),
                icon: const Icon(Icons.save_alt_rounded, size: 16),
                label: const Text('保存日志'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: semantic.codeWellBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: semantic.codeWellBorder),
            ),
            child: SelectableText(
              runtime.logs.isEmpty
                  ? '还没有运行时日志。'
                  : runtime.logs.join('\n'),
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 11.5,
                color: semantic.codeWellFg,
              ),
            ),
          ),
          const SizedBox(height: 14),
          _MuseRuntimeCard(),
        ],
      ),
    );
  }
}

/// Muse Code CLI (`muse`) on-device binary status + installer. Independent
/// from the `agy` runtime above: Meta ships its own static binary.
class _MuseRuntimeCard extends ConsumerWidget {
  const _MuseRuntimeCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final install = ref.watch(museInstallProvider);
    final theme = Theme.of(context);
    final installing = install.phase == 'installing';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  install.installed
                      ? Icons.check_circle
                      : install.phase == 'error'
                          ? Icons.error_outline
                          : Icons.auto_awesome_outlined,
                  color: install.installed
                      ? Colors.green
                      : theme.colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Muse Code CLI ${install.museVersion != null ? '（${install.museVersion}）' : ''}',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (install.installed)
                  Chip(label: Text('muse ${install.museVersion ?? '就绪'}')),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              install.installed
                  ? '本机静态 `muse` 已校验并可执行。到 设置 → Muse Code 订阅 登录即可。'
                  : '从 Meta 下载官方静态 `muse`（约 400MB，已校验 SHA-256），订阅回合即可完全在本机运行，无需终端。',
            ),
            if (installing) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: install.progress),
              const SizedBox(height: 4),
              Text(
                '${install.message}（${(install.progress * 100).toInt()}%）',
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (install.errorMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                install.errorMessage!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            if (install.binaryPath != null && install.installed) ...[
              const SizedBox(height: 8),
              Text(
                '可执行文件：${install.binaryPath}',
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: (installing || install.busy)
                      ? null
                      : () =>
                          ref.read(museInstallProvider.notifier).install(),
                  icon: const Icon(Icons.download),
                  label: Text(
                    install.installed ? '重新安装 muse' : '安装 muse',
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: (installing || install.busy)
                      ? null
                      : () =>
                          ref.read(museInstallProvider.notifier).refresh(),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('检查状态'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
