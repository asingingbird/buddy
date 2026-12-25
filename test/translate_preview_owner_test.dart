import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('display decode stays bounded and export retains native pixels', (
    tester,
  ) async {
    final source = image.Image(width: 2400, height: 1200);
    image.fill(source, color: image.ColorRgb8(100, 150, 200));
    final bytes = image.encodePng(source);
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 300,
          height: 150,
          child: TranslateImageOverlay(
            key: key,
            bytes: bytes,
            boxes: const [],
            displaySize: const Size(300, 150),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    final display = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect(display.width, 300);
    expect(display.height, 150);
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: bytes,
          boxes: const [],
          displaySize: const Size(320, 160),
        ),
      ),
    );
    expect(find.byType(RawImage), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    final exported = await tester.runAsync(() => key.currentState!.exportPng());
    final decoded = image.decodePng(exported!)!;
    expect(decoded.width, 2400);
    expect(decoded.height, 1200);
    await tester.pumpWidget(const SizedBox());
  });
}
