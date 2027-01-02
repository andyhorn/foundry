/// Nodes in the Foundry agent graph.
enum GraphNode {
  issueReview('Issue Review', 'Review & scope issue'),
  plan('Plan', 'Draft implementation plan'),
  planReview('Plan Review', 'Review plan against criteria'),
  build('Build', 'Implement changes in worktree'),
  verify('Verify', 'Run verify commands & guards'),
  codeReview('Code Review', 'Review diff & acceptance criteria'),
  openPr('Open PR', 'Push branch & open PR(s)'),
  prReview('PR Review', 'Review opened PR(s)'),
  awaitApproval('Awaiting Approval', 'Ready for human sign-off');

  const GraphNode(this.label, this.description);

  final String label;
  final String description;
}

/// Execution state for a single graph node.
enum NodeStatus {
  pending,
  running,
  passed,
  failed,
  waiting,
  skipped,
}

/// High-level lifecycle stage of a [FactoryRun], derived deterministically
/// from the current node, node statuses, and outcome.
///
/// Wire names are snake_case and stable; [lifecycleStageVersion] versions
/// the mapping so consumers can detect changes.
enum LifecycleStage {
  scoped('scoped'),
  planned('planned'),
  reviewingPlan('reviewing_plan'),
  building('building'),
  reviewingCode('reviewing_code'),
  merging('merging'),
  done('done');

  const LifecycleStage(this.wireName);

  final String wireName;

  static LifecycleStage fromWireName(String wireName) {
    for (final stage in LifecycleStage.values) {
      if (stage.wireName == wireName) return stage;
    }
    throw FormatException('Unknown LifecycleStage wire name: $wireName');
  }
}

/// Version of the [LifecycleStage] mapping produced by [lifecycleStageFor].
const int lifecycleStageVersion = 1;

/// Pure, deterministic mapping from run state to a [LifecycleStage].
///
/// Precedence:
/// 1. Terminal outcomes (approved, failed, held, changesRequested) -> done.
/// 2. awaitingApproval -> merging.
/// 3. Current node with status running or waiting, mapped by node.
/// 4. Most-advanced passed node in [GraphNode] order.
/// 5. Fallback: scoped.
LifecycleStage lifecycleStageFor({
  required GraphNode? currentNode,
  required Map<GraphNode, NodeStatus> nodeStatuses,
  required RunOutcome outcome,
}) {
  switch (outcome) {
    case RunOutcome.approved:
    case RunOutcome.failed:
    case RunOutcome.held:
    case RunOutcome.changesRequested:
      return LifecycleStage.done;
    case RunOutcome.awaitingApproval:
      return LifecycleStage.merging;
    case RunOutcome.queued:
    case RunOutcome.running:
    case RunOutcome.awaitingInput:
      break;
  }

  if (currentNode != null) {
    final status = nodeStatuses[currentNode];
    if (status == NodeStatus.running || status == NodeStatus.waiting) {
      return switch (currentNode) {
        GraphNode.issueReview => LifecycleStage.scoped,
        GraphNode.plan => LifecycleStage.planned,
        GraphNode.planReview => LifecycleStage.reviewingPlan,
        GraphNode.build || GraphNode.verify => LifecycleStage.building,
        GraphNode.codeReview || GraphNode.prReview =>
          LifecycleStage.reviewingCode,
        GraphNode.openPr || GraphNode.awaitApproval => LifecycleStage.merging,
      };
    }
  }

  for (final node in GraphNode.values.reversed) {
    if (nodeStatuses[node] == NodeStatus.passed) {
      return switch (node) {
        GraphNode.issueReview => LifecycleStage.scoped,
        GraphNode.plan || GraphNode.planReview => LifecycleStage.planned,
        GraphNode.build || GraphNode.verify => LifecycleStage.building,
        GraphNode.codeReview => LifecycleStage.reviewingCode,
        GraphNode.openPr || GraphNode.prReview || GraphNode.awaitApproval =>
          LifecycleStage.merging,
      };
    }
  }

  return LifecycleStage.scoped;
}

