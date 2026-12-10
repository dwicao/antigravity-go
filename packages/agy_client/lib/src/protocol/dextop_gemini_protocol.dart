import 'dart:convert';

class DextopTextToolCall {
  const DextopTextToolCall({
    required this.name,
    required this.arguments,
    required this.rawJson,
  });

  final String name;
  final Map<String, dynamic> arguments;
  final String rawJson;
}

/// Pure-Dart prompt & balanced-brace `<tool_call>` codec for driving Dextop's
/// `gemini_web_prompt` MCP tool as an agentic coding backend inside Antigravity Go.
class DextopGeminiProtocol {
  const DextopGeminiProtocol._();

  static final RegExp _tagOpenRegex = RegExp(
    r'(?:<|&lt;)(?:tool_call|mcp_call)(?:>|&gt;)\s*',
    caseSensitive: false,
  );
  static final RegExp _tagCloseRegex = RegExp(
    r'\s*(?:</|&lt;/)(?:tool_call|mcp_call)(?:>|&gt;)',
    caseSensitive: false,
  );
  static final RegExp _fenceOpenRegex = RegExp(
    r'```(?:tool_call|mcp_call)\s*\r?\n',
    caseSensitive: false,
  );
  static final RegExp _jsonFenceOpenRegex = RegExp(
    r'```json\s*\r?\n',
    caseSensitive: false,
  );

  static const Set<String> _knownAgentTools = {
    'run_command',
    'read_file',
    'edit_file',
    'write_file',
    'list_dir',
    'search_files',
    'inspect_var',
    'delegate_subagent',
  };

