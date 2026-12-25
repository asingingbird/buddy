import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

const _generationOnly = [
  'stable-diffusion-xl-1024-v1-0',
  'stabilityai/sdxl-turbo',
  'black-forest-labs/flux-1-schnell',
  'flux-pro-1.1',
  'grok-2-image-1212',
  'grok-imagine-image',
  'xai/grok-imagine-image-pro',
];

class _Draw extends DrawController {
  static bool versions = false;
  @override
  DrawState build() => DrawState(
    draft: const DrawDraft(modelRef: 'p/m'),
    capabilities: const ImageCapabilities(maxReferences: 4),
    attempts: [
      DrawAttempt(
        id: 'failed',
        request: const ImageRequest(modelRef: 'p/m', prompt: 'Failed picture'),
        failure: const DrawInterrupted(),
        versions: versions
            ? const [
                DrawAttempt(
                  id: 'v1',
                  request: ImageRequest(
                    modelRef: 'p/m',
                    prompt: 'Failed picture',
                  ),
                ),
                DrawAttempt(
                  id: 'v2',
                  request: ImageRequest(
                    modelRef: 'p/m',
                    prompt: 'Failed picture',
                  ),
                ),
              ]
            : const [],
      ),
    ],
  );
  void busy(bool value) => state = state.copyWith(generating: value);
}

void main() {
  test('LLM-46.1 repository decode refreshes heuristic editing only', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    for (final source in [null, ...CapabilitySource.values]) {
      final caps =
          const ModelCapabilities(
            imageGen: true,
            imageEdit: true,
            vision: true,
            reasoningOutput: true,
          ).stampProvenance({
            'imageEdit': ?source,
            'vision': CapabilitySource.inferred,
            'reasoningOutput': CapabilitySource.inferred,
          });
      await repo.upsertModel(
        Model(
          id: '$source',
          providerId: 'p',
          apiName: 'flux-1-schnell',
          displayName: 'Saved',
          caps: caps,
        ),
      );
    }
    final decoded = await repo.allModels();
    for (final model in decoded) {
      expect(model.caps.imageEdit, model.id != '${CapabilitySource.inferred}');
      expect(model.caps.imageGen, isTrue);
      expect(model.caps.vision, isTrue);
      expect(model.caps.reasoningOutput, isTrue);
      await repo.upsertModel(model);
    }
    expect(
      (await repo.allModels()).map((m) => m.caps.imageEdit),
      decoded.map((m) => m.caps.imageEdit),
    );
  });
  for (final name in _generationOnly) {
    test('LLM-46.1 generation-only inference $name', () {
      final caps = ModelCapabilities.infer(name);
      expect(caps.imageGen, isTrue);
      expect(caps.imageEdit, isFalse);
    });
    test('LLM-46.1 refresh only saved heuristic edit $name', () {
      for (final source in [null, ...CapabilitySource.values]) {
        final old = ModelCapabilities(
          imageGen: true,
          imageEdit: true,
        ).stampProvenance({'imageEdit': ?source});
        // Dynamic lookup lets the regression compile on the pre-rename tree.
        final dynamic saved = ModelCapabilities.fromJson(old.toJson());
        final refreshed =
            saved.refreshCapabilityInference(name) as ModelCapabilities;
        expect(
          refreshed.imageEdit,
          source != CapabilitySource.inferred,
          reason: '$name $source',
        );
        expect(refreshed.imageGen, isTrue);
        expect(refreshed.capabilityProvenance['imageEdit']?.source, source);
        expect(
          ModelCapabilities.fromJson(refreshed.toJson()).imageEdit,
          refreshed.imageEdit,
        );
      }
    });
  }
  for (final name in [
    'gpt-image-1',
    'flux-1-kontext-pro',
    'flux-2-dev',
    'gemini-2.5-flash-image',
  ]) {
    test('LLM-46.1 retains editing inference $name', () {
      expect(ModelCapabilities.infer(name).imageEdit, isTrue);
    });
  }
  for (final name in [
    'grok-2-image',
    'grok-2-image-1212',
    'grok-imagine-image',
    'grok-imagine-image-pro',
    'gpt-image-1',
    'gpt-image-1.5',
    'unknown-image',
    'grok-imagine-video',
  ]) {
    for (final inline in [true, false]) {
      test('DRAW-34 request and response $name inline=$inline', () async {
        final requests = <RequestOptions>[];
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                requests.add(options);
                handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: {
                      'data': [
                        inline
                            ? {
                                'b64_json':
                                    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==',
                              }
                            : {'url': 'https://other.example/picture.png'},
                      ],
                    },
                  ),
                );
              },
            ),
          );
        final events = await OpenAiCompatibleImageBackend(dio: dio)
            .generate(
              ImageRequest(
                modelRef: 'p/$name',
                prompt: 'picture',
                endpoint: ImageEndpoint.images,
              ),
              const ProviderCredentials(
                baseUrl: 'https://provider.example/v1',
                apiKey: 'test',
              ),
              cancelToken: CancelToken(),
            )
            .toList();
        expect(requests, hasLength(1));
        final supported =
            name.startsWith('grok-2-image') ||
            name.startsWith('grok-imagine-image');
        expect(
          (jsonDecode(requests.single.data as String)
              as Map)['response_format'],
          supported ? 'b64_json' : null,
        );
        expect(
          events.whereType<ImageResult>(),
          inline ? hasLength(1) : isEmpty,
        );
        if (!inline) {
          expect(
            events.whereType<ImageGenError>().single.error.toString(),
            contains('draw:output-unreadable'),
          );
        }
      });
    }
  }
  test('DOC-V11 design explicitly scopes short-name exception', () {
    final design = File('DESIGN.md').readAsStringSync();
    expect(design, contains('Draw prompt/card'));
    expect(
      design,
      contains(
        'Workshop message MessageActions and Scribe result MessageActions',
      ),
    );
    expect(
      design,
      contains('Use as reference buttons are not included in this exception'),
    );
  });
  for (final versioned in [false, true]) {
    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets('REG-291.15 idle busy idle footprint $versioned $locale', (
        tester,
      ) async {
        _Draw.versions = versioned;
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            drawControllerProvider.overrideWith(_Draw.new),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          l10nProviderHost(c, const DrawScreen(), locale: locale),
        );
        await tester.pumpAndSettle();
        final footer = find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_AttemptFooter',
        );
        final idle = tester.getSize(footer);
        final retry = locale.languageCode == 'zh' ? '重试' : 'Retry';
        expect(findTooltip(retry), findsOneWidget);
        bool namedRetry() => semanticsStops(tester).any((n) {
          final d = n.getSemanticsData();
          return d.tooltip == retry || d.label.split('\n').contains(retry);
        });
        expect(namedRetry(), isTrue);
        (c.read(drawControllerProvider.notifier) as _Draw).busy(true);
        await tester.pump();
        expect(tester.getSize(footer), idle);
        expect(findTooltip(retry).hitTestable(), findsNothing);
        expect(namedRetry(), isFalse);
        final hidden = tester.widget<Visibility>(
          find.descendant(of: footer, matching: find.byType(Visibility)).first,
        );
        expect(hidden.maintainInteractivity, isFalse);
        expect(hidden.maintainSemantics, isFalse);
        (c.read(drawControllerProvider.notifier) as _Draw).busy(false);
        await tester.pumpAndSettle();
        expect(tester.getSize(footer), idle);
        expect(findTooltip(retry), findsOneWidget);
        semantics.dispose();
      });
    }
  }
}
