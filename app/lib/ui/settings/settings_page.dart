import 'dart:convert';

import 'package:agy_client/agy_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../state/auth_state.dart';
import '../../state/muse_auth_state.dart';
import '../../state/muse_backend_state.dart';
import '../../state/performance_state.dart';
import '../../state/permissions_state.dart';
import '../../state/phone_state.dart';
import '../../state/settings_state.dart';
import '../../state/update_state.dart';
import '../../theme/app_theme.dart';
import '../auth/google_login_sheet.dart';
import '../auth/muse_login_sheet.dart';
import '../backup/chat_backup_page.dart';
import '../cli/cli_manager_page.dart';
import '../phone/phone_control_page.dart';
import '../remote/custom_providers_page.dart';
import '../remote/ssh_hosts_page.dart';
import '../update/update_sheet.dart';
import '../usage/stats_page.dart';
import '../usage/usage_page.dart';
import 'background_guide_page.dart';
import 'diagnostics_page.dart';
import 'runtime_setup_page.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _scrollController = ScrollController();
  String _searchQuery = '';
  bool _searchOpen = false;

  static const _compactBtnStyle = ButtonStyle(
    visualDensity: VisualDensity.compact,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    minimumSize: WidgetStatePropertyAll(Size(0, 30)),
    padding: WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    ),
    textStyle: WidgetStatePropertyAll(
      TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
    ),
  );

  static const _compactSegStyle = ButtonStyle(
    visualDensity: VisualDensity(horizontal: -2, vertical: -2),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    padding: WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: 6, vertical: 4),
    ),
    textStyle: WidgetStatePropertyAll(
      TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
    ),
  );

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _updateSearch(String value) {
    setState(() => _searchQuery = value);
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  bool _matches(String keywords) {
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    return keywords.toLowerCase().contains(q);
  }

  Widget _section(String keywords, Widget child) {
    if (!_matches(keywords)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Card(margin: EdgeInsets.zero, child: child),
        ),
      ),
    );
  }

  Widget _tile(
    ThemeData theme, {
    required IconData icon,
    Color? iconColor,
    required String title,
    String? subtitle,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    return ListTile(
      dense: true,
      visualDensity: const VisualDensity(horizontal: -2, vertical: -2),
      minLeadingWidth: 20,
      horizontalTitleGap: 10,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      leading: Icon(icon, size: 19, color: iconColor),
      title: Text(
        title,
        style: theme.textTheme.bodyMedium?.copyWith(
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        ),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
            ),
      trailing: trailing ?? const Icon(Icons.chevron_right, size: 18),
      onTap: onTap,
    );
  }

  Widget _switch(
    ThemeData theme, {
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile.adaptive(
      dense: true,
      visualDensity: const VisualDensity(horizontal: -2, vertical: -3),
      contentPadding: EdgeInsets.zero,
      title: Text(
        title,
        style: theme.textTheme.bodyMedium?.copyWith(fontSize: 13),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
            ),
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _badge(ThemeData theme, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer.withOpacity(0.7),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.onSecondaryContainer,
        ),
      ),
    );
  }

  Widget _sectionLabel(ThemeData theme, String text) {
    return Text(
      text,
      style: theme.textTheme.labelMedium?.copyWith(
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final perf = ref.watch(performanceProvider);
    final auth = ref.watch(authProvider);
    final museAuth = ref.watch(museAuthProvider);
    final museBackend = ref.watch(museBackendProvider);
    final perms = ref.watch(permissionsProvider);
    final update = ref.watch(appUpdateProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: _searchOpen
            ? TextField(
                autofocus: true,
                onChanged: _updateSearch,
                decoration: const InputDecoration(
                  hintText: '搜索设置、性能、壁纸…',
                  border: InputBorder.none,
                  filled: false,
                ),
              )
            : const Text('设置'),
        actions: [
          IconButton(
            tooltip: _searchOpen ? '关闭搜索' : '搜索设置',
            icon: Icon(_searchOpen ? Icons.close : Icons.search),
            onPressed: () {
              setState(() {
                _searchOpen = !_searchOpen;
                if (!_searchOpen) _searchQuery = '';
              });
              if (!_searchOpen && _scrollController.hasClients) {
                _scrollController.jumpTo(0);
              }
            },
          ),
        ],
      ),
      body: Scrollbar(
        controller: _scrollController,
        child: ListView(
          controller: _scrollController,
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 20),
          children: [
            if (!_searchOpen)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: InkWell(
                      key: const ValueKey('settings-search-trigger'),
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => setState(() => _searchOpen = true),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest
                              .withOpacity(0.55),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.search,
                              size: 17,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '搜索设置、性能、壁纸…',
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: 12.5,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            _section(
              'google account sign in gemini enterprise plan tier export import credentials backup transfer',
              _tile(
                theme,
                icon: auth.isAuthenticated
                    ? Icons.verified_user
                    : Icons.account_circle_outlined,
                iconColor: auth.isAuthenticated ? Colors.green : null,
                title: auth.isAuthenticated
                    ? (auth.email ?? auth.displayName ?? '已登录')
                    : '使用 Google 账号登录',
                subtitle: auth.isAuthenticated
                    ? '${auth.method.label} · ${auth.planTier.label} · 导出 / 导入'
                    : '连接 Google / 企业版，或导入凭据备份',
                onTap: () => GoogleLoginSheet.show(context),
              ),
            ),
            _section(
              'muse meta subscription everyday plan sign in login usage model spark agent backend',
              Column(
                children: [
                  _tile(
                    theme,
                    icon: museAuth.isAuthenticated
                        ? Icons.verified_user
                        : Icons.auto_awesome_outlined,
                    iconColor:
                        museAuth.isAuthenticated ? Colors.green : null,
                    title: museAuth.isAuthenticated
                        ? (museAuth.email ??
                            museAuth.displayName ??
                            '已订阅 Muse')
                        : 'Muse Code 订阅（Meta）',
                    subtitle: museAuth.isAuthenticated
                        ? '${museAuth.planTier.label} · ${MuseModelCatalog.resolve(museBackend.museModelId).displayName}'
                        : '通过 `muse login` 使用 Everyday Plan+ · 套餐用量',
                    onTap: () => MuseLoginSheet.show(context),
                  ),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _switch(
                          theme,
                          title: 'Muse Code 订阅后端',
                          subtitle:
                              '使用 `muse` CLI + 套餐用量替代 `agy`',
                          value: museBackend.isMuse,
                          onChanged: (v) => ref
                              .read(museBackendProvider.notifier)
                              .setBackend(
                                v
                                    ? AgentBackend.muse
                                    : AgentBackend.antigravity,
                              ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          museBackend.isMuse
                              ? '智能体回合在你的订阅上运行 `muse exec` —— 不消耗 Antigravity API 用量。'
                              : '智能体回合运行 Google Antigravity CLI（`agy`）。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 11.5,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 6),
                        _MuseInstallRow(theme: theme),
                        if (museBackend.isMuse) ...[
                          const SizedBox(height: 6),
                          DropdownButtonFormField<String>(
                            value: museBackend.museModelId,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Muse 模型',
                              isDense: true,
                            ),
                            items: [
                              for (final m in MuseModelCatalog.builtIn)
                                DropdownMenuItem(
                                  value: m.id,
                                  child: Text(m.displayName),
                                ),
                            ],
                            onChanged: (v) {
                              if (v != null) {
                                ref
                                    .read(museBackendProvider.notifier)
                                    .setModel(v);
                              }
                            },
                          ),
                          const SizedBox(height: 6),
                          DropdownButtonFormField<MuseEffort>(
                            value: museBackend.museEffort,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: '思考强度',
                              isDense: true,
                            ),
                            items: [
                              for (final e in MuseEffort.values)
                                DropdownMenuItem(
                                  value: e,
                                  child: Text(e.label),
                                ),
                            ],
                            onChanged: (v) {
                              if (v != null) {
                                ref
                                    .read(museBackendProvider.notifier)
                                    .setEffort(v);
                              }
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            _section(
              'stats spend cost tokens requests analytics backup chats restore export import sessions history json markdown usage quota runtime ssh remote hosts external models phone control safetygate',
              Column(
                children: [
                  _tile(
                    theme,
                    icon: Icons.bar_chart_rounded,
                    title: '统计与花费',
                    subtitle:
                        '总花费（\$）、令牌数、缓存节省与各模型统计',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const StatsPage()),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: Icons.backup_outlined,
                    title: '对话备份与恢复',
                    subtitle:
                        '备份全部对话（.json.gz）、Markdown，并可从文件恢复',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ChatBackupPage(),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: Icons.speed_rounded,
                    title: '用量限制与配额',
                    subtitle:
                        '5h、每周、Gemini Argon/Neon/Carbon/Hydrogen、Claude 与 GPT',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const UsagePage()),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: Icons.memory,
                    title: '本机运行时',
                    subtitle: '安装、日志、安全模式、重置',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const RuntimeSetupPage(),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: Icons.dns_outlined,
                    title: 'SSH 远程主机',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const SshHostsPage(),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: Icons.hub_outlined,
                    title: '外部 /v1 模型',
                    subtitle: '兼容 OpenAI 的接口、Ollama、OpenRouter',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const CustomProvidersPage(),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: Icons.touch_app_outlined,
                    title: '手机操控与安全门',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const PhoneControlPage(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            _section(
              'android permissions dex all files storage notifications microphone accessibility battery',
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Android 权限与三星 DeX',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (perms.isDexMode) _badge(theme, 'DeX 已启用'),
                      ],
                    ),
                  ),
                  _tile(
                    theme,
                    icon: perms.allFilesAccess
                        ? Icons.folder_open
                        : Icons.folder_off_outlined,
                    iconColor:
                        perms.allFilesAccess ? Colors.green : Colors.amber,
                    title: '所有文件访问权限',
                    subtitle: perms.allFilesAccess
                        ? '已授权（${perms.externalStorageRoot}）'
                        : '访问 /storage/emulated/0 与「下载」需要此权限',
                    trailing: FilledButton.tonal(
                      style: _compactBtnStyle,
                      onPressed: () => ref
                          .read(permissionsProvider.notifier)
                          .requestAllFilesAccess(),
                      child: Text(perms.allFilesAccess ? 'Manage' : 'Grant'),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: perms.notifications && perms.microphone
                        ? Icons.check_circle_outline
                        : Icons.mic_none,
                    iconColor: perms.notifications && perms.microphone
                        ? Colors.green
                        : null,
                    title: '通知与麦克风',
                    subtitle:
                        '通知：${perms.notifications ? "已允许" : "已关闭"} · 麦克风：${perms.microphone ? "已允许" : "已关闭"}',
                    trailing: OutlinedButton(
                      style: _compactBtnStyle,
                      onPressed: () => ref
                          .read(permissionsProvider.notifier)
                          .requestRuntimePermissions(),
                      child: const Text('请求'),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: perms.accessibility
                        ? Icons.accessibility_new
                        : Icons.accessibility,
                    iconColor: perms.accessibility ? Colors.green : null,
                    title: '手机操控无障碍',
                    subtitle: perms.accessibility ? '已连接' : '未启用',
                    trailing: OutlinedButton(
                      style: _compactBtnStyle,
                      onPressed: () => ref
                          .read(phoneProvider.notifier)
                          .openAccessibilitySettings(),
                      child: const Text('设置'),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: perms.batteryOptimizationExempt
                        ? Icons.battery_charging_full
                        : Icons.battery_saver_outlined,
                    iconColor: perms.batteryOptimizationExempt
                        ? Colors.green
                        : Colors.amber,
                    title: '后台电池豁免',
                    subtitle: perms.batteryOptimizationExempt
                        ? '不受限制（长回合不会被挂起）'
                        : '建议开启，避免 Android 杀后台',
                    trailing: OutlinedButton(
                      style: _compactBtnStyle,
                      onPressed: () => ref
                          .read(permissionsProvider.notifier)
                          .requestBatteryOptimizationExemption(),
                      child: Text(
                        perms.batteryOptimizationExempt ? 'Manage' : 'Allow',
                      ),
                    ),
                  ),
                ],
              ),
            ),
            _section(
              'appearance theme dark light accent workspace layout haptic wallpaper dynamic color language locale',
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '外观',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<ThemeMode>(
                        showSelectedIcon: false,
                        style: _compactSegStyle,
                        segments: const [
                          ButtonSegment(
                            value: ThemeMode.system,
                            label: Text('跟随系统', maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                          ButtonSegment(
                            value: ThemeMode.light,
                            label: Text('浅色', maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                          ButtonSegment(
                            value: ThemeMode.dark,
                            label: Text('深色', maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                        ],
                        selected: {settings.themeMode},
                        onSelectionChanged: (s) => ref
                            .read(settingsProvider.notifier)
                            .setThemeMode(s.first),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: AgyAccentPreset.values
                          .map(
                            (preset) => ChoiceChip(
                              visualDensity: const VisualDensity(
                                horizontal: -2,
                                vertical: -3,
                              ),
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              labelPadding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              label: Text(
                                preset.label,
                                style: const TextStyle(fontSize: 12),
                              ),
                              selected: settings.accent == preset,
                              avatar: CircleAvatar(
                                backgroundColor: preset.seed,
                                radius: 7,
                              ),
                              onSelected: (_) => ref
                                  .read(settingsProvider.notifier)
                                  .setAccent(preset),
                            ),
                          )
                          .toList(),
                    ),
                    const SizedBox(height: 10),
                    _sectionLabel(theme, '工作区布局模式'),
                    const SizedBox(height: 5),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<DesktopLayoutOverride>(
                        showSelectedIcon: false,
                        style: _compactSegStyle,
                        segments: DesktopLayoutOverride.values
                            .map(
                              (d) => ButtonSegment(
                                value: d,
                                label: Text(
                                  d.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        selected: {settings.desktopLayout},
                        onSelectionChanged: (s) => ref
                            .read(settingsProvider.notifier)
                            .setDesktopLayout(s.first),
                      ),
                    ),
                    const SizedBox(height: 4),
                    _switch(
                      theme,
                      title: '回复完成时振动反馈',
                      subtitle: '智能体完成一回合时轻微振动',
                      value: settings.hapticOnComplete,
                      onChanged: (v) => ref
                          .read(settingsProvider.notifier)
                          .setHapticOnComplete(v),
                    ),
                    _switch(
                      theme,
                      title: '跟随壁纸取色（Android 12+）',
                      subtitle:
                          '跟随壁纸动态调整强调色',
                      value: settings.followWallpaperColor,
                      onChanged: (v) => ref
                          .read(settingsProvider.notifier)
                          .setFollowWallpaperColor(v),
                    ),
                    const SizedBox(height: 6),
                    _sectionLabel(theme, 'App 语言'),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: const [
                        ('en', 'English'),
                        ('id', 'Bahasa Indonesia'),
                        ('zh', '中文'),
                        ('es', 'Español'),
                      ]
                          .map(
                            (item) => ChoiceChip(
                              visualDensity: const VisualDensity(
                                horizontal: -2,
                                vertical: -3,
                              ),
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              labelPadding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              label: Text(
                                item.$2,
                                style: const TextStyle(fontSize: 12),
                              ),
                              selected: settings.localeCode == item.$1,
                              onSelected: (_) => ref
                                  .read(settingsProvider.notifier)
                                  .setLocaleCode(item.$1),
                            ),
                          )
                          .toList(),
                    ),
                  ],
                ),
              ),
            ),
            _section(
              'display performance refresh rate 120hz motion blur thermal hardware',
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '显示与性能',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        _badge(
                          theme,
                          '${perf.snapshot.tier.toUpperCase()} · ${perf.snapshot.maxRefreshHz.round()}Hz',
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<RefreshRateMode>(
                        showSelectedIcon: false,
                        style: _compactSegStyle,
                        segments: RefreshRateMode.values
                            .map(
                              (m) => ButtonSegment(
                                value: m,
                                label: Text(
                                  m.name.toUpperCase(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        selected: {perf.refreshRateMode},
                        onSelectionChanged: (s) => ref
                            .read(performanceProvider.notifier)
                            .setRefreshRateMode(s.first),
                      ),
                    ),
                    const SizedBox(height: 4),
                    _switch(
                      theme,
                      title: '减少动效',
                      subtitle: '关闭页面转场与重动画',
                      value: perf.reduceMotion,
                      onChanged: (v) => ref
                          .read(performanceProvider.notifier)
                          .setReduceMotion(v),
                    ),
                    _switch(
                      theme,
                      title: '减少模糊效果',
                      subtitle: '用纯色界面替代 GPU 模糊',
                      value: perf.reduceBlur,
                      onChanged: (v) => ref
                          .read(performanceProvider.notifier)
                          .setReduceBlur(v),
                    ),
                  ],
                ),
              ),
            ),
            _section(
              'notifications alerts reply approval background',
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '通知与后台提醒',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    _switch(
                      theme,
                      title: '回复完成时通知',
                      value: settings.notifyOnTurnComplete,
                      onChanged: (v) => ref
                          .read(settingsProvider.notifier)
                          .setNotifyOnTurnComplete(v),
                    ),
                    _switch(
                      theme,
                      title: '需要工具确认时通知',
                      value: settings.notifyOnApproval,
                      onChanged: (v) => ref
                          .read(settingsProvider.notifier)
                          .setNotifyOnApproval(v),
                    ),
                    _switch(
                      theme,
                      title: '仅在应用处于后台时通知',
                      value: settings.notifyBackgroundOnly,
                      onChanged: (v) => ref
                          .read(settingsProvider.notifier)
                          .setNotifyBackgroundOnly(v),
                    ),
                    _switch(
                      theme,
                      title: '电量与网络感知的省电策略',
                      subtitle:
                          '电量低（<15%）或使用蜂窝网络时，执行重任务前提醒',
                      value: settings.batteryNetworkPolicyEnabled,
                      onChanged: (v) => ref
                          .read(settingsProvider.notifier)
                          .setBatteryNetworkPolicyEnabled(v),
                    ),
                  ],
                ),
              ),
            ),
            _section(
              'agent permissions preset turbo standard non-workspace file layout software',
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '智能体权限与桌面布局',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<AntigravityPermissionPreset>(
                      value: settings.permissionPreset,
                      isExpanded: true,
                      isDense: true,
                      decoration: const InputDecoration(
                        labelText: '全局权限预设',
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                      items: AntigravityPermissionPreset.values
                          .map(
                            (p) => DropdownMenuItem(
                              value: p,
                              child: Text(
                                '${p.label} — ${p.description}',
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (p) {
                        if (p != null) {
                          ref
                              .read(settingsProvider.notifier)
                              .setPermissionPreset(p);
                        }
                      },
                    ),
                    const SizedBox(height: 4),
                    _switch(
                      theme,
                      title: '允许访问工作区外文件',
                      subtitle:
                          '允许智能体访问 /storage/emulated/0 与外部文件夹',
                      value: settings.allowNonWorkspaceAccess,
                      onChanged: (v) => ref
                          .read(settingsProvider.notifier)
                          .setAllowNonWorkspaceAccess(v),
                    ),
                    const SizedBox(height: 4),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<AntigravityLayoutMode>(
                        showSelectedIcon: false,
                        style: _compactSegStyle,
                        segments: AntigravityLayoutMode.values
                            .map(
                              (l) => ButtonSegment(
                                value: l,
                                label: Text(
                                  l.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        selected: {settings.layoutMode},
                        onSelectionChanged: (s) => ref
                            .read(settingsProvider.notifier)
                            .setLayoutMode(s.first),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _section(
              'battery keep-alive oem samsung xiaomi oppo vivo diagnostics report cli flags',
              Column(
                children: [
                  _tile(
                    theme,
                    icon: Icons.battery_saver_rounded,
                    title: '后台保活指南',
                    subtitle:
                        '电池优化检查与三星/小米/OPPO/vivo 设置',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const BackgroundGuidePage(),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: Icons.bug_report_outlined,
                    title: '诊断包',
                    subtitle:
                        '查看、复制、分享或导出脱敏诊断（.md）',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const DiagnosticsPage(),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: Icons.terminal,
                    title: 'Antigravity CLI 与开关',
                    subtitle: settings.activeAgent.isNotEmpty
                        ? '智能体：${settings.activeAgent} · 管理 mcp、plugin、远程控制'
                        : '管理 mcp、plugin、agent、远程控制与 CLI 开关',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const CliManagerPage(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            _section(
              'updates check release notes changelog whats new version apk install',
              Column(
                children: [
                  _tile(
                    theme,
                    icon: Icons.new_releases_outlined,
                    title: '新功能',
                    subtitle:
                        'v${update.currentVersion} 的亮点与更新日志',
                    onTap: () => _showWhatsNewDialog(
                      context,
                      currentVersion: update.currentVersion,
                      latestNotes: update.latest?.notes,
                      changelogUrl:
                          update.latest?.changelogUrl ?? update.latest?.htmlUrl,
                    ),
                  ),
                  const Divider(height: 1),
                  _tile(
                    theme,
                    icon: Icons.system_update_alt,
                    title: '检查更新',
                    subtitle: update.isDownloading
                        ? '${formatUpdateBytes(update.receivedBytes)} / ${update.effectiveTotalBytes != null ? formatUpdateBytes(update.effectiveTotalBytes!) : "…"} · Data used: ${formatUpdateBytes(update.totalDataUsedBytes)}'
                        : update.latest != null
                            ? (update.hasNewerVersion
                                ? '有可用更新：${update.latest!.tagName}（当前 v${update.currentVersion}）'
                                : '已是最新（v${update.currentVersion}） · 流量：${formatUpdateBytes(update.totalDataUsedBytes)}')
                            : '已安装 v${update.currentVersion} · dwicao/antigravity-go',
                    trailing: update.checking
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh, size: 18),
                    onTap: update.checking
                        ? null
                        : () async {
                            final info = await ref
                                .read(appUpdateProvider.notifier)
                                .checkForUpdates();
                            if (!context.mounted) return;
                            if (info != null) {
                              await UpdateSheet.show(context);
                            } else {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content:
                                      Text('还没有已发布的 GitHub 版本'),
                                ),
                              );
                            }
                          },
                  ),
                  if (update.isDownloading)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          LinearProgressIndicator(value: update.progress),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '${formatUpdateBytes(update.receivedBytes)} / ${update.effectiveTotalBytes != null ? formatUpdateBytes(update.effectiveTotalBytes!) : "…"}${update.progress != null ? " (${(update.progress! * 100).round()}%)" : ""}',
                                  style: theme.textTheme.labelSmall,
                                ),
                              ),
                              OutlinedButton(
                                style: _compactBtnStyle,
                                onPressed: () => ref
                                    .read(appUpdateProvider.notifier)
                                    .cancelUpdate(),
                                child: const Text('取消'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    )
                  else if (update.latest?.arm64ApkUrl != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: update.hasNewerVersion
                                ? FilledButton(
                                    style: _compactBtnStyle,
                                    onPressed: () => UpdateSheet.show(context),
                                    child: Text(
                                      '安装 ${update.latest!.tagName}',
                                    ),
                                  )
                                : OutlinedButton(
                                    style: _compactBtnStyle,
                                    onPressed: () => UpdateSheet.show(context),
                                    child: Text(
                                      '已是最新（${update.latest!.tagName}）',
                                    ),
                                  ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            style: _compactBtnStyle,
                            onPressed: () =>
                                launchUrl(Uri.parse(update.latest!.htmlUrl)),
                            child: const Text('更新说明'),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showWhatsNewDialog(
    BuildContext context, {
    required String currentVersion,
    String? latestNotes,
    String? changelogUrl,
  }) async {
    var notes = latestNotes?.trim() ?? '';
    var versionLabel = currentVersion;
    var url = changelogUrl ??
        'https://github.com/dwicao/antigravity-go/blob/main/CHANGELOG.md';
    if (notes.isEmpty) {
      try {
        final raw = await rootBundle.loadString('assets/version.json');
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          versionLabel = decoded['version']?.toString() ?? versionLabel;
          notes = decoded['releaseNotes']?.toString().trim() ?? '';
          url = decoded['changelogUrl']?.toString() ?? url;
        }
      } catch (_) {
        // Fallback below if asset unavailable in unit tests.
      }
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('v$versionLabel 新功能'),
        content: SingleChildScrollView(
          child: SelectableText(
            notes.isEmpty
                ? '完整更新历史见 CHANGELOG.md。'
                : notes,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => launchUrl(Uri.parse(url)),
            child: const Text('完整更新日志'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

/// Inline on-device `muse` binary status + one-tap install for the Muse
/// subscription section. Full-width layout keeps the 360px viewport test green.
class _MuseInstallRow extends ConsumerWidget {
  const _MuseInstallRow({required this.theme});

  final ThemeData theme;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final install = ref.watch(museInstallProvider);
    final installing = install.phase == 'installing';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          install.installed
              ? 'On-device `muse`${install.museVersion != null ? ' ${install.museVersion}' : ''} ready.'
              : 'On-device `muse` binary: ${install.phase == 'error' ? 'install failed' : 'not installed'}.',
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 11.5,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (installing) ...[
          const SizedBox(height: 6),
          LinearProgressIndicator(value: install.progress),
        ],
        const SizedBox(height: 6),
        FilledButton.tonalIcon(
          onPressed: (installing || install.busy)
              ? null
              : () => ref.read(museInstallProvider.notifier).install(),
          icon: const Icon(Icons.download, size: 18),
          label: Text(
            installing
                ? '正在安装 muse… ${(install.progress * 100).toInt()}%'
                : (install.installed ? '重新安装 `muse`' : '在本机安装 `muse`'),
          ),
        ),
      ],
    );
  }
}
