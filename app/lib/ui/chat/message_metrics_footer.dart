import 'package:agy_client/agy_client.dart';
import 'package:flutter/material.dart';

import '../../state/chat_state.dart';
import '../../theme/app_theme.dart';
import '../customizations/customizations_page.dart';
import '../usage/usage_page.dart';

const _monthAbbr = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String formatChatTimestamp(DateTime dt) {
  final local = dt.toLocal();
  final m = _monthAbbr[(local.month - 1).clamp(0, 11)];
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '$m ${local.day}, $hh:$mm';
}

String formatDurationSeconds(double seconds) {
  if (seconds < 10) return '${seconds.toStringAsFixed(1)}s';
  final rounded = seconds.round();
  if (rounded < 60) return '${rounded}s';
  final mins = rounded ~/ 60;
  final rem = rounded % 60;
  if (mins < 60) return '${mins}m ${rem}s';
  final hrs = mins ~/ 60;
  return '${hrs}h ${mins % 60}m';
}

String formatTokenCount(int count) {
  if (count < 1000) return '$count';
  final s = count.toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) {
      buf.write(',');
    }
    buf.write(s[i]);
  }
  return buf.toString();
}

class MessageMetricsFooter extends StatelessWidget {
  const MessageMetricsFooter({super.key, required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AgySemanticColors.of(context);
    final usage = message.usage;
    final items = <({IconData icon, String label})>[];

    if (usage != null && usage.totalTokens > 0) {
      final parts = <String>[];
      if (usage.inputTokens > 0) {
        parts.add('${formatTokenCount(usage.inputTokens)} in');
      }
      if (usage.outputTokens > 0) {
        parts.add('${formatTokenCount(usage.outputTokens)} out');
      }
      if (usage.thinkingTokens > 0) {
        parts.add('${formatTokenCount(usage.thinkingTokens)} think');
      }
      if (usage.cacheReadTokens > 0) {
        parts.add('${formatTokenCount(usage.cacheReadTokens)} cache');
      }
      final detail = parts.isNotEmpty ? ' (${parts.join(' · ')})' : '';
      items.add((
        icon: Icons.toll_outlined,
        label: '${formatTokenCount(usage.totalTokens)} tok$detail',
      ));
      final cacheDenom = usage.inputTokens + usage.cacheReadTokens;
      if (usage.cacheReadTokens > 0 && cacheDenom > 0) {
        final hitPct = ((usage.cacheReadTokens / cacheDenom) * 100).round();
        items.add((
          icon: Icons.cached_rounded,
          label: '$hitPct% hit',
        ));
      }
      final estUsd = ModelPricingCatalog.estimateTurnCostUsd(
        message.modelId ?? '',
        usage,
      );
      items.add((
        icon: Icons.attach_money_rounded,
        label: ModelPricingCatalog.formatUsd(estUsd),
      ));
    } else {
      final estChars =
          message.text.trim().length + message.thoughts.trim().length;
      if (estChars > 0) {
        final estTok = (estChars * 0.35).round().clamp(1, 9999999);
        items.add((
          icon: Icons.toll_outlined,
          label: '~${formatTokenCount(estTok)} tok (est.)',
        ));
      }
    }

    if (message.tokensPerSecond != null && message.tokensPerSecond! > 0.1) {
      items.add((
        icon: Icons.bolt_outlined,
        label: '${message.tokensPerSecond!.toStringAsFixed(1)} tok/s',
      ));
    }

    if (message.durationSeconds != null && message.durationSeconds! > 0) {
      items.add((
        icon: Icons.timer_outlined,
        label: formatDurationSeconds(message.durationSeconds!),
      ));
    }

    items.add((
      icon: Icons.schedule_outlined,
      label: formatChatTimestamp(message.completedAt ?? message.createdAt),
    ));

    if (message.modelId != null && message.modelId!.isNotEmpty) {
      final model = AgyModelCatalog.resolve(message.modelId!);
      final effortLabel = model.supportsEffort &&
              message.reasoningEffort != null &&
              message.reasoningEffort!.isNotEmpty
          ? ' - ${ReasoningEffort.fromString(message.reasoningEffort!).label}'
          : '';
      items.add((
        icon: Icons.auto_awesome_outlined,
        label: '${model.displayName}$effortLabel',
      ));
    }

    final textStyle = theme.textTheme.labelSmall?.copyWith(
      fontSize: 11,
      color: semantic.textTertiary,
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.only(top: 6),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: theme.colorScheme.outlineVariant.withOpacity(0.35),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: items
                .map(
                  (item) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(item.icon, size: 12, color: semantic.textTertiary),
                      const SizedBox(width: 4),
                      Text(item.label, style: textStyle),
                    ],
                  ),
                )
                .toList(),
          ),
          if (message.appliedRules.isNotEmpty ||
              message.appliedSkills.isNotEmpty) ...[
            const SizedBox(height: 6),
            _AppliedCustomizationsRow(
              rules: message.appliedRules,
              skills: message.appliedSkills,
            ),
          ],
          if (message.quotaSummary != null) ...[
            const SizedBox(height: 6),
            _TurnQuotaLimitLine(summary: message.quotaSummary!),
          ],
        ],
      ),
    );
  }
}

