import 'dart:ui' show BoxHeightStyle;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

final _now = DateTime.now();

/// The rows' ages: History's relative times (one and two digits) and a date.
final _ages = [
  Duration.zero,
  const Duration(minutes: 5),
  const Duration(minutes: 45),
  const Duration(hours: 2),
  const Duration(hours: 23),
  const Duration(days: 1),
  const Duration(days: 40),
];

/// Draw's image counts, cycled through the rows.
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
        imageCount: _counts[i % _counts.length],
        updatedAt: _at(age),
        thumbnailId: '',
      ),
  ];
}

/// CHAT-32 line 10: the line under a Chat or Draw History title follows
/// Call's rule in Chinese (REG-234.2, DESIGN.md §7). On a 320 px phone at OS
/// text ×2 a Chinese time (刚刚, 5分钟前, 2小时前, 1天前), a date and Draw's
/// image count (1 张图片) each stay whole on one line, drawn smaller when
/// wider than the row; they split "2小时" / "前" and "1 张" / "图片 ·" before.
/// English still wraps between its words, none split. A part that would be
/// drawn below 0.6 of its size is drawn at 0.6 and wraps, Chinese between
/// characters and a date only after its dashes (owner, 2026-11-11, UNC-187).
///
/// Its own file: where a part runs out of room depends on the font, so this
/// file draws the app's text in the fonts a phone does, Roboto and Noto Sans
/// CJK SC, whose Chinese characters are a full em wide
/// (support/real_fonts.dart), and they stay loaded for every test here.
void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> open(
    WidgetTester tester,
    Widget drawer,
    List<Override> overrides,
    Locale locale,
    double textSize,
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
        Scaffold(drawer: drawer, body: const SizedBox.shrink()),
        locale: locale,
        theme: AppTheme.light(themeSize: textSize),
      ),
    );
    tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  /// Checks every paragraph in the drawer that draws [part]: on one line and
  /// inside the drawer. A part drawn at History's smallest size, with a
  /// zero-width space after each dash (UNC-187), may wrap there, and Chinese
  /// between its characters.
  void expectWhole(WidgetTester tester, String part) {
    final drawer = tester.getRect(find.byType(Drawer));
    final paragraphs = tester
        .renderObjectList<RenderParagraph>(
          find.descendant(
            of: find.byType(Drawer),
            matching: find.byType(RichText),
          ),
        )
        .where(
          (p) => p.text.toPlainText().replaceAll('\u200B', '').contains(part),
        )
        .toList();
    expect(paragraphs, isNotEmpty, reason: part);
    for (final p in paragraphs) {
      final text = p.text.toPlainText();
      final floored = p.textScaler == TextScaler.noScaling;
      if (!floored || !RegExp(r'[\u4e00-\u9fff]').hasMatch(part)) {
        for (final piece in floored ? part.split(RegExp('(?<=-)')) : [part]) {
          final start = text.indexOf(piece);
          final boxes = p.getBoxesForSelection(
            TextSelection(
              baseOffset: start,
              extentOffset: start + piece.length,
            ),
            boxHeightStyle: BoxHeightStyle.max,
          );
          expect(
            boxes.map((box) => box.top).toSet(),
            hasLength(1),
            reason: '"$piece" of "$text" is split',
          );
        }
      }
      final drawn = MatrixUtils.transformRect(
        p.getTransformTo(null),
        Offset.zero & p.size,
      );
      expect(drawn.right, lessThanOrEqualTo(drawer.right + 0.01), reason: part);
    }
  }

  /// [parts] whole: a Chinese part on one line, an English part word by
  /// word.
  void expectParts(WidgetTester tester, Iterable<String> parts) {
    for (final part in parts) {
      if (RegExp(r'[\u4e00-\u9fff]').hasMatch(part)) {
        expectWhole(tester, part);
      } else {
        for (final word in part.split(' ')) {
          expectWhole(tester, word);
        }
      }
    }
  }

  String time(AppLocalizations l10n, Duration age) => switch (age) {
    Duration(inMinutes: < 1) => l10n.relTimeJustNow,
    Duration(inHours: < 1) => l10n.relTimeMinutes(age.inMinutes),
    Duration(inDays: < 1) => l10n.relTimeHours(age.inHours),
    Duration(inDays: < 7) => l10n.relTimeDays(age.inDays),
    _ => () {
      final at = _now.subtract(age);
      return '${at.year}-${at.month.toString().padLeft(2, '0')}-'
          '${at.day.toString().padLeft(2, '0')}';
    }(),
  };

  for (final textSize in const [
    UiTextSizeNotifier.defaultSize,
    UiTextSizeNotifier.maxSize,
  ]) {
    for (final locale in const [Locale('zh'), Locale('en')]) {
      final name = '${locale.languageCode}, Text size ${textSize.toInt()}';
      testWidgets('Chat History keeps each time under a title whole on a '
          '320 px phone at OS text ×2 ($name)', (tester) async {
        await open(
          tester,
          const HistoryDrawer(),
          [
            chatControllerProvider.overrideWith(_Chat.new),
            sessionsControllerProvider.overrideWith(_Sessions.new),
          ],
          locale,
          textSize,
        );
        final l10n = lookupAppLocalizations(locale);
        expectParts(tester, [for (final age in _ages) time(l10n, age)]);
        expect(tester.takeException(), isNull);
      });

      testWidgets('Draw History keeps the image count and the time under a '
          'title each whole on a 320 px phone at OS text ×2 ($name)', (
        tester,
      ) async {
        await open(
          tester,
          const DrawHistoryDrawer(),
          [
            drawControllerProvider.overrideWith(_Draw.new),
            drawHistoryProvider.overrideWith(_DrawHistory.new),
          ],
          locale,
          textSize,
        );
        final l10n = lookupAppLocalizations(locale);
        expectParts(tester, [
          for (final count in _counts) l10n.drawHistoryImageCount(count),
          for (final age in _ages) time(l10n, age),
        ]);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
