import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show compute, Uint8List;

import '../../core/log.dart';
import '../../domain/image/image.dart';
import '../../domain/llm/llm.dart';
import '../llm/api_client.dart';
import 'image_backend.dart';
import 'image_provider_error.dart';
import 'image_url_decode.dart';

/// Image backend for [ProviderKind.openAiCompatible] gateways.
///
/// The model's configured endpoint selects chat/completions or the Images API;
/// its parameter style selects concrete `size`, Gemini `imageConfig` or xAI's
/// `aspect_ratio` fields. Native batching follows the model configuration.
class OpenAiCompatibleImageBackend implements ImageBackend {
  OpenAiCompatibleImageBackend({Dio? dio}) : _dio = dio ?? buildLlmDio();

  final Dio _dio;

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  String _base(ProviderCredentials creds) {
    final trimmed = creds.baseUrl.replaceAll(RegExp(r'/+$'), '');
    final path = Uri.parse(trimmed).path;
    return path.isNotEmpty && path != '/' ? trimmed : '$trimmed/v1';
  }

  @override
  Stream<ImageGenEvent> generate(
    ImageRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    // Transport is configured per model, not inferred from the provider host.
    final apiName = _modelApiName(req.modelRef);
    final isEdit = req.references.isNotEmpty;
    try {
      if (req.endpoint == ImageEndpoint.chat) {
        final response = await _chatResponse(req, creds, apiName, cancelToken);
        for (final event in _chatResults(response)) {
          yield event;
        }
        yield const ImageGenDone();
        return;
      }
      final Response<Object?> resp;
      if (isEdit) {
        resp = await _dio.post<Object?>(
          '${_base(creds)}/images/edits',
          data: _editForm(req, apiName),
          options: Options(
            sendTimeout: imageUploadTimeout(req),
            headers: {
              if (creds.hasKey) 'Authorization': 'Bearer ${creds.apiKey}',
              ...creds.extraHeaders,
            },
          ),
          cancelToken: cancelToken,
        );
      } else {
        resp = await _dio.post<Object?>(
          '${_base(creds)}/images/generations',
          data: jsonEncode(_genBody(req, apiName)),
          options: Options(
            sendTimeout: imageUploadTimeout(req),
            headers: {
              if (creds.hasKey) 'Authorization': 'Bearer ${creds.apiKey}',
              'Content-Type': 'application/json',
              ...creds.extraHeaders,
            },
          ),
          cancelToken: cancelToken,
        );
      }
      final entries = imageAnswerJson(resp)?['data'];
      if (entries is List && entries.isNotEmpty) {
        for (var index = 0; index < entries.length; index++) {
          final e = entries[index];
          try {
            final b64 = e is Map ? e['b64_json'] : null;
            if (b64 is! String) {
              throw const FormatException('Missing image bytes');
            }
            yield ImageResult(
              _generatedImage(
                base64Decode(b64),
                e['media_type'] ?? e['mime_type'],
              ),
              index,
            );
          } on FormatException {
            yield ImageGenError(
              const LlmError(LlmErrorKind.badRequest, 'draw:output-unreadable'),
              index: index,
            );
          }
        }
        yield const ImageGenDone();
        return;
      }
      // A 200 with an empty `data` is what this gateway returns when the model
      // answered in TEXT instead of producing a picture — "translate this image
      // to chinese" or "what is in this photo?" read as questions, and Gemini
      // replies with words. Verified against the gateway: the Images route
      // DISCARDS that answer (the body carries nothing but `created` and a
      // zeroed `usage`), so the only way to show the user what the model
      // actually said is to ask again on the chat route, which does return it.
      AppLog.error(
        'image',
        'images route returned no b64 for $apiName — model likely answered '
            'in text; prompt was: ${req.prompt}',
      );
      final recovery = _recoverText(req, creds, apiName, cancelToken);
      final spoken = await recovery.response;
      for (final event in _chatResults(spoken)) {
        // Fanned-out calls share one recovery, so its pictures are the
        // starting call's; the others would save the same picture again.
        // Its no-picture verdict is every call's answer.
        if (recovery.joined &&
            (event is! ImageGenError || event.index != null)) {
          continue;
        }
        yield event;
      }
      yield const ImageGenDone();
    } on DioException catch (e) {
      yield ImageGenError(await mapImageProviderError(e, creds));
      yield const ImageGenDone();
    } on FormatException {
      yield const ImageGenError(
        LlmError(LlmErrorKind.badRequest, 'draw:output-unreadable'),
      );
      yield const ImageGenDone();
    }
  }

  GeneratedImage _generatedImage(Uint8List bytes, Object? declaredMime) {
    final mime = generatedImageMime(bytes, declaredMime);
    if (mime == null) throw const FormatException('Unsupported image bytes');
    return GeneratedImage(bytes: bytes, mime: mime);
  }