class _AppliedCustomizationsRow extends StatelessWidget {
  const _AppliedCustomizationsRow({
    required this.rules,
    required this.skills,
  });

  final List<String> rules;
  final List<String> skills;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AgySemanticColors.of(context);

    Widget badge({
      required IconData icon,
      required String label,
      required Color accent,
    }) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
        decoration: BoxDecoration(
          color: accent.withOpacity(0.11),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: accent.withOpacity(0.32)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11.5, color: accent),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: semantic.textPrimary,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final ruleLabel = rules.length <= 2
        ? rules.join(' · ')
        : '${rules.first} +${rules.length - 1}';

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const CustomizationsPage()),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          if (rules.isNotEmpty)
            badge(
              icon: Icons.verified_outlined,
              label: ruleLabel,
              accent: semantic.success,
            ),
          for (final s in skills)
            badge(
              icon: Icons.psychology_rounded,
              label: 'SKILL: $s',
              accent: theme.colorScheme.primary,
            ),
        ],
      ),
    );
  }
}

class _TurnQuotaLimitLine extends StatelessWidget {
  const _TurnQuotaLimitLine({required this.summary});

  final TurnQuotaSummary summary;

  Color _pctColor(BuildContext context, double? pct) {
    final theme = Theme.of(context);
    final semantic = AgySemanticColors.of(context);
    if (pct == null) return semantic.textSecondary;
    if (pct < 15) return theme.colorScheme.error;
    if (pct < 40) return semantic.warning;
    return semantic.success;
  }

  Widget _metricPill(
    BuildContext context, {
    required String label,
    required Color dotColor,
  }) {
    final theme = Theme.of(context);
    final semantic = AgySemanticColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: dotColor.withOpacity(0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: semantic.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AgySemanticColors.of(context);
    final reset = summary.fiveHourResetAt != null
        ? formatResetCountdown(summary.fiveHourResetAt!)
        : (summary.fiveHourResetText?.trim().isNotEmpty == true
            ? summary.fiveHourResetText!.trim()
            : (summary.weeklyResetAt != null
                ? formatResetCountdown(summary.weeklyResetAt!)
                : summary.weeklyResetText?.trim()));
    final pctForColor =
        summary.fiveHourRemainingPct ?? summary.weeklyRemainingPct;
    final accent = _pctColor(context, pctForColor);
    final hasAccount =
        summary.accountLabel != null && summary.accountLabel!.isNotEmpty;

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const UsagePage()),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: BoxDecoration(
          color: accent.withOpacity(0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: accent.withOpacity(0.28)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.speed_rounded, size: 13, color: accent),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    'Limits · ${summary.groupLabel}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: semantic.textPrimary,
                    ),
                  ),
                ),
                if (hasAccount) ...[
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 130),
                    child: Text(
                      summary.accountLabel!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 10.5,
                        color: semantic.textSecondary,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 2),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 14,
                  color: semantic.textSecondary,
                ),
              ],
            ),
            const SizedBox(height: 5),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (summary.fiveHourRemainingPct != null)
                  _metricPill(
                    context,
                    label:
                        '5h ${formatQuotaPct(summary.fiveHourRemainingPct!)} left',
                    dotColor: _pctColor(context, summary.fiveHourRemainingPct),
                  ),
                if (summary.weeklyRemainingPct != null)
                  _metricPill(
                    context,
                    label:
                        '7d ${formatQuotaPct(summary.weeklyRemainingPct!)} left',
                    dotColor: _pctColor(context, summary.weeklyRemainingPct),
                  ),
                if (summary.aiCreditsRemaining != null &&
                    summary.aiCreditsRemaining! > 0)
                  _metricPill(
                    context,
                    label: '${summary.aiCreditsRemaining!.toStringAsFixed(0)} cr',
                    dotColor: theme.colorScheme.primary,
                  ),
                if (reset != null && reset.isNotEmpty)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.schedule_rounded,
                        size: 11.5,
                        color: semantic.textSecondary,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        'Reset $reset',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: semantic.textSecondary,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
