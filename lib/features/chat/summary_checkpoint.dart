/// Recovery progress is separate from the source chat's history. Stable target
/// IDs make finishing after a restart idempotent, without duplicate summary chats.
class SummaryCheckpoint {
  SummaryCheckpoint({
    required this.revision,
    required this.modelRef,
    required this.sessionId,
    required this.messageId,
    required this.createdAt,
    this.nextExcerpt = 0,
    this.summary = '',
    this.partial = '',
  });

  /// The digest of what is being summarized; it changes when a reply is
  /// hidden or shown while the summary runs, which starts it again.
  String revision;
  final String modelRef;
  final String sessionId;
  final String messageId;
  final int createdAt;
  int nextExcerpt;
  String summary;
  String partial;

  factory SummaryCheckpoint.fromJson(Map<String, dynamic> json) =>
      SummaryCheckpoint(
        revision: json['revision'] as String,
        modelRef: json['modelRef'] as String,
        sessionId: json['sessionId'] as String,
        messageId: json['messageId'] as String,
        createdAt: json['createdAt'] as int,
        nextExcerpt: json['nextExcerpt'] as int,
        summary: json['summary'] as String,
        partial: json['partial'] as String,
      );

  Map<String, Object> toJson() => {
    'revision': revision,
    'modelRef': modelRef,
    'sessionId': sessionId,
    'messageId': messageId,
    'createdAt': createdAt,
    'nextExcerpt': nextExcerpt,
    'summary': summary,
    'partial': partial,
  };
}

/// Already-localized recovery input errors may be shown without exposing a
/// provider response or losing the document-specific corrective action. The
/// toast says [summary] where [message] is long.
class SummaryInputError implements Exception {
  const SummaryInputError(this.message, {this.summary});
  final String message;
  final String? summary;
}
