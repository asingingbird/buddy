import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// A client that fails every capability request with one chosen error kind, so
/// a probe run can be inspected for what it claims to have MEASURED versus what
/// it merely defaulted.
///
/// `rateLimited` / `server` / `unknown` are the inconclusive kinds: `_accepts`
/// deliberately reads them as "assume the input was accepted" to avoid false
/// negatives on a flaky gateway. That fallback is the right VALUE, but it is a
/// guess — so the run must not report the field as probed.
class _AlwaysFailsAdapter extends APIClient {
  _AlwaysFailsAdapter(this.errorKind);

  final LlmErrorKind errorKind;

  @override
  ProviderKind get kind => ProviderKind.openai;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    yield StreamError(LlmError(errorKind, '503 upstream unavailable'));
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials c, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

/// Accepts everything, so every capability target reaches a real verdict.
class _AcceptsAllAdapter extends APIClient {
  @override
  ProviderKind get kind => ProviderKind.openai;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    yield const TextDelta('ok');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials c, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

const _creds = ProviderCredentials(apiKey: 'k', baseUrl: 'https://x');

void main() {
  group('ProbedCapabilities.probed reports only CONCLUSIVE measurements', () {
    for (final kind in [
      LlmErrorKind.rateLimited,
      LlmErrorKind.server,
      LlmErrorKind.unknown,
    ]) {
      test(
        'a ${kind.name} failure on every request leaves accept/reject targets '
        'out of `probed` even though the value defaults to true',
        () async {
          final r = await _AlwaysFailsAdapter(
            kind,
          ).probeCapabilities(_creds, 'm');

          // The VALUE stays optimistic on purpose (fewer false negatives on a
          // flaky gateway) — that behavior is unchanged.
          expect(r.vision, isTrue);
          expect(r.documents, isTrue);
          expect(r.tools, isTrue);
          expect(r.video, isTrue);
          expect(r.audioIn, isTrue);

          // But nothing was actually measured, so nothing may claim to be.
          expect(
            r.probed,
            isNot(contains(ProbeTarget.vision)),
            reason:
                'a ${kind.name} error is explicitly "inconclusive -> assumed '
                'yes"; recording it as probed would stamp a guess as a '
                'measurement',
          );
          expect(r.probed, isNot(contains(ProbeTarget.documents)));
          expect(r.probed, isNot(contains(ProbeTarget.tools)));
          expect(r.probed, isNot(contains(ProbeTarget.video)));
          expect(r.probed, isNot(contains(ProbeTarget.audio)));
        },
      );
    }

    test(
      'a tri-state target that comes back null is not reported as probed',
      () async {
        // The base APIClient cannot probe imageGen/imageEdit at all (returns
        // null), and this adapter never names a token cap, so maxOutput is 0 =
        // undetectable. None of the three were measured.
        final r = await _AcceptsAllAdapter().probeCapabilities(_creds, 'm');

        expect(r.imageGen, isNull);
        expect(r.imageEdit, isNull);
        expect(r.maxOutputTokens, 0);
        expect(
          r.probed,
          isNot(contains(ProbeTarget.imageGen)),
          reason: 'null means "could not determine", not "measured as false"',
        );
        expect(r.probed, isNot(contains(ProbeTarget.imageEdit)));
        expect(
          r.probed,
          isNot(contains(ProbeTarget.maxOutput)),
          reason: '0 means "no cap parsed", not "the cap is zero"',
        );
        // reasoning has no knob on the base client either.
        expect(r.reasoning, isNull);
        expect(r.probed, isNot(contains(ProbeTarget.reasoning)));
      },
    );

    test('targets that DID reach a verdict are reported as probed', () async {
      final r = await _AcceptsAllAdapter().probeCapabilities(_creds, 'm');

      expect(r.probed, contains(ProbeTarget.vision));
      expect(r.probed, contains(ProbeTarget.documents));
      expect(r.probed, contains(ProbeTarget.tools));
      expect(r.probed, contains(ProbeTarget.video));
      expect(r.probed, contains(ProbeTarget.audio));
    });

    test(
      'a single-target run with an inconclusive result reports an EMPTY probed '
      'set, not the requested target',
      () async {
        final r = await _AlwaysFailsAdapter(
          LlmErrorKind.server,
        ).probeCapabilities(_creds, 'm', only: ProbeTarget.vision);

        expect(r.vision, isTrue, reason: 'value still defaults optimistically');
        expect(
          r.probed,
          isEmpty,
          reason:
              'asking for one target does not make the answer a measurement — '
              'the per-row re-probe must not stamp probed provenance here',
        );
      },
    );

    test(
      'a single-target run that reaches a verdict reports exactly that target',
      () async {
        final r = await _AcceptsAllAdapter().probeCapabilities(
          _creds,
          'm',
          only: ProbeTarget.vision,
        );

        expect(r.probed, {ProbeTarget.vision});
      },
    );
  });
}
