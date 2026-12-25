import 'llm_enums.dart';
import 'message.dart';

class ToolSpec {
  const ToolSpec({
    required this.name,
    required this.description,
    required this.parameters,
    this.thirdParty = false,
  });

  final String name;
  final String description;
  final Map<String, dynamic> parameters;

  /// An external MCP server's tool: its schema is the server's, so an
  /// adapter may send it in a fuller schema form (Gemini's
  /// `parametersJsonSchema`) than Buddy's own tools use.
  final bool thirdParty;

  /// This spec marked as a third-party tool's.
  ToolSpec asThirdParty() => ToolSpec(
    name: name,
    description: description,
    parameters: parameters,
    thirdParty: true,
  );
}

class ProviderOptions {
  const ProviderOptions({this.raw});
  final Map<String, dynamic>? raw;

  static const empty = ProviderOptions();
}

class LlmRequest {
  const LlmRequest({
    required this.messages,
    required this.modelApiName,
    this.tools = const [],
    this.toolCallsAllowed = true,
    this.reasoningEnabled = true,
    this.temperature,
    this.maxOutputTokens,
    this.reasoning,
    this.reasoningSummary = true,
    this.options = ProviderOptions.empty,
  });

  final List<Message> messages;
  final String modelApiName;
  final List<ToolSpec> tools;
  final bool toolCallsAllowed;
  final bool reasoningEnabled;
  final double? temperature;
  final int? maxOutputTokens;
  final ReasoningEffort? reasoning;

  /// Whether a reasoning model is asked for a summary of its thinking
  /// (OpenAI Responses' `reasoning.summary`). Off once the provider refused
  /// one: OpenAI gives summaries only to an organization it has verified
  /// (LLM-55).
  final bool reasoningSummary;
  final ProviderOptions options;

  /// A copy with optional tuning parameters removed.
  ///
  /// The `clear*` flags exist because null is already a meaningful value here:
  /// passing `reasoning: null` cannot be told apart from "leave it as it is",
  /// and the caller that needs this is specifically DROPPING a parameter a
  /// provider rejected.
  LlmRequest copyWith({
    bool clearReasoning = false,
    bool clearTemperature = false,
    bool clearReasoningSummary = false,
    ReasoningEffort? reasoning,
  }) => LlmRequest(
    messages: messages,
    modelApiName: modelApiName,
    tools: tools,
    toolCallsAllowed: toolCallsAllowed,
    reasoningEnabled: clearReasoning ? true : reasoningEnabled,
    temperature: clearTemperature ? null : temperature,
    maxOutputTokens: maxOutputTokens,
    reasoning: clearReasoning ? null : reasoning ?? this.reasoning,
    reasoningSummary: !clearReasoningSummary && reasoningSummary,
    options: options,
  );
}
