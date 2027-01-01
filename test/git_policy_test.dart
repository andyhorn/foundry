import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

void main() {
  group('GitPolicy', () {
    test('blocks destructive and remote git commands for builder', () {
      expect(GitPolicy.checkCommand('git push origin main', AgentRole.builder), isNotNull);
      expect(GitPolicy.checkCommand('git reset --hard', AgentRole.builder), isNotNull);
      expect(GitPolicy.checkCommand('git commit -m "hi"', AgentRole.builder), isNotNull);
      expect(GitPolicy.checkCommand('git -c core.fsmonitor=evil status', AgentRole.builder), isNotNull);
      expect(GitPolicy.checkCommand('git status', AgentRole.builder), isNull);
      expect(GitPolicy.checkCommand('dart test', AgentRole.builder), isNull);
    });

    test('allows only read-only git commands for reviewers', () {
      expect(GitPolicy.checkCommand('git diff HEAD', AgentRole.codeReviewer), isNull);
      expect(GitPolicy.checkCommand('git log -n 5', AgentRole.codeReviewer), isNull);
      expect(GitPolicy.checkCommand('rm -rf /', AgentRole.codeReviewer), isNotNull);
      expect(GitPolicy.checkCommand('git checkout main', AgentRole.codeReviewer), isNotNull);
    });
  });

  group('GuardedPaths', () {
    test('detects exact and nested guarded paths', () {
      final guarded = GuardedPaths(['foundry.yaml', 'secrets']);
      expect(
        guarded.findHits(['lib/a.dart', 'foundry.yaml', 'secrets/key.pem']),
        ['foundry.yaml', 'secrets/key.pem'],
      );
      expect(guarded.isGuarded('.git/config'), isTrue);
      expect(guarded.isGuarded('lib/main.dart'), isFalse);
    });
  });
}
