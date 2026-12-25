import 'dart:ui' show BoxHeightStyle;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestSpeech;
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// A call whose state the test sets; it starts nothing.
class _Call extends CallController {
  @override
  CallState build() => const CallState();

  @override
  Future<void> start({String language = 'en'}) async {}
}

/// Call History's "language · time" line with the OS Bold Text setting on.
///
/// Its own file: Bold Text widens letters only in a font with a bold face,
/// which the test font hasn't, so this file draws the app's text in the fonts
/// a phone does (support/real_fonts.dart), and they stay loaded for every
/// test here.
void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  for (final textScale in const [1.0, 2.0]) {
    testWidgets('CALL-36.1: with Bold Text on, a Chinese History row on a '
        'phone 320 to 430 px wide breaks its subtitle only between the '
        'language and the time (OS text ×$textScale)', (tester) async {
      final speech = TestSpeech(db);
      addTearDown(speech.events.close);
      final now = DateTime.now().millisecondsSinceEpoch;
      const minute = 60 * 1000;
      await tester.runAsync(() async {
        for (final (id, language, minutesAgo) in [
          ('es-now', 'es', 0),
          ('zh-2d', 'zh', 2 * 24 * 60),
          ('zh-12m', 'zh', 12),
          ('auto-now', kCallLanguageAuto, 0),
          ('auto-5m', kCallLanguageAuto, 5),
        ]) {
          await CallRepo(db).saveSession(
            sessionId: id,
            language: language,
            turns: [CallTurn(id: '$id-u', role: Role.user, text: 'Hello')],
          );
          await db.customStatement(
            'UPDATE call_sessions SET updated_at = ? WHERE id = ?',
            [now - minutesAgo * minute, id],
          );
        }
      });
      // The view, not only the surface, so the drawer takes a phone's width;
      // tall, so the drawer builds every row at OS text ×2.
      tester.view.physicalSize = const Size(320, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(boldText: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          callProvider.overrideWith(_Call.new),
          speechServiceProvider.overrideWithValue(speech),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const CallScreen(),
          locale: const Locale('zh'),
          theme: AppTheme.light(),
        ),
      );
      await tester.pump();
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      for (var i = 0; i < 50 && find.byType(ListView).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);

      // How many lines [phrase] takes in the row.
      int linesOf(String id, String phrase) {
        final paragraph = tester
            .renderObjectList<RenderParagraph>(
              find.descendant(
                of: find.byKey(ValueKey('call-history-row:$id')),
                matching: find.byType(RichText),
              ),
            )
            .firstWhere((p) => p.text.toPlainText().contains(phrase));
        final start = paragraph.text.toPlainText().indexOf(phrase);
        return paragraph
            .getBoxesForSelection(
              TextSelection(
                baseOffset: start,
                extentOffset: start + phrase.length,
              ),
              boxHeightStyle: BoxHeightStyle.max,
            )
            .map((box) => box.top)
            .toSet()
            .length;
      }

      // Where the bold line runs out of room depends on the width, so every
      // one.
      for (var width = 320.0; width <= 430; width++) {
        tester.view.physicalSize = Size(width, 1400);
        await tester.pump();
        expect(tester.takeException(), isNull);
        for (final (id, language, time) in [
          ('es-now', 'ES', l10n.relTimeJustNow),
          ('zh-2d', 'ZH', l10n.relTimeDays(2)),
          ('zh-12m', 'ZH', l10n.relTimeMinutes(12)),
          ('auto-now', l10n.callLanguageAuto, l10n.relTimeJustNow),
          ('auto-5m', l10n.callLanguageAuto, l10n.relTimeMinutes(5)),
        ]) {
          expect(linesOf(id, language), 1, reason: '$language at $width px');
          expect(linesOf(id, time), 1, reason: '$time ($id) at $width px');
        }
      }
    });
  }
}
