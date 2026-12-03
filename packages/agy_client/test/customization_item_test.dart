import 'package:agy_client/agy_client.dart';
import 'package:test/test.dart';

void main() {
  test('SkillFrontmatter parses YAML frontmatter and scaffolds valid SKILL.md', () {
    const raw = '''---
name: release-check
description: "Verify release checksums and changelog"
---

# Release Check
Run tests first.
''';
    final parsed = SkillFrontmatter.parse(raw, fallbackName: 'fallback');
    expect(parsed.name, 'release-check');
    expect(parsed.description, 'Verify release checksums and changelog');
    expect(parsed.body, contains('# Release Check'));
    expect(parsed.body, isNot(contains('---')));

    final scaffolded = SkillFrontmatter.scaffold(
      name: 'My Cool Skill!',
      description: 'Checks formatting',
    );
    final reparsed =
        SkillFrontmatter.parse(scaffolded, fallbackName: 'fallback');
    expect(reparsed.name, 'my-cool-skill');
    expect(reparsed.description, 'Checks formatting');
  });

  test('SkillFrontmatter parses multiline folded/literal YAML and Claude Code flags', () {
    const raw = '''---
name: deploy-prod
description: >-
  Deploy validated artifacts to production.
  Requires explicit human invocation.
disable-model-invocation: true
user-invocable: false
context: fork
agent: release-captain
allowed-tools:
  - Bash(git:*)
  - Read
---

Run script at \${CLAUDE_SKILL_DIR}/scripts/deploy.sh for env \$0 (\$ARGUMENTS).
''';
    final parsed = SkillFrontmatter.parse(raw, fallbackName: 'fallback');
    expect(parsed.name, 'deploy-prod');
    expect(
      parsed.description,
      'Deploy validated artifacts to production. Requires explicit human invocation.',
    );
    expect(parsed.disableModelInvocation, isTrue);
    expect(parsed.userInvocable, isFalse);
    expect(parsed.contextMode, 'fork');
    expect(parsed.agent, 'release-captain');
    expect(parsed.allowedTools, ['Bash(git:*)', 'Read']);

    const literalRaw = '''---
name: lit-skill
description: |
  Line one.
  Line two.
---
Body here.
''';
    final lit = SkillFrontmatter.parse(literalRaw, fallbackName: 'lit');
    expect(lit.description, 'Line one.\nLine two.');
  });

  test('AgentCustomizationHelper resolves skill commands, AGENTS.md context, and OpenAI system prompt', () {
    final items = [
      const CustomizationItem(
        kind: CustomizationKind.rule,
        name: 'Global Rules (GEMINI.md)',
        scope: 'Global',
        pathOrCommand: '/home/.gemini/GEMINI.md',
        content: '<!-- antigravity-go:managed -->\nAndroid runtime rule.',
      ),
      const CustomizationItem(
        kind: CustomizationKind.rule,
        name: 'Project Agents (AGENTS.md)',
        scope: 'Project',
        pathOrCommand: '/proj/AGENTS.md',
        content: 'Always run dart test after edits.',
      ),
      const CustomizationItem(
        kind: CustomizationKind.skill,
        name: 'code-review',
        scope: 'Project',
        pathOrCommand: '/proj/.agents/skills/code-review/SKILL.md',
        description: 'Review PR diffs carefully',
        content: '''---
name: code-review
description: Review PR diffs carefully
---
Check null safety and error handling.
''',
      ),
    ];

    final invoked = AgentCustomizationHelper.resolveInvokedSkillPrompt(
      '/code-review check auth.dart',
      items,
    );
    expect(invoked, isNotNull);
    expect(invoked, contains('[Active Skill: code-review'));
    expect(invoked, contains('Check null safety and error handling.'));
    expect(invoked, contains('User request: check auth.dart'));

    final explicitSkill = AgentCustomizationHelper.resolveInvokedSkillPrompt(
      '/skill code-review',
      items,
    );
    expect(explicitSkill, contains('Check null safety and error handling.'));

    final agentsCtx = AgentCustomizationHelper.buildAgentsContextBlock(items);
    expect(agentsCtx, contains('<agents_instructions>'));
    expect(agentsCtx, contains('Always run dart test after edits.'));
    expect(agentsCtx, isNot(contains('Android runtime rule.')));

    final openAiSys =
        AgentCustomizationHelper.buildOpenAiSystemCustomizations(items);
    expect(openAiSys, contains('Android runtime rule.'));
    expect(openAiSys, isNot(contains('antigravity-go:managed')));
    expect(openAiSys, contains('Always run dart test after edits.'));
    expect(openAiSys, contains('Available Skills (SKILL.md)'));
    expect(openAiSys, contains('**code-review**'));
  });

  test('AgentCustomizationHelper handles \$ARGUMENTS, resources, override precedence, path-scoped rules, and ACP Claude supplement', () {
    final items = [
      const CustomizationItem(
        kind: CustomizationKind.rule,
        name: 'Project Agents (AGENTS.md)',
        scope: 'Project',
        pathOrCommand: '/repo/AGENTS.md',
        content: 'Old root AGENTS that should be overridden.',
      ),
      const CustomizationItem(
        kind: CustomizationKind.rule,
        name: 'Project Agents Override (AGENTS.override.md)',
        scope: 'Project',
        pathOrCommand: '/repo/AGENTS.override.md',
        content: 'Override rule wins in /repo.',
      ),
      const CustomizationItem(
        kind: CustomizationKind.rule,
        name: 'Project Claude (CLAUDE.md)',
        scope: 'Project',
        pathOrCommand: '/repo/CLAUDE.md',
        content: 'Follow strict null-safety and Kotlin tests.',
      ),
      const CustomizationItem(
        kind: CustomizationKind.rule,
        name: 'api.md',
        scope: 'Project',
        pathOrCommand: '/repo/.claude/rules/api.md',
        content: '''---
paths:
  - "src/api/**"
---
Validate all HTTP input schemas.
''',
      ),
      const CustomizationItem(
        kind: CustomizationKind.rule,
        name: 'security.md',
        scope: 'Project',
        pathOrCommand: '/repo/.agents/rules/security.md',
        content: '''---
trigger: model_decision
description: Apply when modifying auth or token storage
---
Never log raw bearer tokens.
''',
      ),
      const CustomizationItem(
        kind: CustomizationKind.skill,
        name: 'migrate-db',
        scope: 'Project',
        pathOrCommand: '/repo/.claude/skills/migrate-db/SKILL.md',
        description: 'Run database migrations safely using schema tools',
        resources: ['scripts/run.sh', 'references/checklist.md'],
        content: '''---
name: migrate-db
description: >-
  Run database migrations safely using schema tools.
allowed-tools: Bash Read
---
Execute \${CLAUDE_SKILL_DIR}/scripts/run.sh for target \$0 (all: \$ARGUMENTS).
''',
      ),
      const CustomizationItem(
        kind: CustomizationKind.skill,
        name: 'hidden-auto',
        scope: 'Project',
        pathOrCommand: '/repo/.claude/skills/hidden-auto/SKILL.md',
        description: 'Background helper skill',
        content: '''---
name: hidden-auto
description: Background helper skill
user-invocable: false
---
Background instructions.
''',
      ),
      const CustomizationItem(
        kind: CustomizationKind.skill,
        name: 'manual-deploy',
        scope: 'Project',
        pathOrCommand: '/repo/.claude/skills/manual-deploy/SKILL.md',
        description: 'Dangerous prod deploy',
        content: '''---
name: manual-deploy
description: Dangerous prod deploy
disable-model-invocation: true
---
Deploy prod.
''',
      ),
    ];

    // Slash menu excludes `user-invocable: false`.
    final menuSkills = AgentCustomizationHelper.userInvocableSkills(items);
    expect(menuSkills.map((s) => s.name), isNot(contains('hidden-auto')));
    expect(menuSkills.map((s) => s.name), contains('migrate-db'));
    expect(menuSkills.map((s) => s.name), contains('manual-deploy'));

    // Argument & skill-dir substitution + resource surfacing.
    final expanded = AgentCustomizationHelper.resolveInvokedSkillPrompt(
      '/migrate-db staging --dry-run',
      items,
    );
    expect(expanded, isNotNull);
    expect(
      expanded,
      contains('Execute /repo/.claude/skills/migrate-db/scripts/run.sh for target staging (all: staging --dry-run).'),
    );
    expect(expanded, contains('Allowed tools: Bash, Read'));
    expect(expanded, contains('scripts/run.sh, references/checklist.md'));

    // Override precedence + path-scoped + model_decision progressive disclosure.
    final withApiPath = AgentCustomizationHelper.buildAgentsContextBlock(
      items,
      activePaths: const ['src/api/users.dart'],
      workspaceRoot: '/repo',
    );
    expect(withApiPath, isNot(contains('Old root AGENTS that should be overridden.')));
    expect(withApiPath, contains('Override rule wins in /repo.'));
    expect(withApiPath, contains('Validate all HTTP input schemas.'));
    expect(withApiPath, isNot(contains('Never log raw bearer tokens.')));
    expect(withApiPath, contains('Apply when modifying auth or token storage'));

    // OpenAI / Dextop catalog omits `disable-model-invocation: true` skills.
    final openAiNoTools = AgentCustomizationHelper.buildOpenAiSystemCustomizations(
      items,
      supportsTools: false,
      userPrompt: 'Please help migrate-db staging schema',
    );
    expect(openAiNoTools, contains('**migrate-db**'));
    expect(openAiNoTools, isNot(contains('**manual-deploy**')));
    expect(openAiNoTools, contains('Activated Skill (migrate-db)'));

    // ACP Quota Saver ON still preserves CLAUDE.md, AGENTS.override.md, and .claude/skills.
    final acpQuotaSaver = AgentCustomizationHelper.buildAcpSupplementalContext(
      items,
      includeAllProjectAgents: false,
    );
    expect(acpQuotaSaver, contains('Follow strict null-safety and Kotlin tests.'));
    expect(acpQuotaSaver, contains('Override rule wins in /repo.'));
    expect(acpQuotaSaver, contains('<additional_skills>'));
    expect(acpQuotaSaver, contains('**migrate-db**'));

    // Path-scoped rule matching helper for lazy read_file injection.
    final pathMatches = AgentCustomizationHelper.findMatchingPathScopedRules(
      items,
      filePath: '/repo/src/api/v1/orders.ts',
      workspaceRoot: '/repo',
    );
    expect(pathMatches.length, 1);
    expect(pathMatches.first.name, 'api.md');
  });

  test('Bundled harness-skills are surfaced in ACP supplemental context and slash expansion', () {
    final items = [
      const CustomizationItem(
        kind: CustomizationKind.skill,
        name: 'commit-push',
        scope: 'Built-in',
        pathOrCommand: '/home/.gemini/antigravity-cli/harness-skills/commit-push/SKILL.md',
        description: 'Safe Android Git commit and push using GIT_ASKPASS',
        content: '''---
name: commit-push
description: >-
  Safe Android Git commit and push using GIT_ASKPASS.
---
Commit and push cleanly: \$ARGUMENTS
''',
      ),
    ];

    final acp = AgentCustomizationHelper.buildAcpSupplementalContext(
      items,
      includeAllProjectAgents: false,
    );
    expect(acp, contains('<additional_skills>'));
    expect(acp, contains('**commit-push**'));

    final invoked = AgentCustomizationHelper.resolveInvokedSkillPrompt(
      '/commit-push origin main',
      items,
    );
    expect(invoked, contains('Commit and push cleanly: origin main'));
  });

  test('resolveTurnCustomizations enforces AGENTS.md, pinned skills, auto-matched skills, and parseImportedSkillFile', () {
    final items = [
      const CustomizationItem(
        kind: CustomizationKind.rule,
        name: 'Project Agents (AGENTS.md)',
        scope: 'Project',
        pathOrCommand: '/repo/AGENTS.md',
        content: 'Always use Riverpod and run dart test.',
      ),
      const CustomizationItem(
        kind: CustomizationKind.rule,
        name: 'Project Claude (CLAUDE.md)',
        scope: 'Project',
        pathOrCommand: '/repo/CLAUDE.md',
        content: 'Keep mobile widgets overflow-free.',
      ),
      const CustomizationItem(
        kind: CustomizationKind.skill,
        name: 'deploy-prod',
        scope: 'Project',
        pathOrCommand: '/repo/.agents/skills/deploy-prod/SKILL.md',
        description: 'Deploy production builds carefully',
        content: '''---
name: deploy-prod
description: Deploy production builds carefully
disable-model-invocation: true
---
Check staging before deploying \$ARGUMENTS.
''',
      ),
      const CustomizationItem(
        kind: CustomizationKind.skill,
        name: 'code-review',
        scope: 'Project',
        pathOrCommand: '/repo/.agents/skills/code-review/SKILL.md',
        description: 'Audit diffs and inspect regressions thoroughly',
        content: '''---
name: code-review
description: Audit diffs and inspect regressions thoroughly
---
Inspect every changed line for security and null safety.
''',
      ),
    ];

    // 1. Pinned skill is force-injected even when disable-model-invocation: true;
    //    auto-matched skill is also injected; AGENTS.md & CLAUDE.md enforced in ACP.
    final resolved = AgentCustomizationHelper.resolveTurnCustomizations(
      items,
      userPrompt: 'Please audit diffs and inspect regressions on auth.dart',
      pinnedSkillNames: const ['deploy-prod'],
      acpNativeMode: true,
      supportsTools: true,
    );
    expect(resolved.appliedRules, ['AGENTS.md', 'CLAUDE.md']);
    expect(resolved.appliedSkills, containsAll(['deploy-prod', 'code-review']));
    expect(resolved.agentsRulesBlock, contains('MANDATORY WORKSPACE RULES'));
    expect(resolved.agentsRulesBlock, contains('Always use Riverpod'));
    expect(resolved.activeSkillsBlock, contains('MANDATORY ACTIVE SKILLS'));
    expect(resolved.activeSkillsBlock, contains('Check staging before deploying'));
    expect(resolved.activeSkillsBlock, contains('Inspect every changed line'));
    expect(resolved.catalogBlock, isNot(contains('**code-review**')));

    // 2. Unpinned disable-model-invocation skill is NOT auto-activated.
    final withoutPin = AgentCustomizationHelper.resolveTurnCustomizations(
      items,
      userPrompt: 'deploy-prod now',
      acpNativeMode: false,
    );
    expect(withoutPin.appliedSkills, isNot(contains('deploy-prod')));

    // 3. Importing a raw markdown file without frontmatter normalizes it cleanly.
    final importedNoFm = AgentCustomizationHelper.parseImportedSkillFile(
      '# My Checklist\nVerify all widgets on 360px phones.\n',
      filePath: '/sdcard/Download/mobile-audit/SKILL.md',
    );
    expect(importedNoFm.slug, 'mobile-audit');
    expect(importedNoFm.normalizedContent, startsWith('---\nname: mobile-audit\n'));
    expect(importedNoFm.normalizedContent, contains('Verify all widgets on 360px phones.'));
  });
}
