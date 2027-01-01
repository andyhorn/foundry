import 'dart:convert';
import 'dart:io';

import '../models/factory_state.dart';
import '../models/issue.dart';

/// Result of creating (or reusing) a GitHub repository via `gh repo create`.
class CreatedRepo {
  const CreatedRepo({
    required this.nameWithOwner,
    required this.url,
    required this.remote,
    this.alreadyExisted = false,
  });

  final String nameWithOwner;
  final String url;
  final String remote;
  final bool alreadyExisted;
}

/// Interface for GitHub issue & PR operations.
abstract class GitHubClient {
  Future<String> currentRepo();

  Future<CreatedRepo> createRepo({
    required String name,
    String? owner,
    bool isPrivate = false,
    String? description,
    String remote = 'origin',
  });

  Future<List<GitHubIssue>> listIssues({
    String? repo,
    String state = 'open',
    int limit = 30,
  });

  Future<GitHubIssue> getIssue(int number, {String? repo});

  Future<void> commentOnIssue(int number, String body, {String? repo});

  Future<void> addLabelsToIssue(
    int number,
    List<String> labels, {
    String? repo,
  });

  Future<GitHubIssue> createIssue({
    required String title,
    required String body,
    List<String> labels = const [],
    String? repo,
  });

  Future<void> updateIssue(
    int number, {
    String? title,
    String? body,
    List<String> addLabels = const [],
    String? repo,
  });

  Future<void> closeIssue(
    int number, {
    String? comment,
    String? reason,
    String? repo,
  });

  Future<void> deleteIssue(int number, {String? repo});

  Future<PrRecord> createPullRequest({
    required String title,
    required String body,
    required String headBranch,
    required String baseBranch,
    String? repo,
    bool draft = false,
  });

  Future<void> commentOnPullRequest(
    int number,
    String body, {
    String? repo,
  });

  Future<void> updatePullRequestBase(
    int number, {
    required String baseBranch,
    String? repo,
  });

  Future<void> mergePullRequest(
    int number, {
    String? repo,
    String method = 'squash',
    bool deleteBranch = false,
  });
}

/// GitHub client backed by the local `gh` CLI.
class GhCliGitHubClient implements GitHubClient {
  const GhCliGitHubClient({this.workingDirectory});

  final String? workingDirectory;

  /// Builds the `gh repo create` CLI argument list.
  static List<String> buildCreateRepoArgs({
    required String name,
    String? owner,
    bool isPrivate = false,
    String? description,
    String remote = 'origin',
  }) {
    final slug = (owner != null && owner.trim().isNotEmpty)
        ? '${owner.trim()}/$name'
        : name;
    return [
      'repo',
      'create',
      slug,
      isPrivate ? '--private' : '--public',
      '--source=.',
      '--remote=$remote',
      if (description != null && description.trim().isNotEmpty) ...[
        '--description',
        description.trim(),
      ],
    ];
  }

  @override
  Future<CreatedRepo> createRepo({
    required String name,
    String? owner,
    bool isPrivate = false,
    String? description,
    String remote = 'origin',
  }) async {
    final args = buildCreateRepoArgs(
      name: name,
      owner: owner,
      isPrivate: isPrivate,
      description: description,
      remote: remote,
    );
    final res = await _gh(args);
    final rawOut = res.stdout.toString().trim();
    final urlMatch = RegExp(r'https?://\S+').firstMatch(rawOut);
    final url = urlMatch?.group(0) ?? rawOut;
    String nameWithOwner = (owner != null && owner.trim().isNotEmpty)
        ? '${owner.trim()}/$name'
        : name;
    final slugMatch = RegExp(r'github\.com[:/]([^/\s]+/[^/\s]+?)(?:\.git)?$').firstMatch(url);
    if (slugMatch != null) {
      nameWithOwner = slugMatch.group(1)!;
    } else {
      try {
        final viewed = await currentRepo();
        if (viewed.isNotEmpty) nameWithOwner = viewed;
      } catch (_) {
        // Keep fallback slug if `gh repo view` is unavailable.
      }
    }
    return CreatedRepo(
      nameWithOwner: nameWithOwner,
      url: url,
      remote: remote,
    );
  }

