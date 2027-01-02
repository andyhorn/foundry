import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../engine/agent_role.dart';

/// Whether to open a single PR or a chain/stack of PRs per plan slice.
enum PrMode { single, stacked }

/// GitHub merge strategy used when Foundry merges an approved PR.
enum MergeMethod {
  squash('squash', 'Squash and merge'),
  merge('merge', 'Create a merge commit'),
  rebase('rebase', 'Rebase and merge');

  const MergeMethod(this.value, this.label);
  final String value;
  final String label;

  static MergeMethod fromString(String? raw) => switch (raw?.toLowerCase()) {
        'merge' => MergeMethod.merge,
        'rebase' => MergeMethod.rebase,
        _ => MergeMethod.squash,
      };
}

/// Supported LLM backends selectable at runtime in Foundry.
enum LlmProvider {
  lmStudio('LM Studio', 'Local OpenAI-compatible server'),
  mock('Mock', 'Offline simulated responses');

  const LlmProvider(this.label, this.description);
  final String label;
  final String description;
}

/// LM Studio OpenAI-compatible API settings.
class LmStudioConfig {
  const LmStudioConfig({
    this.baseUrl = 'http://localhost:1234/v1',
    this.apiKey = 'lm-studio',
    this.defaultModel = 'local-model',
    this.defaultEffort,
    this.temperature = 0.2,
    this.timeoutSeconds = 120,
    this.models = const {},
    this.efforts = const {},
  });

  static const List<String> effortLevels = ['default', 'low', 'medium', 'high'];

  final String baseUrl;
  final String apiKey;
  final String defaultModel;
  final String? defaultEffort;
  final double temperature;
  final int timeoutSeconds;
  final Map<String, String> models;
  final Map<String, String> efforts;

  String modelForRole(String role) => models[role] ?? defaultModel;

  /// Returns the reasoning effort override for [role] (`low`, `medium`, `high`),
  /// or `null` when using the provider/model default.
  String? effortForRole(String role) {
    final value = efforts[role] ?? defaultEffort;
    if (value == null || value.isEmpty || value == 'default') return null;
    return value;
  }

  LmStudioConfig copyWith({
    String? baseUrl,
    String? apiKey,
    String? defaultModel,
    String? defaultEffort,
    bool clearDefaultEffort = false,
    double? temperature,
    int? timeoutSeconds,
    Map<String, String>? models,
    Map<String, String>? efforts,
  }) =>
      LmStudioConfig(
        baseUrl: baseUrl ?? this.baseUrl,
        apiKey: apiKey ?? this.apiKey,
        defaultModel: defaultModel ?? this.defaultModel,
        defaultEffort:
            clearDefaultEffort ? null : (defaultEffort ?? this.defaultEffort),
        temperature: temperature ?? this.temperature,
        timeoutSeconds: timeoutSeconds ?? this.timeoutSeconds,
        models: models ?? this.models,
        efforts: efforts ?? this.efforts,
      );

  factory LmStudioConfig.fromMap(Map<Object?, Object?> map) {
    final rawModels = map['models'];
    final models = <String, String>{};
    if (rawModels is Map) {
      for (final entry in rawModels.entries) {
        if (entry.key != null && entry.value != null) {
          models[entry.key.toString()] = entry.value.toString();
        }
      }
    }
    final rawEfforts = map['efforts'];
    final efforts = <String, String>{};
    if (rawEfforts is Map) {
      for (final entry in rawEfforts.entries) {
        if (entry.key != null && entry.value != null) {
          efforts[entry.key.toString()] = entry.value.toString();
        }
      }
    }
    final temp = map['temperature'];
    return LmStudioConfig(
      baseUrl: (map['base_url'] ?? 'http://localhost:1234/v1').toString(),
      apiKey: (map['api_key'] ?? 'lm-studio').toString(),
      defaultModel: (map['default_model'] ?? 'local-model').toString(),
      defaultEffort: map['default_effort']?.toString(),
      temperature: temp is num ? temp.toDouble() : 0.2,
      timeoutSeconds: (map['timeout_seconds'] is num)
          ? (map['timeout_seconds'] as num).toInt()
          : 120,
      models: models,
      efforts: efforts,
    );
  }
}

