import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show compute;

import '../../domain/image/image.dart';
import '../../domain/llm/llm.dart';
import '../llm/api_client.dart';
import 'image_backend.dart';
import 'image_provider_error.dart';

/// Image backend for native [ProviderKind.googleGenAI] — Gemini's
/// `:generateContent` with `responseModalities:['IMAGE']`. Prompt (+ reference
/// images as `inlineData` parts) go in `contents`; the produced image comes
/// back as a candidate `parts[].inlineData`. No native `n` → the service fans
/// out parallel calls. Sizing via `imageConfig` {aspectRatio, imageSize}.
class GoogleImageBackend implements ImageBackend {
  GoogleImageBackend({Dio? dio}) : _dio = dio ?? buildLlmDio();

  final Dio _dio;
  final _prepared = <ImageRequest, Future<Uint8List>>{};

  @override
  ProviderKind get kind => ProviderKind.googleGenAI;

  Map<String, String> _headers(ProviderCredentials creds) => {
    'x-goog-api-key': creds.apiKey,
    'Content-Type': 'application/json',
    ...creds.extraHeaders,
  };

  String _genUrl(ProviderCredentials creds, String model) {
    final trimmed = creds.baseUrl.replaceAll(RegExp(r'/+$'), '');
    final base = RegExp(r'/v\d+\w*$').hasMatch(trimmed)
        ? trimmed
        : '$trimmed/v1beta';
    return '$base/models/$model:generateContent';
  }

  @override
  Stream<ImageGenEvent> generate(
    ImageRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    try {
      final body = await _prepared.putIfAbsent(
        req,
        () => compute(_encodeRequest, req),
      );
      final resp = await _dio.post<Object?>(
        _genUrl(creds, _modelApiName(req.modelRef)),
        data: Stream<Uint8List>.value(body),
        options: Options(
          sendTimeout: imageUploadTimeout(req),
          headers: {..._headers(creds), 'Content-Length': '${body.length}'},
        ),
        cancelToken: cancelToken,
      );
      final data = imageAnswerJson(resp);
      final (decoded, unreadable) = _inlineImages(data);
      if (decoded.isNotEmpty) {
        for (var index = 0; index < decoded.length; index++) {
          yield ImageResult(decoded[index], index, text: _firstText(data));
        }
        yield const ImageGenDone();
        return;
      }
      final text = _firstText(data);
      final reason =
          _failureReason(data) ??
          (unreadable
              ? 'draw:output-unreadable'
              : text.isEmpty
              ? 'draw:no-image'
              : 'draw:text:$text');
      yield ImageGenError(
        LlmError(
          reason == 'draw:safety'
              ? LlmErrorKind.contentFiltered
              : LlmErrorKind.badRequest,
          reason,
        ),
      );
      yield const ImageGenDone();
    } on DioException catch (e) {
      yield ImageGenError(await mapImageProviderError(e, creds));
      yield const ImageGenDone();
    } finally {
      _prepared.removeWhere((request, _) => identical(request, req));
    }
  }

  String? _failureReason(Map<String, dynamic>? data) {
    final feedback = data?['promptFeedback'];
    if (feedback is Map && feedback['blockReason'] != null) {
      return feedback['blockReason'] == 'OTHER'
          ? 'draw:no-image'
          : 'draw:safety';
    }
    final candidates = data?['candidates'];
    if (candidates is List) {
      for (final candidate in candidates.whereType<Map<String, dynamic>>()) {
        final reason = candidate['finishReason'];
        if (reason == 'SAFETY' ||
            reason == 'IMAGE_SAFETY' ||
            reason == 'PROHIBITED_CONTENT' ||
            reason == 'BLOCKLIST' ||
            reason == 'IMAGE_PROHIBITED_CONTENT' ||
            reason == 'SPII' ||
            reason == 'ESCALATION') {
          return 'draw:safety';
        }
        if (reason == 'RECITATION' || reason == 'IMAGE_RECITATION') {
          return 'draw:recitation';
        }
        if (reason == 'PUP_LIMITED_DISABLED') return 'draw:provider-blocked';
        if (reason == 'IMAGE_OTHER') return 'draw:no-image';
        if (reason == 'NO_IMAGE') return 'draw:no-image';
      }
    }
    return null;
  }

  (List<GeneratedImage>, bool) _inlineImages(Map<String, dynamic>? data) {
    final images = <GeneratedImage>[];
    var unreadable = false;
    for (final part in _candidateParts(data)) {
      final inline = part['inlineData'] ?? part['inline_data'];
      if (inline is Map) {
        final b64 = inline['data'];
        final mime = inline['mimeType'] ?? inline['mime_type'];
        if (b64 is String) {
          try {
            final bytes = base64Decode(b64);
            final imageMime = generatedImageMime(
              bytes,
              mime is String ? mime : null,
            );
            if (imageMime == null) {
              unreadable = true;
              continue;
            }
            images.add(GeneratedImage(bytes: bytes, mime: imageMime));
          } on FormatException {
            unreadable = true;
            // Keep successfully decoded siblings.
          }
        } else {
          unreadable = true;
        }
      }
    }
    return (images, unreadable);
  }

  String _firstText(Map<String, dynamic>? data) => _candidateParts(
    data,
  ).map((p) => p['text']?.toString() ?? '').join().trim();

  List<Map<String, dynamic>> _candidateParts(Map<String, dynamic>? data) {
    final candidates = data?['candidates'];
    if (candidates is List && candidates.isNotEmpty) {
      final out = <Map<String, dynamic>>[];
      for (final candidate in candidates.whereType<Map<String, dynamic>>()) {
        final content = candidate['content'];
        if (content is Map) {
          final parts = content['parts'];
          if (parts is List) {
            out.addAll(
              parts.whereType<Map<String, dynamic>>().where(
                (part) => part['thought'] != true,
              ),
            );
          }
        }
      }
      return out;
    }
    return const [];
  }

  static String _modelApiName(String modelRef) {
    final slash = modelRef.indexOf('/');
    return slash < 0 ? modelRef : modelRef.substring(slash + 1);
  }
}

Uint8List _encodeRequest(ImageRequest request) {
  final imageConfig = <String, String>{
    if (request.aspectRatio case final String ratio when ratio.isNotEmpty)
      'aspectRatio': ratio,
    if (request.imageSize case final String size when size.isNotEmpty)
      'imageSize': size,
  };
  return Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'contents': [
          {
            'role': 'user',
            'parts': [
              for (final reference in request.references)
                {
                  'inlineData': {
                    'mimeType': reference.mime,
                    'data': reference.encoded ?? base64Encode(reference.bytes),
                  },
                },
              {'text': request.effectivePrompt},
            ],
          },
        ],
        'generationConfig': {
          'responseModalities': ['IMAGE', 'TEXT'],
          if (imageConfig.isNotEmpty) 'imageConfig': imageConfig,
        },
        if (request.raw != null) ...request.raw!,
      }),
    ),
  );
}
