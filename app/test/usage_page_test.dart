import 'dart:convert';

import 'package:agy_client/agy_client.dart';
import 'package:antigravity_go/state/chat_models.dart';
import 'package:antigravity_go/state/chat_turn_helpers.dart';
import 'package:antigravity_go/state/usage_state.dart';
import 'package:antigravity_go/ui/chat/message_bubble.dart';
import 'package:antigravity_go/ui/chat/message_metrics_footer.dart';
import 'package:antigravity_go/ui/usage/stats_page.dart';
import 'package:antigravity_go/ui/usage/usage_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('UsagePage displays 5-hour, weekly, Gemini Argon, Neon/Carbon, Hydrogen/Flash, and Claude & GPT limits', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    container.read(usageProvider.notifier).applyRawProbeOutput('''
5-hour window: 88% remaining (resets in 4h 10m)
Weekly limit: 71% remaining (resets in 5d 2h)
Gemini 4 Argon 90% remaining
Gemini Pro (Neon / Carbon) 84% remaining
Gemini Flash & Hydrogen 96% remaining
Claude & GPT 62% remaining (weekly resets in 4d)
AI Credits balance: 250
''');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: UsagePage(autoRefreshOnOpen: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Usage Limits & Quotas'), findsOneWidget);
    expect(find.text('5-Hour Rolling Window'), findsOneWidget);
    expect(find.text('Weekly Limit'), findsOneWidget);
    expect(find.text('Gemini 4 Argon'), findsOneWidget);
    expect(find.text('Gemini 4 Neon & Carbon'), findsOneWidget);

    final listScrollable = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(
      find.text('Gemini 4 Hydrogen & 3.8 Flash'),
      200,
      scrollable: listScrollable,
    );
    expect(find.text('Gemini 4 Hydrogen & 3.8 Flash'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Claude and GPT models'),
      200,
      scrollable: listScrollable,
    );
    expect(find.text('Claude and GPT models'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('250 credits'),
      200,
      scrollable: listScrollable,
    );
    expect(find.text('250 credits'), findsOneWidget);
  });

  testWidgets('UsagePage renders % left and Reset countdown from real agy /usage tab output', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final future5h = DateTime.now().toUtc().add(const Duration(hours: 4, minutes: 30));
    final futureWeek = DateTime.now().toUtc().add(const Duration(days: 5, hours: 13));
    container.read(usageProvider.notifier).applyRawProbeOutput('''
Gemini Models\tWeekly Limit Remaining\t96%\t${futureWeek.toIso8601String()}
Gemini Models\tFive Hour Limit Remaining\t100%\t${future5h.toIso8601String()}
Claude and GPT models\tWeekly Limit Remaining\t100%\t${futureWeek.toIso8601String()}
Claude and GPT models\tFive Hour Limit Remaining\t100%\t${future5h.toIso8601String()}
Gemini 4 Argon\tGemini 4 Argon Weekly Limit\t100%\t${futureWeek.toIso8601String()}
''');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: UsagePage(autoRefreshOnOpen: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('96%'), findsOneWidget);
    expect(find.textContaining('left · 4% used'), findsWidgets);
    expect(find.textContaining('Reset in 5d 1'), findsWidgets);
    expect(find.textContaining('Reset in 4h '), findsWidgets);
  });

  testWidgets('UsagePage cleans glog noise and separates left vs used % cleanly', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final future5h = DateTime.now().toUtc().add(const Duration(hours: 4, minutes: 55));
    final futureWeek = DateTime.now().toUtc().add(const Duration(days: 6, hours: 23));
    container.read(usageProvider.notifier).applyRawProbeOutput('''
ERROR: logging before google.Init: I1124 03:36:05.798729       1 server_zerog.go:46] Initialized Android local timezone to Asia/Jakarta
Gemini Models\tWeekly Limit Remaining\t100%\t${futureWeek.toIso8601String()}
Gemini Models\tFive Hour Limit Remaining\t100%\t${future5h.toIso8601String()}
Remaining credits\t0
''');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: UsagePage(autoRefreshOnOpen: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('0% used'), findsWidgets);
    expect(container.read(usageProvider).rawProbeOutput,
        isNot(contains('ERROR: logging before google.Init')));
  });

  testWidgets('UsagePage renders merged Gemini Models, Claude & GPT pools, and Upgrade button', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final future5h = DateTime.now().toUtc().add(const Duration(hours: 2));
    final futureWeek = DateTime.now().toUtc().add(const Duration(days: 6));
    container.read(usageProvider.notifier).applyRawProbeOutput('''
