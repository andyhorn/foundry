/// Kind of message persisted in an Issue/Run Agent Chat thread.
enum MessageKind {
  chat,
  tool,
  notify,
  ask,
  reply,
}

/// A persisted message in an issue/run Agent Chat thread.
class AgentChatMessage {
  const AgentChatMessage({
    required this.id,
    required this.issueNumber,
    this.runId,
    required this.sender,
    required this.text,
    required this.kind,
    required this.createdAt,
    this.unread = false,
    this.severity,
    this.questionId,
    this.options = const [],
    this.answered = false,
    this.answer,
  });

  final String id;
  final int issueNumber;
  final String? runId;
  final String sender;
  final String text;
  final MessageKind kind;
  final DateTime createdAt;
  final bool unread;
  final String? severity;
  final String? questionId;
  final List<String> options;
  final bool answered;
  final String? answer;

  bool get isQuestion => kind == MessageKind.ask;
  bool get isUnansweredQuestion => kind == MessageKind.ask && !answered;

  AgentChatMessage copyWith({
    bool? unread,
    bool? answered,
    String? answer,
  }) =>
      AgentChatMessage(
        id: id,
        issueNumber: issueNumber,
        runId: runId,
        sender: sender,
        text: text,
        kind: kind,
        createdAt: createdAt,
        unread: unread ?? this.unread,
        severity: severity,
        questionId: questionId,
        options: options,
        answered: answered ?? this.answered,
        answer: answer ?? this.answer,
      );

  factory AgentChatMessage.fromJson(Map<String, Object?> json) {
    final kindName = (json['kind'] ?? 'chat').toString();
    final kind = MessageKind.values.firstWhere(
      (k) => k.name == kindName,
      orElse: () => MessageKind.chat,
    );
    final rawOptions = json['options'];
    return AgentChatMessage(
      id: (json['id'] ?? '').toString(),
      issueNumber: (json['issueNumber'] as num?)?.toInt() ?? 0,
      runId: json['runId']?.toString(),
      sender: (json['sender'] ?? '').toString(),
      text: (json['text'] ?? '').toString(),
      kind: kind,
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()) ??
          DateTime.now(),
      unread: json['unread'] == true,
      severity: json['severity']?.toString(),
      questionId: json['questionId']?.toString(),
      options: rawOptions is List
          ? rawOptions.map((e) => e.toString()).toList()
          : const [],
      answered: json['answered'] == true,
      answer: json['answer']?.toString(),
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'issueNumber': issueNumber,
        'runId': runId,
        'sender': sender,
        'text': text,
        'kind': kind.name,
        'createdAt': createdAt.toIso8601String(),
        'unread': unread,
        'severity': severity,
        'questionId': questionId,
        'options': options,
        'answered': answered,
        'answer': answer,
      };
}
