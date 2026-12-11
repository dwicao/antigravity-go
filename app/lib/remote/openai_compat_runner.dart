import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:agy_client/agy_client.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import '../runtime/runtime_bridge.dart';
import '../ui/chat/secret_mask.dart';
import 'ssh_agy_runner.dart';
import 'ssh_host.dart';

class _TurnControl {
  _TurnControl();
  http.Client? client;
  McpHttpClient? mcpClient;
  bool cancelled = false;
  final Map<Object, Completer<String?>> pendingPermissions = {};

  void cancel() {
    cancelled = true;
    try {
      client?.close();
    } catch (_) {}
    client = null;
    try {
      mcpClient?.close();
    } catch (_) {}
    mcpClient = null;
    for (final c in pendingPermissions.values) {
      if (!c.isCompleted) c.complete('reject_once');
    }
    pendingPermissions.clear();
  }
}

/// Runs OpenAI-compatible `/v1/chat/completions` turns with SSE streaming,
/// reasoning/think-block extraction, vision image attachments, interactive
/// permission gating, pass-by-reference tool output variables (`$v_*`), and an
/// agentic tool loop (`run_command`, `read_file`, `write_file`, `list_dir`,
/// `inspect_var`, `delegate_subagent`) against either the local Android
/// workspace or an SSH host.
class OpenAiCompatRunner {
  OpenAiCompatRunner._();
  static final OpenAiCompatRunner instance = OpenAiCompatRunner._();

  final Map<String, _TurnControl> _activeTurns = {};
  int _nextReqId = 1000;

  // Canonical-path cache for lazy instruction collection (called per
  // file-access tool): workspace/ancestor dirs don't change within a
  // session, so resolveSymbolicLinks runs once per distinct path.
  final Map<String, String> _canonPathCache = {};

  Future<String> _canonicalDir(String path) async {
    final hit = _canonPathCache[path];
    if (hit != null) return hit;
    final canon = await Directory(path).resolveSymbolicLinks();
    if (_canonPathCache.length >= 256) _canonPathCache.clear();
    _canonPathCache[path] = canon;
    return canon;
  }

  static const int _maxToolRounds = 16;

  /// Concat MCP tools that change nothing, so a turn may call them
  /// without the approval card `run_command`/`edit_file` get. Every
  /// other `concat__*` tool mutates a project, a file or a running
  /// job and asks first (unless permissions were skipped).
  static const _concatReadOnlyTools = {
    'concat_version',
    'project_list',
    'project_get',
    'project_document',
    'timeline_read',
    'media_probe',
    'effects_list',
    'animations_list',
    'shapes_list',
    'template_list',
    'captions_list',
    'captions_styles',
    'models_list',
    'export_status',
    'job_status',
    'clips_bounds',
    'media_peaks',
    'media_filmstrip',
  };

  static List<Map<String, dynamic>> _toolDefinitions({
    bool includeVariables = true,
    bool includeSubagent = true,
    List<Map<String, dynamic>> extraToolDefinitions = const [],
  }) =>
      [
        ...extraToolDefinitions,
        {
          'type': 'function',
          'function': {
            'name': 'run_command',
            'description':
                'Run a shell command in the active project workspace directory.',
            'parameters': {
              'type': 'object',
              'properties': {
                'command': {
                  'type': 'string',
                  'description': 'Shell command to execute',
                },
                'cwd': {
                  'type': 'string',
                  'description': 'Optional working directory override',
                },
                if (includeVariables)
                  'stdin': {
                    'type': 'string',
                    'description':
                        'Optional stdin payload (can reference \$var directly, e.g. "\$v_cmd_1")',
                  },
                if (includeVariables)
                  'save_as': {
                    'type': 'string',
                    'description': 'Optional custom variable name to store output',
                  },
              },
              'required': ['command'],
            },
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'read_file',
            'description':
                'Read a text file (or specific line slice) in the workspace or device.',
            'parameters': {
              'type': 'object',
              'properties': {
                'path': {
                  'type': 'string',
                  'description': 'File path (absolute or workspace-relative)',
                },
                'start_line': {
                  'type': 'integer',
                  'description': 'Optional 1-based start line for sliced reads',
                },
                'limit': {
                  'type': 'integer',
                  'description': 'Optional max lines to read from start_line',
                },
                if (includeVariables)
                  'force_reread': {
                    'type': 'boolean',
                    'description': 'Set true to bypass Read-Once session cache',
                  },
                if (includeVariables)
                  'save_as': {
                    'type': 'string',
                    'description': 'Optional custom variable name to store file content',
                  },
              },
              'required': ['path'],
            },
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'edit_file',
            'description':
                'Surgically replace a unique text block in an existing file (saves tokens vs write_file). Fails if old_string is missing or ambiguous.',
            'parameters': {
              'type': 'object',
              'properties': {
                'path': {
                  'type': 'string',
                  'description': 'File path (absolute or workspace-relative)',
                },
                'old_string': {
                  'type': 'string',
                  'description': 'Exact existing text to replace',
                },
                'new_string': {
                  'type': 'string',
                  'description':
                      'Replacement text (can reference \$var variables directly)',
                },
                'replace_all': {
                  'type': 'boolean',
                  'description': 'Optional: replace every occurrence when true',
                },
              },
              'required': ['path', 'old_string', 'new_string'],
            },
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'write_file',
            'description':
                'Write full text content to a file (creating parent directories if needed).',
            'parameters': {
              'type': 'object',
              'properties': {
                'path': {
                  'type': 'string',
                  'description': 'Destination file path',
                },
                'content': {
                  'type': 'string',
                  'description':
                      'Complete text content to write (can reference \$var variables directly)',
                },
              },
              'required': ['path', 'content'],
            },
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'list_dir',
            'description': 'List files and folders inside a directory.',
            'parameters': {
              'type': 'object',
              'properties': {
                'path': {
                  'type': 'string',
                  'description': 'Directory path (defaults to workspace root)',
                },
                if (includeVariables)
                  'save_as': {
                    'type': 'string',
                    'description': 'Optional custom variable name',
                  },
              },
            },
          },
        },
        if (includeVariables)
          {
            'type': 'function',
            'function': {
              'name': 'inspect_var',
              'description':
                  'Inspect a line slice, JSON field/path, or regex grep on a stored \$v_* variable without loading all data into context.',
              'parameters': {
                'type': 'object',
                'properties': {
                  'name': {
                    'type': 'string',
                    'description':
                        'Variable name or path expression (e.g. "\$v_cmd_1", "\$v_cmd_1.items[0]")',
                  },
                  'start_line': {
                    'type': 'integer',
                    'description': '1-based start line for text slicing',
                  },
                  'limit': {
                    'type': 'integer',
                    'description': 'Max lines to return (default 120)',
                  },
                  'grep': {
                    'type': 'string',
                    'description': 'Optional case-insensitive regex filter',
                  },
                },
                'required': ['name'],
              },
            },
          },
        if (includeSubagent)
          {
            'type': 'function',
            'function': {
              'name': 'delegate_subagent',
              'description':
                  'Run a focused subagent task (parallelizable in batches). Pass large docs/data via \$v_* variable references.',
              'parameters': {
                'type': 'object',
                'properties': {
                  'role': {
                    'type': 'string',
                    'description': 'Short role name (e.g. "Security Auditor")',
                  },
                  'task': {
                    'type': 'string',
                    'description': 'Specific objective for this subagent',
                  },
                  'context': {
                    'type': 'string',
                    'description':
                        'Optional large payload or \$v_* variable reference passed to subagent',
                  },
                  'model': {
                    'type': 'string',
                    'description':
                        'Optional cheaper/faster model ID override for this subagent',
                  },
                  if (includeVariables)
                    'save_as': {
                      'type': 'string',
                      'description': 'Optional variable name for subagent output',
                    },
                },
                'required': ['role', 'task'],
              },
            },
          },
        {
          'type': 'function',
          'function': {
            'name': 'search_files',
            'description':
                'Search text/regex pattern across project source files (ignores .git, build, node_modules).',
            'parameters': {
              'type': 'object',
              'properties': {
                'pattern': {
                  'type': 'string',
                  'description': 'Regex or literal pattern to search for',
                },
                'path': {
                  'type': 'string',
                  'description': 'Optional subdirectory or file path (defaults to workspace root)',
                },
                if (includeVariables)
                  'save_as': {
                    'type': 'string',
                    'description': 'Optional variable name to store matches',
                  },
              },
              'required': ['pattern'],
            },
          },
        },
      ];

  static Map<String, String> _headers(String? apiKey) => {
        'Content-Type': 'application/json',
        'Accept': 'text/event-stream, application/json',
        if (apiKey != null && apiKey.trim().isNotEmpty)
          'Authorization': 'Bearer ${apiKey.trim()}',
      };