/// Terminal or paused outcome of a [FactoryRun].
enum RunOutcome {
  queued,
  running,
  awaitingInput,
  awaitingApproval,
  approved,
  changesRequested,
  held,
  failed,
}

/// A blocking question posed by an agent via `ask_human`.
class PendingQuestion {
  const PendingQuestion({
    required this.id,
    required this.node,
    required this.role,
    required this.message,
    this.options = const [],
    required this.askedAt,
    this.answer,
    this.answeredAt,
  });

  final String id;
  final GraphNode node;
  final String role;
  final String message;
  final List<String> options;
  final DateTime askedAt;
  final String? answer;
  final DateTime? answeredAt;

  bool get isAnswered => answer != null;

  PendingQuestion copyWith({
    String? answer,
    DateTime? answeredAt,
  }) =>
      PendingQuestion(
        id: id,
        node: node,
        role: role,
        message: message,
        options: options,
        askedAt: askedAt,
        answer: answer ?? this.answer,
        answeredAt: answeredAt ?? this.answeredAt,
      );

  factory PendingQuestion.fromJson(Map<String, Object?> json) {
    final nodeName = (json['node'] ?? '').toString();
    final node = GraphNode.values.firstWhere(
      (n) => n.name == nodeName,
      orElse: () => GraphNode.build,
    );
    return PendingQuestion(
      id: (json['id'] ?? '').toString(),
      node: node,
      role: (json['role'] ?? 'agent').toString(),
      message: (json['message'] ?? '').toString(),
      options: _strList(json['options']),
      askedAt: DateTime.tryParse((json['askedAt'] ?? '').toString()) ??
          DateTime.now(),
      answer: json['answer']?.toString(),
      answeredAt: json['answeredAt'] != null
          ? DateTime.tryParse(json['answeredAt'].toString())
          : null,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'node': node.name,
        'role': role,
        'message': message,
        'options': options,
        'askedAt': askedAt.toIso8601String(),
        'answer': answer,
        'answeredAt': answeredAt?.toIso8601String(),
      };
}

/// Structured review result emitted by review nodes.
class ReviewVerdict {
  const ReviewVerdict({
    required this.node,
    required this.approved,
    required this.summary,
    this.findings = const [],
    this.iteration = 1,
  });

  final GraphNode node;
  final bool approved;
  final String summary;
  final List<String> findings;
  final int iteration;

  factory ReviewVerdict.fromJson(Map<String, Object?> json) {
    final nodeName = (json['node'] ?? '').toString();
    final node = GraphNode.values.firstWhere(
      (n) => n.name == nodeName,
      orElse: () => GraphNode.codeReview,
    );
    final rawFindings = json['findings'];
    return ReviewVerdict(
      node: node,
      approved: json['approved'] == true,
      summary: (json['summary'] ?? '').toString(),
      findings: rawFindings is List
          ? rawFindings.map((e) => e.toString()).toList()
          : const [],
      iteration: (json['iteration'] as num?)?.toInt() ?? 1,
    );
  }

  Map<String, Object?> toJson() => {
        'node': node.name,
        'approved': approved,
        'summary': summary,
        'findings': findings,
        'iteration': iteration,
      };
}

/// Result of reviewing and scoping an issue before planning.
class IssueBrief {
  const IssueBrief({
    required this.summary,
    required this.inScope,
    this.outOfScope = const [],
    this.acceptanceCriteria = const [],
    this.risks = const [],
  });

  final String summary;
  final List<String> inScope;
  final List<String> outOfScope;
  final List<String> acceptanceCriteria;
  final List<String> risks;

  factory IssueBrief.fromJson(Map<String, Object?> json) => IssueBrief(
        summary: (json['summary'] ?? '').toString(),
        inScope: _strList(json['inScope']),
        outOfScope: _strList(json['outOfScope']),
        acceptanceCriteria: _strList(json['acceptanceCriteria']),
        risks: _strList(json['risks']),
      );

  Map<String, Object?> toJson() => {
        'summary': summary,
        'inScope': inScope,
        'outOfScope': outOfScope,
        'acceptanceCriteria': acceptanceCriteria,
        'risks': risks,
      };
}

/// A slice of a plan (can become a separate PR in stacked mode).
class PlanSlice {
  const PlanSlice({
    required this.id,
    required this.title,
    required this.description,
    this.files = const [],
  });

