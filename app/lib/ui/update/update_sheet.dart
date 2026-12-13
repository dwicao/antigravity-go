import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../state/update_state.dart';
import '../../theme/app_theme.dart';
import '../../update/update_service.dart';
import '../chat/render/agy_markdown.dart';

/// In-app APK update sheet modeled on `dsh-Go`'s `UpdateSheet`:
/// shows progress bar (`%`), `received / total` bytes, speed, total update
/// data used, and a Cancel button during active downloads.
class UpdateSheet extends ConsumerWidget {
  const UpdateSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const UpdateSheet(),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(appUpdateProvider);
    final notifier = ref.read(appUpdateProvider.notifier);
    final theme = Theme.of(context);
    final semantic = AgySemanticColors.of(context);
    final release = update.latest;
    final total = update.effectiveTotalBytes;
    final pct = update.progress != null
        ? (update.progress! * 100).round().clamp(0, 100)
        : null;

    final phaseLabel = switch (update.phase) {
      UpdateTransferPhase.downloading => '正在下载 APK…',
      UpdateTransferPhase.verifying => '正在校验 SHA-256…',
      UpdateTransferPhase.installing => '正在启动 Android 安装器…',
      UpdateTransferPhase.cancelled => '下载已取消',
      UpdateTransferPhase.failed => '更新失败',
      UpdateTransferPhase.idle => release == null
          ? '已安装 v${update.currentVersion}'
          : update.hasNewerVersion
              ? '有可用更新：${release.tagName}（当前 v${update.currentVersion}）'
              : '已是最新版本（v${update.currentVersion}）',
    };

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.system_update_alt,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    release != null
                        ? 'Antigravity Go ${release.tagName}'
                        : 'App 更新',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (update.checking)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  IconButton(
                    tooltip: '重新检查',
                    onPressed: notifier.checkForUpdates,
                    icon: const Icon(Icons.refresh, size: 18),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              total != null
                  ? '$phaseLabel · ${formatUpdateBytes(total)}'
                  : phaseLabel,
              style: theme.textTheme.bodySmall?.copyWith(
                color: semantic.textSecondary,
              ),
            ),
            const SizedBox(height: 12),

            // Progress Bar + Received vs Total + Total Data Used
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withOpacity(0.5),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (update.isDownloading || update.receivedBytes > 0) ...[
                    LinearProgressIndicator(
                      value: update.phase == UpdateTransferPhase.verifying ||
                              update.phase == UpdateTransferPhase.installing
                          ? 1.0
                          : update.progress,
                      minHeight: 7,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            total != null
                                ? '${formatUpdateBytes(update.receivedBytes)} / ${formatUpdateBytes(total)}'
                                : '已下载 ${formatUpdateBytes(update.receivedBytes)}',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (pct != null)
                          Text(
                            '$pct%',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                      ],
                    ),
                    if (update.speedBps > 0) ...[
                      const SizedBox(height: 2),
                      Text(
                        '速度：${formatUpdateBytes(update.speedBps)}/s',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: semantic.textTertiary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                  ],
                  Row(
                    children: [
                      Icon(
                        Icons.data_usage_outlined,
                        size: 14,
                        color: semantic.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '更新累计流量：${formatUpdateBytes(update.totalDataUsedBytes)}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: semantic.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (update.needsInstallPermission) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '安装 APK 前请先允许“安装未知应用”权限。',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.tertiary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () async {
                            await UpdateService.instance
                                .openInstallUnknownAppsSettings();
                            await notifier.refreshInstallPermission();
                          },
                          child: const Text('授权'),
                        ),
                      ],
                    ),
                  ],
                  if (update.errorMessage != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      update.errorMessage!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),

            if (release?.notes != null && release!.notes!.trim().isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                '更新说明（${release.tagName}）',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: semantic.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: theme.colorScheme.outlineVariant.withOpacity(0.4),
                    ),
                  ),
                  child: SingleChildScrollView(
                    child: AgyMarkdown(text: release.notes!.trim()),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),

            Row(
              children: [
                if (update.isDownloading)
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: notifier.cancelUpdate,
                      icon: const Icon(Icons.close),
                      label: const Text('取消更新'),
                    ),
                  )
                else ...[
                  Expanded(
                    child: update.hasNewerVersion || release == null
                        ? FilledButton.icon(
                            onPressed: release?.arm64ApkUrl != null
                                ? notifier.startUpdate
                                : null,
                            icon: const Icon(Icons.download_rounded),
                            label: Text(
                              release != null
                                  ? (update.phase ==
                                              UpdateTransferPhase.cancelled ||
                                          update.phase ==
                                              UpdateTransferPhase.failed
                                      ? '重试 ${release.tagName}'
                                      : '下载并安装 ${release.tagName}')
                                  : '没有可用的 APK',
                            ),
                          )
                        : OutlinedButton.icon(
                            onPressed: release.arm64ApkUrl != null
                                ? notifier.startUpdate
                                : null,
                            icon: const Icon(Icons.check_circle_outline),
                            label: Text('已是最新 · 重新安装 ${release.tagName}'),
                          ),
                  ),
                  if (release != null) ...[
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: () => launchUrl(
                        Uri.parse(release.changelogUrl ?? release.htmlUrl),
                      ),
                      child: const Text('更新日志'),
                    ),
                  ],
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