  Iterable<ImageGenEvent> _chatResults(Map<String, dynamic>? response) sync* {
    final choices = response?['choices'];
    var index = 0;
    var explanation = '';
    if (choices is List) {
      for (final choice in choices) {
        final message = choice is Map ? choice['message'] : null;
        if (message is! Map<String, dynamic>) continue;
        final content = message['content'];
        final text = content is String
            ? content.trim()
            : content is List
            ? content
                  .whereType<Map<Object?, Object?>>()
                  .map((part) => part['text'] ?? '')
                  .join()
                  .trim()
            : '';
        if (explanation.isEmpty) explanation = text;
        for (final decoded in decodeImagesFromMessage(message)) {
          final candidateIndex = index++;
          try {
            yield ImageResult(
              _generatedImage(decoded.bytes, decoded.mime),
              candidateIndex,
              text: text,
            );
          } on FormatException {
            // One malformed candidate must not discard the other billed images.
            yield ImageGenError(
              const LlmError(LlmErrorKind.badRequest, 'draw:output-unreadable'),
              index: candidateIndex,
            );
          }
        }
      }
    }
    if (index == 0) {
      yield ImageGenError(
        LlmError(
          LlmErrorKind.badRequest,
          explanation.isEmpty ? 'draw:no-image' : 'draw:text:$explanation',
        ),
      );
    }
  }

  /// Re-asks on chat/completions to recover the text the Images route dropped.
  ///
  /// Only runs after an empty `data[]`, i.e. once per already-failed request, so
  /// it costs nothing on the happy path. Best-effort by design: any failure here
  /// returns '' and the caller falls back to the generic hint — a diagnostic
  /// must never turn one failure into a worse one.
  ///
  /// Note this is a SECOND generation, so the model may word its answer
  /// differently than the call that failed. That is acceptable: the point is to
  /// show the user what the model has to say about their prompt, not to
  /// reproduce a specific response byte-for-byte.
  ///
  /// [joined] says the call shares a recovery another call started.
  ({Future<Map<String, dynamic>?> response, bool joined}) _recoverText(
    ImageRequest req,
    ProviderCredentials creds,
    String apiName,
    CancelToken cancelToken,
  ) {
    // Gemini rejects n>1, so a 4-variation request is FOUR parallel calls —
    // and a prompt the model answers in text fails all four at once. Sharing
    // one in-flight recovery per (model, prompt) keeps that a single extra
    // request instead of four identical ones.
    final key =
        '${creds.baseUrl}\u0000${creds.apiKey}\u0000$apiName\u0000${req.effectivePrompt}\u0000${req.references.map((r) => r.encoded).join()}';
    final pending = _recovering[key];
    if (pending != null) return (response: pending, joined: true);
    // The cleanup callback must NOT return the map's own entry: whenComplete
    // awaits whatever its callback returns, and `Map.remove` hands back the
    // very Future being completed — so the future waits on itself and the
    // request hangs forever. The braces make the callback return void.
    final future = _recoverTextOnce(req, creds, apiName, cancelToken)
        .whenComplete(() {
          _recovering.remove(key);
        });
    _recovering[key] = future;
    return (response: future, joined: false);
  }

  /// In-flight text recoveries, keyed by model+prompt. See [_recoverText].
  final _recovering = <String, Future<Map<String, dynamic>?>>{};

  Future<Map<String, dynamic>?> _recoverTextOnce(
    ImageRequest req,
    ProviderCredentials creds,
    String apiName,
    CancelToken cancelToken,
  ) async {
    try {
      return await _chatResponse(req, creds, apiName, cancelToken);
    } catch (e) {
      AppLog.error('image', 'text recovery failed for $apiName', e);
      return null;
    }
  }

  Future<Map<String, dynamic>?> _chatResponse(
    ImageRequest req,
    ProviderCredentials creds,
    String apiName,
    CancelToken cancelToken,
  ) async {
    final content = <Map<String, dynamic>>[
      {'type': 'text', 'text': req.effectivePrompt},
      for (final ref in req.references)
        {
          'type': 'image_url',
          'image_url': {
            'url':
                'data:${ref.mime};base64,${ref.encoded ?? base64Encode(ref.bytes)}',
          },
        },
    ];
    final resp = await _dio.post<Object?>(
      '${_base(creds)}/chat/completions',
      data: await compute(jsonEncode, {
        'model': apiName,
        // Both modalities: asking for image+text is what the gateway accepts
        // for these models, and we want whichever one comes back.
        'modalities': ['image', 'text'],
        'messages': [
          {'role': 'user', 'content': content},
        ],
        if (req.n > 1) 'n': req.n,
        if (req.quality != ImageQuality.auto) 'quality': req.quality.name,
        if (req.paramStyle == ImageParamStyle.size &&
            req.size != null &&
            req.size != 'auto')
          'size': req.size,
        if (req.paramStyle == ImageParamStyle.imageConfig &&
            (req.aspectRatio != null || req.imageSize != null))
          'image_config': {
            if (req.aspectRatio != null) 'aspect_ratio': req.aspectRatio,
            if (req.imageSize != null) 'image_size': req.imageSize,
          },
        ...?req.raw,
      }),
      options: Options(
        sendTimeout: imageUploadTimeout(req),
        headers: {
          if (creds.hasKey) 'Authorization': 'Bearer ${creds.apiKey}',
          'Content-Type': 'application/json',
          ...creds.extraHeaders,
        },
      ),
      cancelToken: cancelToken,
    );
    return imageAnswerJson(resp);
  }

