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
                        'Muse Code Subscription',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        auth.isAuthenticated
                            ? '${auth.displayName ?? auth.email ?? "Signed in"} · ${auth.planTier.label}'
                            : 'Sign in with your Meta account to use subscription usage',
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
                            label: const Text('Verify'),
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
                            label: const Text('Sign Out'),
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
              label: const Text('Sign in with Meta Account'),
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
              label: const Text('Open terminal for `muse login` (interactive)'),
            ),
            const SizedBox(height: 4),
            Text(
              'Background sign-in can fail when Meta asks for a browser (exit code 1 with no TTY). The terminal run is fully interactive — approve there, then come back and tap Verify.',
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
                      _preflightBusy ? 'Checking…' : 'Run preflight check'),
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: () =>
                      setState(() => _showLogs = !_showLogs),
                  icon: Icon(
                    _showLogs ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                  label: const Text('Login logs'),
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
                    ? 'Probing DNS → TCP → TLS → Meta…'
                    : 'Run network diagnostic (DNS → TLS → Meta)',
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
                                    'Echo OK — agent pipeline works offline on this phone. Reply: ${(evt.response.trim().isNotEmpty ? evt.response.trim() : '(streamed)').substring(0, (evt.response.trim().isNotEmpty ? evt.response.trim() : '(streamed)').length.clamp(0, 120))}';
                              });
                            }
                            break;
                          }
                          if (evt is AgyErrorEvent) {
                            if (mounted) {
                              setState(() {
                                _echoResult =
                                    'Echo FAILED: ${evt.message}';
                              });
                            }
                            break;
                          }
                        }
                        if (mounted && _echoResult == null) {
                          setState(() {
                            _echoResult = sawText
                                ? 'Echo produced output but no turn result — see Runtime Logs.'
                                : 'Echo produced no output — see Runtime Logs ([muse-auth], [muse-turn]).';
                          });
                        }
                      } catch (e) {
                        if (mounted) {
                          setState(() {
                            _echoResult = 'Echo error: $e';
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
                _echoBusy ? 'Running echo self-test…' : 'Run echo self-test (no login needed)',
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
                      'Full diagnosis copied — paste it to the developer',
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.content_copy_outlined, size: 18),
              label: const Text('Copy full diagnosis for developer'),
            ),
            if (_showLogs) ...[
              const SizedBox(height: 8),
              _MuseAuthLogView(),
            ],
            const SizedBox(height: 8),
            Text(
              'Opens the Meta browser/device approval for your Muse Code '
              'subscription (Everyday Plan or higher). Usage is billed to the '
              'subscription, not per-token.',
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
                        'Complete sign-in in your browser, then return here:',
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
                            label: const Text('Open Meta Login'),
                          ),
                          TextButton.icon(
                            onPressed: () {
                              Clipboard.setData(
                                ClipboardData(text: auth.pendingBrowserUrl!),
                              );
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Login URL copied')),
                              );
                            },
                            icon: const Icon(Icons.copy, size: 18),
                            label: const Text('Copy URL'),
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
                      'Waiting for `muse login`… approve in your browser or terminal.',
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
                              'Sign-in failed (full output)',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Copy error',
                            icon: const Icon(Icons.copy, size: 18),
                            onPressed: () {
                              Clipboard.setData(
                                ClipboardData(text: auth.errorMessage!),
                              );
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Error copied'),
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
              'Pay-as-you-go API key (optional)',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Skip the browser flow with META_API_KEY (`muse auth set`). '
              'A key always takes priority over the browser session.',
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
                hintText: 'Paste a Meta API key',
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
              label: const Text('Save API Key Securely'),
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
                        : 'On-device `muse` binary',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (!install.installed && !installing)
                  TextButton.icon(
                    onPressed: onRefresh,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Check'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              install.installed
                  ? 'You can sign in below and run subscription turns fully on-device.'
                  : install.message,
              style: theme.textTheme.bodySmall,
            ),
            if (installing) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: install.progress),
              const SizedBox(height: 4),
              Text(
                '${(install.progress * 100).toInt()}% — keep the app open; ~400MB download.',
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
                      : 'Install `muse` on this phone',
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
                'No terminal needed. Alternative: install Muse Code on your PC/Mac, run `muse login` there, then add it under Settings → SSH Remote Hosts.',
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
              'Preflight check',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            row(
              'Binary executable (${report['binarySize'] ?? 0} bytes)',
              okOf('binaryExecutable'),
              report['binaryPath']?.toString(),
            ),
            row(
              '`muse --version` runs (exit ${report['versionExitCode'] ?? '?'})',
              okOf('versionOk'),
              versionOut.length > 120
                  ? '${versionOut.substring(0, 120)}…'
                  : versionOut,
            ),
            row(
              'Home writable',
              okOf('homeWritable'),
              report['homeDir']?.toString(),
            ),
            row(
              'Inherited CA env (system)',
              true,
              'TBH_CA_CERTIFICATES=${report['systemTbCaCerts'] ?? '(unset)'} | SSL_CERT_FILE=${report['systemSslCertFile'] ?? '(unset)'}',
            ),
            row(
              'Loopback proxy for muse (DNS fix)',
              (report['proxyPort'] as num? ?? -1) > 0,
              'port=${report['proxyPort'] ?? '?'} ${report['proxyError'] ?? ''}',
            ),
            row(
              'CA bundle for `muse` (${report['caBundleCerts'] ?? '?'} certs)',
              okOf('caBundleOk'),
              (report['caBundleError']?.toString().isNotEmpty == true)
                  ? report['caBundleError'].toString()
                  : report['caBundlePath']?.toString(),
            ),
            row(
              'Network to api.meta.ai',
              okOf('networkOk'),
              report['networkDetail']?.toString(),
            ),
            const SizedBox(height: 6),
            Text(
              'Recommendation: ${report['recommendation']?.toString() ?? '-'}',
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
        ? 'No [muse-auth] log lines yet. Tap Sign in to start, then reopen this view.'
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
                    'Login logs ([muse-auth])',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  tooltip: 'Copy logs',
                  icon: const Icon(Icons.copy, size: 18),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: text));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Logs copied')),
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
                    'Network path to Meta',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  tooltip: 'Copy report',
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
                      'recommendation: ${report['recommendation']}',
                    );
                    Clipboard.setData(ClipboardData(text: buf.toString()));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Report copied')),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 6),
            stage('1 · DNS auth.meta.com', 'dns'),
            stage('2 · TCP 443', 'tcp'),
            stage('3 · TLS handshake + cert dates', 'tls'),
            stage('4 · Device-flow POST (login first step)', 'devicePost'),
            stage('5 · api.meta.ai (turns path)', 'api'),
            stage('6 · /etc/resolv.conf (native DNS for muse)', 'resolvConf'),
            const SizedBox(height: 6),
            Text(
              'Recommendation: ${report['recommendation']?.toString() ?? '-'}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
