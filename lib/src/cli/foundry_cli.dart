import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../config/foundry_config.dart';
import '../engine/agent_graph.dart';
import '../engine/agent_role.dart';
import '../engine/notifier.dart';
import '../engine/run_scheduler.dart';
import '../engine/run_store.dart';
import '../engine/stack_dependencies.dart';
import '../models/issue.dart';
import '../github/github_client.dart';
import '../llm/llm_client.dart';
import '../llm/lm_studio_client.dart';
import '../llm/mock_llm_client.dart';
import '../models/events.dart';
import '../models/factory_state.dart';
import '../tools/workspace_tools.dart';
import '../tui/foundry_tui.dart';

/// CLI entry point supporting both subcommands and launching the TUI.
class FoundryCli {
  Future<int> run(List<String> rawArgs) async {
    final parser = ArgParser()
      ..addFlag('help', abbr: 'h', negatable: false, help: 'Show usage.')
      ..addFlag(
        'mock',
        negatable: false,
        help: 'Use mock GitHub & LM Studio adapters (safe dry-run).',
      )
      ..addOption('repo', abbr: 'r', help: 'GitHub repository (owner/repo).')
      ..addOption('path', abbr: 'C', help: 'Target git repository path.')
      ..addOption('config', help: 'Path to foundry.yaml.');

    parser.addCommand('issues');
    parser.addCommand('triage')
      ..addFlag('comment', negatable: false, help: 'Post triage comment to GitHub.')
      ..addFlag('label', negatable: false, help: 'Apply suggested labels on GitHub.');
    parser.addCommand('run');
    parser.addCommand('stack');
    parser.addCommand('reply');
    parser.addCommand('status');
    parser.addCommand('approve')
      ..addFlag(
        'reject',
        negatable: false,
        help: 'Request changes instead of approving.',
      )
      ..addFlag(
        'merge',
        negatable: false,
        help: 'Merge opened PR(s) via `gh pr merge` after approving.',
      )
      ..addFlag(
        'merge-stack',
        negatable: false,
        help: 'Merge the entire stack containing <run-id> bottom-up.',
      )
      ..addOption(
        'merge-method',
        defaultsTo: 'squash',
        allowed: ['squash', 'merge', 'rebase'],
        help: 'Merge strategy when --merge is set.',
      )
      ..addFlag(
        'delete-branch',
        negatable: false,
        help: 'Delete branch after merging/cleaning.',
      )
      ..addFlag(
        'cleanup',
        negatable: false,
        help: 'Remove the run worktree after approving/merging.',
      );
    parser.addCommand('clean').addFlag(
          'delete-branch',
          negatable: false,
          help: 'Also delete the local run branch.',
        );
    parser.addCommand('models');
    parser.addCommand('doctor')
      ..addOption('model', abbr: 'm', help: 'Model ID to probe (defaults to config default_model).')
      ..addFlag('skip-gh', negatable: false, help: 'Skip checking gh auth status.');
    parser.addCommand('init')
      ..addOption(
        'base-url',
        defaultsTo: 'http://localhost:1234/v1',
        help: 'LM Studio OpenAI-compatible base URL.',
      )
      ..addOption('model', abbr: 'm', help: 'Default model ID to write.')
      ..addFlag('force', negatable: false, help: 'Overwrite existing foundry.yaml.');
    parser.addCommand('tui');

    final ArgResults args;
    try {
      args = parser.parse(rawArgs);
    } on FormatException catch (e) {
      stderr.writeln('Error: ${e.message}');
      _printUsage(parser);
      return 64;
    }

    if (args.flag('help')) {
      _printUsage(parser);
      return 0;
    }

    final repoPath = args.option('path') ?? Directory.current.path;
    final config = FoundryConfig.load(
      repoPath,
      configPath: args.option('config'),
    );
    final mockMode =
        args.flag('mock') || config.provider == LlmProvider.mock;
    final repo = args.option('repo') ?? config.repo;

    final GitHubClient github = mockMode
        ? MockGitHubClient(repoName: repo ?? 'example/foundry-demo')
        : GhCliGitHubClient(workingDirectory: repoPath);
    final LlmClient llm = mockMode
        ? MockLlmClient()
        : LmStudioClient(config: config.lmStudio);

    final engine = AgentGraphEngine(
      config: config,
      llm: llm,
      github: github,
      repoPath: repoPath,
      dryRun: mockMode,
    );

    final command = args.command;
    try {
      if (command == null || command.name == 'tui') {
        await runFoundryTui(
          engine: engine,
          github: github,
          repo: repo,
          configPath: args.option('config'),
          mockMode: mockMode,
        );
        return 0;
      }

      return switch (command.name) {
        'issues' => await _cmdIssues(github, repo),
        'triage' => await _cmdTriage(engine, github, repo, command),
        'run' => await _cmdRun(engine, github, repo, command),
        'stack' => await _cmdStack(engine, github, repo, command),
        'reply' => await _cmdReply(engine, github, repo, repoPath, command),
        'status' => _cmdStatus(repoPath, command),
        'approve' => await _cmdApprove(engine, repoPath, command),
        'clean' => await _cmdClean(engine, repoPath, command),
        'models' => await _cmdModels(llm, config, mockMode: mockMode),
        'doctor' => await _cmdDoctor(llm, config, command, mockMode: mockMode),
        'init' => await _cmdInit(repoPath, repo, command, mockMode: mockMode),
        _ => () {
            _printUsage(parser);
            return 64;
          }(),
      };
    } catch (e) {
      stderr.writeln('foundry error: $e');
      return 1;
    } finally {
      llm.close();
    }
  }

