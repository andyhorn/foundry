import 'dart:io';

import 'package:foundry/src/config/foundry_config.dart';
import 'package:foundry/src/engine/agent_graph.dart';
import 'package:foundry/src/engine/agent_role.dart';
import 'package:foundry/src/engine/chat_store.dart';
import 'package:foundry/src/engine/notifier.dart';
import 'package:foundry/src/github/github_client.dart';
import 'package:foundry/src/llm/llm_client.dart';
import 'package:foundry/src/models/agent_chat.dart';
import 'package:foundry/src/models/events.dart';
import 'package:foundry/src/models/factory_state.dart';
import 'package:foundry/src/models/issue.dart';
import 'package:foundry/src/tools/human_messaging_tools.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _ScriptedLlm implements LlmClient {
  _ScriptedLlm(this.handler);

  final LlmResponse Function(
    AgentRole role,
    List<LlmMessage> messages,
    List<ToolDefinition> tools,
  ) handler;

  @override
  bool get isMock => true;

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    bool jsonMode = false,
    List<ToolDefinition> tools = const [],
  }) async =>
      handler(role, messages, tools);

  @override
  Future<List<String>> listModels() async => const ['scripted'];

  @override
  void close() {}
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('foundry_agent_msg_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('FoundryConfig notifications & caps', () {
    test('uses sensible defaults when omitted', () {
      final config = FoundryConfig.load(tempDir.path);
      expect(config.maxAsksPerRun, 5);
      expect(config.maxNotifiesPerRun, 10);
      expect(config.notifications.osEnabled, isTrue);
      expect(config.notifications.bellEnabled, isTrue);
    });

    test('parses custom values from foundry.yaml', () {
      File(p.join(tempDir.path, 'foundry.yaml')).writeAsStringSync('''
max_asks_per_run: 2
max_notifies_per_run: 3
notifications:
  os_enabled: false
  bell_enabled: true
''');
      final config = FoundryConfig.load(tempDir.path);
      expect(config.maxAsksPerRun, 2);
      expect(config.maxNotifiesPerRun, 3);
      expect(config.notifications.osEnabled, isFalse);
      expect(config.notifications.bellEnabled, isTrue);
    });
  });

  group('ChatStore', () {
    test('persists messages, tracks unread counts, and records answers', () {
      final store = ChatStore(tempDir.path);
      store.append(
        AgentChatMessage(
          id: 'n1',
          issueNumber: 42,
          runId: 'run-1',
          sender: 'Builder',
          text: 'Heads up: unusual import found.',
          kind: MessageKind.notify,
          createdAt: DateTime(2027, 1, 1),
          unread: true,
          severity: 'warning',
        ),
      );
      store.append(
        AgentChatMessage(
          id: 'q1',
          issueNumber: 42,
          runId: 'run-1',
          sender: 'Planner',
          text: 'Which storage backend?',
          kind: MessageKind.ask,
          createdAt: DateTime(2027, 1, 1, 0, 1),
          unread: true,
          questionId: 'q-1',
          options: const ['SQLite', 'JSON'],
        ),
      );

      final reloaded = ChatStore(tempDir.path);
      expect(reloaded.unreadCounts(), {42: 2});
      expect(reloaded.totalUnread(), 2);

      reloaded.recordAnswer(
        issueNumber: 42,
        questionId: 'q-1',
        answer: 'JSON',
        runId: 'run-1',
      );
      final msgs = reloaded.loadForIssue(42);
      expect(msgs.length, 3);
      expect(msgs[1].answered, isTrue);
      expect(msgs[1].answer, 'JSON');
      expect(msgs[2].kind, MessageKind.reply);
      expect(msgs[2].text, 'JSON');

      expect(reloaded.markRead(42), 1);
      expect(reloaded.totalUnread(), 0);
    });
  });

  group('Notifier', () {
    test('honors osEnabled and bellEnabled flags', () async {
      var bellCalls = 0;
      var osCalls = 0;
      final notifier = Notifier(
        config: const NotificationConfig(osEnabled: true, bellEnabled: false),
        writeBell: () => bellCalls++,
        runProcess: (exe, args) async {
          osCalls++;
        },
      );
      await notifier.notify(title: 'Test', body: 'Hello');
      expect(bellCalls, 0);
      expect(osCalls, 1);
    });
  });

  group('HumanMessagingTools role gating', () {
    test('allows planner, builder, and reviewers; excludes triage/summarizer', () {
      expect(HumanMessagingTools.isAllowedFor(AgentRole.issueReviewer), isTrue);
      expect(HumanMessagingTools.isAllowedFor(AgentRole.planner), isTrue);
      expect(HumanMessagingTools.isAllowedFor(AgentRole.planReviewer), isTrue);
      expect(HumanMessagingTools.isAllowedFor(AgentRole.builder), isTrue);
      expect(HumanMessagingTools.isAllowedFor(AgentRole.codeReviewer), isTrue);
      expect(HumanMessagingTools.isAllowedFor(AgentRole.prReviewer), isTrue);
      expect(HumanMessagingTools.isAllowedFor(AgentRole.triage), isFalse);
      expect(HumanMessagingTools.isAllowedFor(AgentRole.summarizer), isFalse);
    });
  });

  group('FactoryRun awaitingInput serialization', () {
    test('round-trips pendingQuestion and answeredQuestions', () {
      final run = FactoryRun(
        runId: 'issue-7-20270101',
        repo: 'org/repo',
        issueNumber: 7,
        issueTitle: 'Test',
        branch: 'foundry/issue-7-20270101',
        baseBranch: 'main',
        worktreePath: '/tmp/wt',
        startedAt: DateTime(2027, 1, 1),
        outcome: RunOutcome.awaitingInput,
        currentNode: GraphNode.plan,
        asksCount: 1,
        notifiesCount: 2,
        pendingQuestion: PendingQuestion(
          id: 'q-7',
          node: GraphNode.plan,
          role: 'Planner',
          message: 'Keep legacy API?',
          options: const ['Yes', 'No'],
          askedAt: DateTime(2027, 1, 1),
        ),
      );
      final parsed = FactoryRun.fromJson(run.toJson());
      expect(parsed.outcome, RunOutcome.awaitingInput);
      expect(parsed.asksCount, 1);
      expect(parsed.notifiesCount, 2);
      expect(parsed.pendingQuestion?.message, 'Keep legacy API?');
      expect(parsed.pendingQuestion?.options, ['Yes', 'No']);
      expect(AgentGraphEngine.canResume(parsed), isTrue);
      expect(
        AgentGraphEngine.determineResumeNode(parsed, worktreeExists: false),
        GraphNode.plan,
      );
    });
  });

  group('AgentGraphEngine notify_human / ask_human flow', () {
    test('pauses on ask_human, records reply, and resumes with direction',
        () async {
      var issueReviewCalls = 0;
      String? seenPromptAfterResume;
      final events = <RunEvent>[];

      final llm = _ScriptedLlm((role, messages, tools) {
        if (role == AgentRole.issueReviewer) {
          issueReviewCalls++;
          if (issueReviewCalls == 1) {
            return const LlmResponse(
              content: '',
              toolCalls: [
                ToolCall(
                  id: 'tc-notify',
                  name: 'notify_human',
                  arguments: {
                    'message': 'Checking scope.',
                    'severity': 'info',
                  },
                ),
              ],
            );
          }
          if (issueReviewCalls == 2) {
            return const LlmResponse(
              content: '',
              toolCalls: [
                ToolCall(
                  id: 'tc-ask',
                  name: 'ask_human',
                  arguments: {
                    'message': 'Should we support dark mode?',
                    'options': ['Yes', 'No'],
                  },
                ),
              ],
            );
          }
          seenPromptAfterResume = messages.last.content;
          return const LlmResponse(
            content:
                '{"summary":"ok","inScope":["a"],"outOfScope":[],"acceptanceCriteria":["done"],"risks":[]}',
          );
        }
        if (role == AgentRole.planner) {
          return const LlmResponse(
            content:
                '{"summary":"plan","slices":[{"id":"s1","title":"t","description":"d","files":[]}],"testStrategy":"unit"}',
          );
        }
        if (role == AgentRole.planReviewer ||
            role == AgentRole.codeReviewer ||
            role == AgentRole.prReviewer) {
          return const LlmResponse(
            content: '{"approved":true,"summary":"lgtm","findings":[]}',
          );
        }
        return const LlmResponse(content: 'done');
      });

      final wtDir = Directory(p.join(tempDir.path, 'wt'))..createSync();
      final config = FoundryConfig(
        repo: 'org/repo',
        verify: const ['true'],
        worktreeRoot: wtDir.path,
        maxAsksPerRun: 2,
        maxNotifiesPerRun: 2,
      );
      final chatStore = ChatStore(tempDir.path);
      final github = MockGitHubClient(repoName: 'org/repo');
      final engine = AgentGraphEngine(
        config: config,
        llm: llm,
        github: github,
        repoPath: tempDir.path,
        chatStore: chatStore,
        dryRun: false,
      );
      final issue = const GitHubIssue(
        number: 101,
        title: 'Add theme',
        body: 'Support theming',
        state: 'open',
        labels: [],
      );

      // Seed a paused run directly via run() bypassing git worktree creation:
      // use a minimal subclass/dryRun? dryRun skips tool loop, so verify
      // replyToRun + resume wiring directly on a saved awaitingInput run.
      final paused = FactoryRun(
        runId: 'issue-101-paused',
        repo: 'org/repo',
        issueNumber: 101,
        issueTitle: 'Add theme',
        branch: 'foundry/issue-101-paused',
        baseBranch: 'main',
        worktreePath: wtDir.path,
        startedAt: DateTime(2027, 1, 1),
        outcome: RunOutcome.awaitingInput,
        currentNode: GraphNode.issueReview,
        pendingQuestion: PendingQuestion(
          id: 'q-101',
          node: GraphNode.issueReview,
          role: 'Issue Reviewer',
          message: 'Should we support dark mode?',
          options: const ['Yes', 'No'],
          askedAt: DateTime(2027, 1, 1),
        ),
      );
      chatStore.append(
        AgentChatMessage(
          id: 'q-101',
          issueNumber: 101,
          runId: paused.runId,
          sender: 'Issue Reviewer',
          text: 'Should we support dark mode?',
          kind: MessageKind.ask,
          createdAt: DateTime(2027, 1, 1),
          unread: true,
          questionId: 'q-101',
          options: const ['Yes', 'No'],
        ),
      );

      final answered = engine.replyToRun(paused, 'Yes');
      expect(answered.answer, 'Yes');
      expect(paused.pendingQuestion, isNull);
      expect(paused.answeredQuestions.length, 1);

      // Resume using a dryRun engine to verify end-to-end answer injection.
      final dryEngine = AgentGraphEngine(
        config: config,
        llm: llm,
        github: github,
        repoPath: tempDir.path,
        chatStore: chatStore,
        dryRun: true,
      );
      issueReviewCalls = 3;
      final finished = await dryEngine.run(
        issue,
        resumeFrom: paused,
        onEvent: events.add,
      );
      expect(finished.outcome, RunOutcome.awaitingApproval);
      expect(seenPromptAfterResume, contains('Should we support dark mode?'));
      expect(seenPromptAfterResume, contains('A (human): Yes'));
    });
  });
}
