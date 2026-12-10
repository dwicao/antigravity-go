import 'dart:convert';

import '../models/chat_event.dart';
import '../models/muse_backend.dart';

/// Parses JSONL lines emitted by `muse exec --json` into [AgyChatEvent]s.
///
/// Envelope shape (verified against muse 0.2.1+, see
/// https://dev.meta.ai/docs/muse-code/extending):
/// ```json
/// {"schema_version":1,"id":"...","stream":{...},"sequence":N,
///  "record_type":"event","durability":"durable",
///  "payload_type":"run.output.delta","payload_schema_version":1,
///  "payload":{"kind":"run_output_delta","text":"..."}}
/// ```
/// Relevant `payload_type` values:
/// - `run.output.delta` → assistant text delta
/// - `task.lifecycle.side_effect_intent` → tool call started
///   (`operation: "tool:<name>"`, `idempotency_key: "tool:<call_id>"`)
/// - `tool.result` → tool call settled (`call_id`, `text`, `correlation_facts`)
/// - `run.terminal.*` → end of run (`terminal`, `text`, `reason`)
/// - `approval_wait.effect.started` → headless approval block (fail the turn)
class MuseExecParser {
  const MuseExecParser._();

  static Map<String, dynamic> _asMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), v));
    }
    return const {};
  }

  static String _toolNameFromOperation(String operation) {
    if (operation.startsWith('tool:')) {
      return operation.substring('tool:'.length);
    }
    return operation;
  }

  static String _callIdFromKey(String key, String toolName) {
    if (key.startsWith('tool:')) {
      final rest = key.substring('tool:'.length);
      if (rest.isNotEmpty) return rest;
    }
    return key.isNotEmpty ? key : toolName;
  }

  /// Parses a single JSONL stdout line. Returns `null` for blank,
  /// non-JSON, or unrecognized lines (including the `muse:` stderr-style
  /// preamble, which never parses as JSON).
  static AgyChatEvent? parseLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || !trimmed.startsWith('{')) {
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final root = _asMap(decoded);

    final payloadType = root['payload_type']?.toString() ?? '';
    final payload = _asMap(root['payload']);
    if (payloadType.isEmpty || payload.isEmpty) return null;

    switch (payloadType) {
      case 'run.output.delta':
        final text = payload['text']?.toString() ?? '';
        if (text.isEmpty) return null;
        return AgyTextDeltaEvent(delta: text);

      case 'turn.input.user':
        // Echo of the submitted prompt — not surfaced as chat content.
        return null;

      case 'task.lifecycle.side_effect_intent':
        final event = _asMap(payload['event']);
        if (event['kind']?.toString() != 'side_effect_intent') return null;
        final operation = event['operation']?.toString() ?? '';
        final key = event['idempotency_key']?.toString() ?? '';
        final toolName = _toolNameFromOperation(operation);
        if (toolName.isEmpty) return null;
        return AgyToolCallEvent(
          callId: _callIdFromKey(key, toolName),
          toolName: toolName,
          state: ToolCallState.running,
        );

      case 'tool.result':
        final callId = payload['call_id']?.toString() ?? '';
        final text = payload['text']?.toString();
        final facts = _asMap(payload['correlation_facts']);
        final toolName = facts['tool_name']?.toString() ?? 'tool';
        final outcome = facts['outcome']?.toString().toLowerCase() ?? '';
        final failed = outcome.contains('fail') ||
            outcome.contains('error') ||
            outcome.contains('denied') ||
            (text != null && text.startsWith('tool failed:'));
        return AgyToolCallEvent(
          callId: callId.isNotEmpty ? callId : toolName,
          toolName: toolName,
          state: failed ? ToolCallState.failed : ToolCallState.completed,
          output: failed ? null : text,
          errorMessage: failed ? text : null,
        );

      default:
        if (payloadType.startsWith('run.terminal.')) {
          final terminal = payload['terminal']?.toString() ?? 'completed';
          final text = payload['text']?.toString();
          final reason = payload['reason']?.toString();
          final detail =
              [reason, text].where((s) => s != null && s.isNotEmpty).join(' — ');
          if (terminal.toLowerCase() == 'completed') {
            return AgyTurnResultEvent(
              conversationId: '',
              status: 'SUCCESS',
              response: text ?? '',
            );
          }
          return AgyErrorEvent(
            message: _workspaceAgentSourceMessage(detail) ??
                (detail.isNotEmpty
                    ? 'muse run $terminal: $detail'
                    : 'muse run $terminal'),
            requiresAuth: _looksLikeAuthError(detail),
          );
        }
        if (payloadType == 'approval_wait.effect.started') {
          final record = _asMap(payload['record']);
          final tool = record['tool_name']?.toString() ?? 'tool';
          return AgyErrorEvent(
            message:
                'muse requested approval for `$tool`, which headless `muse exec` '
                'cannot answer. Retry with Auto-approve mode or Read-only/Plan mode.',
          );
        }
        return null;
    }
  }

  /// `muse exec` exit-code contract (per official docs): 0 completed,
  /// 1 failed/cancelled, 2 usage error, 130/143 SIGINT/SIGTERM.
  static AgyChatEvent? exitEvent(int code, String stderrTail) {
    if (code == 0) return null;
    if (code == 130 || code == 143 || code == 137 /* SIGKILL/cancel */) {
      return null; // Cancellation is handled by the caller.
    }
    final detail = stderrTail.trim();
    final workspaceHint = _workspaceAgentSourceMessage(detail);
    if (workspaceHint != null) {
      return AgyErrorEvent(message: workspaceHint, code: code);
    }
    if (code == 1 && _looksLikeAuthError(detail)) {
      return AgyErrorEvent(
        message: detail.isNotEmpty
            ? 'Muse subscription authentication failed: $detail — run `muse login` again.'
            : 'Muse subscription authentication failed — run `muse login` again.',
        requiresAuth: true,
      );
    }
    if (code == 2) {
      return AgyErrorEvent(
        message: detail.isNotEmpty
            ? 'muse rejected the invocation (usage error): $detail'
            : 'muse rejected the invocation (usage error, exit 2)',
        code: code,
      );
    }
    return AgyErrorEvent(
      message: detail.isNotEmpty
          ? 'muse exited with code $code: $detail'
          : 'muse exited with code $code',
      code: code,
      requiresAuth: _looksLikeAuthError(detail),
    );
  }

  /// `muse` refuses to start when it cannot load Agent Definitions from
  /// the workspace folder (symlink alias such as `/sdcard`, unreadable
  /// folder, or a broken `.muse`/`.agents` entry on shared storage).
  /// Antigravity Go canonicalizes the workspace and falls back to the
  /// app workspace before spawning, so this is the residual failure
  /// surface (e.g. SSH workspaces) — explain it instead of a bare IoError.
  static String? _workspaceAgentSourceMessage(String text) {
    final lower = text.toLowerCase();
    final hit = lower.contains('agent definition filesystem source failed') ||
        lower.contains('could not use the workspace') ||
        (lower.contains('agent source') && lower.contains('ioerror')) ||
        (lower.contains('agent definition') &&
            (lower.contains('filesystem') ||
                lower.contains('ioerror') ||
                lower.contains('io error')));
    if (!hit) return null;
    final raw = text.trim();
    final rawLine = raw.isEmpty
        ? ''
        : '\nRaw muse error: ${raw.length > 240 ? raw.substring(0, 240) : raw}';
    return 'muse could not use the workspace folder as its agent source '
        '(Agent Definition filesystem source failed: IoError). '
        'The project folder may be a symlink (e.g. /sdcard), unreadable, '
        'or contain a broken .muse/.agents entry. Antigravity Go now '
        'resolves symlinks and falls back to the app workspace '
        'automatically — retry, or switch this session\'s workspace to '
        'the app workspace or a plain folder, then chat again.$rawLine';
  }

  static bool _looksLikeAuthError(String text) {
    final lower = text.toLowerCase();
    return lower.contains('authentication required') ||
        lower.contains('not signed in') ||
        lower.contains('not authenticated') ||
        lower.contains('log in') ||
        lower.contains('login') ||
        lower.contains('unauthorized') ||
        lower.contains('401') ||
        lower.contains('credential') ||
        lower.contains('subscription');
  }

  /// Parses `muse usage` text output into a [MuseUsageQuota].
  /// Actual format is tolerant-parsed: percentages + reset hints when present.
  static MuseUsageQuota parseUsageOutput(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return const MuseUsageQuota();
    double? fiveHour;
    double? weekly;
    String? fiveReset;
    String? weeklyReset;
    final pctRe = RegExp(r'(\d+(?:\.\d+)?)\s*%');
    final lines = text.split('\n');
    var sawWeekly = false;
    for (final line in lines) {
      final lower = line.toLowerCase();
      final isFive = lower.contains('5-hour') ||
          lower.contains('5 hour') ||
          lower.contains('five-hour');
      final isWeekly = lower.contains('week');
      if (isWeekly) sawWeekly = true;
      final m = pctRe.firstMatch(line);
      if (m != null) {
        final v = double.tryParse(m.group(1)!);
        if (v != null) {
          if (isFive && fiveHour == null) {
            fiveHour = v;
            fiveReset = _extractResetHint(line);
          } else if (isWeekly && weekly == null) {
            weekly = v;
            weeklyReset = _extractResetHint(line);
          } else if (fiveHour == null && !sawWeekly) {
            fiveHour = v;
          } else if (weekly == null) {
            weekly = v;
          }
        }
      } else if (isFive) {
        fiveReset ??= _extractResetHint(line);
      } else if (isWeekly) {
        weeklyReset ??= _extractResetHint(line);
      }
    }
    if (fiveHour == null && weekly == null) {
      final all = pctRe.allMatches(text).toList();
      if (all.isNotEmpty) {
        fiveHour ??= double.tryParse(all.first.group(1)!);
        if (all.length > 1) {
          weekly ??= double.tryParse(all[1].group(1)!);
        }
      }
    }
    return MuseUsageQuota(
      fiveHourPct: fiveHour,
      weeklyPct: weekly,
      fiveHourReset: fiveReset,
      weeklyReset: weeklyReset,
      raw: text,
    );
  }

  static String? _extractResetHint(String line) {
    final resetRe = RegExp(
      r'(?:reset(?:s)?\s*(?:in|at)?\s*)([0-9]+[hm][ 0-9hm]*|[0-9]{1,2}:[0-9]{2}[^\n]*)',
      caseSensitive: false,
    );
    final m = resetRe.firstMatch(line);
    if (m != null) return m.group(1)?.trim();
    final paren = RegExp(r'\(([^)]*(?:reset|refresh)[^)]*)\)', caseSensitive: false)
        .firstMatch(line);
    return paren?.group(1)?.trim();
  }
}
