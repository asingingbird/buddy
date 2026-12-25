import 'package:buddy/app/app.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/nav_bar_capacity.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/fold_card.dart';
import 'package:buddy/ui/widgets/image_picker_buttons.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';

void main() {
  test('launcher metrics ignore UI size but retain OS text scaling', () {
    const labels = ['Dictionary', 'Pronunciation', '词典', '发音'];
    final normal = NavBarMetrics.measure(
      labels: labels,
      style: const TextStyle(fontSize: 10),
      textScaler: TextScaler.noScaling,
    );
    final largerUi = NavBarMetrics.measure(
      labels: labels,
      style: const TextStyle(fontSize: 20),
      textScaler: TextScaler.noScaling,
    );
    expect(largerUi.buttonWidth, normal.buttonWidth);
    expect(largerUi.buttonHeight, normal.buttonHeight);
    expect(largerUi.wideBarWidth, normal.wideBarWidth);
    expect(largerUi.narrowBarHeight, normal.narrowBarHeight);
    final accessibility = NavBarMetrics.measure(
      labels: labels,
      style: const TextStyle(fontSize: 20),
      textScaler: const TextScaler.linear(2),
    );
    expect(accessibility.buttonWidth, greaterThan(normal.buttonWidth));
  });

  group('APP-06: Header text scaling at 2.0x', () {
    testWidgets(
      'FoldCard header accommodates 2.0x text scale without clipping',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
                child: const FoldCard(
                  title: 'Forms & Synonyms in Language',
                  child: Text('Card Content'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Forms & Synonyms in Language'), findsOneWidget);
        expect(tester.takeException(), isNull);

        final titleBox = tester.renderObject<RenderBox>(
          find.text('Forms & Synonyms in Language'),
        );
        final cardBox = tester.renderObject<RenderBox>(find.byType(FoldCard));
        expect(cardBox.size.height, greaterThan(titleBox.size.height));
      },
    );

    test('toolbar grows around fixed icons and OS-scaled labels', () {
      const baseThemeSize = 20.0;
      final defaultHeight = toolBarElementHeight(baseThemeSize);
      final scaledHeight = toolBarElementHeight(
        baseThemeSize,
        textScaler: const TextScaler.linear(2.0),
      );

      expect(defaultHeight, 23 + baseThemeSize * 0.9);
      expect(scaledHeight, closeTo(23 + baseThemeSize * 0.9 * 2, 0.01));
      expect(scaledHeight, greaterThan(defaultHeight));
    });
  });

  group('APP-04: Nav rail safe areas and responsiveness', () {
    // The app's own rail (lib/app/shell.dart), in a wide window between a
    // 24 dp status bar, a 16 dp cutout at the left and a 20 dp gesture bar:
    // its buttons keep to the safe area, and in a short window its column
    // scrolls instead of overflowing.
    for (final size in const [Size(800, 600), Size(800, 300)]) {
      final name = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets('$name: the rail keeps its buttons inside the safe area', (
        tester,
      ) async {
        // 800×300 is below Buddy's least window, which the app covers with
        // "Make the window larger"; with that view off the rail is measured.
        debugMinimumSizeGateEnabled = false;
        addTearDown(() => debugMinimumSizeGateEnabled = true);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        const insets = FakeViewPadding(left: 16, top: 24, bottom: 20);
        tester.view.padding = insets;
        tester.view.viewPadding = insets;
        addTearDown(tester.view.reset);
        FlutterSecureStorage.setMockInitialValues({});
        final db = await returningUserDatabase();
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(container.dispose);
        await container.read(navConfigProvider.notifier).load();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const BuddyApp(),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'no overflow');

        final buttons = find.byType(NavRailButton);
        expect(buttons, findsWidgets);
        void expectInside() {
          for (final button in tester.widgetList(buttons)) {
            final rect = tester.getRect(find.byWidget(button));
            expect(rect.left, greaterThanOrEqualTo(16), reason: '$rect');
          }
        }

        expectInside();
        expect(tester.getRect(buttons.first).top, greaterThanOrEqualTo(24));
        // Its end, scrolled to where the window is short.
        await tester.drag(
          find
              .ancestor(
                of: buttons.first,
                matching: find.byType(SingleChildScrollView),
              )
              .first,
          const Offset(0, -2000),
        );
        await tester.pumpAndSettle();
        expectInside();
        expect(
          tester.getRect(buttons.last).bottom,
          lessThanOrEqualTo(size.height - 20),
        );
      });
    }
  });

  group('APP-10: Desktop window minimum size & widget clamp guards', () {
    testWidgets(
      'ImagePickerButtons layout handles width < 192 px without throwing',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(150, 400));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(size: Size(150, 400)),
                child: Column(
                  children: [
                    TakePhotoButton(onPressed: () {}),
                    ChooseImageButton(onPressed: () {}),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
      },
    );
  });

  group('APP-11: Japanese font fallbacks and locale marking', () {
    test('isJapaneseText detects Hiragana and Katakana', () {
      expect(AppTypography.isJapaneseText('こんにちは'), isTrue);
      expect(AppTypography.isJapaneseText('カタカナ'), isTrue);
      expect(AppTypography.isJapaneseText('日本語のテスト'), isTrue);
      expect(AppTypography.isJapaneseText('Hello world'), isFalse);
      expect(AppTypography.isJapaneseText('你好世界'), isFalse);
    });

    test('japaneseFallback prioritizes Japanese fonts', () {
      expect(AppTypography.japaneseFallback, contains('Hiragino Sans'));
      expect(AppTypography.japaneseFallback, contains('Yu Gothic'));
      expect(AppTypography.japaneseFallback, contains('Noto Sans JP'));
      final hiraginoIndex = AppTypography.japaneseFallback.indexOf(
        'Hiragino Sans',
      );
      final pingFangIndex = AppTypography.japaneseFallback.indexOf(
        'PingFang SC',
      );
      expect(hiraginoIndex, lessThan(pingFangIndex));
    });
  });
}
