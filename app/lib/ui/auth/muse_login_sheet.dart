import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:agy_client/agy_client.dart';

import '../../auth/muse_auth_service.dart';
import '../../remote/muse_runner.dart';
import '../../runtime/runtime_bridge.dart';
import '../../state/muse_auth_state.dart';
import '../../state/muse_backend_state.dart';
import '../../state/runtime_state.dart';
import '../terminal/terminal_page.dart';

/// Sign-in sheet for the Muse Code subscription backend.
///
/// Primary flow: `muse login` browser/device approval (flat-rate Everyday
/// Plan or higher). Fallback: `META_API_KEY` / `muse auth set` key for
/// pay-as-you-go without the browser flow.
class MuseLoginSheet extends ConsumerStatefulWidget {
  const MuseLoginSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => const MuseLoginSheet(),
    );
  }

  @override
  ConsumerState<MuseLoginSheet> createState() => _MuseLoginSheetState();
}

class _MuseLoginSheetState extends ConsumerState<MuseLoginSheet> {
  final _apiKeyController = TextEditingController();
  bool _submitting = false;
  bool _showLogs = false;
  Map<String, dynamic>? _preflight;
  bool _preflightBusy = false;
  Map<String, dynamic>? _netDiag;
  bool _netDiagBusy = false;
  String? _echoResult;
  bool _echoBusy = false;

