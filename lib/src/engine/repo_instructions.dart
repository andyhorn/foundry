import 'dart:io';

import 'package:path/path.dart' as p;

/// Loads the repository's root `AGENTS.md` file verbatim if present and non-empty.
///
/// Returns `null` when the file is missing, unreadable, or blank.
String? loadAgentsMd(String rootPath) {
  if (rootPath.isEmpty) return null;
  try {
    final file = File(p.join(rootPath, 'AGENTS.md'));
    if (!file.existsSync()) return null;
    final content = file.readAsStringSync();
    if (content.trim().isEmpty) return null;
    return content;
  } on FileSystemException {
    return null;
  }
}

/// Appends repository `AGENTS.md` instructions to [basePrompt] when present.
///
/// Returns [basePrompt] unchanged if [agentsMd] is `null` or blank.
String appendRepoInstructions(String basePrompt, String? agentsMd) {
  if (agentsMd == null || agentsMd.trim().isEmpty) return basePrompt;
  final trimmedBase = basePrompt.trimRight();
  return '$trimmedBase\n\n'
      'Repository instructions (AGENTS.md):\n'
      'Foundry guardrails always take precedence over AGENTS.md '
      '(guarded paths, read-only role restrictions, git policy, and required JSON output formats).\n'
      'You may use `read_file` and `list_files` to inspect any files referenced by AGENTS.md when needed.\n'
      '<AGENTS.md>\n'
      '$agentsMd'
      '${agentsMd.endsWith('\n') ? '' : '\n'}'
      '</AGENTS.md>\n';
}
