import 'dart:async';

import 'package:agy_client/agy_client.dart';

import '../runtime/runtime_bridge.dart';
import '../runtime/runtime_models.dart';

/// Request parameters for a Muse Code subscription turn (`muse exec --json`).
class MusePromptRequest {
  const MusePromptRequest({
    required this.prompt,
    required this.workspacePath,
    this.museSessionId,
    this.modelId,
    this.reasoningEffort,
    this.approvalMode,
    this.contributorMode,
    this.metaApiKey,
    this.attachments = const [],
    this.provider,
  });

  final String prompt;
  final String workspacePath;
  final String? museSessionId;
  final String? modelId;
  final String? reasoningEffort;
  final String? approvalMode;
  final bool? contributorMode;
  final String? metaApiKey;
  final String? provider;
  final List<String> attachments;
}

/// On-device `muse` transport: streams `muse exec --json` JSONL envelopes
/// through [RuntimeBridge] and decodes them with [MuseExecParser] into the
/// shared [AgyChatEvent] stream used by the chat UI.
class MuseRunner {
  MuseRunner._();
  static final MuseRunner instance = MuseRunner._();

  final Map<String, StreamSubscription<RuntimeEvent>> _subs = {};

  /// The backing `muse --session-id` captured from native session
  /// announcements; feed it back on the next turn to resume the thread.
  String? get lastSessionId => _lastSessionId;
  String? _lastSessionId;

  Stream<AgyChatEvent> runPrompt(MusePromptRequest request, String turnId,
      {void Function(String museSessionId)? onSessionId}) async* {
    final controller = StreamController<AgyChatEvent>();
    final stderrTail = <String>[];
    String? museSessionId = request.museSessionId;

    late final StreamSubscription<RuntimeEvent> sub;
    sub = RuntimeBridge.instance.events.listen((evt) {
      if (evt.turnId != turnId) return;
      // The native side announces the backing `muse --session-id` on
      // `turn_stdout` events via `sessionId`.
      if (evt.sessionId != null && evt.sessionId!.isNotEmpty) {
        museSessionId = evt.sessionId;
        _lastSessionId = evt.sessionId;
        onSessionId?.call(evt.sessionId!);
      }
      if (evt.kind == 'turn_stdout' && evt.stdoutLine != null) {
        if (evt.stdoutLine!.trim().isNotEmpty) {
          final parsed = MuseExecParser.parseLine(evt.stdoutLine!);
          if (parsed != null) {
            if (parsed is AgyTurnResultEvent) {
              controller.add(
                AgyTurnResultEvent(
                  conversationId: museSessionId ?? parsed.conversationId,
                  status: parsed.status,
                  response: parsed.response,
                  durationSeconds: parsed.durationSeconds,
                  numTurns: parsed.numTurns,
                  usage: parsed.usage,
                  error: parsed.error,
                ),
              );
            } else {
              controller.add(parsed);
            }
          }
        }
      } else if (evt.kind == 'turn_stderr' && evt.stderrLine != null) {
        final line = evt.stderrLine!.trim();
        if (line.isNotEmpty) {
          stderrTail.add(line);
          if (stderrTail.length > 8) stderrTail.removeAt(0);
          final lower = line.toLowerCase();
          if (lower.contains('not signed in') ||
              lower.contains('not authenticated') ||
              lower.contains('authentication required') ||
              lower.contains('unauthorized') ||
              lower.contains('401') ||
              (lower.contains('login') && lower.contains('muse'))) {
            controller.add(AgyErrorEvent(message: line, requiresAuth: true));
          }
        }
      } else if (evt.kind == 'turn_exit') {
        if ((evt.exitCode ?? 0) != 0 && !controller.isClosed) {
          final exitEvt = MuseExecParser.exitEvent(
            evt.exitCode ?? 1,
            stderrTail.join('\n'),
          );
          if (exitEvt != null) controller.add(exitEvt);
        }
        controller.close();
      }
    });
    _subs[turnId]?.cancel();
    _subs[turnId] = sub;

    try {
      await RuntimeBridge.instance.startMuseTurn(
        turnId: turnId,
        prompt: request.prompt,
        cwd: request.workspacePath,
        museSessionId: museSessionId,
        model: request.modelId,
        reasoningEffort: request.reasoningEffort,
        approvalMode: request.approvalMode,
        contributorMode: request.contributorMode,
        metaApiKey: request.metaApiKey,
        attachments: request.attachments,
        provider: request.provider,
      );      await for (final evt in controller.stream) {
        yield evt;
      }
    } finally {
      await sub.cancel();
      _subs.remove(turnId);
      if (!controller.isClosed) {
        await controller.close();
      }
    }
  }

  Future<void> cancelActive({String? turnId}) async {
    if (turnId != null) {
      await _subs.remove(turnId)?.cancel();
      await RuntimeBridge.instance.cancelMuseTurn(turnId);
      return;
    }
    for (final s in _subs.values.toList()) {
      await s.cancel();
    }
    _subs.clear();
  }
}
