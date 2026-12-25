import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_voices.dart' show kCallLanguageAuto;
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/history_drawer_page.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestSpeech;
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

final _now = DateTime.now();

/// The rows' ages: now, two hours and 40 days (a date).
const _ages = [Duration.zero, Duration(hours: 2), Duration(days: 40)];

/// Draw's image counts, one per row.
const _counts = [1, 3, 12];

int _at(Duration age) => _now.subtract(age).millisecondsSinceEpoch;

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => 'none';
}

class _Sessions extends SessionsController {
  @override
  Future<List<SessionRow>> build() async => [
    for (final (i, age) in _ages.indexed)
      SessionRow(
        id: 's$i',
        title: 'Visit',
        createdAt: _at(age),
        updatedAt: _at(age),
      ),
  ];
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState();
}

class _DrawHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => [
    for (final (i, age) in _ages.indexed)
      DrawSessionEntry(
        sessionId: 'd$i',
        title: 'Visit',
        imageCount: _counts[i],
        updatedAt: _at(age),
        thumbnailId: '',
      ),
  ];
}

/// A call that starts nothing.
class _Call extends CallController {
  @override
  CallState build() => const CallState();
  @override
  Future<void> start({String language = 'en'}) async {}
}

/// UNC-187 (owner, 2026-11-11, B): a History row's detail part is drawn
/// smaller to stay on one line only down to 0.6 of the chosen size; a part
/// that would need less wraps at 0.6, Chinese between characters and a date
/// or "Auto-detect" at its dashes. Before, on a 320 px phone at OS text ×2
/// and Text size 20, Draw drew "12 张图片 ·" at 0.37 of the size and a date
/// at 0.36, and Call "Auto-detect ·" at 0.39. An English word has no place to
/// wrap and keeps the word rule (XC-45.12). Chat, Draw and Call share the
/// line ([HistoryDetailLine]).
///
/// The fonts a phone draws with, Roboto and Noto Sans CJK SC
/// (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> open(
    WidgetTester tester,
    Widget screen,
    List<Override> overrides,
    Locale locale,
  ) async {
    tester.view.physicalSize = const Size(320, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        screen,
        locale: locale,
        theme: AppTheme.light(themeSize: UiTextSizeNotifier.maxSize),
      ),
    );
    await tester.pump();
    tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
    for (
      var i = 0;
      i < 50 && find.byType(HistoryDetailLine).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  }

  /// Every paragraph of every detail line inside the drawer, and each one
  /// with a place to wrap (Chinese, a dash) drawn at 0.6 of the chosen size
  /// or more. Returns the lines' text.
  List<String> expectFloor(WidgetTester tester) {
    final lines = find.byType(HistoryDetailLine);
    expect(lines, findsWidgets);
    final context = tester.element(lines.first);
    final chosen = MediaQuery.textScalerOf(context).scale(
      DefaultTextStyle.of(
        context,
      ).style.merge(AppTypography.micro(context)).fontSize!,
    );
    final drawer = tester.getRect(find.byType(Drawer));
    final texts = <String>[];
    final shares = <String, double>{};
    for (final line in lines.evaluate()) {
      final paragraphs = tester.renderObjectList<RenderParagraph>(
        find.descendant(
          of: find.byWidget(line.widget),
          matching: find.byType(RichText),
        ),
      );
      final text = StringBuffer();
      for (final p in paragraphs) {
        final plain = p.text.toPlainText().replaceAll('\u200B', '');
        text.write(plain);
        final rect = MatrixUtils.transformRect(
          p.getTransformTo(null),
          Offset.zero & p.size,
        );
        final drawn =
            p.textScaler.scale(p.text.style!.fontSize!) *
            rect.width /
            p.size.width;
        if (RegExp(r'[\u4e00-\u9fff-]').hasMatch(plain)) {
          shares[plain] = drawn / chosen;
        }
        // A date or "Auto-detect ·" at the smallest size wraps only after
        // its dashes.
        final raw = p.text.toPlainText();
        if (raw.contains('\u200B') &&
            !RegExp(r'[\u4e00-\u9fff]').hasMatch(raw)) {
          var start = 0;
          for (final piece in raw.split('\u200B')) {
            final tops = p
                .getBoxesForSelection(
                  TextSelection(
                    baseOffset: start,
                    extentOffset: start + piece.length,
                  ),
                )
                .map((box) => box.top)
                .toSet();
            expect(tops, hasLength(1), reason: '"$piece" of "$plain" is split');
            start += piece.length + 1;
          }
        }
        expect(
          rect.right,
          lessThanOrEqualTo(drawer.right + 0.01),
          reason: plain,
        );
      }
      texts.add(text.toString());
    }
    expect(
      shares.values.every((share) => share >= 0.6 - 1e-9),
      isTrue,
      reason: '$shares',
    );
    return texts;
  }

  String date(Duration age) {
    final at = _now.subtract(age);
    return '${at.year}-${at.month.toString().padLeft(2, '0')}-'
        '${at.day.toString().padLeft(2, '0')}';
  }

  /// [text] without spaces and line breaks, so a line drawn whole and one
  /// drawn part by part compare alike.
  String squash(String text) => text.replaceAll(RegExp(r'\s'), '');

  for (final locale in const [Locale('zh'), Locale('en')]) {
    final name = '${locale.languageCode}, 320 px, OS text ×2, Text size 20';
    final l10n = lookupAppLocalizations(locale);
    testWidgets('Chat History draws no detail part below 0.6 of its size '
        '($name)', (tester) async {
      await open(tester, const Scaffold(drawer: HistoryDrawer()), [
        chatControllerProvider.overrideWith(_Chat.new),
        sessionsControllerProvider.overrideWith(_Sessions.new),
      ], locale);
      expect(expectFloor(tester).map(squash), contains(date(_ages.last)));
    });

    testWidgets('Draw History draws no detail part below 0.6 of its size, '
        'wrapping instead ($name)', (tester) async {
      await open(tester, const Scaffold(drawer: DrawHistoryDrawer()), [
        drawControllerProvider.overrideWith(_Draw.new),
        drawHistoryProvider.overrideWith(_DrawHistory.new),
      ], locale);
      expect(
        expectFloor(tester).map(squash),
        contains(
          squash('${l10n.drawHistoryImageCount(12)} · ${date(_ages.last)}'),
        ),
      );
    });

    testWidgets('Call History draws no detail part below 0.6 of its size '
        '($name)', (tester) async {
      final speech = TestSpeech(db);
      addTearDown(speech.events.close);
      await tester.runAsync(() async {
        for (final (i, age) in _ages.indexed) {
          await CallRepo(db).saveSession(
            sessionId: 'c$i',
            language: kCallLanguageAuto,
            turns: [CallTurn(id: 'c$i-u', role: Role.user, text: 'Hello')],
          );
          await db.customStatement(
            'UPDATE call_sessions SET updated_at = ? WHERE id = ?',
            [_at(age), 'c$i'],
          );
        }
      });
      await open(tester, const CallScreen(), [
        callProvider.overrideWith(_Call.new),
        speechServiceProvider.overrideWithValue(speech),
      ], locale);
      expect(
        expectFloor(tester).map(squash),
        contains(squash('${l10n.callLanguageAuto} · ${date(_ages.last)}')),
      );
    });
  }
}