/// Notification delivery settings for agent-initiated messages.
class NotificationConfig {
  const NotificationConfig({
    this.osEnabled = true,
    this.bellEnabled = true,
  });

  final bool osEnabled;
  final bool bellEnabled;

  NotificationConfig copyWith({
    bool? osEnabled,
    bool? bellEnabled,
  }) =>
      NotificationConfig(
        osEnabled: osEnabled ?? this.osEnabled,
        bellEnabled: bellEnabled ?? this.bellEnabled,
      );

  factory NotificationConfig.fromMap(Map<Object?, Object?> map) =>
      NotificationConfig(
        osEnabled: map['os_enabled'] is bool ? map['os_enabled'] as bool : true,
        bellEnabled:
            map['bell_enabled'] is bool ? map['bell_enabled'] as bool : true,
      );
}

/// Top-level configuration loaded from `foundry.yaml` (or defaults).
class FoundryConfig {
  const FoundryConfig({
    this.repo,
    this.provider = LlmProvider.lmStudio,
    this.lmStudio = const LmStudioConfig(),
    this.notifications = const NotificationConfig(),
    this.verify = const [],
    this.guardedPaths = const ['foundry.yaml'],
    this.prompts = const {},
    this.maxPlanLoops = 5,
    this.maxBuildLoops = 5,
    this.maxBuilderTurns = 60,
    this.maxChatTurns = 25,
    this.maxAsksPerRun = 5,
    this.maxNotifiesPerRun = 10,
    this.maxConcurrentRuns = 1,
    this.commandTimeoutSeconds = 180,
    this.prMode = PrMode.single,
    this.mergeMethod = MergeMethod.squash,
    this.worktreeRoot,
    this.planApprovalGateEnabled = false,
  });

  final String? repo;
  final LlmProvider provider;
  final LmStudioConfig lmStudio;
  final NotificationConfig notifications;
  final List<String> verify;
  final List<String> guardedPaths;
  final Map<String, String> prompts;
  final int maxPlanLoops;
  final int maxBuildLoops;
  final int maxBuilderTurns;
  final int maxChatTurns;
  final int maxAsksPerRun;
  final int maxNotifiesPerRun;
  final int maxConcurrentRuns;
  final int commandTimeoutSeconds;
  final PrMode prMode;
  final MergeMethod mergeMethod;
  final String? worktreeRoot;

  /// When `true`, an approved plan pauses the run at the plan-approval gate
  /// ([RunOutcome.awaitingPlanApproval]) until `approve_plan` is called.
  /// YAML key: `plan_approval_gate` (default `false`).
  final bool planApprovalGateEnabled;

  static const String chatPromptKey = 'chat';

  static final Set<String> validPromptKeys = {
    for (final role in AgentRole.values) role.key,
    chatPromptKey,
  };

  /// Returns the configured replacement prompt for [key], or `null` when
  /// using the built-in default.
  String? promptFor(String key) => prompts[key];

