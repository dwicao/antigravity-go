import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../phone/phone_bridge.dart';
import '../../state/phone_state.dart';

class PhoneControlPage extends ConsumerStatefulWidget {
  const PhoneControlPage({super.key});

  @override
  ConsumerState<PhoneControlPage> createState() => _PhoneControlPageState();
}

class _PhoneControlPageState extends ConsumerState<PhoneControlPage> {
  String? _screenDump;
  String? _gatewayOutput;

  @override
  Widget build(BuildContext context) {
    final phone = ref.watch(phoneProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('手机操控与安全门'),
        actions: [
          IconButton(
            tooltip: '刷新状态',
            onPressed: () => ref.read(phoneProvider.notifier).refresh(),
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
                        phone.status.accessibilityConnected
                            ? Icons.accessibility_new
                            : Icons.warning_amber_rounded,
                        color: phone.status.accessibilityConnected
                            ? Colors.green
                            : Colors.amber,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          phone.status.accessibilityConnected
                              ? '无障碍服务已连接'
                              : '无障碍服务已停用',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      OutlinedButton(
                        onPressed: () => ref
                            .read(phoneProvider.notifier)
                            .openAccessibilitySettings(),
                        child: const Text('Android 设置'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('启用 AI 手机操控'),
                    subtitle: Text(
                      phone.status.mcpPort != null
                          ? '本机手机 MCP 正在监听 127.0.0.1:${phone.status.mcpPort}'
                          : '允许 Antigravity 智能体读取屏幕界面并点击/输入',
                    ),
                    value: phone.status.enabled,
                    onChanged: (v) =>
                        ref.read(phoneProvider.notifier).setEnabled(v),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('严格安全门保护'),
                    subtitle: const Text(
                      '默认拦截银行、支付、密码管理器与系统安全界面',
                    ),
                    value: phone.status.safetyGateStrict,
                    onChanged: (v) =>
                        ref.read(phoneProvider.notifier).setSafetyStrict(v),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.tonalIcon(
                    onPressed: phone.status.accessibilityConnected
                        ? () async {
                            final dump =
                                await PhoneBridge.instance.dumpScreenTree();
                            setState(() => _screenDump = dump);
                          }
                        : null,
                    icon: const Icon(Icons.account_tree_outlined),
                    label: const Text('测试屏幕树检查'),
                  ),
                ],
              ),
            ),
          ),
          if (_screenDump != null && _screenDump!.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SelectableText(
                  _screenDump!,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.devices_other_rounded, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '设备网关与硬件工具',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          phone.status.shizukuAvailable
                              ? 'Shizuku rish 就绪'
                              : '标准用户',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '向 Antigravity 智能体提供 11 个 MCP 工具：屏幕、点击、输入、遥测、通知、剪贴板、手电筒、振动、Toast、浏览器 URL 与 Shizuku rish。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (phone.deviceInfo.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (phone.deviceInfo['battery'] != null)
                          Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              '电量 ${phone.deviceInfo['battery']}%${phone.deviceInfo['charging'] == true ? '（充电中）' : ''}',
                            ),
                          ),
                        if (phone.deviceInfo['network'] != null)
                          Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text('网络：${phone.deviceInfo['network']}'),
                          ),
                        if (phone.deviceInfo['storageFreeMb'] != null)
                          Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              '可用：${phone.deviceInfo['storageFreeMb']} MB',
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () =>
                            ref.read(phoneProvider.notifier).toggleTorch(),
                        icon: Icon(
                          phone.torchOn
                              ? Icons.flashlight_on_rounded
                              : Icons.flashlight_off_rounded,
                          size: 16,
                        ),
                        label: Text(phone.torchOn ? '关闭手电筒' : '打开手电筒'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => PhoneBridge.instance.vibrate(durationMs: 70),
                        icon: const Icon(Icons.vibration, size: 16),
                        label: const Text('振动'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => PhoneBridge.instance.postNotification(
                          title: 'Antigravity Go',
                          message: '手机网关通知检查通过。',
                        ),
                        icon: const Icon(Icons.notifications_active_outlined, size: 16),
                        label: const Text('测试通知'),
                      ),
                      if (phone.status.shizukuAvailable) ...[
                        OutlinedButton.icon(
                          onPressed: () async {
                            final res = await PhoneBridge.instance.shizukuExec('id');
                            if (mounted) {
                              setState(
                                () => _gatewayOutput =
                                    res['output']?.toString() ?? res.toString(),
                              );
                            }
                          },
                          icon: const Icon(Icons.admin_panel_settings_outlined, size: 16),
                          label: const Text('Shizuku 用户 ID'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final res = await PhoneBridge.instance.shizukuLogcat(
                              lines: 80,
                            );
                            if (mounted) {
                              setState(
                                () => _gatewayOutput =
                                    res['output']?.toString() ?? res.toString(),
                              );
                            }
                          },
                          icon: const Icon(Icons.article_outlined, size: 16),
                          label: const Text('日志抓取'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final res =
                                await PhoneBridge.instance.shizukuUiDump();
                            if (mounted) {
                              setState(
                                () => _gatewayOutput =
                                    res['output']?.toString() ?? res.toString(),
                              );
                            }
                          },
                          icon: const Icon(Icons.view_quilt_outlined, size: 16),
                          label: const Text('界面导出'),
                        ),
                      ],
                    ],
                  ),
                  if (_gatewayOutput != null && _gatewayOutput!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SelectableText(
                      _gatewayOutput!,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          // Self-Check Diagnostics Card (adopted from DSH Go)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '手机操控自检',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () =>
                            ref.read(phoneProvider.notifier).runSelfCheck(),
                        icon: const Icon(Icons.fact_check_outlined, size: 16),
                        label: const Text('运行自检'),
                      ),
                    ],
                  ),
                  if (phone.selfCheck != null) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _CheckPill(
                          label: '无障碍',
                          ok: phone.selfCheck!.accessibilityConnected,
                        ),
                        _CheckPill(
                          label: '通知',
                          ok: phone.selfCheck!.notificationsGranted,
                        ),
                        _CheckPill(
                          label: '所有文件存储',
                          ok: phone.selfCheck!.storageGranted,
                        ),
                        _CheckPill(
                          label: '电池不受限制',
                          ok: phone.selfCheck!.batteryOptimizationIgnored,
                        ),
                        _CheckPill(
                          label: 'Shizuku rish',
                          ok: phone.selfCheck!.shizukuAvailable,
                        ),
                        _CheckPill(
                          label: phone.selfCheck!.mcpPort != null
                              ? 'MCP :${phone.selfCheck!.mcpPort}'
                              : 'MCP 回环',
                          ok: phone.selfCheck!.mcpRunning,
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          // Per-App SafetyGate Rules Card (adopted from DSH Go)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '单应用规则',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () => _showAddRuleDialog(context),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加规则'),
                      ),
                    ],
                  ),
                  Text(
                    '按 Android 包名覆盖 SafetyGate（允许、确认或阻止）。敏感密码输入框始终受保护。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (phone.appRules.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    for (final entry in phone.appRules.entries)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(entry.key),
                        subtitle: Text('模式：${entry.value}'),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline, size: 18),
                          tooltip: '移除规则',
                          onPressed: () => ref
                              .read(phoneProvider.notifier)
                              .setAppRule(entry.key, null),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Text(
                  '最近的手机操作',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (phone.actions.isNotEmpty)
                TextButton.icon(
                  onPressed: () =>
                      ref.read(phoneProvider.notifier).clearActionLog(),
                  icon: const Icon(Icons.clear_all, size: 16),
                  label: const Text('清空'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (phone.actions.isEmpty)
            const Card(
              child: ListTile(
                title: Text('还没有记录到手机操控动作'),
              ),
            ),
          for (final a in phone.actions)
            Card(
              child: ListTile(
                leading: Icon(
                  a.allowed ? Icons.check_circle_outline : Icons.block,
                  color: a.allowed ? Colors.green : theme.colorScheme.error,
                ),
                title: Text('${a.action} · ${a.target}'),
                subtitle: Text(
                  '${a.reason} · ${a.timestamp.hour.toString().padLeft(2, '0')}:${a.timestamp.minute.toString().padLeft(2, '0')}:${a.timestamp.second.toString().padLeft(2, '0')}',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _showAddRuleDialog(BuildContext context) async {
    final pkgController = TextEditingController();
    var mode = 'block';
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setStateDialog) => AlertDialog(
          title: const Text('添加单应用安全规则'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: pkgController,
                decoration: const InputDecoration(
                  labelText: '包名或 token',
                  hintText: '例如：com.whatsapp',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: mode,
                decoration: const InputDecoration(labelText: '行为策略'),
                items: const [
                  DropdownMenuItem(value: 'allow', child: Text('允许')),
                  DropdownMenuItem(value: 'confirm', child: Text('确认')),
                  DropdownMenuItem(value: 'block', child: Text('拦截')),
                ],
                onChanged: (v) {
                  if (v != null) setStateDialog(() => mode = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    final pkg = pkgController.text.trim();
    pkgController.dispose();
    if (saved == true && pkg.isNotEmpty && context.mounted) {
      await ref.read(phoneProvider.notifier).setAppRule(pkg, mode);
    }
  }
}

class _CheckPill extends StatelessWidget {
  const _CheckPill({required this.label, required this.ok});

  final String label;
  final bool ok;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Chip(
      visualDensity: VisualDensity.compact,
      avatar: Icon(
        ok ? Icons.check_circle : Icons.error_outline,
        size: 16,
        color: ok ? Colors.green : theme.colorScheme.error,
      ),
      label: Text(label),
    );
  }
}
