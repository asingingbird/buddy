import 'dart:async';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fake client scripted to accept/reject specific input types and return a
/// max_tokens error message, so we can test APIClient.probeCapabilities without
/// a network. [supportsImageModality] mirrors GoogleGenAiAdapter's probeImageGen
/// override (the base default returns null).
class _ScriptedAdapter extends APIClient {
  _ScriptedAdapter({
    this.acceptVision = true,
    this.acceptDocs = true,
    this.acceptAudio = true,
    this.acceptVideo = true,
    this.maxTokensError,
    this.kind = ProviderKind.openai,
    this.imageModality, // null = inherit base (no imageGen probe)
    this.rejectVisionWith = 'image not supported',
    this.reasoningParam, // null = no reasoning knob (base behavior)
    this.rejectReasoningWith,
  });
  final bool acceptVision;
  final bool acceptDocs;
  final bool acceptAudio;
  final bool acceptVideo;
  final String? maxTokensError;

  /// null = base behavior (probeImageGen returns null); true/false = simulate a
  /// Google client that accepts/rejects the IMAGE modality.
  final bool? imageModality;
  final String rejectVisionWith;

  /// The reasoning param this fake "supports" (e.g. {'reasoning_effort':...}).
  /// null => reasoningProbeRaw returns null (not probeable).
  final Map<String, dynamic>? reasoningParam;

  /// If set, the reasoning probe yields this rejection message (param
  /// unsupported); otherwise the reasoning request is accepted.
  final String? rejectReasoningWith;

  @override
  final ProviderKind kind;

  @override
  Map<String, dynamic>? reasoningProbeRaw() => reasoningParam;

  @override
  Map<String, dynamic>? reasoningProbeRawForLevel(ReasoningEffort level) =>
      reasoningParam == null ? null : {'reasoning_effort': level.name};

  @override
  Future<bool?> probeImageGen(
    ProviderCredentials creds,
    String modelApiName,
  ) async {
    if (imageModality == null) return null;
    return imageModality;
  }

  @override
  Future<bool?> probeImageEdit(
    ProviderCredentials creds,
    String modelApiName, {
    bool? imageGen,
  }) async {
    if (imageModality == null) return null;
    return imageModality;
  }

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    final hasImage = req.messages.any(
      (m) => m.parts.any((p) => p is InlineImagePart),
    );
    final hasVideo = req.messages.any(
      (m) => m.parts.any(
        (p) => p is InlineFilePart && p.mime.startsWith('video/'),
      ),
    );
    final hasDoc = req.messages.any(
      (m) => m.parts.any(
        (p) => p is InlineFilePart && !p.mime.startsWith('video/'),
      ),
    );
    final hasAudio = req.messages.any(
      (m) => m.parts.any((p) => p is InlineAudioPart),
    );
    final isReasoningProbe =
        reasoningParam != null &&
        req.options.raw != null &&
        (reasoningParam!.keys.any(req.options.raw!.containsKey) ||
            req.options.raw!.containsKey('reasoning_effort'));

    if (isReasoningProbe) {
      if (rejectReasoningWith != null &&
          (req.options.raw!['reasoning_effort'] == 'minimal' ||
              !rejectReasoningWith!.contains('MINIMAL'))) {
        yield StreamError(
          LlmError(LlmErrorKind.badRequest, rejectReasoningWith!),
        );
        return;
      }
      yield const TextDelta('ok');
      yield const StreamDone(FinishReason.stop);
      return;
    }

