/// A web-search query issued by the model's `web_search` tool call.
class SearchQuery {
  const SearchQuery(this.query, {this.maxResults = 5});
  final String query;
  final int maxResults;
}

/// One search result (a source the model can cite).
class SearchResult {
  const SearchResult({
    required this.title,
    required this.url,
    required this.snippet,
  });
  final String title;
  final String url;

  /// A short content excerpt the model reads to answer + cite.
  final String snippet;
}

/// A cited source: the title + URL a `[n]` badge in the reply links to.
class Citation {
  const Citation({required this.title, required this.url});
  final String title;
  final String url;

  Map<String, dynamic> toJson() => {'title': title, 'url': url};

  factory Citation.fromJson(Map<String, dynamic> json) => Citation(
    title: json['title'] as String? ?? '',
    url: json['url'] as String? ?? '',
  );
}

/// Outcome of a search: the results plus an optional provider-supplied answer.
class SearchResponse {
  const SearchResponse({required this.results, this.answer});
  final List<SearchResult> results;

  /// Some providers (e.g. Tavily) return a synthesized answer; may be null.
  final String? answer;
}

/// Why a search backend call failed — drives the retry/fallback strategy.
enum SearchErrorKind {
  /// HTTP 429 (or provider equivalent, e.g. Tavily 432 / Brave 402) — rate or
  /// usage cap hit. Retrying the SAME key is pointless; skip to the next
  /// key/engine immediately.
  rateLimited,

  /// HTTP 401/403 (or provider equivalent, e.g. Brave 422) — invalid/expired
  /// key. Retrying the same key is pointless; skip to the next key/engine.
  authInvalid,

  /// Transient failure worth an in-place retry with backoff: network error,
  /// timeout, connection reset, or a 5xx server error. The key is likely fine;
  /// the request just didn't land.
  transient,

  /// Non-retryable other failure (4xx client error, parse error, unknown).
  /// Don't retry the same key, but still try the next key/engine.
  other,
}

/// A classified search failure a [SearchBackend] throws so [SearchService] can
/// decide whether to advance to the next key/engine.
class SearchException implements Exception {
  const SearchException(this.kind, this.message, {this.cause});
  final SearchErrorKind kind;
  final String message;

  /// What failed underneath, for the user's own notices: the user's proxy,
  /// which a key's recheck names (owner, 2026-11-27, SET-51.7 A). Never in
  /// [message], which the model reads (DATA-61).
  final Object? cause;

  @override
  String toString() => 'SearchException(${kind.name}): $message';
}
