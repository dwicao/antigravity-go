import 'dart:math' as math;

enum CustomizationKind {
  rule('Rule'),
  skill('Skill'),
  mcpServer('MCP Server'),
  hook('Hook'),
  plugin('Plugin');

  const CustomizationKind(this.label);
  final String label;
}

enum RuleTrigger {
  alwaysOn('always_on'),
  modelDecision('model_decision'),
  glob('glob'),
  manual('manual');

  const RuleTrigger(this.wireName);
  final String wireName;

  static RuleTrigger? tryParse(String? raw) {
    final norm = raw?.trim().toLowerCase().replaceAll('-', '_');
    return switch (norm) {
      'always_on' || 'always' => RuleTrigger.alwaysOn,
      'model_decision' || 'model' || 'agent_requested' => RuleTrigger.modelDecision,
      'glob' || 'globs' || 'paths' => RuleTrigger.glob,
      'manual' => RuleTrigger.manual,
      _ => null,
    };
  }
}

class CustomizationItem {
  const CustomizationItem({
    required this.kind,
    required this.name,
    required this.scope,
    required this.pathOrCommand,
    this.description = '',
    this.enabled = true,
    this.content,
    this.resources = const [],
  });

  final CustomizationKind kind;
  final String name;
  final String scope; // 'Global', 'Project', or 'Built-in'
  final String pathOrCommand;
  final String description;
  final bool enabled;
  final String? content;
  final List<String> resources;
}

/// Snapshot of rules (`AGENTS.md`/`CLAUDE.md`) and skills (`SKILL.md`) actively
/// resolved and injected for a single chat turn, used both for prompt injection
/// and transparent UI indicator badges.
class ResolvedTurnCustomizations {
  const ResolvedTurnCustomizations({
    this.appliedRules = const [],
    this.appliedSkills = const [],
    this.agentsRulesBlock = '',
    this.activeSkillsBlock = '',
    this.catalogBlock = '',
    this.rulesSignature = '',
  });

  final List<String> appliedRules;
  final List<String> appliedSkills;
  final String agentsRulesBlock;
  final String activeSkillsBlock;
  final String catalogBlock;
  final String rulesSignature;
}

class _YamlField {
  const _YamlField({this.scalar, this.list = const []});
  final String? scalar;
  final List<String> list;
}

class _ParsedFrontmatter {
  const _ParsedFrontmatter({
    required this.hasFrontmatter,
    required this.fields,
    required this.body,
  });

  final bool hasFrontmatter;
  final Map<String, _YamlField> fields;
  final String body;
}

String _unquoteYamlScalar(String raw) {
  final v = raw.trim();
  if (v.length >= 2 &&
      ((v.startsWith('"') && v.endsWith('"')) ||
          (v.startsWith("'") && v.endsWith("'")))) {
    return v.substring(1, v.length - 1);
  }
  return v;
}

List<String> _parseInlineYamlList(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return const [];
  final inner = (trimmed.startsWith('[') && trimmed.endsWith(']'))
      ? trimmed.substring(1, trimmed.length - 1)
      : trimmed;
  final splitter = inner.contains(',') ? ',' : RegExp(r'\s+');
  return inner
      .split(splitter)
      .map(_unquoteYamlScalar)
      .where((e) => e.isNotEmpty)
      .toList();
}

int _leadingSpaces(String line) {
  var count = 0;
  while (count < line.length && (line[count] == ' ' || line[count] == '\t')) {
    count++;
  }
  return count;
}

_ParsedFrontmatter _parseFrontmatter(String raw) {
  final normalized = raw.replaceAll('\r\n', '\n');
  final trimmedStart = normalized.trimLeft();
  if (!trimmedStart.startsWith('---')) {
    return _ParsedFrontmatter(
      hasFrontmatter: false,
      fields: const {},
      body: normalized.trim(),
    );
  }

  final afterOpen = trimmedStart.indexOf('\n');
  if (afterOpen < 0) {
    return _ParsedFrontmatter(
      hasFrontmatter: false,
      fields: const {},
      body: normalized.trim(),
    );
  }
  final firstLine = trimmedStart.substring(0, afterOpen).trim();
  if (firstLine != '---') {
    return _ParsedFrontmatter(
      hasFrontmatter: false,
      fields: const {},
      body: normalized.trim(),
    );
  }

  final rest = trimmedStart.substring(afterOpen + 1);
  final closeMatch = RegExp(r'^---\s*$', multiLine: true).firstMatch(rest);
  if (closeMatch == null) {
    return _ParsedFrontmatter(
      hasFrontmatter: false,
      fields: const {},
      body: normalized.trim(),
    );
  }

  final yamlLines = rest.substring(0, closeMatch.start).split('\n');
  final body = rest.substring(closeMatch.end).trim();
  final fields = <String, _YamlField>{};
  final blockHeaderRe = RegExp(r'^([>|])([+-]|\d+)?\s*$');

  var i = 0;
  while (i < yamlLines.length) {
    final line = yamlLines[i];
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) {
      i++;
      continue;
    }
    final keyIndent = _leadingSpaces(line);
    final colonIdx = line.indexOf(':');
    if (colonIdx <= keyIndent) {
      i++;
      continue;
    }

    final key = line.substring(keyIndent, colonIdx).trim().toLowerCase();
    final rawVal = line.substring(colonIdx + 1).trim();

    final blockMatch = blockHeaderRe.firstMatch(rawVal);
    if (blockMatch != null) {
      final folded = blockMatch.group(1) == '>';
      final collected = <String>[];
      int? blockIndent;
      i++;
      while (i < yamlLines.length) {
        final next = yamlLines[i];
        if (next.trim().isEmpty) {
          collected.add('');
          i++;
          continue;
        }
        final nextIndent = _leadingSpaces(next);
        if (nextIndent <= keyIndent) break;
        blockIndent ??= nextIndent;
        final cut = math.min(blockIndent, next.length);
        collected.add(next.substring(cut));
        i++;
      }
      final joined = folded
          ? _joinFoldedYamlLines(collected)
          : collected.join('\n').trim();
      fields[key] = _YamlField(scalar: joined);
      continue;
    }

    if (rawVal.isEmpty) {
      final listItems = <String>[];
      var j = i + 1;
      while (j < yamlLines.length) {
        final next = yamlLines[j];
        final nextTrim = next.trim();
        if (nextTrim.isEmpty || nextTrim.startsWith('#')) {
          j++;
          continue;
        }
        final nextIndent = _leadingSpaces(next);
        if (nextIndent < keyIndent) break;
        if (nextTrim.startsWith('- ')) {
          final item = _unquoteYamlScalar(nextTrim.substring(2));
          if (item.isNotEmpty) listItems.add(item);
          j++;
          continue;
        }
        if (nextIndent > keyIndent) {
          // Indented scalar continuation without `>`/`|` marker.
          final existing = fields[key]?.scalar;
          final part = _unquoteYamlScalar(nextTrim);
          fields[key] = _YamlField(
            scalar: existing == null || existing.isEmpty
                ? part
                : '$existing $part',
          );
          j++;
          continue;
        }
        break;
      }
      if (listItems.isNotEmpty) {
        fields[key] = _YamlField(list: listItems);
      }
      i = j;
      continue;
    }

    if (rawVal.startsWith('[') && rawVal.endsWith(']')) {
      fields[key] = _YamlField(
        scalar: rawVal,
        list: _parseInlineYamlList(rawVal),
      );
    } else {
      fields[key] = _YamlField(scalar: _unquoteYamlScalar(rawVal));
    }
    i++;
  }

  return _ParsedFrontmatter(hasFrontmatter: true, fields: fields, body: body);
}

