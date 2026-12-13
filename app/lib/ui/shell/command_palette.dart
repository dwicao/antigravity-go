import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/projects_state.dart';
import '../../state/sessions_state.dart';
import '../../state/side_panel_state.dart';
import '../automations/automations_page.dart';
import '../backup/chat_backup_page.dart';
import '../chat/rsi_sheet.dart';
import '../cli/cli_manager_page.dart';
import '../customizations/customizations_page.dart';
import '../harness/harness_page.dart';
import '../phone/phone_control_page.dart';
import '../remote/ssh_hosts_page.dart';
import '../replay/conversation_replay_page.dart';
import '../settings/background_guide_page.dart';
import '../settings/diagnostics_page.dart';
import '../settings/settings_page.dart';
import '../update/update_sheet.dart';
import '../usage/stats_page.dart';
import '../usage/usage_page.dart';
import '../workspace/diff_review_view.dart';
import 'session_search_page.dart';

/// Antigravity Desktop `Ctrl+K` Search & Command Palette.
class CommandPaletteDialog extends ConsumerStatefulWidget {
  const CommandPaletteDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (_) => const CommandPaletteDialog(),
    );
  }

  @override
  ConsumerState<CommandPaletteDialog> createState() =>
      _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends ConsumerState<CommandPaletteDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final sessions = ref.watch(sessionsProvider).sessions;
    final projects = ref.watch(projectsProvider).projects;
    final q = _query.toLowerCase().trim();

    final actions = <(String label, String subtitle, IconData icon, VoidCallback run)>[
      (
        '新对话',
        '在当前项目里开始一个新的智能体对话',
        Icons.add_comment_outlined,
        () {
          Navigator.of(context).pop();
          ref.read(sessionsProvider.notifier).createSession();
        },
      ),
      (
        '统计与花费分析',
        '查看累计美元花费、令牌、请求数与各模型明细',
        Icons.bar_chart_rounded,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const StatsPage()),
          );
        },
      ),
      (
        '聊天备份与恢复',
        '备份全部或选定会话（.json.gz / .md），并支持从文件恢复',
        Icons.backup_outlined,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const ChatBackupPage()),
          );
        },
      ),
      (
        '用量与配额',
        '查看 5 小时、每周，以及 Gemini Argon/Pro/Flash、Claude、GPT 配额',
        Icons.speed_rounded,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const UsagePage()),
          );
        },
      ),
      (
        'Harness 工程面板',
        '上下文预算、循环熔断、/rewind 检查点与功能账本',
        Icons.engineering_outlined,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const HarnessPage()),
          );
        },
      ),
      (
        '递归自我改进（/rsi）',
        '有界的「提案 → 观察 CI → 发布 APK」演化循环',
        Icons.autorenew_rounded,
        () {
          Navigator.of(context).pop();
          RsiControlSheet.show(context, ref);
        },
      ),
      (
        'Antigravity CLI 与子命令',
        '运行 agy mcp、plugin、agent、remote-control、models 及各类开关',
        Icons.terminal,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const CliManagerPage()),
          );
        },
      ),
      (
        '检查 App 更新',
        '下载 APK 更新，实时显示进度与流量，可随时取消',
        Icons.system_update_alt,
        () {
          Navigator.of(context).pop();
          UpdateSheet.show(context);
        },
      ),
      (
        '打开侧边栏：文件',
        '浏览工作区文件与存储',
        Icons.folder_outlined,
        () {
          Navigator.of(context).pop();
          ref.read(sidePanelProvider.notifier).openTab(
                const SidePanelTab(
                  id: 'files',
                  kind: SidePanelTabKind.files,
                  title: '文件',
                ),
              );
        },
      ),
      (
        '打开改动文件（GitHub 差异查看器）',
        '查看改动文件、红绿差异、分栏/统一视图，以及提交/推送',
        Icons.difference_outlined,
        () {
          final nav = Navigator.of(context);
          nav.pop();
          nav.push(
            MaterialPageRoute<void>(
              builder: (_) => const DiffReviewPage(),
            ),
          );
        },
      ),
      (
        '打开侧边栏：终端',
        '打开内置终端标签页',
        Icons.terminal,
        () {
          Navigator.of(context).pop();
          ref.read(sidePanelProvider.notifier).openTab(
                const SidePanelTab(
                  id: 'terminal',
                  kind: SidePanelTabKind.terminal,
                  title: '终端',
                ),
              );
        },
      ),
      (
        '打开侧边栏：内置浏览器',
        '浏览 antigravity.google.com 或本地预览',
        Icons.public,
        () {
          Navigator.of(context).pop();
          ref.read(sidePanelProvider.notifier).openTab(
                const SidePanelTab(
                  id: 'browser',
                  kind: SidePanelTabKind.browser,
                  title: '浏览器',
                ),
              );
        },
      ),
      (
        '打开侧边栏：网页预览 + 控制台',
        '预览 localhost / HTML 应用并实时捕获控制台错误',
        Icons.web_asset_outlined,
        () {
          Navigator.of(context).pop();
          ref.read(sidePanelProvider.notifier).openTab(
                const SidePanelTab(
                  id: 'preview',
                  kind: SidePanelTabKind.preview,
                  title: '预览',
                ),
              );
        },
      ),
      (
        'Automations',
        '定时与一键智能体任务',
        Icons.schedule_rounded,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const AutomationsPage()),
          );
        },
      ),
      (
        '自定义项（规则、AGENTS.md、SKILL.md、MCP）',
        '编辑 GEMINI.md、AGENTS.md、SKILL.md 与 MCP 服务器',
        Icons.extension_outlined,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const CustomizationsPage()),
          );
        },
      ),
      (
        'SSH 远程工作站',
        '通过 SSH 连接 Linux/macOS/Windows',
        Icons.dns_outlined,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const SshHostsPage()),
          );
        },
      ),
      (
        '手机操控与 SafetyGate',
        '配置 Android 无障碍自动化',
        Icons.touch_app_outlined,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const PhoneControlPage()),
          );
        },
      ),
      (
        '搜索全部会话',
        '在所有聊天记录与文件夹中全文搜索',
        Icons.manage_search,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const SessionSearchPage()),
          );
        },
      ),
      (
        '回放并导出当前对话',
        '逐步回放、导出 Markdown/JSON 并分享到 Android',
        Icons.play_circle_outline,
        () {
          final active = ref.read(sessionsProvider).activeSession;
          Navigator.of(context).pop();
          if (active != null) {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ConversationReplayPage(session: active),
              ),
            );
          }
        },
      ),
      (
        '后台保活指南',
        '检查电池优化与各厂商后台设置',
        Icons.battery_saver_rounded,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const BackgroundGuidePage(),
            ),
          );
        },
      ),
      (
        '导出诊断包',
        '生成并导出已脱敏的设备/运行时报告',
        Icons.bug_report_outlined,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const DiagnosticsPage()),
          );
        },
      ),
      (
        'Settings',
        '权限、预设、主题与更新',
        Icons.settings_outlined,
        () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
          );
        },
      ),
    ];

    final matchedActions = actions
        .where(
          (a) =>
              q.isEmpty ||
              a.$1.toLowerCase().contains(q) ||
              a.$2.toLowerCase().contains(q),
        )
        .toList();

    final matchedProjects = projects
        .where((p) => q.isEmpty || p.name.toLowerCase().contains(q))
        .toList();

    final matchedSessions = sessions
        .where(
          (s) =>
              q.isEmpty ||
              s.title.toLowerCase().contains(q) ||
              (s.lastPreview?.toLowerCase().contains(q) ?? false),
        )
        .take(8)
        .toList();

    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 540),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: TextField(
                autofocus: true,
                onChanged: (v) => setState(() => _query = v),
                decoration: const InputDecoration(
                  hintText: '搜索对话、项目或命令…',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                children: [
                  for (final a in matchedActions)
                    ListTile(
                      dense: true,
                      leading: Icon(a.$3, size: 18),
                      title: Text(a.$1),
                      subtitle: Text(a.$2),
                      onTap: a.$4,
                    ),
                  if (matchedProjects.isNotEmpty) ...[
                    const Divider(),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 6, 16, 4),
                      child: Text(
                        '项目',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    for (final p in matchedProjects)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.workspaces_outline, size: 18),
                        title: Text(p.name),
                        subtitle: Text(
                          p.primaryFolder.isEmpty
                              ? 'App 工作区'
                              : p.primaryFolder,
                        ),
                        onTap: () {
                          ref
                              .read(projectsProvider.notifier)
                              .selectProject(p.id);
                          Navigator.of(context).pop();
                        },
                      ),
                  ],
                  if (matchedSessions.isNotEmpty) ...[
                    const Divider(),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 6, 16, 4),
                      child: Text(
                        '对话',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    for (final s in matchedSessions)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.chat_bubble_outline, size: 18),
                        title: Text(s.title),
                        subtitle: Text(s.lastPreview ?? s.modelId),
                        onTap: () {
                          ref
                              .read(sessionsProvider.notifier)
                              .selectSession(s.id);
                          Navigator.of(context).pop();
                        },
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
