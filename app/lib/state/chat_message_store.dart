import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agy_client/agy_client.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_models.dart';

/// Runs in the compute isolate: toJson (incl. secret masking of every
/// string) + jsonEncode happen off the UI isolate. Previously only
/// jsonEncode was offloaded; the full-transcript toJson/mask ran on
/// the caller isolate at every save.
String _encodeChatMessagesJson(List<ChatMessage> msgs) =>
    jsonEncode(msgs.map((m) => m.toJson()).toList(growable: false));

List<ChatMessage> _decodeChatMessagesJson(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! List) return const [];
  return decoded
      .whereType<Map<String, dynamic>>()
      .map(ChatMessage.fromJson)
      .toList();
}

class SessionSearchHit {
  const SessionSearchHit({
    required this.session,
    required this.snippet,
    this.matchedMessageId,
  });

  final AgySessionSummary session;
  final String snippet;
  final String? matchedMessageId;
}

/// Persists redacted per-session chat transcripts into individual atomic JSON files
/// inside application support storage, migrating legacy `SharedPreferences` keys and
/// falling back cleanly when platform plugins are unavailable (e.g. unit tests).
class ChatMessageStore {
  ChatMessageStore._();
  static final ChatMessageStore instance = ChatMessageStore._();

  static const _legacyPrefix = 'agy_msgs_';

  Future<Directory?> _sessionsDir() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory('${support.path}/agy_sessions');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  String _safeFileName(String sessionId) =>
      sessionId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  Future<List<ChatMessage>> load(String sessionId) async {
    final dir = await _sessionsDir();
    final safeId = _safeFileName(sessionId);
    if (dir != null) {
      final file = File('${dir.path}/$safeId.json');
      if (await file.exists()) {
        try {
          final rawJson = await file.readAsString();
          final offload = rawJson.length > 16384 &&
              !Platform.environment.containsKey('FLUTTER_TEST');
          return offload
              ? await compute(_decodeChatMessagesJson, rawJson)
              : _decodeChatMessagesJson(rawJson);
        } catch (_) {}
      }
    }

    // Legacy SharedPreferences read + automatic one-time migration to file storage.
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_legacyPrefix$sessionId');
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = (jsonDecode(raw) as List<dynamic>)
          .whereType<Map<String, dynamic>>()
          .map(ChatMessage.fromJson)
          .toList();
      if (dir != null) {
        await save(sessionId, list);
        await prefs.remove('$_legacyPrefix$sessionId');
      }
      return list;
    } catch (_) {
      return const [];
    }
  }

  final Map<String, Future<void>> _activeWrites = {};
  final Map<String, List<ChatMessage>> _queuedWrites = {};

  Future<void> save(String sessionId, List<ChatMessage> msgs) {
    final snapshot = List<ChatMessage>.unmodifiable(msgs);
    final inFlight = _activeWrites[sessionId];
    if (inFlight != null) {
      _queuedWrites[sessionId] = snapshot;
      return inFlight;
    }
    late final Future<void> runFuture;
    runFuture = () async {
      try {
        await _writeSnapshot(sessionId, snapshot);
        while (true) {
          final next = _queuedWrites.remove(sessionId);
          if (next == null) break;
          await _writeSnapshot(sessionId, next);
        }
      } finally {
        if (identical(_activeWrites[sessionId], runFuture)) {
          _activeWrites.remove(sessionId);
        }
      }
    }();
    _activeWrites[sessionId] = runFuture;
    return runFuture;
  }

  Future<void> _writeSnapshot(String sessionId, List<ChatMessage> msgs) async {
    final isFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
    final offload = !isFlutterTest &&
        (msgs.length > 4 ||
            msgs.any(
              (m) =>
                  m.text.length > 4096 ||
                  m.thoughts.length > 4096 ||
                  m.tools.length > 3,
            ));
    final encoded = offload
        ? await compute(_encodeChatMessagesJson, msgs)
        : _encodeChatMessagesJson(msgs);
    final dir = await _sessionsDir();
    if (dir == null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('$_legacyPrefix$sessionId', encoded);
      return;
    }
    final safeId = _safeFileName(sessionId);
    final target = File('${dir.path}/$safeId.json');
    final tmp = File('${dir.path}/.$safeId.tmp');
    try {
      await tmp.writeAsString(encoded, flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      try {
        await target.writeAsString(encoded, flush: true);
      } catch (_) {}
      try {
        if (await tmp.exists()) {
          await tmp.delete();
        }
      } catch (_) {}
    }
  }

  Future<void> delete(String sessionId) async {
    final dir = await _sessionsDir();
    if (dir != null) {
      final safeId = _safeFileName(sessionId);
      final target = File('${dir.path}/$safeId.json');
      try {
        if (await target.exists()) await target.delete();
      } catch (_) {}
      final tmp = File('${dir.path}/.$safeId.tmp');
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_legacyPrefix$sessionId');
  }

  Future<List<SessionSearchHit>> searchSessions(
    String rawQuery,
    List<AgySessionSummary> sessions,
  ) async {
    final query = rawQuery.trim().toLowerCase();
    if (query.isEmpty) return const [];
    final hits = <SessionSearchHit>[];
    for (final s in sessions) {
      if (s.title.toLowerCase().contains(query) ||
          s.folder.toLowerCase().contains(query) ||
          (s.lastPreview?.toLowerCase().contains(query) ?? false)) {
        hits.add(
          SessionSearchHit(
            session: s,
            snippet: s.lastPreview?.trim().isNotEmpty == true
                ? s.lastPreview!
                : s.title,
          ),
        );
        continue;
      }
      final msgs = await load(s.id);
      for (final m in msgs.reversed) {
        if (m.text.toLowerCase().contains(query)) {
          final text = m.text.trim();
          final idx = text.toLowerCase().indexOf(query);
          final start = idx > 30 ? idx - 30 : 0;
          final end = (idx + 90).clamp(0, text.length);
          final prefix = start > 0 ? '…' : '';
          final suffix = end < text.length ? '…' : '';
          hits.add(
            SessionSearchHit(
              session: s,
              matchedMessageId: m.id,
              snippet: '$prefix${text.substring(start, end)}$suffix',
            ),
          );
          break;
        }
      }
    }
    return hits;
  }
}
