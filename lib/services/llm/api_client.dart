import 'dart:async';
import 'dart:convert';
import 'dart:io' show TlsException;
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../core/remote_endpoint.dart';
import '../../domain/llm/llm.dart';
import '../network/proxy_tunnel.dart';
import 'reasoning_profile.dart';
import 'rejected_parameter.dart';

class FailedProviderProbe extends ProviderProbeResult {
  const FailedProviderProbe(this.error) : super(ok: false);
  final LlmError error;
  @override
  String get message => error.message;
}

/// Credentials were accepted, but their scope cannot perform this check.
class LimitedProviderProbe extends ProviderProbeResult {
  const LimitedProviderProbe() : super(ok: true);
}

/// Default network timeouts for every provider call. Without these, dio waits
/// forever, so a stalled connection or a hung stream makes the UI (e.g. the
/// "Auto-detect" capability probe) spin indefinitely instead of surfacing a
/// [LlmErrorKind.timeout]. The error mappers in each adapter already translate
/// the connect/send/receive timeout exceptions — they just never fired while
/// the timeouts were null.
///
/// [receiveTimeout] is the gap allowed *between* received data events, not the
/// total time of a streamed response (dio resets it on every chunk). So a
/// reasoning model that keeps emitting tokens never trips it; only a genuinely
/// stalled stream does. The values are deliberately generous so slow-but-alive
/// models (long "thinking" before the first token) are not cut off.
const llmConnectTimeout = Duration(seconds: 30);
const llmSendTimeout = Duration(seconds: 60);
const llmReceiveTimeout = Duration(seconds: 300);

/// Builds the [Dio] every adapter uses by default, with the [llmConnectTimeout]
/// / [llmSendTimeout] / [llmReceiveTimeout] applied. Adapters accept an injected
/// [Dio] for tests; this is only the production default.
Dio buildLlmDio() => Dio(
  BaseOptions(
    connectTimeout: llmConnectTimeout,
    sendTimeout: llmSendTimeout,
    receiveTimeout: llmReceiveTimeout,
    // Never forward BYO credentials to a redirect destination.
    followRedirects: false,
  ),
);

/// Validates the saved address only when it reaches an LLM transport. Security
/// refusals keep their own type; syntax failures share the provider remedy.
/// [schemes] are the transports the caller can dial; [withKey] is whether
/// the request carries the provider's API key (a key-less provider on the
/// local network may use plain HTTP, [requireSafeRemoteEndpoint]).
String requireLlmBaseUrl(
  String raw, {
  Set<String> schemes = const {'http', 'https'},
  required bool withKey,
}) {
  try {
    final safe = requireConfiguredRemoteEndpoint(raw, withKey: withKey);
    final uri = Uri.parse(safe);
    if (!schemes.contains(uri.scheme) || uri.host.isEmpty) {
      throw const FormatException('Use an absolute address with a host.');
    }
    return safe;
  } on EndpointSecurityException {
    rethrow;
  } on FormatException catch (error) {
    throw LlmError(
      LlmErrorKind.badRequest,
      'Invalid Base URL: ${error.message}',
      providerCode: 'invalid_base_url',
    );
  }
}

/// Speech rows may name a WebSocket origin, which calls and dictation dial;
/// their HTTP routes use it as given or take only its host.
const httpAndWebSocketSchemes = {'http', 'https', 'ws', 'wss'};

/// The [LlmError.providerCode] of a request the user's proxy couldn't make
/// starts with this; the rest is the [ProxyFailureKind]'s name, and the
/// error's message is the proxy's `host:port`.
const proxyErrorCodePrefix = 'proxy_';

/// A request the user's proxy (Settings › Network) couldn't make, as the
/// [LlmError] the error presenter names the proxy from, or null for any
/// other failure. Mappers ask it first: the proxy, not the provider, failed.
LlmError? proxyLlmError(Object? error) {
  final proxy = proxyExceptionIn(error);
  return proxy == null ? null : llmErrorForProxy(proxy);
}

LlmError llmErrorForProxy(ProxyException proxy) => LlmError(
  LlmErrorKind.network,
  proxy.proxy,
  providerCode: '$proxyErrorCodePrefix${proxy.kind.name}',
);

/// The [LlmError.providerCode] of a request whose TLS handshake failed on
/// the server's certificate ([untrustedCertificateError]).
const untrustedCertificateCode = 'untrusted_certificate';

/// Whether [error] is a TLS handshake that failed on the server's
/// certificate: one this device doesn't trust (a self-signed server on the
/// local network, a network or antivirus that inspects https, a portal
/// answering on 443), or one expired or made out to another name. Dio files
/// it as `unknown` around the [TlsException] (a HandshakeException), whose
/// OS error names CERTIFICATE_VERIFY_FAILED, or as `badCertificate` when a
/// certificate callback refused it. Any other TLS failure (https to a plain
/// HTTP server, a handshake cut off) is not the certificate's.
bool isUntrustedCertificate(Object? error) => switch (error) {
  DioException(type: DioExceptionType.badCertificate) => true,
  DioException(error: final cause) => isUntrustedCertificate(cause),
  TlsException(:final osError, :final message) =>
    '${osError?.message} $message'.contains('CERTIFICATE_VERIFY_FAILED'),
  _ => false,
};

/// A request that failed on the server's certificate, as the [LlmError] the
/// error presenter names the certificate from, "The server's security
/// certificate isn't trusted on this device." (owner, 2026-11-30, LLM-58.1
/// A), or null for any other failure. Mappers ask it after the proxy and a
/// redirect: retrying can't help, so its kind stays [LlmErrorKind.unknown].
LlmError? untrustedCertificateError(Object? error) =>
    isUntrustedCertificate(error)
    ? const LlmError(
        LlmErrorKind.unknown,
        'untrusted certificate',
        providerCode: untrustedCertificateCode,
      )
    : null;

/// The [LlmError.providerCode] of a 2xx answer that is a web page, not the
/// provider's API ([webPageAnswer]).
const baseUrlWebPageCode = 'base_url_web_page';