  final String id;
  final String title;
  final String description;
  final List<String> files;

  factory PlanSlice.fromJson(Map<String, Object?> json) => PlanSlice(
        id: (json['id'] ?? 'slice-1').toString(),
        title: (json['title'] ?? '').toString(),
        description: (json['description'] ?? '').toString(),
        files: _strList(json['files']),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'description': description,
        'files': files,
      };
}

/// The implementation plan produced by the planner node.
class PlanSpec {
  const PlanSpec({
    required this.summary,
    required this.slices,
    this.testStrategy = '',
  });

  final String summary;
  final List<PlanSlice> slices;
  final String testStrategy;

  factory PlanSpec.fromJson(Map<String, Object?> json) {
    final rawSlices = json['slices'];
    final slices = <PlanSlice>[];
    if (rawSlices is List) {
      for (final item in rawSlices) {
        if (item is Map) {
          slices.add(PlanSlice.fromJson(item.cast<String, Object?>()));
        }
      }
    }
    return PlanSpec(
      summary: (json['summary'] ?? '').toString(),
      slices: slices,
      testStrategy: (json['testStrategy'] ?? '').toString(),
    );
  }

  Map<String, Object?> toJson() => {
        'summary': summary,
        'slices': slices.map((s) => s.toJson()).toList(),
        'testStrategy': testStrategy,
      };
}

/// Result of running a single verify command.
class VerifyResult {
  const VerifyResult({
    required this.command,
    required this.exitCode,
    required this.output,
  });

  final String command;
  final int exitCode;
  final String output;

  bool get passed => exitCode == 0;

  factory VerifyResult.fromJson(Map<String, Object?> json) => VerifyResult(
        command: (json['command'] ?? '').toString(),
        exitCode: (json['exitCode'] as num?)?.toInt() ?? 1,
        output: (json['output'] ?? '').toString(),
      );

  Map<String, Object?> toJson() => {
        'command': command,
        'exitCode': exitCode,
        'output': output,
      };
}

/// A pull request opened by Foundry.
class PrRecord {
  const PrRecord({
    required this.number,
    required this.title,
    required this.url,
    required this.headBranch,
    required this.baseBranch,
  });

  final int number;
  final String title;
  final String url;
  final String headBranch;
  final String baseBranch;

  PrRecord copyWith({
    int? number,
    String? title,
    String? url,
    String? headBranch,
    String? baseBranch,
  }) =>
      PrRecord(
        number: number ?? this.number,
        title: title ?? this.title,
        url: url ?? this.url,
        headBranch: headBranch ?? this.headBranch,
        baseBranch: baseBranch ?? this.baseBranch,
      );

  factory PrRecord.fromJson(Map<String, Object?> json) => PrRecord(
        number: (json['number'] as num?)?.toInt() ?? 0,
        title: (json['title'] ?? '').toString(),
        url: (json['url'] ?? '').toString(),
        headBranch: (json['headBranch'] ?? '').toString(),
        baseBranch: (json['baseBranch'] ?? '').toString(),
      );

  Map<String, Object?> toJson() => {
        'number': number,
        'title': title,
        'url': url,
        'headBranch': headBranch,
        'baseBranch': baseBranch,
      };
}

/// Full snapshot of a single Foundry factory run.
class FactoryRun {
  FactoryRun({
    required this.runId,
    required this.repo,
    required this.issueNumber,
    required this.issueTitle,
    required this.branch,
    required this.baseBranch,
    required this.worktreePath,
    required this.startedAt,
    this.completedAt,
    this.outcome = RunOutcome.running,
    this.reason,
    this.currentNode,
    Map<GraphNode, NodeStatus>? nodeStatuses,
    this.issueBrief,
    this.plan,
    this.planLoops = 0,
    this.buildLoops = 0,
    this.asksCount = 0,
    this.notifiesCount = 0,
    this.pendingQuestion,
    List<PendingQuestion>? answeredQuestions,
    List<VerifyResult>? verifyResults,
    List<String>? guardHits,
    List<ReviewVerdict>? reviews,
    List<PrRecord>? prs,
    List<String>? logs,
    this.stackId,
    this.parentRunId,
    this.parentIssueNumber,
    this.queueOrder,
  })  : nodeStatuses = nodeStatuses ??
            {for (final n in GraphNode.values) n: NodeStatus.pending},
        answeredQuestions = answeredQuestions ?? [],
        verifyResults = verifyResults ?? [],
        guardHits = guardHits ?? [],
        reviews = reviews ?? [],
        prs = prs ?? [],
        logs = logs ?? [];