gemini-4-neon-high\tGemini 4 Neon (High)
gemini-pro-orchestrator\tOrchestrator (Carbon)
claude-opus-5-5-medium\tClaude Opus 5.5 (Medium)
Gemini Models\tWeekly Limit Remaining\t73%\t${futureWeek.toIso8601String()}
Gemini Models\tFive Hour Limit Remaining\t27%\t${future5h.toIso8601String()}
Claude and GPT models\tWeekly Limit Remaining\t100%\t${futureWeek.toIso8601String()}
Claude and GPT models\tFive Hour Limit Remaining\t100%\t${future5h.toIso8601String()}
Remaining credits\t0
Upgrade\thttps://antigravity.google/g1-upgrade
''');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: UsagePage(autoRefreshOnOpen: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Gemini Models'), findsOneWidget);
    expect(find.text('27%'), findsOneWidget);
    expect(find.text('73%'), findsOneWidget);

    final listScrollable = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(
      find.text('Claude and GPT models'),
      200,
      scrollable: listScrollable,
    );
    expect(find.text('Claude and GPT models'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Upgrade'),
      200,
      scrollable: listScrollable,
    );
    expect(find.text('Upgrade'), findsOneWidget);
    expect(find.text('0 credits'), findsOneWidget);
  });

  test('UsageNotifier hydrates cached probe output and honors freshness TTL', () async {
    SharedPreferences.setMockInitialValues({
      'agy_usage_probe_cache_v1': jsonEncode({
        'raw': '5-hour limit: 88% remaining (resets in 4h)\nWeekly limit: 92% remaining (resets in 5d)',
        'fetchedAtMs': DateTime.now().millisecondsSinceEpoch,
      }),
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(usageProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final hydrated = container.read(usageProvider);
    expect(hydrated.overallFiveHourRemainingPct, 88);
    expect(hydrated.overallWeeklyRemainingPct, 92);

    // Within 60s TTL, non-forced refresh returns immediately without wiping or overwriting error.
    await container.read(usageProvider.notifier).refreshFromRuntime();
    final afterRefresh = container.read(usageProvider);
    expect(afterRefresh.overallFiveHourRemainingPct, 88);
    expect(afterRefresh.lastProbeError, isNull);
  });

  testWidgets('StatsPage renders lifetime spend, tokens, per-model breakdown, and timeframes cleanly',
      (tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer();
    addTearDown(container.dispose);

    await container.read(usageProvider.notifier).recordTurn(
          modelId: 'gemini-4-hydrogen',
          sessionId: 'chat-1',
          usage: const TokenUsage(
            inputTokens: 120000,
            cacheReadTokens: 80000,
            outputTokens: 20000,
            thinkingTokens: 10000,
            totalTokens: 150000,
          ),
        );
    await container.read(usageProvider.notifier).recordTurn(
          modelId: 'claude-opus-5-5-medium',
          sessionId: 'chat-2',
          usage: const TokenUsage(
            inputTokens: 40000,
            cacheReadTokens: 10000,
            outputTokens: 10000,
            thinkingTokens: 5000,
            totalTokens: 55000,
          ),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: StatsPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Stats & Spend'), findsOneWidget);
    expect(find.text('Estimated Spend'), findsOneWidget);
    expect(find.text('Requests / Turns'), findsOneWidget);
    expect(find.text('2'), findsWidgets);
    expect(find.text('Cache Hit Rate'), findsOneWidget);
    // (80k + 10k) cached / ((120k + 40k) uncached + (80k + 10k) cached) = 90k / 250k = 36.0%
    expect(find.text('36.0%'), findsOneWidget);
    expect(find.text('Token & Cost Breakdown'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Models Used (2)'), 160);
    expect(find.text('Gemini 4 Hydrogen'), findsOneWidget);
    expect(find.text('Claude Opus 5.5'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Workspace & Account Data'), 160);
    expect(find.text('Workspace & Account Data'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('UsagePage displays per-account limits for all signed-in accounts',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    container.read(usageProvider.notifier).applyMultiAccountProbeReports([
      (
        accountId: 'acct-1',
        displayName: 'Alice Work',
        email: 'alice@example.com',
        planTier: AntigravityPlanTier.pro,
        isActive: true,
        rawOutput: '''
