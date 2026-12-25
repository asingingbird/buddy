import 'package:characters/characters.dart';

import '../../core/log.dart';
import '../../domain/llm/llm.dart';
import 'llm_service.dart';

/// Whether a titling reply means "there is nothing to name yet".
///
/// The titling prompts ask for `NONE` when a session has no subject — a
/// conversation still exchanging greetings, or a drawing session whose prompts
/// say nothing. That judgement belongs to the model: greetings are unbounded
/// across languages and registers, and a rule that catches "hi" and "hello"
/// still admits "morning!", "长话短说" and every regional variant.
///
/// Matching is deliberately loose. Models answer the question correctly and
/// then dress the answer — "NONE", "none.", "**NONE**", "None — just
/// greetings" — and treating any of those as a literal title would put the
/// word NONE in someone's history list, which is the one outcome worse than
/// leaving the row on its timestamp.
bool isNoTitleReply(String reply) {
  final trimmed = reply.trim();
  final fence = RegExp(r'^```(?:\w+)?\s*([\s\S]*?)\s*```$').firstMatch(trimmed);
  final unfenced = fence?.group(1) ?? trimmed;
  final normalized = unfenced
      .trim()
      .toLowerCase()
      // Markdown emphasis and surrounding punctuation the answer may arrive in.
      .replaceAll(
        RegExp(
          r'[*_`"“”'
          "'"
          r']',
        ),
        '',
      )
      .trim();
  if (normalized.isEmpty) return true;

  var unwrapped = normalized;
  for (var i = 0; i < 3; i++) {
    unwrapped = unwrapped
        .replaceAll(RegExp(r'[。.!！]+$'), '')
        .replaceAll(RegExp(r'^[#\[\]【】\s]+|[#\[\]【】\s]+$'), '')
        .replaceFirst(RegExp(r'^(?:answer|decision|title|标题|標題)\s*[:：]\s*'), '')
        .trim();
  }
  if (RegExp(r'^(无|無|无主题|無主題|暂无|暫無|暂无主题|暫無主題)$').hasMatch(unwrapped)) {
    return true;
  }

  // Anchored to the START: a genuine title may legitimately contain the word
  // ("None of the Above, a film club"), but an answer that BEGINS with it is
  // the refusal, not a subject.
  return RegExp(r'^(none|no title|n/a)\b').hasMatch(unwrapped);
}

/// Upper bound on a stored session title, in grapheme clusters.
///
/// Generous on purpose: this is a guard against a runaway model reply, not an
/// attempt to make the title fit anything. Clusters rather than code units so
/// a Thai syllable, a Devanagari matra or a multi-code-point emoji is never
/// cut in half.
const int kSessionTitleSafetyCap = 200;

/// Names a conversation from its first exchange with [llm] on [modelRef], chosen
/// from the Title model setting or the session's fallback: a short headline in
/// the conversation's language, or null when it finds no subject, fails, or
/// answers nothing.
///
/// [instruction] says what is being named ("the following conversation",
/// "this agent-building session"). The exchange is truncated so a long turn
/// doesn't bloat a background call, and a trailing "Title:" turn pushes the
/// model to answer at once instead of preambling.
/// Thinking is disabled where supported; Gemini level-based models use their
/// lowest supported tier because they cannot guarantee thinking-off, and
/// Gemini 2.5 Pro its lowest budget, which [LlmService] gives room on top of
/// the 128-token cap (LLM-54 line 1).
Future<String?> generateSessionTitle({
  required LlmService llm,
  required String modelRef,
  required String userText,
  required String assistantText,
  String instruction = 'the following conversation',
  String logTag = 'chat',
  LlmCancelToken? cancel,
}) async {
  if (cancel?.isCancelled ?? false) return null;
  String seed(String text) {
    if (text.length <= 800) return text;
    final end =
        text.codeUnitAt(799) >= 0xd800 &&
            text.codeUnitAt(799) <= 0xdbff &&
            text.codeUnitAt(800) >= 0xdc00 &&
            text.codeUnitAt(800) <= 0xdfff
        ? 799
        : 800;
    return text.substring(0, end);
  }

  var title = '';
  try {
    await for (final e in llm.chat(
      ChatTurnRequest(
        modelRef: modelRef,
        maxOutputTokens: 128,
        reasoningEnabled: false,
        messages: [
          Message(
            role: Role.system,
            parts: [
              // Asks for BREVITY, not a character count: the model has no font
              // metrics, and the same count is a different width in every
              // script. The UI decides what fits.
              TextPart(
                'Generate a short title — a few words, like a headline — for '
                '$instruction. Use the same language as the conversation. If '
                'it contains only greetings, pleasantries, or no specific '
                'subject, reply with exactly NONE. Otherwise respond ONLY with '
                'the title text, no quotes, no markdown.',
              ),
            ],
          ),
          Message(role: Role.user, parts: [TextPart(seed(userText))]),
          if (assistantText.isNotEmpty)
            Message(
              role: Role.assistant,
              parts: [TextPart(seed(assistantText))],
            ),
          const Message(role: Role.user, parts: [TextPart('Title:')]),
        ],
      ),
      cancel: cancel,
    )) {
      if (cancel?.isCancelled ?? false) return null;
      if (e is TextDelta) title += e.text;
      if (e is StreamError) {
        AppLog.error(logTag, 'session-model titling failed', e.error);
        return null;
      }
      if (e is StreamDone) break;
    }
  } catch (e, st) {
    if (cancel?.isCancelled ?? false) return null;
    // Best-effort: never disrupt the conversation, but log it so a broken
    // titler doesn't look like "titling just isn't very good".
    AppLog.error(logTag, 'session-model titling failed', e, st);
    return null;
  }
  if (cancel?.isCancelled ?? false) return null;
  title = title.trim().replaceAll('"', '').replaceAll('\n', ' ').trim();
  if (title.isEmpty) {
    AppLog.log(logTag, 'session-model titling produced no text');
    return null;
  }
  if (isNoTitleReply(title)) return null;
  // A SAFETY cap, not a layout one: fitting the title to a panel is `Text`'s
  // job at render time, for every script.
  if (title.characters.length > kSessionTitleSafetyCap) {
    title = title.characters.take(kSessionTitleSafetyCap).toString();
  }
  return title;
}
