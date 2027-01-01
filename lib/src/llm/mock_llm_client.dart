import 'dart:convert';

import '../engine/agent_role.dart';
import 'llm_client.dart';

/// Deterministic mock LLM backend for tests and `--mock` dry-runs.
class MockLlmClient extends LlmClient {
  MockLlmClient({
    this.planRejectCount = 0,
    this.codeRejectCount = 0,
    this.prApprove = true,
  });

  @override
  bool get isMock => true;

  @override
  Future<List<String>> listModels() async => const ['mock-model'];

  final int planRejectCount;
  final int codeRejectCount;
  final bool prApprove;

  int _planReviews = 0;
  int _codeReviews = 0;

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 40));

    return switch (role) {
      AgentRole.summarizer => LlmResponse(
          model: 'mock',
          content: _mockSummary(messages),
        ),
      AgentRole.triage => LlmResponse(
          model: 'mock',
          content: jsonEncode({
            'decision': 'accept',
            'summary':
                'Clear, actionable issue suitable for the Foundry pipeline.',
            'suggestedLabels': ['ready-for-foundry'],
            'questions': <String>[],
            'complexity': 'small',
          }),
        ),
      AgentRole.issueReviewer => LlmResponse(
          model: 'mock',
          content: jsonEncode({
            'summary': 'Implement the requested change with tests.',
            'inScope': ['Core logic update', 'Unit test coverage'],
            'outOfScope': ['Unrelated refactors'],
            'acceptanceCriteria': [
              'AC-1: Requested behavior works as described',
              'AC-2: Automated verification passes',
            ],
            'risks': ['Edge cases in existing callers'],
          }),
        ),
      AgentRole.planner => LlmResponse(
          model: 'mock',
          content: jsonEncode({
            'summary': 'Implement in two minimal, reviewable slices.',
            'slices': [
              {
                'id': 'slice-1',
                'title': 'Core implementation',
                'description': 'Add the minimal required logic change.',
                'files': ['lib/feature.dart'],
              },
              {
                'id': 'slice-2',
                'title': 'Tests and verification',
                'description': 'Add targeted tests covering AC-1 and AC-2.',
                'files': ['test/feature_test.dart'],
              },
            ],
            'testStrategy': 'Run configured verify commands in worktree.',
          }),
        ),
      AgentRole.planReviewer => () {
          _planReviews++;
          final approved = _planReviews > planRejectCount;
          return LlmResponse(
            model: 'mock',
            content: jsonEncode({
              'approved': approved,
              'summary': approved
                  ? 'Plan is minimal, scoped, and testable.'
                  : 'Plan needs clearer test coverage before build.',
              'findings': approved
                  ? <String>[]
                  : ['Specify unit test cases for edge inputs.'],
            }),
          );
        }(),
      AgentRole.builder => const LlmResponse(
          model: 'mock',
          content: 'Mock builder completed the planned changes cleanly.',
        ),
      AgentRole.codeReviewer => () {
          _codeReviews++;
          final approved = _codeReviews > codeRejectCount;
          return LlmResponse(
            model: 'mock',
            content: jsonEncode({
              'approved': approved,
              'summary': approved
                  ? 'Diff satisfies acceptance criteria and stays in scope.'
                  : 'Missing edge-case guard in implementation.',
              'findings': approved
                  ? <String>[]
                  : ['Handle empty input before processing.'],
            }),
          );
        }(),
      AgentRole.prReviewer => LlmResponse(
          model: 'mock',
          content: jsonEncode({
            'approved': prApprove,
            'summary': prApprove
                ? 'PR(s) look clean and are ready for human approval.'
                : 'PR review found a blocking concern.',
            'findings': prApprove ? <String>[] : ['Double-check migration note.'],
          }),
        ),
    };
  }

  static String _mockSummary(List<LlmMessage> messages) {
    final userText = messages.lastOrNull?.content ?? '';
    final titleMatch = RegExp(r'^#\d+:\s*(.+)$', multiLine: true).firstMatch(userText);
    final title = titleMatch?.group(1)?.trim();
    if (title != null && title.isNotEmpty) {
      return 'Summary: $title';
    }
    return 'Concise summary of the selected issue.';
  }
}