  @override
  Future<String> currentRepo() async {
    final res = await _gh([
      'repo',
      'view',
      '--json',
      'nameWithOwner',
      '-q',
      '.nameWithOwner',
    ]);
    return res.stdout.toString().trim();
  }

  @override
  Future<List<GitHubIssue>> listIssues({
    String? repo,
    String state = 'open',
    int limit = 30,
  }) async {
    final args = [
      'issue',
      'list',
      '--state',
      state,
      '--limit',
      limit.toString(),
      '--json',
      'number,title,body,state,labels,author,url,updatedAt',
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ];
    final res = await _gh(args);
    final decoded = jsonDecode(res.stdout.toString());
    if (decoded is! List) return const [];
    return decoded
        .whereType<Map<Object?, Object?>>()
        .map((m) => GitHubIssue.fromJson(m.cast<String, Object?>()))
        .toList();
  }

  @override
  Future<GitHubIssue> getIssue(int number, {String? repo}) async {
    final args = [
      'issue',
      'view',
      number.toString(),
      '--json',
      'number,title,body,state,labels,author,url,updatedAt',
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ];
    final res = await _gh(args);
    final decoded = jsonDecode(res.stdout.toString());
    if (decoded is! Map) {
      throw GitHubException('Unexpected output for issue #$number');
    }
    return GitHubIssue.fromJson(decoded.cast<String, Object?>());
  }

  @override
  Future<void> commentOnIssue(int number, String body, {String? repo}) async {
    await _gh([
      'issue',
      'comment',
      number.toString(),
      '--body',
      body,
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ]);
  }

  @override
  Future<void> addLabelsToIssue(
    int number,
    List<String> labels, {
    String? repo,
  }) async {
    if (labels.isEmpty) return;
    await _gh([
      'issue',
      'edit',
      number.toString(),
      '--add-label',
      labels.join(','),
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ]);
  }

