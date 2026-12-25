import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final name in [
    'claude-fable-5',
    'claude-fable-5-1',
    'claude-mythos-5',
    'claude-mythos-5-1',
    'anthropic/claude-mythos-5-1',
  ]) {
    test('LLM19 $name offers image/PDF inputs and thinking', () {
      final caps = ModelCapabilities.infer(name);
      expect(caps.vision, isTrue);
      expect(caps.documents, isTrue);
      expect(caps.acceptsReasoningEffort, isTrue);
      expect(caps.reasoningOutput, isTrue);
    });
  }
  test('Haiku 4.5 infers thinking; Claude 3 and 3.5 Haiku do not', () {
    for (final name in [
      'claude-haiku-4-5',
      'claude-haiku-4-5-20251001',
      'anthropic/claude-haiku-4.5',
    ]) {
      final caps = ModelCapabilities.infer(name);
      expect(caps.acceptsReasoningEffort, isTrue, reason: name);
      expect(caps.reasoningOutput, isTrue, reason: name);
    }
    for (final name in [
      'claude-3-haiku-20240307',
      'claude-3-5-haiku-20241022',
      'claude-3-5-haiku-latest',
    ]) {
      expect(
        ModelCapabilities.infer(name).acceptsReasoningEffort,
        isFalse,
        reason: name,
      );
    }
  });
  test(
    'saved Fable 5 and Mythos 5 gain inferred image/PDF input, never over a set or detected value',
    () {
      for (final name in ['claude-fable-5-1', 'vendor.claude-mythos-5']) {
        final guessed = const ModelCapabilities().stampProvenance(const {
          'vision': CapabilitySource.inferred,
          'documents': CapabilitySource.inferred,
        });
        final refreshed = guessed.refreshCapabilityInference(name);
        expect(refreshed.vision, isTrue, reason: name);
        expect(refreshed.documents, isTrue, reason: name);
        expect(
          refreshed.capabilityProvenance['vision']?.source,
          CapabilitySource.inferred,
        );
        for (final source in [
          null,
          CapabilitySource.manual,
          CapabilitySource.probed,
          CapabilitySource.runtimeLearned,
        ]) {
          final saved = source == null
              ? const ModelCapabilities()
              : const ModelCapabilities().stampProvenance({
                  'vision': source,
                  'documents': source,
                });
          final kept = saved.refreshCapabilityInference(name);
          expect(kept.vision, isFalse, reason: '$name $source');
          expect(kept.documents, isFalse, reason: '$name $source');
        }
      }
    },
  );
  test('infer flags vision for known multimodal models', () {
    expect(ModelCapabilities.infer('gpt-4o').vision, isTrue);
    expect(ModelCapabilities.infer('claude-3-5-sonnet-latest').vision, isTrue);
    expect(ModelCapabilities.infer('gemini-2.0-flash').vision, isTrue);
    expect(ModelCapabilities.infer('qwen2.5-vl-7b').vision, isTrue);
    expect(ModelCapabilities.infer('vendor/nano-12b-v2-vl').vision, isTrue);
  });

  test('infer leaves vision off for text-only models', () {
    expect(ModelCapabilities.infer('text-embedding-3-large').vision, isFalse);
    expect(ModelCapabilities.infer('deepseek-v3').vision, isFalse);
  });

  test('infer flags documents + reasoning + imageGen appropriately', () {
    expect(ModelCapabilities.infer('claude-opus-4').documents, isTrue);
    expect(ModelCapabilities.infer('o3-mini').acceptsReasoningEffort, isTrue);
    expect(
      ModelCapabilities.infer('deepseek-r1').acceptsReasoningEffort,
      isTrue,
    );
    expect(ModelCapabilities.infer('gpt-image-1').imageGen, isTrue);
    expect(ModelCapabilities.infer('dall-e-3').imageGen, isTrue);
  });

  group('versioned OpenAI capabilities', () {
    test('GPT5 and later infer image/PDF/reasoning without audio or video', () {
      for (final model in [
        'gpt-5.1',
        'gpt-5.2',
        'gpt-5.4',
        'gpt-6-astra',
        'gateway/openai/gpt-6.1-sol',
        'GPT-6.1-TERRA-2026-10-27',
        'gpt-10.1-sol',
      ]) {
        final caps = ModelCapabilities.infer(model);
        expect(caps.vision, isTrue, reason: model);
        expect(caps.documents, isTrue, reason: model);
        expect(caps.acceptsReasoningEffort, isTrue, reason: model);
        expect(caps.reasoningOutput, isTrue, reason: model);
        expect(caps.video, isFalse, reason: model);
        expect(caps.audioIn, isFalse, reason: model);
        expect(caps.imageGen, isFalse, reason: model);
      }
      final sol = ModelCapabilities.infer('gpt-6.1-sol');
      expect(sol.supportedReasoningLevels, [
        'low',
        'medium',
        'high',
        'xhigh',
        'max',
      ]);
      expect(
        sol.capabilityProvenance['supportedReasoningLevels']?.source,
        CapabilitySource.inferred,
      );
      expect(
        ModelCapabilities.infer(
          'vendor/gpt-6-router/text-model',
        ).acceptsReasoningEffort,
        isFalse,
      );
    });

    test(
      'full o1/o3 and o4-mini accept images/PDF, text-only variants do not',
      () {
        for (final model in [
          'o1',
          'o1-2024-12-17',
          'o3',
          'o3-pro',
          'o4-mini',
        ]) {
          final caps = ModelCapabilities.infer(model);
          expect(caps.vision, isTrue, reason: model);
          expect(caps.documents, isTrue, reason: model);
          expect(caps.supportedReasoningLevels, ['low', 'medium', 'high']);
        }
        for (final model in ['o1-mini', 'o1-preview', 'o3-mini']) {
          final caps = ModelCapabilities.infer(model);
          expect(caps.vision, isFalse, reason: model);
          expect(caps.documents, isFalse, reason: model);
        }
      },
    );

    test(
      'refresh migrates inferred inputs, reasoning and tiers, preserving rejections',
      () {
        final old =
            const ModelCapabilities(
              supportedReasoningLevels: ['minimal', 'low', 'medium', 'high'],
              unsupportedReasoningLevels: ['low'],
              learnedUnsupportedReasoningLevels: ['max'],
              learnedRejectedParameters: {'temperature': 'medium'},
            ).stampProvenance(const {
              'vision': CapabilitySource.inferred,
              'documents': CapabilitySource.inferred,
              'acceptsReasoningEffort': CapabilitySource.inferred,
              'reasoningOutput': CapabilitySource.inferred,
              'supportedReasoningLevels': CapabilitySource.inferred,
            });
        final refreshed = old.refreshCapabilityInference(
          'gateway/openai/gpt-6.1-sol',
        );
        expect(refreshed.vision, isTrue);
        expect(refreshed.documents, isTrue);
        expect(refreshed.acceptsReasoningEffort, isTrue);
        expect(refreshed.reasoningOutput, isTrue);
        expect(refreshed.supportedReasoningLevels, [
          'low',
          'medium',
          'high',
          'xhigh',
          'max',
        ]);
        expect(refreshed.availableReasoningEfforts, [
          ReasoningEffort.medium,
          ReasoningEffort.high,
          ReasoningEffort.xhigh,
        ]);
        expect(refreshed.unsupportedReasoningLevels, ['low']);
        expect(refreshed.learnedUnsupportedReasoningLevels, ['max']);
        expect(refreshed.learnedRejectedParameters, {'temperature': 'medium'});
        expect(
          identical(
            refreshed.refreshCapabilityInference('gpt-6.1-sol'),
            refreshed,
          ),
          isTrue,
        );
      },
    );

    test(
      'refresh never replaces manual, probed, learned or unattributed values',
      () {
        for (final source in [
          null,
          CapabilitySource.manual,
          CapabilitySource.probed,
          CapabilitySource.runtimeLearned,
        ]) {
          var saved = const ModelCapabilities(
            supportedReasoningLevels: ['minimal'],
          );
          if (source != null) {
            saved = saved.stampProvenance({
              for (final field in [
                'vision',
                'documents',
                'acceptsReasoningEffort',
                'reasoningOutput',
                'supportedReasoningLevels',
              ])
                field: source,
            });
          }
          final refreshed = saved.refreshCapabilityInference('gpt-6-astra');
          expect(identical(refreshed, saved), isTrue, reason: '$source');
          expect(refreshed.vision, isFalse);
          expect(refreshed.documents, isFalse);
          expect(refreshed.acceptsReasoningEffort, isFalse);
          expect(refreshed.reasoningOutput, isFalse);
          expect(refreshed.supportedReasoningLevels, ['minimal']);
        }
      },
    );

    test(
      'model-aware pickers intersect docs while preserving persisted overrides',
      () {
        final saved =
            const ModelCapabilities(
              acceptsReasoningEffort: true,
              supportedReasoningLevels: [
                'minimal',
                'low',
                'high',
                'xhigh',
                'max',
              ],
              learnedUnsupportedReasoningLevels: ['high'],
            ).stampProvenance(const {
              'supportedReasoningLevels': CapabilitySource.probed,
            });
        expect(saved.availableReasoningEffortsForModel('gpt-5.1'), [
          ReasoningEffort.low,
        ]);
        expect(saved.availableReasoningEffortsForModel('gpt-5.4'), [
          ReasoningEffort.low,
          ReasoningEffort.xhigh,
        ]);
        expect(saved.availableReasoningEffortsForModel('gpt-6-astra'), [
          ReasoningEffort.low,
          ReasoningEffort.xhigh,
          ReasoningEffort.max,
        ]);
        expect(
          saved.availableReasoningEffortsForModel('unknown-compatible'),
          saved.availableReasoningEfforts,
        );
        expect(saved.supportedReasoningLevels, [
          'minimal',
          'low',
          'high',
          'xhigh',
          'max',
        ]);
        expect(
          saved.refreshCapabilityInference('gpt-5.1').supportedReasoningLevels,
          saved.supportedReasoningLevels,
        );
        final rejected = saved.copyWith(
          learnedUnsupportedReasoningLevels: ['low', 'high', 'xhigh', 'max'],
        );
        expect(
          rejected.availableReasoningEffortsForModel('gpt-6-astra'),
          isEmpty,
        );
      },
    );

    test(
      'xhigh and max retain identity through JSON and nearest-level coercion',
      () {
        final restored = ModelCapabilities.fromJson(
          ModelCapabilities.infer('gpt-6.1-terra').toJson(),
        );
        expect(
          restored.availableReasoningEfforts,
          containsAll([ReasoningEffort.xhigh, ReasoningEffort.max]),
        );
        expect(
          restored.closestReasoningEffort(ReasoningEffort.xhigh),
          ReasoningEffort.xhigh,
        );
        expect(
          restored.closestReasoningEffort(ReasoningEffort.max),
          ReasoningEffort.max,
        );
        expect(
          ModelCapabilities.infer(
            'gpt-5.4',
          ).closestReasoningEffort(ReasoningEffort.max),
          ReasoningEffort.xhigh,
        );
        expect(
          ModelCapabilities.infer(
            'gpt-5.1',
          ).closestReasoningEffort(ReasoningEffort.minimal),
          ReasoningEffort.low,
        );
      },
    );
  });

  // The same resolution picks the effort bar's label and the sent request.
  test('LLM-22.1 legacy Claude reads and sends a saved XHigh as High', () {
    for (final apiName in [
      'claude-sonnet-4-5',
      'anthropic/claude-sonnet-4.5',
    ]) {
      final caps = ModelCapabilities.infer(apiName);
      expect(
        caps.availableReasoningEffortsForModel(apiName),
        isNot(contains(ReasoningEffort.xhigh)),
        reason: apiName,
      );
      expect(
        caps.closestReasoningEffort(ReasoningEffort.xhigh, apiName: apiName),
        ReasoningEffort.high,
        reason: apiName,
      );
      expect(
        caps.closestReasoningEffort(ReasoningEffort.max, apiName: apiName),
        ReasoningEffort.max,
        reason: apiName,
      );
    }
  });

  test('infer splits imageGen vs imageEdit', () {
    // gpt-image-1 generates AND edits.
    final gptImage = ModelCapabilities.infer('gpt-image-1');
    expect(gptImage.imageGen, isTrue);
    expect(gptImage.imageEdit, isTrue);
    // DALL·E-3 generates only (no edits endpoint).
    final dalle3 = ModelCapabilities.infer('dall-e-3');
    expect(dalle3.imageGen, isTrue);
    expect(dalle3.imageEdit, isFalse);
    // Imagen generates only.
    final imagen = ModelCapabilities.infer('imagen-3.0-generate');
    expect(imagen.imageGen, isTrue);
    expect(imagen.imageEdit, isFalse);
    // Gemini image models do both.
    final gem = ModelCapabilities.infer('gemini-3-pro-image-preview');
    expect(gem.imageGen, isTrue);
    expect(gem.imageEdit, isTrue);
    // Plain chat model: neither.
    final chat = ModelCapabilities.infer('gemini-2.5-pro');
    expect(chat.imageGen, isFalse);
    expect(chat.imageEdit, isFalse);
  });

  test('infer flags imageGen for Gemini image models incl. new naming', () {
    expect(ModelCapabilities.infer('gemini-2.5-flash-image').imageGen, isTrue);
    expect(
      ModelCapabilities.infer('gemini-3-pro-image-preview').imageGen,
      isTrue,
    );
    // vendor-prefixed (provider route) form
    expect(
      ModelCapabilities.infer(
        'gateway/google/gemini-3-pro-image-preview',
      ).imageGen,
      isTrue,
    );
    expect(ModelCapabilities.infer('imagen-3.0-generate').imageGen, isTrue);
    // plain text Gemini should NOT be flagged
    expect(ModelCapabilities.infer('gemini-2.5-pro').imageGen, isFalse);
  });

  test(
    'Gemini 4 and newer infer the same multimodal reasoning capabilities',
    () {
      for (final name in [
        'gateway/google/gemini-4-argon',
        'models/gemini-12-pro',
      ]) {
        final caps = ModelCapabilities.infer(name);
        expect(caps.vision, isTrue);
        expect(caps.documents, isTrue);
        expect(caps.video, isTrue);
        expect(caps.acceptsReasoningEffort, isTrue);
        expect(caps.reasoningOutput, isTrue);
        expect(caps.imageGen, isFalse);
      }
    },
  );

  test(
    'Nano Banana routed names infer image generation/editing and resolutions',
    () {
      for (final name in [
        'gateway/google/gemini-nano-banana-2.1',
        'nano-banana-2',
        'vendor/nano-banana-pro',
      ]) {
        final caps = ModelCapabilities.infer(name);
        expect(caps.imageGen, isTrue);
        expect(caps.imageEdit, isTrue);
        expect(caps.imageResolutions, ['1K', '2K', '4K']);
        expect(caps.imageAspectRatios, contains('16:9'));
        expect(caps.imageNativeBatch, isFalse);
      }
      final legacy = ModelCapabilities.infer('nano-banana');
      expect(legacy.imageGen, isTrue);
      expect(legacy.imageEdit, isTrue);
      expect(legacy.imageResolutions, isEmpty);
      expect(
        ModelCapabilities.infer('gemini-nano-banana-2.1').imageAspectRatios,
        hasLength(14),
      );
    },
  );

  test('copyWith overrides only the given flags', () {
    const base = ModelCapabilities(vision: true, documents: false);
    final c = base.copyWith(documents: true);
    expect(c.vision, isTrue);
    expect(c.documents, isTrue);
  });

  test('learned parameter overrides round-trip and can be cleared', () {
    const caps = ModelCapabilities(
      learnedRejectedParameters: {'reasoning': null},
      learnedOverrideGeneration: 2,
    );
    final restored = ModelCapabilities.fromJson(caps.toJson());
    expect(restored.learnedRejectedParameters, {'reasoning': null});
    expect(restored.learnedOverrideGeneration, 2);
    expect(
      restored
          .copyWith(clearLearnedRejectedParameters: true)
          .learnedRejectedParameters,
      isEmpty,
    );
    expect(
      ModelCapabilities.fromJson({
        'learnedRejectedParameters': {'future': 3},
      }).learnedRejectedParameters,
      isEmpty,
    );
  });

  test('unsupported reasoning levels map to the closest supported level', () {
    const caps = ModelCapabilities(
      acceptsReasoningEffort: true,
      supportedReasoningLevels: ['low', 'medium', 'high'],
      unsupportedReasoningLevels: ['minimal', 'max'],
    );
    expect(
      caps.closestReasoningEffort(ReasoningEffort.minimal),
      ReasoningEffort.low,
    );
    expect(
      caps.closestReasoningEffort(ReasoningEffort.max),
      ReasoningEffort.high,
    );
  });

  test('no remaining reasoning level omits the parameter', () {
    const caps = ModelCapabilities(
      acceptsReasoningEffort: true,
      supportedReasoningLevels: ['high'],
    );
    expect(
      caps.closestReasoningEffort(
        ReasoningEffort.high,
        additionallyUnsupported: {ReasoningEffort.high},
      ),
      isNull,
    );
  });

  test('learned rejection can exhaust an auto-detected supported set', () {
    const caps = ModelCapabilities(
      acceptsReasoningEffort: true,
      supportedReasoningLevels: ['high'],
      learnedUnsupportedReasoningLevels: ['high'],
    );
    expect(caps.availableReasoningEfforts, isEmpty);
    expect(caps.closestReasoningEffort(ReasoningEffort.high), isNull);
  });

  group('per-model image params (config-driven, per-model)', () {
    test(
      'gpt-image seeds Images endpoint + concrete sizes + size style + native batch',
      () {
        final c = ModelCapabilities.infer('openai/openai/gpt-image-2');
        expect(c.imageEndpoint, ImageEndpoint.images);
        expect(c.imageParamStyle, ImageParamStyle.size);
        expect(c.imageSizes, contains('1024x1024'));
        expect(c.imageAspectRatios, isEmpty);
        expect(c.imageNativeBatch, isTrue);
      },
    );

    test('dall-e-3 seeds its own size set (different from gpt-image)', () {
      final c = ModelCapabilities.infer('dall-e-3');
      expect(c.imageEndpoint, ImageEndpoint.images);
      expect(c.imageSizes, contains('1792x1024'));
      expect(c.imageSizes, isNot(contains('1536x1024')));
    });

    test(
      'gemini image: Images endpoint + imageConfig style + no native batch',
      () {
        final c = ModelCapabilities.infer(
          'gateway/google/gemini-3-pro-image-preview',
        );
        // Unified onto the Images endpoints, but keeps the imageConfig param
        // style and fans out (Gemini rejects n>1).
        expect(c.imageEndpoint, ImageEndpoint.images);
        expect(c.imageParamStyle, ImageParamStyle.imageConfig);
        expect(c.imageAspectRatios, contains('16:9'));
        expect(c.imageResolutions, contains('2K'));
        expect(c.imageSizes, isEmpty);
        expect(c.imageNativeBatch, isFalse);
      },
    );

    test('image params survive JSON round-trip', () {
      final c = ModelCapabilities.infer('openai/openai/gpt-image-2');
      final back = ModelCapabilities.fromJson(c.toJson());
      expect(back.imageEndpoint, c.imageEndpoint);
      expect(back.imageParamStyle, c.imageParamStyle);
      expect(back.imageSizes, c.imageSizes);
      expect(back.imageAspectRatios, c.imageAspectRatios);
      expect(back.imageResolutions, c.imageResolutions);
      expect(back.imageNativeBatch, c.imageNativeBatch);
    });

    test('acceptsTemperature defaults true and round-trips', () {
      const on = ModelCapabilities(acceptsTemperature: true);
      const off = ModelCapabilities(acceptsTemperature: false);
      expect(
        ModelCapabilities.fromJson(on.toJson()).acceptsTemperature,
        isTrue,
      );
      expect(
        ModelCapabilities.fromJson(off.toJson()).acceptsTemperature,
        isFalse,
      );
      // Missing key (pre-field configs) defaults to true.
      expect(ModelCapabilities.fromJson(const {}).acceptsTemperature, isTrue);
    });

    test('legacy config without image params defaults safely', () {
      // A model row saved before these fields existed.
      final c = ModelCapabilities.fromJson({'imageGen': true});
      expect(c.imageParamStyle, ImageParamStyle.imageConfig);
      expect(c.imageSizes, isEmpty);
      expect(c.imageNativeBatch, isFalse);
    });

    test('user can override the seeded lists via copyWith', () {
      final c = ModelCapabilities.infer(
        'gpt-image-2',
      ).copyWith(imageSizes: ['512x512']);
      expect(c.imageSizes, ['512x512']);
    });
  });

  group('capability provenance', () {
    test('infer() stamps every field it sets as inferred', () {
      final c = ModelCapabilities.infer('gpt-4o');
      expect(
        c.capabilityProvenance['vision']?.source,
        CapabilitySource.inferred,
      );
      expect(
        c.capabilityProvenance['acceptsReasoningEffort']?.source,
        CapabilitySource.inferred,
      );
      expect(
        c.capabilityProvenance['imageGen']?.source,
        CapabilitySource.inferred,
      );
      // Every entry has a real timestamp, not a placeholder.
      expect(c.capabilityProvenance['vision']!.updatedAtMs, greaterThan(0));
    });

    test(
      'stampProvenance merges over existing entries without erasing them',
      () {
        final first = const ModelCapabilities().stampProvenance(const {
          'vision': CapabilitySource.probed,
        }, at: DateTime.fromMillisecondsSinceEpoch(1000));
        final second = first.stampProvenance(const {
          'documents': CapabilitySource.manual,
        }, at: DateTime.fromMillisecondsSinceEpoch(2000));
        expect(
          second.capabilityProvenance['vision']?.source,
          CapabilitySource.probed,
        );
        expect(second.capabilityProvenance['vision']?.updatedAtMs, 1000);
        expect(
          second.capabilityProvenance['documents']?.source,
          CapabilitySource.manual,
        );
        expect(second.capabilityProvenance['documents']?.updatedAtMs, 2000);
      },
    );

    test('re-stamping the same field overwrites its provenance', () {
      final probed = const ModelCapabilities().stampProvenance(const {
        'reasoningOutput': CapabilitySource.probed,
      }, at: DateTime.fromMillisecondsSinceEpoch(1000));
      final learned = probed.stampProvenance(const {
        'reasoningOutput': CapabilitySource.runtimeLearned,
      }, at: DateTime.fromMillisecondsSinceEpoch(5000));
      expect(
        learned.capabilityProvenance['reasoningOutput']?.source,
        CapabilitySource.runtimeLearned,
      );
      expect(
        learned.capabilityProvenance['reasoningOutput']?.updatedAtMs,
        5000,
      );
    });

    test('provenance round-trips through toJson/fromJson', () {
      final caps = const ModelCapabilities(vision: true).stampProvenance(const {
        'vision': CapabilitySource.manual,
      }, at: DateTime.fromMillisecondsSinceEpoch(42));
      final restored = ModelCapabilities.fromJson(caps.toJson());
      expect(restored.vision, isTrue);
      expect(
        restored.capabilityProvenance['vision']?.source,
        CapabilitySource.manual,
      );
      expect(restored.capabilityProvenance['vision']?.updatedAtMs, 42);
    });

    test('a config saved before provenance existed decodes to an empty map '
        '(backward compatible)', () {
      expect(
        ModelCapabilities.fromJson(const {'vision': true}).capabilityProvenance,
        isEmpty,
      );
    });

    test('unrecognized provenance shapes are dropped, not fatal', () {
      final restored = ModelCapabilities.fromJson({
        'capabilityProvenance': {
          'vision': {'source': 'manual', 'updatedAtMs': 10},
          'documents': {'source': 'not-a-real-source', 'updatedAtMs': 10},
          'video': 'not-even-a-map',
          'imageGen': {'source': 'manual'}, // missing updatedAtMs
        },
      });
      expect(restored.capabilityProvenance.keys, ['vision']);
      expect(restored.capabilityProvenance['vision']?.updatedAtMs, 10);
    });

    test('CapabilityProvenance itself round-trips through toJson', () {
      const p = CapabilityProvenance(
        source: CapabilitySource.probed,
        updatedAtMs: 123,
      );
      final back = CapabilityProvenance.tryFromJson(p.toJson());
      expect(back?.source, CapabilitySource.probed);
      expect(back?.updatedAtMs, 123);
      expect(back?.updatedAt, DateTime.fromMillisecondsSinceEpoch(123));
    });
  });
}