  Future<int> _cmdIssues(GitHubClient github, String? repo) async {
    final issues = await github.listIssues(repo: repo);
    if (issues.isEmpty) {
      stdout.writeln('No open issues found.');
      return 0;
    }
    for (final issue in issues) {
      final labels = issue.labels.isEmpty ? '' : ' [${issue.labels.join(', ')}]';
      stdout.writeln('#${issue.number}\t${issue.title}$labels');
    }
    return 0;
  }

  Future<int> _cmdTriage(
    AgentGraphEngine engine,
    GitHubClient github,
    String? repo,
    ArgResults cmd,
  ) async {
    final number = _requireIssueNumber(cmd.rest);
    if (number == null) return 64;
    final issue = await github.getIssue(number, repo: repo);
    final result = await engine.triageIssue(
      issue,
      repo: repo,
      postComment: cmd.flag('comment'),
      applyLabels: cmd.flag('label'),
    );
    stdout
      ..writeln('Issue #${result.issueNumber}: ${issue.title}')
      ..writeln('Decision:   ${result.decision.name}')
      ..writeln('Complexity: ${result.complexity}')
      ..writeln('Labels:     ${result.suggestedLabels.join(', ')}')
      ..writeln()
      ..writeln(result.summary);
    if (result.questions.isNotEmpty) {
      stdout.writeln('\nQuestions:');
      for (final q in result.questions) {
        stdout.writeln('  - $q');
      }
    }
    return 0;
  }

