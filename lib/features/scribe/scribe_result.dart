import 'package:flutter/foundation.dart';
import '../../l10n/app_localizations.dart';

String? _str(Object? v) {
  if (v is String) return v.trim().isEmpty ? null : v.trim();
  return null;
}

List<String> _strList(Object? v) => v is List
    ? v
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList()
    : const [];

@immutable
class SummarySource {
  const SummarySource({required this.title, required this.url});
  final String title;
  final String url;

  static SummarySource? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final url = _str(raw['url']);
    if (url == null) return null;
    return SummarySource(title: _str(raw['title']) ?? url, url: url);
  }
}

/// A structured summary of pasted text or a URL's content.
@immutable
class SummaryResult {
  const SummaryResult({
    this.title,
    this.tldr,
    this.keyPoints = const [],
    this.actionItems = const [],
    this.sources = const [],
  });

  final String? title;
  final String? tldr;
  final List<String> keyPoints;
  final List<String> actionItems;
  final List<SummarySource> sources;

  bool get isEmpty =>
      (tldr == null || tldr!.isEmpty) &&
      keyPoints.isEmpty &&
      actionItems.isEmpty;

  Map<String, dynamic> toJson() => {
    if (title != null) 'title': title,
    if (tldr != null) 'tldr': tldr,
    'key_points': keyPoints,
    'action_items': actionItems,
    'sources': [
      for (final s in sources) {'title': s.title, 'url': s.url},
    ],
  };

  String toMarkdown(AppLocalizations l10n) {
    final b = StringBuffer();
    if (title != null) b.writeln('# $title\n');
    if (tldr != null) b.writeln('$tldr\n');
    if (keyPoints.isNotEmpty) {
      b.writeln('## ${l10n.scribeKeyPoints}');
      for (final point in keyPoints) {
        b.writeln('- $point');
      }
      b.writeln();
    }
    if (actionItems.isNotEmpty) {
      b.writeln('## ${l10n.scribeActionItems}');
      for (final action in actionItems) {
        b.writeln('- [ ] $action');
      }
      b.writeln();
    }
    if (sources.isNotEmpty) {
      b.writeln('## ${l10n.shareSources}');
      for (final source in sources) {
        b.writeln('- [${source.title}](${source.url})');
      }
    }
    return b.toString().trim();
  }

  static SummaryResult fromJson(Map<String, dynamic> j) => SummaryResult(
    title: _str(j['title']),
    tldr: _str(j['tldr'] ?? j['summary'] ?? j['tl_dr']),
    keyPoints: _strList(j['key_points'] ?? j['keyPoints'] ?? j['points']),
    actionItems: _strList(
      j['action_items'] ?? j['actionItems'] ?? j['actions'],
    ),
    sources: [
      for (final s in (j['sources'] is List ? j['sources'] as List : const []))
        ?SummarySource.fromJson(s),
    ],
  );
}