  @override
  Future<GitHubIssue> createIssue({
    required String title,
    required String body,
    List<String> labels = const [],
    String? repo,
  }) async {
    final res = await _gh([
      'issue',
      'create',
      '--title',
      title,
      '--body',
      body,
      if (labels.isNotEmpty) ...['--label', labels.join(',')],
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ]);
    final url = res.stdout.toString().trim();
    final match = RegExp(r'/issues/(\d+)').firstMatch(url);
    final number = match != null ? int.tryParse(match.group(1)!) ?? 0 : 0;
    return GitHubIssue(
      number: number,
      title: title,
      body: body,
      state: 'OPEN',
      labels: labels,
      url: url,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> updateIssue(
    int number, {
    String? title,
    String? body,
    List<String> addLabels = const [],
    String? repo,
  }) async {
    final args = [
      'issue',
      'edit',
      number.toString(),
      if (title != null && title.isNotEmpty) ...['--title', title],
      if (body != null && body.isNotEmpty) ...['--body', body],
      if (addLabels.isNotEmpty) ...['--add-label', addLabels.join(',')],
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ];
    if (args.length <= 3) return;
    await _gh(args);
  }

  @override
  Future<void> closeIssue(
    int number, {
    String? comment,
    String? reason,
    String? repo,
  }) async {
    await _gh([
      'issue',
      'close',
      number.toString(),
      if (comment != null && comment.isNotEmpty) ...['--comment', comment],
      if (reason != null && reason.isNotEmpty) ...['--reason', reason],
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ]);
  }

  @override
  Future<void> deleteIssue(int number, {String? repo}) async {
    await _gh([
      'issue',
      'delete',
      number.toString(),
      '--yes',
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ]);
  }

  @override
  Future<PrRecord> createPullRequest({
    required String title,
    required String body,
    required String headBranch,
    required String baseBranch,
    String? repo,
    bool draft = false,
  }) async {
    final args = [
      'pr',
      'create',
      '--title',
      title,
      '--body',
      body,
      '--head',
      headBranch,
      '--base',
      baseBranch,
      if (draft) '--draft',
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ];
    final res = await _gh(args);
    final url = res.stdout.toString().trim();
    final numMatch = RegExp(r'/pull/(\d+)').firstMatch(url);
    final number =
        numMatch != null ? int.tryParse(numMatch.group(1)!) ?? 0 : 0;
    return PrRecord(
      number: number,
      title: title,
      url: url,
      headBranch: headBranch,
      baseBranch: baseBranch,
    );
  }

  @override
  Future<void> commentOnPullRequest(
    int number,
    String body, {
    String? repo,
  }) async {
    await _gh([
      'pr',
      'comment',
      number.toString(),
      '--body',
      body,
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ]);
  }

  /// Builds the `gh pr edit --base` CLI argument list.
  static List<String> buildUpdatePrBaseArgs(
    int number, {
    required String baseBranch,
    String? repo,
  }) =>
      [
        'pr',
        'edit',
        number.toString(),
        '--base',
        baseBranch,
        if (repo != null && repo.isNotEmpty) ...['--repo', repo],
      ];

  @override
  Future<void> updatePullRequestBase(
    int number, {
    required String baseBranch,
    String? repo,
  }) async {
    await _gh(buildUpdatePrBaseArgs(number, baseBranch: baseBranch, repo: repo));
  }

  @override
  Future<void> mergePullRequest(
    int number, {
    String? repo,
    String method = 'squash',
    bool deleteBranch = false,
  }) async {
    final flag = switch (method.toLowerCase()) {
      'merge' => '--merge',
      'rebase' => '--rebase',
      _ => '--squash',
    };
    await _gh([
      'pr',
      'merge',
      number.toString(),
      flag,
      if (deleteBranch) '--delete-branch',
      if (repo != null && repo.isNotEmpty) ...['--repo', repo],
    ]);
  }

  Future<ProcessResult> _gh(List<String> args) async {
    final res = await Process.run(
      'gh',
      args,
      workingDirectory: workingDirectory,
    );
    if (res.exitCode != 0) {
      throw GitHubException('gh ${args.take(2).join(' ')} failed: ${res.stderr}');
    }
    return res;
  }
}

/// In-memory mock GitHub client for tests and `--mock` mode.
class MockGitHubClient implements GitHubClient {
  MockGitHubClient({
    this.repoName = 'example/foundry-demo',
    List<GitHubIssue>? issues,
  }) : _issues = issues ??
            [
              GitHubIssue(
                number: 101,
                title: 'Add retry backoff to API client',
                body:
                    'Transient 5xx errors should retry with exponential backoff up to 3 times.',
                state: 'OPEN',
                labels: ['enhancement'],
                author: 'andrew',
                url: 'https://github.com/example/foundry-demo/issues/101',
                updatedAt: DateTime.now(),
              ),
              GitHubIssue(
                number: 102,
                title: 'Fix empty config crash on startup',
                body:
                    'When foundry.yaml is empty, load() throws a FormatException instead of using defaults.',
                state: 'OPEN',
                labels: ['bug'],
                author: 'andrew',
                url: 'https://github.com/example/foundry-demo/issues/102',
                updatedAt: DateTime.now(),
              ),
              GitHubIssue(
                number: 103,
                title: 'Document stacked PR workflow',
                body:
                    'Add a concise section to README explaining pr_mode: stacked and base branches.',
                state: 'OPEN',
                labels: ['docs'],
                author: 'andrew',
                url: 'https://github.com/example/foundry-demo/issues/103',
                updatedAt: DateTime.now(),
              ),
            ];

  final String repoName;
  final List<GitHubIssue> _issues;
  int _nextPrNumber = 200;

  final List<(int, String)> comments = [];
  final List<(int, List<String>)> labelsAdded = [];
  final List<PrRecord> openedPrs = [];
  final List<(int, String)> prComments = [];
  final List<int> mergedPrs = [];

  final List<CreatedRepo> createdRepos = [];

  @override
  Future<CreatedRepo> createRepo({
    required String name,
    String? owner,
    bool isPrivate = false,
    String? description,
    String remote = 'origin',
  }) async {
    final resolvedOwner = (owner != null && owner.trim().isNotEmpty)
        ? owner.trim()
        : (repoName.contains('/') ? repoName.split('/').first : 'example');
    final nameWithOwner = '$resolvedOwner/$name';
    final created = CreatedRepo(
      nameWithOwner: nameWithOwner,
      url: 'https://github.com/$nameWithOwner',
      remote: remote,
    );
    createdRepos.add(created);
    return created;
  }

  @override
  Future<String> currentRepo() async => repoName;

  @override
  Future<List<GitHubIssue>> listIssues({
    String? repo,
    String state = 'open',
    int limit = 30,
  }) async =>
      _issues.take(limit).toList();

  @override
  Future<GitHubIssue> getIssue(int number, {String? repo}) async =>
      _issues.firstWhere(
        (i) => i.number == number,
        orElse: () => GitHubIssue(
          number: number,
          title: 'Mock Issue #$number',
          body: 'Synthetic issue body for mock run.',
          state: 'OPEN',
        ),
      );

  @override
  Future<void> commentOnIssue(int number, String body, {String? repo}) async {
    comments.add((number, body));
  }

  @override
  Future<void> addLabelsToIssue(
    int number,
    List<String> labels, {
    String? repo,
  }) async {
    labelsAdded.add((number, labels));
  }

  @override
  Future<GitHubIssue> createIssue({
    required String title,
    required String body,
    List<String> labels = const [],
    String? repo,
  }) async {
    final nextNum =
        _issues.isEmpty ? 1 : _issues.map((i) => i.number).reduce((a, b) => a > b ? a : b) + 1;
    final issue = GitHubIssue(
      number: nextNum,
      title: title,
      body: body,
      state: 'OPEN',
      labels: labels,
      url: 'https://github.com/${repo ?? repoName}/issues/$nextNum',
      updatedAt: DateTime.now(),
    );
    _issues.add(issue);
    return issue;
  }

  @override
  Future<void> updateIssue(
    int number, {
    String? title,
    String? body,
    List<String> addLabels = const [],
    String? repo,
  }) async {
    final idx = _issues.indexWhere((i) => i.number == number);
    if (idx == -1) return;
    final old = _issues[idx];
    _issues[idx] = GitHubIssue(
      number: old.number,
      title: title ?? old.title,
      body: body ?? old.body,
      state: old.state,
      labels: {...old.labels, ...addLabels}.toList(),
      author: old.author,
      url: old.url,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> closeIssue(
    int number, {
    String? comment,
    String? reason,
    String? repo,
  }) async {
    if (comment != null && comment.isNotEmpty) {
      comments.add((number, comment));
    }
    final idx = _issues.indexWhere((i) => i.number == number);
    if (idx != -1) {
      final old = _issues[idx];
      _issues[idx] = GitHubIssue(
        number: old.number,
        title: old.title,
        body: old.body,
        state: 'CLOSED',
        labels: old.labels,
        author: old.author,
        url: old.url,
        updatedAt: DateTime.now(),
      );
    }
  }

  @override
  Future<void> deleteIssue(int number, {String? repo}) async {
    _issues.removeWhere((i) => i.number == number);
  }

  @override
  Future<PrRecord> createPullRequest({
    required String title,
    required String body,
    required String headBranch,
    required String baseBranch,
    String? repo,
    bool draft = false,
  }) async {
    final pr = PrRecord(
      number: _nextPrNumber++,
      title: title,
      url: 'https://github.com/${repo ?? repoName}/pull/${_nextPrNumber - 1}',
      headBranch: headBranch,
      baseBranch: baseBranch,
    );
    openedPrs.add(pr);
    return pr;
  }

  @override
  Future<void> commentOnPullRequest(
    int number,
    String body, {
    String? repo,
  }) async {
    prComments.add((number, body));
  }

  final List<(int, String)> prBaseUpdates = [];

  @override
  Future<void> updatePullRequestBase(
    int number, {
    required String baseBranch,
    String? repo,
  }) async {
    prBaseUpdates.add((number, baseBranch));
    final idx = openedPrs.indexWhere((pr) => pr.number == number);
    if (idx != -1) {
      openedPrs[idx] = openedPrs[idx].copyWith(baseBranch: baseBranch);
    }
  }

  @override
  Future<void> mergePullRequest(
    int number, {
    String? repo,
    String method = 'squash',
    bool deleteBranch = false,
  }) async {
    mergedPrs.add(number);
  }
}

class GitHubException implements Exception {
  const GitHubException(this.message);
  final String message;

  @override
  String toString() => 'GitHubException: $message';
}