  @override
  void dispose() {
    _apiKeyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(museAuthProvider);
    final museInstall = ref.watch(museInstallProvider);
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: Icon(
                    Icons.auto_awesome_outlined,
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Muse Code 订阅',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        auth.isAuthenticated
                            ? '${auth.displayName ?? auth.email ?? "已登录"} · ${auth.planTier.label}'
                            : '用 Meta 账号登录，按订阅用量使用',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (auth.isAuthenticated) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.verified_user, color: Colors.green),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              auth.email ?? auth.displayName ?? 'Authenticated',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Chip(label: Text(auth.planTier.label)),
                        ],
                      ),
                      if (auth.cliVersion != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          'muse CLI ${auth.cliVersion}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          OutlinedButton.icon(
                            onPressed: _submitting
                                ? null
                                : () => ref
                                    .read(museAuthProvider.notifier)
                                    .refresh(verifyWithCli: true),
                            icon: const Icon(Icons.refresh, size: 18),
                            label: const Text('验证'),
                          ),
                          const SizedBox(width: 10),
                          FilledButton.tonalIcon(
                            onPressed: _submitting
                                ? null
                                : () async {
                                    await ref
                                        .read(museAuthProvider.notifier)
                                        .signOut();
                                  },
                            icon: const Icon(Icons.logout, size: 18),
                            label: const Text('退出登录'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            _MuseBinaryCard(
              install: museInstall,
              onInstall: () =>
                  ref.read(museInstallProvider.notifier).install(),
              onRefresh: () =>
                  ref.read(museInstallProvider.notifier).refresh(),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _submitting
                  ? null
                  : () async {
                      setState(() => _submitting = true);
                      try {
                        await ref
                            .read(museAuthProvider.notifier)
                            .startMuseLogin();
                      } finally {
                        if (mounted) setState(() => _submitting = false);
                      }
                    },
              icon: const Icon(Icons.login),
              label: const Text('用 Meta 账号登录'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const TerminalPage(initialCommand: 'muse login'),
                  ),
                );
              },
              icon: const Icon(Icons.terminal, size: 18),
              label: const Text('打开终端执行 `muse login`（交互式）'),
            ),
            const SizedBox(height: 4),
            Text(
              'Meta 要求打开浏览器时，后台登录可能失败（没有 TTY 时退出码 1）。在终端里运行是完全交互的 —— 在那里完成授权，再回来点「验证」。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _preflightBusy
                      ? null
                      : () async {
                          setState(() {
                            _preflightBusy = true;
                            _preflight = null;
                          });
                          try {
                            final res = await ref
                                .read(museAuthProvider.notifier)
                                .runPreflight();
                            if (mounted) {
                              setState(() => _preflight = res);
                            }
                          } finally {
                            if (mounted) {
                              setState(() => _preflightBusy = false);
                            }
                          }
                        },
                  icon: const Icon(Icons.health_and_safety_outlined, size: 18),
                  label: Text(
                      _preflightBusy ? 'Checking…' : '运行预检'),
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: () =>
                      setState(() => _showLogs = !_showLogs),
                  icon: Icon(
                    _showLogs ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                  label: const Text('登录日志'),
                ),
              ],
            ),
            if (_preflight != null) ...[
              const SizedBox(height: 8),
              _PreflightCard(report: _preflight!),
            ],
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _netDiagBusy
                  ? null
                  : () async {
                      setState(() {
                        _netDiagBusy = true;
                        _netDiag = null;
                      });
                      try {
                        final res = await ref
                            .read(museAuthProvider.notifier)
                            .runNetworkDiag();
                        if (mounted) {
                          setState(() => _netDiag = res);
                        }
                      } finally {
                        if (mounted) {
                          setState(() => _netDiagBusy = false);
                        }
                      }
                    },
              icon: const Icon(Icons.network_check_outlined, size: 18),
              label: Text(
                _netDiagBusy
                    ? '正在探测 DNS → TCP → TLS → Meta…'
                    : '运行网络诊断（DNS → TLS → Meta）',
              ),
            ),
            if (_netDiag != null) ...[
              const SizedBox(height: 8),
              _NetworkDiagCard(report: _netDiag!),
            ],
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _echoBusy
                  ? null
                  : () async {
                      setState(() {
                        _echoBusy = true;
                        _echoResult = null;
                      });
                      try {
                        final turnId =
                            'echo-${DateTime.now().millisecondsSinceEpoch}';
                        var sawText = false;
                        await for (final evt
                            in MuseRunner.instance.runPrompt(
                          MusePromptRequest(
                            prompt: 'ping',
                            workspacePath: '',
                            provider: 'echo',
                          ),
                          turnId,
                        )) {
                          if (evt is AgyTextDeltaEvent &&
                              evt.delta.trim().isNotEmpty) {
                            sawText = true;
                          }
                          if (evt is AgyTurnResultEvent) {
                            if (mounted) {
                              setState(() {
                                _echoResult =
                                    'Echo 正常 —— 智能体链路在这台手机上可离线运行。回复：${(evt.response.trim().isNotEmpty ? evt.response.trim() : '(streamed)').substring(0, (evt.response.trim().isNotEmpty ? evt.response.trim() : '(streamed)').length.clamp(0, 120))}';
                              });
                            }
                            break;
                          }
                          if (evt is AgyErrorEvent) {
                            if (mounted) {
                              setState(() {
                                _echoResult =
                                    'Echo 失败：${evt.message}';
                              });
                            }
                            break;
                          }
                        }
                        if (mounted && _echoResult == null) {
                          setState(() {
                            _echoResult = sawText
                                ? 'Echo 有输出但没有回合结果 —— 请看运行时日志。'
                                : 'Echo 没有任何输出 —— 请看运行时日志（[muse-auth]、[muse-turn]）。';
                          });
                        }
                      } catch (e) {
                        if (mounted) {
                          setState(() {
                            _echoResult = 'Echo 错误：$e';
                          });
                        }
                      } finally {
                        if (mounted) {
                          setState(() => _echoBusy = false);
                        }
                        await MuseRunner.instance.cancelActive();
                      }
                    },
              icon: const Icon(Icons.bug_report_outlined, size: 18),
              label: Text(
                _echoBusy ? '正在运行 echo 自检…' : '运行 echo 自检（无需登录）',
              ),
            ),
            if (_echoResult != null) ...[
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    _echoResult!,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async {
                final pre = await ref
                    .read(museAuthProvider.notifier)
                    .runPreflight();
                final net = await ref
                    .read(museAuthProvider.notifier)
                    .runNetworkDiag();
                final ca = await ref
                    .read(museAuthProvider.notifier)
                    .caBundleStatus();
                final fs = await RuntimeBridge.instance.museFsSnapshot();
                if (!context.mounted) return;
                final buf = StringBuffer()
                  ..writeln('=== muse preflight ===');
                pre.forEach((k, v) => buf.writeln('$k: $v'));
                buf.writeln('=== network diag ===');
                net.forEach((k, v) => buf.writeln('$k: $v'));
                buf
                  ..writeln('=== CA bundle ===')
                  ..writeln('$ca')
                  ..writeln('=== FS snapshot (app workspace) ===')
                  ..writeln('$fs');
                final text = buf.toString();
                Clipboard.setData(ClipboardData(text: text));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      '完整诊断已复制——粘贴给开发者即可',
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.content_copy_outlined, size: 18),
              label: const Text('复制完整诊断给开发者'),
            ),
            if (_showLogs) ...[
              const SizedBox(height: 8),
              _MuseAuthLogView(),
            ],
            const SizedBox(height: 8),
            Text(
              '为你的 Muse Code 订阅打开 Meta 浏览器/设备授权 '
              '（Everyday Plan 或更高）。用量计入订阅，'
              '不按 token 计费。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (auth.pendingBrowserUrl != null) ...[
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '在浏览器里完成登录，然后回到这里：',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () => MuseAuthService()
                                .openBrowserUrl(auth.pendingBrowserUrl!),
                            icon: const Icon(Icons.open_in_browser, size: 18),
                            label: const Text('打开 Meta 登录'),
                          ),
                          TextButton.icon(
                            onPressed: () {
                              Clipboard.setData(
                                ClipboardData(text: auth.pendingBrowserUrl!),
                              );
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('登录链接已复制')),
                              );
                            },
                            icon: const Icon(Icons.copy, size: 18),
                            label: const Text('复制链接'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (auth.awaitingApproval && auth.pendingBrowserUrl == null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '等待 `muse login`… 请在浏览器或终端中确认。',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ],
            if (auth.errorMessage != null) ...[
              const SizedBox(height: 10),
              Card(
                color: theme.colorScheme.errorContainer.withOpacity(0.35),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.error_outline,
                            size: 18,
                            color: theme.colorScheme.error,
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              '登录失败（完整输出）',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                          IconButton(
                            tooltip: '复制错误',
                            icon: const Icon(Icons.copy, size: 18),
                            onPressed: () {
                              Clipboard.setData(
                                ClipboardData(text: auth.errorMessage!),
                              );
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('错误已复制'),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      SelectableText(
                        auth.errorMessage!,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            const Divider(),
            const SizedBox(height: 8),
            Text(
              '按量付费 API Key（可选）',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '用 META_API_KEY（`muse auth set`）可以跳过浏览器流程。'
              'API Key 始终优先于浏览器会话。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _apiKeyController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'META_API_KEY',
                hintText: '粘贴 Meta API Key',
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: _submitting
                  ? null
                  : () async {
                      final nav = Navigator.of(context);
                      await ref
                          .read(museAuthProvider.notifier)
                          .saveMetaApiKey(_apiKeyController.text);
                      if (mounted) nav.pop();
                    },
              icon: const Icon(Icons.key),
              label: const Text('安全保存 API Key'),
            ),
          ],
        ),
      ),
    );
  }
}

