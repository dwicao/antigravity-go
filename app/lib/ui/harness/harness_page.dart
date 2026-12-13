import 'package:agy_client/agy_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/chat_state.dart';
import '../../state/harness_state.dart';
import '../../state/rsi_loop_state.dart';
import '../../state/settings_state.dart';
import '../../theme/app_theme.dart';
import '../chat/rsi_sheet.dart';

/// Modern Agent Harness Dashboard:
/// - Context saturation gauge & proactive `/compact` trigger
/// - Doom-loop breaker, command/write guardrails, offloading & checkpoint toggles
/// - Verification gate detector (`flutter test`, `dart test`, `pytest`, `npm test`, etc.)
/// - Anthropic-style Initializer / Incremental Coder / Adversarial Verifier workflows
/// - Interactive `.agy-harness/feature_list.json` & `.agy-harness/progress.txt` ledger
class HarnessPage extends ConsumerStatefulWidget {
  const HarnessPage({super.key, this.autoRefreshOnOpen = true});

  final bool autoRefreshOnOpen;

  @override
  ConsumerState<HarnessPage> createState() => _HarnessPageState();
}

class _HarnessPageState extends ConsumerState<HarnessPage> {
  final _goalCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.autoRefreshOnOpen) {
      Future.microtask(() {
        if (mounted) {
          ref.read(harnessProvider.notifier).refreshWorkspace();
        }
      });
    }
  }

  @override
  void dispose() {
    _goalCtrl.dispose();
    super.dispose();
  }

  Future<void> _sendAgentPrompt(String prompt) async {
    Navigator.of(context).pop();
    await ref.read(chatProvider.notifier).sendPrompt(prompt);
  }

  Future<void> _compactThread() async {
    final notifier = ref.read(chatProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    final res = await notifier.compactThread(
      instructions:
          '简洁总结决策、改动过的文件、未解决的阻塞与已验证的检查。',
    );
    if (!res.ok) {
      messenger.showSnackBar(SnackBar(content: Text(res.message)));
    }
  }

  Future<void> _promptCustomVerify(HarnessState harness) async {
    final ctrl = TextEditingController(
      text: harness.customVerifyCommand ?? harness.detectedVerifyCommand ?? '',
    );
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('验证门命令'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: '命令（留空自动检测）',
            hintText: '例如：flutter test',
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updated != null && mounted) {
      await ref.read(harnessProvider.notifier).setCustomVerifyCommand(updated);
    }
  }

  Future<void> _promptAddFeature() async {
    final ctrl = TextEditingController();
    final desc = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('添加功能需求'),
        content: TextField(
          controller: ctrl,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(
            hintText: '描述一个可验证的功能…',
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (desc != null && desc.trim().isNotEmpty && mounted) {
      await ref.read(harnessProvider.notifier).addFeature(desc);
    }
  }

  @override
  Widget build(BuildContext context) {
    final harness = ref.watch(harnessProvider);
    final settings = ref.watch(settingsProvider);
    final ctxSnap = ref.watch(contextBudgetProvider);
    final theme = Theme.of(context);
    final counts = harness.progressCounts;
    final verifyCmd = harness.effectiveVerifyCommand;

    final semantic = AgySemanticColors.of(context);
    final ctxColor = ctxSnap.shouldCompact
        ? theme.colorScheme.error
        : ctxSnap.needsWarning
            ? semantic.warning
            : theme.colorScheme.primary;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Harness 工程'),
        actions: [
          IconButton(
            tooltip: '刷新工作区产物',
            onPressed: harness.loading
                ? null
                : () => ref.read(harnessProvider.notifier).refreshWorkspace(),
            icon: harness.loading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          // 1. Context Budget Monitor
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.memory_rounded, size: 18, color: ctxColor),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '上下文窗口预算',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Text(
                        '${ctxSnap.percentage}%',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: ctxColor,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: ctxSnap.ratio,
                      minHeight: 7,
                      color: ctxColor,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        ctxSnap.compactedMessages > 0
                            ? '~${ctxSnap.usedTokens} / ${ctxSnap.budgetTokens} tokens (${ctxSnap.compactedMessages} archived${ctxSnap.compactAtTokens != null ? ", compact @ ${(ctxSnap.compactAtTokens! / 1000).round()}K" : ""}) · ${ctxSnap.statusLabel}'
                            : '~${ctxSnap.usedTokens} / ${ctxSnap.budgetTokens} tokens${ctxSnap.compactAtTokens != null ? " (compact @ ${(ctxSnap.compactAtTokens! / 1000).round()}K)" : ""} · ${ctxSnap.statusLabel}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _compactThread,
                        icon: const Icon(Icons.compress_rounded, size: 16),
                        label: const Text('压缩会话'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // 2. Runtime Guardrails & Circuit Breakers
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
                  child: Text(
                    '防护与熔断',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                SwitchListTile.adaptive(
                  dense: true,
                  secondary: const Icon(Icons.loop_rounded, size: 20),
                  title: const Text('死循环熔断'),
                  subtitle: const Text(
                    '检测重复的相同调用与来回摇摆',
                  ),
                  value: harness.loopBreakerEnabled,
                  onChanged: (v) =>
                      ref.read(harnessProvider.notifier).setLoopBreaker(v),
                ),
                const Divider(height: 1),
                SwitchListTile.adaptive(
                  dense: true,
                  secondary: const Icon(Icons.bolt_rounded, size: 20),
                  title: const Text('卡死循环自动转向'),
                  subtitle: const Text(
                    '自动阻止重复失败并注入转向提示',
                  ),
                  value: harness.autoPivotLoopEnabled,
                  onChanged: harness.loopBreakerEnabled
                      ? (v) => ref
                          .read(harnessProvider.notifier)
                          .setAutoPivotLoop(v)
                      : null,
                ),
                const Divider(height: 1),
                SwitchListTile.adaptive(
                  dense: true,
                  secondary: const Icon(Icons.savings_outlined, size: 20),
                  title: const Text('省配额模式'),
                  subtitle: const Text(
                    '自适应 256K–800K 自动压缩、压缩强度配置与精简 MCP 工具',
                  ),
                  value: harness.quotaSaverEnabled,
                  onChanged: (v) =>
                      ref.read(harnessProvider.notifier).setQuotaSaver(v),
                ),
                const Divider(height: 1),
                SwitchListTile.adaptive(
                  dense: true,
                  secondary: const Icon(Icons.alt_route_rounded, size: 20),
                  title: const Text('按类别分配思考强度'),
                  subtitle: const Text(
                    '按任务类别（对话、普通、重构、深度、压缩）使用你配置的思考强度',
                  ),
                  value: harness.smartRoutingEnabled,
                  onChanged: (v) =>
                      ref.read(harnessProvider.notifier).setSmartRouting(v),
                ),
                if (harness.smartRoutingEnabled) ...[
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '按类别设定强度',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                              ),
                              onPressed: harness.effortProfile ==
                                      EffortCategoryProfile.defaults
                                  ? null
                                  : () => ref
                                      .read(harnessProvider.notifier)
                                      .resetEffortProfile(),
                              child: const Text('恢复默认'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '始终使用当前模型 —— 仅按任务类别改变思考强度（行内 !low–!max 标记仍会覆盖）。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final cat in EffortCategory.values)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        cat.label,
                                        style:
                                            theme.textTheme.bodySmall?.copyWith(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        cat.description,
                                        style:
                                            theme.textTheme.bodySmall?.copyWith(
                                          fontSize: 11,
                                          color: theme
                                              .colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                PopupMenuButton<String>(
                                  tooltip: '设置 ${cat.label} 的思考强度',
                                  onSelected: (value) => ref
                                      .read(harnessProvider.notifier)
                                      .setCategoryEffort(cat, value),
                                  itemBuilder: (_) => ReasoningEffort.values
                                      .map(
                                        (e) => PopupMenuItem<String>(
                                          value: e.cliValue,
                                          child: Row(
                                            children: [
                                              Expanded(child: Text(e.label)),
                                              if (harness.effortProfile
                                                      .effortFor(cat) ==
                                                  e.cliValue)
                                                Icon(
                                                  Icons.check_rounded,
                                                  size: 16,
                                                  color:
                                                      theme.colorScheme.primary,
                                                ),
                                            ],
                                          ),
                                        ),
                                      )
                                      .toList(),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: theme
                                          .colorScheme.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: theme.colorScheme.outlineVariant
                                            .withOpacity(0.45),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          ReasoningEffort.fromString(
                                            harness.effortProfile
                                                .effortFor(cat),
                                          ).label,
                                          style: theme.textTheme.labelMedium
                                              ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(width: 2),
                                        Icon(
                                          Icons.keyboard_arrow_down_rounded,
                                          size: 16,
                                          color:
                                              theme.colorScheme.onSurfaceVariant,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '推理速度档位',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        switch (settings.speedTier) {
                          InferenceSpeedTier.regular =>
                            '常规：保持所选模型，并应用你的类别思考强度配置',
                          InferenceSpeedTier.fast =>
                            '快速：保持所选模型，思考强度上限为中等（简单提示词用低）',
                          InferenceSpeedTier.ultrafast =>
                            '极速：保持所选模型，思考强度为低，响应最快',
                        },
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<InferenceSpeedTier>(
                          segments: InferenceSpeedTier.values
                              .map(
                                (t) => ButtonSegment<InferenceSpeedTier>(
                                  value: t,
                                  label: Text(t.label),
                                ),
                              )
                              .toList(),
                          selected: {settings.speedTier},
                          onSelectionChanged: (s) => ref
                              .read(settingsProvider.notifier)
                              .setSpeedTier(s.first),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile.adaptive(
                  dense: true,
                  secondary: const Icon(Icons.gpp_good_outlined, size: 20),
                  title: const Text('命令与路径安全守卫'),
                  subtitle: const Text(
                    '拦截灾难性删除、裸磁盘写入与凭据覆盖（超过 6KB 的输出转存）',
                  ),
                  value: harness.guardrailsEnabled,
                  onChanged: (v) =>
                      ref.read(harnessProvider.notifier).setGuardrails(v),
                ),
                const Divider(height: 1),
                SwitchListTile.adaptive(
                  dense: true,
                  secondary: const Icon(Icons.history_rounded, size: 20),
                  title: const Text('回合前 Git 检查点'),
                  subtitle: const Text(
                    '为 /rewind 异步保存轻量快照',
                  ),
                  value: harness.autoCheckpointEnabled,
                  onChanged: (v) =>
                      ref.read(harnessProvider.notifier).setAutoCheckpoint(v),
                ),
                const Divider(height: 1),
                SwitchListTile.adaptive(
                  dense: true,
                  secondary: const Icon(Icons.fact_check_outlined, size: 20),
                  title: const Text('回合后自动验证'),
                  subtitle: const Text(
                    '代码修改后在本地运行验证门（通过时不消耗 LLM token）',
                  ),
                  value: harness.autoVerifyEnabled,
                  onChanged: (v) =>
                      ref.read(harnessProvider.notifier).setAutoVerify(v),
                ),
                const Divider(height: 1),
                SwitchListTile.adaptive(
                  dense: true,
                  secondary: const Icon(Icons.compress_rounded, size: 20),
                  title: const Text('自动压缩历史'),
                  subtitle: Text(
                    (harness.smartRoutingEnabled || harness.quotaSaverEnabled)
                        ? '自适应自动压缩（最低 256K · 重构可到 800K），强度：${ReasoningEffort.fromString(harness.effortProfile.compaction).label}'
                        : '用量超过 80% 时自动总结上下文',
                  ),
                  value: harness.autoCompactEnabled,
                  onChanged: (v) =>
                      ref.read(harnessProvider.notifier).setAutoCompact(v),
                ),
                if (harness.autoCompactEnabled && harness.quotaSaverEnabled) ...[
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '省配额模式的自动压缩上限',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final opt in const [
                              (tokens: 0, label: '自动 (256K–800K)'),
                              (tokens: 160000, label: '160K 均衡'),
                              (tokens: 128000, label: '128K 激进'),
                              (tokens: 96000, label: '96K 极致'),
                            ])
                              ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(opt.label),
                                selected: harness.quotaCompactCapTokens == opt.tokens,
                                onSelected: (_) => ref
                                    .read(harnessProvider.notifier)
                                    .setQuotaCompactCap(opt.tokens),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
                const Divider(height: 1),
                SwitchListTile.adaptive(
                  dense: true,
                  secondary: const Icon(Icons.data_object_rounded, size: 20),
                  title: const Text('工具输出变量（\$var）'),
                  subtitle: const Text(
                    '把较大的工具输出存为 \$v_* 变量，让智能体按引用传数据，而不是重复消耗令牌',
                  ),
                  value: harness.toolVariablesEnabled,
                  onChanged: (v) => ref
                      .read(harnessProvider.notifier)
                      .setToolVariablesEnabled(v),
                ),
                const Divider(height: 1),
                SwitchListTile.adaptive(
                  dense: true,
                  secondary: const Icon(Icons.account_tree_outlined, size: 20),
                  title: const Text('智能仓库地图上下文'),
                  subtitle: const Text(
                    '新会话注入结构化的类/函数符号以节省 token',
                  ),
                  value: harness.repoMapEnabled,
                  onChanged: (v) =>
                      ref.read(harnessProvider.notifier).setRepoMapEnabled(v),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.map_outlined, size: 20),
                  title: const Text('预览仓库地图'),
                  subtitle: Text(
                    harness.repoMapPreview.isEmpty
                        ? '点击扫描工作区符号'
                        : '已索引 ${harness.repoMapPreview.split('\n').length} 行',
                  ),
                  trailing: const Icon(Icons.play_arrow_rounded, size: 20),
                  onTap: () => _showRepoMapDialog(context),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.verified_outlined, size: 20),
                  title: const Text('验证门'),
                  subtitle: Text(
                    verifyCmd ?? '未检测到（点击设置自定义命令）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.edit_outlined, size: 18),
                  onTap: () => _promptCustomVerify(harness),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // 2b. Lifecycle Hooks (PreToolUse / PostToolUse)
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 8, 4),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '生命周期钩子（PreToolUse / PostToolUse）',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () => _promptAddHookDialog(context),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加钩子'),
                      ),
                    ],
                  ),
                ),
                for (final rule in harness.hooksConfig.rules) ...[
                  const Divider(height: 1),
                  SwitchListTile.adaptive(
                    dense: true,
                    secondary: Icon(
                      rule.phase == LifecycleHookPhase.preToolUse
                          ? Icons.shield_outlined
                          : Icons.build_circle_outlined,
                      size: 19,
                    ),
                    title: Text(rule.name),
                    subtitle: Text(
                      '${rule.phase.label} · ${rule.toolMatcher} · ${rule.pathPattern}'
                      '${rule.command.isNotEmpty ? " → ${rule.command}" : ""}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    value: rule.enabled,
                    onChanged: (v) => ref
                        .read(harnessProvider.notifier)
                        .toggleHookRule(rule.id, v),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),

          // 3. Long-Running Agent Topologies
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '多会话 Harness 拓扑',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '在 `.agy-harness/` 中保存的「结构化初始化 → 增量编码 → 对抗评估」流程。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (!harness.initialized) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _goalCtrl,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: '项目 / 里程碑目标',
                        hintText: '例如：实现 OAuth 登录并补充测试',
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (!harness.initialized)
                        FilledButton.icon(
                          onPressed: () async {
                            final goal = _goalCtrl.text.trim().isEmpty
                                ? '干净地交付已验证的里程碑'
                                : _goalCtrl.text.trim();
                            await ref
                                .read(harnessProvider.notifier)
                                .initializeWorkspace(goal);
                          },
                          icon: const Icon(Icons.playlist_add_check, size: 18),
                          label: const Text('初始化 .agy-harness'),
                        ),
                      FilledButton.tonalIcon(
                        onPressed: () {
                          final goal = _goalCtrl.text.trim().isEmpty
                              ? '检查代码库并搭建可验证的功能账本'
                              : _goalCtrl.text.trim();
                          _sendAgentPrompt(
                            HarnessWorkspaceTemplates.buildInitializerPrompt(
                              goal: goal,
                              verifyCommand: verifyCmd,
                            ),
                          );
                        },
                        icon: const Icon(Icons.rocket_launch_outlined, size: 17),
                        label: const Text('运行初始化智能体'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => _sendAgentPrompt(
                          HarnessWorkspaceTemplates.buildNextFeaturePrompt(
                            nextFeature: harness.nextPendingFeature,
                            verifyCommand: verifyCmd,
                          ),
                        ),
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: Text(
                          harness.nextPendingFeature != null
                              ? '下一个：${harness.nextPendingFeature!.id}'
                              : '下一功能回合',
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _sendAgentPrompt(
                          HarnessWorkspaceTemplates.buildAdversarialReviewPrompt(
                            verifyCommand: verifyCmd,
                            pendingCount: counts.total - counts.passed,
                          ),
                        ),
                        icon: const Icon(Icons.policy_outlined, size: 17),
                        label: const Text('对抗式差异审查'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () {
                          final activeRsi = ref.read(rsiLoopProvider);
                          RsiControlSheet.show(
                            context,
                            ref,
                            initialObjective: activeRsi.config.objective,
                          );
                        },
                        icon: const Icon(Icons.autorenew_rounded, size: 17),
                        label: const Text('RSI 循环 (/rsi)'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // 4. Feature Ledger (.agy-harness/feature_list.json)
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.checklist_rounded, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '功能账本（${counts.passed}/${counts.total}）',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _promptAddFeature,
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加'),
                      ),
                    ],
                  ),
                  if (harness.features.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        '当前工作区还没有 `.agy-harness/feature_list.json`。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  else ...[
                    const SizedBox(height: 4),
                    ...harness.features.map(
                      (f) => CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: f.passes,
                        onChanged: (_) => ref
                            .read(harnessProvider.notifier)
                            .toggleFeaturePasses(f.id),
                        title: Text(
                          '${f.id} · ${f.description}',
                          style: TextStyle(
                            decoration:
                                f.passes ? TextDecoration.lineThrough : null,
                          ),
                        ),
                        subtitle: Text(
                          f.category,
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (harness.progressLog.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '会话交接日志（progress.txt）',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SelectableText(
                      harness.progressLog.trim(),
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _showRepoMapDialog(BuildContext context) async {
    final mapText =
        await ref.read(harnessProvider.notifier).refreshRepoMap();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('智能上下文仓库地图'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              mapText.isEmpty
                  ? '当前工作区没有找到可分析的源码文件。'
                  : mapText,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _promptAddHookDialog(BuildContext context) async {
    final nameCtrl = TextEditingController();
    final patternCtrl = TextEditingController(text: '*.dart');
    final cmdCtrl = TextEditingController(text: 'dart format {file}');
    var phase = LifecycleHookPhase.postToolUse;
    var action = LifecycleHookAction.command;
    var toolMatcher = 'write_file';

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: const Text('添加生命周期钩子'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: '钩子名称',
                    hintText: '例如：拦截密钥、自动格式化',
                  ),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<LifecycleHookPhase>(
                  value: phase,
                  decoration: const InputDecoration(labelText: '阶段'),
                  items: const [
                    DropdownMenuItem(
                      value: LifecycleHookPhase.preToolUse,
                      child: Text('工具调用前（PreToolUse）'),
                    ),
                    DropdownMenuItem(
                      value: LifecycleHookPhase.postToolUse,
                      child: Text('工具调用后（PostToolUse）'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setDialog(() {
                        phase = v;
                        action = v == LifecycleHookPhase.preToolUse
                            ? LifecycleHookAction.block
                            : LifecycleHookAction.command;
                      });
                    }
                  },
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  value: toolMatcher,
                  decoration: const InputDecoration(labelText: '工具匹配'),
                  items: const [
                    DropdownMenuItem(value: 'write_file', child: Text('write_file')),
                    DropdownMenuItem(value: 'shell', child: Text('shell')),
                    DropdownMenuItem(value: '*', child: Text('全部 (*)')),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialog(() => toolMatcher = v);
                  },
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: patternCtrl,
                  decoration: const InputDecoration(
                    labelText: '路径 / 模式（逗号分隔）',
                    hintText: '*.env、*.jks 或 *.dart',
                  ),
                ),
                if (action == LifecycleHookAction.command) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: cmdCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Shell 命令（{file} 占位符）',
                      hintText: 'dart format {file}',
                    ),
                  ),
                ],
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
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    if (saved == true && nameCtrl.text.trim().isNotEmpty && context.mounted) {
      final id =
          'hook-${DateTime.now().millisecondsSinceEpoch}';
      await ref.read(harnessProvider.notifier).addCustomHookRule(
            LifecycleHookRule(
              id: id,
              name: nameCtrl.text.trim(),
              phase: phase,
              toolMatcher: toolMatcher,
              pathPattern: patternCtrl.text.trim().isEmpty
                  ? '*'
                  : patternCtrl.text.trim(),
              action: action,
              command: action == LifecycleHookAction.command
                  ? cmdCtrl.text.trim()
                  : '',
              reason: action == LifecycleHookAction.block
                  ? '被 PreToolUse 钩子拦截："${nameCtrl.text.trim()}"。'
                  : '',
            ),
          );
    }
    nameCtrl.dispose();
    patternCtrl.dispose();
    cmdCtrl.dispose();
  }
}