  Future<int> _cmdRun(
    AgentGraphEngine engine,
    GitHubClient github,
    String? repo,
    ArgResults cmd,
  ) async {
    final number = _requireIssueNumber(cmd.rest);
    if (number == null) return 64;
    final issue = await github.getIssue(number, repo: repo);
    var run = await engine.run(
      issue,
      repo: repo,
      onEvent: (event) {
        if (event is LogEvent) {
          stdout.writeln(event.message);
        }
      },
    );

    final notifier = Notifier(config: engine.config.notifications);
    while (run.outcome == RunOutcome.awaitingInput &&
        run.pendingQuestion != null) {
      final q = run.pendingQuestion!;
      stdout
        ..writeln()
        ..writeln('? ${q.role} asks: ${q.message}');
      if (q.options.isNotEmpty) {
        for (var i = 0; i < q.options.length; i++) {
          stdout.writeln('  ${i + 1}) ${q.options[i]}');
        }
      }
      if (!stdin.hasTerminal) {
        await notifier.notify(
          title: 'Foundry #${run.issueNumber}: ${q.role} asks',
          body: q.message,
        );
        stdout.writeln(
          '\nReply and resume with: foundry reply ${run.runId} "<answer>"',
        );
        return 0;
      }
      stdout.write(
        q.options.isNotEmpty
            ? 'Reply (number or text): '
            : 'Reply: ',
      );
      final raw = stdin.readLineSync();
      if (raw == null || raw.trim().isEmpty) {
        stdout.writeln(
          '\nPaused. Reply later with: foundry reply ${run.runId} "<answer>"',
        );
        return 0;
      }
      final idx = int.tryParse(raw.trim());
      final answer = (idx != null && idx >= 1 && idx <= q.options.length)
          ? q.options[idx - 1]
          : raw.trim();
      engine.replyToRun(run, answer);
      run = await engine.run(
        issue,
        repo: repo,
        resumeFrom: run,
        onEvent: (event) {
          if (event is LogEvent) {
            stdout.writeln(event.message);
          }
        },
      );
    }

    stdout
      ..writeln()
      ..writeln('Run ID:  ${run.runId}')
      ..writeln('Outcome: ${run.outcome.name} (${run.reason ?? ''})');
    if (run.prs.isNotEmpty) {
      stdout.writeln('PRs:');
      for (final pr in run.prs) {
        stdout.writeln('  #${pr.number} ${pr.url} (${pr.headBranch} -> ${pr.baseBranch})');
      }
    }
    if (run.outcome == RunOutcome.awaitingApproval) {
      stdout.writeln('\nApprove with: foundry approve ${run.runId}');
    }
    return run.outcome == RunOutcome.awaitingApproval ? 0 : 2;
  }

  Future<int> _cmdStack(
    AgentGraphEngine engine,
    GitHubClient github,
    String? repo,
    ArgResults cmd,
  ) async {
    if (cmd.rest.length < 2) {
      stderr.writeln('Usage: foundry stack <issue#> <issue#> [...]');
      return 64;
    }
    final numbers = <int>[];
    for (final raw in cmd.rest) {
      final parsed = int.tryParse(raw.replaceFirst('#', ''));
      if (parsed == null || parsed <= 0) {
        stderr.writeln('Invalid issue number: $raw');
        return 64;
      }
      if (!numbers.contains(parsed)) numbers.add(parsed);
    }

    final issues = <GitHubIssue>[];
    for (final n in numbers) {
      issues.add(await github.getIssue(n, repo: repo));
    }
    // Validate linear `Blocked by:` rules up front.
    for (final issue in issues) {
      parseSingleBlockedBy(issue.body, issueNumber: issue.number);
    }

    final scheduler = RunScheduler(
      engine: engine,
      maxConcurrentRuns: () => 1,
    );
    final results = scheduler.enqueueStack(issues, repo: repo);
    final stackId = results.first.run.stackId ?? '(stack)';
    final order = issues.map((i) => '#${i.number}').join(' -> ');
    stdout.writeln('Stack $stackId: $order');
    for (final res in results) {
      stdout.writeln('  #${res.run.issueNumber}: ${res.run.runId} (${res.status.name})');
    }

    // Drive eligible runs in order.
    var active = results.where((r) => r.wasStarted).map((r) => r.run).toList();
    while (active.isNotEmpty) {
      final current = active.removeAt(0);
      final issue = issues.firstWhere((i) => i.number == current.issueNumber);
      final completed = await engine.run(
        issue,
        repo: repo,
        runId: current.runId,
        baseBranch: current.baseBranch,
        stackId: current.stackId,
        parentRunId: current.parentRunId,
        parentIssueNumber: current.parentIssueNumber,
        onEvent: (event) {
          if (event is LogEvent) stdout.writeln(event.message);
        },
      );
      if (engine.dryRun) {
        engine.runStore.save(completed);
      }
      scheduler.markFinished(current.runId);
      stdout.writeln('Completed ${completed.runId}: ${completed.outcome.name}');
      if (completed.outcome != RunOutcome.awaitingApproval &&
          completed.outcome != RunOutcome.approved) {
        stdout.writeln(
          'Stopping stack dispatch; downstream runs remain queued until ${completed.runId} is resumed.',
        );
        return completed.outcome == RunOutcome.awaitingInput ? 0 : 1;
      }
      final next = scheduler.nextToDispatch();
      active = next.map((l) => l.run).toList();
    }
    return 0;
  }

