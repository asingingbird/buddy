import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show compute;

import '../../core/log.dart';
import '../../core/remote_endpoint.dart';
import '../../data/attachments/attachment_store.dart';
import '../../data/repos/provider_repo.dart';
import '../../data/secure/secure_key_store.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/image/image.dart';
import '../../domain/llm/llm.dart';
import '../llm/api_client.dart' show requireLlmBaseUrl;
import '../llm/llm_service.dart' show LlmCancelToken;
import 'image_backend.dart';

/// A saved candidate: the produced image persisted to [AttachmentStore], plus
/// any narration text and its candidate index within the request.
class SavedImage {
  const SavedImage({
    required this.fileId,
    required this.mime,
    required this.index,
    this.text = '',
  });
  final String fileId;
  final String mime;
  final int index;
  final String text;
}

/// Resolves an [ImageRequest] (modelRef → provider → backend → creds, mirroring
/// [LlmService]), fans out `n` parallel calls when the backend lacks native
/// `n`, persists each produced image to [AttachmentStore], and emits a unified
/// [ImageGenEvent] stream with stable candidate indices (0..n-1).
class ImageService {
  ImageService({
    required this._backends,
    required this._providers,
    required this._keys,
    required this._attachments,
  });

  final Map<ProviderKind, ImageBackend> _backends;
  final ProviderRepo _providers;
  final SecureKeyStore _keys;
  final AttachmentStore _attachments;

  /// Streams generation of [ImageRequest.n] candidates. Each successful
  /// candidate is saved and surfaced as a [ImageSaved] event; failures as
  /// [ImageGenError]; terminates with a single [ImageGenDone].
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    if (req.references.any(
      (reference) => !const {
        'image/png',
        'image/jpeg',
        'image/webp',
      }.contains(reference.mime),
    )) {
      yield const ImageServiceError(
        LlmError(LlmErrorKind.badRequest, 'draw:unsupported-format'),
      );
      yield const ImageServiceDone();
      return;
    }
    final _Resolved ctx;
    try {
      ctx = await _resolve(req.modelRef);
      // Capabilities stay readable for a malformed address; a request needs a
      // usable one, and names it with the provider-edit remedy.
      requireLlmBaseUrl(ctx.creds.baseUrl, withKey: ctx.creds.hasKey);
    } on LlmError catch (e) {
      AppLog.error('image', 'resolve failed for ${req.modelRef}', e);
      yield ImageServiceError(e);
      yield const ImageServiceDone();
      return;
    }

    final effective = _effectiveImageCaps(ctx.caps, ctx.apiName);
    final caps = _capsFromConfig(effective);
    // A model that takes fewer references never gets a billed request for
    // them (the composer already explains; this guards every other caller).
    if (req.references.length > caps.maxReferences) {
      yield const ImageServiceError(
        LlmError(LlmErrorKind.badRequest, 'draw:references-unsupported'),
      );
      yield const ImageServiceDone();
      return;
    }
    final token = cancel?.dioToken ?? CancelToken();

    // Resolve transport + param style from the model's config into the request,
    // and rewrite modelRef so the backend sees the real API name. The incoming
    // modelRef is `providerId/modelDbId`; the backend strips the first segment
    // to get the model, so we substitute the resolved apiName (which itself may
    // contain slashes, e.g. `openai/openai/gpt-image-2`). Without this the
    // backend would send the numeric DB id as the model -> 401 model-not-found.
    final providerId = req.modelRef.substring(0, req.modelRef.indexOf('/'));
    // References go out as they were attached, every detail in them, such
    // as where a photo was taken, included (owner, 2026-11-27: "let's just
    // send the original attachment, do not remove anything").
    final references =
        req.references.isEmpty || ctx.backend.kind == ProviderKind.openai
        ? req.references
        : await compute(_encodeReferences, req.references);
    final resolved = req.copyWith(
      references: references,
      modelRef: '$providerId/${ctx.apiName}',
      endpoint: effective.imageEndpoint,
      paramStyle: effective.imageParamStyle,
    );