  FoundryConfig copyWith({
    String? repo,
    LlmProvider? provider,
    LmStudioConfig? lmStudio,
    NotificationConfig? notifications,
    List<String>? verify,
    List<String>? guardedPaths,
    Map<String, String>? prompts,
    int? maxPlanLoops,
    int? maxBuildLoops,
    int? maxBuilderTurns,
    int? maxChatTurns,
    int? maxAsksPerRun,
    int? maxNotifiesPerRun,
    int? maxConcurrentRuns,
    int? commandTimeoutSeconds,
    PrMode? prMode,
    MergeMethod? mergeMethod,
    String? worktreeRoot,
    bool? planApprovalGateEnabled,
  }) =>
      FoundryConfig(
        repo: repo ?? this.repo,
        provider: provider ?? this.provider,
        lmStudio: lmStudio ?? this.lmStudio,
        notifications: notifications ?? this.notifications,
        verify: verify ?? this.verify,
        guardedPaths: guardedPaths ?? this.guardedPaths,
        prompts: prompts ?? this.prompts,
        maxPlanLoops: maxPlanLoops ?? this.maxPlanLoops,
        maxBuildLoops: maxBuildLoops ?? this.maxBuildLoops,
        maxBuilderTurns: maxBuilderTurns ?? this.maxBuilderTurns,
        maxChatTurns: maxChatTurns ?? this.maxChatTurns,
        maxAsksPerRun: maxAsksPerRun ?? this.maxAsksPerRun,
        maxNotifiesPerRun: maxNotifiesPerRun ?? this.maxNotifiesPerRun,
        maxConcurrentRuns: maxConcurrentRuns ?? this.maxConcurrentRuns,
        commandTimeoutSeconds:
            commandTimeoutSeconds ?? this.commandTimeoutSeconds,
        prMode: prMode ?? this.prMode,
        mergeMethod: mergeMethod ?? this.mergeMethod,
        worktreeRoot: worktreeRoot ?? this.worktreeRoot,
        planApprovalGateEnabled:
            planApprovalGateEnabled ?? this.planApprovalGateEnabled,
      );

  /// Resolves the directory where isolated git worktrees are created.
  String resolveWorktreeRoot(String repoPath) {
    if (worktreeRoot != null && worktreeRoot!.isNotEmpty) {
      return p.isAbsolute(worktreeRoot!)
          ? worktreeRoot!
          : p.normalize(p.join(repoPath, worktreeRoot!));
    }
    final absRepo = p.normalize(p.absolute(repoPath));
    final repoName = p.basename(absRepo);
    return p.join(p.dirname(absRepo), '$repoName.foundry');
  }

  static const String defaultVerifyPlaceholder =
      'echo "Add your verify commands here"';

  static const Set<String> _knownVerifyPlaceholders = {
    defaultVerifyPlaceholder,
    'echo "Configure verify commands in foundry.yaml"',
  };

  /// Returns an error description if [verify] is empty or uses a known
  /// placeholder command, or `null` when real verify commands are configured.
  String? validateVerify() {
    final trimmed =
        verify.map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
    if (trimmed.isEmpty) {
      return 'no verify commands configured in foundry.yaml';
    }
    final placeholders =
        trimmed.where(_knownVerifyPlaceholders.contains).toList();
    if (placeholders.isNotEmpty) {
      return 'placeholder verify command in foundry.yaml (${placeholders.join(', ')})';
    }
    return null;
  }