  Future<int> _cmdReply(
    AgentGraphEngine engine,
    GitHubClient github,
    String? repo,
    String repoPath,
    ArgResults cmd,
  ) async {
    if (cmd.rest.length < 2) {
      stderr.writeln('Usage: foundry reply <run-id> "<answer>"');
      return 64;
    }
    final runId = cmd.rest.first;
    final answer = cmd.rest.skip(1).join(' ').trim();
    if (answer.isEmpty) {
      stderr.writeln('Answer cannot be empty.');
      return 64;
    }
    final store = RunStore(repoPath);
    final run = store.load(runId);
    if (run == null) {
      stderr.writeln('Run not found: $runId');
      return 1;
    }
    engine.replyToRun(run, answer);
    stdout.writeln('Recorded reply for ${run.runId}. Resuming...');
    final issue = await github.getIssue(run.issueNumber, repo: repo ?? run.repo);
    final resumed = await engine.run(
      issue,
      repo: repo ?? run.repo,
      resumeFrom: run,
      onEvent: (event) {
        if (event is LogEvent) {
          stdout.writeln(event.message);
        }
      },
    );
    stdout
      ..writeln()
      ..writeln('Run ID:  ${resumed.runId}')
      ..writeln('Outcome: ${resumed.outcome.name} (${resumed.reason ?? ''})');
    if (resumed.outcome == RunOutcome.awaitingInput &&
        resumed.pendingQuestion != null) {
      final q = resumed.pendingQuestion!;
      stdout
        ..writeln()
        ..writeln('? ${q.role} asks: ${q.message}')
        ..writeln('Reply with: foundry reply ${resumed.runId} "<answer>"');
      return 0;
    }
    if (resumed.outcome == RunOutcome.awaitingApproval) {
      stdout.writeln('\nApprove with: foundry approve ${resumed.runId}');
    }
    return resumed.outcome == RunOutcome.awaitingApproval ? 0 : 2;
  }

  int _cmdStatus(String repoPath, ArgResults cmd) {
    final store = RunStore(repoPath);
    if (cmd.rest.isNotEmpty) {
      final run = store.load(cmd.rest.first);
      if (run == null) {
        stderr.writeln('Run not found: ${cmd.rest.first}');
        return 1;
      }
      stdout
        ..writeln('${run.runId}  #${run.issueNumber} ${run.issueTitle}')
        ..writeln('Outcome: ${run.outcome.name} (${run.reason ?? '-'})')
        ..writeln('Branch:  ${run.branch} -> ${run.baseBranch}');
      for (final pr in run.prs) {
        stdout.writeln('PR #${pr.number}: ${pr.url}');
      }
      return 0;
    }
    final runs = store.listAll();
    if (runs.isEmpty) {
      stdout.writeln('No recorded Foundry runs in $repoPath.');
      return 0;
    }
    for (final r in runs) {
      stdout.writeln(
        '${r.runId}\t#${r.issueNumber}\t${r.outcome.name}\t${r.issueTitle}',
      );
    }
    return 0;
  }

  Future<int> _cmdApprove(
    AgentGraphEngine engine,
    String repoPath,
    ArgResults cmd,
  ) async {
    if (cmd.rest.isEmpty) {
      stderr.writeln(
        'Usage: foundry approve <run-id> [--reject | --merge --cleanup --delete-branch]',
      );
      return 64;
    }
    final store = RunStore(repoPath);
    final run = store.load(cmd.rest.first);
    if (run == null) {
      stderr.writeln('Run not found: ${cmd.rest.first}');
      return 1;
    }
    if (cmd.flag('reject')) {
      engine.rejectRun(run, note: 'Changes requested via CLI.');
    } else if (cmd.flag('merge-stack')) {
      final merged = await engine.mergeStack(
        run,
        mergeMethod: cmd.option('merge-method') ?? 'squash',
        deleteBranch: cmd.flag('delete-branch'),
      );
      stdout.writeln(
        'Merged stack (${merged.length} run(s)): ${merged.map((r) => r.runId).join(', ')}',
      );
      return 0;
    } else {
      await engine.approveRun(
        run,
        merge: cmd.flag('merge'),
        mergeMethod: cmd.option('merge-method') ?? 'squash',
        deleteBranch: cmd.flag('delete-branch'),
        cleanupWorktree: cmd.flag('cleanup'),
      );
    }
    stdout.writeln('${run.runId}: ${run.outcome.name}');
    return 0;
  }