/// A 2xx answer that is a web page, not the provider's API (a Base URL that
/// names a self-hosted chat UI's page, or a site that answers every path
/// with its page), read from its content type before anything is parsed, so
/// Test connection and a reply say "This address answered with a web page,
/// not the provider's API. Check the Base URL." (owner, 2026-11-30, LLM-58.2
/// A); null for any other answer. The page itself is never read: a streamed
/// one's connection is let go.
LlmError? webPageAnswer(Response<Object?> response) {
  final type = response.headers.value(Headers.contentTypeHeader);
  final media = type?.split(';').first.trim().toLowerCase();
  if (media != 'text/html' && media != 'application/xhtml+xml') return null;
  if (response.data case final ResponseBody page) {
    page.stream.listen(null).cancel().ignore();
  }
  return LlmError(
    LlmErrorKind.badRequest,
    'web page',
    httpStatus: response.statusCode,
    providerCode: baseUrlWebPageCode,
  );
}

/// A redirect is a connection failure, never consent to send keys elsewhere.
/// Only the destination origin crosses into UI/logs, not a token-bearing URL.
LlmError? providerRedirectError(DioException error) {
  final status = error.response?.statusCode;
  if (status == null || status < 300 || status >= 400) return null;
  final address = redirectOrigin(
    error.requestOptions.uri,
    error.response?.headers.value('location'),
  );
  return LlmError(
    LlmErrorKind.network,
    address,
    httpStatus: status,
    providerCode: address.isEmpty ? null : 'endpoint_redirect',
  );
}

/// The origin a refused redirect from [request] names, never its path or
/// query; empty when the response gave no readable `Location`.
String redirectOrigin(Uri request, String? location) {
  final target = location == null ? null : Uri.tryParse(location);
  final resolved = target == null ? null : request.resolveUri(target);
  return resolved == null
      ? ''
      : Uri(
          scheme: resolved.scheme,
          host: resolved.host,
          port: resolved.hasPort ? resolved.port : null,
        ).toString();
}

/// Result of a real capability probe.
class ProbedCapabilities {
  const ProbedCapabilities({
    required this.vision,
    required this.documents,
    required this.tools,
    this.video = false,
    this.audioIn = false,
    this.imageGen,
    this.imageEdit,
    this.reasoning,
    this.reasoningOutput,
    this.supportedReasoningLevels = const [],
    this.unsupportedReasoningLevels = const [],
    this.temperature,
    this.maxOutputTokens = 0,
    this.errors = const [],
    this.probed = const {},
  });

  /// Which capabilities this run actually MEASURED — i.e. reached a real
  /// verdict for, by the provider accepting or explicitly rejecting the probe.
  ///
  /// A target is absent when the run could not determine it, even though the
  /// corresponding field still carries a usable value:
  ///
  ///  * an accept/reject probe with a generic bad request, content filter,
  ///    rate limit, server or unknown error falls back to `true`, so a gateway
  ///    does not turn a vision model into a text-only one) — a guess, not a
  ///    measurement;
  ///  * a tri-state probe (`imageGen`, `imageEdit`, `reasoning`,
  ///    `reasoningOutput`, `temperature`) that came back null;
  ///  * [maxOutputTokens] left at 0, meaning no cap could be parsed.
  ///
  /// Callers must treat a field outside this set as "keep whatever the model
  /// already had" and must NOT record probed provenance for it — that is what
  /// makes both a single-capability re-probe and the provenance trail honest.
  final Set<ProbeTarget> probed;
  final bool vision;
  final bool documents;

  /// Whether the model accepts VIDEO input. Separate from [documents]: probed
  /// with a real mp4, because reading a PDF and watching a video are different
  /// capabilities and most models have only the first.
  final bool video;
  final bool tools;

  /// Whether the model accepts AUDIO input. Gates the pronunciation-assessment
  /// model picker: a model that cannot hear is useless there, and most chat
  /// models cannot.
  final bool audioIn;

  /// Tri-state: true/false when the probe could determine it, null when this
  /// API type can't cheaply probe image generation (caller keeps the
  /// name-heuristic value).
  final bool? imageGen;

  /// Tri-state like [imageGen], for image *editing* (image-in → image-out, the
  /// /images/edits endpoint).
  final bool? imageEdit;

  /// Tri-state like [imageGen]: true/false when the reasoning-control shape was
  /// accepted/rejected, null when inconclusive (caller keeps the heuristic).
  final bool? reasoning;
  final bool? reasoningOutput;
  final List<ReasoningEffort> supportedReasoningLevels;
  final List<ReasoningEffort> unsupportedReasoningLevels;

  /// Tri-state: whether the model accepted a custom `temperature`. Many
  /// gateways silently accept it (→ true); a strict backend that rejects it on
  /// reasoning models yields false. null = inconclusive.
  final bool? temperature;
  final int maxOutputTokens; // 0 = could not detect
  final List<String> errors; // human-readable notes per failed probe

  /// Whether this run reached a real verdict for [target] — see [probed].
  ///
  /// Every caller that writes a probe result onto a model must gate on this:
  /// the field's value is populated either way, so reading it unconditionally
  /// silently replaces a user's setting (and its provenance) with this run's
  /// optimistic default.
  bool measured(ProbeTarget target) => probed.contains(target);
}

class ReasoningLevelProbe {
  const ReasoningLevelProbe({
    required this.parameterSupported,
    required this.supported,
    required this.unsupported,
  });
  final bool parameterSupported;
  final List<ReasoningEffort> supported;
  final List<ReasoningEffort> unsupported;
}

/// Input type a capability probe is checking, so a rejection can be matched to
/// the specific "X not supported" phrasing.
enum ProbeInput { vision, documents, tools, audio, video }

/// One accept/reject probe's outcome: the [accepted] verdict plus whether the
/// provider's response settled the question (or a documented native limitation).
///
/// [conclusive] is false when the request failed for a reason that says nothing
/// about the capability (including generic bad requests and content filters). [accepted] is
/// still `true` there — an optimistic default beats mislabelling a working
/// vision model as text-only — but the caller must not present that guess as a
/// measurement.
class _AcceptVerdict {
  const _AcceptVerdict(this.accepted, {required this.conclusive});

