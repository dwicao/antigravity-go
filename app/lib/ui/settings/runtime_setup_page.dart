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
      buf.writeln('\n--- Runtime Logs ---');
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
      ..showSnackBar(const SnackBar(content: Text('Runtime logs copied')));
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
            SnackBar(content: Text('Saved logs to ${out.path}')),
          );
        return;
      }
    } catch (_) {}
    await SharePlus.instance.share(
      ShareParams(text: report, subject: 'Antigravity Go Runtime Logs'),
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
        title: const Text('On-Device Antigravity Runtime'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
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
                          'Status: ${status.phase.name.toUpperCase()}',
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
                      'Binary: ${status.binaryPath}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  if (status.workspaceRoot != null) ...[
                    Text(
                      'Workspace: ${status.workspaceRoot}',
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
                          status.isReady ? 'Reinstall / Start' : 'Install & Start',
                        ),
                      ),
                      if (status.phase == RuntimePhase.running)
                        OutlinedButton.icon(
                          onPressed: runtime.busy
                              ? null
                              : () => ref.read(runtimeProvider.notifier).stop(),
                          icon: const Icon(Icons.stop),
                          label: const Text('Stop Service'),
                        )
                      else if (status.isReady)
                        OutlinedButton.icon(
                          onPressed: runtime.busy
                              ? null
                              : () =>
                                  ref.read(runtimeProvider.notifier).start(),
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('Start Service'),
                        ),
                      TextButton.icon(
                        onPressed: runtime.busy
                            ? null
                            : () => ref.read(runtimeProvider.notifier).reset(),
                        icon: const Icon(Icons.restart_alt),
                        label: const Text('Reset Runtime'),
                      ),
                    ],
                  ),
                  const Divider(height: 24),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Safe Mode'),
                    subtitle: const Text(
                      'Starts agy without plugins, MCP servers, or phone control',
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
                          ? 'Checking bash, busybox & /sdcard…'
                          : 'Run Shell & Storage Self-Test',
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
                        'agy ready: ${_diag!['agyExists']}\n'
                        'bash ready: ${_diag!['bashExecutable']} | healthy: ${_diag!['bashHealthy']} (${_diag!['bashPath']})\n'
                        'busybox bundled: ${_diag!['busyboxExecutable']} | healthy: ${_diag!['busyboxHealthy']}\n'
                        'All Files Access: ${_diag!['allFilesAccess']}\n'
                        'Battery Exempt: ${_diag!['batteryOptimizationExempt']}\n'
                        'Safe State: ${_diag!['safeState']} | Network Blocked: ${_diag!['networkBlocked']}\n'
                        'TMPDIR: ${_diag!['tmpDir']}\n'
                        '${_diag!['lastFailure'] != null ? 'Last Failure: ${_diag!['lastFailure']}\n' : ''}'
                        'Tools:\n${_diag!['shellProbe']}\n\n'
                        '/sdcard/Download:\n${_diag!['downloadProbe']}',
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
                  'Runtime Logs',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => _copyLogs(status, runtime.logs),
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('Copy Logs'),
              ),
              TextButton.icon(
                onPressed: () => _saveLogs(status, runtime.logs),
                icon: const Icon(Icons.save_alt_rounded, size: 16),
                label: const Text('Save Logs'),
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
                  ? 'No runtime logs yet.'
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
          const SizedBox(height: 14),
          const _ConcatRuntimeCard(),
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
                    'Muse Code CLI ${install.museVersion != null ? '(${install.museVersion})' : ''}',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (install.installed)
                  Chip(label: Text('muse ${install.museVersion ?? 'ready'}')),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              install.installed
                  ? 'Static `muse` binary verified & executable on this phone. Sign in via Settings → Muse Code Subscription.'
                  : 'Downloads the official static `muse` binary (~400MB, SHA-256 verified) from Meta so subscription turns run fully on-device. No terminal needed.',
            ),
            if (installing) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: install.progress),
              const SizedBox(height: 4),
              Text(
                '${install.message} (${(install.progress * 100).toInt()}%)',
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
                'Binary: ${install.binaryPath}',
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
                    install.installed ? 'Reinstall muse' : 'Install muse',
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: (installing || install.busy)
                      ? null
                      : () =>
                          ref.read(museInstallProvider.notifier).refresh(),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('Check Status'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Concat video editor MCP server: downloads and SHA-256 verifies the
/// standalone `concat-mcp` bundle from the Concat GitHub release into
/// app-private storage, so the agent can edit video on-device with no
/// terminal setup. Mirrors the Muse card above; independent of `agy`.
class _ConcatRuntimeCard extends ConsumerStatefulWidget {
  const _ConcatRuntimeCard();

  @override
  ConsumerState<_ConcatRuntimeCard> createState() =>
      _ConcatRuntimeCardState();
}

class _ConcatRuntimeCardState extends ConsumerState<_ConcatRuntimeCard> {
  Map<String, dynamic>? _status;
  bool _busy = false;
  String? _error;

  bool get _installed => _status?['installed'] == true;
  String? get _version {
    final v = _status?['version']?.toString().trim() ?? '';
    return v.isEmpty ? null : v;
  }

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final m = await RuntimeBridge.instance.concatInstallStatus();
      if (!mounted) return;
      setState(() {
        _status = m;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _install() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final m = await RuntimeBridge.instance.installConcatRuntime();
      if (!mounted) return;
      setState(() {
        _status = m;
        _busy = false;
      });
    } catch (e) {
      // Refresh first, then show the error: _refresh clears _error on
      // success, so setting it before the refresh made every failure
      // vanish and the button simply reappear.
      await _refresh();
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _busy = false;
      });
    }
  }

  Future<void> _remove() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final m = await RuntimeBridge.instance.removeConcatRuntime();
      if (!mounted) return;
      setState(() {
        _status = m;
        _busy = false;
      });
    } catch (e) {
      // As in _install: refresh first, then surface the failure.
      await _refresh();
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  _installed
                      ? Icons.check_circle
                      : _error != null
                          ? Icons.error_outline
                          : Icons.movie_outlined,
                  color:
                      _installed ? Colors.green : theme.colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Concat video editing (MCP)${_version != null ? ' ($_version)' : ''}',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (_installed)
                  Chip(label: Text('Concat ${_version ?? 'ready'}')),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _installed
                  ? 'The `concat-mcp` server is installed and verified on this phone: the agent can cut, animate, caption and export video through its MCP tools (see the /concat-video-editing skill).'
                  : 'Downloads the standalone Concat MCP server bundle from the Concat GitHub release (SHA-256 verified against its SHA256SUMS) so the agent can edit video on-device. No terminal needed; projects stay in shared storage and open in the Concat app.',
            ),
            if (_busy) ...[
              const SizedBox(height: 10),
              const LinearProgressIndicator(),
              const SizedBox(height: 4),
              Text(
                'Downloading and verifying the Concat bundle…',
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            if (_installed && (_status?['binaryPath']?.toString().isNotEmpty ?? false)) ...[
              const SizedBox(height: 8),
              Text(
                'Binary: ${_status!['binaryPath']}',
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _install,
                  icon: const Icon(Icons.download),
                  label: Text(_installed ? 'Reinstall Concat' : 'Install Concat'),
                ),
                if (_installed)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _remove,
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Remove'),
                  ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _refresh,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('Check Status'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