/// On-device `muse` binary installer card (~400MB static binary from Meta's
/// release channel, SHA-256 verified). Falls back to SSH guidance when the
/// install hasn't run or isn't available.
class _MuseBinaryCard extends StatelessWidget {
  const _MuseBinaryCard({
    required this.install,
    required this.onInstall,
    required this.onRefresh,
  });

  final MuseInstallState install;
  final VoidCallback onInstall;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final installing = install.phase == 'installing';
    return Card(
      color: install.installed
          ? null
          : theme.colorScheme.secondaryContainer.withOpacity(0.45),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  install.installed
                      ? Icons.check_circle
                      : Icons.smartphone_outlined,
                  color: install.installed ? Colors.green : null,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    install.installed
                        ? 'On-device `muse` ready${install.museVersion != null ? ' (${install.museVersion})' : ''}'
                        : '本机 `muse` 可执行文件',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (!install.installed && !installing)
                  TextButton.icon(
                    onPressed: onRefresh,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('检查'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              install.installed
                  ? '可以在下方登录，订阅回合完全在本机运行。'
                  : install.message,
              style: theme.textTheme.bodySmall,
            ),
            if (installing) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: install.progress),
              const SizedBox(height: 4),
              Text(
                '${(install.progress * 100).toInt()}% — 请保持应用在前台；约 400MB 下载。',
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (install.errorMessage != null) ...[
              const SizedBox(height: 6),
              Text(
                install.errorMessage!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: 8),
            if (!install.installed)
              FilledButton.tonalIcon(
                onPressed: (installing || install.busy) ? null : onInstall,
                icon: const Icon(Icons.download, size: 18),
                label: Text(
                  installing
                      ? 'Installing…'
                      : '在本机安装 `muse`',
                ),
              )
            else
              Text(
                install.binaryPath ?? '',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontFamily: 'monospace',
                ),
              ),
            if (!install.installed && !installing) ...[
              const SizedBox(height: 8),
              Text(
                '无需终端。另一种做法：在电脑上安装 Muse Code 并运行 `muse login`，然后在 设置 → SSH 远程主机 里添加它。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Preflight report card: binary, --version probe, HOME writability, network.
class _PreflightCard extends StatelessWidget {
  const _PreflightCard({required this.report});

  final Map<String, dynamic> report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    bool okOf(String key) => report[key] == true;
    Widget row(String label, bool ok, [String? detail]) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              ok ? Icons.check_circle : Icons.cancel,
              size: 16,
              color: ok ? Colors.green : theme.colorScheme.error,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                detail != null && detail.isNotEmpty
                    ? '$label — $detail'
                    : label,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                  fontSize: 11.5,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final versionOut = report['versionOutput']?.toString() ?? '';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '预检',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            row(
              '可执行文件（${report['binarySize'] ?? 0} bytes)',
              okOf('binaryExecutable'),
              report['binaryPath']?.toString(),
            ),
            row(
              '`muse --version` 可运行（退出码 ${report['versionExitCode'] ?? '?'})',
              okOf('versionOk'),
              versionOut.length > 120
                  ? '${versionOut.substring(0, 120)}…'
                  : versionOut,
            ),
            row(
              '主目录可写',
              okOf('homeWritable'),
              report['homeDir']?.toString(),
            ),
            row(
              '继承的 CA 环境变量（系统）',
              true,
              'TBH_CA_CERTIFICATES=${report['systemTbCaCerts'] ?? '(unset)'} | SSL_CERT_FILE=${report['systemSslCertFile'] ?? '(unset)'}',
            ),
            row(
              'muse 回环代理（DNS 修复）',
              (report['proxyPort'] as num? ?? -1) > 0,
              'port=${report['proxyPort'] ?? '?'} ${report['proxyError'] ?? ''}',
            ),
            row(
              '`muse` 的 CA 包（${report['caBundleCerts'] ?? '?'} 张证书）',
              okOf('caBundleOk'),
              (report['caBundleError']?.toString().isNotEmpty == true)
                  ? report['caBundleError'].toString()
                  : report['caBundlePath']?.toString(),
            ),
            row(
              '到 api.meta.ai 的网络',
              okOf('networkOk'),
              report['networkDetail']?.toString(),
            ),
            const SizedBox(height: 6),
            Text(
              '建议：${report['recommendation']?.toString() ?? '-'}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// Live view of `[muse-auth]` runtime logs inside the login sheet.
class _MuseAuthLogView extends ConsumerWidget {
  const _MuseAuthLogView();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final logs = ref.watch(
      runtimeProvider.select((r) => r.logs),
    );
    final theme = Theme.of(context);
    final authLines = logs
        .where((l) => l.contains('[muse-auth]'))
        .toList();
    final text = authLines.isEmpty
        ? '还没有 [muse-auth] 日志。点「登录」开始，再重新打开这个视图。'
        : authLines.join('\n');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '登录日志（[muse-auth]）',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  tooltip: '复制日志',
                  icon: const Icon(Icons.copy, size: 18),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: text));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('日志已复制')),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 6),
            Container(
              constraints: const BoxConstraints(maxHeight: 260),
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withOpacity(0.5),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  text,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Staged network diagnostic card: DNS → TCP → TLS → device-flow POST → api.
class _NetworkDiagCard extends StatelessWidget {
  const _NetworkDiagCard({required this.report});

  final Map<String, dynamic> report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget stage(String label, String key) {
      final raw = report[key];
      final m = raw is Map
          ? raw.map((k, v) => MapEntry(k.toString(), v))
          : <String, dynamic>{};
      final ok = m['ok'] == true;
      final detail = m['detail']?.toString() ?? '-';
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              ok ? Icons.check_circle : Icons.cancel,
              size: 16,
              color: ok ? Colors.green : theme.colorScheme.error,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  SelectableText(
                    detail,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final allOk = report['allOk'] == true;
    return Card(
      color: allOk
          ? null
          : theme.colorScheme.errorContainer.withOpacity(0.35),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  allOk ? Icons.wifi : Icons.wifi_off_outlined,
                  size: 18,
                  color: allOk ? Colors.green : theme.colorScheme.error,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '通往 Meta 的网络路径',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  tooltip: '复制报告',
                  icon: const Icon(Icons.copy, size: 18),
                  onPressed: () {
                    final buf = StringBuffer();
                    for (final k in [
                      'dns',
                      'tcp',
                      'tls',
                      'devicePost',
                      'api',
                      'resolvConf'
                    ]) {
                      final raw = report[k];
                      final m = raw is Map
                          ? raw.map((kk, v) => MapEntry(kk.toString(), v))
                          : <String, dynamic>{};
                      buf.writeln(
                        '$k: ok=${m['ok']} ms=${m['ms']} :: ${m['detail']}',
                      );
                    }
                    buf.writeln(
                      '建议：${report['recommendation']}',
                    );
                    Clipboard.setData(ClipboardData(text: buf.toString()));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('报告已复制')),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 6),
            stage('1 · DNS 解析 auth.meta.com', 'dns'),
            stage('2 · TCP 443', 'tcp'),
            stage('3 · TLS 握手与证书有效期', 'tls'),
            stage('4 · 设备流 POST（登录第一步）', 'devicePost'),
            stage('5 · api.meta.ai（回合路径）', 'api'),
            stage('6 · /etc/resolv.conf（muse 使用的原生 DNS）', 'resolvConf'),
            const SizedBox(height: 6),
            Text(
              '建议：${report['recommendation']?.toString() ?? '-'}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
