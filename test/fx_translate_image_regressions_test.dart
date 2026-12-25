import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Ocr extends OcrService {
  _Ocr() : super(resolveModel: () async => null);
  @override
  Future<void> prewarm() async {}
}

class _Attachments extends AttachmentStore {
  _Attachments(super.db);

  @override
  Future<String> save({
    required Uint8List bytes,
    required String mime,
    int? width,
    int? height,
  }) async => 'picked-image';

  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(null);

  // Card setup must not start real SQLite work under the widget fake clock.
  @override
  Future<ImageSize?> dimensionsOf(String id) => SynchronousFuture(null);
}

class _TallAttachments extends _Attachments {
  _TallAttachments(super.db, this.bytes);
  final Uint8List bytes;

  @override
  Future<Uint8List?> bytesOf(String id) =>
      SynchronousFuture(id == 'picked-image' ? bytes : null);

  @override
  Future<ImageSize?> dimensionsOf(String id) =>
      SynchronousFuture(id == 'picked-image' ? const ImageSize(16, 160) : null);
}

class _Picker extends ImagePickerPlatform {
  _Picker([this.bytes]);
  final Uint8List? bytes;
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile.fromData(
    bytes ?? Uint8List.fromList([1, 2, 3]),
    name: 'picked.png',
  );
  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => [await getImageFromSource(source: ImageSource.gallery) as XFile];
}

class _Files extends FileSelectorPlatform {
  _Files([this.bytes]);
  final Uint8List? bytes;
  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile.fromData(
    bytes ?? Uint8List.fromList([1, 2, 3]),
    name: 'picked.png',
  );
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => [await openFile() as XFile];
}

class _HeldTranslation extends TranslateController {
  final finish = Completer<void>();
  var started = false;

  @override
  TranslateState build() => TranslateState(
    imageEntries: [
      for (var i = 0; i < 8; i++)
        ImageEntry(
          id: 'old-$i',
          attachmentId: 'missing-$i',
          phase: TranslatePhase.error,
          error: 'Older card $i',
        ),
      const ImageEntry(id: 'new-image'),
    ],
  );