    // Native `n`: one call. Otherwise fan out n single-image calls in parallel.
    final calls = caps.nativeMultiN ? 1 : resolved.n;
    final perCall = caps.nativeMultiN ? resolved : resolved.copyWith(n: 1);
    AppLog.log(
      'image',
      'generate model=${ctx.apiName} kind=${ctx.backend.kind.name} '
          'endpoint=${effective.imageEndpoint.name} style=${effective.imageParamStyle.name} '
          'n=${req.n} calls=$calls refs=${req.references.length} '
          'aspect=${req.aspectRatio} size=${req.size} imageSize=${req.imageSize}',
    );

    final controller = StreamController<ImageServiceEvent>();
    var nextIndex = 0;

    // Each fan-out call drains its backend stream fully (awaiting saves inline,
    // so a result is never dropped by an early close), then completes. When all
    // calls complete we emit the single terminal Done.
    Future<void> runCall() async {
      await for (final ev in ctx.backend.generate(
        perCall,
        ctx.creds,
        cancelToken: token,
      )) {
        if (controller.isClosed) return;
        switch (ev) {
          case ImageResult(:final image, :final text):
            // Re-index across the fan-out so candidates are 0..n-1 globally.
            final index = nextIndex++;
            try {
              final fileId = await _attachments.save(
                bytes: image.bytes,
                mime: image.mime,
              );
              if (!controller.isClosed) {
                controller.add(
                  ImageSaved(
                    SavedImage(
                      fileId: fileId,
                      mime: image.mime,
                      index: index,
                      text: text,
                    ),
                  ),
                );
              }
            } catch (e, stack) {
              AppLog.error('image', 'Failed to save generated image', e, stack);
              if (!controller.isClosed) {
                controller.add(
                  ImageServiceError(
                    const LlmError(LlmErrorKind.unknown, 'draw:image-save'),
                    index: index,
                  ),
                );
              }
            }
          case ImageProgress(:final fraction, :final index):
            controller.add(
              ImageServiceProgress(fraction: fraction, index: index),
            );
          case ImageGenError(:final error, :final index):
            AppLog.error(
              'image',
              'backend error kind=${error.kind.name} idx=$index',
              error,
            );
            controller.add(ImageServiceError(error, index: index));
          case ImageGenDone():
            break; // this call's stream is done
        }
      }
    }

    unawaited(
      Future.wait([for (var c = 0; c < calls; c++) runCall()])
          .then((_) {
            if (!controller.isClosed) {
              controller.add(const ImageServiceDone());
              controller.close();
            }
          })
          .catchError((Object e) {
            if (!controller.isClosed) {
              controller.add(
                ImageServiceError(
                  e is LlmError ? e : LlmError(LlmErrorKind.unknown, '$e'),
                ),
              );
              controller.add(const ImageServiceDone());
              controller.close();
            }
          }),
    );