  Future<int> _cmdClean(
    AgentGraphEngine engine,
    String repoPath,
    ArgResults cmd,
  ) async {
    if (cmd.rest.isEmpty) {
      stderr.writeln('Usage: foundry clean <run-id> [--delete-branch]');
      return 64;
    }
    final store = RunStore(repoPath);
    final run = store.load(cmd.rest.first);
    if (run == null) {
      stderr.writeln('Run not found: ${cmd.rest.first}');
      return 1;
    }
    await engine.cleanRun(run, deleteBranch: cmd.flag('delete-branch'));
    stdout.writeln('Cleaned worktree for ${run.runId}.');
    return 0;
  }

  Future<int> _cmdInit(
    String repoPath,
    String? repo,
    ArgResults cmd, {
    required bool mockMode,
  }) async {
    final target = File(p.join(repoPath, 'foundry.yaml'));
    if (target.existsSync() && !cmd.flag('force')) {
      stderr.writeln('foundry.yaml already exists at ${target.path}. Pass --force to overwrite.');
      return 1;
    }

    final baseUrl = cmd.option('base-url') ?? 'http://localhost:1234/v1';
    var defaultModel = cmd.option('model');
    if (defaultModel == null && !mockMode) {
      final probe = LmStudioClient(
        config: LmStudioConfig(baseUrl: baseUrl, timeoutSeconds: 8),
      );
      try {
        final models = await probe.listModels();
        if (models.isNotEmpty) defaultModel = models.first;
      } catch (_) {
        // Fall back to placeholder if server is unreachable.
      } finally {
        probe.close();
      }
    }
    defaultModel ??= 'local-model';

    final yaml = FoundryConfig.defaultYaml(
      repo: repo,
      baseUrl: baseUrl,
      defaultModel: defaultModel,
    );

    target.parent.createSync(recursive: true);
    target.writeAsStringSync(yaml);
    stdout.writeln('Wrote ${target.path} (model: $defaultModel, url: $baseUrl).');
    return 0;
  }

  Future<int> _cmdModels(
    LlmClient llm,
    FoundryConfig config, {
    required bool mockMode,
  }) async {
    if (mockMode || llm.isMock) {
      stdout.writeln('mock-model\t(mock mode)');
      return 0;
    }

    final models = await llm.listModels();
    if (models.isEmpty) {
      stdout.writeln(
        'No models reported by ${config.lmStudio.baseUrl}/models.',
      );
      return 0;
    }

    for (final id in models) {
      final roles = AgentRole.values
          .where((r) => config.lmStudio.modelForRole(r.key) == id)
          .map((r) => r.key)
          .toList();
      final suffix = roles.isEmpty ? '' : '\t[${roles.join(', ')}]';
      stdout.writeln('$id$suffix');
    }
    return 0;
  }