    if (req.maxOutputTokens != null && req.maxOutputTokens! > 1000000) {
      // The over-large max_tokens probe.
      if (maxTokensError != null) {
        yield StreamError(LlmError(LlmErrorKind.badRequest, maxTokensError!));
        return;
      }
      yield const TextDelta('ok');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    if (hasImage && !acceptVision) {
      yield StreamError(LlmError(LlmErrorKind.badRequest, rejectVisionWith));
      return;
    }
    if (hasDoc && !acceptDocs) {
      yield const StreamError(
        LlmError(LlmErrorKind.badRequest, 'document not supported'),
      );
      return;
    }
    if (hasVideo && !acceptVideo) {
      yield const StreamError(
        LlmError(LlmErrorKind.badRequest, 'video input is not supported'),
      );
      return;
    }
    if (hasAudio && !acceptAudio) {
      yield const StreamError(
        LlmError(LlmErrorKind.badRequest, 'audio input is not supported'),
      );
      return;
    }
    yield const TextDelta('ok');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials c, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

/// Records the audio part the probe sends, so the payload can be inspected.
class _CapturingAdapter extends _ScriptedAdapter {
  _CapturingAdapter(this.onAudio);
  final void Function(InlineAudioPart) onAudio;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) {
    for (final m in req.messages) {
      for (final p in m.parts) {
        if (p is InlineAudioPart) onAudio(p);
      }
    }
    return super.streamChat(req, creds, cancelToken: cancelToken);
  }
}

/// Records the video part the probe sends.
class _CapturingVideoAdapter extends _ScriptedAdapter {
  _CapturingVideoAdapter(this.onVideo);
  final void Function(InlineFilePart) onVideo;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) {
    for (final m in req.messages) {
      for (final p in m.parts) {
        if (p is InlineFilePart && p.mime.startsWith('video/')) onVideo(p);
      }
    }
    return super.streamChat(req, creds, cancelToken: cancelToken);
  }
}

const _creds = ProviderCredentials(apiKey: 'k', baseUrl: 'https://x');