  /// Generates a starter `foundry.yaml` using this config's defaults.
  static String defaultYaml({
    String? repo,
    String baseUrl = 'http://localhost:1234/v1',
    String defaultModel = 'local-model',
  }) {
    const defaults = FoundryConfig();
    const lmDefaults = LmStudioConfig();
    final yaml = StringBuffer()..writeln('# Foundry configuration');
    if (repo != null && repo.isNotEmpty) {
      yaml.writeln('repo: $repo');
    } else {
      yaml.writeln('# repo: owner/repo');
    }
    yaml
      ..writeln()
      ..writeln('lm_studio:')
      ..writeln('  base_url: $baseUrl')
      ..writeln('  api_key: ${lmDefaults.apiKey}')
      ..writeln('  default_model: $defaultModel')
      ..writeln('  temperature: ${lmDefaults.temperature}')
      ..writeln('  timeout_seconds: ${lmDefaults.timeoutSeconds}')
      ..writeln('  # models:')
      ..writeln('  #   builder: $defaultModel')
      ..writeln()
      ..writeln('verify:')
      ..writeln('  - $defaultVerifyPlaceholder')
      ..writeln()
      ..writeln('guarded_paths:')
      ..writeln('  - ${defaults.guardedPaths.join('\n  - ')}')
      ..writeln()
      ..writeln('# Optional per-agent system prompt overrides (replace built-in prompt)')
      ..writeln('# prompts:')
      ..writeln('#   builder: |')
      ..writeln('#     Custom instructions for the builder agent.')
      ..writeln('#   planner:')
      ..writeln('#     file: .foundry/prompts/planner.md')
      ..writeln('#   chat:')
      ..writeln('#     file: .foundry/prompts/chat.md')
      ..writeln()
      ..writeln('max_plan_loops: ${defaults.maxPlanLoops}')
      ..writeln('max_build_loops: ${defaults.maxBuildLoops}')
      ..writeln('max_builder_turns: ${defaults.maxBuilderTurns}')
      ..writeln('max_chat_turns: ${defaults.maxChatTurns}')
      ..writeln('max_asks_per_run: ${defaults.maxAsksPerRun}')
      ..writeln('max_notifies_per_run: ${defaults.maxNotifiesPerRun}')
      ..writeln('max_concurrent_runs: ${defaults.maxConcurrentRuns}')
      ..writeln('notifications:')
      ..writeln('  os_enabled: ${defaults.notifications.osEnabled}')
      ..writeln('  bell_enabled: ${defaults.notifications.bellEnabled}')
      ..writeln('merge_method: squash')
      ..writeln('pr_mode: ${defaults.prMode.name}')
      ..writeln('plan_approval_gate: ${defaults.planApprovalGateEnabled}');
    return yaml.toString();
  }

  /// Loads `foundry.yaml` from [repoPath] if present, otherwise returns defaults.
  static FoundryConfig load(String repoPath, {String? configPath}) {
    final path = configPath ?? p.join(repoPath, 'foundry.yaml');
    final file = File(path);
    if (!file.existsSync()) {
      return const FoundryConfig();
    }
    final raw = loadYaml(file.readAsStringSync());
    if (raw is! Map) {
      throw FormatException('Expected YAML map in $path');
    }

    final lmRaw = raw['lm_studio'];
    final lmStudio = lmRaw is Map
        ? LmStudioConfig.fromMap(lmRaw)
        : const LmStudioConfig();
    final notifRaw = raw['notifications'];
    final notifications = notifRaw is Map
        ? NotificationConfig.fromMap(notifRaw)
        : const NotificationConfig();

    final verify = _stringList(raw['verify']);
    final guardedPaths = _stringList(raw['guarded_paths']);
    final prompts = _parsePrompts(
      raw['prompts'],
      configPath: path,
      baseDir: p.dirname(p.absolute(path)),
    );
    final prModeStr = (raw['pr_mode'] ?? 'single').toString().toLowerCase();
    final prMode = prModeStr == 'stacked' ? PrMode.stacked : PrMode.single;
    final mergeMethod = MergeMethod.fromString(raw['merge_method']?.toString());
    final providerStr = (raw['provider'] ?? 'lm_studio').toString().toLowerCase();
    final provider =
        providerStr == 'mock' ? LlmProvider.mock : LlmProvider.lmStudio;

    return FoundryConfig(
      repo: raw['repo']?.toString(),
      provider: provider,
      lmStudio: lmStudio,
      notifications: notifications,
      verify: verify,
      guardedPaths:
          guardedPaths.isEmpty ? const ['foundry.yaml'] : guardedPaths,
      prompts: prompts,
      maxPlanLoops: _clampedInt(raw['max_plan_loops'], fallback: 5, min: 1, max: 10),
      maxBuildLoops:
          _clampedInt(raw['max_build_loops'], fallback: 5, min: 1, max: 10),
      maxBuilderTurns:
          _clampedInt(raw['max_builder_turns'], fallback: 60, min: 5, max: 200),
      maxChatTurns:
          _clampedInt(raw['max_chat_turns'], fallback: 25, min: 5, max: 200),
      maxAsksPerRun:
          _clampedInt(raw['max_asks_per_run'], fallback: 5, min: 0, max: 50),
      maxNotifiesPerRun:
          _clampedInt(raw['max_notifies_per_run'], fallback: 10, min: 0, max: 100),
      maxConcurrentRuns:
          _clampedInt(raw['max_concurrent_runs'], fallback: 1, min: 1, max: 8),
      commandTimeoutSeconds: _clampedInt(
        raw['command_timeout_seconds'],
        fallback: 180,
        min: 10,
        max: 1800,
      ),
      prMode: prMode,
      mergeMethod: mergeMethod,
      worktreeRoot: raw['worktree_root']?.toString(),
      planApprovalGateEnabled: raw['plan_approval_gate'] is bool
          ? raw['plan_approval_gate'] as bool
          : false,
    );
  }

