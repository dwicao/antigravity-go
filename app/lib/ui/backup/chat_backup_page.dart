import 'dart:io';

import 'package:agy_client/agy_client.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../state/chat_backup_service.dart';
import '../../state/chat_state.dart';
import '../../state/draft_store.dart';
import '../../state/projects_state.dart';
import '../../state/session_export_helper.dart';
import '../../state/sessions_state.dart';
import '../../state/update_state.dart';

/// Backup & Restore hub for Antigravity Go conversations.
class ChatBackupPage extends ConsumerStatefulWidget {
  const ChatBackupPage({
    super.key,
    this.initialSelectedSessionIds,
    this.backupService,
  });

  /// When provided, opens in "Selected" mode pre-selecting these sessions.
  final Set<String>? initialSelectedSessionIds;

  /// Optional service override for widget tests.
  final ChatBackupService? backupService;

  @override
  ConsumerState<ChatBackupPage> createState() => _ChatBackupPageState();
}

class _ChatBackupPageState extends ConsumerState<ChatBackupPage> {
  late final ChatBackupService _service;
  late bool _allChatsMode;
  late Set<String> _selectedIds;
  bool _includeArchived = true;
  bool _compressed = true;
  bool _includeDraftsAndProjects = true;
  String _sessionFilter = '';

  bool _loadingMeta = true;
  bool _busy = false;
  int _totalStoredMessages = 0;
  DateTime? _lastBackupAt;
  List<ChatBackupSnapshotInfo> _snapshots = const [];

  @override
  void initState() {
    super.initState();
    _service = widget.backupService ?? ChatBackupService.instance;
    final initial = widget.initialSelectedSessionIds;
    if (initial != null && initial.isNotEmpty) {
      _allChatsMode = false;
      _selectedIds = Set<String>.from(initial);
    } else {
      _allChatsMode = true;
      _selectedIds = <String>{};
    }
    Future.microtask(_refreshMeta);
  }

  Future<void> _refreshMeta() async {
    final sessions = ref.read(sessionsProvider).sessions;
    var msgTotal = 0;
    for (final s in sessions) {
      final msgs = await ChatMessageStore.instance.load(s.id);
      msgTotal += msgs.isNotEmpty ? msgs.length : s.messageCount;
    }
    final snapshots = await _service.listLocalSnapshots();
    final lastBackup = await _service.getLastBackupAt();
    if (!mounted) return;
    setState(() {
      _totalStoredMessages = msgTotal;
      _snapshots = snapshots;
      _lastBackupAt = lastBackup;
      _loadingMeta = false;
    });
  }

