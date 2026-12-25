import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/image_picking.dart';
import 'package:buddy/ui/widgets/file_drop_target.dart';
import 'package:desktop_drop/desktop_drop.dart';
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

/// The owner's TR-54.10 A (2026-11-30): one pick, drop or paste adds at most
/// the 50 pictures Translate's image history keeps, so it never removes its
/// own first ones: a phone's picker is asked for no more, elsewhere the
/// first 50 are taken, with a passing warning that says so. A pick of 50
/// adds 50 and says nothing.

final _bytes = Uint8List.fromList(
  image.encodePng(image.Image(width: 4, height: 3)),
);

List<XFile> _files(int count) => [
  for (var i = 0; i < count; i++)
    XFile.fromData(_bytes, name: 'p$i.png', path: 'p$i.png'),
];

class _Ocr extends OcrService {
  _Ocr() : super(resolveModel: () async => null);
  @override
  Future<void> prewarm() async {}
}

class _Attachments extends AttachmentStore {
  _Attachments(super.db);
}

/// A phone's picker that hands back [count] pictures whatever the limit it
/// is asked for, which it records.
class _Picker extends ImagePickerPlatform {
  _Picker(this.count);
  final int count;
  int? limit;
  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async {
    limit = options.limit;
    return _files(count);
  }
}

/// A computer's file chooser that hands back [count] pictures.
class _Files extends FileSelectorPlatform {
  _Files(this.count);
  final int count;
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => _files(count);
}

/// Counts the pictures handed to it, and adds no card.
class _Added extends TranslateController {
  var added = 0;

  @override
  TranslateState build() => const TranslateState(
    entries: [TranslationEntry(id: 'blank')],
    imageEntries: [],
  );

  @override
  Future<void> addImages(
    List<PickedImage> images, {
    void Function(String id)? onAdded,
  }) async {
    added += images.length;
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<_Added> pump(WidgetTester tester, Locale locale) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Attachments(db)),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(_Ocr()),
        translateControllerProvider.overrideWith(_Added.new),
      ],
    );
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen(), locale: locale),
    );
    // Unmounted before the container goes, so nothing of this test's screen
    // runs into the next.
    addTearDown(() => tester.pumpWidget(const SizedBox()));
    await tester.pumpAndSettle();
    return container.read(translateControllerProvider.notifier) as _Added;
  }

  /// Taps Choose image and waits, on real time, for [ctl] to have [count].
  Future<void> choose(
    WidgetTester tester,
    AppLocalizations l10n,
    _Added ctl,
    int count,
  ) async {
    await tester.tap(findTooltip(l10n.ocrActionChooseImage));
    for (var i = 0; i < 100 && ctl.added < count; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pump();
  }

  /// The passing warning's pop-up, [l10n]'s.
  Finder warning(AppLocalizations l10n) =>
      find.text(l10n.translateImageLimit(50));

  for (final (name, locale, l10n) in [
    ('en', const Locale('en'), AppLocalizationsEn()),
    ('zh', const Locale('zh'), AppLocalizationsZh()),
  ]) {
    testWidgets('$name: a computer pick of 55 adds the first 50, with the '
        'warning', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final old = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = _Files(55);
      addTearDown(() => FileSelectorPlatform.instance = old);
      try {
        final ctl = await pump(tester, locale);
        await choose(tester, l10n, ctl, 50);
        expect(ctl.added, 50);
        expect(warning(l10n), findsOneWidget);
        expect(l10n.translateImageLimit(50), contains('50'));
        expect(
          container
              .read(notificationServiceProvider)
              .where((n) => n.message == l10n.translateImageLimit(50)),
          isEmpty,
          reason: 'a limit is not saved in Notifications',
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets("a phone's picker is asked for 50; one that hands back 55 "
      'adds 50, with the warning', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final old = ImagePickerPlatform.instance;
    final picker = _Picker(55);
    ImagePickerPlatform.instance = picker;
    addTearDown(() => ImagePickerPlatform.instance = old);
    try {
      final ctl = await pump(tester, const Locale('en'));
      final l10n = AppLocalizationsEn();
      await choose(tester, l10n, ctl, 50);
      expect(picker.limit, 50);
      expect(ctl.added, 50);
      expect(warning(l10n), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a pick of 50 adds 50 and says nothing', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final old = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = _Files(50);
    addTearDown(() => FileSelectorPlatform.instance = old);
    try {
      final ctl = await pump(tester, const Locale('en'));
      await choose(tester, AppLocalizationsEn(), ctl, 50);
      expect(ctl.added, 50);
      expect(warning(AppLocalizationsEn()), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a drop of 55 adds the first 50, with the warning', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      final ctl = await pump(tester, const Locale('en'));
      // The blank card's own target, not the list's, which only reveals it.
      final plugin = tester.widget<DropTarget>(
        find
            .descendant(
              of: find.byType(FileDropTarget),
              matching: find.byType(DropTarget),
            )
            .first,
      );
      await tester.runAsync(() async {
        plugin.onDragDone!(
          DropDoneDetails(
            files: [
              for (var i = 0; i < 55; i++)
                DropItemFile.fromData(_bytes, name: 'd$i.png', path: 'd$i.png'),
            ],
            localPosition: const Offset(1, 1),
            globalPosition: Offset.zero,
          ),
        );
      });
      for (var i = 0; i < 200 && ctl.added < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      expect(ctl.added, 50);
      expect(warning(AppLocalizationsEn()), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
