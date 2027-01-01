import '../engine/agent_role.dart';

/// Role-based git command policy adapted from Development/factory's git-policy.
///
/// Prevents worker and reviewer agents from running remote or history-rewriting
/// git commands inside a worktree.
class GitPolicy {
  static const Set<String> remoteDenied = {
    'push',
    'send-pack',
    'http-push',
    'remote',
    'fetch',
    'pull',
    'clone',
    'ls-remote',
    'submodule',
    'bundle',
  };

  static const Set<String> workerDenied = {
    ...remoteDenied,
    'commit',
    'reset',
    'checkout',
    'switch',
    'restore',
    'branch',
    'rebase',
    'merge',
    'cherry-pick',
    'revert',
    'tag',
    'worktree',
    'config',
    'stash',
    'update-ref',
    'gc',
    'clean',
    'am',
    'commit-tree',
    'symbolic-ref',
    'filter-branch',
    'fast-import',
    'notes',
    'replace',
    'reflog',
  };

  static const Set<String> reviewerAllowed = {
    'diff',
    'log',
    'show',
    'status',
    'rev-parse',
    'grep',
    'ls-files',
  };

  static const Set<String> _globalOptionsWithValue = {
    '-C',
    '-c',
    '--git-dir',
    '--work-tree',
    '--namespace',
    '--super-prefix',
    '--config-env',
  };

  static const Set<String> _dangerousConfigKeys = {
    'core.fsmonitor',
    'core.sshcommand',
    'core.pager',
    'core.hookspath',
    'core.editor',
  };

  static final RegExp _segmentSplit = RegExp(r'[;&|\n]+');
  static final RegExp _wsSplit = RegExp(r'\s+');
  static final RegExp _envAssign = RegExp(
    r'^(GIT_CONFIG_COUNT|GIT_CONFIG_KEY_[^=]*|GIT_CONFIG_VALUE_[^=]*|GIT_CONFIG_PARAMETERS|GIT_SSH_COMMAND|GIT_SSH)=',
  );

  /// Returns a denial reason if [command] violates policy for [role], or null if allowed.
  static String? checkCommand(String command, AgentRole role) {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return 'empty command';

    final isReviewer = !role.canWrite;
    final segments = trimmed
        .split(_segmentSplit)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);

    for (final segment in segments) {
      final words = segment.split(_wsSplit).where((w) => w.isNotEmpty).toList();
      if (words.isEmpty) continue;

      if (words.any((w) => _envAssign.hasMatch(w))) {
        return 'git config and ssh environment variables are denied';
      }

      if (isReviewer && _basename(words.first) != 'git') {
        return 'reviewers may only run read-only git, not ${words.first}';
      }

      for (var i = 0; i < words.length; i++) {
        if (_basename(words[i]) != 'git') continue;
        final violation = _checkGitArgs(words.sublist(i + 1), role);
        if (violation != null) return violation;
      }
    }

    return null;
  }

  static String? _checkGitArgs(List<String> args, AgentRole role) {
    var i = 0;
    var hasConfig = false;
    while (i < args.length && args[i].startsWith('-')) {
      final arg = args[i];
      final name = arg.split('=').first;
      final attached = arg.contains('=');
      if (name == '-c' || name == '--config-env') {
        hasConfig = true;
        final setting = (name == '-c' || !attached)
            ? (i + 1 < args.length ? args[i + 1] : null)
            : arg.substring(name.length + 1);
        if (setting != null) {
          final key = setting.split('=').first.toLowerCase();
          if (key.startsWith('alias.') || _dangerousConfigKeys.contains(key)) {
            return 'git -c $key can run arbitrary commands';
          }
        }
      }
      i += (_globalOptionsWithValue.contains(name) && !attached) ? 2 : 1;
    }

    if (i >= args.length) return 'cannot determine git subcommand';
    final subcommand = args[i];

    if (!role.canWrite) {
      if (hasConfig) return 'reviewers may not set git config with -c';
      if (!reviewerAllowed.contains(subcommand)) {
        return 'git $subcommand is not allowed for reviewers';
      }
      return null;
    }

    if (workerDenied.contains(subcommand)) {
      return 'git $subcommand is not allowed for ${role.key}';
    }
    return null;
  }

  static String _basename(String word) {
    final idx = word.lastIndexOf('/');
    return idx == -1 ? word : word.substring(idx + 1);
  }
}
