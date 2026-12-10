import 'package:agy_client/agy_client.dart';
import 'package:test/test.dart';

void main() {
  group('MuseExecParser', () {
    test('parses text deltas, tool intent/result, and terminal completion', () {
      final delta = MuseExecParser.parseLine(
        '{"schema_version":1,"id":"e1","stream":{"kind":"run","id":"r1"},"sequence":3,"record_type":"event","durability":"ephemeral","payload_type":"run.output.delta","payload_schema_version":1,"payload":{"kind":"run_output_delta","text":"Hello "}}',
      );
      expect(delta, isA<AgyTextDeltaEvent>());
      expect((delta! as AgyTextDeltaEvent).delta, 'Hello ');

      final intent = MuseExecParser.parseLine(
        '{"schema_version":1,"id":"e2","stream":{"kind":"run","id":"r1"},"sequence":4,"record_type":"event","durability":"durable","payload_type":"task.lifecycle.side_effect_intent","payload_schema_version":1,"payload":{"kind":"task_lifecycle","task_id":"t1","event":{"kind":"side_effect_intent","task_id":"t1","operation":"tool:read_file","idempotency_key":"tool:call-9","policy_decision":"allow:policy"}}}',
      );
      expect(intent, isA<AgyToolCallEvent>());
      final tool = intent! as AgyToolCallEvent;
      expect(tool.toolName, 'read_file');
      expect(tool.callId, 'call-9');
      expect(tool.state, ToolCallState.running);

      final result = MuseExecParser.parseLine(
        '{"schema_version":1,"id":"e3","stream":{"kind":"run","id":"r1"},"sequence":5,"record_type":"event","durability":"durable","payload_type":"tool.result","payload_schema_version":1,"payload":{"kind":"tool_result","call_id":"call-9","text":"file contents","correlation_facts":{"tool_name":"read_file","outcome":"success"}}}',
      );
      expect(result, isA<AgyToolCallEvent>());
      final done = result! as AgyToolCallEvent;
      expect(done.state, ToolCallState.completed);
      expect(done.output, 'file contents');

      final terminal = MuseExecParser.parseLine(
        '{"schema_version":1,"id":"e4","stream":{"kind":"run","id":"r1"},"sequence":9,"record_type":"event","durability":"durable","payload_type":"run.terminal.completed","payload_schema_version":1,"payload":{"kind":"run_terminal","terminal":"completed","text":"All done"}}',
      );
      expect(terminal, isA<AgyTurnResultEvent>());
      expect((terminal! as AgyTurnResultEvent).response, 'All done');
    });

    test('maps failed tool results and approval waits to errors', () {
      final failed = MuseExecParser.parseLine(
        '{"schema_version":1,"payload_type":"tool.result","payload":{"kind":"tool_result","call_id":"c1","text":"tool failed: denied","correlation_facts":{"tool_name":"bash","outcome":"denied"}}}',
      );
      expect(failed, isA<AgyToolCallEvent>());
      expect((failed! as AgyToolCallEvent).state, ToolCallState.failed);

      final wait = MuseExecParser.parseLine(
        '{"schema_version":1,"payload_type":"approval_wait.effect.started","payload":{"kind":"approval_wait_effect","run_id":"r1","record":{"kind":"x","pending_action_id":"a1","task_id":"t1","tool_call_id":"c2","tool_name":"bash"}}}',
      );
      expect(
        wait,
        isA<AgyErrorEvent>()
            .having((e) => e.requiresAuth, 'requiresAuth', isFalse)
            .having((e) => e.message, 'message', contains('bash')),
      );
    });

    test('ignores blank lines, non-JSON, and unknown payload types', () {
      expect(MuseExecParser.parseLine(''), isNull);
      expect(MuseExecParser.parseLine('muse: startup preamble'), isNull);
      expect(MuseExecParser.parseLine('{not json'), isNull);
      expect(
        MuseExecParser.parseLine(
          '{"schema_version":1,"payload_type":"task.lifecycle.progress","payload":{"kind":"x"}}',
        ),
        isNull,
      );
      expect(
        MuseExecParser.parseLine(
          '{"schema_version":1,"payload_type":"turn.input.user","payload":{"kind":"turn_input_user","prompt":"hi"}}',
        ),
        isNull,
      );
    });

    test('maps workspace agent-source IoError to actionable hint', () {
      const detail =
          'muse could not use the workspace folder as its agent source: '
          'Agent Definition filesystem source failed: IoError '
          'at /secret/pathXYZ';
      final evt = MuseExecParser.exitEvent(1, detail);
      expect(evt, isA<AgyErrorEvent>());
      final err = evt! as AgyErrorEvent;
      expect(err.requiresAuth, isFalse);
      expect(err.message, contains('agent source'));
      expect(err.message, contains('app workspace'));
      expect(err.message, contains('symlink'));
      expect(err.message, contains('/secret/pathXYZ'));

      final terminal = MuseExecParser.parseLine(
        '{"schema_version":1,"payload_type":"run.terminal.failed","payload":{"kind":"run_terminal","terminal":"failed","reason":"Agent Definition filesystem source failed: IoError"}}',
      );
      expect(terminal, isA<AgyErrorEvent>());
      expect(
        (terminal! as AgyErrorEvent).message,
        contains('app workspace'),
      );
    });

    test('maps exit codes to error events', () {
      expect(MuseExecParser.exitEvent(0, ''), isNull);
      expect(MuseExecParser.exitEvent(137, ''), isNull);
      final usage = MuseExecParser.exitEvent(2, 'unknown flag --foo');
      expect(usage, isA<AgyErrorEvent>());
      expect((usage! as AgyErrorEvent).code, 2);
      final auth = MuseExecParser.exitEvent(1, 'error: not signed in (401)');
      expect(auth, isA<AgyErrorEvent>());
      expect((auth! as AgyErrorEvent).requiresAuth, isTrue);
      final fail = MuseExecParser.exitEvent(1, 'tests failed');
      expect((fail! as AgyErrorEvent).requiresAuth, isFalse);
    });

    test('parses muse usage output into quota snapshot', () {
      final q = MuseExecParser.parseUsageOutput(
        'Muse Usage\n5-hour allowance: 34% used (resets in 2h 10m)\nWeekly allowance: 12% used',
      );
      expect(q.fiveHourPct, 34);
      expect(q.weeklyPct, 12);
      expect(MuseExecParser.parseUsageOutput('').hasData, isFalse);
    });
  });

  group('Muse backend models', () {
    test('catalog resolves live Ember/Wonder/Spark models', () {
      // Live provider catalog (visible coding rows): muse-wonder-1.0,
      // muse-ember-1.1, muse-ember-1.0, muse-spark-1.3, muse-spark-1.2.
      expect(MuseModelCatalog.isKnown('muse-ember-1.1'), isTrue);
      expect(MuseModelCatalog.isKnown('muse-ember-1.0'), isTrue);
      expect(MuseModelCatalog.isKnown('muse-wonder-1.0'), isTrue);
      expect(
        MuseModelCatalog.resolve('muse-ember-1.1').displayName,
        'Muse Ember 1.1',
      );
      expect(
        MuseModelCatalog.resolve('Muse Ember 1.1').id,
        'muse-ember-1.1',
      );
      expect(
        MuseModelCatalog.resolve('muse-wonder-1.0-contributor')
            .contributorMode,
        isTrue,
      );
      final defaultModel = MuseModelCatalog.builtIn.firstWhere(
        (m) => m.isDefault,
      );
      expect(defaultModel.id, 'muse-ember-1.1');
    });

    test('catalog resolves spark models, effort mapping, tiers', () {
      expect(MuseModelCatalog.isKnown('muse-spark-1.3'), isTrue);
      expect(MuseModelCatalog.isKnown('gemini-4-neon'), isFalse);
      expect(
        MuseModelCatalog.resolve('muse-spark-1.3-contributor').contributorMode,
        isTrue,
      );
      expect(MuseEffort.fromString('xhigh'), MuseEffort.xhigh);
      expect(MuseEffort.fromString('bogus'), MuseEffort.high);
      expect(
        MusePlanTier.fromString('Everyday Usage'),
        MusePlanTier.everyday,
      );
      const status = MuseAuthStatus.signedOut();
      expect(status.isAuthenticated, isFalse);
      final roundTrip = MuseAuthStatus.fromJson(
        const MuseAuthStatus(
          isAuthenticated: true,
          method: MuseAuthMethod.browserSubscription,
          planTier: MusePlanTier.high,
          email: 'u@example.com',
        ).toJson(),
      );
      expect(roundTrip.isAuthenticated, isTrue);
      expect(roundTrip.planTier, MusePlanTier.high);
      expect(roundTrip.email, 'u@example.com');
    });
  });
}