  /// Linear-time balanced-brace JSON extractor so nested `{}` inside code payloads
  /// never cause regex backtracking or premature closing brace truncation.
  static String? extractBalancedJsonObject(String text, int startIndex) {
    if (startIndex < 0 || startIndex >= text.length || text[startIndex] != '{') {
      return null;
    }
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = startIndex; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (escaped) {
        escaped = false;
        continue;
      }
      if (inString) {
        if (code == 0x5C /* \ */) {
          escaped = true;
        } else if (code == 0x22 /* " */) {
          inString = false;
        }
        continue;
      }
      if (code == 0x22 /* " */) {
        inString = true;
      } else if (code == 0x7B /* { */) {
        depth++;
      } else if (code == 0x7D /* } */) {
        depth--;
        if (depth == 0) {
          return text.substring(startIndex, i + 1);
        }
      }
    }
    return null;
  }

  static ({List<DextopTextToolCall> calls, String visibleText}) parseToolCalls(
    String replyText,
  ) {
    if (replyText.trim().isEmpty) {
      return (calls: const [], visibleText: '');
    }

    final calls = <DextopTextToolCall>[];
    final spansToStrip = <({int start, int end})>[];

    void scan(
      RegExp openRe, {
      required bool isTag,
      required bool requireKnownTool,
    }) {
      for (final openMatch in openRe.allMatches(replyText)) {
        final jsonStart = openMatch.end;
        if (jsonStart >= replyText.length || replyText[jsonStart] != '{') continue;
        if (spansToStrip.any(
          (s) => openMatch.start < s.end && jsonStart >= s.start,
        )) {
          continue;
        }
        final rawJson = extractBalancedJsonObject(replyText, jsonStart);
        if (rawJson == null) continue;
        final jsonEnd = jsonStart + rawJson.length;
        var spanEnd = jsonEnd;

        if (isTag) {
          final closeMatch = _tagCloseRegex.matchAsPrefix(replyText, jsonEnd);
          if (closeMatch != null) spanEnd = closeMatch.end;
        } else {
          final fenceClose =
              RegExp(r'\s*```').matchAsPrefix(replyText, jsonEnd);
          if (fenceClose != null) spanEnd = fenceClose.end;
        }

        try {
          final decoded = jsonDecode(rawJson);
          if (decoded is! Map) continue;
          final map = decoded.cast<String, dynamic>();
          final toolName =
              (map['name'] ?? map['tool'] ?? '').toString().trim();
          if (toolName.isEmpty) continue;
          if (requireKnownTool && !_knownAgentTools.contains(toolName)) {
            continue;
          }
          final rawArgs = map['arguments'] ?? map['args'];
          final args = rawArgs is Map
              ? rawArgs.cast<String, dynamic>()
              : <String, dynamic>{};
          calls.add(
            DextopTextToolCall(name: toolName, arguments: args, rawJson: rawJson),
          );
          spansToStrip.add((start: openMatch.start, end: spanEnd));
        } catch (_) {}
      }
    }

    scan(_tagOpenRegex, isTag: true, requireKnownTool: false);
    scan(_fenceOpenRegex, isTag: false, requireKnownTool: false);
    scan(_jsonFenceOpenRegex, isTag: false, requireKnownTool: true);

    if (spansToStrip.isEmpty) {
      return (calls: calls, visibleText: replyText.trim());
    }

    spansToStrip.sort((a, b) => a.start.compareTo(b.start));
    final visible = StringBuffer();
    var cursor = 0;
    for (final span in spansToStrip) {
      if (span.start > cursor) {
        visible.write(replyText.substring(cursor, span.start));
      }
      cursor = span.end;
    }
    if (cursor < replyText.length) {
      visible.write(replyText.substring(cursor));
    }

    return (
      calls: calls,
      visibleText: visible.toString().replaceAll(RegExp(r'\n{3,}'), '\n\n').trim(),
    );
  }

  static String buildInitialPrompt({
    required String systemInstructions,
    required List<Map<String, String>> trimmedHistory,
    required String userPrompt,
    required bool supportsTools,
    bool includeVariables = true,
    bool includeSubagent = true,
  }) {
    final buf = StringBuffer();
    if (systemInstructions.trim().isNotEmpty) {
      buf.writeln('<antigravity_agent_system>');
      buf.writeln(systemInstructions.trim());
      if (supportsTools) {
        buf.writeln();
        buf.writeln('Tool Call Format (STRICT):');
        buf.writeln(
          'To invoke a tool, emit one or more blocks using EXACTLY:',
        );
        buf.writeln(
          '<tool_call>{"name":"TOOL_NAME","arguments":{...}}</tool_call>',
        );
        buf.writeln('Available tool names & required parameters:');
        buf.writeln('- read_file: {"path": "...", "start_line"?: int, "limit"?: int, "force_reread"?: bool}');
        buf.writeln('- edit_file: {"path": "...", "old_string": "...", "new_string": "..."}');
        buf.writeln('- write_file: {"path": "...", "content": "..."}');
        buf.writeln('- list_dir: {"path"?: "...", "max_depth"?: int}');
        buf.writeln('- search_files: {"pattern": "...", "path"?: "..."}');
        buf.writeln('- run_command: {"command": "...", "cwd"?: "..."}');
        if (includeVariables) {
          buf.writeln('- inspect_var: {"name": "...", "start_line"?: int, "limit"?: int, "grep"?: "..."}');
        }
        if (includeSubagent) {
          buf.writeln('- delegate_subagent: {"role": "...", "task": "..."}');
        }
        buf.writeln(
          'Wait for <tool_results> before assuming tool output. When done, respond normally without any <tool_call>.',
        );
      }
      buf.writeln('</antigravity_agent_system>');
      buf.writeln();
    }

    if (trimmedHistory.isNotEmpty) {
      buf.writeln('<conversation_context>');
      for (final m in trimmedHistory) {
        final roleLabel = m['role'] == 'assistant' ? 'Assistant' : 'User';
        buf.writeln('[$roleLabel]');
        buf.writeln(m['content'] ?? '');
        buf.writeln();
      }
      buf.writeln('</conversation_context>');
      buf.writeln();
    }

    buf.write(userPrompt.trim());
    return buf.toString().trim();
  }

  /// Lean follow-up prompt for continuing an already-pinned Gemini Web tab (`newChat: false`)
  /// without re-sending `<antigravity_agent_system>` or `<conversation_context>`.
  static String buildPinnedTurnPrompt({
    required String userPrompt,
    required bool supportsTools,
  }) {
    final clean = userPrompt.trim();
    if (!supportsTools) return clean;
    return '$clean\n\n'
        '[Reminder: emit `<tool_call>{"name":"TOOL_NAME","arguments":{...}}</tool_call>` when inspecting or editing files, or answer directly if done.]';
  }

  /// Returns the safe prefix end index before any incomplete/starting `<tool_call`
  /// or fenced tool block so live UI streaming never flashes partial JSON tags.
  // Polling calls this with an append-only growing reply; cache the
  // lowercased prefix and only lowercase the new suffix.
  static String _cachedLowerText = '';
  static String _cachedLower = '';

  static String _lowerFor(String text) {
    if (_cachedLowerText.isNotEmpty && text.startsWith(_cachedLowerText)) {
      final suffix = text.substring(_cachedLowerText.length).toLowerCase();
      final lower = '$_cachedLower$suffix';
      _cachedLowerText = text;
      _cachedLower = lower;
      return lower;
    }
    final lower = text.toLowerCase();
    _cachedLowerText = text;
    _cachedLower = lower;
    return lower;
  }

  static int computeSafeStreamEndIndex(String text) {
    if (text.isEmpty) return 0;
    final lower = _lowerFor(text);
    const markers = <String>[
      '<tool_call',
      '&lt;tool_call',
      '<mcp_call',
      '&lt;mcp_call',
      '```tool_call',
      '```mcp_call',
    ];
    var earliest = text.length;
    for (final m in markers) {
      final idx = lower.indexOf(m);
      if (idx >= 0 && idx < earliest) {
        earliest = idx;
      }
    }
    // Also guard a trailing partial `<` or `` ` `` prefix at the very end of stream.
    final tailStart = (earliest - 14).clamp(0, earliest);
    final tail = lower.substring(tailStart, earliest);
    final ltIdx = tail.lastIndexOf('<');
    if (ltIdx >= 0) {
      final frag = tail.substring(ltIdx);
      if ('<tool_call>'.startsWith(frag) || '<mcp_call>'.startsWith(frag)) {
        return tailStart + ltIdx;
      }
    }
    return earliest;
  }

  static String buildToolResultsDeltaPrompt(
    List<({String callId, String name, String content})> results,
  ) {
    final buf = StringBuffer('<tool_results>\n');
    for (final r in results) {
      var safeContent = r.content.replaceAll('</tool_result>', '<\\/tool_result>');
      if (safeContent.length > 16000) {
        safeContent = '${safeContent.substring(0, 16000)}\n...[truncated]';
      }
      buf.writeln('<tool_result id="${r.callId}" name="${r.name}">');
      buf.writeln(safeContent);
      buf.writeln('</tool_result>');
    }
    buf.writeln('</tool_results>');
    buf.writeln(
      'Continue completing the user task. Output the next <tool_call>...</tool_call> if more actions are needed, or present your verified final answer.',
    );
    return buf.toString();
  }

  static Map<String, dynamic>? _decodeRpcTextMap(Map<String, dynamic> rpcJson) {
    final result = (rpcJson['result'] as Map?)?.cast<String, dynamic>();
    if (result == null) return null;
    final isError = result['isError'] == true;
    final contentList = result['content'] as List? ?? const [];
    final rawText = contentList
        .whereType<Map>()
        .map((c) => c['text']?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .join('\n')
        .trim();
    if (!rawText.startsWith('{')) {
      return {
        '_rawText': rawText,
        '_isError': isError,
      };
    }
    try {
      final decoded = jsonDecode(rawText);
      if (decoded is Map) {
        final map = decoded.cast<String, dynamic>();
        map['_rawText'] = rawText;
        map['_isError'] = isError;
        return map;
      }
    } catch (_) {}
    return {
      '_rawText': rawText,
      '_isError': isError,
    };
  }

  static ({
    bool ok,
    bool tabFound,
    String tabId,
    bool composerReady,
    bool isFreshChat,
  }) parseDextopStatusResponse(Map<String, dynamic> rpcJson) {
    if (rpcJson['error'] != null) {
      return (
        ok: false,
        tabFound: false,
        tabId: '',
        composerReady: false,
        isFreshChat: true,
      );
    }
    final map = _decodeRpcTextMap(rpcJson);
    if (map == null) {
      return (
        ok: false,
        tabFound: false,
        tabId: '',
        composerReady: false,
        isFreshChat: true,
      );
    }
    return (
      ok: map['ok'] != false && map['_isError'] != true,
      tabFound: map['tabFound'] == true,
      tabId: map['tabId']?.toString() ?? '',
      composerReady: map['composerReady'] == true,
      isFreshChat: map['isFreshChat'] == true,
    );
  }

  static ({
    bool ok,
    bool submitted,
    String tabId,
    String url,
    int prevResponseCount,
    String prevLastText,
    String replyText,
    String? error,
    bool streamingComplete,
  }) parseDextopSubmitResponse(Map<String, dynamic> rpcJson) {
    final rpcErr = rpcJson['error'];
    if (rpcErr != null) {
      return (
        ok: false,
        submitted: false,
        tabId: '',
        url: '',
        prevResponseCount: 0,
        prevLastText: '',
        replyText: '',
        error: rpcErr is Map
            ? (rpcErr['message']?.toString() ?? rpcErr.toString())
            : rpcErr.toString(),
        streamingComplete: false,
      );
    }
    final map = _decodeRpcTextMap(rpcJson);
    if (map == null) {
      return (
        ok: false,
        submitted: false,
        tabId: '',
        url: '',
        prevResponseCount: 0,
        prevLastText: '',
        replyText: '',
        error: 'Empty MCP result from Dextop',
        streamingComplete: false,
      );
    }
    final isError = map['_isError'] == true;
    final rawText = map['_rawText']?.toString() ?? '';
    if (map.containsKey('ok') || map.containsKey('submitted') || map.containsKey('replyText')) {
      final payloadOk = map['ok'] != false && !isError;
      return (
        ok: payloadOk,
        submitted: map['submitted'] == true,
        tabId: map['tabId']?.toString() ?? '',
        url: map['url']?.toString() ?? '',
        prevResponseCount: (map['prevResponseCount'] as num?)?.toInt() ?? 0,
        prevLastText: map['prevLastText']?.toString() ?? '',
        replyText: map['replyText']?.toString() ?? '',
        error: payloadOk ? null : (map['error']?.toString() ?? rawText),
        streamingComplete: map['streamingComplete'] == true,
      );
    }
    return (
      ok: !isError && rawText.isNotEmpty,
      submitted: false,
      tabId: '',
      url: '',
      prevResponseCount: 0,
      prevLastText: '',
      replyText: isError ? '' : rawText,
      error: isError ? (rawText.isNotEmpty ? rawText : 'Gemini Web tool error') : null,
      streamingComplete: true,
    );
  }

  static ({
    bool ok,
    String tabId,
    String url,
    bool streaming,
    bool streamingComplete,
    bool sawNewResponse,
    String replyText,
    String? error,
  }) parseDextopPollResponse(Map<String, dynamic> rpcJson) {
    final rpcErr = rpcJson['error'];
    if (rpcErr != null) {
      return (
        ok: false,
        tabId: '',
        url: '',
        streaming: false,
        streamingComplete: false,
        sawNewResponse: false,
        replyText: '',
        error: rpcErr is Map
            ? (rpcErr['message']?.toString() ?? rpcErr.toString())
            : rpcErr.toString(),
      );
    }
    final map = _decodeRpcTextMap(rpcJson);
    if (map == null) {
      return (
        ok: false,
        tabId: '',
        url: '',
        streaming: false,
        streamingComplete: false,
        sawNewResponse: false,
        replyText: '',
        error: 'Empty poll result from Dextop',
      );
    }
    final isError = map['_isError'] == true;
    final payloadOk = map['ok'] != false && !isError;
    return (
      ok: payloadOk,
      tabId: map['tabId']?.toString() ?? '',
      url: map['url']?.toString() ?? '',
      streaming: map['streaming'] == true,
      streamingComplete: map['streamingComplete'] == true,
      sawNewResponse: map['sawNewResponse'] == true,
      replyText: map['replyText']?.toString() ?? '',
      error: payloadOk ? null : (map['error']?.toString() ?? map['_rawText']?.toString()),
    );
  }

  /// Extracts decoded JSON payload or text returned by Dextop's `tools/call`.
  static ({bool ok, String replyText, String? error, bool streamingComplete})
      parseDextopGeminiResponse(Map<String, dynamic> rpcJson) {
    final sub = parseDextopSubmitResponse(rpcJson);
    return (
      ok: sub.ok,
      replyText: sub.replyText,
      error: sub.error,
      streamingComplete: sub.streamingComplete,
    );
  }
}