String _joinFoldedYamlLines(List<String> lines) {
  final paragraphs = <String>[];
  final current = <String>[];
  for (final l in lines) {
    final t = l.trim();
    if (t.isEmpty) {
      if (current.isNotEmpty) {
        paragraphs.add(current.join(' '));
        current.clear();
      }
    } else {
      current.add(t);
    }
  }
  if (current.isNotEmpty) {
    paragraphs.add(current.join(' '));
  }
  return paragraphs.join('\n').trim();
}

bool? _parseYamlBool(String? raw) {
  if (raw == null) return null;
  return switch (raw.trim().toLowerCase()) {
    'true' || 'yes' || '1' => true,
    'false' || 'no' || '0' => false,
    _ => null,
  };
}

List<String> _readFieldList(Map<String, _YamlField> fields, List<String> keys) {
  for (final k in keys) {
    final f = fields[k];
    if (f == null) continue;
    if (f.list.isNotEmpty) return f.list;
    if (f.scalar != null && f.scalar!.trim().isNotEmpty) {
      return _parseInlineYamlList(f.scalar!);
    }
  }
  return const [];
}

/// Parsed YAML frontmatter + body from a `SKILL.md` file (supporting both
/// Google Antigravity and Claude Code / Agent Skills fields).
class SkillFrontmatter {
  const SkillFrontmatter({
    required this.name,
    required this.description,
    required this.body,
    this.disableModelInvocation = false,
    this.userInvocable = true,
    this.allowedTools = const [],
    this.contextMode,
    this.agent,
    this.modelHint,
  });

  final String name;
  final String description;
  final String body;
  final bool disableModelInvocation;
  final bool userInvocable;
  final List<String> allowedTools;
  final String? contextMode;
  final String? agent;
  final String? modelHint;

  static SkillFrontmatter parse(
    String raw, {
    required String fallbackName,
  }) {
    final parsed = _parseFrontmatter(raw);
    if (!parsed.hasFrontmatter) {
      final firstLine = parsed.body
          .split('\n')
          .map((l) => l.trim())
          .firstWhere(
            (l) => l.isNotEmpty && !l.startsWith('#'),
            orElse: () => 'SKILL.md loaded',
          );
      return SkillFrontmatter(
        name: fallbackName,
        description: firstLine,
        body: parsed.body,
      );
    }

    final fields = parsed.fields;
    final name = fields['name']?.scalar?.trim();
    final desc = fields['description']?.scalar?.trim();
    final disableModel =
        _parseYamlBool(fields['disable-model-invocation']?.scalar) ??
            _parseYamlBool(fields['disable_model_invocation']?.scalar) ??
            false;
    final userInvocable =
        _parseYamlBool(fields['user-invocable']?.scalar) ??
            _parseYamlBool(fields['user_invocable']?.scalar) ??
            true;
    final allowedTools =
        _readFieldList(fields, const ['allowed-tools', 'allowed_tools']);
    final ctx = fields['context']?.scalar?.trim();
    final agent = fields['agent']?.scalar?.trim();
    final modelHint = fields['model']?.scalar?.trim();

    return SkillFrontmatter(
      name: (name != null && name.isNotEmpty) ? name : fallbackName,
      description: (desc != null && desc.isNotEmpty) ? desc : 'SKILL.md loaded',
      body: parsed.body,
      disableModelInvocation: disableModel,
      userInvocable: userInvocable,
      allowedTools: allowedTools,
      contextMode: (ctx != null && ctx.isNotEmpty) ? ctx : null,
      agent: (agent != null && agent.isNotEmpty) ? agent : null,
      modelHint: (modelHint != null && modelHint.isNotEmpty) ? modelHint : null,
    );
  }

  static String scaffold({
    required String name,
    required String description,
  }) {
    final cleanName = sanitizeSlug(name);
    final cleanDesc = description.trim().isEmpty
        ? 'Describe what this skill does and when the agent should use it.'
        : description.trim();
    return '''---
name: $cleanName
description: $cleanDesc
---

# $cleanName

## When to Use
- $cleanDesc

## Instructions
1. Inspect relevant files in the workspace first.
2. Follow project conventions in `AGENTS.md`.
3. Verify any edits before reporting completion.
''';
  }

  static String sanitizeSlug(String raw) {
    final slug = raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return slug.isEmpty ? 'custom-skill' : slug;
  }
}

/// Parsed YAML frontmatter + body from a modular rule file (`.agents/rules/*.md`,
/// `.claude/rules/*.md`).
class RuleFrontmatter {
  const RuleFrontmatter({
    required this.trigger,
    required this.body,
    this.description = '',
    this.paths = const [],
  });

  final RuleTrigger trigger;
  final String body;
  final String description;
  final List<String> paths;

