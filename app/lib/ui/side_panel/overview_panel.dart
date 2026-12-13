import 'package:agy_client/agy_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/background_tasks_state.dart';
import '../../state/chat_state.dart';
import '../../state/harness_state.dart';
import '../../state/phone_state.dart';
import '../../state/sessions_state.dart';
import '../../state/settings_state.dart';
import '../../state/side_panel_state.dart';
import '../../state/usage_state.dart';
import '../chat/secret_mask.dart';
import '../harness/harness_page.dart';
import '../phone/phone_control_page.dart';
import '../shell/background_tasks_sheet.dart';
import '../usage/usage_page.dart';
import '../workspace/diff_review_view.dart';

class _OverviewArtifactSummary {
  const _OverviewArtifactSummary({
    required this.id,
    required this.text,
  });

  final String id;
  final String text;

  @override
  bool operator ==(Object other) =>
      other is _OverviewArtifactSummary &&
      other.id == id &&
      other.text == text;

  @override
  int get hashCode => Object.hash(id, text);
}

class _OverviewChatSummary {
  const _OverviewChatSummary({
    required this.modifiedFiles,
    required this.artifacts,
  });

  factory _OverviewChatSummary.fromState(ChatThreadState chat) {
    final modified = <String>{};
    final artifacts = <_OverviewArtifactSummary>[];
    for (final m in chat.messages) {
      for (final t in m.tools) {
        final path = t.parameters['TargetFile'] ??
            t.parameters['AbsolutePath'] ??
            t.parameters['path'] ??
            t.parameters['file'];
        if (path != null) {
          final s = path.toString();
          if (s.isNotEmpty) modified.add(s);
        }
      }
      if (m.role == ChatRole.assistant &&
          m.text.length > 260 &&
          (m.text.contains('## ') || m.text.contains('```'))) {
        artifacts.add(_OverviewArtifactSummary(id: m.id, text: m.text));
      }
    }
    return _OverviewChatSummary(
      modifiedFiles: modified.toList(growable: false),
      artifacts: artifacts,
    );
  }

  final List<String> modifiedFiles;
  final List<_OverviewArtifactSummary> artifacts;

  @override
  bool operator ==(Object other) =>
      other is _OverviewChatSummary &&
      listEquals(other.modifiedFiles, modifiedFiles) &&
      listEquals(other.artifacts, artifacts);

  @override
  int get hashCode => Object.hash(
        Object.hashAll(modifiedFiles),
        Object.hashAll(artifacts),
      );
}

/// 1:1 Antigravity App Overview Panel:
/// - Top launcher rows: Review, Files, Terminal, Browser, Phone Control
/// - Conversation sections: Usage Quotas, Modified Files, Artifacts, Tool Steps
class OverviewPanel extends ConsumerWidget {
  const OverviewPanel({super.key, this.onClose});

  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(
      chatProvider.select(_OverviewChatSummary.fromState),
    );
    final bgTasks = ref.watch(backgroundTasksProvider);
    final usage = ref.watch(
      usageProvider.select((u) => (
            fiveHourRemaining: u.overallFiveHourRemainingPct,
            weeklyRemaining: u.overallWeeklyRemainingPct,
            fiveHourResetAt: u.overallFiveHourResetAt,
            fiveHourResetText: u.overallFiveHourResetText,
            weeklyResetAt: u.overallWeeklyResetAt,
            weeklyResetText: u.overallWeeklyResetText,
            fiveHourLedgerTotal: u.fiveHourLedgerTokens.totalTokens,
            weeklyLedgerTotal: u.weeklyLedgerTokens.totalTokens,
          )),
    );
    final accessibilityConnected = ref.watch(
      phoneProvider.select((p) => p.status.accessibilityConnected),
    );
    final settings = ref.watch(
      settingsProvider.select((s) => (
            presetLabel: s.permissionPreset.label,
            allowNonWorkspaceAccess: s.allowNonWorkspaceAccess,
          )),
    );
    final ctxPercentage =
        ref.watch(contextBudgetProvider.select((c) => c.percentage));
    final theme = Theme.of(context);

    final modifiedFiles = summary.modifiedFiles;
    final artifacts = summary.artifacts;

