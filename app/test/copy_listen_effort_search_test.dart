import 'package:agy_client/agy_client.dart';
import 'package:antigravity_go/state/chat_models.dart';
import 'package:antigravity_go/state/custom_providers_state.dart';
import 'package:antigravity_go/ui/chat/message_bubble.dart';
import 'package:antigravity_go/ui/remote/custom_providers_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Copy and Listen buttons sit side-by-side on the same row',
      (tester) async {
    final msg = ChatMessage(
      id: 'm-row',
      role: ChatRole.assistant,
      text: 'Final answer ready.',
      createdAt: DateTime(2026, 12, 10, 8),
      completedAt: DateTime(2026, 12, 10, 8, 1),
      isStreaming: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageBubble(message: msg),
          ),
        ),
      ),
    );
    await tester.pump();

    final copyTopLeft =
        tester.getTopLeft(find.byKey(const ValueKey('bottom-copy-button')));
    final listenTopLeft =
        tester.getTopLeft(find.byKey(const ValueKey('bottom-speak-button')));
    expect(listenTopLeft.dy, copyTopLeft.dy);
    expect(listenTopLeft.dx, greaterThan(copyTopLeft.dx));
  });

  group('filterExternalModelIds', () {
    const models = [
      'anthropic/claude-sonnet-4',
      'gpt-4.1',
      'gpt-4o-mini',
      'openai/gpt-4.1',
      'deepseek-chat',
      'qwen2.5-coder:14b',
    ];

    test('empty query returns models unchanged', () {
      expect(filterExternalModelIds(models, '  '), models);
    });

    test('prefix matches rank before substring matches', () {
      final result = filterExternalModelIds(models, 'gpt');
      expect(result.first, 'gpt-4.1');
      expect(result, contains('openai/gpt-4.1'));
      expect(result, hasLength(3));
    });

    test('multi-token queries require every token (case-insensitive)', () {
      expect(
        filterExternalModelIds(models, 'ANTHROPIC claude'),
        ['anthropic/claude-sonnet-4'],
      );
      expect(filterExternalModelIds(models, 'gpt mini'), ['gpt-4o-mini']);
    });

    test('no matches returns empty list', () {
      expect(filterExternalModelIds(models, 'zzz-nope'), isEmpty);
    });
  });

  test('CustomProvidersNotifier.setReasoningEffort persists normalized effort',
      () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(customProvidersProvider.notifier);

    final saved = await notifier.addOrUpdateProfile(
      const OpenAiProviderConfig(
        id: 'effort-p',
        name: 'Effortful',
        baseUrl: 'https://api.openai.com/v1',
        modelId: 'gpt-5',
      ),
      activate: true,
    );
    expect(saved.normalizedReasoningEffort, '');

    await notifier.setReasoningEffort(saved.id, 'HIGH');
    expect(
      container.read(activeCustomProviderProvider)?.normalizedReasoningEffort,
      'high',
    );

    await notifier.setReasoningEffort(saved.id, 'none');
    expect(
      container.read(activeCustomProviderProvider)?.normalizedReasoningEffort,
      '',
    );
  });
}