  static RuleFrontmatter parse(String raw) {
    final parsed = _parseFrontmatter(raw);
    if (!parsed.hasFrontmatter) {
      return RuleFrontmatter(trigger: RuleTrigger.alwaysOn, body: parsed.body);
    }

    final fields = parsed.fields;
    final paths = _readFieldList(fields, const ['paths', 'globs', 'glob']);
    final explicitTrigger = RuleTrigger.tryParse(fields['trigger']?.scalar);
    final alwaysApply =
        _parseYamlBool(fields['alwaysapply']?.scalar) ??
            _parseYamlBool(fields['always_apply']?.scalar);
    final desc = fields['description']?.scalar?.trim() ?? '';

    final RuleTrigger trigger;
    if (explicitTrigger != null) {
      trigger = explicitTrigger;
    } else if (paths.isNotEmpty) {
      trigger = RuleTrigger.glob;
    } else if (alwaysApply == false) {
      trigger = desc.isNotEmpty ? RuleTrigger.modelDecision : RuleTrigger.manual;
    } else {
      trigger = RuleTrigger.alwaysOn;
    }

    return RuleFrontmatter(
      trigger: trigger,
      body: parsed.body,
      description: desc,
      paths: paths,
    );
  }
}

/// Pure Dart helpers for loading `AGENTS.md` / `CLAUDE.md` instructions,
/// modular rules, and invoking `SKILL.md` skills.
class AgentCustomizationHelper {
  const AgentCustomizationHelper._();

  static String _normPath(String p) => p.replaceAll('\\', '/').toLowerCase();

  static String _basename(String p) {
    final norm = _normPath(p);
    final idx = norm.lastIndexOf('/');
    return idx >= 0 ? norm.substring(idx + 1) : norm;
  }

  static String _parentDir(String p) {
    final norm = p.replaceAll('\\', '/');
    final idx = norm.lastIndexOf('/');
    return idx > 0 ? norm.substring(0, idx) : '';
  }

  /// True for directory instruction files (`AGENTS.md`, `AGENTS.override.md`,
  /// `CLAUDE.md`, `CLAUDE.local.md`).
  static bool isAgentsFile(CustomizationItem item) {
    if (item.kind != CustomizationKind.rule) return false;
    final base = _basename(item.pathOrCommand);
    return base == 'agents.md' ||
        base == 'agents.override.md' ||
        base == 'claude.md' ||
        base == 'claude.local.md';
  }

  /// True for Claude Code, legacy `.agent/`, or Antigravity Go bundled harness
  /// skills that native `agy` CLI does not automatically load from disk.
  static bool isClaudeOrLegacyItem(CustomizationItem item) {
    final norm = _normPath(item.pathOrCommand);
    final base = _basename(item.pathOrCommand);
    return base == 'claude.md' ||
        base == 'claude.local.md' ||
        base == 'agents.override.md' ||
        norm.contains('/.claude/') ||
        norm.contains('/.agent/') ||
        norm.contains('/harness-skills/');
  }

  static bool isModularRuleFile(CustomizationItem item) {
    if (item.kind != CustomizationKind.rule) return false;
    final norm = _normPath(item.pathOrCommand);
    return norm.contains('/.agents/rules/') ||
        norm.contains('/.agent/rules/') ||
        norm.contains('/.gemini/rules/') ||
        norm.contains('/.claude/rules/') ||
        norm.contains('/.gemini/config/rules/');
  }

  static String _stripManagedMarker(String content) {
    return content
        .replaceFirst(RegExp(r'^<!--\s*antigravity-go:managed[^\n]*-->\s*\n?'), '')
        .trim();
  }

  /// Removes `AGENTS.md` in any directory that also defines an enabled,
  /// non-empty `AGENTS.override.md`.
  static List<CustomizationItem> applyAgentsOverridePrecedence(
    List<CustomizationItem> rules,
  ) {
    final overriddenDirs = <String>{};
    for (final r in rules) {
      if (!r.enabled || (r.content?.trim().isEmpty ?? true)) continue;
      if (_basename(r.pathOrCommand) == 'agents.override.md') {
        overriddenDirs.add(_parentDir(r.pathOrCommand).toLowerCase());
      }
    }
    if (overriddenDirs.isEmpty) return rules;
    return rules.where((r) {
      if (_basename(r.pathOrCommand) != 'agents.md') return true;
      return !overriddenDirs.contains(_parentDir(r.pathOrCommand).toLowerCase());
    }).toList();
  }

  /// Skills visible in the interactive `/` composer menu (`user-invocable != false`).
  static List<CustomizationItem> userInvocableSkills(
    List<CustomizationItem> items,
  ) {
    return items.where((item) {
      if (item.kind != CustomizationKind.skill || !item.enabled) return false;
      final raw = item.content?.trim() ?? '';
      if (raw.isEmpty) return true;
      return SkillFrontmatter.parse(raw, fallbackName: item.name).userInvocable;
    }).toList();
  }

  /// Matches a path-scoped rule glob (`.claude/rules` `paths:` or `.agents/rules` `globs:`).
  static bool matchesRuleGlob(String pattern, String filePath) {
    var pat = pattern.trim().replaceAll('\\', '/');
    var target = filePath.trim().replaceAll('\\', '/');
    if (pat.isEmpty || target.isEmpty) return false;
    while (pat.startsWith('./')) {
      pat = pat.substring(2);
    }
    if (pat.startsWith('/')) pat = pat.substring(1);
    while (target.startsWith('./')) {
      target = target.substring(2);
    }
    if (target.startsWith('/')) target = target.substring(1);

    final matchCandidate = pat.contains('/') ? target : _basename(target);
    return _globToRegex(pat).hasMatch(matchCandidate);
  }

  static RegExp _globToRegex(String pat) {
    final sb = StringBuffer('^');
    var i = 0;
    while (i < pat.length) {
      final ch = pat[i];
      if (ch == '*') {
        if (i + 1 < pat.length && pat[i + 1] == '*') {
          if (i + 2 < pat.length && pat[i + 2] == '/') {
            sb.write('(?:.*/)?');
            i += 3;
            continue;
          }
          sb.write('.*');
          i += 2;
          continue;
        }
        sb.write('[^/]*');
        i++;
      } else if (ch == '?') {
        sb.write('[^/]');
        i++;
      } else if (ch == '{') {
        final close = pat.indexOf('}', i + 1);
        if (close > i) {
          final opts = pat
              .substring(i + 1, close)
              .split(',')
              .map(RegExp.escape)
              .join('|');
          sb.write('(?:$opts)');
          i = close + 1;
        } else {
          sb.write(RegExp.escape(ch));
          i++;
        }
      } else {
        sb.write(RegExp.escape(ch));
        i++;
      }
    }
    sb.write(r'$');
    return RegExp(sb.toString());
  }

