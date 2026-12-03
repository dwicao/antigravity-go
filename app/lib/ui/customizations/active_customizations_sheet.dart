import 'dart:convert';
import 'dart:io';

import 'package:agy_client/agy_client.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../runtime/runtime_bridge.dart';
import '../../state/customizations_state.dart';
import '../../theme/app_theme.dart';
import 'customizations_page.dart';

/// Opens Android file picker to load/import any `SKILL.md` (or `.md`) file
/// into Project (`.agents/skills`) or Global (`~/.gemini/skills`) and optionally
/// pins it active so its full instructions are strictly obeyed on every turn.
Future<bool> pickAndImportSkillFile(
  BuildContext context,
  WidgetRef ref, {
  String? workspacePath,
  bool defaultPin = true,
}) async {
  List<PlatformFile> pickedFiles = const [];
  try {
    pickedFiles = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['md', 'markdown', 'txt'],
    );
  } catch (_) {
    try {
      pickedFiles = await FilePicker.pickFiles(type: FileType.any);
    } catch (_) {
      pickedFiles = const [];
    }
  }
  if (pickedFiles.isEmpty) return false;
  final pickedFile = pickedFiles.first;
  final filePath = pickedFile.path ?? pickedFile.name;
  if (filePath.trim().isEmpty) return false;

  String raw = '';
  if (pickedFile.path != null && pickedFile.path!.trim().isNotEmpty) {
    try {
      final f = File(pickedFile.path!);
      if (await f.exists()) {
        raw = await f.readAsString();
      }
    } catch (_) {}
    if (raw.trim().isEmpty) {
      try {
        raw = await RuntimeBridge.instance.readWorkspaceFile(pickedFile.path!);
      } catch (_) {}
    }
  }
  if (raw.trim().isEmpty) {
    try {
      final bytes = await pickedFile.readAsBytes();
      if (bytes.isNotEmpty) {
        raw = utf8.decode(bytes, allowMalformed: true);
      }
    } catch (_) {}
  }
  if (raw.trim().isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not read the selected SKILL.md file.'),
        ),
      );
    }
    return false;
  }

  final preview = AgentCustomizationHelper.parseImportedSkillFile(
    raw,
    filePath: filePath,
  );
  if (!context.mounted) return false;

  var scope = 'Project';
  var pinActive = defaultPin;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        title: const Text('Load SKILL.md'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                preview.name,
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 4),
              Text(
                preview.description,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'Project', label: Text('Project')),
                  ButtonSegment(value: 'Global', label: Text('Global')),
                ],
                selected: {scope},
                onSelectionChanged: (s) =>
                    setDialogState(() => scope = s.first),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: pinActive,
                title: const Text('Pin active in chat'),
                subtitle: const Text(
                  'Always inject full SKILL.md instructions on every turn',
                ),
                onChanged: (v) =>
                    setDialogState(() => pinActive = v ?? defaultPin),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('Load Skill'),
          ),
        ],
      ),
    ),
  );
  if (confirmed != true || !context.mounted) return false;

  final imported = await ref
      .read(customizationsProvider.notifier)
      .importSkillFromFile(
        filePath,
        scope: scope,
        cwd: workspacePath,
        rawContent: raw,
      );
  if (imported == null) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to import SKILL.md')),
      );
    }
    return false;
  }
  if (pinActive) {
    ref.read(pinnedSkillsProvider.notifier).pin(imported.slug);
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          pinActive
              ? 'Loaded & pinned SKILL.md: ${imported.name}'
              : 'Loaded SKILL.md: ${imported.name}',
        ),
      ),
    );
  }
  return true;
}

/// Interactive bottom sheet showing active `AGENTS.md` / `CLAUDE.md` rules,
/// pinned/discovered `SKILL.md` skills, and a 1-tap `Load SKILL.md` button.
Future<void> showActiveCustomizationsSheet(
  BuildContext context, {
  String? workspacePath,
  ValueChanged<String>? onInsertSlashCommand,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _ActiveCustomizationsSheetBody(
      workspacePath: workspacePath,
      onInsertSlashCommand: onInsertSlashCommand,
    ),
  );
}

class _ActiveCustomizationsSheetBody extends ConsumerStatefulWidget {
  const _ActiveCustomizationsSheetBody({
    this.workspacePath,
    this.onInsertSlashCommand,
  });

  final String? workspacePath;
  final ValueChanged<String>? onInsertSlashCommand;

  @override
  ConsumerState<_ActiveCustomizationsSheetBody> createState() =>
      _ActiveCustomizationsSheetBodyState();
}

