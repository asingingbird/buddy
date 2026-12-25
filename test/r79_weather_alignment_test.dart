import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

class _Weather extends WeatherController {
  @override
  WeatherState build() {
    super.build();
    return const WeatherState(
      phase: WeatherPhase.done,
      city: 'London',
      error: "Couldn't load weather for London. Try again.",
      report: WeatherReport(city: 'London', current: CurrentWeather(temp: 20)),
    );
  }
}

void main() {
  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
    await (FontLoader('WeatherIcons')..addFont(
          Future.value(
            ByteData.sublistView(
              File('assets/fonts/weathericons.ttf').readAsBytesSync(),
            ),
          ),
        ))
        .load();
  });
  for (final locale in ['en', 'zh']) {
    for (final size in [
      const Size(390, 844),
      const Size(844, 390),
      const Size(800, 1280),
      const Size(1280, 800),
    ]) {
      testWidgets('TOOLS-42.13 $locale $size retry aligned to report', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            weatherControllerProvider.overrideWith(_Weather.new),
          ],
        );
        addTearDown(container.dispose);
        addTearDown(db.close);
        final key = GlobalKey();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: l10nHost(
              RepaintBoundary(key: key, child: const WeatherScreen()),
              locale: Locale(locale),
              theme: AppTheme.light().copyWith(
                appBarTheme: AppBarTheme(titleTextStyle: realFontStyle(20)),
                textTheme: AppTheme.light().textTheme.apply(
                  fontFamily: 'Roboto',
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        });
        await tester.pump();
        final field = tester.getRect(find.byType(TextField));
        final message = tester.getRect(
          find.text("Couldn't load weather for London. Try again."),
        );
        final retry = tester.getRect(find.byType(TextButton).first);
        final expectedLeft = size.width > 632
            ? (size.width - 632) / 2 + 16
            : 16.0;
        if (Platform.environment['R79_SHOTS'] case final path?) {
          await tester.runAsync(() async {
            final boundary =
                key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage();
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            File('$path/weather_${size.width.toInt()}_$locale.png')
              ..parent.createSync(recursive: true)
              ..writeAsBytesSync(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }
        expect(field.left, closeTo(expectedLeft, 0.1));
        expect(message.left, closeTo(field.left, 0.1));
        expect(retry.right, closeTo(size.width - expectedLeft, 0.1));
        expect(retry.center.dy, closeTo(message.center.dy, 0.1));
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
