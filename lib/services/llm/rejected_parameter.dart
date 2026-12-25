import '../../domain/llm/llm.dart';

bool rejectsOptionalParameter(LlmError error, String parameter) {
  if (error.kind != LlmErrorKind.badRequest) return false;
  final message = error.message.toLowerCase();
  // Claude's thinking-off refusal supplies a replacement rather than using
  // the usual unsupported/invalid wording.
  if (parameter == 'thinking' &&
      message.contains('to turn thinking off on this model') &&
      message.contains('instead of') &&
      message.contains('"disabled"')) {
    return true;
  }
  return message.contains(parameter) &&
      const [
        'unsupported',
        'not supported',
        'does not support',
        'not allowed',
        'only the default',
        'invalid value',
        'deprecated',
        'no longer supported',
      ].any(message.contains);
}

/// Whether [error] refuses the reasoning summary the request asked for.
/// OpenAI answers `reasoning.summary` with a 400 for an organization it has
/// not verified ("Your organization must be verified to generate reasoning
/// summaries", param `reasoning.summary`; its reasoning guide: "Before using
/// summarizers with our latest reasoning models, you may need to complete
/// organization verification"), in words [rejectsOptionalParameter] does not
/// take, and names the parameter when a model takes another value (LLM-55).
bool rejectsReasoningSummary(LlmError error) {
  if (error.kind != LlmErrorKind.badRequest) return false;
  final message = error.message.toLowerCase();
  return message.contains('reasoning summar') ||
      message.contains('reasoning.summary');
}

/// Whether a refusal names organization or account verification: OpenAI's
/// "Your organization must be verified to …" (to generate reasoning
/// summaries, to stream a model, to use one), or an account the provider
/// must verify first. Draw reads it as a model-access refusal (REG-107), and
/// Chat, Test connection and the tools say Draw's sentence for a 400 or 403
/// that names it, pointing at the provider account (owner, 2026-11-30,
/// LLM-55 A).
bool namesAccountVerification(String text) => RegExp(
  r'(?:organi[sz]ation|account).{0,35}verif',
  caseSensitive: false,
).hasMatch(text);
