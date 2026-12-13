import 'package:agy_client/agy_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/automations_state.dart';
import '../../state/chat_state.dart';
import '../../state/projects_state.dart';
import '../../state/sessions_state.dart';
import '../../state/settings_state.dart';

class AutomationsPage extends ConsumerWidget {
  const AutomationsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(automationsProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('自动化'),
        actions: [
          if (items.any((a) => a.enabled))
            IconButton(
              tooltip: '立即检查到期任务',
              onPressed: () async {
                final ran = await ref
                    .read(automationsProvider.notifier)
                    .runDueAutomations();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        ran > 0
                            ? '已触发 $ran 个定时自动化。'
                            : '当前没有到期的自动化。',
                      ),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.schedule_send_outlined),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openAutomationDialog(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('新建自动化'),
      ),
      body: items.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.schedule_rounded,
                      size: 48,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '还没有自动化',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '定时重复提示词（如每 30 分钟、每小时、每天 09:00），或对项目运行一键工作流。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: items.length,
              itemBuilder: (context, i) {
                final a = items[i];
                final lastRunText = a.lastRunAt != null
                    ? ' · 上次：${a.lastStatus ?? "已运行"}（${a.lastRunAt!.toLocal().hour.toString().padLeft(2, '0')}:${a.lastRunAt!.toLocal().minute.toString().padLeft(2, '0')}）'
                    : '';
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                a.name,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text(a.modelTier.label),
                            ),
                            Switch.adaptive(
                              value: a.enabled,
                              onChanged: (v) => ref
                                  .read(automationsProvider.notifier)
                                  .toggle(a.id, v),
                            ),
                          ],
                        ),
                        Text(
                          a.triggerType == AutomationTriggerType.schedule
                              ? '${a.scheduleLabel}$lastRunText'
                              : '${a.triggerType.label}（${a.triggerTarget}）$lastRunText',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          a.prompt,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: () async {
                                await ref
                                    .read(settingsProvider.notifier)
                                    .setModel(a.modelTier.modelId);
                                await ref
                                    .read(sessionsProvider.notifier)
                                    .createSession(title: '自动：${a.name}');
                                await ref
                                    .read(automationsProvider.notifier)
                                    .markRun(a.id, 'Triggered');
                                if (context.mounted) Navigator.of(context).pop();
                                await ref
                                    .read(chatProvider.notifier)
                                    .sendPrompt(a.prompt);
                              },
                              icon: const Icon(Icons.play_arrow, size: 18),
                              label: const Text('立即运行'),
                            ),
                            const Spacer(),
                            IconButton(
                              tooltip: '编辑',
                              onPressed: () => _openAutomationDialog(
                                context,
                                ref,
                                existing: a,
                              ),
                              icon: const Icon(Icons.edit_outlined),
                            ),
                            IconButton(
                              tooltip: '删除',
                              onPressed: () => ref
                                  .read(automationsProvider.notifier)
                                  .delete(a.id),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }

  Future<void> _openAutomationDialog(
    BuildContext context,
    WidgetRef ref, {
    AgyAutomation? existing,
  }) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final promptCtrl = TextEditingController(text: existing?.prompt ?? '');
    final schedCtrl = TextEditingController(
      text: existing?.scheduleLabel ?? 'Daily · 09:00',
    );
    final targetCtrl = TextEditingController(
      text: existing?.triggerTarget ?? '',
    );
    var tier = existing?.modelTier ?? AutomationModelTier.flash;
    var triggerType =
        existing?.triggerType ?? AutomationTriggerType.schedule;
    var notifyOnComplete = existing?.notifyOnComplete ?? true;
    const presets = [
      'Every 15m',
      'Every 1h',
      'Hourly',
      'Daily · 09:00',
      '*/30 * * * *',
    ];

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(existing == null ? 'New Automation' : 'Edit Automation'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '名称'),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<AutomationTriggerType>(
                  initialValue: triggerType,
                  decoration: const InputDecoration(labelText: '触发类型'),
                  items: AutomationTriggerType.values
                      .map(
                        (t) => DropdownMenuItem(
                          value: t,
                          child: Text(t.label),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setLocal(() => triggerType = v);
                  },
                ),
                const SizedBox(height: 8),
                if (triggerType == AutomationTriggerType.schedule) ...[
                  TextField(
                    controller: schedCtrl,
                    decoration: const InputDecoration(
                      labelText: '计划或 5 字段 cron',
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: presets
                        .map(
                          (p) => ActionChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(p),
                            onPressed: () => schedCtrl.text = p,
                          ),
                        )
                        .toList(),
                  ),
                ] else
                  TextField(
                    controller: targetCtrl,
                    decoration: InputDecoration(
                      labelText: switch (triggerType) {
                        AutomationTriggerType.fileWatch => '文件或目录路径',
                        AutomationTriggerType.githubPr ||
                        AutomationTriggerType.githubIssue =>
                          'GitHub 仓库（owner/repo）',
                        AutomationTriggerType.batteryBelow =>
                          '电量百分比阈值（如 20）',
                        AutomationTriggerType.schedule => 'Target',
                      },
                      hintText: switch (triggerType) {
                        AutomationTriggerType.fileWatch => '/sdcard/Download',
                        AutomationTriggerType.githubPr ||
                        AutomationTriggerType.githubIssue =>
                          'dwicao/antigravity-go',
                        AutomationTriggerType.batteryBelow => '20',
                        AutomationTriggerType.schedule => '',
                      },
                    ),
                  ),
                const SizedBox(height: 8),
                DropdownButtonFormField<AutomationModelTier>(
                  initialValue: tier,
                  decoration: const InputDecoration(labelText: '模型档位'),
                  items: AutomationModelTier.values
                      .map(
                        (t) => DropdownMenuItem(
                          value: t,
                          child: Text(t.label),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setLocal(() => tier = v);
                  },
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: promptCtrl,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: '智能体提示词',
                    hintText: '总结最近的提交并检查失败的测试',
                  ),
                ),
                const SizedBox(height: 4),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('触发时通知'),
                  value: notifyOnComplete,
                  onChanged: (v) => setLocal(() => notifyOnComplete = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(existing == null ? 'Create' : 'Save'),
            ),
          ],
        ),
      ),
    );

    if (ok == true && promptCtrl.text.trim().isNotEmpty) {
      final schedText = triggerType == AutomationTriggerType.schedule
          ? schedCtrl.text.trim()
          : triggerType.label;
      if (existing != null) {
        await ref.read(automationsProvider.notifier).update(
              existing.copyWith(
                name: nameCtrl.text.trim().isEmpty
                    ? existing.name
                    : nameCtrl.text.trim(),
                prompt: promptCtrl.text.trim(),
                scheduleLabel: schedText,
                modelTier: tier,
                triggerType: triggerType,
                triggerTarget: targetCtrl.text.trim(),
                notifyOnComplete: notifyOnComplete,
              ),
            );
      } else {
        final projectId = ref.read(projectsProvider).activeProjectId;
        await ref.read(automationsProvider.notifier).add(
              name: nameCtrl.text.trim().isEmpty
                  ? 'Automation'
                  : nameCtrl.text.trim(),
              prompt: promptCtrl.text.trim(),
              scheduleLabel: schedText,
              modelTier: tier,
              triggerType: triggerType,
              triggerTarget: targetCtrl.text.trim(),
              notifyOnComplete: notifyOnComplete,
              projectId: projectId,
            );
      }
    }

    nameCtrl.dispose();
    promptCtrl.dispose();
    schedCtrl.dispose();
    targetCtrl.dispose();
  }
}