  /// Persists provider and LM Studio settings (`base_url`, `timeout_seconds`,
  /// `default_model`, `models`, and `efforts`) to `foundry.yaml` while
  /// preserving comments, formatting, and unrelated keys.
  static void persistSettings(
    String repoPath, {
    required LlmProvider provider,
    required LmStudioConfig lmStudio,
    MergeMethod? mergeMethod,
    int? maxConcurrentRuns,
    String? configPath,
  }) {
    final path = configPath ?? p.join(repoPath, 'foundry.yaml');
    final file = File(path);
    final lines = file.existsSync() ? file.readAsLinesSync() : <String>[];

    final providerKey =
        provider == LlmProvider.mock ? 'mock' : 'lm_studio';
    _upsertTopLevelScalar(lines, 'provider', providerKey);
    if (mergeMethod != null) {
      _upsertTopLevelScalar(lines, 'merge_method', mergeMethod.value);
    }
    if (maxConcurrentRuns != null) {
      _upsertTopLevelScalar(
        lines,
        'max_concurrent_runs',
        '${maxConcurrentRuns.clamp(1, 8)}',
      );
    }

    var lmIndex = lines.indexWhere(
      (line) => RegExp(r'^lm_studio\s*:').hasMatch(line),
    );
    if (lmIndex == -1) {
      if (lines.isNotEmpty && lines.last.trim().isNotEmpty) {
        lines.add('');
      }
      lmIndex = lines.length;
      lines.add('lm_studio:');
    }

    int findSectionEnd() {
      for (var i = lmIndex + 1; i < lines.length; i++) {
        final line = lines[i];
        if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
        if (!line.startsWith(' ') && !line.startsWith('\t')) return i;
      }
      return lines.length;
    }

    void upsertScalar(String key, String value) {
      final end = findSectionEnd();
      final pattern = RegExp('^\\s+$key\\s*:');
      for (var i = lmIndex + 1; i < end; i++) {
        if (pattern.hasMatch(lines[i])) {
          final indent = RegExp(r'^\s+').stringMatch(lines[i]) ?? '  ';
          lines[i] = '$indent$key: $value';
          return;
        }
      }
      lines.insert(lmIndex + 1, '  $key: $value');
    }

    void upsertMap(String key, Map<String, String> values) {
      final end = findSectionEnd();
      final pattern = RegExp('^  $key\\s*:');
      var mapStart = -1;
      for (var i = lmIndex + 1; i < end; i++) {
        if (pattern.hasMatch(lines[i])) {
          mapStart = i;
          break;
        }
      }
      if (mapStart != -1) {
        var mapEnd = mapStart + 1;
        while (mapEnd < end) {
          final line = lines[mapEnd];
          if (line.trim().isEmpty || line.trimLeft().startsWith('#')) {
            mapEnd++;
            continue;
          }
          if (line.startsWith('    ') || line.startsWith('\t\t')) {
            mapEnd++;
            continue;
          }
          break;
        }
        lines.removeRange(mapStart, mapEnd);
      }
      if (values.isEmpty) return;
      final insertAt = mapStart != -1 ? mapStart : findSectionEnd();
      final block = <String>[
        '  $key:',
        for (final entry in values.entries) '    ${entry.key}: ${entry.value}',
      ];
      lines.insertAll(insertAt, block);
    }

    upsertScalar('base_url', lmStudio.baseUrl);
    upsertScalar('timeout_seconds', '${lmStudio.timeoutSeconds}');
    upsertScalar('default_model', lmStudio.defaultModel);
    upsertMap('models', lmStudio.models);
    upsertMap('efforts', lmStudio.efforts);

    file.parent.createSync(recursive: true);
    file.writeAsStringSync('${lines.join('\n')}\n');
  }

