import 'package:agy_client/agy_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/chat_state.dart';
import '../../state/custom_providers_state.dart';
import '../../state/muse_backend_state.dart';
import '../../state/sessions_state.dart';
import '../../state/settings_state.dart';
import '../remote/custom_providers_page.dart';

class ChatOnboardingBanner extends StatelessWidget {
  const ChatOnboardingBanner({
    super.key,
    required this.isAuthenticated,
    required this.runtimeReady,
    required this.runtimeBusy,
    required this.isLocal,
    required this.onSignIn,
    required this.onInstallRuntime,
    this.signInMessage,
    this.signInActionLabel,
  });

  final bool isAuthenticated;
  final bool runtimeReady;
  final bool runtimeBusy;
  final bool isLocal;
  final VoidCallback onSignIn;
  final VoidCallback onInstallRuntime;

  /// Optional Muse-backend overrides for the sign-in prompt.
  final String? signInMessage;
  final String? signInActionLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isCompact = MediaQuery.sizeOf(context).width < 460;
    final icon = Icon(
      !runtimeReady && isLocal ? Icons.terminal : Icons.account_circle,
      color: theme.colorScheme.primary,
    );
    final msg = Text(
      !runtimeReady && isLocal
          ? '安装本机 `agy` 运行时，即可在 Android 上运行 Antigravity 智能体。'
          : (signInMessage ??
              '用 Google 账号登录即可运行 Antigravity AI 智能体并查看额度。'),
      style: theme.textTheme.bodySmall,
      maxLines: isCompact ? 3 : null,
      overflow: isCompact ? TextOverflow.ellipsis : null,
    );
    final action = (!runtimeReady && isLocal)
        ? FilledButton.tonal(
            onPressed: runtimeBusy ? null : onInstallRuntime,
            child: Text(runtimeBusy ? 'Installing…' : '安装 agy'),
          )
        : (!isAuthenticated)
            ? FilledButton.tonal(
                onPressed: onSignIn,
                child: Text(signInActionLabel ?? 'Google 登录'),
              )
            : null;

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      padding: EdgeInsets.all(isCompact ? 10 : 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withOpacity(0.35),
        borderRadius: BorderRadius.circular(16),
      ),
      child: isCompact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    icon,
                    const SizedBox(width: 10),
                    Expanded(child: msg),
                  ],
                ),
                if (action != null) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: action,
                  ),
                ],
              ],
            )
          : Row(
              children: [
                icon,
                const SizedBox(width: 10),
                Expanded(child: msg),
                ?action,
              ],
            ),
    );
  }
}

class ChatEmptyHero extends StatelessWidget {
  const ChatEmptyHero({super.key, required this.onPickSuggestion});

  final ValueChanged<String> onPickSuggestion;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const suggestions = [
      '/plan 审计这个项目并提出改进建议',
      '/goal 编写单元测试并确认全部通过',
      '检查 git 状态并总结最近的改动',
      '/boost 分析代码库的性能瓶颈',
    ];
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withOpacity(0.12),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: theme.colorScheme.primary.withOpacity(0.24),
                ),
              ),
              child: Icon(
                Icons.auto_awesome,
                size: 28,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '口袋里的 Antigravity',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(
                '在手机上运行 AI 智能体，或通过 SSH 控制你的电脑 —— 用 Google 账号登录，实时查看 5 小时/每周额度。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.4,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 20),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: suggestions
                  .map(
                    (s) => ActionChip(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      side: BorderSide(
                        color: theme.colorScheme.outlineVariant.withOpacity(0.5),
                      ),
                      backgroundColor:
                          theme.colorScheme.surfaceContainerHigh.withOpacity(0.6),
                      label: Text(
                        s,
                        style: theme.textTheme.labelMedium,
                      ),
                      onPressed: () => onPickSuggestion(s),
                    ),
                  )
                  .toList(),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showChatModelPickerSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final currentId = ref.read(settingsProvider).selectedModelId;
  final customState = ref.read(customProvidersProvider);
  final museBackend = ref.read(museBackendProvider);
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
        children: [
          Text(
            '选择当前模型',
            style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 8),
          for (final m in AgyModelCatalog.builtIn)
            ListTile(
              dense: true,
              leading: Icon(
                !museBackend.isMuse &&
                        customState.activeProviderId == null &&
                        m.id == currentId
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              title: Text(m.displayName),
              subtitle: Text(m.id),
              onTap: () async {
                Navigator.of(ctx).pop();
                await ref
                    .read(customProvidersProvider.notifier)
                    .selectProvider(null);
                await ref
                    .read(museBackendProvider.notifier)
                    .setBackend(AgentBackend.antigravity);
                await ref.read(settingsProvider.notifier).setModel(m.id);
                await ref.read(chatProvider.notifier).appendSystemFeedback(
                      '已切换当前模型到 **${m.displayName}**。',
                    );
              },
            ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              'Muse Code 订阅（Everyday Plan+）',
              style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          for (final m in MuseModelCatalog.builtIn)
            ListTile(
              dense: true,
              leading: Icon(
                museBackend.isMuse &&
                        customState.activeProviderId == null &&
                        m.id == museBackend.museModelId
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              title: Text(m.displayName),
              subtitle: Text('${m.id} · 使用 Muse 订阅用量'),
              onTap: () async {
                Navigator.of(ctx).pop();
                await ref
                    .read(customProvidersProvider.notifier)
                    .selectProvider(null);
                await ref
                    .read(museBackendProvider.notifier)
                    .setBackend(AgentBackend.muse);
                await ref
                    .read(museBackendProvider.notifier)
                    .setModel(m.id);
                await ref.read(chatProvider.notifier).appendSystemFeedback(
                      '已切换到 **Muse Code 订阅** 后端（${m.displayName}）。',
                    );
              },
            ),
          if (customState.profiles.isNotEmpty) ...[
            const Divider(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                '外部 /v1 模型',
                style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ),
            for (final p in customState.profiles)
              ListTile(
                dense: true,
                leading: Icon(
                  customState.activeProviderId == p.id
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text('${p.name}（${p.modelId}）'),
                subtitle: Text(p.normalizedBaseUrl),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  await ref
                      .read(customProvidersProvider.notifier)
                      .selectProvider(p.id);
                  await ref.read(chatProvider.notifier).appendSystemFeedback(
                        '已切换到外部 `/v1` 模型 **${p.name}（${p.modelId}）**。',
                      );
                },
              ),
          ],
          const Divider(),
          ListTile(
            dense: true,
            leading: const Icon(Icons.hub_outlined),
            title: const Text('配置外部 /v1 模型…'),
            onTap: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const CustomProvidersPage(),
                ),
              );
            },
          ),
        ],
      ),
    ),
  );
}

Future<void> showChatSessionPickerSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final sessions = ref.read(sessionsProvider).sessions;
  final activeId = ref.read(sessionsProvider).activeSessionId;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
        children: [
          Text(
            '继续会话',
            style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 8),
          for (final s in sessions)
            ListTile(
              dense: true,
              selected: s.id == activeId,
              leading: const Icon(Icons.chat_bubble_outline, size: 18),
              title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                s.lastPreview ?? s.workspacePath,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                ref.read(sessionsProvider.notifier).selectSession(s.id);
              },
            ),
        ],
      ),
    ),
  );
}
