import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/muse_auth_service.dart';
import '../../state/muse_auth_state.dart';
import '../../state/muse_backend_state.dart';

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
              Text(
                auth.errorMessage!,
                style: TextStyle(color: theme.colorScheme.error),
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
