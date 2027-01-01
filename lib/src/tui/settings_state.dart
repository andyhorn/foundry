import '../engine/agent_role.dart';

/// Semantic row types inside Foundry's Settings menu.
enum SettingsRowKind {
  provider,
  baseUrl,
  timeoutSeconds,
  defaultModel,
  mergeMethod,
  maxConcurrentRuns,
  role,
  fetchedModel,
}

/// Encapsulates Settings menu row indexing so callers reason in semantic rows
/// rather than raw offsets.
class SettingsLayout {
  const SettingsLayout({required this.availableModels});

  final List<String> availableModels;

  static const int roleStart = 6;

  int get modelStart => roleStart + AgentRole.values.length;

  int get rowCount => modelStart + availableModels.length;

  int clampIndex(int index) =>
      rowCount <= 0 ? 0 : index.clamp(0, rowCount - 1);

  int moveIndex(int index, int delta) => clampIndex(index + delta);

  SettingsRowKind rowKind(int index) {
    if (index == 0) return SettingsRowKind.provider;
    if (index == 1) return SettingsRowKind.baseUrl;
    if (index == 2) return SettingsRowKind.timeoutSeconds;
    if (index == 3) return SettingsRowKind.defaultModel;
    if (index == 4) return SettingsRowKind.mergeMethod;
    if (index == 5) return SettingsRowKind.maxConcurrentRuns;
    if (index >= roleStart && index < modelStart) return SettingsRowKind.role;
    return SettingsRowKind.fetchedModel;
  }

  AgentRole? roleAt(int index) {
    if (index < roleStart || index >= modelStart) return null;
    return AgentRole.values[index - roleStart];
  }

  String? modelAt(int index) {
    final modelIdx = index - modelStart;
    if (modelIdx < 0 || modelIdx >= availableModels.length) return null;
    return availableModels[modelIdx];
  }
}