class _ActiveCustomizationsSheetBodyState
    extends ConsumerState<_ActiveCustomizationsSheetBody> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      final ws = widget.workspacePath ?? '';
      if (ws.isNotEmpty) {
        ref.read(customizationsProvider.notifier).ensureForWorkspace(ws);
      } else {
        ref.read(customizationsProvider.notifier).refresh();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AgySemanticColors.of(context);
    final items = ref.watch(customizationsProvider);
    final pinned = ref.watch(pinnedSkillsProvider);

    final activeRules = AgentCustomizationHelper.activeRuleItems(items);
    final skills = AgentCustomizationHelper.enabledSkillItems(items);
    final sortedSkills = [...skills]..sort((a, b) {
        final aPin = pinned.contains(SkillFrontmatter.sanitizeSlug(a.name));
        final bPin = pinned.contains(SkillFrontmatter.sanitizeSlug(b.name));
        if (aPin != bPin) return aPin ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.65,
      minChildSize: 0.4,
      maxChildSize: 0.9,
      builder: (ctx, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Row(
              children: [
                Icon(
                  Icons.psychology_rounded,
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'AGENTS.md & SKILL.md',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: () => pickAndImportSkillFile(
                    context,
                    ref,
                    workspacePath: widget.workspacePath,
                  ),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                  icon: const Icon(Icons.upload_file_rounded, size: 16),
                  label: const Text('Load SKILL.md'),
                ),
                IconButton(
                  tooltip: 'Manage all customizations',
                  onPressed: () {
                    Navigator.of(context).pop();
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const CustomizationsPage(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.tune_rounded, size: 20),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
              children: [
                Row(
                  children: [
                    Text(
                      'Active Rules (${activeRules.length})',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: semantic.textSecondary,
                      ),
                    ),
                    const Spacer(),
                    if (activeRules.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: semantic.success.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'Auto-enforced',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: semantic.success,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                if (activeRules.isEmpty)
                  Card(
                    margin: EdgeInsets.zero,
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.info_outline_rounded, size: 18),
                      title: const Text('No project AGENTS.md / CLAUDE.md found'),
                      subtitle: const Text(
                        'Tap Manage to create AGENTS.md for this workspace',
                      ),
                      onTap: () {
                        Navigator.of(context).pop();
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const CustomizationsPage(),
                          ),
                        );
                      },
                    ),
                  )
                else
                  for (final r in activeRules)
                    Card(
                      margin: const EdgeInsets.only(bottom: 6),
                      child: ListTile(
                        dense: true,
                        leading: Icon(
                          Icons.verified_outlined,
                          size: 18,
                          color: semantic.success,
                        ),
                        title: Text(
                          AgentCustomizationHelper.shortRuleDisplayName(r),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          '${r.scope} · ${r.pathOrCommand}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: semantic.textSecondary,
                          ),
                        ),
                      ),
                    ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Skills (${sortedSkills.length}) · ${pinned.length} pinned',
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: semantic.textSecondary,
                        ),
                      ),
                    ),
                    if (pinned.isNotEmpty)
                      TextButton(
                        onPressed: () =>
                            ref.read(pinnedSkillsProvider.notifier).clear(),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        child: const Text('Unpin all'),
                      ),
                  ],
                ),
                Text(
                  'Pin a skill to force-inject its full SKILL.md instructions on every turn.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: semantic.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                if (sortedSkills.isEmpty)
                  Card(
                    margin: EdgeInsets.zero,
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.upload_file_rounded, size: 18),
                      title: const Text('No SKILL.md files loaded yet'),
                      subtitle: const Text(
                        'Tap "Load SKILL.md" above to import from phone storage',
                      ),
                      onTap: () => pickAndImportSkillFile(
                        context,
                        ref,
                        workspacePath: widget.workspacePath,
                      ),
                    ),
                  )
                else
                  for (final s in sortedSkills) ...[
                    Builder(
                      builder: (_) {
                        final slug = SkillFrontmatter.sanitizeSlug(s.name);
                        final isPinned = pinned.contains(slug);
                        return Card(
                          margin: const EdgeInsets.only(bottom: 6),
                          color: isPinned
                              ? theme.colorScheme.primaryContainer
                                  .withOpacity(0.35)
                              : null,
                          child: ListTile(
                            dense: true,
                            contentPadding:
                                const EdgeInsets.fromLTRB(12, 2, 6, 2),
                            leading: Icon(
                              isPinned
                                  ? Icons.push_pin_rounded
                                  : Icons.psychology_outlined,
                              size: 18,
                              color: isPinned
                                  ? theme.colorScheme.primary
                                  : semantic.textSecondary,
                            ),
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    s.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme
                                        .colorScheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    s.scope,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      fontSize: 10,
                                      color: semantic.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            subtitle: Text(
                              s.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: semantic.textSecondary,
                              ),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (widget.onInsertSlashCommand != null)
                                  IconButton(
                                    tooltip: 'Invoke /$slug once',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.play_arrow_rounded,
                                        size: 18),
                                    onPressed: () {
                                      Navigator.of(context).pop();
                                      widget.onInsertSlashCommand!('/$slug ');
                                    },
                                  ),
                                Switch.adaptive(
                                  value: isPinned,
                                  onChanged: (_) => ref
                                      .read(pinnedSkillsProvider.notifier)
                                      .toggle(slug),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