  Future<List<String>> fetchModels(
    OpenAiProviderConfig profile, {
    String? apiKey,
  }) async {
    if (profile.isDextopGeminiWeb) {
      return const ['gemini-web'];
    }
    final uri = profile.modelsUri;
    final res = await http
        .get(uri, headers: _headers(apiKey))
        .timeout(const Duration(seconds: 12));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('HTTP ${res.statusCode}: ${res.body}');
    }
    final decoded = jsonDecode(res.body);
    final rawList = decoded is Map ? (decoded['data'] ?? decoded['models']) : null;
    if (rawList is! List) return const [];
    final ids = <String>[];
    for (final item in rawList) {
      if (item is Map && item['id'] != null) {
        ids.add(item['id'].toString());
      } else if (item is String) {
        ids.add(item);
      }
    }
    ids.sort();
    return ids;
  }

  Future<String> testConnection(
    OpenAiProviderConfig profile, {
    String? apiKey,
  }) async {
    if (profile.isDextopGeminiWeb) {
      if (!profile.isSafeMcpTransport) {
        throw Exception(
          'Unsafe MCP endpoint URL: use https:// for remote hosts or http:// for localhost/LAN',
        );
      }
      final mcpClient = McpHttpClient();
      try {
        final hdrs = <String, String>{
          if (apiKey != null && apiKey.trim().isNotEmpty)
            'Authorization': 'Bearer ${apiKey.trim()}',
        };
        final probe = await mcpClient.probeServer(
          profile.mcpEndpointUri,
          headers: hdrs,
        );
        if (!probe.ok) {
          throw Exception(probe.error ?? 'Dextop MCP handshake failed');
        }
        final hasGeminiTool = probe.tools.any((t) => t.name == 'gemini_web_prompt');
        if (!hasGeminiTool) {
          return 'Dextop MCP OK (${probe.tools.length} tools), but update Dextop for gemini_web_prompt';
        }
        final statusRpc = await mcpClient.callTool(
          profile.mcpEndpointUri,
          name: 'gemini_web_status',
          arguments: const {'openIfMissing': false},
          headers: hdrs,
          sessionId: probe.sessionId,
          timeout: const Duration(seconds: 15),
        );
        final statusText = (statusRpc['result']?['content'] as List?)
                ?.whereType<Map>()
                .map((e) => e['text']?.toString() ?? '')
                .join('\n') ??
            '';
        if (statusText.contains('"composerReady":true')) {
          return 'Dextop MCP OK (${probe.tools.length} tools) • Gemini Web ready';
        }
        return 'Dextop MCP OK (${probe.tools.length} tools) • Open & sign in at gemini.google.com in Dextop';
      } finally {
        mcpClient.close();
      }
    }
    try {
      final models = await fetchModels(profile, apiKey: apiKey);
      if (models.isNotEmpty) {
        final hasSelected = models.contains(profile.modelId);
        return hasSelected
            ? 'Connected (${models.length} models; "${profile.modelId}" ready)'
            : 'Connected (${models.length} models found)';
      }
    } catch (_) {
      // Some proxies omit GET /models; verify via a minimal /chat/completions call.
    }

    final res = await http
        .post(
          profile.chatCompletionsUri,
          headers: _headers(apiKey),
          body: jsonEncode({
            'model': profile.modelId,
            'messages': const [
              {'role': 'user', 'content': 'ping'},
            ],
            'max_tokens': 4,
            'stream': false,
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('HTTP ${res.statusCode}: ${res.body}');
    }
    return 'Connected to "${profile.modelId}" at ${profile.normalizedBaseUrl}';
  }

  Future<bool> resolvePermission({
    required String turnId,
    required Object requestId,
    required String optionId,
  }) async {
    final ctrl = _activeTurns[turnId];
    if (ctrl == null) return false;
    final completer = ctrl.pendingPermissions.remove(requestId);
    if (completer == null || completer.isCompleted) return false;
    completer.complete(optionId);
    return true;
  }

  Future<void> cancelActive({String? turnId}) async {
    if (turnId != null) {
      _activeTurns.remove(turnId)?.cancel();
      return;
    }
    for (final c in _activeTurns.values.toList()) {
      c.cancel();
    }
    _activeTurns.clear();
  }

  static String? _imageMimeForPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    return null;
  }

  Future<dynamic> _buildUserContent({
    required String prompt,
    required List<String> attachments,
    required bool supportsVision,
  }) async {
    if (!supportsVision || attachments.isEmpty) return prompt;
    final blocks = <Map<String, dynamic>>[
      {'type': 'text', 'text': prompt},
    ];
    var hasImage = false;
    for (final path in attachments) {
      final mime = _imageMimeForPath(path);
      if (mime == null) continue;
      final file = File(path);
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      final len = stat.size;
      if (len <= 0 || len > 4 * 1024 * 1024) continue;
      try {
        final b64 = base64Encode(await file.readAsBytes());
        blocks.add({
          'type': 'image_url',
          'image_url': {'url': 'data:$mime;base64,$b64'},
        });
        hasImage = true;
      } catch (_) {}
    }
    return hasImage ? blocks : prompt;
  }

  @visibleForTesting
  static List<Map<String, String>> trimHistoryForBudget(
    List<({String role, String text})> history, {
    bool quotaSaverEnabled = false,
    int contextWindowTokens = 128000,
  }) {
    if (history.isEmpty) return const [];
    final nonEmpty = history.where((h) => h.text.trim().isNotEmpty).toList();
    if (nonEmpty.isEmpty) return const [];

    final maxTurns = nonEmpty.length > 24
        ? nonEmpty.sublist(nonEmpty.length - 24)
        : nonEmpty;
    final defaultBudget = quotaSaverEnabled ? 20000 : 48000;
    final budgetChars = math.min(
      defaultBudget,
      math.max(4000, contextWindowTokens * 2),
    );

    final reversedOut = <Map<String, String>>[];
    var usedChars = 0;
    for (var i = maxTurns.length - 1; i >= 0; i--) {
      final h = maxTurns[i];
      final distanceFromEnd = maxTurns.length - 1 - i;
      final perMsgCap = distanceFromEnd < 2 ? 6000 : 1200;
      var text = h.text.trim();
      if (text.length > perMsgCap) {
        text = '${text.substring(0, perMsgCap)}\n...[trimmed in history]';
      }
      if (reversedOut.isNotEmpty && usedChars + text.length > budgetChars) {
        break;
      }
      reversedOut.add({
        'role': h.role == 'assistant' ? 'assistant' : 'user',
        'content': text,
      });
      usedChars += text.length;
    }
    return reversedOut.reversed.toList();
  }

  Stream<AgyChatEvent> runPrompt({
    required OpenAiProviderConfig profile,
    required String? apiKey,
    required String turnId,
    required String prompt,
    required String workspacePath,
    required bool dangerouslySkipPermissions,
    String systemInstructions = '',
    String? remoteConversationId,
    List<({String role, String text})> history = const [],
    List<String> attachments = const [],
    SshHostConfig? sshHost,
    String? sshPassword,
    String? sshPrivateKey,
    FutureOr<void> Function(String fp)? onTrustFirstKey,
    ToolVariableStore? variableStore,
    bool toolVariablesEnabled = true,
    bool quotaSaverEnabled = false,
    String? reasoningEffort,
    bool allowSubagentDelegation = true,
    List<CustomizationItem> customizations = const [],
    http.Client? httpClient,
    Future<({bool ok, String output})> Function(
      String name,
      Map<String, dynamic> args,
    )? toolExecutorOverride,
  }) async* {
    final ctrl = _TurnControl();
    _activeTurns[turnId]?.cancel();
    _activeTurns[turnId] = ctrl;
    final startedAt = DateTime.now();
    final ownsHttpClient = httpClient == null;
    final client = httpClient ?? http.Client();
    ctrl.client = ownsHttpClient ? client : null;
    final varStore = variableStore ??
        ToolVariableStore(
          enabled: toolVariablesEnabled,
          inlineThresholdChars: quotaSaverEnabled ? 900 : 1200,
        );
    varStore.enabled = toolVariablesEnabled;

    // Concat video editing: when a Concat binary is installed on this
    // device, the Kotlin bridge serves Concat's own MCP tools over
    // loopback HTTP (see ConcatMcpServer). Probe it once per turn and
    // expose its tools as `concat__*` functions beside the harness's
    // own. Local turns only - on an SSH host (or the Dextop Gemini Web
    // path, which has its own MCP session) the phone's editor, and
    // the phone's project folders, are not the turn's workspace.
    McpHttpClient? concatClient;
    Uri? concatUri;
    Map<String, String> concatHeaders = const {};
    String? concatSessionId;
    final concatTools = <String>{};
    var concatToolDefs = <Map<String, dynamic>>[];
    if (sshHost == null &&
        !profile.isDextopGeminiWeb &&
        profile.supportsTools) {
      try {
        final endpoint = await RuntimeBridge.instance
            .getConcatMcpEndpoint()
            .timeout(const Duration(seconds: 3));
        final url = endpoint['url']?.toString().trim() ?? '';
        if (url.isNotEmpty) {
          final parsed = Uri.tryParse(url);
          if (parsed != null) {
            final token = endpoint['authToken']?.toString().trim() ?? '';
            final client = McpHttpClient();
            final probe = await client.probeServer(
              parsed,
              headers: {
                if (token.isNotEmpty) 'Authorization': 'Bearer $token',
              },
              timeout: const Duration(seconds: 4),
            );
            if (probe.ok && probe.tools.isNotEmpty) {
              concatClient = client;
              ctrl.mcpClient ??= client;
              concatUri = parsed;
              concatHeaders = {
                if (token.isNotEmpty) 'Authorization': 'Bearer $token',
              };
              concatSessionId = probe.sessionId;
              concatToolDefs = [
                for (final tool in probe.tools)
                  mcpToolToOpenAiFunction(
                    tool,
                    functionName: mcpFunctionName('concat', tool.name),
                  ),
              ];
              concatTools.addAll(probe.tools.map((t) => t.name));
            } else {
              client.close();
            }
          }
        }
      } catch (_) {
        // Concat is optional: a missing or broken bridge must never
        // fail the turn - the agent simply has no video tools.
        concatClient?.close();
        concatClient = null;
        concatUri = null;
        concatTools.clear();
        concatToolDefs = const [];
      }
    }

    try {
      final ws = workspacePath.trim();
      final sysParts = <String>[
        'You are Antigravity running inside Antigravity Go.',
        if (ws.isNotEmpty) 'Active workspace directory: $ws',
        if (concatClient != null)
          'You also have Concat video-editing tools (`concat__*`, '
              'e.g. `concat__concat_version`, `concat__timeline_read`, '
              '`concat__clip_motion`, `concat__effects_list`, '
              '`concat__animations_list`, `concat__preview_frame`, '
              '`concat__export_wait`) that edit video projects with '
              'the Concat editor. Start with `concat__concat_version` '
              'then `concat__timeline_read`; check looks with '
              '`concat__preview_frame` before exporting. Project '
              '`path`/`file` arguments are absolute device paths.',
        if (quotaSaverEnabled)
          'Be concise; omit filler and redundant code restatements.',
        if (profile.supportsTools)
          'You have tools (`run_command`, `read_file`, `edit_file`, `write_file`, `list_dir`, `search_files`'
              '${toolVariablesEnabled ? ', `inspect_var`' : ''}'
              '${allowSubagentDelegation ? ', `delegate_subagent`' : ''}'
              ') to inspect, search, and edit files. Prefer `edit_file` over `write_file` for targeted changes.',
        if (profile.supportsTools && toolVariablesEnabled)
          varStore.systemPromptInstructions(
            hasSubagentTool: allowSubagentDelegation,
          ),
        if (systemInstructions.trim().isNotEmpty) systemInstructions.trim(),
        if (profile.systemPrompt.trim().isNotEmpty) profile.systemPrompt.trim(),
      ];

      final messages = <Map<String, dynamic>>[
        {'role': 'system', 'content': sysParts.join('\n')},
        ...trimHistoryForBudget(
          history,
          quotaSaverEnabled: quotaSaverEnabled,
          contextWindowTokens: profile.contextWindowTokens,
        ),
      ];
      final varsTail = (profile.supportsTools && toolVariablesEnabled)
          ? varStore.dynamicVarsContextNote()
          : '';
      final promptWithVarsTail =
          varsTail.isNotEmpty ? '$prompt\n\n$varsTail' : prompt;
      final userContent = await _buildUserContent(
        prompt: promptWithVarsTail,
        attachments: attachments,
        supportsVision: profile.supportsVision,
      );
      messages.add({'role': 'user', 'content': userContent});

      var totalIn = 0;
      var totalOut = 0;
      var totalCache = 0;
      var totalReasoning = 0;
      var lastCtxTokens = 0;
      final injectedRulePaths = <String>{};
      final fullResponse = StringBuffer();
      var includeStreamOptions = true;
      // Explicit per-turn effort wins over the profile default; ''/null
      // (after normalization) means "provider default" — nothing is sent.
      final effectiveReasoningEffort = OpenAiProviderConfig.normalizeReasoningEffort(
        reasoningEffort ?? profile.reasoningEffort,
      );
      var includeReasoningEffort = effectiveReasoningEffort.isNotEmpty;
      final isOpenRouterEndpoint = (Uri.tryParse(profile.normalizedBaseUrl)
                  ?.host
                  .toLowerCase() ??
              '')
          .contains('openrouter');
      final toolMsgMeta =
          <({int msgIndex, int round, String? varName, int rawChars})>[];

      McpHttpClient? dextopMcpClient;
      String? dextopMcpSessionId;
      var activeDextopTabId = '';
      var dextopPinnedReady = false;
      final roundToolResults = <({String callId, String name, String content})>[];
      if (profile.isDextopGeminiWeb) {
        dextopMcpClient = McpHttpClient();
        ctrl.mcpClient = dextopMcpClient;
        final rawRemote = remoteConversationId?.trim() ?? '';
        if (rawRemote.startsWith('dextop:')) {
          activeDextopTabId = rawRemote.substring('dextop:'.length).trim();
        }
      }

      for (var round = 0; round < _maxToolRounds; round++) {
        if (ctrl.cancelled) break;

        final parsedToolBatch = <({
          String callId,
          String name,
          Map<String, dynamic> rawArgs,
        })>[];

        if (profile.isDextopGeminiWeb) {
          if (!profile.isSafeMcpTransport) {
            yield const AgyErrorEvent(
              message:
                  'Blocked insecure remote HTTP MCP URL. Use https:// for remote hosts or http://127.0.0.1 for local Dextop.',
            );
            return;
          }
          final authHdr = <String, String>{
            if (apiKey != null && apiKey.trim().isNotEmpty)
              'Authorization': 'Bearer ${apiKey.trim()}',
          };
          Map<String, dynamic> rpcResp;
          try {
            if (dextopMcpSessionId == null) {
              final initResp = await dextopMcpClient!.sendRpc(
                profile.mcpEndpointUri,
                method: 'initialize',
                params: const {
                  'protocolVersion': '2025-03-26',
                  'capabilities': <String, dynamic>{},
                  'clientInfo': {
                    'name': 'antigravity-go',
                    'version': '1.0.65',
                  },
                },
                headers: authHdr,
                timeout: const Duration(seconds: 15),
              );
              dextopMcpSessionId = initResp.sessionId;
            }
          } catch (e) {
            if (ctrl.cancelled) return;
            yield AgyErrorEvent(
              message: AgySecretMask.mask(
                'Failed connecting to Dextop MCP (${profile.mcpEndpointUri}): $e',
              ),
            );
            return;
          }

          if (round == 0 && activeDextopTabId.isNotEmpty) {
            try {
              final statusRpc = await dextopMcpClient!.callTool(
                profile.mcpEndpointUri,
                name: 'gemini_web_status',
                arguments: {
                  'openIfMissing': false,
                  'tabId': activeDextopTabId,
                },
                headers: authHdr,
                sessionId: dextopMcpSessionId,
                timeout: const Duration(seconds: 6),
              );
              final st = DextopGeminiProtocol.parseDextopStatusResponse(statusRpc);
              if (st.ok && st.tabFound && st.composerReady && !st.isFreshChat) {
                dextopPinnedReady = true;
              } else {
                activeDextopTabId = '';
              }
            } catch (_) {
              activeDextopTabId = '';
            }
          }

          final sentPrompt = round == 0
              ? (dextopPinnedReady
                  ? DextopGeminiProtocol.buildPinnedTurnPrompt(
                      userPrompt: promptWithVarsTail,
                      supportsTools: profile.supportsTools,
                    )
                  : DextopGeminiProtocol.buildInitialPrompt(
                      systemInstructions: sysParts.join('\n'),
                      trimmedHistory: trimHistoryForBudget(
                        history,
                        quotaSaverEnabled: quotaSaverEnabled,
                        contextWindowTokens: profile.contextWindowTokens,
                      ),
                      userPrompt: promptWithVarsTail,
                      supportsTools: profile.supportsTools,
                      includeVariables: toolVariablesEnabled,
                      includeSubagent: allowSubagentDelegation,
                    ))
              : DextopGeminiProtocol.buildToolResultsDeltaPrompt(roundToolResults);
          roundToolResults.clear();

          try {
            rpcResp = await dextopMcpClient!.callTool(
              profile.mcpEndpointUri,
              name: 'gemini_web_prompt',
              arguments: {
                'prompt': sentPrompt,
                'newChat': round == 0 && !dextopPinnedReady,
                'openIfMissing': true,
                'async': true,
                'timeoutMs': 120000,
                if (activeDextopTabId.isNotEmpty) 'tabId': activeDextopTabId,
              },
              headers: authHdr,
              sessionId: dextopMcpSessionId,
              timeout: const Duration(seconds: 150),
            );
          } catch (e) {
            if (ctrl.cancelled) return;
            yield AgyErrorEvent(
              message: AgySecretMask.mask(
                'Error calling Dextop MCP (${profile.name}): $e',
              ),
            );
            return;
          }

          final submitRes = DextopGeminiProtocol.parseDextopSubmitResponse(rpcResp);
          if (!submitRes.ok) {
            yield AgyErrorEvent(
              message: AgySecretMask.mask(
                submitRes.error ?? 'Gemini Web returned an error',
              ),
            );
            return;
          }
          if (submitRes.tabId.isNotEmpty) {
            activeDextopTabId = submitRes.tabId;
          }

          final textExpander = StreamingVariableExpander(varStore);
          var streamedVisibleChars = 0;
          var finalReplyText = submitRes.replyText;

          if (submitRes.submitted) {
            final pollStart = DateTime.now();
            var stablePolls = 0;
            var lastPolledText = '';
            // Back off while the reply is unchanged (was: fixed 450ms
            // poll for up to 120s regardless of stability).
            var pollDelayMs = 450;
            while (!ctrl.cancelled &&
                DateTime.now().difference(pollStart).inMilliseconds < 120000) {
              await Future<void>.delayed(Duration(milliseconds: pollDelayMs));
              if (ctrl.cancelled) break;
              Map<String, dynamic> pollRpc;
              try {
                pollRpc = await dextopMcpClient.callTool(
                  profile.mcpEndpointUri,
                  name: 'gemini_web_poll',
                  arguments: {
                    if (activeDextopTabId.isNotEmpty) 'tabId': activeDextopTabId,
                    'prevResponseCount': submitRes.prevResponseCount,
                    'prevLastText': submitRes.prevLastText,
                  },
                  headers: authHdr,
                  sessionId: dextopMcpSessionId,
                  timeout: const Duration(seconds: 15),
                );
              } catch (e) {
                if (ctrl.cancelled) break;
                yield AgyErrorEvent(
                  message: AgySecretMask.mask(
                    'Error polling Dextop MCP (${profile.name}): $e',
                  ),
                );
                return;
              }

              final poll = DextopGeminiProtocol.parseDextopPollResponse(pollRpc);
              if (!poll.ok) {
                yield AgyErrorEvent(
                  message: AgySecretMask.mask(
                    poll.error ?? 'Gemini Web polling error',
                  ),
                );
                return;
              }
              if (poll.tabId.isNotEmpty) {
                activeDextopTabId = poll.tabId;
              }
              if (poll.sawNewResponse && poll.replyText.isNotEmpty) {
                finalReplyText = poll.replyText;
                final safeEnd =
                    DextopGeminiProtocol.computeSafeStreamEndIndex(poll.replyText);
                if (safeEnd > streamedVisibleChars) {
                  final rawDelta =
                      poll.replyText.substring(streamedVisibleChars, safeEnd);
                  final withRoundGap = (round > 0 && streamedVisibleChars == 0)
                      ? '\n\n$rawDelta'
                      : rawDelta;
                  streamedVisibleChars = safeEnd;
                  final expandedDelta = textExpander.addDelta(withRoundGap);
                  if (expandedDelta.isNotEmpty) {
                    fullResponse.write(expandedDelta);
                    yield AgyTextDeltaEvent(delta: expandedDelta);
                  }
                }
                if (!poll.streaming && poll.replyText == lastPolledText) {
                  stablePolls++;
                  pollDelayMs = stablePolls >= 2 ? 1800 : 900;
                  if (stablePolls >= 2 ||
                      (poll.streamingComplete && stablePolls >= 1)) {
                    break;
                  }
                } else {
                  stablePolls = 0;
                  pollDelayMs = 450;
                }
                lastPolledText = poll.replyText;
              }
            }

            if (ctrl.cancelled) {
              final stopClient = McpHttpClient();
              try {
                await stopClient.callTool(
                  profile.mcpEndpointUri,
                  name: 'gemini_web_stop',
                  arguments: {
                    if (activeDextopTabId.isNotEmpty) 'tabId': activeDextopTabId,
                  },
                  headers: authHdr,
                  sessionId: dextopMcpSessionId,
                  timeout: const Duration(seconds: 3),
                );
              } catch (_) {
              } finally {
                stopClient.close();
              }
              return;
            }
          }

          final extracted = DextopGeminiProtocol.parseToolCalls(finalReplyText);
          if (streamedVisibleChars == 0) {
            final visibleExpanded = textExpander.addDelta(extracted.visibleText) +
                textExpander.flush();
            if (visibleExpanded.isNotEmpty) {
              fullResponse.write(visibleExpanded);
              if (round > 0) {
                yield AgyTextDeltaEvent(delta: '\n\n$visibleExpanded');
              } else {
                yield AgyTextDeltaEvent(delta: visibleExpanded);
              }
            }
          } else {
            final remainingTail =
                extracted.visibleText.length > streamedVisibleChars
                    ? extracted.visibleText.substring(streamedVisibleChars)
                    : '';
            final tailOut = (remainingTail.isNotEmpty
                    ? textExpander.addDelta(remainingTail)
                    : '') +
                textExpander.flush();
            if (tailOut.isNotEmpty) {
              fullResponse.write(tailOut);
              yield AgyTextDeltaEvent(delta: tailOut);
            }
          }

          final estIn = (sentPrompt.length / 4).ceil();
          final estOut = (finalReplyText.length / 4).ceil();
          totalIn += estIn;
          totalOut += estOut;
          lastCtxTokens = estIn + estOut;

          if (!profile.supportsTools || extracted.calls.isEmpty || ctrl.cancelled) {
            break;
          }

          for (var i = 0; i < extracted.calls.length; i++) {
            final c = extracted.calls[i];
            parsedToolBatch.add((
              callId: 'dextop_${round}_$i',
              name: c.name,
              rawArgs: c.arguments,
            ));
          }
        } else {
          if (round >= 3 && toolMsgMeta.isNotEmpty) {
            final totalChars = messages.fold<int>(
              0,
              (sum, m) => sum + (m['content']?.toString().length ?? 0),
            );
            final foldLimit =
                (profile.isLocalEndpoint || quotaSaverEnabled) ? 20000 : 64000;
            if (totalChars > foldLimit) {
              for (final meta in toolMsgMeta) {
                if (meta.round < round - 2 && meta.rawChars > 360) {
                  final cur = messages[meta.msgIndex]['content']?.toString() ?? '';
                  if (!cur.startsWith('[older tool result collapsed')) {
                    final refNote = meta.varName != null
                        ? ' -> stored in \$${meta.varName} (use inspect_var)'
                        : '';
                    messages[meta.msgIndex] = {
                      ...messages[meta.msgIndex],
                      'content':
                          '[older tool result collapsed (${meta.rawChars} chars)$refNote]',
                    };
                  }
                }
              }
            }
          }

          final bodyMap = <String, dynamic>{
            'model': profile.modelId,
            'messages': messages,
            'stream': true,
            if (includeStreamOptions)
              'stream_options': const {'include_usage': true},
            if (includeReasoningEffort)
              'reasoning_effort': effectiveReasoningEffort,
            if (includeReasoningEffort && isOpenRouterEndpoint)
              'reasoning': {'effort': effectiveReasoningEffort},
            if (profile.supportsTools)
              'tools': _toolDefinitions(
                includeVariables: toolVariablesEnabled,
                includeSubagent: allowSubagentDelegation,
                extraToolDefinitions: concatToolDefs,
              ),
          };

          final req = http.Request('POST', profile.chatCompletionsUri)
            ..headers.addAll(_headers(apiKey))
            ..body = jsonEncode(bodyMap);

          http.StreamedResponse resp;
          try {
            resp = await client.send(req).timeout(const Duration(seconds: 45));
          } catch (e) {
            if (ctrl.cancelled) return;
            yield AgyErrorEvent(message: 'Network error calling ${profile.name}: $e');
            return;
          }

          if (resp.statusCode == 400) {
            final errBody = await resp.stream.bytesToString();
            final lowerErr = errBody.toLowerCase();
            if (includeStreamOptions && lowerErr.contains('stream_options')) {
              includeStreamOptions = false;
              round--;
              continue;
            }
            // Strict providers reject reasoning_effort on non-reasoning
            // models — retry the same round once without it.
            if (includeReasoningEffort && lowerErr.contains('reasoning')) {
              includeReasoningEffort = false;
              round--;
              continue;
            }
            yield AgyErrorEvent(
              message: 'HTTP 400 from ${profile.name}: $errBody',
              code: 400,
            );
            return;
          }

          if (resp.statusCode < 200 || resp.statusCode >= 300) {
            final errBody = await resp.stream.bytesToString();
            yield AgyErrorEvent(
              message: 'HTTP ${resp.statusCode} from ${profile.name}: $errBody',
              code: resp.statusCode,
            );
            return;
          }

          final parser = OpenAiSseParser();
          final roundText = StringBuffer();
          final textExpander = StreamingVariableExpander(varStore);
          final ctype = (resp.headers['content-type'] ?? '').toLowerCase();

          if (ctype.contains('application/json')) {
            final rawJson = await resp.stream.bytesToString();
            final slice = parser.parseLine(rawJson);
            if (slice?.errorMessage != null) {
              yield AgyErrorEvent(message: slice!.errorMessage!);
              return;
            }
            if (slice != null) {
              if (slice.thoughtDelta.isNotEmpty) {
                yield AgyThoughtDeltaEvent(delta: slice.thoughtDelta);
              }
              if (slice.textDelta.isNotEmpty) {
                roundText.write(slice.textDelta);
                final expanded = textExpander.addDelta(slice.textDelta);
                if (expanded.isNotEmpty) {
                  fullResponse.write(expanded);
                  yield AgyTextDeltaEvent(delta: expanded);
                }
              }
            }
          } else {
            final lines = resp.stream
                .transform(const Utf8Decoder(allowMalformed: true))
                .transform(const LineSplitter());
            await for (final line in lines) {
              if (ctrl.cancelled) break;
              final slice = parser.parseLine(line);
              if (slice == null) continue;
              if (slice.errorMessage != null) {
                yield AgyErrorEvent(message: slice.errorMessage!);
                return;
              }
              if (slice.thoughtDelta.isNotEmpty) {
                yield AgyThoughtDeltaEvent(
                  delta: slice.thoughtDelta,
                  stepUsage: slice.usage,
                );
              }
              if (slice.textDelta.isNotEmpty) {
                roundText.write(slice.textDelta);
                final expanded = textExpander.addDelta(slice.textDelta);
                if (expanded.isNotEmpty) {
                  fullResponse.write(expanded);
                  yield AgyTextDeltaEvent(
                    delta: expanded,
                    stepUsage: slice.usage,
                  );
                }
              }
            }
            final tail = parser.flushPendingTags();
            if (tail.thought.isNotEmpty) {
              yield AgyThoughtDeltaEvent(delta: tail.thought);
            }
            if (tail.text.isNotEmpty) {
              roundText.write(tail.text);
              final expandedTail = textExpander.addDelta(tail.text);
              if (expandedTail.isNotEmpty) {
                fullResponse.write(expandedTail);
                yield AgyTextDeltaEvent(delta: expandedTail);
              }
            }
          }

          final flushedText = textExpander.flush();
          if (flushedText.isNotEmpty) {
            fullResponse.write(flushedText);
            yield AgyTextDeltaEvent(delta: flushedText);
          }

          final u = parser.latestUsage;
          if (u != null) {
            totalIn += u.inputTokens;
            totalOut += u.outputTokens;
            totalCache += u.cacheReadTokens;
            totalReasoning += u.thinkingTokens;
            lastCtxTokens = u.contextTokens > 0
                ? u.contextTokens
                : (u.inputTokens + u.outputTokens);
          }

          final pendingTools = parser.orderedToolCalls;
          if (!profile.supportsTools || pendingTools.isEmpty || ctrl.cancelled) {
            break;
          }

          messages.add({
            'role': 'assistant',
            if (roundText.isNotEmpty) 'content': roundText.toString(),
            'tool_calls': [
              for (final tc in pendingTools)
                {
                  'id': tc.id.isNotEmpty ? tc.id : 'call_${tc.index}_$round',
                  'type': 'function',
                  'function': {
                    'name': tc.name,
                    'arguments': tc.argumentsBuffer.toString(),
                  },
                },
            ],
          });

          for (final tc in pendingTools) {
            parsedToolBatch.add((
              callId: tc.id.isNotEmpty ? tc.id : 'call_${tc.index}_$round',
              name: tc.name,
              rawArgs: tc.parseArgumentsMap(),
            ));
          }
        }

        final preparedCalls = <({
          String callId,
          String name,
          Map<String, dynamic> displayArgs,
          Map<String, dynamic> resolvedArgs,
          bool needsApproval,
        })>[];

        for (final tc in parsedToolBatch) {
          final callId = tc.callId;
          final rawArgs = tc.rawArgs;
          final resolvedArgs = toolVariablesEnabled
              ? varStore.resolveArguments(rawArgs)
              : rawArgs;
          final isConcatCall = tc.name.startsWith('concat__');
          final needsApproval = !dangerouslySkipPermissions &&
              (isConcatCall
                  ? !_concatReadOnlyTools
                      .contains(tc.name.substring('concat__'.length))
                  : (tc.name == 'run_command' ||
                      tc.name == 'write_file' ||
                      tc.name == 'edit_file'));
          preparedCalls.add((
            callId: callId,
            name: tc.name,
            displayArgs: rawArgs,
            resolvedArgs: resolvedArgs,
            needsApproval: needsApproval,
          ));
          yield AgyToolCallEvent(
            callId: callId,
            toolName: tc.name,
            state: ToolCallState.running,
            parameters: rawArgs,
          );
        }

        Future<({bool ok, String output, double durationSeconds})> runPrepared(
          ({
            String callId,
            String name,
            Map<String, dynamic> displayArgs,
            Map<String, dynamic> resolvedArgs,
            bool needsApproval,
          }) call,
        ) async {
          if (ctrl.cancelled) {
            return (ok: false, output: 'Cancelled', durationSeconds: 0.0);
          }
          final tStart = DateTime.now();
          final exec = toolExecutorOverride != null
              ? await toolExecutorOverride(call.name, call.resolvedArgs)
              : await _executeTool(
                  name: call.name,
                  args: call.resolvedArgs,
                  workspacePath: ws,
                  profile: profile,
                  apiKey: apiKey,
                  dangerouslySkipPermissions: dangerouslySkipPermissions,
                  varStore: varStore,
                  sshHost: sshHost,
                  sshPassword: sshPassword,
                  sshPrivateKey: sshPrivateKey,
                  onTrustFirstKey: onTrustFirstKey,
                  httpClient: ownsHttpClient ? null : client,
                  concatClient: concatClient,
                  concatUri: concatUri,
                  concatHeaders: concatHeaders,
                  concatSessionId: concatSessionId,
                  concatTools: concatTools,
                );
          return (
            ok: exec.ok,
            output: exec.output,
            durationSeconds:
                DateTime.now().difference(tStart).inMilliseconds / 1000.0,
          );
        }

        final anyNeedsApproval = preparedCalls.any((c) => c.needsApproval);
        final List<({bool ok, String output, double durationSeconds})> results;

        if (!anyNeedsApproval && preparedCalls.length > 1) {
          // Execute independent read/inspect/subagent batch concurrently.
          results = await Future.wait([
            for (final c in preparedCalls) runPrepared(c),
          ]);
        } else {
          results = [];
          for (final c in preparedCalls) {
            if (ctrl.cancelled) break;
            if (c.needsApproval) {
              final tStart = DateTime.now();
              final reqId = 'perm-${_nextReqId++}';
              final completer = Completer<String?>();
              ctrl.pendingPermissions[reqId] = completer;
              yield AgyPermissionRequestEvent(
                requestId: reqId,
                toolName: c.name,
                title: c.name == 'run_command'
                    ? 'Approve shell command'
                    : c.name.startsWith('concat__')
                        ? 'Approve Concat ${c.name.substring('concat__'.length)}'
                        : c.name == 'edit_file'
                            ? 'Approve file edit'
                            : 'Approve file write',
                commandOrPath: (c.resolvedArgs['command'] ??
                        c.resolvedArgs['output'] ??
                        c.resolvedArgs['path'] ??
                        '')
                    .toString(),
                options: const [
                  PermissionOption(
                    optionId: 'allow_once',
                    name: 'Allow once',
                    kind: 'allow_once',
                  ),
                  PermissionOption(
                    optionId: 'reject_once',
                    name: 'Deny',
                    kind: 'reject_once',
                  ),
                ],
              );
              final choice = await completer.future;
              if (ctrl.cancelled) break;
              final approved = choice != null && !choice.startsWith('reject');
              if (!approved) {
                results.add((
                  ok: false,
                  output: 'Permission denied by user.',
                  durationSeconds:
                      DateTime.now().difference(tStart).inMilliseconds / 1000.0,
                ));
                continue;
              }
              final exec = toolExecutorOverride != null
                  ? await toolExecutorOverride(c.name, c.resolvedArgs)
                  : await _executeTool(
                      name: c.name,
                      args: c.resolvedArgs,
                      workspacePath: ws,
                      profile: profile,
                      apiKey: apiKey,
                      dangerouslySkipPermissions: dangerouslySkipPermissions,
                      varStore: varStore,
                      sshHost: sshHost,
                      sshPassword: sshPassword,
                      sshPrivateKey: sshPrivateKey,
                      onTrustFirstKey: onTrustFirstKey,
                      httpClient: ownsHttpClient ? null : client,
                      concatClient: concatClient,
                      concatUri: concatUri,
                      concatHeaders: concatHeaders,
                      concatSessionId: concatSessionId,
                      concatTools: concatTools,
                    );
              results.add((
                ok: exec.ok,
                output: exec.output,
                durationSeconds:
                    DateTime.now().difference(tStart).inMilliseconds / 1000.0,
              ));
            } else {
              results.add(await runPrepared(c));
            }
          }
        }

        for (var i = 0; i < preparedCalls.length && i < results.length; i++) {
          final call = preparedCalls[i];
          final res = results[i];
          final saveAs = call.displayArgs['save_as']?.toString().trim();
          var effectiveOutput = res.output;
          if (res.ok &&
              (call.name == 'run_command' || call.name == 'search_files')) {
            effectiveOutput =
                ToolVariableStore.compressTerminalOutput(res.output);
          }
          if (res.ok &&
              (call.name == 'write_file' || call.name == 'edit_file')) {
            final editedPath = _resolvePath(
              (call.resolvedArgs['path'] ?? '').toString(),
              ws,
            );
            varStore.invalidateFilePath(editedPath);
          }

          var messageContent = effectiveOutput;
          var displayOutput = effectiveOutput;
          String? savedVarName;

          var handledReadCache = false;
          if (toolVariablesEnabled && res.ok && call.name == 'read_file') {
            final rawPath = (call.resolvedArgs['path'] ?? '').toString();
            final resolvedPath = _resolvePath(rawPath, ws);
            final startLine =
                (call.resolvedArgs['start_line'] as num?)?.toInt() ?? 0;
            final limit = (call.resolvedArgs['limit'] as num?)?.toInt() ?? 0;
            final forceReread = call.resolvedArgs['force_reread'] == true;
            if (!forceReread) {
              final hit = varStore.checkFileRead(
                path: resolvedPath,
                startLine: startLine,
                limit: limit,
                currentContent: effectiveOutput,
              );
              if (hit != null) {
                handledReadCache = true;
                savedVarName = hit.varName;
                messageContent =
                    '[READ-ONCE CACHE HIT: $resolvedPath is unchanged since earlier read (${hit.lineCount} lines, stored in \$${hit.varName}). Use inspect_var or pass force_reread:true if full text needed.]';
                displayOutput = messageContent;
              }
            }
          }

          if (!handledReadCache &&
              toolVariablesEnabled &&
              res.ok &&
              call.name != 'inspect_var' &&
              call.name != 'write_file' &&
              call.name != 'edit_file') {
            final target = (call.resolvedArgs['path'] ??
                    call.resolvedArgs['pattern'] ??
                    call.resolvedArgs['command'] ??
                    call.resolvedArgs['role'] ??
                    '')
                .toString();
            final entry = varStore.save(
              toolName: call.name,
              target: target,
              rawOutput: effectiveOutput,
              explicitName:
                  (saveAs != null && saveAs.isNotEmpty) ? saveAs : null,
            );
            savedVarName = entry.name;
            if (call.name == 'read_file') {
              final resolvedPath = _resolvePath(
                (call.resolvedArgs['path'] ?? '').toString(),
                ws,
              );
              final startLine =
                  (call.resolvedArgs['start_line'] as num?)?.toInt() ?? 0;
              final limit = (call.resolvedArgs['limit'] as num?)?.toInt() ?? 0;
              varStore.recordFileRead(
                path: resolvedPath,
                startLine: startLine,
                limit: limit,
                content: effectiveOutput,
                varName: entry.name,
              );
            }
            final isLockOrGen = call.name == 'read_file' &&
                ToolVariableStore.isLockOrGeneratedFile(target) &&
                ((call.resolvedArgs['start_line'] as num?)?.toInt() ?? 0) == 0;
            messageContent = varStore.formatToolResponse(
              entry,
              thresholdChars: isLockOrGen ? 350 : null,
              previewHead: isLockOrGen
                  ? 220
                  : (quotaSaverEnabled ? 320 : 450),
              previewTail: isLockOrGen
                  ? 120
                  : (quotaSaverEnabled ? 200 : 300),
            );
            displayOutput =
                '[var: \$${entry.name} · ${entry.summary}]\n$effectiveOutput';
          } else if (!handledReadCache && messageContent.length > 24000) {
            messageContent =
                '${messageContent.substring(0, 24000)}\n...[truncated]';
          }

          if (res.ok &&
              (call.name == 'read_file' || call.name == 'edit_file')) {
            final targetPath = _resolvePath(
              (call.resolvedArgs['path'] ?? '').toString(),
              ws,
            );
            final lazyRuleNote = await _collectLazyFileRulesNote(
              resolvedPath: targetPath,
              workspacePath: ws,
              customizations: customizations,
              seenPaths: injectedRulePaths,
              isRemoteSsh: sshHost != null,
            );
            if (lazyRuleNote.isNotEmpty) {
              messageContent = '$messageContent$lazyRuleNote';
            }
          }

          yield AgyToolCallEvent(
            callId: call.callId,
            toolName: call.name,
            state: res.ok ? ToolCallState.completed : ToolCallState.failed,
            parameters: call.displayArgs,
            output: res.ok ? displayOutput : null,
            errorMessage: res.ok ? null : effectiveOutput,
            durationSeconds: res.durationSeconds,
          );

          final msgIdx = messages.length;
          messages.add({
            'role': 'tool',
            'tool_call_id': call.callId,
            'content': messageContent,
          });
          if (profile.isDextopGeminiWeb) {
            roundToolResults.add((
              callId: call.callId,
              name: call.name,
              content: messageContent,
            ));
          }
          toolMsgMeta.add((
            msgIndex: msgIdx,
            round: round,
            varName: savedVarName,
            rawChars: messageContent.length,
          ));
        }
      }

      if (ctrl.cancelled) return;
      final durationSec =
          DateTime.now().difference(startedAt).inMilliseconds / 1000.0;
      final uncachedIn =
          totalCache > 0 && totalIn >= totalCache ? totalIn - totalCache : totalIn;
      yield AgyTurnResultEvent(
        conversationId: (profile.isDextopGeminiWeb && activeDextopTabId.isNotEmpty)
            ? 'dextop:$activeDextopTabId'
            : '',
        status: 'SUCCESS',
        response: fullResponse.toString(),
        durationSeconds: durationSec,
        usage: TokenUsage(
          inputTokens: uncachedIn,
          outputTokens: totalOut,
          cacheReadTokens: totalCache,
          thinkingTokens: totalReasoning,
          totalTokens: totalIn + totalOut,
          contextTokens: lastCtxTokens,
        ),
      );
    } finally {
      if (_activeTurns[turnId] == ctrl) {
        _activeTurns.remove(turnId);
      }
      ctrl.cancel();
    }
  }

  static String _resolvePath(String rawPath, String workspacePath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return workspacePath;
    if (trimmed.startsWith('/') || trimmed.startsWith('~')) return trimmed;
    if (workspacePath.isEmpty) return trimmed;
    return workspacePath.endsWith('/')
        ? '$workspacePath$trimmed'
        : '$workspacePath/$trimmed';
  }

  Future<({bool ok, String output})> _executeTool({
    required String name,
    required Map<String, dynamic> args,
    required String workspacePath,
    required OpenAiProviderConfig profile,
    required String? apiKey,
    required bool dangerouslySkipPermissions,
    required ToolVariableStore varStore,
    SshHostConfig? sshHost,
    String? sshPassword,
    String? sshPrivateKey,
    FutureOr<void> Function(String fp)? onTrustFirstKey,
    http.Client? httpClient,
    McpHttpClient? concatClient,
    Uri? concatUri,
    Map<String, String> concatHeaders = const {},
    String? concatSessionId,
    Set<String> concatTools = const {},
  }) async {
    try {
      switch (name) {
        case 'search_files':
          final pattern = (args['pattern'] ?? '').toString().trim();
          if (pattern.isEmpty) {
            return (ok: false, output: 'Empty search pattern');
          }
          final rawPath = (args['path'] ?? '').toString().trim();
          final targetPath = rawPath.isEmpty
              ? (workspacePath.isEmpty ? '.' : workspacePath)
              : _resolvePath(rawPath, workspacePath);
          final qPattern = "'${pattern.replaceAll("'", "'\\''")}'";
          final qPath = "'${targetPath.replaceAll("'", "'\\''")}'";
          final grepCmd =
              'grep -rnI --exclude-dir=.git --exclude-dir=.dart_tool --exclude-dir=build --exclude-dir=dist --exclude-dir=node_modules --exclude-dir=.gradle --exclude-dir=target --exclude-dir=.venv --exclude-dir=__pycache__ --exclude="*.lock" --exclude="package-lock.json" --exclude="*.min.js" --exclude="*.min.css" --exclude="*.g.dart" --exclude="*.freezed.dart" -e $qPattern $qPath 2>/dev/null | head -n 120';
          final out = sshHost != null
              ? await SshAgyRunner.instance.runRemoteCommand(
                  host: sshHost,
                  command: grepCmd,
                  cwd: workspacePath,
                  password: sshPassword,
                  privateKeyPem: sshPrivateKey,
                  onTrustFirstKey: onTrustFirstKey,
                )
              : await RuntimeBridge.instance.runShellCommand(
                  command: grepCmd,
                  cwd: workspacePath.isEmpty ? null : workspacePath,
                );
          return (
            ok: true,
            output: out.trim().isEmpty ? '(no matches for /$pattern/)' : out.trim(),
          );

        case 'inspect_var':
          final varName = (args['name'] ?? '').toString().trim();
          if (varName.isEmpty) {
            return (ok: false, output: 'Missing variable name');
          }
          final startLine = (args['start_line'] as num?)?.toInt();
          final limit = (args['limit'] as num?)?.toInt();
          final grep = args['grep']?.toString();
          return (
            ok: true,
            output: varStore.inspect(
              varName,
              startLine: startLine,
              limit: limit,
              grep: grep,
            ),
          );

        case 'delegate_subagent':
          final role = (args['role'] ?? 'Subagent').toString().trim();
          final task = (args['task'] ?? '').toString().trim();
          final ctx = (args['context'] ?? '').toString().trim();
          final modelOverride = (args['model'] ?? '').toString().trim();
          final targetSubModel = modelOverride.isNotEmpty
              ? modelOverride
              : profile.effectiveSubagentModelId;
          final subProfile = targetSubModel != profile.modelId
              ? profile.copyWith(modelId: targetSubModel)
              : profile;
          if (task.isEmpty) {
            return (ok: false, output: 'Subagent task cannot be empty');
          }
          final subPrompt = ctx.isEmpty ? task : '$task\n\n[Context]\n$ctx';
          final subOut = StringBuffer();
          String? subErr;
          await for (final evt in runPrompt(
            profile: subProfile,
            apiKey: apiKey,
            turnId: 'sub-${_nextReqId++}',
            prompt: subPrompt,
            workspacePath: workspacePath,
            dangerouslySkipPermissions: dangerouslySkipPermissions,
            systemInstructions:
                'You are a focused subagent playing role "$role". '
                'Complete the assigned task concisely and return only verified findings/results.',
            variableStore: varStore,
            toolVariablesEnabled: varStore.enabled,
            allowSubagentDelegation: false,
            sshHost: sshHost,
            sshPassword: sshPassword,
            sshPrivateKey: sshPrivateKey,
            onTrustFirstKey: onTrustFirstKey,
            httpClient: httpClient,
          )) {
            if (evt is AgyTextDeltaEvent) {
              subOut.write(evt.delta);
            } else if (evt is AgyErrorEvent) {
              subErr = evt.message;
            }
          }
          if (subErr != null && subOut.isEmpty) {
            return (ok: false, output: 'Subagent [$role] error: $subErr');
          }
          final finalSub = subOut.toString().trim();
          return (
            ok: true,
            output: finalSub.isEmpty ? '(subagent returned no text)' : finalSub,
          );

        case 'run_command':
          var cmd = (args['command'] ?? '').toString().trim();
          if (cmd.isEmpty) return (ok: false, output: 'Empty command');
          final stdinPayload = args['stdin']?.toString();
          if (stdinPayload != null && stdinPayload.isNotEmpty) {
            final b64 = base64Encode(utf8.encode(stdinPayload));
            cmd = 'printf %s "$b64" | base64 -d | ( $cmd )';
          }
          final cwd = args['cwd']?.toString().trim();
          final effCwd =
              (cwd != null && cwd.isNotEmpty) ? cwd : workspacePath;
          if (sshHost != null) {
            final out = await SshAgyRunner.instance.runRemoteCommand(
              host: sshHost,
              command: cmd,
              cwd: effCwd,
              password: sshPassword,
              privateKeyPem: sshPrivateKey,
              onTrustFirstKey: onTrustFirstKey,
            );
            return (ok: true, output: out.isEmpty ? '(no output)' : out);
          }
          final out = await RuntimeBridge.instance.runShellCommand(
            command: cmd,
            cwd: effCwd.isEmpty ? null : effCwd,
          );
          return (ok: true, output: out.isEmpty ? '(no output)' : out);

        case 'read_file':
          final rawPath = (args['path'] ?? '').toString();
          final path = _resolvePath(rawPath, workspacePath);
          final startLine = (args['start_line'] as num?)?.toInt() ?? 0;
          final limit = (args['limit'] as num?)?.toInt() ?? 0;
          final String content;
          if (sshHost != null) {
            final quoted = "'${path.replaceAll("'", "'\\''")}'";
            final start = startLine > 0 ? startLine : 1;
            final end = limit > 0 ? (start + limit - 1) : (start + 399);
            content = await SshAgyRunner.instance.runRemoteCommand(
              host: sshHost,
              command: 'sed -n "$start,${end}p" $quoted',
              cwd: workspacePath,
              password: sshPassword,
              privateKeyPem: sshPrivateKey,
              onTrustFirstKey: onTrustFirstKey,
            );
          } else {
            final full = await RuntimeBridge.instance.readWorkspaceFile(path);
            if (startLine > 0 || limit > 0) {
              final lines = full.split('\n');
              final from = (startLine > 0 ? startLine - 1 : 0).clamp(0, lines.length);
              final to = limit > 0
                  ? (from + limit).clamp(from, lines.length)
                  : lines.length;
              content = lines.sublist(from, to).join('\n');
            } else {
              content = full;
            }
          }
          return (ok: true, output: content);

        case 'edit_file':
          final rawPath = (args['path'] ?? '').toString();
          final oldStr = (args['old_string'] ?? '').toString();
          final newStr = (args['new_string'] ?? '').toString();
          final replaceAll = args['replace_all'] == true;
          if (rawPath.trim().isEmpty) {
            return (ok: false, output: 'Missing file path');
          }
          if (oldStr.isEmpty) {
            return (ok: false, output: 'old_string cannot be empty');
          }
          final path = _resolvePath(rawPath, workspacePath);
          final existing = sshHost != null
              ? await SshAgyRunner.instance.runRemoteCommand(
                  host: sshHost,
                  command: "cat '${path.replaceAll("'", "'\\''")}'",
                  cwd: workspacePath,
                  password: sshPassword,
                  privateKeyPem: sshPrivateKey,
                  onTrustFirstKey: onTrustFirstKey,
                )
              : await RuntimeBridge.instance.readWorkspaceFile(path);
          final matches = oldStr.allMatches(existing).length;
          if (matches == 0) {
            return (
              ok: false,
              output:
                  'edit_file failed: old_string not found in $path. Re-read target lines and match exact indentation.',
            );
          }
          if (matches > 1 && !replaceAll) {
            return (
              ok: false,
              output:
                  'edit_file failed: old_string matched $matches times in $path. Include more surrounding context or pass replace_all:true.',
            );
          }
          final updated = replaceAll
              ? existing.replaceAll(oldStr, newStr)
              : existing.replaceFirst(oldStr, newStr);
          if (sshHost != null) {
            final quoted = "'${path.replaceAll("'", "'\\''")}'";
            final b64 = base64Encode(utf8.encode(updated));
            await SshAgyRunner.instance.runRemoteCommand(
              host: sshHost,
              command: 'printf %s "$b64" | base64 -d > $quoted',
              cwd: workspacePath,
              password: sshPassword,
              privateKeyPem: sshPrivateKey,
              onTrustFirstKey: onTrustFirstKey,
            );
            return (
              ok: true,
              output:
                  'Edited $path (${replaceAll ? matches : 1} replacement${matches > 1 && replaceAll ? "s" : ""})',
            );
          }
          final editOk = await RuntimeBridge.instance.writeWorkspaceFile(path, updated);
          return (
            ok: editOk,
            output: editOk
                ? 'Edited $path (${replaceAll ? matches : 1} replacement${matches > 1 && replaceAll ? "s" : ""})'
                : 'Failed writing edited $path',
          );

        case 'write_file':
          final rawPath = (args['path'] ?? '').toString();
          final content = (args['content'] ?? '').toString();
          final path = _resolvePath(rawPath, workspacePath);
          if (sshHost != null) {
            final quoted = "'${path.replaceAll("'", "'\\''")}'";
            final b64 = base64Encode(utf8.encode(content));
            await SshAgyRunner.instance.runRemoteCommand(
              host: sshHost,
              command:
                  'mkdir -p "\$(dirname $quoted)" && printf %s "$b64" | base64 -d > $quoted',
              cwd: workspacePath,
              password: sshPassword,
              privateKeyPem: sshPrivateKey,
              onTrustFirstKey: onTrustFirstKey,
            );
            return (ok: true, output: 'Wrote $path (${content.length} chars)');
          }
          final ok = await RuntimeBridge.instance.writeWorkspaceFile(path, content);
          return (
            ok: ok,
            output: ok ? 'Wrote $path (${content.length} chars)' : 'Failed writing $path',
          );

        case 'list_dir':
          final rawPath = (args['path'] ?? '').toString();
          final path = _resolvePath(rawPath, workspacePath);
          if (sshHost != null) {
            final quoted = "'${path.replaceAll("'", "'\\''")}'";
            final out = await SshAgyRunner.instance.runRemoteCommand(
              host: sshHost,
              command: 'ls -la $quoted | head -n 100',
              cwd: workspacePath,
              password: sshPassword,
              privateKeyPem: sshPrivateKey,
              onTrustFirstKey: onTrustFirstKey,
            );
            return (ok: true, output: out);
          }
          final entries =
              await RuntimeBridge.instance.listWorkspaceEntries(path);
          final text = entries
              .map((e) => '${e['type'] == 'dir' ? '[dir]' : '     '} ${e['name']} (${e['size']})')
              .join('\n');
          return (ok: true, output: text.isEmpty ? '(empty directory)' : text);

        default:
          // Concat video tools arrive as `concat__<tool>` (see the
          // per-turn probe in runPrompt): strip the prefix, check the
          // tool was actually probed, and forward to the bridge.
          if (name.startsWith('concat__') &&
              concatClient != null &&
              concatUri != null) {
            final bare = name.substring('concat__'.length);
            if (!concatTools.contains(bare)) {
              return (ok: false, output: 'Unknown Concat tool: $bare');
            }
            // The harness's own `save_as` is not a Concat argument.
            final callArgs = Map<String, dynamic>.of(args)..remove('save_as');
            final resp = await concatClient.callTool(
              concatUri,
              name: bare,
              arguments: callArgs,
              headers: concatHeaders,
              sessionId: concatSessionId,
              // Above Concat's own longest wait (`export_wait` caps
              // at 600 s, defaulting to 60 s).
              timeout: const Duration(seconds: 130),
            );
            if (resp['error'] != null) {
              return (
                ok: false,
                output: 'Concat MCP error: ${resp['error']}',
              );
            }
            final result =
                (resp['result'] as Map?)?.cast<String, dynamic>() ?? const {};
            final buf = StringBuffer();
            final content = result['content'] as List? ?? const [];
            for (final block in content.whereType<Map>()) {
              final type = block['type']?.toString() ?? '';
              if (type == 'text') {
                buf.writeln(block['text']?.toString() ?? '');
              } else if (type == 'image') {
                // An OpenAI tool result cannot carry the picture back
                // to the model here; its size is in structuredContent,
                // and `preview_frame` with `output` saves the PNG.
                buf.writeln(
                  '[Concat returned an image (${block['mimeType'] ?? 'image'}); '
                  'its dimensions are in the structured content below.]',
                );
              }
            }
            final structured = result['structuredContent'];
            if (structured != null) {
              final encoded = jsonEncode(structured);
              buf.write(
                encoded.length > 12000
                    ? '${encoded.substring(0, 12000)}\n...[structuredContent truncated]'
                    : encoded,
              );
            }
            final out = buf.toString().trim();
            return (
              ok: result['isError'] != true,
              output: out.isEmpty ? '(Concat returned no content)' : out,
            );
          }
          return (ok: false, output: 'Unknown tool: $name');
      }
    } catch (e) {
      return (ok: false, output: 'Tool error: $e');
    }
  }

  static const _instructionBasenames = {
    'agents.md',
    'agents.override.md',
    'claude.md',
    'claude.local.md',
    'gemini.md',
    'skill.md',
  };

  Future<String> _collectLazyFileRulesNote({
    required String resolvedPath,
    required String workspacePath,
    required List<CustomizationItem> customizations,
    required Set<String> seenPaths,
    required bool isRemoteSsh,
    int maxTotalChars = 3500,
  }) async {
    final normFile = resolvedPath.trim().replaceAll('\\', '/');
    if (normFile.isEmpty) return '';
    final base = normFile.split('/').last.toLowerCase();
    if (_instructionBasenames.contains(base)) return '';

    final buf = StringBuffer();

    // 1. Path-scoped rules (`paths:` / `globs:`) matching the accessed file.
    if (customizations.isNotEmpty) {
      final matched = AgentCustomizationHelper.findMatchingPathScopedRules(
        customizations,
        filePath: resolvedPath,
        workspaceRoot: workspacePath,
      );
      for (final r in matched) {
        final key = r.path.toLowerCase();
        if (!seenPaths.add(key)) continue;
        final room = maxTotalChars - buf.length - 64;
        if (room <= 100) break;
        final body = r.body.length > room
            ? '${r.body.substring(0, room)}\n...[truncated]'
            : r.body;
        buf.write('\n\n<directory_instructions source="${r.path}">\n');
        buf.write(body);
        buf.write('\n</directory_instructions>');
      }
    }

    // 2. Local nested subtree AGENTS.md / CLAUDE.md files along ancestor dirs.
    // Async IO throughout (was ~9 sync resolve/exists/read calls per
    // file tool on the streaming isolate).
    final ws = workspacePath.trim();
    if (!isRemoteSsh && ws.isNotEmpty) {
      try {
        final wsCanon = await _canonicalDir(ws);
        final fileDir = File(resolvedPath).parent;
        if (await fileDir.exists()) {
          final parentCanon = await _canonicalDir(fileDir.path);
          if (parentCanon.startsWith('$wsCanon${Platform.pathSeparator}')) {
            final dirs = <Directory>[];
            Directory? cur = fileDir;
            for (var depth = 0; depth < 8 && cur != null; depth++) {
              final curCanon = await _canonicalDir(cur.path);
              if (curCanon == wsCanon ||
                  !curCanon.startsWith('$wsCanon${Platform.pathSeparator}')) {
                break;
              }
              dirs.add(cur);
              cur = cur.parent;
            }
            for (final dir in dirs.reversed) {
              final overrideFile =
                  File('${dir.path}${Platform.pathSeparator}AGENTS.override.md');
              final hasOverride = await overrideFile.exists();
              final candidates = [
                if (hasOverride)
                  overrideFile
                else
                  File('${dir.path}${Platform.pathSeparator}AGENTS.md'),
                File('${dir.path}${Platform.pathSeparator}CLAUDE.md'),
                File('${dir.path}${Platform.pathSeparator}CLAUDE.local.md'),
              ];
              for (final cand in candidates) {
                if (!await cand.exists()) continue;
                final canon = await cand.resolveSymbolicLinks();
                if (!seenPaths.add(canon)) continue;
                final text = (await cand.readAsString()).trim();
                if (text.isEmpty) continue;
                final room = maxTotalChars - buf.length - 64;
                if (room <= 100) break;
                final body = text.length > room
                    ? '${text.substring(0, room)}\n...[truncated]'
                    : text;
                buf.write('\n\n<directory_instructions source="$canon">\n');
                buf.write(body);
                buf.write('\n</directory_instructions>');
              }
            }
          }
        }
      } catch (_) {}
    }

    return buf.toString();
  }
}