  const _AcceptVerdict.measured(this.accepted) : conclusive = true;

  /// Inconclusive: keep the optimistic value, claim nothing.
  static const _AcceptVerdict undetermined = _AcceptVerdict(
    true,
    conclusive: false,
  );

  final bool accepted;
  final bool conclusive;
}

/// Which capability a probe run should measure.
///
/// A full run is eight requests, and usually only one flag is in doubt — so the
/// UI offers a per-row re-probe alongside the all-at-once button.
enum ProbeTarget {
  vision,
  documents,
  video,
  audio,
  reasoning,
  temperature,
  reasoningOutput,
  tools,
  imageGen,
  imageEdit,
  maxOutput,
}

sealed class ProbeProgress {
  const ProbeProgress();
}

class CapabilityProbeProgress extends ProbeProgress {
  const CapabilityProbeProgress(this.target, this.completed, this.total);
  final ProbeTarget target;
  final double completed;
  final int total;
}

class ReasoningLevelProbeProgress extends ProbeProgress {
  const ReasoningLevelProbeProgress(this.level, this.completed, this.total);
  final ReasoningEffort level;
  final double completed;
  final int total;
}

/// One vendor's wire protocol AND its capability-detection strategy, behind a
/// single interface. Callers (LlmService, providers controller) treat every
/// provider as "one API": they never branch on [ProviderKind] — they hold an
/// [APIClient] and call it. The only place a kind maps to a concrete client is
/// the single factory that constructs them.
///
/// Chat methods ([streamChat], [complete], [probe]) are abstract per vendor.
/// Capability probing is provided by [APIClient] itself (shared accept/reject +
/// max-output parsing); a vendor overrides only what genuinely differs — e.g.
/// Google overrides [probeImageGen] to use the IMAGE response modality, while
/// the others inherit the default (null → not cheaply probeable here).
abstract class APIClient {
  APIClient();

  static final _probeCancelKey = Object();
  CancelToken get probeRequestCancelToken =>
      Zone.current[_probeCancelKey] as CancelToken? ?? CancelToken();

  CancelToken _newProbeRequestToken() {
    final token = CancelToken();
    final owner = Zone.current[_probeCancelKey] as CancelToken?;
    if (owner != null) {
      if (owner.isCancelled) token.cancel();
      owner.whenCancel.then((error) => token.cancel(error));
    }
    return token;
  }

  ProviderKind get kind;

