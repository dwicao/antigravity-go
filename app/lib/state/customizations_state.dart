import 'dart:async';
import 'dart:io';

import 'package:agy_client/agy_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../runtime/runtime_bridge.dart';
import 'projects_state.dart';
import 'runtime_state.dart';

const _kPinnedSkillsKey = 'agy_pinned_skills_v1';

final pinnedSkillsProvider =
    NotifierProvider<PinnedSkillsNotifier, Set<String>>(
  PinnedSkillsNotifier.new,
);

/// Tracks `SKILL.md` skills explicitly pinned/activated by the user so their
/// full instructions are injected into every chat turn with mandatory priority.
class PinnedSkillsNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    Future.microtask(_load);
    return const <String>{};
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_kPinnedSkillsKey);
      if (!ref.mounted || saved == null) return;
      state = saved
          .map(SkillFrontmatter.sanitizeSlug)
          .where((s) => s.isNotEmpty)
          .toSet();
    } catch (_) {}
  }

  Future<void> _persist(Set<String> next) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kPinnedSkillsKey, next.toList()..sort());
    } catch (_) {}
  }

  void toggle(String skillName) {
    final slug = SkillFrontmatter.sanitizeSlug(skillName);
    if (slug.isEmpty) return;
    final next = {...state};
    if (!next.add(slug)) {
      next.remove(slug);
    }
    state = next;
    unawaited(_persist(next));
  }

  void pin(String skillName) {
    final slug = SkillFrontmatter.sanitizeSlug(skillName);
    if (slug.isEmpty || state.contains(slug)) return;
    final next = {...state, slug};
    state = next;
    unawaited(_persist(next));
  }

  void unpin(String skillName) {
    final slug = SkillFrontmatter.sanitizeSlug(skillName);
    if (!state.contains(slug)) return;
    final next = {...state}..remove(slug);
    state = next;
    unawaited(_persist(next));
  }

  void clear() {
    if (state.isEmpty) return;
    state = const <String>{};
    unawaited(_persist(const <String>{}));
  }
}

final customizationsProvider =
    NotifierProvider<CustomizationsNotifier, List<CustomizationItem>>(
  CustomizationsNotifier.new,
);

class CustomizationsNotifier extends Notifier<List<CustomizationItem>> {
  String? _lastRefreshedCwd;
  DateTime? _lastRefreshedAt;
  Future<void>? _inFlightRefresh;

  @override
  List<CustomizationItem> build() {
    ref.listen(
      projectsProvider.select((p) => p.activeProjectId),
      (_, _) => Future.microtask(refresh),
    );
    Future.microtask(refresh);
    return const [];
  }

  String _resolveCwd() {
    final projDir = ref.read(projectsProvider).activeProject.primaryFolder;
    final runtimeRoot = ref.read(runtimeProvider).status.workspaceRoot ?? '';
    return projDir.isNotEmpty ? projDir : runtimeRoot;
  }

  Future<void> refresh() => _refreshImpl();

  /// Refreshes customizations for [cwd] when the workspace changed or the
  /// cached snapshot is older than 15 seconds (e.g. user edited AGENTS.md/SKILL.md).
  Future<void> ensureForWorkspace(String cwd) {
    final target = cwd.trim().isNotEmpty ? cwd.trim() : _resolveCwd();
    // Preserve override behavior for fake notifiers in widget tests.
    if (_lastRefreshedCwd == null &&
        _lastRefreshedAt == null &&
        state.isNotEmpty) {
      return refresh();
    }
    final now = DateTime.now();
    if (_lastRefreshedCwd == target &&
        _lastRefreshedAt != null &&
        now.difference(_lastRefreshedAt!) < const Duration(seconds: 15)) {
      return Future<void>.value();
    }
    if (target == _resolveCwd() && _lastRefreshedCwd == null) {
      return refresh();
    }
    return _refreshImpl(cwdOverride: target);
  }

  Future<void> _refreshImpl({bool force = false, String? cwdOverride}) {
    final cwd = (cwdOverride != null && cwdOverride.isNotEmpty)
        ? cwdOverride
        : _resolveCwd();
    final now = DateTime.now();
    if (!force &&
        _inFlightRefresh != null &&
        _lastRefreshedCwd == cwd) {
      return _inFlightRefresh!;
    }
    if (!force &&
        _lastRefreshedCwd == cwd &&
        _lastRefreshedAt != null &&
        now.difference(_lastRefreshedAt!) < const Duration(seconds: 2)) {
      return Future<void>.value();
    }
    _lastRefreshedCwd = cwd;
    final future = () async {
      final items = await RuntimeBridge.instance.listCustomizations(cwd);
      _lastRefreshedAt = DateTime.now();
      if (!ref.mounted) return;
      state = items;
    }();
    _inFlightRefresh = future;
    future.whenComplete(() {
      if (identical(_inFlightRefresh, future)) {
        _inFlightRefresh = null;
      }
    });
    return future;
  }

  Future<bool> saveFile(String path, String content) async {
    final ok = await RuntimeBridge.instance.writeWorkspaceFile(path, content);
    if (ok) await _refreshImpl(force: true);
    return ok;
  }

  Future<String?> createSkill({
    required String name,
    String description = '',
    String scope = 'Project',
    String? cwd,
    String? content,
  }) async {
    final targetCwd = (cwd != null && cwd.trim().isNotEmpty)
        ? cwd.trim()
        : _resolveCwd();
    final path = await RuntimeBridge.instance.createSkill(
      name: name,
      description: description,
      scope: scope,
      cwd: targetCwd,
      content: content,
    );
    if (path != null) await _refreshImpl(force: true, cwdOverride: targetCwd);
    return path;
  }

  /// Loads any `SKILL.md` (or `.md`) file from disk, ensures valid YAML
  /// frontmatter, saves it into Project (`.agents/skills`) or Global
  /// (`~/.gemini/skills`), and refreshes customizations.
  Future<({String slug, String name, String savedPath})?> importSkillFromFile(
    String filePath, {
    String scope = 'Project',
    String? cwd,
    String? rawContent,
  }) async {
    final trimmed = filePath.trim();
    if (trimmed.isEmpty && (rawContent == null || rawContent.trim().isEmpty)) {
      return null;
    }
    var raw = rawContent ?? '';
    if (raw.trim().isEmpty && trimmed.isNotEmpty) {
      try {
        final f = File(trimmed);
        if (await f.exists()) {
          raw = await f.readAsString();
        }
      } catch (_) {}
    }
    if (raw.trim().isEmpty && trimmed.isNotEmpty) {
      try {
        raw = await RuntimeBridge.instance.readWorkspaceFile(trimmed);
      } catch (_) {}
    }
    if (raw.trim().isEmpty) return null;

    final parsed = AgentCustomizationHelper.parseImportedSkillFile(
      raw,
      filePath: trimmed.isNotEmpty ? trimmed : 'SKILL.md',
    );
    final savedPath = await createSkill(
      name: parsed.slug,
      description: parsed.description,
      scope: scope,
      cwd: cwd,
      content: parsed.normalizedContent,
    );
    if (savedPath == null) return null;
    return (slug: parsed.slug, name: parsed.name, savedPath: savedPath);
  }

  Future<bool> addHttpMcpServer({
    required String name,
    required String url,
    String? authHeader,
  }) async {
    final ok = await RuntimeBridge.instance.addHttpMcpServer(
      name: name,
      url: url,
      authHeader: authHeader,
    );
    if (ok) await refresh();
    return ok;
  }
}
