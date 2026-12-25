import 'dart:ui' show BoxHeightStyle;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/history_drawer_page.dart';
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

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => 'none';
}

class _Sessions extends SessionsController {
  @override
  Future<List<SessionRow>> build() async => [
    const SessionRow(
      id: 's1',
      title: 'Museum visit',
      createdAt: 0,
      updatedAt: 0,
    ),
  ];
}

/// XC-45.12 (owner, 2026-11-10): one rule for a word wider than its row.
/// Text wraps between words at its full size, and only a single word wider
/// than the whole row is drawn smaller: Call History reads "just" / "now" at
/// full size while "Auto-detect ·" and a date stay smaller, and Chat
/// History's "Conversations" is drawn smaller to stay whole. Chinese, which
/// wraps between characters, keeps History's one-line parts (REG-234.2).
/// A part with a hyphen that would be drawn below 0.6 of its size wraps at
/// its hyphens at 0.6 instead (owner, 2026-11-11, UNC-187).
///
/// Its own file: where a word runs out of room depends on the font, so this
/// file draws the app's text in the fonts a phone does, Roboto and Noto Sans
/// CJK SC (support/real_fonts.dart), and they stay loaded for every test here.
void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  /// The paragraph that draws exactly [text], in [within] if given; a part
  /// drawn at History's smallest size has a zero-width space after each
  /// hyphen (UNC-187).
  RenderParagraph paragraph(
    WidgetTester tester,
    String text, {
    Finder? within,
  }) => tester
      .renderObjectList<RenderParagraph>(
        within == null
            ? find.byType(RichText)
            : find.descendant(of: within, matching: find.byType(RichText)),
      )
      .singleWhere(
        (p) => p.text.toPlainText().replaceAll('\u200B', '') == text,
      );

  /// The scale [text] is drawn at.
  double scaleOf(WidgetTester tester, String text, {Finder? within}) {
    final p = paragraph(tester, text, within: within);
    return MatrixUtils.transformRect(
          p.getTransformTo(null),
          Offset.zero & p.size,
        ).width /
        p.size.width;
  }

  /// The lines [part] of [text] is drawn on.
  int linesOf(
    WidgetTester tester,
    String text, {
    String? part,
    Finder? within,
  }) {
    final p = paragraph(tester, text, within: within);
    final drawn = p.text.toPlainText();
    final start = part == null ? 0 : drawn.indexOf(part);
    return p
        .getBoxesForSelection(
          TextSelection(
            baseOffset: start,
            extentOffset: start + (part ?? drawn).length,
          ),
          boxHeightStyle: BoxHeightStyle.max,
        )
        .map((box) => box.top)
        .toSet()
        .length;
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('XC-45.12: on a 320 px phone at OS text ×2 Call History wraps '
        'a time between its words at full size and draws only a word wider '
        'than the row smaller (${locale.languageCode})', (tester) async {
      final speech = TestSpeech(db);
      addTearDown(speech.events.close);
      final now = DateTime.now();
      final old = now.subtract(const Duration(days: 40));
      await tester.runAsync(() async {
        for (final (id, language, at) in [
          ('auto-now', kCallLanguageAuto, now),
          (
            'auto-45m',
            kCallLanguageAuto,
            now.subtract(const Duration(minutes: 45)),
          ),
          ('es-old', 'es', old),
        ]) {
          await CallRepo(db).saveSession(
            sessionId: id,
            language: language,
            turns: [CallTurn(id: '$id-u', role: Role.user, text: 'Hello')],
          );
          await db.customStatement(
            'UPDATE call_sessions SET updated_at = ? WHERE id = ?',
            [at.millisecondsSinceEpoch, id],
          );
        }
      });
      // The view, not only the surface, so the drawer takes a phone's width;
      // tall, so the drawer builds every row at OS text ×2.
      tester.view.physicalSize = const Size(320, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
          locale: locale,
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

      final date =
          '${old.year}-${old.month.toString().padLeft(2, '0')}-'
          '${old.day.toString().padLeft(2, '0')}';
      // A no-break space before the dot (REG-247.34).
      final auto = '${l10n.callLanguageAuto}\u00A0·';
      for (final (id, language, time) in [
        ('auto-now', auto, l10n.relTimeJustNow),
        ('auto-45m', auto, l10n.relTimeMinutes(45)),
        ('es-old', 'ES\u00A0·', date),
      ]) {
        final row = find.byKey(ValueKey('call-history-row:$id'));
        final context = tester.element(row);
        final smallest =
            MediaQuery.textScalerOf(context).scale(
              DefaultTextStyle.of(
                context,
              ).style.merge(AppTypography.micro(context)).fontSize!,
            ) *
            HistoryDetailLine.smallestScale;
        // A part with a hyphen that 0.6 of its size doesn't fit on one line
        // is drawn at 0.6 and wraps only after its hyphens (UNC-187).
        bool expectFloored(String part) {
          final p = paragraph(tester, part, within: row);
          if (p.textScaler != TextScaler.noScaling) return false;
          expect(part, contains('-'));
          expect(p.text.style!.fontSize, closeTo(smallest, 0.01));
          for (final piece in part.split(RegExp('(?<=-)'))) {
            expect(
              linesOf(tester, part, part: piece, within: row),
              1,
              reason: '$piece of $part',
            );
          }
          return true;
        }

        // The language with its dot is one word: on one line, drawn smaller
        // where wider than the row, as 自动检测 · is here.
        if (!expectFloored(language)) {
          expect(linesOf(tester, language, within: row), 1, reason: language);
          expect(
            scaleOf(tester, language, within: row),
            language == auto ? lessThan(1) : 1,
            reason: language,
          );
        }
        final words = time.split(' ');
        if (words.length == 1) {
          // A date, or a Chinese time: one word, on one line.
          if (!expectFloored(time)) {
            expect(linesOf(tester, time, within: row), 1, reason: time);
          }
          continue;
        }
        // "just" / "now", "45m" / "ago": at full size, a word a line.
        expect(scaleOf(tester, time, within: row), 1, reason: time);
        expect(linesOf(tester, time, within: row), words.length, reason: time);
        for (final word in words) {
          expect(
            linesOf(tester, time, part: word, within: row),
            1,
            reason: '$word of $time',
          );
        }
      }
    });
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('XC-45.12: on a 320 px phone at OS text ×2 Chat History draws '
        'a title word wider than the row smaller, whole on one line '
        '(${locale.languageCode})', (tester) async {
      tester.view.physicalSize = const Size(320, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          chatControllerProvider.overrideWith(_Chat.new),
          sessionsControllerProvider.overrideWith(_Sessions.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const Scaffold(drawer: HistoryDrawer(), body: SizedBox.shrink()),
          locale: locale,
          theme: AppTheme.light(),
        ),
      );
      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final title = lookupAppLocalizations(locale).historyConversations;
      expect(linesOf(tester, title), 1, reason: title);
      final row = tester.getRect(find.byType(Drawer));
      final drawn = MatrixUtils.transformRect(
        paragraph(tester, title).getTransformTo(null),
        Offset.zero & paragraph(tester, title).size,
      );
      expect(drawn.right, lessThanOrEqualTo(row.right));
      if (locale.languageCode == 'en') {
        expect(scaleOf(tester, title), lessThan(1), reason: title);
      } else {
        expect(scaleOf(tester, title), 1, reason: title);
      }
    });
  }
}