  static void _upsertTopLevelScalar(
    List<String> lines,
    String key,
    String value,
  ) {
    final pattern = RegExp('^$key\\s*:');
    for (var i = 0; i < lines.length; i++) {
      if (pattern.hasMatch(lines[i])) {
        lines[i] = '$key: $value';
        return;
      }
    }
    lines.insert(0, '$key: $value');
  }

  /// Persists `lm_studio.timeout_seconds` to `foundry.yaml`.
  static void persistTimeoutSeconds(
    String repoPath,
    int timeoutSeconds, {
    String? configPath,
  }) {
    final current = FoundryConfig.load(repoPath, configPath: configPath);
    persistSettings(
      repoPath,
      provider: current.provider,
      lmStudio: current.lmStudio.copyWith(timeoutSeconds: timeoutSeconds),
      configPath: configPath,
    );
  }

  static Map<String, String> _parsePrompts(
    Object? rawPrompts, {
    required String configPath,
    required String baseDir,
  }) {
    if (rawPrompts == null) return const {};
    if (rawPrompts is! Map) {
      throw FormatException('Expected YAML map for "prompts" in $configPath');
    }
    final validList = validPromptKeys.toList()..sort();
    final prompts = <String, String>{};
    for (final entry in rawPrompts.entries) {
      final key = entry.key?.toString() ?? '';
      if (!validPromptKeys.contains(key)) {
        throw FormatException(
          'Unknown agent role "$key" in prompts in $configPath. '
          'Valid keys: ${validList.join(', ')}',
        );
      }
      final value = entry.value;
      if (value is String) {
        if (value.trim().isEmpty) {
          throw FormatException(
            'Prompt for "$key" in $configPath cannot be empty',
          );
        }
        prompts[key] = value;
      } else if (value is Map) {
        final filePath = value['file'];
        if (value.length != 1 ||
            filePath is! String ||
            filePath.trim().isEmpty) {
          throw FormatException(
            'Invalid prompt entry for "$key" in $configPath: '
            'map entries must contain only { file: <non-empty path> }',
          );
        }
        final trimmedPath = filePath.trim();
        final resolvedPath = p.isAbsolute(trimmedPath)
            ? trimmedPath
            : p.normalize(p.join(baseDir, trimmedPath));
        final promptFile = File(resolvedPath);
        if (!promptFile.existsSync()) {
          throw FormatException(
            'Prompt file "$resolvedPath" for "$key" in $configPath does not exist',
          );
        }
        final String content;
        try {
          content = promptFile.readAsStringSync();
        } on FileSystemException catch (e) {
          throw FormatException(
            'Failed to read prompt file "$resolvedPath" for "$key" in $configPath: ${e.message}',
          );
        }
        if (content.trim().isEmpty) {
          throw FormatException(
            'Prompt file "$resolvedPath" for "$key" in $configPath is empty',
          );
        }
        prompts[key] = content;
      } else {
        throw FormatException(
          'Invalid prompt entry for "$key" in $configPath: '
          'expected a string or { file: <path> } map',
        );
      }
    }
    return Map.unmodifiable(prompts);
  }

  static List<String> _stringList(Object? value) {
    if (value is List) {
      return value.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
    }
    return const [];
  }

  static int _clampedInt(
    Object? value, {
    required int fallback,
    required int min,
    required int max,
  }) {
    if (value is! num) return fallback;
    return value.toInt().clamp(min, max);
  }
}