/// A client whose streamChat never yields and never closes — simulating a hung
/// connection/stream that the dio-level timeouts would normally catch in
/// production, but here verifies the per-probe [APIClient.probeTimeout] cap.
class _StallingAdapter extends APIClient {
  @override
  ProviderKind get kind => ProviderKind.openai;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) {
    // A stream backed by a Completer that never completes: it stays open
    // forever without emitting, exactly like a stalled SSE response.
    final never = Completer<LlmStreamEvent>();
    return Stream.fromFuture(never.future);
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials c, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

void main() {
  test('detects all caps when adapter accepts everything', () async {
    final r = await _ScriptedAdapter().probeCapabilities(_creds, 'm');
    expect(r.vision, isTrue);
    expect(r.documents, isTrue);
    expect(r.tools, isTrue);
  });

  test('reports each capability before probing it', () async {
    final client = _ScriptedAdapter();
    final progress = <ProbeTarget>[];

    await client.probeCapabilities(
      _creds,
      'model',
      onProgress: (event) {
        if (event is CapabilityProbeProgress &&
            event.completed.floor() == event.completed) {
          if (progress.isEmpty || progress.last != event.target) {
            progress.add(event.target);
          }
        }
      },
    );

    expect(progress, const [
      ProbeTarget.vision,
      ProbeTarget.documents,
      ProbeTarget.video,
      ProbeTarget.audio,
      ProbeTarget.reasoning,
      ProbeTarget.reasoningOutput,
      ProbeTarget.temperature,
      ProbeTarget.tools,
      ProbeTarget.imageGen,
      ProbeTarget.imageEdit,
      ProbeTarget.maxOutput,
    ]);
  });

  test('detects missing vision/docs when rejected', () async {
    final r = await _ScriptedAdapter(
      acceptVision: false,
      acceptDocs: false,
    ).probeCapabilities(_creds, 'm');
    expect(r.vision, isFalse);
    expect(r.documents, isFalse);
    expect(r.tools, isTrue);
  });

  group('video input', () {
    test('probed separately from documents', () async {
      // A model that reads a PDF very often cannot watch an mp4; the old
      // documents label claimed "PDF / text / video" while only a PDF was sent.
      final r = await _ScriptedAdapter(
        acceptVideo: false,
      ).probeCapabilities(_creds, 'm');

      expect(r.video, isFalse);
      expect(r.documents, isTrue, reason: 'documents must be unaffected');
    });

    test('a video-capable model is detected', () async {
      final r = await _ScriptedAdapter().probeCapabilities(_creds, 'm');
      expect(r.video, isTrue);
    });

    test('rejecting documents does not also reject video', () async {
      final r = await _ScriptedAdapter(
        acceptDocs: false,
      ).probeCapabilities(_creds, 'm');

      expect(r.documents, isFalse);
      expect(r.video, isTrue, reason: 'the two are independent');
    });

    test('the probe sends a REAL mp4, not an empty container', () async {
      // Vertex rejects a hand-assembled container with no media using the same
      // 400 shape as "cannot watch video" (verified), so the probe would report
      // false for every model.
      InlineFilePart? sent;
      await _CapturingVideoAdapter(
        (p) => sent = p,
      ).probeCapabilities(_creds, 'm');

      expect(sent, isNotNull);
      expect(sent!.mime, 'video/mp4');
      expect(
        sent!.bytes.length,
        greaterThan(500),
        reason: 'a structure-only mp4 has no media and is rejected',
      );
      // 'ftyp' at offset 4 is the ISO container signature.
      expect(String.fromCharCodes(sent!.bytes.sublist(4, 8)), 'ftyp');
    });
  });

  group('audio input', () {
    test('a model that accepts audio is detected', () async {
      // What gates the pronunciation model picker: a model that cannot hear is
      // useless there, and most chat models cannot.
      final r = await _ScriptedAdapter().probeCapabilities(_creds, 'm');
      expect(r.audioIn, isTrue);
    });

    test('a model that rejects audio is detected', () async {
      final r = await _ScriptedAdapter(
        acceptAudio: false,
      ).probeCapabilities(_creds, 'm');
      expect(r.audioIn, isFalse);
      // The other capabilities must be unaffected by the audio probe.
      expect(r.vision, isTrue);
      expect(r.tools, isTrue);
    });

    test('the probe sends a DECODABLE wav, not an empty blob', () async {
      // A malformed or zero-length blob is rejected for being undecodable,
      // which is not the same signal as "this model cannot hear" — the probe
      // would then report false for every model.
      InlineAudioPart? sent;
      await _CapturingAdapter((p) => sent = p).probeCapabilities(_creds, 'm');

      expect(sent, isNotNull, reason: 'no audio part was ever sent');
      final b = sent!.bytes;
      expect(b.length, greaterThan(44), reason: 'header only, no samples');
      expect(String.fromCharCodes(b.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(b.sublist(8, 12)), 'WAVE');
      expect(
        sent!.format,
        'wav',
        reason: 'OpenAI wants a bare format name, not a mime type',
      );
    });
  });

  test('a generic 400 (not naming the input type) counts as accepted', () async {
    // The gateway false-negative case: vision models behind a gateway
    // sometimes 400 for an unrelated reason. Such an error must NOT be read as
    // "vision unsupported" (aihub-ported accept/reject discipline).
    final r = await _ScriptedAdapter(
      rejectVisionWith: 'Bad request: temperature must be <= 2.0',
    ).probeCapabilities(_creds, 'm');
    expect(r.vision, isTrue);
  });

  test('litellm invalid_request_error alone does not mean no-vision', () async {
    // A litellm-wrapped 400 always contains "invalid_request_error" and may
    // echo "image"; that combination must NOT be read as unsupported vision.
    final r = await _ScriptedAdapter(
      rejectVisionWith:
          'litellm.BadRequestError: Vertex_ai_betaException - {"error":'
          '{"type":"invalid_request_error","message":"image bytes too small"}}',
    ).probeCapabilities(_creds, 'gemini-3.5-flash');
    expect(r.vision, isTrue);
  });

  test('parses max output tokens from a 400 message', () async {
    final r = await _ScriptedAdapter(
      maxTokensError: 'max_tokens: 100000000 > 16384',
    ).probeCapabilities(_creds, 'm');
    expect(r.maxOutputTokens, 16384);
  });

  test('parses max output from "supports at most N tokens" phrasing', () async {
    final r = await _ScriptedAdapter(
      maxTokensError:
          'This model supports at most 8192 completion tokens, but ...',
    ).probeCapabilities(_creds, 'm');
    expect(r.maxOutputTokens, 8192);
  });

  test('parses an exclusive range bound (subtracts 1)', () async {
    final r = await _ScriptedAdapter(
      maxTokensError:
          'max_tokens: the range is from 1 (inclusive) to 65537 (exclusive)',
    ).probeCapabilities(_creds, 'm');
    expect(r.maxOutputTokens, 65536);
  });

  test('max output unknown (0) when not in the error', () async {
    final r = await _ScriptedAdapter(
      maxTokensError: 'some unrelated error',
    ).probeCapabilities(_creds, 'm');
    expect(r.maxOutputTokens, 0);
  });

  test('imageGen/imageEdit null (undetermined) for the base path', () async {
    final r = await _ScriptedAdapter().probeCapabilities(_creds, 'm');
    expect(r.imageGen, isNull);
    expect(r.imageEdit, isNull);
  });

  test('imageGen + imageEdit true when the client accepts IMAGE', () async {
    final r = await _ScriptedAdapter(
      kind: ProviderKind.googleGenAI,
      imageModality: true,
    ).probeCapabilities(_creds, 'gemini-3-pro-image-preview');
    expect(r.imageGen, isTrue);
    expect(r.imageEdit, isTrue);
  });

  test('imageGen + imageEdit false when the client rejects IMAGE', () async {
    final r = await _ScriptedAdapter(
      kind: ProviderKind.googleGenAI,
      imageModality: false,
    ).probeCapabilities(_creds, 'gemini-2.5-pro');
    expect(r.imageGen, isFalse);
    expect(r.imageEdit, isFalse);
  });

  test('reasoning is null when the API type has no reasoning knob', () async {
    final r = await _ScriptedAdapter().probeCapabilities(_creds, 'm');
    expect(r.reasoning, isNull);
  });

  test('reasoning true when the reasoning param is accepted', () async {
    final r = await _ScriptedAdapter(
      reasoningParam: const {'reasoning_effort': 'high'},
    ).probeCapabilities(_creds, 'o3-mini');
    expect(r.reasoning, isTrue);
  });

  test('reasoning false when the param is rejected as unsupported', () async {
    final r = await _ScriptedAdapter(
      reasoningParam: const {'reasoning_effort': 'high'},
      rejectReasoningWith: "Unsupported parameter: 'reasoning_effort'",
    ).probeCapabilities(_creds, 'gpt-4o');
    expect(r.reasoning, isFalse);
  });

  test('reasoning probe records supported and unsupported levels', () async {
    final adapter = _ScriptedAdapter(
      reasoningParam: const {'reasoning_effort': 'high'},
      rejectReasoningWith:
          'Thinking level is unsupported: THINKING_LEVEL_MINIMAL',
    );
    final result = await adapter.probeCapabilities(
      _creds,
      'gateway/google/gemini-3.7-flash',
      only: ProbeTarget.reasoning,
    );
    expect(result.unsupportedReasoningLevels, [ReasoningEffort.minimal]);
    expect(
      result.supportedReasoningLevels,
      containsAll([
        ReasoningEffort.low,
        ReasoningEffort.medium,
        ReasoningEffort.high,
        ReasoningEffort.xhigh,
        ReasoningEffort.max,
      ]),
    );
  });

  test('reasoning output requires an actual reasoning delta', () async {
    final adapter = _ScriptedAdapter(
      reasoningParam: const {'reasoning_effort': 'high'},
    );
    final result = await adapter.probeCapabilities(
      _creds,
      'model',
      only: ProbeTarget.reasoningOutput,
    );
    expect(result.reasoningOutput, isFalse);
  });

  test(
    'reasoning remains unmeasured on a generic 400 not naming the param',
    () async {
      final r = await _ScriptedAdapter(
        reasoningParam: const {'reasoning_effort': 'high'},
        rejectReasoningWith: 'Bad request: temperature out of range',
      ).probeCapabilities(_creds, 'some-model');
      expect(r.reasoning, isNull);
      expect(r.measured(ProbeTarget.reasoning), isFalse);
    },
  );

  test('a stalled stream is bounded by the per-probe cap, not hung forever', () {
    // Regression: bare Dio() had no timeouts, so a stalled stream made the
    // "Auto-detect" probe spin indefinitely. The per-probe cap must surface a
    // timeout/undetermined result within probeTimeout instead of never
    // returning. fakeAsync advances virtual time so the real 180s cap fires
    // without the test actually waiting.
    fakeAsync((async) {
      ProbedCapabilities? result;
      Object? error;
      unawaited(() async {
        try {
          result = await _StallingAdapter().probeCapabilities(
            _creds,
            'hung-model',
          );
        } catch (e) {
          error = e;
        }
      }());

      // Before the cap elapses: still pending (proves it does wait, not race).
      async.elapse(APIClient.standardProbeTimeout - const Duration(seconds: 1));
      expect(
        result,
        isNull,
        reason: 'probe should still be waiting before the cap',
      );
      expect(error, isNull);

      // Drive virtual time well past every sequential probe's cap.
      async.elapse(APIClient.standardProbeTimeout * 8);
      async.flushTimers();

      // The first (vision) probe's timeout surfaces as an LlmError(timeout) per
      // the _cappedAccepts contract — the sequence terminates rather than hangs.
      expect(error, isA<LlmError>());
      expect((error! as LlmError).kind, LlmErrorKind.timeout);
    });
  });
}
