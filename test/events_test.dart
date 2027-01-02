import 'dart:convert';

import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

void main() {
  group('new RunEvent JSON round-trips', () {
    test('PlanRejectedEvent preserves every field', () {
      const event = PlanRejectedEvent(
        runId: 'run-1',
        iteration: 2,
        reason: 'Plan needs clearer test coverage before build.',
        findingsCount: 1,
      );
      final json = event.toJson();
      expect(json['type'], 'plan_rejected');
      final decoded = PlanRejectedEvent.fromJson(json);
      expect(decoded.runId, event.runId);
      expect(decoded.iteration, event.iteration);
      expect(decoded.reason, event.reason);
      expect(decoded.findingsCount, event.findingsCount);
      // Also via the dispatching factory, through a real JSON string.
      final viaString = RunEvent.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, Object?>,
      );
      expect(viaString, isA<PlanRejectedEvent>());
      expect((viaString as PlanRejectedEvent).findingsCount, 1);
    });

    test('CodeRejectedToBuildEvent preserves source and every field', () {
      for (final source in [
        GraphNode.verify,
        GraphNode.codeReview,
        GraphNode.prReview,
      ]) {
        final event = CodeRejectedToBuildEvent(
          runId: 'run-2',
          source: source,
          iteration: 3,
          reason: 'Rejected: $source',
        );
        final json = event.toJson();
        expect(json['type'], 'code_rejected_to_build');
        expect(json['source'], source.name);
        final decoded = RunEvent.fromJson(json);
        expect(decoded, isA<CodeRejectedToBuildEvent>());
        final typed = decoded as CodeRejectedToBuildEvent;
        expect(typed.runId, event.runId);
        expect(typed.source, source);
        expect(typed.iteration, event.iteration);
        expect(typed.reason, event.reason);
      }
    });

    test('HeartbeatEvent preserves stage, timestamp, and nullable activeRole', () {
      final ts = DateTime.utc(2026, 1, 2, 3, 4, 5);
      final withRole = HeartbeatEvent(
        runId: 'run-3',
        stage: LifecycleStage.reviewingPlan,
        timestamp: ts,
        activeRole: 'plan_reviewer',
      );
      final json = withRole.toJson();
      expect(json['type'], 'heartbeat');
      expect(json['stage'], 'reviewing_plan');
      expect(json['timestamp'], ts.toIso8601String());
      final decoded = RunEvent.fromJson(json) as HeartbeatEvent;
      expect(decoded.runId, 'run-3');
      expect(decoded.stage, LifecycleStage.reviewingPlan);
      expect(decoded.timestamp, ts);
      expect(decoded.activeRole, 'plan_reviewer');

      final withoutRole = HeartbeatEvent(
        runId: 'run-3',
        stage: LifecycleStage.merging,
        timestamp: ts,
      );
      final decodedNull = RunEvent.fromJson(withoutRole.toJson())
          as HeartbeatEvent;
      expect(decodedNull.activeRole, isNull);
      expect(decodedNull.stage, LifecycleStage.merging);

      // Absent activeRole key also decodes as null.
      final absent = Map<String, Object?>.from(withoutRole.toJson())
        ..remove('activeRole');
      expect((RunEvent.fromJson(absent) as HeartbeatEvent).activeRole, isNull);
    });

    test('WaitStateChangedEvent preserves state and optional fields', () {
      for (final state in WaitState.values) {
        final event = WaitStateChangedEvent(
          runId: 'run-4',
          state: state,
          reason: 'reason for ${state.wireName}',
          retryAfterMs: 1234,
        );
        final json = event.toJson();
        expect(json['type'], 'wait_state_changed');
        expect(json['state'], state.wireName);
        final decoded = RunEvent.fromJson(json) as WaitStateChangedEvent;
        expect(decoded.runId, 'run-4');
        expect(decoded.state, state);
        expect(decoded.reason, 'reason for ${state.wireName}');
        expect(decoded.retryAfterMs, 1234);
      }

      final bare = WaitStateChangedEvent(runId: 'run-4', state: WaitState.none);
      final decodedBare = RunEvent.fromJson(bare.toJson())
          as WaitStateChangedEvent;
      expect(decodedBare.reason, isNull);
      expect(decodedBare.retryAfterMs, isNull);

      // Absent optional keys decode as null.
      final absent = Map<String, Object?>.from(bare.toJson())
        ..remove('reason')
        ..remove('retryAfterMs');
      final decodedAbsent = RunEvent.fromJson(absent) as WaitStateChangedEvent;
      expect(decodedAbsent.reason, isNull);
      expect(decodedAbsent.retryAfterMs, isNull);
    });

    test('type discriminators are present and distinct', () {
      final types = {
        const PlanRejectedEvent(
          runId: 'r',
          iteration: 1,
          reason: 'x',
          findingsCount: 0,
        ).toJson()['type'],
        const CodeRejectedToBuildEvent(
          runId: 'r',
          source: GraphNode.verify,
          iteration: 1,
          reason: 'x',
        ).toJson()['type'],
        HeartbeatEvent(
          runId: 'r',
          stage: LifecycleStage.scoped,
          timestamp: DateTime.utc(2026),
        ).toJson()['type'],
        const WaitStateChangedEvent(runId: 'r', state: WaitState.none)
            .toJson()['type'],
      };
      expect(types, {'plan_rejected', 'code_rejected_to_build', 'heartbeat', 'wait_state_changed'});
    });

    test('RunEvent.fromJson throws FormatException for unknown types', () {
      expect(
        () => RunEvent.fromJson({'type': 'nope', 'runId': 'r'}),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => RunEvent.fromJson({'runId': 'r'}),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => RunEvent.fromJson({
          'type': 'heartbeat',
          'runId': 'r',
          'stage': 'bogus',
          'timestamp': DateTime.utc(2026).toIso8601String(),
        }),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => RunEvent.fromJson({
          'type': 'code_rejected_to_build',
          'runId': 'r',
          'source': 'bogus',
          'iteration': 1,
          'reason': 'x',
        }),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => RunEvent.fromJson({
          'type': 'wait_state_changed',
          'runId': 'r',
          'state': 'bogus',
        }),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
