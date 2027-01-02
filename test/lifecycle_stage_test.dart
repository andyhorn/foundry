import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

void main() {
  group('LifecycleStage', () {
    test('has exactly the seven specified wire names', () {
      expect(LifecycleStage.values, hasLength(7));
      expect(
        LifecycleStage.values.map((s) => s.wireName).toList(),
        [
          'scoped',
          'planned',
          'reviewing_plan',
          'building',
          'reviewing_code',
          'merging',
          'done',
        ],
      );
    });

    test('lifecycleStageVersion is 1', () {
      expect(lifecycleStageVersion, 1);
    });

    test('fromWireName round-trips and rejects unknown values', () {
      for (final stage in LifecycleStage.values) {
        expect(LifecycleStage.fromWireName(stage.wireName), stage);
      }
      expect(
        () => LifecycleStage.fromWireName('bogus'),
        throwsA(isA<FormatException>()),
      );
    });

    test('enumerates every GraphNode x RunOutcome deterministically', () {
      for (final node in GraphNode.values) {
        for (final outcome in RunOutcome.values) {
          final statuses = <GraphNode, NodeStatus>{
            for (final n in GraphNode.values) n: NodeStatus.pending,
          };
          statuses[node] = NodeStatus.running;
          final first = lifecycleStageFor(
            currentNode: node,
            nodeStatuses: statuses,
            outcome: outcome,
          );
          final second = lifecycleStageFor(
            currentNode: node,
            nodeStatuses: statuses,
            outcome: outcome,
          );
          expect(first, second, reason: '$node / $outcome');
          expect(LifecycleStage.values, contains(first));
        }
      }
    });

    test('enumerates every GraphNode x RunOutcome with no current node', () {
      for (final node in GraphNode.values) {
        for (final outcome in RunOutcome.values) {
          final statuses = <GraphNode, NodeStatus>{
            for (final n in GraphNode.values) n: NodeStatus.pending,
          };
          statuses[node] = NodeStatus.passed;
          final first = lifecycleStageFor(
            currentNode: null,
            nodeStatuses: statuses,
            outcome: outcome,
          );
          final second = lifecycleStageFor(
            currentNode: null,
            nodeStatuses: statuses,
            outcome: outcome,
          );
          expect(first, second, reason: '$node / $outcome');
        }
      }
    });

    Map<GraphNode, NodeStatus> statusesWith(
      GraphNode node,
      NodeStatus status,
    ) =>
        <GraphNode, NodeStatus>{
          for (final n in GraphNode.values) n: NodeStatus.pending,
          node: status,
        };

    test('spot checks: passed nodes', () {
      expect(
        lifecycleStageFor(
          currentNode: GraphNode.issueReview,
          nodeStatuses: statusesWith(GraphNode.issueReview, NodeStatus.passed),
          outcome: RunOutcome.running,
        ),
        LifecycleStage.scoped,
      );
      expect(
        lifecycleStageFor(
          currentNode: GraphNode.plan,
          nodeStatuses: statusesWith(GraphNode.plan, NodeStatus.passed),
          outcome: RunOutcome.running,
        ),
        LifecycleStage.planned,
      );
    });

    test('spot checks: running nodes', () {
      expect(
        lifecycleStageFor(
          currentNode: GraphNode.planReview,
          nodeStatuses: statusesWith(GraphNode.planReview, NodeStatus.running),
          outcome: RunOutcome.running,
        ),
        LifecycleStage.reviewingPlan,
      );
      for (final node in [GraphNode.build, GraphNode.verify]) {
        expect(
          lifecycleStageFor(
            currentNode: node,
            nodeStatuses: statusesWith(node, NodeStatus.running),
            outcome: RunOutcome.running,
          ),
          LifecycleStage.building,
          reason: node.name,
        );
      }
      for (final node in [GraphNode.codeReview, GraphNode.prReview]) {
        expect(
          lifecycleStageFor(
            currentNode: node,
            nodeStatuses: statusesWith(node, NodeStatus.running),
            outcome: RunOutcome.running,
          ),
          LifecycleStage.reviewingCode,
          reason: node.name,
        );
      }
      for (final node in [GraphNode.openPr, GraphNode.awaitApproval]) {
        for (final status in [NodeStatus.running, NodeStatus.waiting]) {
          expect(
            lifecycleStageFor(
              currentNode: node,
              nodeStatuses: statusesWith(node, status),
              outcome: RunOutcome.running,
            ),
            LifecycleStage.merging,
            reason: '${node.name} / $status',
          );
        }
      }
    });

    test('spot checks: terminal outcomes are done', () {
      for (final outcome in [
        RunOutcome.approved,
        RunOutcome.failed,
        RunOutcome.held,
        RunOutcome.changesRequested,
      ]) {
        expect(
          lifecycleStageFor(
            currentNode: GraphNode.build,
            nodeStatuses: statusesWith(GraphNode.build, NodeStatus.running),
            outcome: outcome,
          ),
          LifecycleStage.done,
          reason: outcome.name,
        );
      }
      expect(
        lifecycleStageFor(
          currentNode: GraphNode.awaitApproval,
          nodeStatuses:
              statusesWith(GraphNode.awaitApproval, NodeStatus.waiting),
          outcome: RunOutcome.awaitingApproval,
        ),
        LifecycleStage.merging,
      );
    });

    test('fallback is scoped when nothing has passed', () {
      expect(
        lifecycleStageFor(
          currentNode: null,
          nodeStatuses: {
            for (final n in GraphNode.values) n: NodeStatus.pending,
          },
          outcome: RunOutcome.queued,
        ),
        LifecycleStage.scoped,
      );
    });
  });
}