  @override
  Future<void> setImage(String entryId, String attachmentId) async {
    started = true;
    void update(TranslatePhase phase, int done) {
      state = state.copyWith(
        imageEntries: [
          for (final entry in state.imageEntries)
            if (entry.id == entryId)
              entry.copyWith(
                attachmentId: attachmentId,
                phase: phase,
                batchesDone: done,
                batchesTotal: 1,
              )
            else
              entry,
        ],
      );
    }

    update(TranslatePhase.working, 0);
    await finish.future;
    update(TranslatePhase.done, 1);
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  overrides({AttachmentStore? attachments}) => [
    appDatabaseProvider.overrideWithValue(db),
    attachmentStoreProvider.overrideWithValue(attachments ?? _Attachments(db)),
    ocrReadinessProvider.overrideWithValue(
      const AsyncData(ModelReadinessState.ready()),
    ),
    ocrServiceProvider.overrideWithValue(_Ocr()),
  ];

  for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
    testWidgets('$platform picker completion respects browsing older cards', (
      tester,
    ) async {
      final oldPicker = ImagePickerPlatform.instance;
      final oldFiles = FileSelectorPlatform.instance;
      ImagePickerPlatform.instance = _Picker();
      FileSelectorPlatform.instance = _Files();
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() {
        ImagePickerPlatform.instance = oldPicker;
        FileSelectorPlatform.instance = oldFiles;
      });
      container = ProviderContainer(
        overrides: [
          ...overrides(),
          translateControllerProvider.overrideWith(_HeldTranslation.new),
        ],
      );
      try {
        final controller =
            container.read(translateControllerProvider.notifier)
                as _HeldTranslation;
        await tester.pumpWidget(
          l10nProviderHost(container, const TranslateScreen()),
        );
        await tester.pumpAndSettle();
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(ReorderableListView),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        await tester.tap(findTooltip(l10n.ocrActionChooseImage));
        await tester.pump();
        expect(controller.started, isTrue);
        // Let the picked image settle before dragging.
        await tester.pump(const Duration(milliseconds: 300));
        await tester.drag(
          find.byType(ReorderableListView),
          const Offset(0, 300),
        );
        // The translation is deliberately still running; don't wait for its
        // animation to settle, only for the drag's ballistic motion to finish.
        await tester.pump(const Duration(seconds: 1));
        expect(position.extentAfter, greaterThan(50));
        final before = position.pixels;
        controller.finish.complete();
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(position.pixels, before);
      } finally {
        // Widget invariants run before addTearDown callbacks.
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
  for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
    for (final browseAway in [false, true]) {
      testWidgets(
        '$platform tall picked image ${browseAway ? "respects browsing away" : "keeps its top in view while it is translated"}',
        (tester) async {
          final bytes = Uint8List.fromList(
            image.encodePng(image.Image(width: 16, height: 160)),
          );
          final oldPicker = ImagePickerPlatform.instance;
          final oldFiles = FileSelectorPlatform.instance;
          ImagePickerPlatform.instance = _Picker(bytes);
          FileSelectorPlatform.instance = _Files(bytes);
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() {
            ImagePickerPlatform.instance = oldPicker;
            FileSelectorPlatform.instance = oldFiles;
          });
          container = ProviderContainer(
            overrides: [
              ...overrides(attachments: _TallAttachments(db, bytes)),
              translateControllerProvider.overrideWith(_HeldTranslation.new),
            ],
          );
          try {
            final controller =
                container.read(translateControllerProvider.notifier)
                    as _HeldTranslation;
            await tester.pumpWidget(
              l10nProviderHost(container, const TranslateScreen()),
            );
            await tester.pumpAndSettle();
            final position = tester
                .state<ScrollableState>(
                  find
                      .descendant(
                        of: find.byType(ReorderableListView),
                        matching: find.byType(Scrollable),
                      )
                      .first,
                )
                .position;
            position.jumpTo(position.maxScrollExtent);
            await tester.pumpAndSettle();
            final initialExtent = position.maxScrollExtent;
            expect(position.extentAfter, closeTo(0, 0.1));
            final l10n = await AppLocalizations.delegate.load(
              const Locale('en'),
            );
            await tester.tap(findTooltip(l10n.ocrActionChooseImage));
            await tester.pump();
            expect(controller.started, isTrue);
            // Allow the native image codec to complete outside the fake clock.
            await tester.runAsync(() async {
              await Future<void>.delayed(const Duration(milliseconds: 20));
            });
            await tester.pump(const Duration(milliseconds: 300));
            final source = find.byWidgetPredicate(
              (w) => w is Image && w.fit == BoxFit.contain,
            );
            expect(tester.getSize(source).height, 480);
            expect(position.maxScrollExtent, greaterThan(initialExtent + 150));
            if (browseAway) {
              await tester.drag(
                find.byType(ReorderableListView),
                const Offset(0, 300),
              );
              await tester.pump(const Duration(seconds: 1));
            }
            // The card being translated is followed (owner, 2026-11-24):
            // taller than the list, it shows from its top, its Stop there.
            void expectTopShown() {
              final card = tester.getRect(
                find.byKey(
                  ValueKey(controller.state.imageEntries.last.id),
                  skipOffstage: false,
                ),
              );
              final list = tester.getRect(find.byType(ReorderableListView));
              expect(card.top, moreOrLessEquals(list.top, epsilon: 1));
            }

            if (!browseAway) {
              // The follow's scroll plays out over the next frames.
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 300));
              await tester.pump();
              expectTopShown();
            }
            final before = position.pixels;
            controller.finish.complete();
            await tester.pump();
            await tester.pump(const Duration(seconds: 2));
            await tester.pump(const Duration(seconds: 2));
            if (browseAway) {
              expect(position.pixels, before);
              expect(position.extentAfter, greaterThan(50));
            } else {
              expectTopShown();
            }
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );
    }
  }

  for (final sourceLocale in ['en', 'zh']) {
    final targetLocale = sourceLocale == 'en' ? 'zh' : 'en';
    testWidgets(
      'partial history saved in $sourceLocale restores in $targetLocale',
      (tester) async {
        container = ProviderContainer(overrides: overrides());
        final oldL10n = await AppLocalizations.delegate.load(
          Locale(sourceLocale),
        );
        final currentL10n = await AppLocalizations.delegate.load(
          Locale(targetLocale),
        );
        final saved = const ImageEntry(
          id: 'persisted-partial',
          attachmentId: 'missing-image',
          batchesFailed: 2,
        ).copyWith(error: oldL10n.translateErrorPartialBatches(2));
        expect(saved.toJson(), isNot(contains('error')));
        // Existing histories still contain the old rendered warning.
        final legacy = saved.toJson()
          ..['error'] = oldL10n.translateErrorPartialBatches(2);
        await tester.runAsync(() async {
          await container
              .read(settingsRepoProvider)
              .setString('translate.imageHistory', jsonEncode([legacy]));
          final restored = Completer<void>();
          final sub = container.listen(translateControllerProvider, (_, next) {
            if (next.imageEntries.any((entry) => entry.id == saved.id) &&
                !restored.isCompleted) {
              restored.complete();
            }
          });
          await restored.future;
          sub.close();
        });
        final entry = container
            .read(translateControllerProvider)
            .imageEntries
            .first;
        expect(entry.phase, TranslatePhase.done);
        expect(entry.error, isNull);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const TranslateScreen(),
            locale: Locale(targetLocale),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(currentL10n.translateErrorPartialBatches(2)),
          findsOneWidget,
        );
        expect(
          find.text(oldL10n.translateErrorPartialBatches(2)),
          findsNothing,
        );
        expect(findTooltip(currentL10n.actionRetry), findsOneWidget);
      },
    );
  }