    void openSideTab(SidePanelTab tab) {
      onClose?.call();
      ref.read(sidePanelProvider.notifier).openTab(tab);
    }

    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 6),
            child: Row(
              children: [
                Icon(Icons.dashboard_outlined,
                    size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  '概览',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                if (onClose != null)
                  IconButton(
                    iconSize: 18,
                    tooltip: '关闭概览',
                    onPressed: onClose,
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: Scrollbar(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  // Top launcher rows (1:1 Antigravity Desktop Overview Panel)
                  Card(
                    margin: EdgeInsets.zero,
                    child: Column(
                      children: [
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.difference_outlined, size: 18),
                          title: const Text('变更文件（差异）'),
                          subtitle: const Text('Git 未提交变更与差异'),
                          trailing: const Icon(Icons.chevron_right, size: 18),
                          onTap: () {
                            onClose?.call();
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => const DiffReviewPage(),
                              ),
                            );
                          },
                        ),
                        const Divider(height: 1),
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.folder_outlined, size: 18),
                          title: const Text('文件'),
                          subtitle: const Text('项目与设备存储树'),
                          trailing: const Icon(Icons.chevron_right, size: 18),
                          onTap: () => openSideTab(
                            const SidePanelTab(
                              id: 'files',
                              kind: SidePanelTabKind.files,
                              title: '文件',
                            ),
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.terminal, size: 18),
                          title: const Text('终端'),
                          subtitle: const Text('内置 shell 与 agy TUI'),
                          trailing: const Icon(Icons.chevron_right, size: 18),
                          onTap: () => openSideTab(
                            const SidePanelTab(
                              id: 'terminal',
                              kind: SidePanelTabKind.terminal,
                              title: '终端',
                            ),
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.public, size: 18),
                          title: const Text('浏览器'),
                          subtitle: const Text('内置浏览器与远程控制'),
                          trailing: const Icon(Icons.chevron_right, size: 18),
                          onTap: () => openSideTab(
                            const SidePanelTab(
                              id: 'browser',
                              kind: SidePanelTabKind.browser,
                              title: '浏览器',
                            ),
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.engineering_outlined, size: 18),
                          title: const Text('Harness 工程'),
                          subtitle: Text(
                            '上下文 $ctxPercentage%，循环保护，/rewind 与账本',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(Icons.chevron_right, size: 18),
                          onTap: () {
                            onClose?.call();
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => const HarnessPage(),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Background Tasks Section
                  Card(
                    margin: EdgeInsets.zero,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(18),
                      onTap: () => BackgroundTasksSheet.show(context),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                if (bgTasks.isNotEmpty)
                                  SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: RepaintBoundary(
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: theme.colorScheme.primary,
                                      ),
                                    ),
                                  )
                                else
                                  Icon(
                                    Icons.layers_outlined,
                                    size: 18,
                                    color: theme.colorScheme.primary,
                                  ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    bgTasks.isEmpty
                                        ? '后台任务'
                                        : '后台任务（${bgTasks.length}）',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                const Icon(Icons.open_in_new, size: 15),
                              ],
                            ),
                            const SizedBox(height: 6),
                            if (bgTasks.isEmpty)
                              Text(
                                '没有运行中的后台任务',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              )
                            else
                              for (final task in bgTasks.take(3))
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Row(
                                    children: [
                                      Icon(
                                        iconForBackgroundTask(task.kind),
                                        size: 14,
                                        color: theme.colorScheme.primary,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          AgySecretMask.mask(task.title),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall,
                                        ),
                                      ),
                                      if (task.canCancel)
                                        IconButton(
                                          iconSize: 16,
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(
                                            minWidth: 24,
                                            minHeight: 24,
                                          ),
                                          tooltip: '强制停止任务',
                                          onPressed: () => ref
                                              .read(chatProvider.notifier)
                                              .forceStopTask(
                                                kindName: task.kind.name,
                                                nativeTaskId: task.nativeTaskId,
                                                sessionId: task.sessionId,
                                                queuedIndex: task.queuedIndex,
                                              ),
                                          icon: Icon(
                                            Icons.stop_circle_outlined,
                                            color: theme.colorScheme.error,
                                          ),
                                        ),
                                      if (task.kind ==
                                              BackgroundTaskKind.session &&
                                          task.sessionId != null)
                                        TextButton(
                                          style: TextButton.styleFrom(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                            ),
                                            minimumSize: const Size(0, 24),
                                            tapTargetSize: MaterialTapTargetSize
                                                .shrinkWrap,
                                          ),
                                          onPressed: () {
                                            ref
                                                .read(sessionsProvider.notifier)
                                                .selectSession(task.sessionId!);
                                            onClose?.call();
                                          },
                                          child: const Text('打开'),
                                        ),
                                    ],
                                  ),
                                ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Usage Quotas Section
                  Card(
                    margin: EdgeInsets.zero,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(18),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const UsagePage(),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.speed_rounded,
                                    size: 18, color: theme.colorScheme.primary),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '配额与限制',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                const Icon(Icons.open_in_new, size: 15),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              usage.fiveHourRemaining != null ||
                                      usage.weeklyRemaining != null
                                  ? [
                                      if (usage.fiveHourRemaining != null)
                                        '5h: ${formatQuotaPct(usage.fiveHourRemaining!)} left (${formatQuotaPct(100.0 - usage.fiveHourRemaining!)} used${usage.fiveHourResetAt != null ? ", ${formatResetCountdown(usage.fiveHourResetAt!)}" : (usage.fiveHourResetText != null ? ", ${usage.fiveHourResetText}" : "")})',
                                      if (usage.weeklyRemaining != null)
                                        'Weekly: ${formatQuotaPct(usage.weeklyRemaining!)} left (${formatQuotaPct(100.0 - usage.weeklyRemaining!)} used${usage.weeklyResetAt != null ? ", ${formatResetCountdown(usage.weeklyResetAt!)}" : (usage.weeklyResetText != null ? ", ${usage.weeklyResetText}" : "")})',
                                    ].join(' · ')
                                  : '5 小时：${usage.fiveHourLedgerTotal} 令牌 · 7 天：${usage.weeklyLedgerTotal} 令牌',
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Argon · Neon/Carbon · Hydrogen · Claude 与 GPT',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Artifacts Section
                  if (artifacts.isNotEmpty) ...[
                    Text(
                      '产物（${artifacts.length}）',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (var i = 0; i < artifacts.length && i < 4; i++)
                      Card(
                        margin: const EdgeInsets.only(bottom: 6),
                        child: ListTile(
                          dense: true,
                          leading: const Icon(Icons.article_outlined, size: 18),
                          title: Text(
                            '产物 #${i + 1}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            artifacts[i].text.replaceAll('\n', ' '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => openSideTab(
                            SidePanelTab(
                              id: 'artifact-${artifacts[i].id}',
                              kind: SidePanelTabKind.artifact,
                              title: '产物 #${i + 1}',
                              content: artifacts[i].text,
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: 8),
                  ],

                  // Modified Files Section
                  if (modifiedFiles.isNotEmpty) ...[
                    Text(
                      '修改 / 引用的文件（${modifiedFiles.length}）',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final path in modifiedFiles.take(6))
                      Card(
                        margin: const EdgeInsets.only(bottom: 6),
                        child: ListTile(
                          dense: true,
                          leading: const Icon(Icons.edit_document, size: 18),
                          title: Text(
                            path.split('/').last,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () {
                            onClose?.call();
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => DiffReviewPage(
                                  initialFocusPath: path,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    const SizedBox(height: 8),
                  ],

                  // Tool Steps & Phone Control Summary
                  Text(
                    '设备与策略',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Card(
                    margin: EdgeInsets.zero,
                    child: Column(
                      children: [
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.security, size: 18),
                          title: Text('预设：${settings.presetLabel}'),
                          subtitle: Text(
                            settings.allowNonWorkspaceAccess
                                ? '非工作区文件访问：已允许'
                                : '非工作区文件访问：已限制',
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.touch_app_outlined, size: 18),
                          title: const Text('手机操控'),
                          subtitle: Text(
                            accessibilityConnected
                                ? '无障碍已连接'
                                : '无障碍已关闭',
                          ),
                          trailing: const Icon(Icons.chevron_right, size: 18),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const PhoneControlPage(),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
