import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/muse_auth_service.dart';
import '../../state/muse_auth_state.dart';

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
  bool? _museInstalledOnDevice;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      try {
        final status =
            await ref.read(museAuthServiceProvider).museStatus();
        if (mounted) {
          setState(() {
            _museInstalledOnDevice = status['installed'] == true;
          });
        }
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    _apiKeyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(museAuthProvider);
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
            if (_museInstalledOnDevice == false) ...[
              Card(
                color: theme.colorScheme.secondaryContainer.withOpacity(0.45),
                child: const Padding(
                  padding: EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'No on-device `muse` binary found. Easiest setup:',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      SizedBox(height: 6),
                      Text(
                        '1. On your PC/Mac: install Muse Code (`curl -fsSL https://dev.meta.ai/install.sh | bash`)\n'
                        '2. Run `muse login` there and approve your subscription\n'
                        '3. In this app: add it under Settings → SSH Remote Hosts, set Agent Backend to Muse, and chat — usage bills to your plan.',
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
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