  for (final locale in ['en', 'zh']) {
    testWidgets(
      'output cutoff warning offers the model-limit remedy, under the count, '
      'in $locale',
      (tester) async {
        container = ProviderContainer(
          overrides: [
            ...overrides(),
            translateControllerProvider.overrideWith(_HeldTranslation.new),
          ],
        );
        final controller = container.read(translateControllerProvider.notifier);
        controller.state = controller.state.copyWith(
          imageEntries: [
            ImageEntry.fromJson(
              const ImageEntry(
                id: 'cutoff',
                attachmentId: 'missing-image',
                batchesFailed: 1,
                outputLimitReached: true,
              ).toJson(),
            ).copyWith(phase: TranslatePhase.done),
          ],
        );
        final l10n = await AppLocalizations.delegate.load(Locale(locale));
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const TranslateScreen(),
            locale: Locale(locale),
          ),
        );
        await tester.pumpAndSettle();
        // The count first, then the limit's remedy (owner, 2026-11-23: it
        // no longer hides the count or another cause).
        expect(
          find.text(
            [
              l10n.translateErrorPartialBatches(1),
              l10n.translateErrorOutputLimit,
            ].join('\n'),
          ),
          findsOneWidget,
        );
        expect(findTooltip(l10n.actionRetry), findsOneWidget);
      },
    );
  }

  // Owner, 2026-11-23: a Retry that fails keeps the translation the picture
  // had, with the error under it.
  testWidgets('a run\'s error shows under the translation it kept', (
    tester,
  ) async {
    container = ProviderContainer(
      overrides: [
        ...overrides(),
        translateControllerProvider.overrideWith(_HeldTranslation.new),
      ],
    );
    final controller = container.read(translateControllerProvider.notifier);
    controller.state = controller.state.copyWith(
      imageEntries: [
        const ImageEntry(
          id: 'kept',
          attachmentId: 'missing-image',
          phase: TranslatePhase.done,
          resultText: 'Hallo',
          error: 'The network is unreachable.',
          boxes: [
            OcrBox(
              box: [0.1, 0.1, 0.5, 0.1],
              sourceBoxes: [
                [0.1, 0.1, 0.5, 0.1],
              ],
              src: 'Hello',
              tgt: 'Hallo',
            ),
          ],
        ),
      ],
    );
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pumpAndSettle();
    expect(find.text('The network is unreachable.'), findsOneWidget);
    // Translated: its text sheet is offered beside Retry.
    expect(findTooltip(l10n.translateTitleText), findsOneWidget);
    expect(findTooltip(l10n.actionRetry), findsOneWidget);
  });
}