Gemini Models\tFive Hour Limit Remaining\t82%\tin 3h 15m
Gemini Models\tWeekly Limit Remaining\t91%\tin 4d 2h
''',
        error: null,
      ),
      (
        accountId: 'acct-2',
        displayName: 'Bob Backup',
        email: 'bob@example.com',
        planTier: AntigravityPlanTier.ultra,
        isActive: false,
        rawOutput: '''
Gemini Models\tFive Hour Limit Remaining\t100%\tin 5h
Gemini Models\tWeekly Limit Remaining\t98%\tin 6d
''',
        error: null,
      ),
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: UsagePage(autoRefreshOnOpen: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('All Accounts (2)'), findsOneWidget);
    expect(find.text('Alice Work'), findsOneWidget);
    expect(find.text('alice@example.com'), findsOneWidget);
    expect(find.text('Active'), findsOneWidget);
    expect(find.text('Bob Backup'), findsOneWidget);
    expect(find.text('bob@example.com'), findsOneWidget);
    expect(find.text('Switch'), findsOneWidget);
    expect(find.textContaining('82% left'), findsWidgets);
    expect(find.textContaining('100% left'), findsWidgets);
  });

  test('isAgenticCodingTurn restricts quota summary to agentic coding turns', () {
    expect(
      ChatTurnHelpers.isAgenticCodingTurn(
        prompt: 'halo apa kabar',
        hasTools: false,
        hasChangedFiles: false,
        isCustomOpenAi: false,
        isCompactionSummary: false,
      ),
      isFalse,
    );
    expect(
      ChatTurnHelpers.isAgenticCodingTurn(
        prompt: 'jelasin konsep riverpod secara singkat',
        hasTools: false,
        hasChangedFiles: false,
        isCustomOpenAi: false,
        isCompactionSummary: false,
      ),
      isFalse,
    );
    expect(
      ChatTurnHelpers.isAgenticCodingTurn(
        prompt: 'fix bug di lib/main.dart',
        hasTools: false,
        hasChangedFiles: false,
        isCustomOpenAi: false,
        isCompactionSummary: false,
      ),
      isTrue,
    );
    expect(
      ChatTurnHelpers.isAgenticCodingTurn(
        prompt: 'gas',
        hasTools: true,
        hasChangedFiles: false,
        isCustomOpenAi: false,
        isCompactionSummary: false,
      ),
      isTrue,
    );
    expect(
      ChatTurnHelpers.isAgenticCodingTurn(
        prompt: 'fix bug di lib/main.dart',
        hasTools: true,
        hasChangedFiles: true,
        isCustomOpenAi: true,
        isCompactionSummary: false,
      ),
      isFalse,
    );
  });

  testWidgets('MessageMetricsFooter renders Usage Limits line only when quotaSummary is set',
      (tester) async {
    final codingMsg = ChatMessage(
      id: 'm1',
      role: ChatRole.assistant,
      text: 'Done fixing bug.',
      createdAt: DateTime(2026, 11, 29, 9, 0),
      completedAt: DateTime(2026, 11, 29, 9, 1),
      modelId: 'gemini-4-hydrogen',
      quotaSummary: const TurnQuotaSummary(
        groupLabel: 'Gemini Models',
        fiveHourRemainingPct: 84,
        weeklyRemainingPct: 92,
        fiveHourResetText: '3h 40m',
        accountLabel: 'alice@example.com',
      ),
    );
    final casualMsg = ChatMessage(
      id: 'm2',
      role: ChatRole.assistant,
      text: 'Halo! Ada yang bisa dibantu?',
      createdAt: DateTime(2026, 11, 29, 9, 2),
      completedAt: DateTime(2026, 11, 29, 9, 2),
      modelId: 'gemini-4-hydrogen',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              MessageMetricsFooter(message: codingMsg),
              MessageMetricsFooter(message: casualMsg),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Limits · Gemini Models'), findsOneWidget);
    expect(find.text('alice@example.com'), findsOneWidget);
    expect(find.text('5h 84% left'), findsOneWidget);
    expect(find.text('7d 92% left'), findsOneWidget);
    expect(find.text('Reset 3h 40m'), findsOneWidget);
  });

  testWidgets('UsagePage primary hero bars prioritize Gemini quota over Claude/GPT',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    container.read(usageProvider.notifier).applyRawProbeOutput('''