  final String runId;
  final String repo;
  final int issueNumber;
  final String issueTitle;
  final String branch;
  String baseBranch;
  final String worktreePath;
  final DateTime startedAt;
  DateTime? completedAt;
  RunOutcome outcome;
  String? reason;
  GraphNode? currentNode;
  final Map<GraphNode, NodeStatus> nodeStatuses;
  IssueBrief? issueBrief;
  PlanSpec? plan;
  int planLoops;
  int buildLoops;
  int asksCount;
  int notifiesCount;
  PendingQuestion? pendingQuestion;
  final List<PendingQuestion> answeredQuestions;
  List<VerifyResult> verifyResults;
  List<String> guardHits;
  final List<ReviewVerdict> reviews;
  final List<PrRecord> prs;
  final List<String> logs;
  String? stackId;
  String? parentRunId;
  int? parentIssueNumber;

  /// Persisted queue priority for [RunOutcome.queued] runs (1-based).
  ///
  /// `null` marks a legacy run saved before queue prioritization existed;
  /// legacy runs sort before any explicit [queueOrder] value (see
  /// [compareQueueOrder]). Only meaningful while the run is queued.
  int? queueOrder;

  void log(String message) {
    final ts = DateTime.now().toIso8601String().substring(11, 19);
    logs.add('[$ts] $message');
  }

  Map<String, Object?> toJson() => {
        'runId': runId,
        'repo': repo,
        'issueNumber': issueNumber,
        'issueTitle': issueTitle,
        'branch': branch,
        'baseBranch': baseBranch,
        'worktreePath': worktreePath,
        'startedAt': startedAt.toIso8601String(),
        'completedAt': completedAt?.toIso8601String(),
        'outcome': outcome.name,
        'reason': reason,
        'currentNode': currentNode?.name,
        'nodeStatuses': {
          for (final e in nodeStatuses.entries) e.key.name: e.value.name,
        },
        'issueBrief': issueBrief?.toJson(),
        'plan': plan?.toJson(),
        'planLoops': planLoops,
        'buildLoops': buildLoops,
        'asksCount': asksCount,
        'notifiesCount': notifiesCount,
        'pendingQuestion': pendingQuestion?.toJson(),
        'answeredQuestions':
            answeredQuestions.map((q) => q.toJson()).toList(),
        'verifyResults': verifyResults.map((v) => v.toJson()).toList(),
        'guardHits': guardHits,
        'reviews': reviews.map((r) => r.toJson()).toList(),
        'prs': prs.map((p) => p.toJson()).toList(),
        'logs': logs,
        'stackId': stackId,
        'parentRunId': parentRunId,
        'parentIssueNumber': parentIssueNumber,
        'queueOrder': queueOrder,
      };