  /// Extracts workspace-relative or absolute file paths mentioned in a prompt.
  static List<String> extractPromptPaths(String prompt) {
    final matches = RegExp(
      r'(?:^|[\s`"(\[])([~./A-Za-z0-9_-]+(?:/[A-Za-z0-9._-]+)+|\b[A-Za-z0-9._-]+\.[A-Za-z0-9]{1,8}\b)',
    ).allMatches(prompt);
    final out = <String>{};
    for (final m in matches) {
      final p = m.group(1)?.trim() ?? '';
      if (p.isNotEmpty) out.add(p);
    }
    return out.toList();
  }

  static List<String> _splitArgsShellStyle(String raw) {
    final out = <String>[];
    final buf = StringBuffer();
    String? quote;
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (quote != null) {
        if (ch == quote) {
          quote = null;
        } else {
          buf.write(ch);
        }
      } else if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (RegExp(r'\s').hasMatch(ch)) {
        if (buf.isNotEmpty) {
          out.add(buf.toString());
          buf.clear();
        }
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty) out.add(buf.toString());
    return out;
  }

  static ({String header, String body, bool hadArgPlaceholder}) _renderSkillBody(
    CustomizationItem matched,
    SkillFrontmatter parsed, {
    required String argText,
    String? sessionId,
  }) {
    final raw = matched.content?.trim() ?? '';
    var instructions = parsed.body.isNotEmpty ? parsed.body : raw;
    final hasArgPlaceholder = instructions.contains(r'$ARGUMENTS') ||
        RegExp(r'\$\d\b').hasMatch(instructions);

    final argTokens = _splitArgsShellStyle(argText);
    final skillDir = _parentDir(matched.pathOrCommand);

    instructions = instructions
        .replaceAll(r'${CLAUDE_SKILL_DIR}', skillDir)
        .replaceAll(r'${SKILL_DIR}', skillDir)
        .replaceAll(r'${CLAUDE_SESSION_ID}', sessionId ?? '')
        .replaceAll(r'${SESSION_ID}', sessionId ?? '');
    instructions = instructions.replaceAllMapped(
      RegExp(r'\$ARGUMENTS\[(\d+)\]'),
      (m) {
        final idx = int.tryParse(m.group(1) ?? '') ?? -1;
        return (idx >= 0 && idx < argTokens.length) ? argTokens[idx] : '';
      },
    );
    instructions = instructions.replaceAll(r'$ARGUMENTS', argText);
    instructions = instructions.replaceAllMapped(
      RegExp(r'\$(\d)\b'),
      (m) {
        final idx = int.tryParse(m.group(1) ?? '') ?? -1;
        return (idx >= 0 && idx < argTokens.length) ? argTokens[idx] : '';
      },
    );

    final metaLines = <String>[
      '[Active Skill: ${parsed.name} (${matched.pathOrCommand})]',
      if (parsed.allowedTools.isNotEmpty)
        'Allowed tools: ${parsed.allowedTools.join(', ')}',
      if (parsed.contextMode != null)
        'Context mode: ${parsed.contextMode}'
            '${parsed.agent != null ? ' (agent: ${parsed.agent})' : ''}',
      if (matched.resources.isNotEmpty)
        'Bundled resources in `$skillDir`: ${matched.resources.join(', ')}',
    ];
    return (
      header: metaLines.join('\n'),
      body: instructions,
      hadArgPlaceholder: hasArgPlaceholder,
    );
  }

  /// Resolves `/<skill-name> [args]` or `/skill <skill-name> [args]` into both
  /// the expanded prompt and the matched skill's canonical name.
  static ({String prompt, String skillName})? resolveInvokedSkillDetails(
    String userPrompt,
    List<CustomizationItem> items, {
    String? sessionId,
  }) {
    final trimmed = userPrompt.trim();
    if (!trimmed.startsWith('/')) return null;

    final enabledSkills = items
        .where((i) => i.kind == CustomizationKind.skill && i.enabled)
        .toList();
    if (enabledSkills.isEmpty) return null;

    final parts = trimmed.split(RegExp(r'\s+'));
    final first = parts.first.substring(1).toLowerCase();
    var targetSkillName = first;
    var remainingTask = trimmed.substring(parts.first.length).trim();

    if (first == 'skill' && parts.length >= 2) {
      targetSkillName = parts[1].toLowerCase();
      final prefixMatch = RegExp(r'^/skill\s+\S+\s*').firstMatch(trimmed);
      remainingTask =
          prefixMatch != null ? trimmed.substring(prefixMatch.end).trim() : '';
    }

    CustomizationItem? matched;
    for (final s in enabledSkills) {
      final byName = s.name.trim().toLowerCase();
      final bySlug = SkillFrontmatter.sanitizeSlug(s.name);
      if (byName == targetSkillName || bySlug == targetSkillName) {
        matched = s;
        break;
      }
    }
    if (matched == null) return null;

    final raw = matched.content?.trim() ?? '';
    if (raw.isEmpty) return null;
    final parsed = SkillFrontmatter.parse(raw, fallbackName: matched.name);
    final rendered = _renderSkillBody(
      matched,
      parsed,
      argText: remainingTask,
      sessionId: sessionId,
    );

    final task = remainingTask.isNotEmpty
        ? remainingTask
        : 'Apply the `${parsed.name}` skill to the current task or workspace.';

    final prompt = rendered.hadArgPlaceholder
        ? '${rendered.header}\n${rendered.body}'
        : '${rendered.header}\n${rendered.body}\n\nUser request: $task';
    return (prompt: prompt, skillName: parsed.name);
  }

  /// Expands `/<skill-name> [args]` or `/skill <skill-name> [args]` using the matching `SKILL.md`,
  /// substituting `$ARGUMENTS`, `$0..$9`, `$ARGUMENTS[N]`, `${CLAUDE_SKILL_DIR}`, and `${SKILL_DIR}`.
  static String? resolveInvokedSkillPrompt(
    String userPrompt,
    List<CustomizationItem> items, {
    String? sessionId,
  }) =>
      resolveInvokedSkillDetails(
        userPrompt,
        items,
        sessionId: sessionId,
      )?.prompt;

