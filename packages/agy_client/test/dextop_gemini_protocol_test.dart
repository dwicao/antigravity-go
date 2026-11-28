import 'dart:io';

import 'package:agy_client/agy_client.dart';
import 'package:test/test.dart';

void main() {
  group('OpenAiProviderConfig Dextop transport', () {
    test('normalizes /mcp URL and round-trips transportKind', () {
      const bare = OpenAiProviderConfig(
        id: 'd1',
        name: 'Dextop Gemini Web',
        baseUrl: 'http://127.0.0.1:38901',
        modelId: 'gemini-web',
        transportKind: ProviderTransportKind.dextopMcpGeminiWeb,
      );
      expect(bare.isDextopGeminiWeb, isTrue);
      expect(bare.isLocalEndpoint, isTrue);
      expect(bare.mcpEndpointUri.toString(), 'http://127.0.0.1:38901/mcp');

      final roundtrip = OpenAiProviderConfig.fromJson(bare.toJson());
      expect(roundtrip.transportKind, ProviderTransportKind.dextopMcpGeminiWeb);
      expect(roundtrip.mcpEndpointUri.toString(), 'http://127.0.0.1:38901/mcp');
      expect(roundtrip.isSafeMcpTransport, isTrue);

      const unsafe = OpenAiProviderConfig(
        id: 'd2',
        name: 'Unsafe Public HTTP',
        baseUrl: 'http://public.example.com/mcp',
        modelId: 'gemini-web',
        transportKind: ProviderTransportKind.dextopMcpGeminiWeb,
      );
      expect(unsafe.isSafeMcpTransport, isFalse);

      const safeTls = OpenAiProviderConfig(
        id: 'd3',
        name: 'Safe HTTPS',
        baseUrl: 'https://public.example.com/mcp',
        modelId: 'gemini-web',
        transportKind: ProviderTransportKind.dextopMcpGeminiWeb,
      );
      expect(safeTls.isSafeMcpTransport, isTrue);
    });
  });

  group('DextopGeminiProtocol', () {
    test('parses nested-brace JSON & HTML-escaped tool_call tags without truncation', () {
      const nestedReply = '''
Applying edit:
&lt;tool_call&gt;{"name":"edit_file","arguments":{"path":"a.dart","old_string":"void f() { print('1'); }","new_string":"void f() { print(\\"2\\"); }"}}&lt;/tool_call&gt;
Done!
''';
      final parsed = DextopGeminiProtocol.parseToolCalls(nestedReply);
      expect(parsed.calls.length, 1);
      expect(parsed.calls[0].name, 'edit_file');
      expect(parsed.calls[0].arguments['old_string'], "void f() { print('1'); }");
      expect(parsed.visibleText, 'Applying edit:\n\nDone!');

      final delta = DextopGeminiProtocol.buildToolResultsDeltaPrompt([
        (callId: 'c1', name: 'read_file', content: 'tag </tool_result> inside file'),
      ]);
      expect(delta, contains(r'<\/tool_result>'));
    });
    test('parses <tool_call> and ```mcp_call``` blocks while keeping prose', () {
      const reply = '''
I will check the target file first.
<tool_call>{"name":"read_file","arguments":{"path":"lib/main.dart","start_line":1,"limit":40}}</tool_call>

And list tests:
```mcp_call
{"tool":"list_dir","arguments":{"path":"test"}}
```
Done scanning plan.
''';
      final parsed = DextopGeminiProtocol.parseToolCalls(reply);
      expect(parsed.calls.length, 2);
      expect(parsed.calls[0].name, 'read_file');
      expect(parsed.calls[0].arguments['path'], 'lib/main.dart');
      expect(parsed.calls[1].name, 'list_dir');
      expect(parsed.visibleText, contains('I will check the target file first.'));
      expect(parsed.visibleText, contains('Done scanning plan.'));
      expect(parsed.visibleText, isNot(contains('<tool_call>')));
    });

    test('extracts nested replyText from Dextop MCP tools/call result', () {
      final rpc = {
        'jsonrpc': '2.0',
        'id': 2,
        'result': {
          'isError': false,
          'content': [
            {
              'type': 'text',
              'text':
                  '{"ok":true,"replyText":"Hello from Gemini Web","streamingComplete":true,"elapsedMs":1420}',
            },
          ],
        },
      };
      final parsed = DextopGeminiProtocol.parseDextopGeminiResponse(rpc);
      expect(parsed.ok, isTrue);
      expect(parsed.replyText, 'Hello from Gemini Web');
      expect(parsed.streamingComplete, isTrue);
    });

    test('computes safe stream end before incomplete or starting tool_call tags', () {
      const partial = 'Reading file now...\n<tool_call>{"name":"read_file"';
      final endIdx = DextopGeminiProtocol.computeSafeStreamEndIndex(partial);
      expect(partial.substring(0, endIdx), 'Reading file now...\n');

      const trailingLt = 'Checking <tool_';
      final endLt = DextopGeminiProtocol.computeSafeStreamEndIndex(trailingLt);
      expect(trailingLt.substring(0, endLt), 'Checking ');
    });
  });

  group('ProjectMemoryStore', () {
    test('appends deduplicated entries, loads prompt block, and clears cleanly', () async {
      final tmp = await Directory.systemTemp.createTemp('proj_mem_test_');
      addTearDown(() => tmp.delete(recursive: true));

      final r1 = await ProjectMemoryStore.appendNote(tmp.path, 'Run flutter test before push');
      expect(r1.added, isTrue);
      expect(r1.totalEntries, 1);

      final rDup = await ProjectMemoryStore.appendNote(tmp.path, '  run flutter   test before push ');
      expect(rDup.added, isFalse);
      expect(rDup.totalEntries, 1);

      final promptBlock = await ProjectMemoryStore.loadForPrompt(tmp.path);
      expect(promptBlock, contains('<project_memory path=".agy/memory/MEMORY.md">'));
      expect(promptBlock, contains('Run flutter test before push'));

      expect(await ProjectMemoryStore.clear(tmp.path), isTrue);
      expect(await ProjectMemoryStore.loadForPrompt(tmp.path), isEmpty);
    });
  });
}