Gemini Models\tFive Hour Limit Remaining\t93%\tin 4h 20m
Gemini Models\tWeekly Limit Remaining\t89%\tin 5d 10h
Claude and GPT models\tFive Hour Limit Remaining\t15%\tin 1h 05m
Claude and GPT models\tWeekly Limit Remaining\t22%\tin 2d 04h
''');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: UsagePage(autoRefreshOnOpen: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Gemini primary'), findsOneWidget);
    expect(find.text('93%'), findsOneWidget);
    expect(find.text('89%'), findsOneWidget);
  });

  testWidgets('360px phone layout renders MessageMetricsFooter, compaction divider, and multi-account UsagePage without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final longAccountMsg = ChatMessage(
      id: 'm-mobile-1',
      role: ChatRole.assistant,
      text: 'Updated Flutter layout widgets for compact screens.',
      createdAt: DateTime(2026, 11, 29, 10, 0),
      completedAt: DateTime(2026, 11, 29, 10, 0, 12),
      modelId: 'gemini-4-argon',
      isCompactionSummary: true,
      usage: const TokenUsage(inputTokens: 1200, outputTokens: 320),
      quotaSummary: const TurnQuotaSummary(
        groupLabel: 'Gemini 4 Hydrogen & 3.8 Flash',
        fiveHourRemainingPct: 81,
        weeklyRemainingPct: 90,
        fiveHourResetText: '3h 45m',
        aiCreditsRemaining: 420,
        accountLabel: 'very.long.developer.account@example.com',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(10),
            child: MessageBubble(message: longAccountMsg),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Limits · Gemini 4 Hydrogen & 3.8 Flash'), findsOneWidget);
    expect(find.text('5h 81% left'), findsOneWidget);
    expect(find.text('7d 90% left'), findsOneWidget);
    expect(find.text('420 cr'), findsOneWidget);
    expect(find.text('Context compacted · Fresh window active'), findsOneWidget);

    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(usageProvider.notifier).applyAccountReports([
      AccountQuotaReport(
        accountId: 'acc-1',
        displayName: 'Primary Workspace Account Name',
        email: 'very.long.developer.account@example.com',
        planTier: SubscriptionPlanTier.ultra,
        isActive: true,
        fetchedAt: DateTime(2026, 11, 29, 10, 0),
        snapshot: UsageQuotaSnapshot(
          fiveHourRemainingPct: 81,
          weeklyRemainingPct: 90,
          fiveHourResetAt: DateTime.now().add(const Duration(hours: 3)),
          weeklyResetAt: DateTime.now().add(const Duration(days: 5)),
          models: [
            ModelQuotaEntry(
              group: ModelQuotaGroup.geminiArgon,
              label: 'Gemini 4 Argon & Neon Long Pool',
              statusNote: 'Full quota synchronized',
              fiveHourRemainingPct: 81,
              weeklyRemainingPct: 90,
              fiveHourResetAt: DateTime.now().add(const Duration(hours: 3)),
              weeklyResetAt: DateTime.now().add(const Duration(days: 5)),
              fiveHourRequests: 14,
              weeklyRequests: 120,
            ),
            const ModelQuotaEntry(
              group: ModelQuotaGroup.claudeGpt,
              label: 'Claude and GPT models',
              isAvailable: false,
            ),
          ],
        ),
      ),
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: UsagePage(autoRefreshOnOpen: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.scrollUntilVisible(
      find.text('Not in plan'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Not in plan'), findsOneWidget);
  });
}
