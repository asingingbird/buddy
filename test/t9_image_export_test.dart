import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'support/l10n_host.dart';

void main() {
  test('recognizes original PNG, JPEG and GIF MIME from their bytes', () {
    final source = img.Image(width: 10, height: 10);
    final encoded = [
      (Uint8List.fromList(img.encodePng(source)), 'image/png'),
      (Uint8List.fromList(img.encodeJpg(source)), 'image/jpeg'),
      (Uint8List.fromList(img.encodeGif(source)), 'image/gif'),
    ];

    final mimes = encoded.map((fixture) => translationImageMime(fixture.$1));

    expect(mimes, encoded.map((fixture) => fixture.$2));
  });

  testWidgets('viewer exports native translated pixels and original JPEG', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const channel = MethodChannel('gal');
    final saved = <Uint8List>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'hasAccess') return true;
      if (call.method == 'putImageBytes') {
        final args = call.arguments;
        if (args is Map) {
          final data = args['bytes'];
          if (data is Uint8List) saved.add(data);
        }
      }
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    });
    final source = img.Image(width: 1200, height: 800);
    img.fill(source, color: img.ColorRgb8(255, 255, 255));
    img.fillRect(
      source,
      x1: 120,
      y1: 160,
      x2: 450,
      y2: 220,
      color: img.ColorRgb8(0, 0, 0),
    );
    final bytes = Uint8List.fromList(img.encodeJpg(source));
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        TranslateImageViewer(
          bytes: bytes,
          boxes: const [
            OcrBox(
              box: [0.1, 0.2, 0.3, 0.1],
              sourceBoxes: [
                [0.1, 0.2, 0.3, 0.1],
              ],
              lineHeight: 0.1,
              src: 'source',
              tgt: 'translated',
            ),
          ],
          obstacles: const [],
          initialShowOriginal: false,
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();

    await tester.tap(find.byIcon(AppIcons.download));
    for (var frame = 0; frame < 100 && saved.isEmpty; frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(saved, hasLength(1));
    expect(saved.single, isNot(equals(bytes)));
    expect(translationImageMime(saved.single), 'image/png');
    final exported = img.decodeImage(saved.single);
    expect((exported!.width, exported.height), (1200, 800));
    final originalImage = img.decodeImage(bytes)!;
    var changedPixels = 0;
    for (var y = 160; y < 240; y++) {
      for (var x = 120; x < 480; x++) {
        if ((exported.getPixel(x, y).r - originalImage.getPixel(x, y).r).abs() >
            30) {
          changedPixels++;
        }
      }
    }
    expect(changedPixels, greaterThan(100));

    await tester.tap(find.byIcon(AppIcons.viewOriginal));
    await tester.pump();
    await tester.tap(find.byIcon(AppIcons.download));
    await tester.pumpAndSettle();
    expect(saved, hasLength(2));
    expect(saved.last, bytes);
    expect(translationImageMime(saved.last), 'image/jpeg');

    await tester.tap(find.byIcon(AppIcons.viewTranslated));
    await tester.pump();
    await tester.tap(find.byIcon(AppIcons.download));
    // A native-size export takes longer under load: wait for it as the first
    // export is waited for, not a fixed half second.
    for (var frame = 0; frame < 100 && saved.length < 3; frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(saved, hasLength(3));
    expect(translationImageMime(saved.last), 'image/png');
    debugDefaultTargetPlatformOverride = null;
  });
}
