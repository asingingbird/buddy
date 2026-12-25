import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A picture [width] × 40 px.
Uint8List _picture(int width) =>
    Uint8List.fromList(img.encodePng(img.Image(width: width, height: 40)));

class _Store extends AttachmentStore {
  _Store(super.db, this.bytes);
  final Uint8List bytes;
  @override
  Future<Uint8List?> bytesOf(String id) async => bytes;
  @override
  Future<ImageSize?> dimensionsOf(String id) async => const ImageSize(800, 40);
}

/// Where Save would write, and whether it was asked.
class _SaveTo extends FileSelectorPlatform {
  String? name;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    name = options.suggestedName;
    return null;
  }
}

const _box = OcrBox(
  box: [0.1, 0.1, 0.5, 0.5],
  sourceBoxes: [
    [0.1, 0.1, 0.5, 0.5],
  ],
  src: 'Hello',
  tgt: 'Hallo',
);

const _entry = ImageEntry(
  id: 'pic',
  attachmentId: 'image',
  phase: TranslatePhase.done,
  boxes: [_box],
);

class _Done extends TranslateController {
  @override
  TranslateState build() => const TranslateState(imageEntries: [_entry]);
}

/// The owner's TR-44.4 B (2026-11-25): Save on a translated picture draws it
/// again at its own size whenever it is shown smaller. When that drawing
/// fails (a picture past a device's graphics limit, low memory), or gives
/// nothing, the card and the full-screen viewer say so in an error toast
/// kept in Notifications, "Could not draw the translated picture at full
/// size, so it was not saved."; the spinner used to stop with nothing said.
void main() {
  late _SaveTo files;
  late FileSelectorPlatform oldFiles;

  setUp(() {
    files = _SaveTo();
    oldFiles = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = files;
    // A computer: a save that went ahead would ask where (files.name).
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  });

  tearDown(() {
    FileSelectorPlatform.instance = oldFiles;
    debugOverlayToImage = (picture, width, height) =>
        picture.toImage(width, height);
  });

  /// Drawings of [width] px or more fail, as on a device one past its
  /// graphics limit does.
  void failFrom(int width) {
    debugOverlayToImage = (picture, w, h) =>
        w >= width ? throw StateError('too large') : picture.toImage(w, h);
  }

  Future<ProviderContainer> host(
    WidgetTester tester,
    Widget child, {
    required Locale locale,
    Uint8List? bytes,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(
          _Store(db, bytes ?? _picture(800)),
        ),
        translateControllerProvider.overrideWith(_Done.new),
      ],
    );
    await tester.pumpWidget(l10nProviderHost(container, child, locale: locale));
    await tester.runAsync(() async {
      for (
        var i = 0;
        i < 200 && find.byType(TranslateImageOverlay).evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    expect(find.byType(TranslateImageOverlay), findsOneWidget);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
    return container;
  }

  /// Taps Save and waits until it is no longer busy.
  Future<void> save(WidgetTester tester, AppLocalizations l10n) async {
    final button = find
        .ancestor(
          of: findTooltip(l10n.drawSaveToDevice),
          matching: find.byType(IconButton),
        )
        .first;
    // Drawn, so Save has something to wait for.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.tap(button);
    await tester.runAsync(() async {
      for (var i = 0; i < 200; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        if (tester.widget<IconButton>(button).onPressed != null) break;
      }
    });
    await tester.pump();
  }

  void expectReported(ProviderContainer container, AppLocalizations l10n) {
    final notices = container.read(notificationServiceProvider);
    expect(
      [for (final n in notices) (n.message, n.level)],
      [(l10n.translateImageSaveNotDrawn, NotificationLevel.error)],
    );
    // The toast at the top, its sentence the notice's.
    expect(find.text(l10n.translateImageSaveNotDrawn), findsOneWidget);
    expect(files.name, isNull, reason: 'nothing to save, so no file asked');
  }

  test('the sentence names the drawing, in English and Chinese', () {
    expect(
      lookupAppLocalizations(const Locale('en')).translateImageSaveNotDrawn,
      'Could not draw the translated picture at full size, so it was not '
      'saved.',
    );
    expect(
      lookupAppLocalizations(const Locale('zh')).translateImageSaveNotDrawn,
      '无法按原尺寸绘制翻译后的图片，未能保存。',
    );
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('the card says so when its full-size drawing fails '
        '(${locale.languageCode})', (tester) async {
      final container = await host(
        tester,
        const Scaffold(
          body: SingleChildScrollView(
            child: TranslateImageCard(
              reorderIndex: 0,
              canReorder: false,
              entry: _entry,
            ),
          ),
        ),
        locale: locale,
      );
      // Its pane shows the 800 px picture smaller: the shown drawing works,
      // Save's at 800 px fails.
      failFrom(800);
      final l10n = lookupAppLocalizations(locale);
      await save(tester, l10n);
      expectReported(container, l10n);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('the viewer says so when its full-size drawing fails', (
    tester,
  ) async {
    // Past the viewer's 4096 px, so Save draws it again at its own size.
    final bytes = _picture(4200);
    final container = await host(
      tester,
      TranslateImageViewer(
        bytes: bytes,
        boxes: const [_box],
        obstacles: const [],
        initialShowOriginal: false,
      ),
      locale: const Locale('en'),
      bytes: bytes,
    );
    failFrom(4200);
    final l10n = lookupAppLocalizations(const Locale('en'));
    await save(tester, l10n);
    expectReported(container, l10n);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the viewer says so when the drawing it shows failed, so it '
      'has none to save', (tester) async {
    // Every drawing fails: the picture is shown bare, and Save has nothing.
    failFrom(1);
    final container = await host(
      tester,
      TranslateImageViewer(
        bytes: _picture(80),
        boxes: const [_box],
        obstacles: const [],
        initialShowOriginal: false,
      ),
      locale: const Locale('zh'),
    );
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await save(tester, l10n);
    expectReported(container, l10n);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a full-size drawing that works is saved, with no such notice', (
    tester,
  ) async {
    final container = await host(
      tester,
      const Scaffold(
        body: SingleChildScrollView(
          child: TranslateImageCard(
            reorderIndex: 0,
            canReorder: false,
            entry: _entry,
          ),
        ),
      ),
      locale: const Locale('en'),
    );
    final drawn = <int>[];
    debugOverlayToImage = (picture, w, h) {
      drawn.add(w);
      return picture.toImage(w, h);
    };
    final l10n = lookupAppLocalizations(const Locale('en'));
    await save(tester, l10n);
    expect(drawn, contains(800), reason: 'drawn again at its own size');
    expect(files.name, startsWith('buddy_translate_'));
    expect(container.read(notificationServiceProvider), isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });
}
