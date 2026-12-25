import 'dart:async';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_failure_panel.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_image_toolbar.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/image/image_provider_error.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Store extends AttachmentStore {
  _Store(super.db);
  final bytes = Uint8List.fromList(
    img.encodePng(img.Image(width: 80, height: 40)),
  );
  @override
  Future<Uint8List?> bytesOf(String id) async => bytes;
  @override
  Future<ImageSize?> dimensionsOf(String id) async => const ImageSize(80, 40);
}

class _Speech implements SpeechService {
  final events = StreamController<TtsEvent>.broadcast();
  String? text;
  String? language;
  bool available = true;
  int cancelled = 0;
  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      available
      ? const SpeechAvailability.available('fixture')
      : const SpeechAvailability.unavailable(SpeechRemedy.downloadModel);
  @override
  Stream<TtsEvent> speak(
    String text, {
    String? localeId,
    String? instruct,
    bool updateChatFallback = false,
  }) {
    this.text = text;
    language = localeId;
    events.onCancel = () => cancelled++;
    return events.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final dark in [false, true]) {
    // With reduced motion a working picture dims under its stage, not the
    // scan (IMG-13 A).
    testWidgets(
      'REG121.5 image remains under themed scrim with contrast dark=$dark',
      (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            attachmentStoreProvider.overrideWithValue(_Store(db)),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        final theme = dark ? AppTheme.dark() : AppTheme.light();
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const Scaffold(
              body: TranslateImageCard(
                reorderIndex: 0,
                canReorder: false,
                entry: ImageEntry(
                  id: 'working',
                  attachmentId: 'image',
                  phase: TranslatePhase.working,
                ),
              ),
            ),
            theme: theme,
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.runAsync(() async {
          for (
            var attempt = 0;
            attempt < 100 && find.byType(RawImage).evaluate().isEmpty;
            attempt++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump();
          }
        });
        final scrim = tester.widget<ColoredBox>(
          find.byKey(const ValueKey('translate-working-scrim')),
        );
        expect(scrim.color.a, closeTo(0.60, 0.01));
        expect(find.byType(RawImage), findsWidgets);
        expect(
          find.byKey(const ValueKey('translate-working-scan')),
          findsNothing,
        );
        final stage = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('translate-working-stage')),
            matching: find.byType(Text),
          ),
        );
        expect(stage.data, 'Reading text');
        final background = theme.colorScheme.surface;
        final foreground = stage.style!.color!;
        final luminances = [
          foreground.computeLuminance(),
          background.computeLuminance(),
        ]..sort();
        expect(
          (luminances.last + 0.05) / (luminances.first + 0.05),
          greaterThanOrEqualTo(4.5),
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  // IMG-13 A (owner, 2026-11-22): a picture being translated is scanned;
  // with reduced motion it dims under its stage instead.
  testWidgets('a working picture is scanned; with reduced motion it dims '
      'under its stage, reading text then translating', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    Future<void> show({List<List<double>> found = const []}) async {
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: SingleChildScrollView(
              child: TranslateImageCard(
                reorderIndex: 0,
                canReorder: false,
                entry: ImageEntry(
                  id: 'working',
                  attachmentId: 'image',
                  phase: TranslatePhase.working,
                  found: found,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        for (
          var attempt = 0;
          attempt < 100 && find.byType(RawImage).evaluate().length < 2;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
    }

    String? stage() =>
        find.byKey(const ValueKey('translate-working-stage')).evaluate().isEmpty
        ? null
        : tester
              .widget<Text>(
                find.descendant(
                  of: find.byKey(const ValueKey('translate-working-stage')),
                  matching: find.byType(Text),
                ),
              )
              .data;

    await show();
    expect(
      find.byKey(const ValueKey('translate-working-scan')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('translate-working-scrim')), findsNothing);
    expect(stage(), isNull);
    expect(
      tester
          .widget<TranslateImageOverlay>(find.byType(TranslateImageOverlay))
          .fadeChanges,
      isTrue,
    );

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await show();
    expect(find.byKey(const ValueKey('translate-working-scan')), findsNothing);
    expect(
      find.byKey(const ValueKey('translate-working-scrim')),
      findsOneWidget,
    );
    expect(stage(), 'Reading text');
    expect(
      tester
          .widget<TranslateImageOverlay>(find.byType(TranslateImageOverlay))
          .fadeChanges,
      isFalse,
    );
    await show(
      found: const [
        [0.1, 0.1, 0.5, 0.1],
      ],
    );
    expect(stage(), 'Translating');
    await tester.pumpWidget(const SizedBox());
  });

  // XC-71 line 6: iOS's Reduce Motion is not in MediaQuery; the card read
  // only Android's Remove animations, so on an iPhone the scan swept on.
  testWidgets('with iOS\'s Reduce Motion, turned on while it is scanned, a '
      'working picture dims under its stage', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const Scaffold(
          body: SingleChildScrollView(
            child: TranslateImageCard(
              reorderIndex: 0,
              canReorder: false,
              entry: ImageEntry(
                id: 'working',
                attachmentId: 'image',
                phase: TranslatePhase.working,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      for (
        var attempt = 0;
        attempt < 100 && find.byType(RawImage).evaluate().length < 2;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    expect(
      find.byKey(const ValueKey('translate-working-scan')),
      findsOneWidget,
    );

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();

    expect(find.byKey(const ValueKey('translate-working-scan')), findsNothing);
    expect(
      find.byKey(const ValueKey('translate-working-scrim')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });

  // IMG-10 B (owner, 2026-11-22): an image's walls reach its translated
  // pane and the viewer it opens; showing the original draws none.
  testWidgets('an image\'s walls reach its pane and its viewer', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    const walls = [
      [0.5, 0.0, 0.01, 1.0],
    ];
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const Scaffold(
          body: SingleChildScrollView(
            child: TranslateImageCard(
              reorderIndex: 0,
              canReorder: false,
              entry: ImageEntry(
                id: 'done',
                attachmentId: 'image',
                phase: TranslatePhase.done,
                walls: walls,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      for (
        var attempt = 0;
        attempt < 100 && find.byType(RawImage).evaluate().length < 2;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    List<List<double>> wallsShown() => tester
        .widget<TranslateImageOverlay>(find.byType(TranslateImageOverlay).last)
        .walls;
    expect(wallsShown(), walls);
    await tester.tap(find.byKey(const ValueKey('translate.target.done')));
    // The route's transition; the viewer's picture still decodes.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(TranslateImageViewer), findsOneWidget);
    expect(wallsShown(), walls);
    await tester.tap(find.byIcon(AppIcons.viewOriginal));
    await tester.pump();
    expect(wallsShown(), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('image panes render between the top bar and the bottom bar', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const Scaffold(
          body: SingleChildScrollView(
            child: TranslateImageCard(
              reorderIndex: 0,
              canReorder: false,
              entry: ImageEntry(
                id: 'done',
                attachmentId: 'image',
                phase: TranslatePhase.done,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      for (
        var attempt = 0;
        attempt < 100 && find.byType(RawImage).evaluate().length < 2;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    for (final source in [true, false]) {
      final node = tester
          .getSemantics(
            find.byKey(
              ValueKey('translate.${source ? 'source' : 'target'}.done'),
            ),
          )
          .getSemanticsData();
      expect(
        node.label,
        source ? 'Open original image' : 'Open translated image',
      );
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.hasAction(SemanticsAction.tap), isTrue);
    }
    final delete = tester.getRect(findTooltip('Delete'));
    final retry = tester.getRect(findTooltip('Retry'));
    for (final pane in find.byType(RawImage).evaluate()) {
      final rect = tester.getRect(find.byElementPredicate((e) => e == pane));
      expect(rect.top, greaterThanOrEqualTo(retry.bottom));
      expect(rect.bottom, lessThanOrEqualTo(delete.top));
    }
    // The top and bottom bars mirror each other: Retry and the delete sit
    // centred equally far from the card's top and bottom.
    final card = tester.getRect(
      find
          .ancestor(
            of: findTooltip('Delete'),
            matching: find.byWidgetPredicate(
              (w) => w is Container && w.decoration is BoxDecoration,
            ),
          )
          .first,
    );
    expect(
      card.bottom - delete.center.dy,
      closeTo(retry.center.dy - card.top, 0.5),
    );
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'TR23 whole-result Read aloud uses saved target and cancels on sheet close',
    (tester) async {
      final speech = _Speech();
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(speech),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: TranslateImageToolbar(
              entry: const ImageEntry(
                id: 'image',
                translationLanguage: TranslateLang.zh,
                resultText: '你好\n世界',
                boxes: [
                  OcrBox(box: [0, 0, 1, 1], src: 'Hello', tgt: '你好'),
                ],
              ),
              actions: TranslateImageActions(view: () {}, save: () {}),
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(AppIcons.extractedText));
      await tester.pumpAndSettle();
      expect(find.byIcon(AppIcons.copy), findsOneWidget);
      final read = tester.getRect(
        find.widgetWithIcon(MessageActionButton, AppIcons.readAloud),
      );
      final chip = tester.getSize(
        find
            .descendant(
              of: find.widgetWithIcon(MessageActionButton, AppIcons.readAloud),
              matching: find.byType(Material),
            )
            .last,
      );
      await tester.tap(find.byIcon(AppIcons.readAloud));
      await tester.pump();
      expect(speech.text, '你好\n世界');
      expect(speech.language, 'zh');
      // The Read chip's Stop is the same chip, in its place: the same
      // rounded-square highlight, with the Stop at the chip's icon size.
      final stop = find.byType(MessageActionStop);
      expect(tester.getRect(stop), read);
      expect(
        tester.getSize(
          find.descendant(of: stop, matching: find.byType(Material)).last,
        ),
        chip,
      );
      expect(
        tester.getSize(
          find.descendant(of: stop, matching: find.byType(StopGlyph)),
        ),
        const Size.square(kMessageActionIconSize),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(speech.cancelled, 1);
      await tester.runAsync(speech.events.close);
    },
  );

  test('TR23 image history preserves its translation target', () {
    const entry = ImageEntry(id: 'i', translationLanguage: TranslateLang.ja);
    expect(
      ImageEntry.fromJson(entry.toJson()).translationLanguage,
      TranslateLang.ja,
    );
    expect(
      entry.copyWith(resultText: 'x').translationLanguage,
      TranslateLang.ja,
    );
  });

  for (final locale in ['en', 'zh']) {
    testWidgets(
      'REG107 localized refusal and collapsed untrusted provider text $locale',
      (tester) async {
        final l10n = locale == 'en'
            ? AppLocalizationsEn()
            : AppLocalizationsZh();
        const detail =
            'Access denied; organisation verification required; api_key=[redacted]';
        await tester.pumpWidget(
          l10nHost(
            const Scaffold(
              body: DrawFailurePanel(
                failure: DrawBackendFailure(
                  ImageProviderError(
                    LlmErrorKind.badRequest,
                    detail,
                    httpStatus: 403,
                    providerDetails: detail,
                  ),
                ),
              ),
            ),
            locale: Locale(locale),
          ),
        );
        expect(find.text(l10n.drawAccessDenied), findsOneWidget);
        expect(find.byType(SelectableText), findsNothing);
        await tester.tap(find.text(l10n.drawProviderDetails));
        await tester.pumpAndSettle();
        final text = tester.widget<SelectableText>(find.byType(SelectableText));
        expect(text.data, detail);
      },
    );
  }

  test(
    'REG107 distinguishes moderation, access, size and invalid credentials',
    () {
      final l10n = AppLocalizationsEn();
      for (final sample in [
        (
          400,
          'moderation_blocked: content_policy_violation',
          l10n.drawSafetyBlocked,
        ),
        (403, 'Your organisation must be verified', l10n.drawAccessDenied),
        (400, 'Unsupported size: 100x100', l10n.drawInvalidSize),
      ]) {
        expect(
          drawFailureLabel(
            l10n,
            DrawBackendFailure(
              LlmError(
                LlmErrorKind.badRequest,
                sample.$2,
                httpStatus: sample.$1,
              ),
            ),
          ),
          sample.$3,
        );
      }
      expect(
        imageRefusalKind(
          const LlmError(
            LlmErrorKind.authInvalid,
            'invalid_api_key',
            httpStatus: 403,
          ),
        ),
        isNull,
      );
      expect(
        safeImageProviderDetails(
          '{"error":{"code":"unknown"},"secret":"hidden"}',
        ),
        isNull,
      );
      expect(
        safeImageProviderDetails(
          '{"error":{"message":"Denied sk-secret-key Bearer abc token"}}',
        ),
        'Denied [redacted] Bearer [redacted] token',
      );
      expect(
        safeImageProviderDetails(
          'Denied exact-private-value',
          secrets: ['exact-private-value'],
        ),
        'Denied [redacted]',
      );
    },
  );

  test('XC15 feature is 画图 but chart plotting wording stays unchanged', () {
    final zh = AppLocalizationsZh();
    expect(
      [
        zh.drawHistoryTitle,
        zh.drawHistoryEmpty,
        zh.agentsSubtitle,
        zh.agentSurfaceDraw,
        zh.titleModelHint,
        zh.drawTitleModelWarning,
        zh.aboutDeleteAllConfirmBody,
      ].join(' '),
      isNot(contains('绘图')),
    );
    expect(zh.convertNotEnoughData, contains('绘图'));
    for (final file in Directory(
      'website/content/zh',
    ).listSync(recursive: true).whereType<File>()) {
      expect(file.readAsStringSync(), isNot(contains('绘图')), reason: file.path);
    }
  });
  testWidgets('TR23 missing target voice uses shared temporary warning', (
    tester,
  ) async {
    final speech = _Speech()..available = false;
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(speech),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          body: TranslateImageToolbar(
            entry: const ImageEntry(
              id: 'image',
              translationLanguage: TranslateLang.zh,
              resultText: '你好',
              boxes: [
                OcrBox(box: [0, 0, 1, 1], src: 'Hello', tgt: '你好'),
              ],
            ),
            actions: TranslateImageActions(view: () {}, save: () {}),
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(AppIcons.extractedText));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.readAloud));
    await tester.pumpAndSettle();
    // The shared remedy presenter's download sentence (XC-33, owner).
    expect(
      find.text(
        speechRemedyMessage(
          AppLocalizationsEn(),
          capability: SpeechCapability.readAloud,
          remedy: SpeechRemedy.downloadModel,
        ),
      ),
      findsOneWidget,
    );
    expect(speech.text, isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(speech.events.close);
  });
}
