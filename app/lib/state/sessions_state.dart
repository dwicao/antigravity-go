import 'dart:async';
import 'dart:convert';

import 'package:agy_client/agy_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../runtime/runtime_bridge.dart';
import 'chat_message_store.dart';
import 'draft_store.dart';
import 'hosts_state.dart';
import 'projects_state.dart';
import 'runtime_state.dart';
import 'settings_state.dart';

class SessionsState {
  const SessionsState({
    this.sessions = const [],
    this.activeSessionId,
  });

  final List<AgySessionSummary> sessions;
  final String? activeSessionId;

  AgySessionSummary? get activeSession {
    if (activeSessionId == null) return null;
    for (final s in sessions) {
      if (s.id == activeSessionId) return s;
    }
    return null;
  }

  SessionsState copyWith({
    List<AgySessionSummary>? sessions,
    String? activeSessionId,
  }) {
    return SessionsState(
      sessions: sessions ?? this.sessions,
      activeSessionId: activeSessionId ?? this.activeSessionId,
    );
  }
}

final sessionsProvider =
    NotifierProvider<SessionsNotifier, SessionsState>(SessionsNotifier.new);

class SessionsNotifier extends Notifier<SessionsState> {
  static const _prefsKey = 'agy_sessions_v1';

  @override
  SessionsState build() {
    Future.microtask(_load);
    return const SessionsState();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted || state.sessions.isNotEmpty) return;
    final raw = prefs.getString(_prefsKey);
    final loaded = <AgySessionSummary>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw) as List<dynamic>;
        for (final item in decoded.whereType<Map<String, dynamic>>()) {
          loaded.add(AgySessionSummary.fromJson(item));
        }
      } catch (_) {}
    }

    if (loaded.isEmpty) {
      final first = _createDefaultSession();
      state = SessionsState(sessions: [first], activeSessionId: first.id);
      await _persist([first]);
      return;
    }

    loaded.sort(_compareSessions);
    final active = loaded.where((s) => !s.archived).firstOrNull ?? loaded.first;
    state = SessionsState(
      sessions: loaded,
      activeSessionId: active.id,
    );
  }

  static int _compareSessions(AgySessionSummary a, AgySessionSummary b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    return b.updatedAt.compareTo(a.updatedAt);
  }

  AgySessionSummary _createDefaultSession() {
    final hosts = ref.read(hostsProvider);
    final ssh = hosts.activeSshHost;
    final runtime = ref.read(runtimeProvider);
    final settings = ref.read(settingsProvider);
    final project = ref.read(projectsProvider).activeProject;

    return AgySessionSummary(
      id: const Uuid().v4(),
      title: 'New Agent Session',
      hostId: ssh?.id ?? 'local',
      hostName: ssh?.name ?? 'On Device',
      hostKind: ssh != null ? AgyHostKind.ssh : AgyHostKind.local,
      workspacePath: ssh?.defaultWorkspace ??
          (project.primaryFolder.isNotEmpty
              ? project.primaryFolder
              : (runtime.status.workspaceRoot ?? '')),
      projectId: project.id,
      modelId: settings.selectedModelId,
      updatedAt: DateTime.now(),
    );
  }

  Future<AgySessionSummary> createSession({String? title}) async {
    final created = _createDefaultSession();
    final item = title == null ? created : created.copyWith(title: title);
    final next = [item, ...state.sessions];
    state = SessionsState(sessions: next, activeSessionId: item.id);
    await _persist(next);
    return item;
  }

  void selectSession(String id) {
    state = state.copyWith(activeSessionId: id);
  }

  Timer? _persistDebounceTimer;

  Future<void> updateSession(AgySessionSummary updated) async {
    final next = state.sessions
        .map((s) => s.id == updated.id ? updated : s)
        .toList()
      ..sort(_compareSessions);
    state = state.copyWith(sessions: next);
    // Called 2-3x per turn; coalesce the full-list JSON encode +
    // SharedPreferences write into one trailing write (structural
    // operations above still persist immediately).
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_persist(next));
    });
  }

  /// Inserts or replaces multiple sessions in a single atomic state update
  /// and persistence write (used by chat backup restore).
  Future<void> importSessions(List<AgySessionSummary> upserted) async {
    if (upserted.isEmpty) return;
    final byId = {for (final s in state.sessions) s.id: s};
    for (final s in upserted) {
      byId[s.id] = s;
    }
    final next = byId.values.toList()..sort(_compareSessions);
    final activeValid = state.activeSessionId != null &&
        next.any((s) => s.id == state.activeSessionId);
    final nextActive = activeValid
        ? state.activeSessionId
        : (next.where((s) => !s.archived).firstOrNull?.id ?? next.first.id);
    state = SessionsState(sessions: next, activeSessionId: nextActive);
    await _persist(next);
  }

  Future<void> togglePinSession(String id) async {
    final target = state.sessions.where((s) => s.id == id).firstOrNull;
    if (target == null) return;
    await updateSession(target.copyWith(pinned: !target.pinned));
  }

  Future<void> setSessionFolder(String id, String folder) async {
    final target = state.sessions.where((s) => s.id == id).firstOrNull;
    if (target == null) return;
    await updateSession(target.copyWith(folder: folder.trim()));
  }

  Future<void> archiveSession(String id, {bool archived = true}) async {
    final target = state.sessions.where((s) => s.id == id).firstOrNull;
    if (target == null) return;
    await updateSession(target.copyWith(archived: archived));
    if (archived && state.activeSessionId == id) {
      final nextActive =
          state.sessions.where((s) => !s.archived && s.id != id).firstOrNull;
      if (nextActive != null) {
        selectSession(nextActive.id);
      } else {
        await createSession();
      }
    }
  }

  Future<void> renameSession(String id, String title) async {
    final target = state.sessions.where((s) => s.id == id).firstOrNull;
    if (target == null) return;
    await updateSession(target.copyWith(title: title.trim()));
  }

  Future<void> deleteSession(String id) async {
    final target = state.sessions.where((s) => s.id == id).firstOrNull;
    if (target?.remoteConversationId != null &&
        target!.remoteConversationId!.isNotEmpty) {
      unawaited(
        RuntimeBridge.instance
            .closeSessionWorker(target.remoteConversationId!),
      );
    }
    ref.read(draftStoreProvider.notifier).clear(id);
    await ChatMessageStore.instance.delete(id);
    if (!ref.mounted) return;
    final next = state.sessions.where((s) => s.id != id).toList();
    if (next.isEmpty) {
      final created = _createDefaultSession();
      state = SessionsState(sessions: [created], activeSessionId: created.id);
      await _persist([created]);
      return;
    }
    final nextActive =
        state.activeSessionId == id ? next.first.id : state.activeSessionId;
    state = SessionsState(sessions: next, activeSessionId: nextActive);
    await _persist(next);
  }

  Future<void> _persist(List<AgySessionSummary> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsKey,
      jsonEncode(list.map((s) => s.toJson()).toList()),
    );
  }
}
