import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/agent_chat.dart';

/// Persists per-issue/per-run Agent Chat threads under `<repo>/.foundry/chats/`.
class ChatStore {
  ChatStore(this.repoPath);

  final String repoPath;

  Directory get chatsDir => Directory(p.join(repoPath, '.foundry', 'chats'));

  File _issueFile(int issueNumber) =>
      File(p.join(chatsDir.path, 'issue-$issueNumber.json'));

  /// Loads all messages for [issueNumber], oldest first.
  List<AgentChatMessage> loadForIssue(int issueNumber) {
    final file = _issueFile(issueNumber);
    if (!file.existsSync()) return const [];
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<Object?, Object?>>()
          .map((m) => AgentChatMessage.fromJson(m.cast<String, Object?>()))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Appends [message] to its issue thread atomically.
  void append(AgentChatMessage message) {
    final existing = loadForIssue(message.issueNumber);
    final updated = [...existing, message];
    _write(message.issueNumber, updated);
  }

  /// Marks all messages for [issueNumber] as read. Returns count marked read.
  int markRead(int issueNumber) {
    final existing = loadForIssue(issueNumber);
    var changed = 0;
    final updated = [
      for (final msg in existing)
        if (msg.unread)
          () {
            changed++;
            return msg.copyWith(unread: false);
          }()
        else
          msg,
    ];
    if (changed > 0) {
      _write(issueNumber, updated);
    }
    return changed;
  }

  /// Marks the question with [questionId] on [issueNumber] as answered and
  /// appends a reply message.
  void recordAnswer({
    required int issueNumber,
    required String questionId,
    required String answer,
    String? runId,
    String sender = 'you',
  }) {
    final existing = loadForIssue(issueNumber);
    final updated = [
      for (final msg in existing)
        if (msg.questionId == questionId && msg.kind == MessageKind.ask)
          msg.copyWith(answered: true, answer: answer, unread: false)
        else
          msg,
    ];
    updated.add(
      AgentChatMessage(
        id: 'reply-${DateTime.now().microsecondsSinceEpoch}',
        issueNumber: issueNumber,
        runId: runId,
        sender: sender,
        text: answer,
        kind: MessageKind.reply,
        createdAt: DateTime.now(),
        questionId: questionId,
      ),
    );
    _write(issueNumber, updated);
  }

  /// Returns unread message counts keyed by issue number.
  Map<int, int> unreadCounts() {
    if (!chatsDir.existsSync()) return const {};
    final counts = <int, int>{};
    for (final entity in chatsDir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      final name = p.basenameWithoutExtension(entity.path);
      if (!name.startsWith('issue-')) continue;
      final issueNumber = int.tryParse(name.substring('issue-'.length));
      if (issueNumber == null) continue;
      final count = loadForIssue(issueNumber).where((m) => m.unread).length;
      if (count > 0) counts[issueNumber] = count;
    }
    return counts;
  }

  /// Returns the total unread message count across all issues.
  int totalUnread() => unreadCounts().values.fold(0, (a, b) => a + b);

  /// Clears all persisted messages for [issueNumber].
  void clearIssue(int issueNumber) {
    final file = _issueFile(issueNumber);
    if (file.existsSync()) {
      file.deleteSync();
    }
  }

  void _write(int issueNumber, List<AgentChatMessage> messages) {
    chatsDir.createSync(recursive: true);
    final file = _issueFile(issueNumber);
    final tmp = File('${file.path}.tmp');
    tmp.writeAsStringSync(
      const JsonEncoder.withIndent('  ')
          .convert(messages.map((m) => m.toJson()).toList()),
    );
    tmp.renameSync(file.path);
  }
}
