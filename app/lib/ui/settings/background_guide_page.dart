import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/performance_state.dart';

/// OEM Background Battery Saver & Keep-Alive Guide adopted from DSH Go.
class BackgroundGuidePage extends ConsumerWidget {
  const BackgroundGuidePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perf = ref.watch(performanceProvider);
    final snap = perf.snapshot;
    final theme = Theme.of(context);

    final oemGuides = <(String, String)>[
      (
        '三星（One UI / DeX）',
        '设置 -> 应用 -> Antigravity Go -> 电池 -> 选「不受限制」。再到 设备维护 -> 电池 -> 后台使用限制 里关闭「使未使用的应用进入休眠」。',
      ),
      (
        '小米 / Redmi / POCO（HyperOS / MIUI）',
        '长按应用图标 -> 应用信息 -> 省电策略 -> 「无限制」。再到 安全 -> 权限 -> 后台自启动 里开启自启动。',
      ),
      (
        'OPPO / 一加 / 真我（ColorOS / OxygenOS）',
        '应用信息 -> 电池用量 -> 打开「允许后台活动」与「允许前台活动」，再在多任务里锁定本应用卡片。',
      ),
      (
        '华为 / 荣耀（EMUI / MagicOS）',
        '设置 -> 电池 -> 应用启动管理 -> 把 Antigravity Go 从「自动管理」改为「手动管理」，并打开自启动、关联启动、后台活动。',
      ),
      (
        'vivo / iQOO（OriginOS / Funtouch）',
        '设置 -> 电池 -> 后台耗电管理 -> Antigravity Go -> 「允许后台高耗电」。',
      ),
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('后台保活指南')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        snap.ignoringBatteryOptimizations
                            ? Icons.verified_user
                            : Icons.battery_alert_rounded,
                        color: snap.ignoringBatteryOptimizations
                            ? Colors.green
                            : theme.colorScheme.error,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          snap.ignoringBatteryOptimizations
                              ? '电池优化：不受限制'
                              : '电池优化可能暂停后台回合',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (snap.manufacturer.isNotEmpty || snap.model.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      '设备：${snap.manufacturer} ${snap.model} · Android SDK ${snap.sdkInt}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: () async {
                          await ref
                              .read(performanceProvider.notifier)
                              .requestIgnoreBatteryOptimizations();
                          await ref
                              .read(performanceProvider.notifier)
                              .refreshSnapshot();
                        },
                        icon: const Icon(Icons.battery_saver_rounded, size: 18),
                        label: const Text('允许无限制电池'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => ref
                            .read(performanceProvider.notifier)
                            .openBatterySettings(),
                        icon: const Icon(Icons.settings_outlined, size: 18),
                        label: const Text('全部电池设置'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          for (final (oem, steps) in oemGuides)
            Card(
              child: ExpansionTile(
                title: Text(
                  oem,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                initiallyExpanded: snap.manufacturer.isNotEmpty &&
                    oem.toLowerCase().contains(snap.manufacturer.toLowerCase()),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                    child: Text(steps),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