  static ({List<String> alwaysBodies, List<String> onDemandNotes})
      _partitionRules(
    List<CustomizationItem> rules, {
    String userPrompt = '',
    List<String> activePaths = const [],
    String workspaceRoot = '',
  }) {
    final effectiveRules = applyAgentsOverridePrecedence(rules);
    final alwaysBodies = <String>[];
    final onDemandNotes = <String>[];
    final promptLower = userPrompt.toLowerCase();

    for (final rule in effectiveRules) {
      if (rule.kind != CustomizationKind.rule || !rule.enabled) continue;
      final stripped = _stripManagedMarker(rule.content ?? '');
      if (stripped.isEmpty) continue;

      if (isModularRuleFile(rule)) {
        final parsed = RuleFrontmatter.parse(stripped);
        if (parsed.body.isEmpty) continue;
        switch (parsed.trigger) {
          case RuleTrigger.alwaysOn:
            alwaysBodies.add(
              '## ${rule.name} (${rule.scope}: ${rule.pathOrCommand})\n${parsed.body}',
            );
          case RuleTrigger.glob:
            final relCandidates = activePaths.map((p) {
              final normWs = workspaceRoot.replaceAll('\\', '/');
              final normP = p.replaceAll('\\', '/');
              if (normWs.isNotEmpty && normP.startsWith('$normWs/')) {
                return normP.substring(normWs.length + 1);
              }
              return normP;
            }).toList();
            final matched = relCandidates.any(
              (p) => parsed.paths.any((pat) => matchesRuleGlob(pat, p)),
            );
            if (matched) {
              alwaysBodies.add(
                '## ${rule.name} (${rule.scope}: ${rule.pathOrCommand})\n${parsed.body}',
              );
            } else {
              final pathHint = parsed.paths.join(', ');
              onDemandNotes.add(
                '- **${rule.name}** (paths: `$pathHint`): `${rule.pathOrCommand}`',
              );
            }
          case RuleTrigger.modelDecision:
            final desc = parsed.description.isNotEmpty
                ? parsed.description
                : rule.description;
            onDemandNotes.add(
              '- **${rule.name}** (on-demand rule): $desc — `${rule.pathOrCommand}`',
            );
          case RuleTrigger.manual:
            final handle = '@${SkillFrontmatter.sanitizeSlug(rule.name)}';
            final rawStem = _basename(rule.pathOrCommand).replaceAll('.md', '');
            if (promptLower.contains(handle) ||
                promptLower.contains('@$rawStem')) {
              alwaysBodies.add(
                '## ${rule.name} (${rule.scope}: ${rule.pathOrCommand})\n${parsed.body}',
              );
            }
        }
      } else {
        alwaysBodies.add(
          '## ${rule.name} (${rule.scope}: ${rule.pathOrCommand})\n$stripped',
        );
      }
    }
    return (alwaysBodies: alwaysBodies, onDemandNotes: onDemandNotes);
  }

  static List<
      ({
        CustomizationItem item,
        SkillFrontmatter parsed,
      })> _discoverableSkills(List<CustomizationItem> items) {
    final out = <({CustomizationItem item, SkillFrontmatter parsed})>[];
    for (final s in items) {
      if (s.kind != CustomizationKind.skill || !s.enabled) continue;
      final raw = s.content?.trim() ?? '';
      final parsed = raw.isNotEmpty
          ? SkillFrontmatter.parse(raw, fallbackName: s.name)
          : SkillFrontmatter(
              name: s.name,
              description: s.description,
              body: '',
            );
      if (parsed.disableModelInvocation) continue;
      out.add((item: s, parsed: parsed));
    }
    return out;
  }

