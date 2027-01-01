import 'dart:io';

import 'package:foundry/foundry.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('repo_instructions', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('foundry-agents-md-');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('returns null when AGENTS.md is missing', () {
      expect(loadAgentsMd(tempDir.path), isNull);
    });

    test('returns null when AGENTS.md is empty or whitespace-only', () {
      File(p.join(tempDir.path, 'AGENTS.md')).writeAsStringSync('   \n\t\n');
      expect(loadAgentsMd(tempDir.path), isNull);
    });

    test('loads non-empty AGENTS.md verbatim', () {
      const contents = '# Rules\n\nFollow docs/agents/domain.md.\n';
      File(p.join(tempDir.path, 'AGENTS.md')).writeAsStringSync(contents);
      expect(loadAgentsMd(tempDir.path), contents);
    });

    test('appendRepoInstructions leaves prompt unchanged when null or blank', () {
      const base = 'Base system prompt.';
      expect(appendRepoInstructions(base, null), base);
      expect(appendRepoInstructions(base, '  \n '), base);
    });

    test('appendRepoInstructions appends delimited block with precedence and tool guidance', () {
      const base = 'Base system prompt.\n';
      const agentsMd = '# Repo Rules\nUse docs/guide.md.';
      final combined = appendRepoInstructions(base, agentsMd);

      expect(combined, startsWith('Base system prompt.\n\n'));
      expect(combined, contains('Foundry guardrails always take precedence'));
      expect(combined, contains('read_file'));
      expect(combined, contains('list_files'));
      expect(combined, contains('<AGENTS.md>\n$agentsMd\n</AGENTS.md>\n'));
    });
  });
}
