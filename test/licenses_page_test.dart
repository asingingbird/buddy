import 'dart:ui' as ui;

import 'package:buddy/core/bundled_licenses.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Settings › About › Open-source licenses (owner, 2026-11-22): a licence's
/// row highlights in the list rows' rounded rectangle, the selected one too,
/// and a licence published in Chinese shows in Chinese while Buddy is.
void main() {
  setUp(() {
    LicenseRegistry.reset();
    LicenseRegistry.addLicense(() async* {
      for (final name in ['alpha', 'bravo', 'charlie']) {
        yield LicenseEntryWithLineBreaks([name], 'The $name license.');
      }
    });
  });
  tearDown(() {
    LicenseRegistry.reset();
    bundledLicensesInChinese = false;
  });

  final boundary = GlobalKey();

  Future<void> pumpPage(
    WidgetTester tester, {
    required Brightness brightness,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(1100, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: l10nHost(
          const OpenSourceLicensesPage(),
          locale: locale,
          theme: brightness == Brightness.light
              ? AppTheme.light()
              : AppTheme.dark(),
        ),
      ),
    );
    for (var i = 0; i < 50 && find.text('charlie').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// The colour drawn at [at].
  Future<Color> colourAt(WidgetTester tester, Offset at) async {
    final rgba = await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!;
    });
    final i = (at.dy.round() * 1100 + at.dx.round()) * 4;
    return Color.fromARGB(
      255,
      rgba!.getUint8(i),
      rgba.getUint8(i + 1),
      rgba.getUint8(i + 2),
    );
  }

  /// Whether the row of [name] highlights in a rounded rectangle 8 px in
  /// from both sides of the list, the same at both ends (owner, 2026-11-23):
  /// beside it, plain; its corners plain, rounded alike; its top, tinted
  /// from 16 px in.
  Future<bool> roundedHighlight(WidgetTester tester, String name) async {
    final row = tester.getRect(
      find.ancestor(of: find.text(name), matching: find.byType(ListTile)),
    );
    final plain = await colourAt(
      tester,
      Offset(row.center.dx, row.bottom + 40),
    );
    Future<bool> isPlain(double x, double y) async =>
        await colourAt(tester, Offset(x, y)) == plain;
    // Short of the row's last 4 px, which the wide layout's licence card
    // covers.
    final left = row.left + 8, right = row.right - 8;
    final top = row.top + 1, middle = row.center.dy;
    return await isPlain(row.left + 4, middle) &&
        await isPlain(right + 2, middle) &&
        await isPlain(left + 1, top) &&
        await isPlain(right - 2, top) &&
        !await isPlain(left + 17, top) &&
        !await isPlain(right - 17, top) &&
        !await isPlain(left + 4, middle) &&
        !await isPlain(right - 4, middle);
  }

  for (final brightness in Brightness.values) {
    testWidgets('the selected licence and a hovered one highlight in the '
        'rounded rectangle (${brightness.name})', (tester) async {
      await pumpPage(tester, brightness: brightness);
      // The wide layout selects a licence beside its text.
      await tester.tap(find.text('alpha'));
      // Past the press's splash.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(await roundedHighlight(tester, 'alpha'), isTrue);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('bravo')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(await roundedHighlight(tester, 'bravo'), isTrue);
    });
  }

  for (final (locale, chinese) in [
    (const Locale('en'), false),
    (const Locale('zh'), true),
  ]) {
    testWidgets('the page shows the licences published in Chinese in '
        'Chinese while Buddy is ($locale)', (tester) async {
      bundledLicensesInChinese = !chinese;
      await pumpPage(tester, brightness: Brightness.light, locale: locale);
      expect(bundledLicensesInChinese, chinese);
    });
  }

  test('SenseVoice\'s licence is FunASR\'s in the language asked for; the '
      'others stay English', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    LicenseRegistry.reset();
    registerBundledLicenses();
    Future<Map<String, String>> read() async => {
      await for (final entry in LicenseRegistry.licenses)
        for (final package in entry.packages)
          package: entry.paragraphs.map((p) => p.text).join('\n'),
    };
    final english = await read();
    bundledLicensesInChinese = true;
    final chinese = await read();
    expect(english['SenseVoice'], contains('FunASR Model Open Source License'));
    expect(english['SenseVoice'], isNot(contains('FunASR 模型开源协议')));
    expect(chinese['SenseVoice'], contains('FunASR 模型开源协议'));
    expect(chinese['SenseVoice'], contains('版本号：1.1'));
    expect(chinese['SenseVoice'], isNot(contains('Open Source License')));
    // Buddy's own notice above it is English in both.
    expect(chinese['SenseVoice'], contains('Original model : SenseVoiceSmall'));
    expect(chinese['PP-OCRv6'], english['PP-OCRv6']);
    // The test that every bundled licence is packaged covers it.
    expect(
      bundledLicenseAssets,
      contains('assets/licenses/model-sensevoice-LICENSE.zh.txt'),
    );
  });
}
