import 'dart:io';

import 'package:path/path.dart' as p;

/// Manages isolated git worktrees and branches for Foundry runs.
class WorktreeManager {
  WorktreeManager({
    required this.repoPath,
    required this.worktreeRoot,
  });

  final String repoPath;
  final String worktreeRoot;

  Future<String> currentBranch() async {
    final res = await _git(['rev-parse', '--abbrev-ref', 'HEAD'], cwd: repoPath);
    return res.stdout.toString().trim();
  }

  /// Creates an isolated worktree on branch `foundry/<runId>`.
  Future<({String worktreePath, String branch, String baseBranch})> create({
    required String runId,
    String? baseBranch,
  }) async {
    final base = baseBranch ?? await currentBranch();
    final branch = 'foundry/$runId';
    final wtPath = p.join(worktreeRoot, runId);
    Directory(worktreeRoot).createSync(recursive: true);

    final res = await _git(
      ['worktree', 'add', '-b', branch, wtPath, base],
      cwd: repoPath,
    );
    if (res.exitCode != 0) {
      throw WorktreeException(
        'Failed to create worktree $wtPath: ${res.stderr}',
      );
    }
    return (worktreePath: wtPath, branch: branch, baseBranch: base);
  }

  /// Lists changed files relative to [worktreePath] (both staged/unstaged and untracked).
  Future<List<String>> changedFiles(String worktreePath) async {
    final res = await _git(['status', '--porcelain'], cwd: worktreePath);
    if (res.exitCode != 0) return const [];
    final files = <String>[];
    for (final line in res.stdout.toString().split('\n')) {
      if (line.length < 4) continue;
      files.add(line.substring(3).trim());
    }
    return files;
  }

  /// Returns a diff string against HEAD (or base branch), including untracked
  /// non-ignored files so review steps see newly created files before commit.
  Future<String> diff(String worktreePath, {String? baseRef}) async {
    final args = baseRef != null ? ['diff', baseRef] : ['diff', 'HEAD'];
    final res = await _git(args, cwd: worktreePath);
    final buf = StringBuffer(res.stdout.toString());

    final untrackedRes = await _git(
      ['ls-files', '--others', '--exclude-standard'],
      cwd: worktreePath,
    );
    if (untrackedRes.exitCode == 0) {
      final files = untrackedRes.stdout
          .toString()
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty);
      for (final relPath in files) {
        final fileDiff = await _git(
          ['diff', '--no-index', '--', '/dev/null', relPath],
          cwd: worktreePath,
        );
        final out = fileDiff.stdout.toString();
        if (out.isEmpty) continue;
        if (buf.isNotEmpty && !buf.toString().endsWith('\n')) {
          buf.writeln();
        }
        buf.write(out);
      }
    }

    return buf.toString();
  }

  /// Stages all changes and creates a commit if there are pending changes.
  Future<bool> commitAll(String worktreePath, String message) async {
    final changed = await changedFiles(worktreePath);
    if (changed.isEmpty) return false;
    await _git(['add', '-A'], cwd: worktreePath);
    final res = await _git(['commit', '-m', message], cwd: worktreePath);
    if (res.exitCode != 0) {
      throw WorktreeException('git commit failed: ${res.stderr}');
    }
    return true;
  }

  /// Creates a stacked branch off the current HEAD inside [worktreePath].
  Future<void> createSliceBranch(String worktreePath, String branchName) async {
    final res = await _git(['checkout', '-b', branchName], cwd: worktreePath);
    if (res.exitCode != 0) {
      throw WorktreeException(
        'Failed to create slice branch $branchName: ${res.stderr}',
      );
    }
  }

  /// Pushes [branch] to origin.
  Future<void> push(String worktreePath, String branch) async {
    final res = await _git(['push', '-u', 'origin', branch], cwd: worktreePath);
    if (res.exitCode != 0) {
      throw WorktreeException('git push failed for $branch: ${res.stderr}');
    }
  }

  /// Pushes [branch] to origin with `--force-with-lease`.
  Future<void> pushForceWithLease(String worktreePath, String branch) async {
    final res = await _git(
      ['push', '--force-with-lease', '-u', 'origin', branch],
      cwd: worktreePath,
    );
    if (res.exitCode != 0) {
      throw WorktreeException(
        'git push --force-with-lease failed for $branch: ${res.stderr}',
      );
    }
  }

  /// Rebases [branch] onto [newBase] inside [worktreePath].
  ///
  /// When [oldBase] is provided, runs `git rebase --onto <newBase> <oldBase> <branch>`
  /// to cleanly drop commits already merged/squashed into [newBase]. On conflict,
  /// aborts the rebase cleanly and throws a [WorktreeException] with instructions.
  Future<void> rebaseOnto(
    String worktreePath, {
    required String branch,
    required String newBase,
    String? oldBase,
  }) async {
    final args = (oldBase != null && oldBase.isNotEmpty)
        ? ['rebase', '--onto', newBase, oldBase, branch]
        : ['rebase', newBase, branch];
    final res = await _git(args, cwd: worktreePath);
    if (res.exitCode != 0) {
      await _git(['rebase', '--abort'], cwd: worktreePath);
      throw WorktreeException(
        'Rebase conflict rebasing $branch onto $newBase. '
        'Resolve manually in $worktreePath (git ${args.join(' ')}) and retry.',
      );
    }
  }

  /// Removes a worktree (does not delete branch unless requested).
  Future<void> remove(String worktreePath) async {
    await _git(['worktree', 'remove', '--force', worktreePath], cwd: repoPath);
  }

  /// Force-deletes a local branch.
  Future<void> deleteBranch(String branch) async {
    await _git(['branch', '-D', branch], cwd: repoPath);
  }

  Future<ProcessResult> _git(List<String> args, {required String cwd}) =>
      Process.run('git', args, workingDirectory: cwd);
}

class WorktreeException implements Exception {
  const WorktreeException(this.message);
  final String message;

  @override
  String toString() => 'WorktreeException: $message';
}