    yield* controller.stream;
  }

  Future<_Resolved> _resolve(String modelRef) async {
    final slash = modelRef.indexOf('/');
    if (slash < 0) {
      throw const LlmError(LlmErrorKind.badRequest, 'invalid modelRef');
    }
    final providerId = modelRef.substring(0, slash);
    final modelId = modelRef.substring(slash + 1);

    final providers = await _providers.allProviders();
    final ent.Provider provider;
    try {
      provider = providers.firstWhere((p) => p.id == providerId);
    } on StateError {
      throw const LlmError(LlmErrorKind.badRequest, 'provider not found');
    }
    if (provider.baseUrl.trim().isEmpty) {
      throw const LlmError(
        LlmErrorKind.badRequest,
        'No Base URL configured.',
        providerCode: 'invalid_base_url',
      );
    }

    final models = await _providers.modelsFor(providerId);
    final ent.Model model;
    try {
      model = models.firstWhere((m) => m.id == modelId);
    } on StateError {
      throw const LlmError(LlmErrorKind.badRequest, 'model not found');
    }

    final backend = _backends[provider.kind];
    if (backend == null) {
      throw const LlmError(
        LlmErrorKind.badRequest,
        'no image backend for this provider',
      );
    }

    // A provider saved without a key sends none.
    final apiKey = provider.keyless ? '' : await _keys.read(provider.keyRef);
    if (apiKey == null || (apiKey.isEmpty && !provider.keyless)) {
      throw const LlmError(LlmErrorKind.authInvalid, 'no API key configured');
    }

    return _Resolved(
      backend,
      ProviderCredentials(
        apiKey: apiKey,
        baseUrl: requireConfiguredRemoteEndpoint(
          provider.baseUrl,
          withKey: apiKey.isNotEmpty,
        ),
        extraHeaders: provider.extraHeaders,
      ),
      model.apiName,
      model.caps,
    );
  }

  /// Capabilities for a model — built from the model's stored config
  /// ([ModelCapabilities]), so the UI offers exactly the values that model
  /// supports (per-model, editable, no hardcoding). Returns null if unresolved.
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async {
    try {
      final ctx = await _resolve(modelRef);
      return capabilitiesFromConfig(ctx.caps, ctx.apiName);
    } on LlmError {
      return null;
    } on EndpointSecurityException {
      return null;
    }
  }

  /// The same model-aware choices used at dispatch, without needing credentials
  /// merely to edit an agent preset.
  static ImageCapabilities capabilitiesFromConfig(
    ent.ModelCapabilities caps,
    String apiName,
  ) => _capsFromConfig(_effectiveImageCaps(caps, apiName));

  /// Backfills absent legacy transport and size lists without replacing an
  /// explicit endpoint or resolution tiers. New models remain config-driven.
  static ent.ModelCapabilities _effectiveImageCaps(
    ent.ModelCapabilities c,
    String apiName,
  ) {
    if (!c.imageGen) return c;
    final hasParams = c.imageSizes.isNotEmpty || c.imageAspectRatios.isNotEmpty;
    if (hasParams && c.hasImageEndpoint) return c;
    final seed = ent.ModelCapabilities.infer(apiName);
    return c.copyWith(
      imageEndpoint: c.hasImageEndpoint ? null : seed.imageEndpoint,
      imageParamStyle: hasParams ? null : seed.imageParamStyle,
      imageSizes: hasParams ? null : seed.imageSizes,
      imageAspectRatios: hasParams ? null : seed.imageAspectRatios,
      imageResolutions: !hasParams && c.imageResolutions.isEmpty
          ? seed.imageResolutions
          : null,
      imageNativeBatch: hasParams || c.hasImageEndpoint
          ? null
          : seed.imageNativeBatch,
    );
  }

  /// Maps the persisted per-model [ModelCapabilities] into the [ImageCapabilities]
  /// the UI/controller consume. Quality and masks require the size-style Images
  /// API; native batch (`n>1`) is an explicit per-model flag.
  static ImageCapabilities _capsFromConfig(ent.ModelCapabilities c) {
    final isSizeStyle =
        c.imageParamStyle == ImageParamStyle.size &&
        c.imageEndpoint == ImageEndpoint.images;
    return ImageCapabilities(
      sizes: c.imageSizes,
      aspectRatios: c.imageAspectRatios,
      imageSizes: c.imageResolutions,
      qualities: isSizeStyle
          ? const [
              ImageQuality.auto,
              ImageQuality.low,
              ImageQuality.medium,
              ImageQuality.high,
            ]
          : const [],
      maxReferences: c.imageEdit ? 4 : 0,
      supportsMask: isSizeStyle,
      nativeMultiN: c.imageNativeBatch,
      supportsEdit: c.imageEdit,
    );
  }
}

/// Each reference as it was attached, with its base64 (every provider but
/// OpenAI's upload).
List<ReferenceImage> _encodeReferences(List<ReferenceImage> references) => [
  for (final reference in references)
    ReferenceImage(
      bytes: reference.bytes,
      mime: reference.mime,
      originalBytes: reference.originalBytes,
      encoded: base64Encode(reference.bytes),
    ),
];

class _Resolved {
  _Resolved(this.backend, this.creds, this.apiName, this.caps);
  final ImageBackend backend;
  final ProviderCredentials creds;
  final String apiName;
  final ent.ModelCapabilities caps;
}

/// Service-level events: like [ImageGenEvent] but results are already persisted
/// to the attachment store ([ImageSaved] carries a fileId, not raw bytes).
sealed class ImageServiceEvent {
  const ImageServiceEvent();
}

class ImageServiceProgress extends ImageServiceEvent {
  const ImageServiceProgress({this.fraction, this.index});
  final double? fraction;
  final int? index;
}

class ImageSaved extends ImageServiceEvent {
  const ImageSaved(this.image);
  final SavedImage image;
}

class ImageServiceError extends ImageServiceEvent {
  const ImageServiceError(this.error, {this.index});
  final LlmError error;
  final int? index;
}

class ImageServiceDone extends ImageServiceEvent {
  const ImageServiceDone();
}