  Future<int> _cmdDoctor(
    LlmClient llm,
    FoundryConfig config,
    ArgResults cmd, {
    required bool mockMode,
  }) async {
    var allOk = true;
    final skipGh = cmd.flag('skip-gh');

    if (!skipGh && !mockMode) {
      final gh = await Process.run('gh', ['auth', 'status']);
      if (gh.exitCode == 0) {
        stdout.writeln('✓ gh auth: authenticated');
      } else {
        allOk = false;
        stdout.writeln('✗ gh auth: not authenticated (run `gh auth login`)');
      }
    }

    if (mockMode || llm.isMock) {
      stdout.writeln('✓ LLM: mock mode active');
      return allOk ? 0 : 1;
    }

    final verifyIssue = config.validateVerify();
    if (verifyIssue != null) {
      allOk = false;
      stdout.writeln('✗ verify: $verifyIssue');
      stdout.writeln(
        '  Update `verify:` in foundry.yaml with real test/lint commands.',
      );
    } else {
      stdout.writeln('✓ verify: ${config.verify.length} command(s) configured');
    }

    stdout.writeln('Checking LM Studio at ${config.lmStudio.baseUrl} ...');
    List<String> models;
    try {
      models = await llm.listModels();
      stdout.writeln('✓ /models: ${models.length} model(s) loaded');
      for (final m in models) {
        stdout.writeln('    - $m');
      }
    } catch (e) {
      stdout.writeln('✗ /models: failed ($e)');
      stdout.writeln('  Start LM Studio server (e.g. `lms server start`) and load a model.');
      return 1;
    }

    final probeModel = cmd.option('model') ??
        (models.contains(config.lmStudio.defaultModel)
            ? config.lmStudio.defaultModel
            : (models.isNotEmpty ? models.first : config.lmStudio.defaultModel));
    final probeClient = LmStudioClient(
      config: LmStudioConfig(
        baseUrl: config.lmStudio.baseUrl,
        apiKey: config.lmStudio.apiKey,
        defaultModel: probeModel,
        temperature: 0,
        timeoutSeconds: config.lmStudio.timeoutSeconds,
      ),
    );

    try {
      stdout.writeln('Probing model: $probeModel');

      // 1. JSON mode check
      try {
        final jsonRes = await probeClient.complete(
          role: AgentRole.planReviewer,
          jsonMode: true,
          messages: [
            LlmMessage.system(
              'Respond with JSON ONLY: {"approved": true, "summary": "ok", "findings": []}',
            ),
            LlmMessage.user('Return the approved JSON object.'),
          ],
        );
        final parsed = LlmClient.parseJsonObject(jsonRes.content);
        if (parsed.containsKey('approved')) {
          stdout.writeln('✓ JSON output check: passed');
        } else {
          allOk = false;
          stdout.writeln('✗ JSON output check: missing "approved" key (${jsonRes.content})');
        }
      } catch (e) {
        allOk = false;
        stdout.writeln('✗ JSON output check: failed ($e)');
      }

      // 2. Tool-calling check
      try {
        final toolRes = await probeClient.complete(
          role: AgentRole.builder,
          tools: const [
            // Use the real builder tool schema for list_files
            ...WorkspaceTools.builderTools,
          ],
          messages: [
            LlmMessage.system(
              'Call the list_files tool with {"dir": "."} to inspect the workspace. Do not answer in prose.',
            ),
            LlmMessage.user('List the files in the repository root.'),
          ],
        );
        if (toolRes.toolCalls.isNotEmpty) {
          final first = toolRes.toolCalls.first;
          stdout.writeln(
            '✓ Tool-calling check: passed (called `${first.name}` with ${first.arguments})',
          );
        } else {
          allOk = false;
          stdout.writeln(
            '✗ Tool-calling check: model returned text instead of a tool call',
          );
        }
      } catch (e) {
        allOk = false;
        stdout.writeln('✗ Tool-calling check: failed ($e)');
      }
    } finally {
      probeClient.close();
    }

    return allOk ? 0 : 1;
  }

  int? _requireIssueNumber(List<String> rest) {
    if (rest.isEmpty) {
      stderr.writeln('Expected an issue number.');
      return null;
    }
    final parsed = int.tryParse(rest.first.replaceFirst('#', ''));
    if (parsed == null) {
      stderr.writeln('Invalid issue number: ${rest.first}');
      return null;
    }
    return parsed;
  }

  void _printUsage(ArgParser parser) {
    stdout.writeln('''
Foundry — mini software factory CLI & TUI (LM Studio + GitHub)

Usage: foundry [options] <command> [args]

Commands:
  tui                       Launch the full-screen TUI dashboard (default)
  issues                    List open GitHub issues
  triage <issue#>           Triage an issue (--comment, --label)
  run <issue#>              Run the full agent graph for an issue
  stack <issue#> <issue#>   Run an ordered linear stack of issues (main <- #1 <- #2)
  reply <run-id> "<answer>" Answer a paused run's question and resume it
  status [run-id]           Show recorded runs or details for one run
  approve <run-id>          Approve (--merge, --merge-stack, --cleanup) or --reject a run
  clean <run-id>            Remove a run's worktree (--delete-branch)
  models                    List models available from LM Studio
  doctor                    Check gh auth, LM Studio, JSON mode & tool calling
  init                      Scaffold foundry.yaml in the target repo

Global options:
${parser.usage}''');
  }
}