  static ({CustomizationItem item, SkillFrontmatter parsed})? _matchSkillForPrompt(
    String userPrompt,
    List<({CustomizationItem item, SkillFrontmatter parsed})> skills,
  ) {
    final trimmed = userPrompt.trim();
    if (trimmed.isEmpty || skills.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    final tokens = lower
        .split(RegExp(r'[^a-z0-9_-]+'))
        .where((t) => t.length >= 3)
        .toSet();
    if (tokens.isEmpty) return null;

    ({CustomizationItem item, SkillFrontmatter parsed})? best;
    var bestScore = 0;
    for (final entry in skills) {
      final slug = SkillFrontmatter.sanitizeSlug(entry.parsed.name);
      var score = 0;
      if (lower.contains(slug) || lower.contains(entry.parsed.name.toLowerCase())) {
        score += 10;
      }
      final descTokens = entry.parsed.description
          .toLowerCase()
          .split(RegExp(r'[^a-z0-9_-]+'))
          .where((t) => t.length >= 4)
          .toSet();
      final overlap = tokens.intersection(descTokens).length;
      if (overlap >= 2) score += overlap;
      if (score > bestScore && score >= 3) {
        bestScore = score;
        best = entry;
      }
    }
    return best;
  }

  /// Builds an `<agents_instructions>` context block from enabled `AGENTS.md`,
  /// `CLAUDE.md`, & workspace rules.
  static String buildAgentsContextBlock(
    List<CustomizationItem> items, {
    int maxChars = 12000,
    String userPrompt = '',
    List<String> activePaths = const [],
    String workspaceRoot = '',
  }) {
    final relevantRules = items.where((i) {
      if (i.kind != CustomizationKind.rule || !i.enabled) return false;
      final body = i.content?.trim() ?? '';
      if (body.isEmpty) return false;
      if (isAgentsFile(i)) return true;
      return i.scope == 'Project';
    }).toList();
    if (relevantRules.isEmpty) return '';

    final partitioned = _partitionRules(
      relevantRules,
      userPrompt: userPrompt,
      activePaths: activePaths,
      workspaceRoot: workspaceRoot,
    );
    if (partitioned.alwaysBodies.isEmpty && partitioned.onDemandNotes.isEmpty) {
      return '';
    }

    final buf = StringBuffer('<agents_instructions>\n');
    var remaining = maxChars;
    for (final block in partitioned.alwaysBodies) {
      if (remaining <= 64) break;
      final chunk = block.length > remaining
          ? '${block.substring(0, remaining)}\n...[truncated]'
          : block;
      buf.writeln(chunk);
      buf.writeln();
      remaining -= chunk.length;
    }
    if (partitioned.onDemandNotes.isNotEmpty && remaining > 128) {
      buf.writeln('### Conditional / On-Demand Rules (read_file when relevant)');
      for (final note in partitioned.onDemandNotes) {
        if (note.length + 2 > remaining) break;
        buf.writeln(note);
        remaining -= note.length + 1;
      }
    }
    buf.write('</agents_instructions>');
    final out = buf.toString().trim();
    return out == '<agents_instructions>\n</agents_instructions>' ? '' : out;
  }

  /// Builds supplemental context for native `agy` ACP sessions so Claude Code
  /// instructions (`CLAUDE.md`, `.claude/rules`), `AGENTS.override.md`, and
  /// non-native skills (`.claude/skills`, `.agent/skills`) work seamlessly even
  /// when Quota Saver is enabled.
  static String buildAcpSupplementalContext(
    List<CustomizationItem> items, {
    required bool includeAllProjectAgents,
    String userPrompt = '',
    List<String> activePaths = const [],
    String workspaceRoot = '',
    int maxChars = 6000,
  }) {
    final buf = StringBuffer();
    var remaining = maxChars;

    if (includeAllProjectAgents) {
      final fullAgents = buildAgentsContextBlock(
        items,
        maxChars: remaining,
        userPrompt: userPrompt,
        activePaths: activePaths,
        workspaceRoot: workspaceRoot,
      );
      if (fullAgents.isNotEmpty) {
        buf.writeln(fullAgents);
        remaining -= fullAgents.length;
      }
    } else {
      final claudeRules = items
          .where(
            (i) =>
                i.kind == CustomizationKind.rule &&
                i.enabled &&
                (i.content?.trim().isNotEmpty ?? false) &&
                isClaudeOrLegacyItem(i),
          )
          .toList();
      if (claudeRules.isNotEmpty && remaining > 128) {
        final sub = buildAgentsContextBlock(
          claudeRules,
          maxChars: remaining,
          userPrompt: userPrompt,
          activePaths: activePaths,
          workspaceRoot: workspaceRoot,
        );
        if (sub.isNotEmpty) {
          buf.writeln(sub);
          remaining -= sub.length;
        }
      }
    }

    final claudeSkills = _discoverableSkills(items)
        .where((s) => isClaudeOrLegacyItem(s.item))
        .toList();
    if (claudeSkills.isNotEmpty && remaining > 160) {
      final section = StringBuffer('<additional_skills>\n');
      section.writeln(
        'If a skill matches the request, read its `SKILL.md` with `read_file` before proceeding:',
      );
      for (final s in claudeSkills) {
        final desc = s.parsed.description == 'SKILL.md loaded' &&
                s.item.description.isNotEmpty
            ? s.item.description
            : s.parsed.description;
        final resHint = s.item.resources.isNotEmpty
            ? ' [resources: ${s.item.resources.take(4).join(', ')}]'
            : '';
        final line =
            '- **${s.parsed.name}** (${s.item.scope}): $desc — `${s.item.pathOrCommand}`$resHint';
        if (section.length + line.length + 24 > remaining) break;
        section.writeln(line);
      }
      section.write('</additional_skills>');
      if (buf.isNotEmpty) buf.writeln('\n');
      buf.write(section.toString());
    }

    return buf.toString().trim();
  }

  /// Builds complete system instructions (`GEMINI.md`, `AGENTS.md`, `CLAUDE.md`,
  /// modular rules, and `SKILL.md` progressive disclosure catalog) for OpenAI `/v1`
  /// and Dextop Gemini Web providers.
  static String buildOpenAiSystemCustomizations(
    List<CustomizationItem> items, {
    int maxChars = 14000,
    bool includeSkillsCatalog = true,
    bool supportsTools = true,
    String userPrompt = '',
    List<String> activePaths = const [],
    String workspaceRoot = '',
  }) {
    final buf = StringBuffer();
    var remaining = maxChars;

    final rules = items
        .where((i) => i.kind == CustomizationKind.rule && i.enabled)
        .toList();
    final partitioned = _partitionRules(
      rules,
      userPrompt: userPrompt,
      activePaths: activePaths,
      workspaceRoot: workspaceRoot,
    );

    for (final block in partitioned.alwaysBodies) {
      if (remaining <= 128) break;
      final normalizedHeader = block.replaceFirst('## ', '### ');
      final chunk = normalizedHeader.length > remaining
          ? '${normalizedHeader.substring(0, remaining)}\n...[truncated]'
          : normalizedHeader;
      buf.writeln(chunk);
      buf.writeln();
      remaining -= chunk.length;
    }

    if (partitioned.onDemandNotes.isNotEmpty && remaining > 160) {
      buf.writeln('### On-Demand Rules');
      for (final note in partitioned.onDemandNotes) {
        if (note.length + 2 > remaining) break;
        buf.writeln(note);
        remaining -= note.length + 1;
      }
      buf.writeln();
    }

    final skills = _discoverableSkills(items);
    if (includeSkillsCatalog && skills.isNotEmpty && remaining > 128) {
      buf.writeln('### Available Skills (SKILL.md)');
      buf.writeln(
        supportsTools
            ? 'If a skill matches the user request, read its `SKILL.md` via `read_file` before proceeding:'
            : 'Available workspace & global skills:',
      );
      for (final s in skills) {
        final desc = s.parsed.description == 'SKILL.md loaded' &&
                s.item.description.isNotEmpty
            ? s.item.description
            : s.parsed.description;
        final resHint = s.item.resources.isNotEmpty
            ? ' [resources: ${s.item.resources.take(4).join(', ')}]'
            : '';
        final line =
            '- **${s.parsed.name}** (${s.item.scope}): $desc — `${s.item.pathOrCommand}`$resHint';
        if (line.length > remaining) break;
        buf.writeln(line);
        remaining -= line.length;
      }

      if (!supportsTools && remaining > 256) {
        final autoMatched = _matchSkillForPrompt(userPrompt, skills);
        if (autoMatched != null && autoMatched.parsed.body.isNotEmpty) {
          final header = '\n### Activated Skill (${autoMatched.parsed.name})';
          final room = remaining - header.length - 8;
          if (room > 100) {
            final body = autoMatched.parsed.body.length > room
                ? '${autoMatched.parsed.body.substring(0, room)}\n...[truncated]'
                : autoMatched.parsed.body;
            buf.writeln(header);
            buf.writeln(body);
          }
        }
      }
    }

    return buf.toString().trim();
  }

  /// Returns matching path-scoped modular rules (`paths:` / `globs:`) for a file
  /// path read or edited during a turn.
  static List<({String path, String name, String body})>
      findMatchingPathScopedRules(
    List<CustomizationItem> items, {
    required String filePath,
    String workspaceRoot = '',
  }) {
    final normWs = workspaceRoot.replaceAll('\\', '/');
    final normFile = filePath.replaceAll('\\', '/');
    final relPath = (normWs.isNotEmpty && normFile.startsWith('$normWs/'))
        ? normFile.substring(normWs.length + 1)
        : normFile;
    final out = <({String path, String name, String body})>[];
    for (final item in items) {
      if (!isModularRuleFile(item) || !item.enabled) continue;
      final raw = item.content?.trim() ?? '';
      if (raw.isEmpty) continue;
      final parsed = RuleFrontmatter.parse(raw);
      if (parsed.trigger != RuleTrigger.glob || parsed.paths.isEmpty) continue;
      if (parsed.paths.any((pat) => matchesRuleGlob(pat, relPath))) {
        out.add((
          path: item.pathOrCommand,
          name: item.name,
          body: parsed.body,
        ));
      }
    }
    return out;
  }

  /// Short display label for a rule file shown in UI indicator badges
  /// (e.g. `AGENTS.md`, `CLAUDE.md`, `api.md`).
  static String shortRuleDisplayName(CustomizationItem item) {
    final norm = item.pathOrCommand.replaceAll('\\', '/');
    final fileName = norm.contains('/') ? norm.split('/').last : norm;
    if (fileName.isNotEmpty) return fileName;
    return item.name;
  }

  /// Active workspace/global rule files (excluding Antigravity Go's managed
  /// Android runtime `GEMINI.md` unless [includeGlobalGemini] is true).
  static List<CustomizationItem> activeRuleItems(
    List<CustomizationItem> items, {
    bool includeGlobalGemini = false,
  }) {
    final candidates = items.where((i) {
      if (i.kind != CustomizationKind.rule || !i.enabled) return false;
      final body = _stripManagedMarker(i.content ?? '');
      if (body.isEmpty) return false;
      if (includeGlobalGemini) return true;
      return isAgentsFile(i) || i.scope == 'Project';
    }).toList();
    return applyAgentsOverridePrecedence(candidates);
  }

  /// All enabled skills with non-empty `SKILL.md` instructions.
  static List<CustomizationItem> enabledSkillItems(
    List<CustomizationItem> items,
  ) {
    return items
        .where(
          (i) =>
              i.kind == CustomizationKind.skill &&
              i.enabled &&
              (i.content?.trim().isNotEmpty ?? false),
        )
        .toList();
  }

  /// Parses and normalizes an imported `SKILL.md` (or arbitrary `.md`) file
  /// chosen by the user from phone storage so it always has valid YAML frontmatter.
  static ({
    String slug,
    String name,
    String description,
    String normalizedContent,
  }) parseImportedSkillFile(
    String rawContent, {
    required String filePath,
  }) {
    final norm = filePath.replaceAll('\\', '/');
    final segments = norm.split('/').where((s) => s.isNotEmpty).toList();
    final fileName = segments.isNotEmpty ? segments.last : 'custom-skill.md';
    final lowerName = fileName.toLowerCase();
    final fallbackRaw = (lowerName == 'skill.md' && segments.length >= 2)
        ? segments[segments.length - 2]
        : fileName.replaceFirst(RegExp(r'\.(md|markdown|txt)$', caseSensitive: false), '');
    final fallbackSlug = SkillFrontmatter.sanitizeSlug(fallbackRaw);

    final parsed = SkillFrontmatter.parse(
      rawContent,
      fallbackName: fallbackSlug,
    );
    final slug = SkillFrontmatter.sanitizeSlug(parsed.name);
    final cleanDesc = parsed.description.trim().isEmpty
        ? 'Imported skill ($slug)'
        : parsed.description.trim();
    final trimmedStart = rawContent.replaceAll('\r\n', '\n').trimLeft();
    final hasFrontmatter = trimmedStart.startsWith('---\n');
    final normalizedContent = hasFrontmatter
        ? rawContent.replaceAll('\r\n', '\n')
        : '---\nname: $slug\ndescription: "${cleanDesc.replaceAll('"', '\\"')}"\n---\n\n${rawContent.trim()}\n';

    return (
      slug: slug,
      name: parsed.name,
      description: cleanDesc,
      normalizedContent: normalizedContent,
    );
  }

  /// Resolves the exact `AGENTS.md` / `CLAUDE.md` rules, pinned + auto-matched
  /// `SKILL.md` bodies, and remaining skill catalog for a chat turn so every
  /// backend obeys them strictly and the UI can display accurate active badges.
  static ResolvedTurnCustomizations resolveTurnCustomizations(
    List<CustomizationItem> items, {
    required String userPrompt,
    List<String> pinnedSkillNames = const [],
    List<String> activePaths = const [],
    String workspaceRoot = '',
    String? sessionId,
    String? explicitlyInvokedSkill,
    bool includeGlobalGemini = false,
    bool includeSkillsCatalog = true,
    bool supportsTools = true,
    bool acpNativeMode = false,
    int maxRulesChars = 10000,
    int maxSkillsChars = 8000,
  }) {
    final relevantRules = activeRuleItems(
      items,
      includeGlobalGemini: includeGlobalGemini,
    );
    final partitioned = _partitionRules(
      relevantRules,
      userPrompt: userPrompt,
      activePaths: activePaths,
      workspaceRoot: workspaceRoot,
    );

    final appliedRules = <String>[];
    final seenRuleLabels = <String>{};
    for (final rule in relevantRules) {
      if (isModularRuleFile(rule)) {
        final rf = RuleFrontmatter.parse(_stripManagedMarker(rule.content ?? ''));
        if (rf.trigger == RuleTrigger.modelDecision) continue;
        if (rf.trigger == RuleTrigger.glob) {
          final matched = activePaths.any((p) {
            final normWs = workspaceRoot.replaceAll('\\', '/');
            final normP = p.replaceAll('\\', '/');
            final rel = (normWs.isNotEmpty && normP.startsWith('$normWs/'))
                ? normP.substring(normWs.length + 1)
                : normP;
            return rf.paths.any((pat) => matchesRuleGlob(pat, rel));
          });
          if (!matched) continue;
        }
        if (rf.trigger == RuleTrigger.manual) {
          final lowerPrompt = userPrompt.toLowerCase();
          final handle = '@${SkillFrontmatter.sanitizeSlug(rule.name)}';
          final stem = _basename(rule.pathOrCommand).replaceAll('.md', '');
          if (!lowerPrompt.contains(handle) && !lowerPrompt.contains('@$stem')) {
            continue;
          }
        }
      }
      final label = shortRuleDisplayName(rule);
      if (seenRuleLabels.add(label.toLowerCase())) {
        appliedRules.add(label);
      }
    }

    var agentsRulesBlock = '';
    if (partitioned.alwaysBodies.isNotEmpty ||
        partitioned.onDemandNotes.isNotEmpty) {
      final buf = StringBuffer('<agents_instructions>\n');
      buf.writeln(
        'MANDATORY WORKSPACE RULES: Strictly obey all instructions below in every response, plan, and code change unless the user explicitly overrides them.',
      );
      var remaining = maxRulesChars;
      for (final block in partitioned.alwaysBodies) {
        if (remaining <= 64) break;
        final chunk = block.length > remaining
            ? '${block.substring(0, remaining)}\n...[truncated]'
            : block;
        buf.writeln(chunk);
        buf.writeln();
        remaining -= chunk.length;
      }
      if (partitioned.onDemandNotes.isNotEmpty && remaining > 128) {
        buf.writeln('### Conditional / On-Demand Rules (read_file when relevant)');
        for (final note in partitioned.onDemandNotes) {
          if (note.length + 2 > remaining) break;
          buf.writeln(note);
          remaining -= note.length + 1;
        }
      }
      buf.write('</agents_instructions>');
      agentsRulesBlock = buf.toString().trim();
    }

    final rulesSignature = relevantRules
        .map((r) => '${r.pathOrCommand}:${(r.content ?? '').hashCode}')
        .join('|');

    // Resolve pinned + auto-matched skills (inlined directly for guaranteed obedience).
    final enabledSkills = enabledSkillItems(items);
    final pinnedNormalized = pinnedSkillNames
        .map((s) => SkillFrontmatter.sanitizeSlug(s))
        .where((s) => s.isNotEmpty)
        .toSet();
    final invokedSlug = explicitlyInvokedSkill != null
        ? SkillFrontmatter.sanitizeSlug(explicitlyInvokedSkill)
        : '';

    final inlinedSkills = <({CustomizationItem item, SkillFrontmatter parsed, bool pinned})>[];
    final inlinedSlugs = <String>{};
    if (invokedSlug.isNotEmpty) inlinedSlugs.add(invokedSlug);

    for (final s in enabledSkills) {
      final parsed = SkillFrontmatter.parse(s.content ?? '', fallbackName: s.name);
      final slug = SkillFrontmatter.sanitizeSlug(parsed.name);
      final nameSlug = SkillFrontmatter.sanitizeSlug(s.name);
      if ((pinnedNormalized.contains(slug) ||
              pinnedNormalized.contains(nameSlug)) &&
          inlinedSlugs.add(slug)) {
        inlinedSkills.add((item: s, parsed: parsed, pinned: true));
      }
    }

    final discoverable = _discoverableSkills(items);
    if (invokedSlug.isEmpty) {
      final autoMatched = _matchSkillForPrompt(userPrompt, discoverable);
      if (autoMatched != null) {
        final slug = SkillFrontmatter.sanitizeSlug(autoMatched.parsed.name);
        if (inlinedSlugs.add(slug)) {
          inlinedSkills.add((
            item: autoMatched.item,
            parsed: autoMatched.parsed,
            pinned: false,
          ));
        }
      }
    }

    final appliedSkills = <String>[
      if (explicitlyInvokedSkill != null && explicitlyInvokedSkill.isNotEmpty)
        explicitlyInvokedSkill,
    ];
    var activeSkillsBlock = '';
    if (inlinedSkills.isNotEmpty) {
      final sb = StringBuffer('<active_skills>\n');
      sb.writeln(
        'MANDATORY ACTIVE SKILLS: You MUST follow every instruction, workflow step, and verification rule in the SKILL.md(s) below for this turn.',
      );
      var remaining = maxSkillsChars;
      for (final entry in inlinedSkills) {
        if (remaining <= 128) break;
        final rendered = _renderSkillBody(
          entry.item,
          entry.parsed,
          argText: userPrompt,
          sessionId: sessionId,
        );
        final fullSection = '${rendered.header}\n${rendered.body}';
        final clipped = fullSection.length > remaining
            ? '${fullSection.substring(0, remaining)}\n...[truncated]'
            : fullSection;
        sb.writeln(clipped);
        sb.writeln();
        remaining -= clipped.length;
        appliedSkills.add(entry.parsed.name);
      }
      sb.write('</active_skills>');
      activeSkillsBlock = sb.toString().trim();
    }

    // Remaining discoverable skills catalog (Level-1 progressive disclosure).
    var catalogBlock = '';
    if (includeSkillsCatalog) {
      final remainingCatalog = discoverable.where((entry) {
        final slug = SkillFrontmatter.sanitizeSlug(entry.parsed.name);
        if (inlinedSlugs.contains(slug)) return false;
        if (acpNativeMode) return isClaudeOrLegacyItem(entry.item);
        return true;
      }).toList();
      if (remainingCatalog.isNotEmpty) {
        final tag = acpNativeMode ? 'additional_skills' : 'available_skills';
        final sb = StringBuffer('<$tag>\n');
        sb.writeln(
          supportsTools
              ? 'Available SKILL.md workflows — if a task matches a skill below, read its `SKILL.md` with `read_file` before acting:'
              : 'Available workspace & global skills:',
        );
        for (final s in remainingCatalog) {
          final desc = s.parsed.description == 'SKILL.md loaded' &&
                  s.item.description.isNotEmpty
              ? s.item.description
              : s.parsed.description;
          final resHint = s.item.resources.isNotEmpty
              ? ' [resources: ${s.item.resources.take(4).join(', ')}]'
              : '';
          sb.writeln(
            '- **${s.parsed.name}** (${s.item.scope}): $desc — `${s.item.pathOrCommand}`$resHint',
          );
        }
        sb.write('</$tag>');
        catalogBlock = sb.toString().trim();
      }
    }

    return ResolvedTurnCustomizations(
      appliedRules: appliedRules,
      appliedSkills: appliedSkills,
      agentsRulesBlock: agentsRulesBlock,
      activeSkillsBlock: activeSkillsBlock,
      catalogBlock: catalogBlock,
      rulesSignature: rulesSignature,
    );
  }
}