  /// Whether text attachments should stay file inputs rather than prompt text.
  bool preservesTextFileAttachments(String modelApiName) => false;

  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  });

  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  });

  // ---- Capability probing (shared; dispatched via the same client) ---------

  // A valid 16x16 opaque RGB PNG. Must be a *real, decodable* image: strict
  // vision backends (e.g. Gemini via Vertex) reject a 1x1 or malformed PNG with
  // "Failed to decode image data", which is NOT a "vision unsupported" signal —
  // using a decodable image lets a vision model actually accept the probe (a
  // true positive) instead of relying on negative-matching the error text.
  static final Uint8List _probePng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
  );

  // Minimal valid one-page PDF.
  static final Uint8List _tinyPdf = Uint8List.fromList(
    utf8.encode(
      '%PDF-1.1\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n'
      '2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n'
      '3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 100 100]>>endobj\n'
      'trailer<</Root 1 0 R>>\n%%EOF',
    ),
  );

  // A tiny but VALID wav: 44-byte RIFF header + 1600 samples (0.1s) of 16kHz
  // mono silence. Real audio backends decode the header, so a malformed or
  // zero-length blob would be rejected for being undecodable — which is not the
  // same signal as "this model cannot hear" and would make the probe lie.
  static final Uint8List _probeWav = _buildProbeWav();

  static Uint8List _buildProbeWav() {
    const samples = 1600; // 0.1s at 16kHz
    const dataLen = samples * 2;
    final b = BytesBuilder();
    void str(String v) => b.add(utf8.encode(v));
    void u32(int v) =>
        b.add([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);
    void u16(int v) => b.add([v & 0xff, (v >> 8) & 0xff]);
    str('RIFF');
    u32(36 + dataLen);
    str('WAVE');
    str('fmt ');
    u32(16);
    u16(1); // PCM
    u16(1); // mono
    u32(16000);
    u32(16000 * 2);
    u16(2);
    u16(16);
    str('data');
    u32(dataLen);
    b.add(Uint8List(dataLen)); // silence
    return b.toBytes();
  }

  // A REAL 0.6s H.264 mp4 (64x64, 6 frames), 1060 bytes, produced with
  // AVFoundation. A hand-assembled container with no media in it is rejected by
  // Vertex with "Request contains an invalid argument" — verified — which is the
  // same 400 shape as "this model can't watch video", so the probe would report
  // false for everything. Confirmed accepted (HTTP 200) by gemini-3.6-flash.
  static final Uint8List _probeMp4 = base64Decode(
    'AAAAHGZ0eXBtcDQyAAAAAWlzb21tcDQxbXA0MgAAAAFtZGF0AAAAAAAAAPAAAAA7BgUyR1ZK3FxM'
    'Qz+U78URPNFDqAEAAAMAAQMAAAMAAQIAAeYACwAAAwAAAwAAAwA8DAOJKAEN/////4AAAAAxJbgg'
    'H4AuSqwRNmYXSACJwyG5akafRwrPDoFqVCtjHBP+QvRWhyAAGk1PzfAEsEedgAAAABEh4RBfAoAv'
    'QrFXFN4ACQ7CtgAAABEhqIKEv0lLBV6Lr6YAAnQS8gAAABEBqMGP/1MMYpw6NiqACkmiKAAAABEB'
    'qMOL/0zRYL/Qy0CACQ2rvAAAABQh4xWiIn8AkcxCiD2aBhiAC5sNPgAAAxhtb292AAAAbG12aGQA'
    'AAAA5qDkjOag5IwAAAJYAAABaAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAA'
    'AAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACpHRyYWsAAABcdGto'
    'ZAAAAAHmoOSM5qDkjAAAAAEAAAAAAAABaAAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAA'
    'AAEAAAAAAAAAAAAAAAAAAEAAAAAAQAAAAEAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAAWgA'
    'AAB4AAEAAAAAAhxtZGlhAAAAIG1kaGQAAAAA5qDkjOag5IwAAAJYAAABaFXEAAAAAAAxaGRscgAA'
    'AAAAAAAAdmlkZQAAAAAAAAAAAAAAAENvcmUgTWVkaWEgVmlkZW8AAAABw21pbmYAAAAUdm1oZAAA'
    'AAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAYNzdGJsAAAA'
    'oXN0c2QAAAAAAAAAAQAAAJFhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAEAAQABIAAAASAAA'
    'AAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGP//AAAAJ2F2Y0MBZAAL/+EA'
    'DCdkAAusVlDDeBBhFAEABCjuPLD9+PgAAAAACmZpZWwBAAAAAApjaHJtAAAAAAAYc3R0cwAAAAAA'
    'AAABAAAABgAAADwAAABAY3R0cwAAAAAAAAAGAAAAAQAAAHgAAAABAAABLAAAAAEAAAB4AAAAAQAA'
    'AAAAAAABAAAAPAAAAAEAAAB4AAAAFHN0c3MAAAAAAAAAAQAAAAEAAAASc2R0cAAAAAAgEBAYGBAA'
    'AAAcc3RzYwAAAAAAAAABAAAAAQAAAAYAAAABAAAALHN0c3oAAAAAAAAAAAAAAAYAAAB0AAAAFQAA'
    'ABUAAAAVAAAAFQAAABgAAAAUc3RjbwAAAAAAAAABAAAALA==',
  );

  /// Probes a model's real capabilities by sending **minimal** test requests
  /// through this client and observing what is accepted. Costs a few tokens.
  /// Throws [LlmError] on auth/network failure so the caller can surface it.
  ///
  /// Every individual probe is additionally bounded by [probeTimeout] so the
  /// whole sequence (and therefore the UI "Auto-detect" spinner) can never hang
  /// indefinitely — even if a backend's streamChat never terminates for a
  /// non-network reason. The dio-level timeouts ([llmReceiveTimeout] etc.) catch
  /// stalled connections; this is the belt-and-suspenders upper bound on top.
  ///
  /// [only] restricts the run to a single capability, so the UI can offer a
  /// per-row re-probe: a full sequence is eight requests and takes a while, and
  /// usually only one flag is in doubt. Fields outside [only] come back at their
  /// defaults and MUST be ignored by the caller — and so must a requested field
  /// the run could not settle. [ProbedCapabilities.probed] lists exactly the
  /// targets that reached a real verdict; see its doc for what "could not
  /// settle" covers.
  Future<ProbedCapabilities> probeCapabilities(
    ProviderCredentials creds,
    String modelApiName, {
    ProbeTarget? only,
    void Function(ProbeProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) => runZoned(
    () => _probeCapabilities(
      creds,
      modelApiName,
      only: only,
      onProgress: onProgress,
      cancelToken: cancelToken,
    ),
    zoneValues: {_probeCancelKey: cancelToken ?? CancelToken()},
  );

  Future<ProbedCapabilities> _probeCapabilities(
    ProviderCredentials creds,
    String modelApiName, {
    ProbeTarget? only,
    void Function(ProbeProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final notes = <String>[];
    const fullProbeOrder = [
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
    ];
    final targets = only == null ? fullProbeOrder : [only];
    // Populated only by a target that reached a real verdict — see
    // [ProbedCapabilities.probed].
    final measured = <ProbeTarget>{};
    var completed = 0;
    bool wants(ProbeTarget t) => only == null || only == t;
    Future<T> step<T>(ProbeTarget target, Future<T> Function() run) async {
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.cancel,
        );
      }
      onProgress?.call(
        CapabilityProbeProgress(target, completed.toDouble(), targets.length),
      );
      final result = await run();
      if (probeRequestCancelToken.cancelError case final error?) throw error;
      completed++;
      onProgress?.call(
        CapabilityProbeProgress(target, completed.toDouble(), targets.length),
      );
      return result;
    }

    // The five accept/reject probes map 1:1 onto a [ProbeInput], so this runs
    // one of them end to end: skip when out of scope, record the target in
    // [measured] only for conclusive responses or documented native limitations, and
    // return the (possibly optimistic) verdict either way.
    Future<bool> acceptProbe(ProbeInput input, LlmRequest request) async {
      final target = switch (input) {
        ProbeInput.vision => ProbeTarget.vision,
        ProbeInput.documents => ProbeTarget.documents,
        ProbeInput.video => ProbeTarget.video,
        ProbeInput.audio => ProbeTarget.audio,
        ProbeInput.tools => ProbeTarget.tools,
      };
      if (!wants(target)) return false;
      // Native Claude accepts text/images/documents, not audio or video:
      // https://platform.claude.com/docs/en/api/messages/create
      if (kind == ProviderKind.anthropic &&
          (input == ProbeInput.audio || input == ProbeInput.video)) {
        await step(target, () async => false);
        measured.add(target);
        return false;
      }
      final verdict = await step(
        target,
        () => _cappedAccepts(creds, request, probeInput: input, notes: notes),
      );
      if (verdict.conclusive) measured.add(target);
      return verdict.accepted;
    }

    final vision = await acceptProbe(
      ProbeInput.vision,
      LlmRequest(
        modelApiName: modelApiName,
        maxOutputTokens: 8,
        messages: [
          Message(
            role: Role.user,
            parts: [
              const TextPart('Reply with just: ok'),
              InlineImagePart(_probePng, 'image/png'),
            ],
          ),
        ],
      ),
    );

    final documents = await acceptProbe(
      ProbeInput.documents,
      LlmRequest(
        modelApiName: modelApiName,
        maxOutputTokens: 8,
        messages: [
          Message(
            role: Role.user,
            parts: [
              const TextPart('Reply with just: ok'),
              InlineFilePart(_tinyPdf, 'application/pdf', 'probe.pdf'),
            ],
          ),
        ],
      ),
    );

    // VIDEO input, probed separately from documents because they are different
    // capabilities: a model that reads a PDF very often cannot watch an mp4.
    // The documents label used to claim "PDF / text / video" while only a PDF
    // was ever sent.
    final video = await acceptProbe(
      ProbeInput.video,
      LlmRequest(
        modelApiName: modelApiName,
        maxOutputTokens: 8,
        messages: [
          Message(
            role: Role.user,
            parts: [
              const TextPart('Reply with just: ok'),
              InlineFilePart(_probeMp4, 'video/mp4', 'probe.mp4'),
            ],
          ),
        ],
      ),
    );

    // Audio INPUT: can this model hear? Needed for pronunciation assessment,
    // where the learner's recording is the whole input. Most chat models reject
    // it, so this is what keeps them out of the pronunciation model picker.
    final audioIn = await acceptProbe(
      ProbeInput.audio,
      LlmRequest(
        modelApiName: modelApiName,
        maxOutputTokens: 8,
        messages: [
          Message(
            role: Role.user,
            parts: [
              const TextPart('Reply with just: ok'),
              InlineAudioPart(_probeWav, 'audio/wav'),
            ],
          ),
        ],
      ),
    );

    final reasoningLevels = !wants(ProbeTarget.reasoning)
        ? null
        : await step(
            ProbeTarget.reasoning,
            () => probeReasoningLevels(
              creds,
              modelApiName,
              onLevel: (level, index, total) => onProgress?.call(
                ReasoningLevelProbeProgress(
                  level,
                  completed + index / total,
                  targets.length,
                ),
              ),
            ),
          );
    final reasoning = reasoningLevels?.parameterSupported;
    // null covers both "this API type has no reasoning knob" and "no level gave
    // a conclusive answer" — neither is a measurement.
    if (reasoning != null) measured.add(ProbeTarget.reasoning);
    final reasoningOutput = !wants(ProbeTarget.reasoningOutput)
        ? null
        : await step(
            ProbeTarget.reasoningOutput,
            () => _capped(
              'reasoningOutput',
              () => _probeReasoningOutput(
                creds,
                modelApiName,
                reasoningLevels?.supported,
              ),
              null,
              notes,
              timeout: quickProbeTimeout,
            ),
          );
    if (reasoningOutput != null) measured.add(ProbeTarget.reasoningOutput);
    final temperature = !wants(ProbeTarget.temperature)
        ? null
        : await step(
            ProbeTarget.temperature,
            () => _capped(
              'temperature',
              () => _probeTemperature(creds, modelApiName),
              null,
              notes,
            ),
          );
    if (temperature != null) measured.add(ProbeTarget.temperature);

    final tools = await acceptProbe(
      ProbeInput.tools,
      LlmRequest(
        modelApiName: modelApiName,
        maxOutputTokens: 256,
        messages: [
          Message(role: Role.user, parts: [const TextPart('hi')]),
        ],
        tools: const [
          ToolSpec(
            name: 'noop',
            description: 'probe',
            parameters: {'type': 'object', 'properties': <String, dynamic>{}},
          ),
        ],
      ),
    );
    final imageGen = !wants(ProbeTarget.imageGen)
        ? null
        : await step(
            ProbeTarget.imageGen,
            () => _capped(
              'imageGen',
              () => probeImageGen(creds, modelApiName),
              null,
              notes,
            ),
          );
    if (imageGen != null) measured.add(ProbeTarget.imageGen);
    if (lastProbeNote != null) notes.add('imageGen: $lastProbeNote');
    lastProbeNote = null;
    final imageEdit = !wants(ProbeTarget.imageEdit)
        ? null
        : await step(
            ProbeTarget.imageEdit,
            () => _capped(
              'imageEdit',
              () async => probeImageEdit(
                creds,
                modelApiName,
                imageGen:
                    imageGen ??
                    await probeImageGen(creds, modelApiName) ??
                    false,
              ),
              null,
              notes,
            ),
          );
    if (imageEdit != null) measured.add(ProbeTarget.imageEdit);
    if (lastProbeNote != null) notes.add('imageEdit: $lastProbeNote');
    lastProbeNote = null;
    final maxOut = !wants(ProbeTarget.maxOutput)
        ? 0
        : await step(
            ProbeTarget.maxOutput,
            () => _capped(
              'maxOutput',
              () => _probeMaxOutput(creds, modelApiName),
              0,
              notes,
            ),
          );
    // 0 means the provider never named a cap (accepted / clamped silently /
    // unparseable phrasing) — not "the cap is zero".
    if (maxOut > 0) measured.add(ProbeTarget.maxOutput);

    return ProbedCapabilities(
      vision: vision,
      documents: documents,
      video: video,
      tools: tools,
      audioIn: audioIn,
      imageGen: imageGen,
      imageEdit: imageEdit,
      reasoning: reasoning,
      reasoningOutput: reasoningOutput,
      supportedReasoningLevels: reasoningLevels?.supported ?? const [],
      unsupportedReasoningLevels: reasoningLevels?.unsupported ?? const [],
      temperature: temperature,
      maxOutputTokens: maxOut,
      errors: notes,
      probed: measured,
    );
  }

  /// Probes whether the model accepts a custom `temperature`. A model that
  /// explicitly rejects it (some reasoning models 400 with "temperature is not
  /// supported") → false; accepted / produced output → true; inconclusive →
  /// null. Note: lenient gateways silently accept it and thus report true.
  Future<bool?> _probeTemperature(
    ProviderCredentials creds,
    String modelApiName,
  ) async {
    var reasoningEnabled = true;
    if ((kind == ProviderKind.openai ||
            kind == ProviderKind.openAiCompatible) &&
        ReasoningProfile.supportedOpenAiLevels(modelApiName) != null) {
      final mode = ReasoningProfile.effectiveOpenAiMode(
        modelApiName,
        false,
        null,
      );
      if (!ReasoningProfile.allowsOpenAiSampling(modelApiName, mode)) {
        return false;
      }
      // Test the mode in which sampling is allowed, rather than an omitted
      // parameter falsely becoming a successful temperature capability probe.
      reasoningEnabled = false;
    }
    try {
      await for (final e in streamChat(
        LlmRequest(
          modelApiName: modelApiName,
          maxOutputTokens: 16,
          temperature: 0.5,
          reasoningEnabled: reasoningEnabled,
          messages: [
            Message(role: Role.user, parts: [const TextPart('hi')]),
          ],
        ),
        creds,
        cancelToken: probeRequestCancelToken,
      )) {
        if (e is StreamError) {
          final k = e.error.kind;
          if (k == LlmErrorKind.badRequest) {
            return rejectsOptionalParameter(e.error, 'temperature')
                ? false
                : null;
          }
          if (k == LlmErrorKind.authInvalid ||
              k == LlmErrorKind.network ||
              k == LlmErrorKind.timeout) {
            return null;
          }
          return null; // rate/server/unknown → inconclusive
        }
        if (e case StreamDone(reason: FinishReason.error)) return null;
        if (e is TextDelta || e is ReasoningDelta || e is StreamDone) {
          return true; // accepted the temperature param
        }
      }
      return true;
    } on LlmError {
      return null;
    }
  }

  /// Hard per-probe upper bound. Generous on purpose: a reasoning model may
  /// think for a while before producing the first token, and [_probeMaxOutput]
  /// can trigger a longer completion. We only want to catch a genuine hang.
  static const probeTimeout = Duration(seconds: 180);
  static const quickProbeTimeout = Duration(seconds: 8);
  static const standardProbeTimeout = Duration(seconds: 20);

  /// Runs a non-throwing probe with the [probeTimeout] cap; on timeout it
  /// records a note and returns [onTimeout] (the probe's "undetermined" value)
  /// instead of blocking the whole sequence.
  Future<T> _capped<T>(
    String label,
    Future<T> Function() probe,
    T onTimeout,
    List<String> notes, {
    Duration timeout = probeTimeout,
  }) async {
    try {
      return await probe().timeout(timeout);
    } on TimeoutException {
      notes.add(
        '$label: timed out after ${timeout.inSeconds}s '
        '-> undetermined',
      );
      lastProbeNote = null;
      return onTimeout;
    }
  }

  /// Runs an [_accepts] probe with the [probeTimeout] cap. A timeout here is a
  /// real failure (the model neither accepted nor rejected the input), so it is
  /// surfaced as an [LlmError] timeout — matching [_accepts]'s contract that
  /// auth/network/timeout failures propagate rather than being read as a
  /// capability signal.
  Future<_AcceptVerdict> _cappedAccepts(
    ProviderCredentials creds,
    LlmRequest req, {
    required ProbeInput probeInput,
    required List<String> notes,
  }) async {
    try {
      return await _accepts(
        creds,
        req,
        probeInput: probeInput,
        notes: notes,
      ).timeout(standardProbeTimeout);
    } on TimeoutException {
      throw LlmError(
        LlmErrorKind.timeout,
        '${probeInput.name} probe timed out after '
        '${standardProbeTimeout.inSeconds}s',
      );
    }
  }

  /// Scratch slot an image-probe override can set to explain its verdict; the
  /// base copies it into the diagnostic notes after each image probe. Not
  /// thread-safe, but probes run sequentially.
  String? lastProbeNote;

  /// The vendor-native reasoning-control parameter, merged into a probe request
  /// body via [ProviderOptions.raw]. Each API type overrides this with its own
  /// shape (OpenAI `reasoning_effort`, Anthropic `thinking`, Gemini
  /// `thinkingConfig`). Returns null to mean "this API type has no reasoning
  /// knob to probe" → caller keeps the name-heuristic value.
  Map<String, dynamic>? reasoningProbeRaw() => null;

  Map<String, dynamic>? reasoningProbeRawForLevel(ReasoningEffort level) =>
      reasoningProbeRaw();

  Map<String, dynamic>? reasoningProbeRawForModelLevel(
    String modelApiName,
    ReasoningEffort level,
  ) => reasoningProbeRawForLevel(level);

  int reasoningProbeMaxOutputTokens(ReasoningEffort level) => 16;

  Future<ReasoningLevelProbe?> probeReasoningLevels(
    ProviderCredentials creds,
    String modelApiName, {
    void Function(ReasoningEffort level, int completed, int total)? onLevel,
  }) async {
    return probeReasoningLevelsWith(
      creds,
      modelApiName,
      onLevel: onLevel,
      rawForLevel: (level) =>
          reasoningProbeRawForModelLevel(modelApiName, level),
    );
  }

  Future<ReasoningLevelProbe?> probeReasoningLevelsWith(
    ProviderCredentials creds,
    String modelApiName, {
    required Map<String, dynamic>? Function(ReasoningEffort level) rawForLevel,
    void Function(ReasoningEffort level, int completed, int total)? onLevel,
    List<ReasoningEffort> levels = ReasoningEffort.values,
  }) async {
    final supported = <ReasoningEffort>[];
    final unsupported = <ReasoningEffort>[];
    var conclusive = 0;
    for (var i = 0; i < levels.length; i++) {
      if (probeRequestCancelToken.cancelError case final error?) throw error;
      final level = levels[i];
      onLevel?.call(level, i, levels.length);
      final raw = rawForLevel(level);
      if (raw == null) return null;
      final result = await _probeReasoningRaw(
        creds,
        modelApiName,
        raw,
        maxOutputTokens: reasoningProbeMaxOutputTokens(level),
      );
      if (result == null) continue;
      conclusive++;
      (result ? supported : unsupported).add(level);
    }
    if (conclusive == 0) return null;
    return ReasoningLevelProbe(
      parameterSupported: supported.isNotEmpty,
      supported: supported,
      unsupported: unsupported,
    );
  }

  Future<bool?> _probeReasoningRaw(
    ProviderCredentials creds,
    String modelApiName,
    Map<String, dynamic> raw, {
    required int maxOutputTokens,
  }) async {
    final cancelToken = _newProbeRequestToken();
    try {
      return await (() async {
        await for (final e in streamChat(
          LlmRequest(
            modelApiName: modelApiName,
            maxOutputTokens: maxOutputTokens,
            messages: [
              Message(role: Role.user, parts: [const TextPart('hi')]),
            ],
            options: ProviderOptions(raw: raw),
          ),
          creds,
          cancelToken: cancelToken,
        )) {
          if (e is StreamError) {
            if (e.error.kind == LlmErrorKind.badRequest) {
              return _rejectsReasoningParam(e.error.message, raw)
                  ? false
                  : null;
            }
            return null;
          }
          if (e case StreamDone(reason: FinishReason.error)) return null;
          if (e is TextDelta || e is ReasoningDelta || e is StreamDone) {
            return true;
          }
        }
        return true;
      })().timeout(quickProbeTimeout);
    } on TimeoutException {
      cancelToken.cancel('reasoning level probe timed out');
      return null;
    } on LlmError {
      return null;
    }
  }

  Future<bool?> _probeReasoningOutput(
    ProviderCredentials creds,
    String modelApiName,
    List<ReasoningEffort>? supportedLevels,
  ) async {
    final level = supportedLevels?.firstOrNull ?? ReasoningEffort.high;
    final raw = reasoningProbeRawForModelLevel(modelApiName, level);
    if (raw == null) return null;
    var sawOutput = false;
    try {
      await for (final event in streamChat(
        LlmRequest(
          modelApiName: modelApiName,
          maxOutputTokens: reasoningProbeMaxOutputTokens(
            level,
          ).clamp(128, 65536),
          messages: [
            Message(
              role: Role.user,
              parts: [const TextPart('Think briefly, then answer OK.')],
            ),
          ],
          options: ProviderOptions(raw: raw),
        ),
        creds,
        cancelToken: probeRequestCancelToken,
      )) {
        if (event is ReasoningDelta && event.text.trim().isNotEmpty) {
          sawOutput = true;
        }
        final terminalError = switch (event) {
          StreamDone(reason: FinishReason.error) => true,
          _ => false,
        };
        if (event is StreamError || terminalError) {
          return null;
        }
      }
      return sawOutput;
    } on LlmError {
      return null;
    }
  }

  /// True when [message] rejects one of the reasoning param names in [raw] as
  /// unsupported (vs. a generic 400). Mirrors aihub's _is_param_rejection.
  bool _rejectsReasoningParam(String message, Map<String, dynamic> raw) {
    final e = message.toLowerCase();
    bool saysUnsupported() =>
        e.contains('not supported') ||
        e.contains('unsupported') ||
        e.contains('unknown') ||
        e.contains('does not support') ||
        e.contains('not allowed') ||
        e.contains('invalid');
    // Collect param names from the (possibly nested) raw shape.
    final names = <String>{};
    void collect(Map<String, dynamic> m) {
      for (final entry in m.entries) {
        names.add(entry.key.toLowerCase());
        final v = entry.value;
        if (v is Map<String, dynamic>) collect(v);
      }
    }

    collect(raw);
    // Common spellings the wire uses even when our key is camelCase.
    if (names.contains('thinkingconfig')) names.add('thinking_config');
    if (names.contains('includethoughts')) names.add('include_thoughts');
    // Gemini refuses a budget out of range in words: "The thinking budget
    // 32768 is invalid." (LLM-52).
    if (names.contains('thinkingbudget')) names.add('thinking budget');
    if (names.contains('reasoning_effort')) {
      names
        ..add('reasoning effort')
        ..add('thinking level');
    }
    final named = names.any((n) => e.contains(n));
    return named && saysUnsupported();
  }

  /// Cheaply probes image generation. Default: not probeable for this API type
  /// (returns null → caller keeps the name-heuristic value). Google overrides it
  /// with the IMAGE response-modality probe; OpenAI/compatible override it with
  /// an /images/generations endpoint probe.
  Future<bool?> probeImageGen(
    ProviderCredentials creds,
    String modelApiName,
  ) async => null;

  /// Cheaply probes image *editing* (image-in → image-out). Default: not
  /// probeable (null → keep heuristic). [imageGen] is the just-computed
  /// generation result, which an override may use as a fallback when the edits
  /// endpoint can't give a clean signal (on many gateways an image-generation
  /// model also edits). OpenAI/compatible and Google override this.
  Future<bool?> probeImageEdit(
    ProviderCredentials creds,
    String modelApiName, {
    bool? imageGen,
  }) async => null;

  /// Sends a request with a deliberately huge max_tokens; if the provider
  /// rejects with a 400 naming the real cap, parses it. Returns 0 if the limit
  /// can't be determined (accepted / clamped / unparseable).
  Future<int> _probeMaxOutput(
    ProviderCredentials creds,
    String modelApiName,
  ) async {
    // 9_999_999 (not 1e8): some gateways reject 1e8 as a malformed int with a
    // generic error instead of naming the cap (matches aihub's probe value).
    const huge = 9999999;
    try {
      await for (final e in streamChat(
        LlmRequest(
          modelApiName: modelApiName,
          maxOutputTokens: huge,
          messages: [
            Message(role: Role.user, parts: [const TextPart('hi')]),
          ],
        ),
        creds,
        cancelToken: probeRequestCancelToken,
      )) {
        if (e is StreamError) return _parseMaxFromMessage(e.error.message);
        // Accepted (clamped silently) or produced output -> can't infer.
        if (e is StreamDone || e is TextDelta) {
          return 0;
        }
      }
    } on LlmError {
      // network/auth handled elsewhere; treat as undetectable here.
    }
    return 0;
  }

  /// Provider phrasings for the max-output rejection. Ported from aihub's
  /// OUTPUT_PATTERNS — observed across OpenAI, Anthropic, Gemini, vLLM, baseten
  /// and OpenAI-compatible gateways. The bool marks an *exclusive* upper bound (the
  /// named value is one past the real cap, so subtract 1).
  static final List<(RegExp, bool)> _outputPatterns = [
    (RegExp(r'supports at most (\d+) (?:completion |output )?tokens'), false),
    (RegExp(r'max_tokens: \d+ > (\d+)'), false),
    (RegExp(r'max_tokens must be (?:<=|at most) (\d+)'), false),
    (RegExp(r'exceeds the model limit of (\d+)'), false),
    (RegExp(r'range is from \d+ \(inclusive\) to (\d+) \(exclusive\)'), true),
    (
      RegExp(
        r'max_tokens \(\d+\): input should be less than or equal to (\d+)',
      ),
      false,
    ),
    (RegExp(r'maximum context length of (\d+) tokens'), false),
  ];

  /// Extracts a token cap from a provider 400 message using the known
  /// phrasings above. Returns 0 when none match (so the field stays blank
  /// rather than guessing).
  int _parseMaxFromMessage(String message) {
    final m = message.toLowerCase();
    for (final (pattern, exclusive) in _outputPatterns) {
      final match = pattern.firstMatch(m);
      if (match != null) {
        var val = int.tryParse(match.group(1)!) ?? 0;
        if (exclusive) val -= 1;
        if (val >= 100) return val;
      }
    }
    return 0;
  }

  /// Sends [req] and returns true if the provider accepted [probeInput].
  ///
  /// Ported from aihub's accept/reject discipline: a model is reported as
  /// **lacking** the capability ONLY when the error text explicitly names that
  /// input type as unsupported/invalid. A generic 400 (bad request for an
  /// unrelated reason, e.g. a gateway quirk) is inconclusive rather than a
  /// measurement of support. auth / network / timeout are real failures.
  Future<_AcceptVerdict> _accepts(
    ProviderCredentials creds,
    LlmRequest req, {
    required ProbeInput probeInput,
    List<String>? notes,
  }) async {
    final label = probeInput.name;
    try {
      await for (final e in streamChat(
        req,
        creds,
        cancelToken: probeRequestCancelToken,
      )) {
        if (e is StreamError) {
          final k = e.error.kind;
          // A key missing (a key-less provider refused, SET-57.9 A) or
          // rejected is a real failure, as are the network and a time-out.
          if (k == LlmErrorKind.authMissing ||
              k == LlmErrorKind.authInvalid ||
              k == LlmErrorKind.network ||
              k == LlmErrorKind.timeout) {
            throw e.error; // real failure, not a capability signal
          }
          if (k == LlmErrorKind.badRequest ||
              k == LlmErrorKind.contentFiltered) {
            final rejected = _rejectsInput(e.error.message, probeInput);
            notes?.add(
              rejected
                  ? '$label: rejected — ${_trim(e.error.message)}'
                  : '$label: inconclusive (generic ${k.name}, not a $label rejection: ${_trim(e.error.message)})',
            );
            return rejected
                ? const _AcceptVerdict.measured(false)
                : _AcceptVerdict.undetermined;
          }
          // rateLimited/server/unknown: the provider never judged the input, so
          // keep the optimistic value but report it as UNMEASURED — stamping
          // this as probed would dress a guess up as a measurement.
          notes?.add(
            '$label: inconclusive ${k.name} -> assumed yes (not recorded as '
            'probed)',
          );
          return _AcceptVerdict.undetermined;
        }
        if (e is TextDelta ||
            e is ReasoningDelta ||
            e is StreamDone ||
            e is ToolCallStart) {
          notes?.add('$label: accepted (got ${e.runtimeType})');
          // produced output -> input was accepted
          return const _AcceptVerdict.measured(true);
        }
      }
      notes?.add('$label: accepted (stream ended cleanly)');
      return const _AcceptVerdict.measured(true);
    } on LlmError {
      rethrow;
    }
  }

  static String _trim(String s) =>
      s.length <= 600 ? s : '${s.substring(0, 600)}…';

  /// True when [message] explicitly indicates the given [input] type is
  /// unsupported/invalid (vs. a generic 400). Mirrors aihub's
  /// probe_vision_live / probe_tools_live rejection matching, hardened for
  /// litellm/gateway wrappers: the error *type* token `invalid_request_error`
  /// is omnipresent in litellm errors, so we must NOT treat a bare "invalid" as
  /// an unsupported-capability signal (that mislabels every vision model that
  /// 400s for an unrelated reason). We require genuine "not supported"-style
  /// phrasing near the capability noun.
  bool _rejectsInput(String message, ProbeInput input) {
    // Drop the ubiquitous litellm error-type/object tokens so they can't be
    // read as a capability rejection.
    final e = message
        .toLowerCase()
        .replaceAll('invalid_request_error', ' ')
        .replaceAll('"type": "invalid_request"', ' ')
        .replaceAll('type: invalid_request', ' ');
    bool saysUnsupported() =>
        e.contains('not supported') ||
        e.contains('not support') ||
        e.contains('unsupported') ||
        e.contains('does not support') ||
        e.contains("doesn't support") ||
        e.contains('not allowed') ||
        e.contains('not enabled') ||
        e.contains('cannot process') ||
        e.contains('no longer supported') ||
        e.contains('not a valid') ||
        e.contains('not permitted');
    return switch (input) {
      ProbeInput.vision =>
        (e.contains('image') ||
                    e.contains('vision') ||
                    e.contains('multimodal')) &&
                saysUnsupported() ||
            // some backends reject multimodal arrays with this exact phrasing
            (e.contains('content') && e.contains('must be a string')),
      ProbeInput.documents =>
        (e.contains('document') || e.contains('file') || e.contains('pdf')) &&
            saysUnsupported(),
      ProbeInput.tools =>
        (e.contains('tool') || e.contains('function')) && saysUnsupported(),
      ProbeInput.video =>
        (e.contains('video') || e.contains('mp4') || e.contains('movie')) &&
            saysUnsupported(),
      ProbeInput.audio =>
        (e.contains('audio') ||
                e.contains('input_audio') ||
                e.contains('sound') ||
                e.contains('speech')) &&
            saysUnsupported(),
    };
  }
}
