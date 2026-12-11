import 'dart:convert';
import 'dart:io';

import 'package:agy_client/agy_client.dart';
import 'package:test/test.dart';

void main() {
  group('mcpFunctionName', () {
    test('prefixes and keeps underscores', () {
      expect(
        mcpFunctionName('concat', 'timeline_read'),
        'concat__timeline_read',
      );
      expect(mcpFunctionName('concat', 'clip_motion'), 'concat__clip_motion');
    });

    test('folds characters providers reject', () {
      expect(mcpFunctionName('my.server', 'tool.name'), 'my_server__tool_name');
      expect(mcpFunctionName('concat', 'a/b'), 'concat__a_b');
    });

    test('empty sides collapse sensibly', () {
      expect(mcpFunctionName('', 'x'), 'x');
      expect(mcpFunctionName('concat', ''), 'concat');
      expect(mcpFunctionName('', ''), 'mcp_tool');
    });
  });

  group('mcpToolToOpenAiFunction', () {
    test('passes an object inputSchema through', () {
      final def = mcpToolToOpenAiFunction(
        const McpToolDescriptor(
          name: 'timeline_read',
          description: 'Read the timeline',
          inputSchema: {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
            },
            'required': ['path'],
          },
        ),
        functionName: 'concat__timeline_read',
      );
      expect(def['type'], 'function');
      final fn = def['function']! as Map<String, dynamic>;
      expect(fn['name'], 'concat__timeline_read');
      expect(fn['description'], 'Read the timeline');
      final params = fn['parameters']! as Map<String, dynamic>;
      expect(params['required'], ['path']);
    });

    test('falls back to an empty object schema and description', () {
      final def = mcpToolToOpenAiFunction(
        const McpToolDescriptor(name: 'animations_list'),
        functionName: 'concat__animations_list',
      );
      final fn = def['function']! as Map<String, dynamic>;
      expect(fn['description'], contains('animations_list'));
      expect(fn['parameters'], {'type': 'object', 'properties': {}});
    });
  });

  group('McpHttpClient against a loopback fake', () {
    late HttpServer server;
    late Uri uri;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      uri = Uri.parse('http://127.0.0.1:${server.port}/mcp');
      server.listen((request) async {
        final body = await utf8.decodeStream(request);
        final rpc = jsonDecode(body) as Map<String, dynamic>;
        final id = rpc['id'];
        final method = rpc['method']?.toString() ?? '';
        final Map<String, dynamic> result;
        if (method == 'initialize') {
          result = {
            'protocolVersion': '2025-06-18',
            'capabilities': <String, dynamic>{},
            'serverInfo': {'name': 'concat', 'version': 'fake'},
          };
        } else if (method == 'tools/list') {
          result = {
            'tools': [
              {
                'name': 'timeline_read',
                'description': 'Read the timeline',
                'inputSchema': {
                  'type': 'object',
                  'properties': {
                    'path': {'type': 'string'},
                  },
                  'required': ['path'],
                },
              },
            ],
          };
        } else if (method == 'tools/call') {
          final params = (rpc['params'] as Map?)?.cast<String, dynamic>() ?? {};
          result = {
            'content': [
              {'type': 'text', 'text': jsonEncode(params['arguments'] ?? {})},
            ],
            'isError': false,
          };
        } else {
          result = {};
        }
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
        await request.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('probeServer lists tools and callTool round-trips', () async {
      final client = McpHttpClient();
      addTearDown(client.close);
      final probe = await client.probeServer(
        uri,
        headers: const {'Authorization': 'Bearer test-token'},
        timeout: const Duration(seconds: 5),
      );
      expect(probe.ok, isTrue, reason: probe.error);
      expect(probe.serverName, 'concat');
      expect(probe.tools, hasLength(1));
      expect(probe.tools.single.name, 'timeline_read');

      final fn = mcpToolToOpenAiFunction(
        probe.tools.single,
        functionName: mcpFunctionName('concat', probe.tools.single.name),
      );
      expect(
        (fn['function']! as Map<String, dynamic>)['name'],
        'concat__timeline_read',
      );

      final resp = await client.callTool(
        uri,
        name: 'timeline_read',
        arguments: const {'path': '/tmp/Cut'},
        headers: const {'Authorization': 'Bearer test-token'},
        timeout: const Duration(seconds: 5),
      );
      final result = (resp['result'] as Map).cast<String, dynamic>();
      final content = result['content'] as List;
      expect(
        (content.first as Map)['text'],
        contains('/tmp/Cut'),
      );
    });
  });
}
