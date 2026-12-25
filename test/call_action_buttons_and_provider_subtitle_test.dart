import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' hide CallTurn;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _audioChannels = [
  'xyz.luan/audioplayers',
  'xyz.luan/audioplayers.global',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in _audioChannels) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
  });

  group('call action buttons compact visual height and layout', () {
    const userTurn = CallTurn(
      id: 'u1',
      role: Role.user,
      text: 'Hello, I would like to order food.',
      audioPath: '/tmp/test.wav',
    );

    const assistantTurn = CallTurn(
      id: 'a1',
      role: Role.assistant,
      text: 'Sure, what kind of food would you like to have today?',
    );

    Future<void> pumpBubble(
      WidgetTester tester,
      CallTurn turn, {
      Locale locale = const Locale('en'),
      double width = 375,
      double textScale = 1.0,
    }) async {
      tester.view.physicalSize = Size(width, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 1200),
                textScaler: TextScaler.linear(textScale),
              ),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: CallBubble(turn: turn, language: locale.languageCode),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets(
      'user turn action buttons (Replay, Read) have compact visual height (<36px)',
      (tester) async {
        await pumpBubble(tester, userTurn);

        final replayFinder = find.ancestor(
          of: find.text('Replay'),
          matching: find.byType(Material),
        );
        final readFinder = find.ancestor(
          of: find.text('Read'),
          matching: find.byType(Material),
        );

        expect(replayFinder, findsAtLeastNWidgets(1));
        expect(readFinder, findsAtLeastNWidgets(1));

        final replayHeight = tester.getSize(replayFinder.first).height;
        final readHeight = tester.getSize(readFinder.first).height;

        // Compact height check: should be under 36px (previously was forced min 44px)
        expect(replayHeight, lessThan(36.0));
        expect(readHeight, lessThan(36.0));
        expect(replayHeight, closeTo(readHeight, 0.5));
      },
    );

    testWidgets(
      'assistant turn action button (Hear again) has compact visual height (<36px)',
      (tester) async {
        await pumpBubble(tester, assistantTurn);

        final hearAgainFinder = find.ancestor(
          of: find.text('Hear again'),
          matching: find.byType(Material),
        );

        expect(hearAgainFinder, findsAtLeastNWidgets(1));
        final height = tester.getSize(hearAgainFinder.first).height;
        expect(height, lessThan(36.0));
      },
    );

    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets(
        'no overflow on narrow 320 width with 2x text scale for user and assistant turns ($locale)',
        (tester) async {
          await pumpBubble(
            tester,
            userTurn,
            locale: locale,
            width: 320,
            textScale: 2.0,
          );
          expect(tester.takeException(), isNull);

          await pumpBubble(
            tester,
            assistantTurn,
            locale: locale,
            width: 320,
            textScale: 2.0,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
