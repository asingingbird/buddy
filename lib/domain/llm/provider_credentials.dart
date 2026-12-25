class ProviderCredentials {
  const ProviderCredentials({
    required this.apiKey,
    required this.baseUrl,
    this.extraHeaders = const {},
  });

  /// Empty for a provider saved without one (an OpenAI-compatible server
  /// that needs none, such as Ollama or LM Studio): its requests carry no
  /// key at all.
  final String apiKey;
  final String baseUrl;
  final Map<String, String> extraHeaders;

  /// Whether requests carry [apiKey]: plain HTTP to a local network address
  /// is only for those that don't (owner, 2026-11-29, LAN-HTTP C).
  bool get hasKey => apiKey.isNotEmpty;
}

class ProviderProbeResult {
  const ProviderProbeResult({required this.ok, this.message, this.models});

  final bool ok;
  final String? message;
  final List<String>? models;
}