  factory FactoryRun.fromJson(Map<String, Object?> json) {
    final statuses = <GraphNode, NodeStatus>{
      for (final n in GraphNode.values) n: NodeStatus.pending,
    };
    final rawStatuses = json['nodeStatuses'];
    if (rawStatuses is Map) {
      for (final entry in rawStatuses.entries) {
        final node = GraphNode.values.where((n) => n.name == entry.key).firstOrNull;
        final status =
            NodeStatus.values.where((s) => s.name == entry.value).firstOrNull;
        if (node != null && status != null) {
          statuses[node] = status;
        }
      }
    }
    final outcomeName = (json['outcome'] ?? 'running').toString();
    final outcome = RunOutcome.values.firstWhere(
      (o) => o.name == outcomeName,
      orElse: () => RunOutcome.running,
    );
    final currentNodeName = json['currentNode']?.toString();
    final currentNode = currentNodeName == null
        ? null
        : GraphNode.values.where((n) => n.name == currentNodeName).firstOrNull;

    return FactoryRun(
      runId: (json['runId'] ?? '').toString(),
      repo: (json['repo'] ?? '').toString(),
      issueNumber: (json['issueNumber'] as num?)?.toInt() ?? 0,
      issueTitle: (json['issueTitle'] ?? '').toString(),
      branch: (json['branch'] ?? '').toString(),
      baseBranch: (json['baseBranch'] ?? 'main').toString(),
      worktreePath: (json['worktreePath'] ?? '').toString(),
      startedAt: DateTime.tryParse((json['startedAt'] ?? '').toString()) ??
          DateTime.now(),
      completedAt: json['completedAt'] != null
          ? DateTime.tryParse(json['completedAt'].toString())
          : null,
      outcome: outcome,
      reason: json['reason']?.toString(),
      currentNode: currentNode,
      nodeStatuses: statuses,
      issueBrief: json['issueBrief'] is Map
          ? IssueBrief.fromJson(
              (json['issueBrief'] as Map).cast<String, Object?>())
          : null,
      plan: json['plan'] is Map
          ? PlanSpec.fromJson((json['plan'] as Map).cast<String, Object?>())
          : null,
      planLoops: (json['planLoops'] as num?)?.toInt() ?? 0,
      buildLoops: (json['buildLoops'] as num?)?.toInt() ?? 0,
      asksCount: (json['asksCount'] as num?)?.toInt() ?? 0,
      notifiesCount: (json['notifiesCount'] as num?)?.toInt() ?? 0,
      pendingQuestion: json['pendingQuestion'] is Map
          ? PendingQuestion.fromJson(
              (json['pendingQuestion'] as Map).cast<String, Object?>())
          : null,
      answeredQuestions:
          _listOf(json['answeredQuestions'], PendingQuestion.fromJson),
      verifyResults: _listOf(json['verifyResults'], VerifyResult.fromJson),
      guardHits: _strList(json['guardHits']),
      reviews: _listOf(json['reviews'], ReviewVerdict.fromJson),
      prs: _listOf(json['prs'], PrRecord.fromJson),
      logs: _strList(json['logs']),
      stackId: json['stackId']?.toString(),
      parentRunId: json['parentRunId']?.toString(),
      parentIssueNumber: (json['parentIssueNumber'] as num?)?.toInt(),
      queueOrder: _parseQueueOrder(json['queueOrder']),
    );
  }
}

/// Parses a persisted `queueOrder` defensively: only a numeric value yields
/// an order; absent, `null`, or any non-numeric value (String, bool, List,
/// Map) yields `null` (legacy) without throwing.
int? _parseQueueOrder(Object? raw) => raw is num ? raw.toInt() : null;

/// Shared queue ordering for queued runs.
///
/// Legacy runs (`queueOrder == null`) sort BEFORE any explicit value;
/// explicit values sort ascending. Ties (both legacy or equal explicit
/// values) fall back to [FactoryRun.startedAt] ascending, then
/// [FactoryRun.runId] ascending.
int compareQueueOrder(FactoryRun a, FactoryRun b) {
  final aOrder = a.queueOrder;
  final bOrder = b.queueOrder;
  if (aOrder == null && bOrder != null) return -1;
  if (aOrder != null && bOrder == null) return 1;
  if (aOrder != null && bOrder != null && aOrder != bOrder) {
    return aOrder.compareTo(bOrder);
  }
  final byTime = a.startedAt.compareTo(b.startedAt);
  if (byTime != 0) return byTime;
  return a.runId.compareTo(b.runId);
}

List<String> _strList(Object? raw) =>
    raw is List ? raw.map((e) => e.toString()).toList() : const [];

List<T> _listOf<T>(
  Object? raw,
  T Function(Map<String, Object?>) parser,
) {
  if (raw is! List) return [];
  return raw
      .whereType<Map<Object?, Object?>>()
      .map((m) => parser(m.cast<String, Object?>()))
      .toList();
}