  /// JSON body for /images/generations. Sends `size` for the size param style,
  /// a top-level `aspect_ratio` for xAI's style, or a top-level `imageConfig`
  /// for the Gemini imageConfig style.
  Map<String, dynamic> _genBody(ImageRequest req, String apiName) {
    // A gateway names the model after its provider ("xai/grok-imagine-image").
    final family = apiName.substring(apiName.lastIndexOf('/') + 1);
    final body = <String, dynamic>{
      'model': apiName,
      'prompt': req.effectivePrompt,
      if (req.n > 1) 'n': req.n,
      if (req.quality != ImageQuality.auto) 'quality': req.quality.name,
      // xAI's documented image families support inline bytes. GPT Image and
      // unknown families keep their existing format; URL-only output is not fetched.
      if (family == 'grok-2-image' ||
          family.startsWith('grok-2-image-') ||
          family == 'grok-imagine-image' ||
          family.startsWith('grok-imagine-image-'))
        'response_format': 'b64_json',
    };
    if (req.paramStyle == ImageParamStyle.size) {
      if (req.size != null && req.size != 'auto') body['size'] = req.size;
    } else if (req.paramStyle == ImageParamStyle.aspectRatio) {
      // xAI's own field (owner, 2026-11-18, DRAW-38 A).
      if (req.aspectRatio != null && req.aspectRatio!.isNotEmpty) {
        body['aspect_ratio'] = req.aspectRatio;
      }
    } else {
      final imageConfig = <String, dynamic>{
        if (req.aspectRatio != null && req.aspectRatio!.isNotEmpty)
          'aspectRatio': req.aspectRatio,
        if (req.imageSize != null && req.imageSize!.isNotEmpty)
          'imageSize': req.imageSize,
      };
      if (imageConfig.isNotEmpty) body['imageConfig'] = imageConfig;
    }
    if (req.raw != null) body.addAll(req.raw!);
    return body;
  }

  /// Multipart form for /images/edits, with the reference image(s) + optional
  /// mask, and size/imageConfig per the model's param style.
  FormData _editForm(ImageRequest req, String apiName) {
    final form = FormData()
      ..fields.add(MapEntry('model', apiName))
      ..fields.add(MapEntry('prompt', req.effectivePrompt));
    if (req.n > 1) form.fields.add(MapEntry('n', '${req.n}'));
    if (req.quality != ImageQuality.auto) {
      form.fields.add(MapEntry('quality', req.quality.name));
    }
    if (req.paramStyle == ImageParamStyle.size) {
      if (req.size != null && req.size != 'auto') {
        form.fields.add(MapEntry('size', req.size!));
      }
    } else if (req.paramStyle == ImageParamStyle.aspectRatio) {
      if (req.aspectRatio != null && req.aspectRatio!.isNotEmpty) {
        form.fields.add(MapEntry('aspect_ratio', req.aspectRatio!));
      }
    } else {
      if (req.aspectRatio != null && req.aspectRatio!.isNotEmpty) {
        form.fields.add(MapEntry('imageConfig[aspectRatio]', req.aspectRatio!));
      }
      if (req.imageSize != null && req.imageSize!.isNotEmpty) {
        form.fields.add(MapEntry('imageConfig[imageSize]', req.imageSize!));
      }
    }
    for (final ref in req.references) {
      form.files.add(
        MapEntry(
          'image[]',
          MultipartFile.fromBytes(
            ref.bytes,
            filename: 'ref.${ref.mime.split('/').last}',
            contentType: DioMediaType.parse(ref.mime),
          ),
        ),
      );
    }
    if (req.mask != null) {
      form.files.add(
        MapEntry(
          'mask',
          MultipartFile.fromBytes(
            req.mask!,
            filename: 'mask.png',
            contentType: DioMediaType('image', 'png'),
          ),
        ),
      );
    }
    return form;
  }

  static String _modelApiName(String modelRef) {
    final slash = modelRef.indexOf('/');
    return slash < 0 ? modelRef : modelRef.substring(slash + 1);
  }
}
