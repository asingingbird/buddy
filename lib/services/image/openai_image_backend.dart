import 'dart:convert';

import 'package:dio/dio.dart';

import '../../domain/image/image.dart';
import '../../domain/llm/llm.dart';
import '../llm/api_client.dart';
import 'image_backend.dart';
import 'image_provider_error.dart';

/// Image backend for native [ProviderKind.openai] — the real OpenAI Images API
/// (`/v1/images/generations`, `/v1/images/edits`). gpt-image returns
/// `data[].b64_json`. Supports native `n`, concrete `size`/`quality`, multipart
/// edits with `image[]` reference(s) and an optional alpha `mask` (inpainting).
class OpenAiImageBackend implements ImageBackend {
  OpenAiImageBackend({Dio? dio}) : _dio = dio ?? buildLlmDio();

  final Dio _dio;

  @override
  ProviderKind get kind => ProviderKind.openai;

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
    final isEdit = req.references.isNotEmpty;
    try {
      final Response<Object?> resp;
      if (isEdit) {
        resp = await _dio.post<Object?>(
          '${_base(creds)}/images/edits',
          data: _editForm(req),
          options: Options(
            sendTimeout: imageUploadTimeout(req),
            headers: {
              'Authorization': 'Bearer ${creds.apiKey}',
              ...creds.extraHeaders,
            },
          ),
          cancelToken: cancelToken,
        );
      } else {
        resp = await _dio.post<Object?>(
          '${_base(creds)}/images/generations',
          data: jsonEncode(_genBody(req)),
          options: Options(
            sendTimeout: imageUploadTimeout(req),
            headers: {
              'Authorization': 'Bearer ${creds.apiKey}',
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
            final bytes = base64Decode(b64);
            final mime = generatedImageMime(
              bytes,
              e['media_type'] ?? e['mime_type'],
            );
            if (mime == null) {
              throw const FormatException('Unsupported image bytes');
            }
            yield ImageResult(GeneratedImage(bytes: bytes, mime: mime), index);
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
      yield const ImageGenError(
        LlmError(LlmErrorKind.badRequest, 'No image in response'),
      );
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

  Map<String, dynamic> _genBody(ImageRequest req) => {
    'model': _modelApiName(req.modelRef),
    'prompt': req.effectivePrompt,
    if (req.n > 1) 'n': req.n,
    if (req.size != null && req.size != 'auto') 'size': req.size,
    if (req.quality != ImageQuality.auto) 'quality': req.quality.name,
    'output_format': 'png',
    if (req.raw != null) ...req.raw!,
  };

  FormData _editForm(ImageRequest req) {
    final form = FormData()
      ..fields.add(MapEntry('model', _modelApiName(req.modelRef)))
      ..fields.add(MapEntry('prompt', req.effectivePrompt));
    if (req.n > 1) form.fields.add(MapEntry('n', '${req.n}'));
    if (req.size != null && req.size != 'auto') {
      form.fields.add(MapEntry('size', req.size!));
    }
    if (req.quality != ImageQuality.auto) {
      form.fields.add(MapEntry('quality', req.quality.name));
    }
    // OpenAI accepts multiple reference images as repeated image[] fields.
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
