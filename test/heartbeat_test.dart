import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

void main() {
  group('heartbeat emission', () {
    test('10ms interval emits periodic heartbeats plus a final merging one',
        () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: MockLlmClient(),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
        heartbeatInterval: const Duration(milliseconds: 10),
      );
      final events = <RunEvent>[];
      final run = await engine.run(await github.getIssue(101), onEvent: events.add);

      expect(run.outcome, RunOutcome.awaitingApproval);
      final heartbeats = events.whereType<HeartbeatEvent>().toList();
      expect(heartbeats, isNotEmpty);
      // Final heartbeat immediately before RunFinishedEvent, stage merging.
      final finishedIndex = events.indexWhere((e) => e is RunFinishedEvent);
      expect(finishedIndex, isNonNegative);
      expect(events[finishedIndex - 1], isA<HeartbeatEvent>());
      final finalHeartbeat = events[finishedIndex - 1] as HeartbeatEvent;
      expect(finalHeartbeat.stage, LifecycleStage.merging);
      expect(finalHeartbeat.runId, run.runId);
      // At least one periodic heartbeat before the final one.
      expect(heartbeats.length, greaterThanOrEqualTo(2));
      // Every heartbeat carries a parseable timestamp and a known stage.
      for (final h in heartbeats) {
        expect(LifecycleStage.values, contains(h.stage));
        expect(DateTime.tryParse(h.timestamp.toIso8601String()), isNotNull);
      }
    });

    test('null interval emits no periodic heartbeat but still a final one',
        () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: MockLlmClient(),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
        heartbeatInterval: null,
      );
      final events = <RunEvent>[];
      await engine.run(await github.getIssue(101), onEvent: events.add);

      final heartbeats = events.whereType<HeartbeatEvent>().toList();
      expect(heartbeats, hasLength(1));
      final finishedIndex = events.indexWhere((e) => e is RunFinishedEvent);
      expect(events[finishedIndex - 1], same(heartbeats.single));
      expect(heartbeats.single.stage, LifecycleStage.merging);
    });
  });
}