  String _formatDateTime(DateTime dt) {
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  List<AgySessionSummary> _targetSessions(List<AgySessionSummary> all) {
    if (_allChatsMode) {
      return _includeArchived
          ? all
          : all.where((s) => !s.archived).toList(growable: false);
    }
    return all.where((s) => _selectedIds.contains(s.id)).toList(growable: false);
  }

  Future<ChatBackupBundle?> _buildSelectedBundle() async {
    final sessions = ref.read(sessionsProvider).sessions;
    final targets = _targetSessions(sessions);
    if (targets.isEmpty) {
      _showSnack('至少选择一个要备份的会话。');
      return null;
    }
    final drafts = ref.read(draftStoreProvider);
    final projects = ref.read(projectsProvider).projects;
    final appVersion = ref.read(appUpdateProvider).currentVersion;
    return _service.buildBundle(
      sessions: sessions,
      drafts: drafts,
      projects: projects,
      appVersion: appVersion,
      selectedSessionIds: _allChatsMode ? null : _selectedIds,
      includeArchived: _includeArchived,
      includeDraftsAndProjects: _includeDraftsAndProjects,
    );
  }

  Future<void> _saveLocalSnapshot() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bundle = await _buildSelectedBundle();
      if (bundle == null) return;
      final saved = await _service.saveLocalSnapshot(bundle);
      await _refreshMeta();
      if (!mounted) return;
      if (saved != null) {
        _showSnack(
          '快照已保存（${saved.sessionCount} 个会话、${saved.messageCount} 条消息 · ${ChatBackupService.formatBytes(saved.byteLength)}）',
        );
      } else {
        _showSnack('当前平台没有可用的本地快照目录。');
      }
    } catch (e) {
      _showSnack('快照失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportToDownloads({bool markdown = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bundle = await _buildSelectedBundle();
      if (bundle == null) return;
      final filename = ChatBackupService.suggestedFileName(
        at: bundle.exportedAt,
        compressed: _compressed,
        markdown: markdown,
      );
      String? savedPath;
      if (markdown) {
        final md = bundle.toMarkdownDigest();
        savedPath = await SessionExportHelper.saveTextToDownloads(
          filename: filename,
          content: md,
          mimeType: 'text/markdown',
        );
        if (savedPath == null) {
          await Clipboard.setData(ClipboardData(text: md));
          _showSnack('「下载」目录不可用 —— Markdown 备份已复制到剪贴板。');
          return;
        }
      } else {
        final bytes = bundle.encodeBytes(compressed: _compressed);
        savedPath = await SessionExportHelper.saveBytesToDownloads(
          filename: filename,
          bytes: bytes,
          mimeType: _compressed ? 'application/gzip' : 'application/json',
        );
        if (savedPath == null) {
          if (!_compressed) {
            await Clipboard.setData(
              ClipboardData(text: bundle.toPrettyJsonString()),
            );
            _showSnack('「下载」目录不可用 —— JSON 备份已复制到剪贴板。');
          } else {
            _showSnack('备份没能保存到「下载」目录。');
          }
          return;
        }
      }
      await _service.recordLastBackupAt(bundle.exportedAt);
      await _refreshMeta();
      if (!mounted) return;
      _showSnack(
        '已导出 ${bundle.sessionCount} 个会话（${bundle.totalMessages} 条消息）到 $savedPath',
      );
    } catch (e) {
      _showSnack('导出失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _shareBackupFile({ChatBackupSnapshotInfo? fromSnapshot}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      late final Uint8List bytes;
      late final String filename;
      late final String mimeType;
      late final DateTime at;

      if (fromSnapshot != null) {
        final f = File(fromSnapshot.filePath);
        bytes = await f.readAsBytes();
        filename = fromSnapshot.fileName;
        mimeType = 'application/gzip';
        at = fromSnapshot.createdAt;
      } else {
        final bundle = await _buildSelectedBundle();
        if (bundle == null) return;
        bytes = bundle.encodeBytes(compressed: _compressed);
        filename = ChatBackupService.suggestedFileName(
          at: bundle.exportedAt,
          compressed: _compressed,
        );
        mimeType = _compressed ? 'application/gzip' : 'application/json';
        at = bundle.exportedAt;
      }

      final tmpDir = await getTemporaryDirectory();
      final out = File('${tmpDir.path}/$filename');
      await out.writeAsBytes(bytes, flush: true);
      await _service.recordLastBackupAt(at);
      await _refreshMeta();
      await SharePlus.instance.share(
        ShareParams(
          subject: 'Antigravity Go 聊天备份（$filename）',
          files: [XFile(out.path, mimeType: mimeType, name: filename)],
        ),
      );
    } catch (e) {
      _showSnack('无法分享：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportSnapshotToDownloads(ChatBackupSnapshotInfo snap) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await File(snap.filePath).readAsBytes();
      final savedPath = await SessionExportHelper.saveBytesToDownloads(
        filename: snap.fileName,
        bytes: bytes,
        mimeType: 'application/gzip',
      );
      if (!mounted) return;
      _showSnack(
        savedPath != null
            ? '快照已保存到 $savedPath'
            : '快照没能保存到「下载」目录。',
      );
    } catch (e) {
      _showSnack('保存失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickAndRestoreFile() async {
    if (_busy) return;
    try {
      final picked = await FilePicker.pickFiles(type: FileType.any);
      if (picked.isEmpty) return;
      final file = picked.first;
      final path = file.path;
      final Uint8List bytes = (path != null && path.isNotEmpty)
          ? await File(path).readAsBytes()
          : await file.readAsBytes();
      if (bytes.isEmpty) {
        _showSnack('无法读取所选文件。');
        return;
      }
      final bundle = ChatBackupBundle.decodeBytes(bytes);
      if (!mounted) return;
      await _openRestorePreview(bundle, sourceLabel: file.name);
    } catch (e) {
      _showSnack('备份文件无效：$e');
    }
  }

  Future<void> _pasteAndRestoreJson() async {
    final ctrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('粘贴对话备份 JSON'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: ctrl,
            maxLines: 8,
            decoration: const InputDecoration(
              hintText: '在这里粘贴 .agychats.json 或回放 JSON…',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              final data = await Clipboard.getData(Clipboard.kTextPlain);
              if (data?.text != null) {
                ctrl.text = data!.text!;
              }
            },
            child: const Text('粘贴剪贴板'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('查看'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    try {
      final bundle = ChatBackupBundle.decodeJsonString(raw);
      await _openRestorePreview(bundle, sourceLabel: '粘贴的 JSON');
    } catch (e) {
      _showSnack('JSON 备份无效：$e');
    }
  }

  Future<void> _restoreFromSnapshot(ChatBackupSnapshotInfo snap) async {
    try {
      final bundle = await _service.readSnapshotFile(snap.filePath);
      if (!mounted) return;
      await _openRestorePreview(bundle, sourceLabel: snap.fileName);
    } catch (e) {
      _showSnack('无法读取快照：$e');
    }
  }

  Future<void> _openRestorePreview(
    ChatBackupBundle bundle, {
    required String sourceLabel,
  }) async {
    if (bundle.entries.isEmpty) {
      _showSnack('备份里没有任何会话。');
      return;
    }
    final existingSessions = ref.read(sessionsProvider).sessions;
    final decision = await showDialog<
        ({ChatRestoreConflictMode mode, Set<String> selectedIds})>(
      context: context,
      builder: (_) => _RestorePreviewDialog(
        bundle: bundle,
        existingSessions: existingSessions,
        sourceLabel: sourceLabel,
        formatDateTime: _formatDateTime,
      ),
    );
    if (decision == null || !mounted) return;

    setState(() => _busy = true);
    try {
      final existingProjects = ref.read(projectsProvider).projects;
      final applied = await _service.prepareAndPersistRestore(
        bundle: bundle,
        existingSessions: existingSessions,
        existingProjects: existingProjects,
        mode: decision.mode,
        selectedSessionIds: decision.selectedIds,
      );
      if (!mounted) return;
      await ref
          .read(projectsProvider.notifier)
          .importMissingProjects(applied.missingProjects);
      await ref
          .read(sessionsProvider.notifier)
          .importSessions(applied.upsertedSessions);
      await ref.read(draftStoreProvider.notifier).importDrafts(
            applied.restoredDrafts,
            overwrite: decision.mode == ChatRestoreConflictMode.overwriteExisting,
          );
      final chatNotifier = ref.read(chatProvider.notifier);
      for (final sid in applied.restoredSessionIds) {
        await chatNotifier.reloadSessionIfIdle(sid);
      }
      await _refreshMeta();
      if (!mounted) return;
      final s = applied.summary;
      _showSnack(
        '已恢复 ${s.restoredTotal} 个会话（新增 ${s.newSessions}、更新 ${s.updatedSessions}、复制 ${s.copiedSessions}、跳过 ${s.skippedSessions} · ${s.totalMessagesToWrite} 条消息）',
      );
    } catch (e) {
      _showSnack('恢复失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteSnapshot(ChatBackupSnapshotInfo snap) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除快照？'),
        content: Text('删除 ${snap.fileName}？此操作无法撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await _service.deleteLocalSnapshot(snap);
    await _refreshMeta();
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final sessions = ref.watch(sessionsProvider).sessions;
    final theme = Theme.of(context);
    final activeCount = sessions.where((s) => !s.archived).length;
    final archivedCount = sessions.length - activeCount;
    final targetSessions = _targetSessions(sessions);

    final filteredForPicker = sessions.where((s) {
      if (!_includeArchived && s.archived && !_selectedIds.contains(s.id)) {
        return false;
      }
      final q = _sessionFilter.trim().toLowerCase();
      if (q.isEmpty) return true;
      return s.title.toLowerCase().contains(q) ||
          s.folder.toLowerCase().contains(q) ||
          s.hostName.toLowerCase().contains(q);
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('对话备份与恢复'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _busy ? null : _refreshMeta,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 1. Overview KPIs
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.backup_outlined,
                                size: 19,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '本地对话库',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (_busy)
                                const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: _MiniStat(
                                  label: '对话',
                                  value: '${sessions.length}',
                                  sub: archivedCount > 0
                                      ? '$activeCount 个活跃 · $archivedCount 个归档'
                                      : '$activeCount 个活跃',
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _MiniStat(
                                  label: '消息',
                                  value: _loadingMeta
                                      ? '…'
                                      : '$_totalStoredMessages',
                                  sub: '${_snapshots.length} 个快照',
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _MiniStat(
                                  label: '上次备份',
                                  value: _lastBackupAt == null
                                      ? 'Never'
                                      : _formatDateTime(_lastBackupAt!)
                                          .split(' ')
                                          .first,
                                  sub: _lastBackupAt == null
                                      ? '点击下方「保存」'
                                      : _formatDateTime(_lastBackupAt!)
                                          .split(' ')
                                          .last,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '备份包含完整对话、推理、工具、用量元数据与草稿；API 密钥/令牌会被脱敏。',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 2. Create Backup
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '创建备份',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Text(
                                '已选择 ${targetSessions.length} 个对话',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: SegmentedButton<bool>(
                              showSelectedIcon: false,
                              segments: [
                                const ButtonSegment<bool>(
                                  value: true,
                                  label: Text(
                                    '全部对话',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                ButtonSegment<bool>(
                                  value: false,
                                  label: Text(
                                    '选择（${_selectedIds.length}）',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                              selected: {_allChatsMode},
                              onSelectionChanged: (s) {
                                setState(() => _allChatsMode = s.first);
                              },
                            ),
                          ),
                          if (!_allChatsMode) ...[
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    onChanged: (v) =>
                                        setState(() => _sessionFilter = v),
                                    decoration: const InputDecoration(
                                      isDense: true,
                                      prefixIcon: Icon(Icons.search, size: 18),
                                      hintText: '筛选对话…',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                TextButton(
                                  onPressed: () => setState(() {
                                    _selectedIds = {
                                      for (final s in filteredForPicker) s.id,
                                    };
                                  }),
                                  child: const Text('全部'),
                                ),
                                TextButton(
                                  onPressed: () =>
                                      setState(() => _selectedIds.clear()),
                                  child: const Text('无'),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 210),
                              child: ListView.builder(
                                shrinkWrap: true,
                                itemCount: filteredForPicker.length,
                                itemBuilder: (_, idx) {
                                  final s = filteredForPicker[idx];
                                  final checked = _selectedIds.contains(s.id);
                                  return CheckboxListTile(
                                    dense: true,
                                    visualDensity: VisualDensity.compact,
                                    contentPadding: EdgeInsets.zero,
                                    value: checked,
                                    title: Text(
                                      s.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                    subtitle: Text(
                                      [
                                        '${s.messageCount} 条消息',
                                        if (s.folder.isNotEmpty) s.folder,
                                        if (s.archived) 'Archived',
                                      ].join(' · '),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                    onChanged: (v) => setState(() {
                                      if (v == true) {
                                        _selectedIds.add(s.id);
                                      } else {
                                        _selectedIds.remove(s.id);
                                      }
                                    }),
                                  );
                                },
                              ),
                            ),
                          ],
                          const SizedBox(height: 4),
                          SwitchListTile.adaptive(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              '包含已归档对话',
                              style: TextStyle(fontSize: 13),
                            ),
                            value: _includeArchived,
                            onChanged: (v) =>
                                setState(() => _includeArchived = v),
                          ),
                          SwitchListTile.adaptive(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              '压缩备份（.json.gz）',
                              style: TextStyle(fontSize: 13),
                            ),
                            subtitle: const Text(
                              '把大型编码记录压缩约 80%',
                              style: TextStyle(fontSize: 11),
                            ),
                            value: _compressed,
                            onChanged: (v) => setState(() => _compressed = v),
                          ),
                          SwitchListTile.adaptive(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              '包含草稿与工作区',
                              style: TextStyle(fontSize: 13),
                            ),
                            value: _includeDraftsAndProjects,
                            onChanged: (v) =>
                                setState(() => _includeDraftsAndProjects = v),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.icon(
                                onPressed: _busy ? null : _saveLocalSnapshot,
                                icon: const Icon(Icons.save_outlined, size: 17),
                                label: const Text('保存快照'),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _busy
                                    ? null
                                    : () => _exportToDownloads(markdown: false),
                                icon: const Icon(
                                  Icons.download_outlined,
                                  size: 17,
                                ),
                                label: const Text('保存到下载目录'),
                              ),
                              OutlinedButton.icon(
                                onPressed:
                                    _busy ? null : () => _shareBackupFile(),
                                icon: const Icon(Icons.ios_share, size: 17),
                                label: const Text('分享文件'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _exportToDownloads(markdown: true),
                                icon: const Icon(
                                  Icons.description_outlined,
                                  size: 17,
                                ),
                                label: const Text('导出 Markdown'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 3. Restore Section
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '恢复对话',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '导入 `.agychats.json.gz`、`.json` 或单条对话导出文件，可预览冲突。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed:
                                    _busy ? null : _pickAndRestoreFile,
                                icon: const Icon(
                                  Icons.folder_open_outlined,
                                  size: 17,
                                ),
                                label: const Text('从文件恢复…'),
                              ),
                              OutlinedButton.icon(
                                onPressed:
                                    _busy ? null : _pasteAndRestoreJson,
                                icon: const Icon(
                                  Icons.content_paste_go,
                                  size: 17,
                                ),
                                label: const Text('粘贴 JSON 备份'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 4. Local Snapshots
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '本机快照',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  '${_snapshots.length}',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (_snapshots.isEmpty)
                            Text(
                              '还没有本地快照。点上方「保存快照」即可在本机创建一个即时还原点。',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            )
                          else
                            for (var i = 0; i < _snapshots.length; i++) ...[
                              if (i > 0) const Divider(height: 12),
                              _SnapshotRow(
                                info: _snapshots[i],
                                formattedTime:
                                    _formatDateTime(_snapshots[i].createdAt),
                                busy: _busy,
                                onRestore: () =>
                                    _restoreFromSnapshot(_snapshots[i]),
                                onShare: () => _shareBackupFile(
                                  fromSnapshot: _snapshots[i],
                                ),
                                onDownload: () =>
                                    _exportSnapshotToDownloads(_snapshots[i]),
                                onDelete: () => _deleteSnapshot(_snapshots[i]),
                              ),
                            ],
                        ],
                      ),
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

class _MiniStat extends StatelessWidget {
  const _MiniStat({
    required this.label,
    required this.value,
    required this.sub,
  });

  final String label;
  final String value;
  final String sub;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withOpacity(0.45),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
              fontSize: 16,
            ),
          ),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              fontSize: 10.5,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _SnapshotRow extends StatelessWidget {
  const _SnapshotRow({
    required this.info,
    required this.formattedTime,
    required this.busy,
    required this.onRestore,
    required this.onShare,
    required this.onDownload,
    required this.onDelete,
  });

  final ChatBackupSnapshotInfo info;
  final String formattedTime;
  final bool busy;
  final VoidCallback onRestore;
  final VoidCallback onShare;
  final VoidCallback onDownload;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                formattedTime,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontSize: 13.5,
                ),
              ),
              Text(
                '${info.sessionCount} 个会话 · ${info.messageCount} 条消息 · ${ChatBackupService.formatBytes(info.byteLength)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 11.5,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        FilledButton.tonal(
          style: FilledButton.styleFrom(
            visualDensity: VisualDensity.compact,
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: busy ? null : onRestore,
          child: const Text('恢复', style: TextStyle(fontSize: 12)),
        ),
        PopupMenuButton<String>(
          padding: EdgeInsets.zero,
          iconSize: 18,
          onSelected: (v) {
            switch (v) {
              case 'download':
                onDownload();
              case 'share':
                onShare();
              case 'delete':
                onDelete();
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'download', child: Text('保存到下载目录')),
            PopupMenuItem(value: 'share', child: Text('分享文件')),
            PopupMenuItem(value: 'delete', child: Text('删除快照')),
          ],
        ),
      ],
    );
  }
}

class _RestorePreviewDialog extends StatefulWidget {
  const _RestorePreviewDialog({
    required this.bundle,
    required this.existingSessions,
    required this.sourceLabel,
    required this.formatDateTime,
  });

  final ChatBackupBundle bundle;
  final List<AgySessionSummary> existingSessions;
  final String sourceLabel;
  final String Function(DateTime) formatDateTime;

  @override
  State<_RestorePreviewDialog> createState() => _RestorePreviewDialogState();
}

class _RestorePreviewDialogState extends State<_RestorePreviewDialog> {
  ChatRestoreConflictMode _mode = ChatRestoreConflictMode.mergeKeepNewer;
  late Set<String> _selectedIds;

  @override
  void initState() {
    super.initState();
    _selectedIds = {for (final e in widget.bundle.entries) e.session.id};
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final existingIds = {for (final s in widget.existingSessions) s.id};
    final plan = ChatBackupService.previewRestorePlan(
      bundle: widget.bundle,
      existingSessions: widget.existingSessions,
      mode: _mode,
      selectedSessionIds: _selectedIds,
    );

    return AlertDialog(
      title: const Text('恢复预览'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.sourceLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '导出于 ${widget.formatDateTime(widget.bundle.exportedAt)} · v${widget.bundle.appVersion} · ${widget.bundle.sessionCount} 个会话 · ${widget.bundle.totalMessages} 条消息',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<ChatRestoreConflictMode>(
                value: _mode,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: '若对话已存在',
                ),
                items: ChatRestoreConflictMode.values
                    .map(
                      (m) => DropdownMenuItem(
                        value: m,
                        child: Text(
                          m.label,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _mode = v);
                },
              ),
              const SizedBox(height: 4),
              Text(
                _mode.description,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color:
                      theme.colorScheme.secondaryContainer.withOpacity(0.55),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '新增 ${plan.newSessions} · 更新 ${plan.updatedSessions} · 复制 ${plan.copiedSessions} · 跳过 ${plan.skippedSessions}（共 ${plan.totalMessagesToWrite} 条消息）',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '备份中的会话（${_selectedIds.length}/${widget.bundle.entries.length}）',
                      style: theme.textTheme.labelMedium,
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      _selectedIds = {
                        for (final e in widget.bundle.entries) e.session.id,
                      };
                    }),
                    child: const Text('全部'),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _selectedIds.clear()),
                    child: const Text('无'),
                  ),
                ],
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 190),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: widget.bundle.entries.length,
                  itemBuilder: (_, idx) {
                    final e = widget.bundle.entries[idx];
                    final exists = existingIds.contains(e.session.id);
                    return CheckboxListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      contentPadding: EdgeInsets.zero,
                      value: _selectedIds.contains(e.session.id),
                      title: Text(
                        e.session.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      subtitle: Text(
                        '${e.messages.length} 条消息 · ${exists ? "本地已存在" : "新增"}',
                        style: const TextStyle(fontSize: 11),
                      ),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          _selectedIds.add(e.session.id);
                        } else {
                          _selectedIds.remove(e.session.id);
                        }
                      }),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _selectedIds.isEmpty || plan.restoredTotal == 0
              ? null
              : () => Navigator.of(context).pop((
                    mode: _mode,
                    selectedIds: Set<String>.from(_selectedIds),
                  )),
          child: Text('恢复（${plan.restoredTotal}）'),
        ),
      ],
    );
  }
}
