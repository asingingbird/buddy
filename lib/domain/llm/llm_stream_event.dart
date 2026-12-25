import 'dart:typed_data';

import '../search/search.dart';
import 'llm_enums.dart';
import 'llm_error.dart';
import 'message.dart' show ToolImage;

sealed class LlmStreamEvent {
  const LlmStreamEvent();
}

class TextDelta extends LlmStreamEvent {
  const TextDelta(this.text);
  final String text;
}

class ReasoningDelta extends LlmStreamEvent {
  const ReasoningDelta(this.text);
  final String text;
}

/// Emitted when an Anthropic extended-thinking content block completes
/// (`content_block_stop` for a `thinking`/`redacted_thinking` block).
///
/// Carries the block's cryptographic [signature] (arrives via a
/// `signature_delta` just before the stop event) or, for a
/// `redacted_thinking` block, its opaque [redactedData] — exactly one of the
/// two is non-null. The tool loop accumulates these so a subsequent tool-call
/// continuation can echo the thinking block back verbatim, which Anthropic
/// requires (see [ThinkingPart]).
class ThinkingBlockDone extends LlmStreamEvent {
  const ThinkingBlockDone({
    required this.thinking,
    this.signature,
    this.redactedData,
  });
  final String thinking;
  final String? signature;
  final String? redactedData;
}

/// The completed reasoning output item, not its provisional added-event value.
class OpenAiReasoningDone extends LlmStreamEvent {
  const OpenAiReasoningDone(this.item);
  final Map<String, dynamic> item;
}

/// Final Responses output in wire order, authoritative over partial events.
class OpenAiOutputDone extends LlmStreamEvent {
  const OpenAiOutputDone(this.items);
  final List<Map<String, dynamic>> items;
}

class ToolCallStart extends LlmStreamEvent {
  const ToolCallStart(this.id, this.name, {this.responseItemId});
  final String id;
  final String name;
  final String? responseItemId;
}

class ToolCallArgsDelta extends LlmStreamEvent {
  const ToolCallArgsDelta(this.id, this.jsonChunk);
  final String id;
  final String jsonChunk;
}

class ToolCallEnd extends LlmStreamEvent {
  const ToolCallEnd(this.id, {this.extraContent});
  final String id;

  /// The provider's own `extra_content` on a Chat Completions tool call,
  /// kept whole to go back on that call ([ToolCallPart.extraContent]).
  final Map<String, dynamic>? extraContent;
}

/// Emitted by the tool loop when a tool has run, so the UI can show what
/// happened (e.g. a web-search sources card). [name] is the tool, [query] the
/// search query (for web_search), [ok] whether it succeeded (green/red in UI),
/// [engineId] which engine served it, and [detail] the full result fed back to
/// the model.
class ToolRan extends LlmStreamEvent {
  const ToolRan(
    this.name, {
    required this.query,
    required this.ok,
    required this.engineId,
    required this.detail,
    this.turn = 1,
    this.citations = const {},
    this.input = const {},
    this.serverId,
    this.toolTitle,
    this.output,
    this.images = const [],
    this.failure,
  });
  final String name;
  final String query;
  final bool ok;
  final String engineId;
  final String detail;

  /// 1-based search round this query ran in (multi-turn web search).
  final int turn;

  /// Global citation number → source, for this query's results. Numbers are
  /// unique across the whole message so a `[n]` badge maps to exactly one URL.
  final Map<int, Citation> citations;

  /// The arguments the model called the tool with (registry tools only).
  final Map<String, dynamic> input;

  /// The MCP server the tool came from (`mcp_servers.id`); null for Buddy's
  /// own tools.
  final String? serverId;

  /// The tool's title for the tool card (third-party tools only).
  final String? toolTitle;

  /// What the tool returned, as the user should read it (a third-party
  /// tool's output without the wrapper [detail] gives the model); null when
  /// it is [detail] itself.
  final String? output;

  /// Images the tool returned, for the tool card only.
  final List<ToolImage> images;

  /// Why a third-party call failed, as a code (`mcpErrorCode`), when it was
  /// one of Buddy's own reasons; the tool card says it in the app's language
  /// while [detail] gives the model Buddy's English (C67-8).
  final String? failure;
}

class ImageDelta extends LlmStreamEvent {
  const ImageDelta(this.bytes, this.mime);
  final Uint8List bytes;
  final String mime;
}

class UsageReport extends LlmStreamEvent {
  const UsageReport(this.promptTokens, this.completionTokens);
  final int promptTokens;
  final int completionTokens;
}

/// One automatic provider-overload retry is waiting in cancellable backoff.
class StreamRetrying extends LlmStreamEvent {
  const StreamRetrying(this.delay);
  final Duration delay;
}

class StreamError extends LlmStreamEvent {
  const StreamError(this.error);
  final LlmError error;
}

class StreamDone extends LlmStreamEvent {
  const StreamDone(
    this.reason, {
    this.thinkingUsedOutputLimit = false,
    this.responseId,
    this.responseStatus,
    this.incompleteDetails,
    this.cutOffBy,
  });
  final FinishReason reason;

  /// What ended the reply early with no error event: the connection closing
  /// in the middle of the answer (an IOException), a stream that closed
  /// before its finish event (GPT-6's terminal event, an OpenAI-compatible
  /// server's finish reason or [DONE], Claude's message_stop, Gemini's
  /// finish reason: a network [LlmError]), or Gemini ending the reply early
  /// with no error (OTHER, LANGUAGE, MALFORMED_RESPONSE and the like: a
  /// server [LlmError], the reason its code; owner, 2026-11-30, TR-51 A).
  /// [FinishReason.error] then. For a reader that keeps no cut-off reply the
  /// service gives it as the failure it is (REG-296): it throws an
  /// IOException, and sends an [LlmError] as a [StreamError] before the end.
  final Object? cutOffBy;

  /// The final completion reached its shared output limit without visible
  /// answer text. LlmService sets this per completion, not across tool rounds.
  final bool thinkingUsedOutputLimit;

  /// Responses terminal metadata; never used as a server-stored continuation.
  final String? responseId;
  final String? responseStatus;
  final Map<String, dynamic>? incompleteDetails;
}
