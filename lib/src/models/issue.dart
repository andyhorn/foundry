/// A GitHub issue fetched from a repository.
class GitHubIssue {
  const GitHubIssue({
    required this.number,
    required this.title,
    required this.body,
    required this.state,
    this.labels = const [],
    this.author = '',
    this.url = '',
    this.updatedAt,
    this.parentNumber,
  });

  final int number;
  final String title;
  final String body;
  final String state;
  final List<String> labels;
  final String author;
  final String url;
  final DateTime? updatedAt;
  final int? parentNumber;

  factory GitHubIssue.fromJson(Map<String, Object?> json) {
    final rawLabels = json['labels'];
    final labels = <String>[];
    if (rawLabels is List) {
      for (final item in rawLabels) {
        if (item is Map && item['name'] != null) {
          labels.add(item['name'].toString());
        } else if (item is String) {
          labels.add(item);
        }
      }
    }
    final authorObj = json['author'];
    final author = authorObj is Map
        ? (authorObj['login'] ?? '').toString()
        : (authorObj ?? '').toString();
    final updatedRaw = json['updatedAt']?.toString();
    final parentObj = json['parent'];
    final parentNumber = (json['parentNumber'] as num?)?.toInt() ??
        (parentObj is Map ? (parentObj['number'] as num?)?.toInt() : null);
    return GitHubIssue(
      number: (json['number'] as num?)?.toInt() ?? 0,
      title: (json['title'] ?? '').toString(),
      body: (json['body'] ?? '').toString(),
      state: (json['state'] ?? 'OPEN').toString(),
      labels: labels,
      author: author,
      url: (json['url'] ?? '').toString(),
      updatedAt: updatedRaw != null ? DateTime.tryParse(updatedRaw) : null,
      parentNumber: parentNumber,
    );
  }

  Map<String, Object?> toJson() => {
        'number': number,
        'title': title,
        'body': body,
        'state': state,
        'labels': labels,
        'author': author,
        'url': url,
        'updatedAt': updatedAt?.toIso8601String(),
        if (parentNumber != null) 'parentNumber': parentNumber,
      };
}

/// Recommendation produced during issue triage.
enum TriageDecision { accept, needsInfo, reject, defer }

/// Structured result of triaging an issue.
class TriageResult {
  const TriageResult({
    required this.issueNumber,
    required this.decision,
    required this.summary,
    this.suggestedLabels = const [],
    this.questions = const [],
    this.complexity = 'medium',
  });

  final int issueNumber;
  final TriageDecision decision;
  final String summary;
  final List<String> suggestedLabels;
  final List<String> questions;
  final String complexity;

  factory TriageResult.fromJson(Map<String, Object?> json) {
    final decisionStr =
        (json['decision'] ?? 'accept').toString().toLowerCase().replaceAll('_', '');
    final decision = switch (decisionStr) {
      'needsinfo' || 'clarify' => TriageDecision.needsInfo,
      'reject' || 'close' => TriageDecision.reject,
      'defer' || 'backlog' => TriageDecision.defer,
      _ => TriageDecision.accept,
    };
    return TriageResult(
      issueNumber: (json['issueNumber'] as num?)?.toInt() ?? 0,
      decision: decision,
      summary: (json['summary'] ?? '').toString(),
      suggestedLabels: _toStringList(json['suggestedLabels']),
      questions: _toStringList(json['questions']),
      complexity: (json['complexity'] ?? 'medium').toString(),
    );
  }

  Map<String, Object?> toJson() => {
        'issueNumber': issueNumber,
        'decision': decision.name,
        'summary': summary,
        'suggestedLabels': suggestedLabels,
        'questions': questions,
        'complexity': complexity,
      };
}

List<String> _toStringList(Object? raw) {
  if (raw is List) {
    return raw.map((e) => e.toString()).toList();
  }
  return const [];
}
