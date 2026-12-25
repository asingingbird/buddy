import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// A provider that rejects an optional parameter gets asked again without it.
///
/// Providers disagree about which tuning knobs they accept, and the set changes
/// between versions of the SAME model family — one Gemini release dropped the
/// `reasoning_effort: minimal` its predecessor accepted, and answers it with a
/// 400 rather than ignoring it, so every request sent at that level failed
/// outright.
///
/// Keeping a table of "this model rejects that value" does not scale: it needs
/// maintaining for every provider and every version, and it is wrong the day a
/// new model ships. The provider already says what it could not accept, so we
/// read that and retry — which works for parameters we have never heard of, on
/// providers that did not exist when this was written.
void main() {
  const req = LlmRequest(
    messages: [],
    modelApiName: 'any-model',
    temperature: 0.7,
    reasoning: ReasoningEffort.minimal,
  );

  LlmRequest? retry(
    String message, {
    LlmErrorKind kind = LlmErrorKind.badRequest,
  }) => LlmService.withoutRejectedParam(req, LlmError(kind, message));

  test(
    'a rejected thinking level drops reasoning, keeping everything else',
    () {
      // The real message, from a real provider.
      final r = retry('Thinking level is unsupported: THINKING_LEVEL_MINIMAL')!;

      expect(r.reasoning, isNull);
      expect(r.temperature, 0.7, reason: 'only the rejected knob is dropped');
      expect(r.modelApiName, 'any-model');
    },
  );

  test('a rejected temperature drops temperature', () {
    final r = retry("This model does not support 'temperature'")!;

    expect(r.temperature, isNull);
    expect(r.reasoning, ReasoningEffort.minimal);
  });

  test('a deprecated temperature drops temperature', () {
    // Anthropic's answer for its newest models, which retire sampling knobs.
    final r = retry('`temperature` is deprecated for this model.')!;

    expect(r.temperature, isNull);
    expect(r.reasoning, ReasoningEffort.minimal);
    expect(
      LlmService.rejectedParameter(
        req,
        const LlmError(
          LlmErrorKind.badRequest,
          '`temperature` is deprecated for this model.',
        ),
      ),
      'temperature',
      reason: 'learned, so the next turn does not send it at all',
    );
  });

  test('classifies the rejected optional parameter for learning', () {
    expect(
      LlmService.rejectedParameter(
        req,
        const LlmError(
          LlmErrorKind.badRequest,
          'reasoning_effort is unsupported',
        ),
      ),
      'reasoning',
    );
  });

  test(
    'parameter rejection mentioning allowed values is not value-specific',
    () {
      const error = LlmError(
        LlmErrorKind.badRequest,
        'reasoning_effort is unsupported; allowed values vary by model',
      );
      expect(LlmService.rejectedParameter(req, error), 'reasoning');
      expect(LlmService.rejectsReasoningValue(error.message), isFalse);
    },
  );

  test('any provider wording works, not one vendor phrasing', () {
    // Every backend words this differently; matching one of them would fix a
    // single provider and leave the rest broken.
    for (final m in [
      'reasoning_effort is unsupported',
      'effort: not supported for this model',
      'does not support reasoning',
      'reasoning effort not allowed',
      'only the default reasoning value is accepted',
      'invalid value for reasoning_effort',
    ]) {
      expect(retry(m)?.reasoning, isNull, reason: m);
    }
  });

  test('a rejection naming nothing we sent is left alone', () {
    // Retrying blind would drop a parameter for an unrelated failure and hide
    // the real error behind a second, differently-broken request.
    expect(retry('unsupported file type: video/avi'), isNull);
    expect(retry('model is unsupported in this region'), isNull);
  });

  test('a parameter we did not send is not "dropped"', () {
    const bare = LlmRequest(messages: [], modelApiName: 'm');

    expect(
      LlmService.withoutRejectedParam(
        bare,
        const LlmError(LlmErrorKind.badRequest, 'reasoning unsupported'),
      ),
      isNull,
      reason: 'there is nothing to retry without',
    );
  });

  test('only a badRequest triggers a retry', () {
    // A rate limit or an auth failure will not be fixed by sending less.
    for (final k in [
      LlmErrorKind.rateLimited,
      LlmErrorKind.authInvalid,
      LlmErrorKind.network,
      LlmErrorKind.contextLengthExceeded,
    ]) {
      expect(retry('reasoning is unsupported', kind: k), isNull, reason: '$k');
    }
  });

  test('a plain failure is not treated as a rejected parameter', () {
    expect(retry('internal server error'), isNull);
  });

  // LLM-55: OpenAI's refusal for an organization it has not verified names
  // no rejection word, and one naming `reasoning.summary` with one must not
  // drop the effort and keep the summary.
  for (final message in [
    'Your organization must be verified to generate reasoning summaries. '
        'Please go to: https://platform.openai.com/settings/organization/'
        'general and click on Verify Organization.',
    "Unsupported value: 'reasoning.summary' does not support 'auto' with "
        'this model.',
  ]) {
    test('a refused reasoning summary drops only the summary: $message', () {
      final error = LlmError(LlmErrorKind.badRequest, message);
      final r = LlmService.withoutRejectedParam(req, error)!;

      expect(r.reasoningSummary, isFalse);
      expect(r.reasoning, ReasoningEffort.minimal);
      expect(r.reasoningEnabled, isTrue);
      expect(r.temperature, 0.7);
      expect(
        LlmService.rejectedParameter(req, error),
        LlmService.reasoningSummaryParameter,
      );
    });
  }
}
