import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/notice_badge.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

// The notification centre as the owner chose it (2026-11-13, NOTIF-2 A, with
// their change 2): a borderless top row per notice, the time under the title
// where the five don't fit, no remedy buttons but the remedy phrase
// underlined and tappable, the underline at one height under the arrow.

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

/// The service with [seed] in place of what it restored.
class _Seeded extends NotificationService {
  _Seeded(this.seed);
  final List<AppNotification> seed;

  @override
  List<AppNotification> build() {
    super.build();
    return seed;
  }
}

/// The card's mixed list: notices in both languages, with and without a
/// destination, one a plain diagnostic error.
List<AppNotification> _mixed(DateTime now) => [
  AppNotification(
    id: 1,
    message: _en.webSearchKeyLimitNotice('Tavily'),
    level: NotificationLevel.warning,
    at: now,
  ),
  AppNotification(
    id: 2,
    message: _en.voiceNoInputModelRemedy,
    level: NotificationLevel.warning,
    at: now.subtract(const Duration(minutes: 4)),
    action: NotificationAction.speechModels,
  ),
  AppNotification(
    id: 3,
    message: 'Failed to download SenseVoice Small: HTTP 502 Bad Gateway',
    level: NotificationLevel.error,
    at: now.subtract(const Duration(minutes: 18)),
  ),
  AppNotification(
    id: 4,
    message: _zh.voiceReadAloudEnglishOnly('中文'),
    level: NotificationLevel.warning,
    at: now.subtract(const Duration(hours: 2)),
    action: NotificationAction.voiceSettings,
  ),
  AppNotification(
    id: 5,
    message: _en.keyStoreReenterKey,
    level: NotificationLevel.error,
    at: now.subtract(const Duration(hours: 6)),
  ),
  AppNotification(
    id: 6,
    message: _zh.drawTitleModelWarning,
    level: NotificationLevel.warning,
    at: now.subtract(const Duration(days: 1)),
    action: NotificationAction.generalSettings,
  ),
];

class _Host {
  _Host(this.container, this.router, this.visited);
  final ProviderContainer container;
  final GoRouter router;
  final List<Uri> visited;
}

/// The centre on a [size] window at OS text [scale], [seed] in it, with the
/// toast scope (for Undo) and a page at every route a phrase opens.
Future<_Host> _pump(
  WidgetTester tester, {
  required List<AppNotification> seed,
  Size size = const Size(390, 844),
  double scale = 1,
  double dpr = 1,
  Locale locale = const Locale('en'),
  bool dark = false,
}) async {
  _messages
    ..clear()
    ..addEntries(seed.map((n) => MapEntry(n.id, n.message)));
  final db = AppDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWith(() => _Seeded(seed)),
    ],
  );
  final visited = <Uri>[];
  Widget page(GoRouterState state) {
    visited.add(state.uri);
    return Scaffold(body: Text('page ${state.uri}'));
  }

  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const NotificationsScreen()),
      for (final path in [
        '/settings/providers',
        '/settings/voice',
        '/settings/search',
        '/settings/general',
      ])
        GoRoute(path: path, builder: (_, state) => page(state)),
    ],
  );
  tester.view.physicalSize = size * dpr;
  tester.view.devicePixelRatio = dpr;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.reset();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    router.dispose();
    container.dispose();
    await tester.runAsync(db.close);
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        locale: locale,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) =>
            NotificationToastScope(router: router, child: child!),
      ),
    ),
  );
  await tester.runAsync(() => pumpEventQueue(times: 10));
  await tester.pumpAndSettle();
  return _Host(container, router, visited);
}

/// Each seeded notice's message, by id, for the finders.
final _messages = <int, String>{};

/// [drawn] as written: a Settings path is drawn with a word joiner between
/// its characters and no-break spaces, so it wraps whole (owner, 2026-11-15,
/// REG-263.22 B).
String _asWritten(String drawn) =>
    drawn.replaceAll(RegExp('[\u2060\u200b]'), '').replaceAll('\u00a0', ' ');

/// [phrase] as the centre draws it where it moved to stay whole
/// ([_asWritten]'s inverse): a Settings path, or the underlined phrase
/// whatever it says (owner, 2026-11-29, REMEDY-ONE-LINE B).
String _joined(String phrase) => phrase.runes
    .map((c) => c == 0x20 ? '\u00a0' : String.fromCharCode(c))
    .join('\u2060');

/// The widget that draws [message]: the centre's RichText (its plain text,
/// not the link's spoken label) or the old centre's SelectableText field.
Finder _message(String message) => find.byWidgetPredicate(
  (w) =>
      (w is RichText &&
          _asWritten(w.text.toPlainText(includeSemanticsLabels: false)) ==
              message) ||
      (w is EditableText && w.controller.text == message),
);

/// The row of notice [id]: the nearest Column around its message (which old
/// and new rows both have), so the tests also run on the old centre.
Finder _row(int id) => find
    .ancestor(of: _message(_messages[id]!).first, matching: find.byType(Column))
    .first;

/// The top row's five rects: badge, title, time, Copy's and Delete's icons.
List<Rect> _topRow(WidgetTester tester, int id, String title) {
  final row = _row(id);
  Rect within(Finder f) =>
      tester.getRect(find.descendant(of: row, matching: f).first);
  final time = find.descendant(
    of: find.descendant(of: row, matching: find.byType(Tooltip)),
    matching: find.byType(Text),
  );
  return [
    // The level icon, at the badge's centre.
    within(find.byType(Icon)),
    within(find.text(title)),
    tester.getRect(time.first),
    within(
      find.descendant(of: find.byType(CopyButton), matching: find.byType(Icon)),
    ),
    within(
      find.descendant(
        of: findTooltip(_l10n(tester).notificationsClearTooltip),
        matching: find.byType(Icon),
      ),
    ),
  ];
}

AppLocalizations _l10n(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(NotificationsScreen)));

/// The paragraph that draws notice [id]'s message.
RenderParagraph _paragraph(WidgetTester tester, int id) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(
        of: _row(id),
        matching: find.byWidgetPredicate(
          (w) =>
              w is RichText &&
              _asWritten(w.text.toPlainText(includeSemanticsLabels: false)) ==
                  _messages[id],
        ),
      ),
    );

/// The global centre of the character at [offset] in [paragraph].
Offset _charCentre(RenderParagraph paragraph, int offset) {
  final box = paragraph
      .getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + 1),
      )
      .first;
  return paragraph.localToGlobal(box.toRect().center);
}

/// The spans of [paragraph] a tap can reach, as (text, has a recognizer).
List<(String, bool)> _spans(RenderParagraph paragraph) {
  final spans = <(String, bool)>[];
  paragraph.text.visitChildren((span) {
    if (span is TextSpan && span.text != null) {
      spans.add((span.text!, span.recognizer != null));
    }
    return true;
  });
  return spans;
}

/// The device-pixel rows the underline covers under each character of
/// [range] in [paragraph]: the rows, from the one under its line's baseline
/// to a quarter em below it, where every column of the character is at
/// least a quarter of the way from [ground] to [ink] (a 0.68 px line at
/// 1× covers no row by half). Each entry: the character, its line, those
/// rows counted from that line's baseline row, and for every row of that
/// band the most any column of the character has of [ink] (the glyph's own
/// ink, as the phrase is drawn in it too).
Future<List<(String, int, List<int>, Map<int, double>)>> _underline(
  WidgetTester tester,
  RenderParagraph paragraph,
  TextRange range, {
  required Color ink,
  required Color ground,
  required double dpr,
}) async {
  RenderObject boundary = paragraph;
  while (boundary is! RenderRepaintBoundary) {
    boundary = boundary.parent!;
  }
  final card = boundary;
  final (width, rgba) = (await tester.runAsync(() async {
    final image = await card.toImage(pixelRatio: dpr);
    final data = await image.toByteData();
    final w = image.width;
    image.dispose();
    return (w, data!);
  }))!;
  final painter = TextPainter(
    text: paragraph.text,
    textDirection: paragraph.textDirection,
    textScaler: paragraph.textScaler,
    locale: paragraph.locale,
  )..layout(maxWidth: paragraph.constraints.maxWidth);
  final lines = painter.computeLineMetrics();
  painter.dispose();
  final origin = paragraph.localToGlobal(Offset.zero, ancestor: card);
  double toward(int x, int y) {
    final i = (y * width + x) * 4;
    var sum = 0.0;
    var norm = 0.0;
    for (final (c, a, b) in [
      (rgba.getUint8(i), ink.r, ground.r),
      (rgba.getUint8(i + 1), ink.g, ground.g),
      (rgba.getUint8(i + 2), ink.b, ground.b),
    ]) {
      final d = (a - b) * 255;
      sum += (c - b * 255) * d;
      norm += d * d;
    }
    return sum / norm;
  }

  final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
  return [
    for (var i = range.start; i < range.end; i++)
      () {
        // A word joiner has no box and no ink of its own.
        if (text[i] == '\u2060' || text[i] == '\u200b') return null;
        final box = paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: i, extentOffset: i + 1),
            )
            .first;
        final mid = (box.top + box.bottom) / 2;
        final line = lines.indexWhere((l) => mid <= l.baseline + l.descent);
        final metrics = lines[line < 0 ? lines.length - 1 : line];
        final baseline = ((origin.dy + metrics.baseline) * dpr).floor();
        final x0 = ((origin.dx + box.left) * dpr).ceil() + 1;
        final x1 = ((origin.dx + box.right) * dpr).floor() - 1;
        final em =
            paragraph.textScaler.scale(paragraph.text.style!.fontSize!) * dpr;
        // A space narrower than two pixels at 1× has no inner column.
        if (x1 <= x0) return null;
        final band = {
          for (var y = baseline + 1; y <= baseline + em / 4; y++)
            y - baseline: [for (var x = x0; x < x1; x++) toward(x, y)],
        };
        return (
          text[i] == '\u00a0' ? ' ' : text[i],
          metrics.lineNumber,
          [
            for (final MapEntry(:key, :value) in band.entries)
              if (value.every((v) => v >= 0.25)) key,
          ],
          {
            for (final MapEntry(:key, :value) in band.entries)
              key: value.reduce((a, b) => a > b ? a : b),
          },
        );
      }(),
  ].nonNulls.toList();
}

/// [node]'s box in the view's logical pixels.
Rect _globalRect(WidgetTester tester, SemanticsNode node) {
  var rect = node.rect;
  for (SemanticsNode? at = node; at != null; at = at.parent) {
    if (at.transform case final transform?) {
      rect = MatrixUtils.transformRect(transform, rect);
    }
  }
  final dpr = tester.view.devicePixelRatio;
  return Rect.fromLTRB(
    rect.left / dpr,
    rect.top / dpr,
    rect.right / dpr,
    rect.bottom / dpr,
  );
}

/// Whether [phrase] wraps in [paragraph]: ends past the line it starts on.
bool _wraps(RenderParagraph paragraph, String phrase) {
  final drawn = paragraph.text.toPlainText(includeSemanticsLabels: false);
  final at = drawn.contains(_joined(phrase)) ? _joined(phrase) : phrase;
  final start = drawn.indexOf(at);
  expect(start, greaterThanOrEqualTo(0), reason: phrase);
  final painter = TextPainter(
    text: paragraph.text,
    textDirection: paragraph.textDirection,
    textScaler: paragraph.textScaler,
    locale: paragraph.locale,
  )..layout(maxWidth: paragraph.constraints.maxWidth);
  final line = painter.getLineBoundary(TextPosition(offset: start));
  painter.dispose();
  return start + at.length > line.end;
}

void main() {
  setUpAll(loadRealFonts);

  group('the top row', () {
    // Tall windows, so every row is built; the width is what is tried. At
    // 320 px “Voice input 4m ago” doesn't fit beside Copy and Delete, so its
    // time goes under the title, as the card's A render draws it.
    for (final (name, size, locale, stacked) in [
      ('390 px en', const Size(390, 2000), const Locale('en'), <int>{}),
      ('320 px en', const Size(320, 2000), const Locale('en'), {2}),
      ('desktop en', const Size(1200, 2000), const Locale('en'), <int>{}),
      ('390 px zh', const Size(390, 2000), const Locale('zh'), <int>{}),
      ('320 px zh', const Size(320, 2000), const Locale('zh'), <int>{}),
    ]) {
      testWidgets('at $name: badge · title · time · Copy · Delete centred on '
          'one line${stacked.isEmpty ? '' : ', but the time under the title '
                    'of notices $stacked'}', (tester) async {
        final seed = _mixed(DateTime.now());
        await _pump(tester, seed: seed, size: size, locale: locale);
        final l10n = _l10n(tester);
        for (final notice in seed) {
          final title = notice.action == NotificationAction.speechModels
              ? l10n.settingsVoiceVoiceInput
              : notice.level == NotificationLevel.error
              ? l10n.notificationsLevelError
              : l10n.notificationsLevelWarning;
          final [badge, label, time, copy, delete] = _topRow(
            tester,
            notice.id,
            title,
          );
          final block = label.expandToInclude(time);
          for (final rect in [block, copy, delete]) {
            expect(rect.center.dy, closeTo(badge.center.dy, 0.5));
          }
          // 10 px after the 28 px badge.
          expect(
            label.left,
            closeTo(badge.center.dx + NoticeBadge.size / 2 + 10, 0.5),
          );
          if (stacked.contains(notice.id)) {
            expect(time.top, greaterThanOrEqualTo(label.bottom - 0.5));
            expect(time.left, label.left);
          } else {
            expect(time.center.dy, closeTo(label.center.dy, 0.5));
            expect(time.left, closeTo(label.right + AppSpacing.sm, 0.5));
          }
          expect(copy.left, greaterThan(time.right));
          expect(delete.left, greaterThan(copy.right));
          // The message starts at the badge's edge.
          expect(
            _paragraph(tester, notice.id).localToGlobal(Offset.zero).dx,
            closeTo(badge.center.dx - NoticeBadge.size / 2, 0.5),
          );
        }
      });
    }

    testWidgets('at 320 px, OS text ×2, in Chinese: 4分钟前 goes under 语音输入; '
        '刚刚 stays beside 警告', (tester) async {
      final seed = _mixed(DateTime.now());
      await _pump(
        tester,
        seed: seed,
        size: const Size(320, 3000),
        scale: 2,
        locale: const Locale('zh'),
      );
      // Before: the time always went under the title, at every width.
      final [badge, title, time, copy, delete] = _topRow(tester, 2, '语音输入');
      expect(
        find.descendant(of: _row(2), matching: find.text('4分钟前')),
        findsOneWidget,
      );
      expect(time.top, greaterThanOrEqualTo(title.bottom - 0.5));
      expect(time.left, closeTo(title.left, 0.5));
      final block = title.expandToInclude(time);
      for (final rect in [badge, copy, delete]) {
        expect(rect.center.dy, closeTo(block.center.dy, 0.5));
      }

      final [b1, t1, time1, c1, d1] = _topRow(tester, 1, '警告');
      expect(
        find.descendant(of: _row(1), matching: find.text('刚刚')),
        findsOneWidget,
      );
      expect(time1.left, closeTo(t1.right + AppSpacing.sm, 0.5));
      for (final rect in [t1, time1, c1, d1]) {
        expect(rect.center.dy, closeTo(b1.center.dy, 0.5));
      }
    });
  });

  group('the remedy phrase', () {
    testWidgets('no Download, Voice & speech or General button', (
      tester,
    ) async {
      await _pump(
        tester,
        seed: _mixed(DateTime.now()),
        size: const Size(390, 2000),
      );
      // Before: a Download FilledButton, Voice & speech and General
      // TextButtons under their messages.
      expect(find.byType(FilledButton), findsNothing);
      for (final label in [
        _en.modelActionDownload,
        _en.settingsVoice,
        _en.generalTitle,
      ]) {
        expect(find.widgetWithText(ButtonStyleButton, label), findsNothing);
      }
    });

    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets('a tap on the phrase opens its page; the rest is plain '
          '(${locale.languageCode} UI)', (tester) async {
        final now = DateTime.now();
        final seed = [
          ..._mixed(now),
          // A destination with no phrase naming it: the whole message.
          AppNotification(
            id: 7,
            message: 'Voices need attention.',
            level: NotificationLevel.warning,
            at: now,
            action: NotificationAction.voiceSettings,
          ),
          AppNotification(
            id: 8,
            message: _zh.webSearchKeyInvalidNotice('Brave'),
            level: NotificationLevel.warning,
            at: now,
          ),
          AppNotification(
            id: 9,
            message: _en.drawTitleModelWarning,
            level: NotificationLevel.warning,
            at: now,
            action: NotificationAction.generalSettings,
          ),
        ];
        final host = await _pump(
          tester,
          seed: seed,
          size: const Size(390, 3000),
          locale: locale,
        );
        for (final (id, phrase, route) in [
          (1, 'Settings → Web access', '/settings/search'),
          (
            2,
            'Download a free on-device model',
            '/settings/providers?section=speech',
          ),
          (4, '设置 → 语音', '/settings/voice'),
          (5, 'Settings → Providers & models', '/settings/providers'),
          (6, '设置 → 通用', '/settings/general'),
          (7, 'Voices need attention.', '/settings/voice'),
          (8, '设置 → 联网访问', '/settings/search'),
          (9, 'Settings → General', '/settings/general'),
        ]) {
          final paragraph = _paragraph(tester, id);
          final message = paragraph.text.toPlainText(
            includeSemanticsLabels: false,
          );
          expect(
            _spans(
              paragraph,
            ).where((span) => span.$2).map((span) => _asWritten(span.$1)),
            [phrase],
            reason: 'notice $id',
          );
          // A tap on a word before the phrase opens nothing.
          // Joined where the path had to move to stay whole, else as written.
          final drawn = message.contains(_joined(phrase))
              ? _joined(phrase)
              : phrase;
          final start = message.indexOf(drawn);
          if (start > 0) {
            await tester.tapAt(_charCentre(paragraph, 0));
            await tester.pumpAndSettle();
            // Past the double-tap window, so the next tap is a new one.
            await tester.pump(kDoubleTapTimeout * 2);
            expect(host.visited, isEmpty, reason: 'notice $id');
          }
          // A letter in the middle (a space may end a line, outside it).
          var middle = start + drawn.length ~/ 2;
          while (const [' ', '\u00a0', '\u2060'].contains(message[middle])) {
            middle++;
          }
          await tester.tapAt(_charCentre(paragraph, middle));
          await tester.pumpAndSettle();
          expect(host.visited.map((uri) => '$uri'), [route]);
          host.visited.clear();
          host.router.pop();
          await tester.pumpAndSettle();
        }
        // A plain diagnostic error stays plain text.
        expect(_spans(_paragraph(tester, 3)).where((span) => span.$2), isEmpty);
      });
    }

    test('every phrase is in its catalog sentence word for word', () {
      for (final l in [_en, _zh]) {
        String page(String name) => '${l.settingsTitle} → $name';
        for (final (sentence, phrase) in [
          (l.voiceNoInputModelRemedy, l.notificationsLinkDownloadModel),
          (l.voiceReadAloudEnglishOnly('x'), page(l.settingsVoice)),
          (l.webSearchKeyLimitNotice('x'), page(l.settingsWebSearch)),
          (l.webSearchKeyInvalidNotice('x'), page(l.settingsWebSearch)),
          (l.keyStoreReenterKey, page(l.settingsProviders)),
          (l.keyStoreHardwareChanged, page(l.settingsProviders)),
          (l.drawTitleModelWarning, page(l.generalTitle)),
        ]) {
          expect(sentence, contains(phrase));
        }
      }
    });

    testWidgets('the rest of the message selects as text', (tester) async {
      await _pump(
        tester,
        seed: _mixed(DateTime.now()),
        size: const Size(390, 2000),
      );
      final paragraph = _paragraph(tester, 1);
      final message = paragraph.text.toPlainText(includeSemanticsLabels: false);
      final word = message.indexOf('usage');
      final gesture = await tester.startGesture(
        _charCentre(paragraph, word + 1),
      );
      addTearDown(gesture.removePointer);
      await tester.pump(const Duration(milliseconds: 500));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(paragraph.selections, [
        TextSelection(baseOffset: word, extentOffset: word + 'usage'.length),
      ]);
    });
  });

  group('Copy, Delete, Undo and Clear all', () {
    testWidgets('Copy copies the full message', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await _pump(
        tester,
        seed: _mixed(DateTime.now()),
        size: const Size(390, 2000),
      );
      await tester.tap(
        find.descendant(of: _row(2), matching: find.byType(CopyButton)),
      );
      await tester.pump();
      expect(copied, [_en.voiceNoInputModelRemedy]);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('Delete removes a notice and Undo brings it back', (
      tester,
    ) async {
      final host = await _pump(
        tester,
        seed: _mixed(DateTime.now()),
        size: const Size(390, 2000),
      );
      await tester.tap(
        find.descendant(
          of: _row(3),
          matching: findTooltip(_en.notificationsClearTooltip),
        ),
      );
      await tester.pumpAndSettle();
      final message = _message(_messages[3]!);
      expect(message, findsNothing);
      expect(host.container.read(notificationServiceProvider), hasLength(5));
      expect(find.text(_en.removalNotificationsCleared(1)), findsOneWidget);
      expect(
        find.text(_en.notificationsRecentCount(5).toUpperCase()),
        findsOneWidget,
      );
      await tester.tap(find.text(_en.actionUndo));
      await tester.pumpAndSettle();
      expect(message, findsWidgets);
      expect(host.container.read(notificationServiceProvider), hasLength(6));
    });

    testWidgets('Clear all sits on the list header and Undo brings all back', (
      tester,
    ) async {
      final host = await _pump(
        tester,
        seed: _mixed(DateTime.now()),
        size: const Size(390, 2000),
      );
      // Before: Clear all was in the app bar and the header had no count.
      final header = find.text(_en.notificationsRecentCount(6).toUpperCase());
      expect(header, findsOneWidget);
      final clear = find.widgetWithText(TextButton, _en.notificationsClearAll);
      expect(
        find.descendant(of: find.byType(AppBar), matching: clear),
        findsNothing,
      );
      expect(
        tester.getCenter(clear).dy,
        closeTo(tester.getCenter(header).dy, 0.5),
      );
      final card = tester.getRect(find.byType(SettingsCard).first);
      expect(tester.getRect(header).left, card.left);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(host.container.read(notificationServiceProvider), isEmpty);
      expect(find.text(_en.notificationsEmpty), findsOneWidget);
      expect(find.text(_en.notificationsEmptyDetail), findsOneWidget);
      expect(clear, findsNothing);
      await tester.tap(find.text(_en.actionUndo));
      await tester.pumpAndSettle();
      expect(host.container.read(notificationServiceProvider), hasLength(6));
      expect(header, findsOneWidget);
    });
  });

  group('the underline is at one height under the whole phrase', () {
    for (final (name, size, dpr) in [
      ('390 px', const Size(390, 2000), 3.0),
      ('320 px', const Size(320, 2000), 2.0),
      ('desktop', const Size(1200, 2000), 1.0),
    ]) {
      for (final dark in [false, true]) {
        for (final locale in [const Locale('en'), const Locale('zh')]) {
          testWidgets('$name, ${dark ? 'dark' : 'light'}, '
              '${locale.languageCode} UI: the arrow\'s rows are the '
              'letters\', clear of the Chinese strokes', (tester) async {
            final now = DateTime.now();
            await _pump(
              tester,
              seed: [
                ..._mixed(now),
                AppNotification(
                  id: 10,
                  message: _zh.keyStoreReenterKey,
                  level: NotificationLevel.error,
                  at: now,
                ),
              ],
              size: size,
              dpr: dpr,
              locale: locale,
              dark: dark,
            );
            final context = tester.element(find.byType(NotificationsScreen));
            for (final (id, phrase) in [
              (1, 'Settings → Web access'),
              (4, '设置 → 语音'),
              (5, 'Settings → Providers & models'),
              (6, '设置 → 通用'),
              (10, '设置 → 服务商与模型'),
            ]) {
              final paragraph = _paragraph(tester, id);
              final text = paragraph.text.toPlainText(
                includeSemanticsLabels: false,
              );
              final drawn = text.contains(_joined(phrase))
                  ? _joined(phrase)
                  : phrase;
              final start = text.indexOf(drawn);
              final rows = await _underline(
                tester,
                paragraph,
                TextRange(start: start, end: start + drawn.length),
                ink: context.appAccentText,
                ground: context.appSurface,
                dpr: dpr,
              );
              // ignore: avoid_print
              print(
                '$name ${dark ? 'dark' : 'light'} $locale #$id '
                '${[for (final r in rows) (r.$1, r.$2, r.$3)]}',
              );
              for (final line in {for (final r in rows) r.$2}) {
                final onLine = rows.where((r) => r.$2 == line).toList();
                // A space that ends the line has no underline, as with a
                // decoration.
                while (onLine.last.$1 == ' ') {
                  expect(onLine.removeLast().$3, isEmpty, reason: '#$id');
                }
                // The arrow's and the spaces' rows (no glyph ink under the
                // baseline there), or on a line of letters alone the rows
                // they all share.
                final arrowOrSpace = onLine.where(
                  (r) => r.$1 == '→' || r.$1 == ' ',
                );
                final line0 = arrowOrSpace.isNotEmpty
                    ? arrowOrSpace.first.$3
                    : [
                        for (final y in onLine.first.$3)
                          if (onLine.every((r) => r.$3.contains(y))) y,
                      ];
                expect(line0, isNotEmpty, reason: '#$id line $line');
                // Before: Roboto's line two rows, the arrow's (Noto Sans
                // CJK SC's) one row lower.
                for (final (char, _, under, peaks) in onLine) {
                  if (char == '→' || char == ' ') {
                    expect(under, line0, reason: '#$id "$char"');
                  } else {
                    expect(under, containsAll(line0), reason: '#$id "$char"');
                  }
                  // Before (the centre's check): the line ran into the
                  // bottom strokes of 置, 型, 设…; now a clear row parts
                  // them wherever a pixel row can (2× and up).
                  if (dpr >= 2 && RegExp(r'[\u4e00-\u9fff]').hasMatch(char)) {
                    expect(
                      peaks[line0.first - 1],
                      lessThan(0.5),
                      reason: '#$id "$char" touches the line: $peaks',
                    );
                  }
                }
              }
            }
          });
        }
      }
    }
  });

  group('the follow-up to the centre\'s check (2026-11-14)', () {
    for (final (size, scale) in [
      (const Size(320, 3000), 1.0),
      (const Size(320, 3000), 1.3),
      (const Size(320, 3000), 2.0),
      (const Size(390, 3000), 1.3),
      (const Size(390, 3000), 2.0),
    ]) {
      testWidgets('${size.width.toInt()} px, OS text ×$scale: every message '
          'shows whole, its phrase on screen', (tester) async {
        final now = DateTime.now();
        final host = await _pump(
          tester,
          seed: [
            ..._mixed(now),
            AppNotification(
              id: 11,
              message: _en.voiceReadAloudEnglishOnly('Chinese'),
              level: NotificationLevel.warning,
              at: now,
              action: NotificationAction.voiceSettings,
            ),
          ],
          size: size,
          scale: scale,
          locale: const Locale('zh'),
        );
        for (final id in [1, 2, 4, 5, 6, 11]) {
          final paragraph = _paragraph(tester, id);
          // Before: a box three lines tall scrolled the rest of the message,
          // so the read-aloud warning's phrase was out of sight.
          expect(
            find.ancestor(
              of: find.byWidgetPredicate(
                (w) => w is RichText && identical(w.text, paragraph.text),
              ),
              matching: find.byType(SingleChildScrollView),
            ),
            findsNothing,
            reason: 'notice $id',
          );
          final row = tester.getRect(_row(id));
          final notice = host.container
              .read(notificationServiceProvider)
              .firstWhere((n) => n.id == id);
          final range = noticeLink(notice)!.range;
          // Joined, or as written where the path is wider than a line.
          final written = range.textInside(notice.message);
          final text = paragraph.text.toPlainText(
            includeSemanticsLabels: false,
          );
          final drawn = text.contains(_joined(written))
              ? _joined(written)
              : written;
          final start = text.indexOf(drawn);
          expect(start, greaterThanOrEqualTo(0), reason: 'notice $id');
          for (var i = start; i < start + drawn.length; i++) {
            if (text[i] == '\u2060') continue;
            final centre = _charCentre(paragraph, i);
            expect(row.contains(centre), isTrue, reason: 'notice $id at $i');
          }
        }
      });
    }

    testWidgets('Tab goes through a row as it is read: the link, then Copy, '
        'then Delete', (tester) async {
      await _pump(
        tester,
        seed: _mixed(DateTime.now()),
        size: const Size(1200, 2000),
      );
      String? within(int id) {
        final focus = FocusManager.instance.primaryFocus?.context;
        if (focus == null) return null;
        bool under(Finder f) => find
            .descendant(
              of: find.descendant(of: _row(id), matching: f),
              matching: find.byElementPredicate((e) => e == focus),
            )
            .evaluate()
            .isNotEmpty;
        if (under(find.byType(FocusableActionDetector))) return 'link';
        if (under(find.byType(CopyButton))) return 'copy';
        if (under(findTooltip(_en.notificationsClearTooltip))) {
          return 'delete';
        }
        return null;
      }

      final order = <String>[];
      for (var i = 0; i < 60 && order.length < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final stop = within(1);
        if (stop != null && !order.contains(stop)) order.add(stop);
      }
      // Before: Copy, Delete, then the link (top to bottom, left to right),
      // while a screen reader read the link first.
      expect(order, ['link', 'copy', 'delete']);
    });

    testWidgets('Tab reaches the link, Enter and Space open it, a ring shows '
        'its focus', (tester) async {
      final host = await _pump(
        tester,
        seed: _mixed(DateTime.now()),
        size: const Size(1200, 2000),
        dpr: 2,
      );
      bool linkFocused(int id) {
        final focus = FocusManager.instance.primaryFocus?.context;
        return focus != null &&
            find
                .descendant(
                  of: find.descendant(
                    of: _row(id),
                    matching: find.byType(FocusableActionDetector),
                  ),
                  matching: find.byElementPredicate((e) => e == focus),
                )
                .evaluate()
                .isNotEmpty;
      }

      Future<void> tabTo(int id) async {
        for (var i = 0; i < 60 && !linkFocused(id); i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        // Before: no Tab stop on the phrase (HEAD's buttons had one).
        expect(linkFocused(id), isTrue, reason: 'notice $id');
      }

      final context = tester.element(find.byType(NotificationsScreen));
      final primary = Theme.of(context).colorScheme.primary;
      Future<int> ringPixels(int id) async {
        final paragraph = _paragraph(tester, id);
        RenderObject boundary = paragraph;
        while (boundary is! RenderRepaintBoundary) {
          boundary = boundary.parent!;
        }
        final card = boundary;
        final (width, rgba) = (await tester.runAsync(() async {
          final image = await card.toImage(pixelRatio: 2);
          final data = await image.toByteData();
          final w = image.width;
          image.dispose();
          return (w, data!);
        }))!;
        final rect =
            paragraph.localToGlobal(Offset.zero, ancestor: card) &
            paragraph.size;
        var n = 0;
        for (
          var y = (rect.top * 2).floor();
          y < (rect.bottom * 2).ceil();
          y++
        ) {
          for (var x = 0; x < width; x++) {
            final i = (y * width + x) * 4;
            final d =
                (rgba.getUint8(i) - primary.r * 255).abs() +
                (rgba.getUint8(i + 1) - primary.g * 255).abs() +
                (rgba.getUint8(i + 2) - primary.b * 255).abs();
            if (d < 40) n++;
          }
        }
        return n;
      }

      expect(await ringPixels(1), 0);
      await tabTo(1);
      expect(await ringPixels(1), greaterThan(100));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(host.visited.map((uri) => '$uri'), ['/settings/search']);
      host.visited.clear();
      host.router.pop();
      await tester.pumpAndSettle();

      await tabTo(2);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(host.visited.map((uri) => '$uri'), [
        '/settings/providers?section=speech',
      ]);
    });

    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets('a screen reader reads each notice as one unit: title, '
          'time, message, link, Copy, Delete (${locale.languageCode} UI)', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await _pump(
          tester,
          seed: _mixed(DateTime.now()),
          size: const Size(390, 2000),
          locale: locale,
        );
        final l10n = _l10n(tester);
        List<SemanticsNode> inOrder(SemanticsNode node) => [
          node,
          for (final child in node.debugListChildrenInOrder(
            DebugSemanticsDumpOrder.traversalOrder,
          ))
            ...inOrder(child),
        ];
        for (final (id, title, time, start, link) in [
          (
            1,
            l10n.notificationsLevelWarning,
            l10n.relTimeJustNow,
            'Tavily',
            l10n.notificationsLinkSemantics(
              'Settings → Web access',
              l10n.settingsWebSearch,
            ),
          ),
          (
            4,
            l10n.notificationsLevelWarning,
            l10n.relTimeHours(2),
            '本地声音',
            l10n.notificationsLinkSemantics('设置 → 语音', l10n.settingsVoice),
          ),
          (
            3,
            l10n.notificationsLevelError,
            l10n.relTimeMinutes(18),
            'Failed',
            null,
          ),
        ]) {
          final row = tester.getSemantics(_row(id));
          // Before: the card read every row's title and time as one label,
          // their messages apart.
          expect(row.label, startsWith('$title\n$time'), reason: 'notice $id');
          for (final other in [l10n.relTimeMinutes(4), l10n.relTimeHours(6)]) {
            expect(row.label, isNot(contains(other)), reason: 'notice $id');
          }
          final nodes = inOrder(row);
          int at(bool Function(SemanticsNode) test) => nodes.indexWhere(test);
          final message = at((n) => n.label.contains(start));
          final copy = at((n) => n.tooltip == l10n.actionCopy);
          final delete = at((n) => n.tooltip == l10n.notificationsClearTooltip);
          expect(message, greaterThanOrEqualTo(0), reason: 'notice $id');
          if (link != null) {
            final linkAt = at((n) => n.label == link);
            expect(linkAt, greaterThan(message), reason: 'notice $id');
            expect(copy, greaterThan(linkAt), reason: 'notice $id');
            final data = nodes[linkAt].getSemanticsData();
            expect(data.flagsCollection.isLink, isTrue);
            expect(data.hasAction(SemanticsAction.tap), isTrue);
          } else {
            expect(copy, greaterThan(message), reason: 'notice $id');
          }
          expect(delete, greaterThan(copy), reason: 'notice $id');
        }
        semantics.dispose();
      });
    }
  });

  // Device check 466 (2026-11-28): with TalkBack on an Android 15 emulator,
  // activating a row's underlined phrase opened nothing, five times, while
  // Copy on the same row worked. The phrase that check raises, "Download a
  // free on-device model", wraps over two lines on a phone, and its stop's
  // box held both: its centre, where Android touches a node it activates by
  // a touch, was on the plain words between them. The stop is now one line
  // of the phrase, and either way a reader activates it, the page opens.
  // Since REMEDY-ONE-LINE B (owner, 2026-11-29) the phrase moves whole to
  // the next line where it would otherwise wrap, as a Settings path does,
  // so its stop holds all of it. Before: "Download a free / on-device
  // model" at 390 and 411 px, its stop "Download a free".
  group('a screen reader opens the phrase (device check 466)', () {
    for (final width in [320.0, 390.0, 411.0]) {
      for (final locale in [const Locale('en'), const Locale('zh')]) {
        testWidgets('${width.toInt()} px (${locale.languageCode} UI): by its '
            'tap action and by a touch at its box\'s centre; the phrase whole '
            'on one line, all of it in its box', (tester) async {
          final semantics = tester.ensureSemantics();
          final now = DateTime.now();
          final host = await _pump(
            tester,
            seed: [
              ..._mixed(now),
              AppNotification(
                id: 12,
                message: _zh.voiceNoInputModelRemedy,
                level: NotificationLevel.warning,
                at: now.subtract(const Duration(days: 2)),
                action: NotificationAction.speechModels,
              ),
            ],
            size: Size(width, 3000),
            locale: locale,
          );
          final l10n = _l10n(tester);
          final owner = semanticsOwner(tester);
          for (final (id, phrase, page, route) in [
            (
              1,
              'Settings → Web access',
              l10n.settingsWebSearch,
              '/settings/search',
            ),
            (
              2,
              'Download a free on-device model',
              l10n.settingsProviders,
              '/settings/providers?section=speech',
            ),
            (4, '设置 → 语音', l10n.settingsVoice, '/settings/voice'),
            (
              5,
              'Settings → Providers & models',
              l10n.settingsProviders,
              '/settings/providers',
            ),
            (6, '设置 → 通用', l10n.generalTitle, '/settings/general'),
            (
              12,
              '下载免费的本地模型',
              l10n.settingsProviders,
              '/settings/providers?section=speech',
            ),
          ]) {
            final label = l10n.notificationsLinkSemantics(phrase, page);
            final stops = semanticsStops(
              tester,
            ).where((n) => n.label == label).toList();
            expect(stops, hasLength(1), reason: 'notice $id: one stop');
            final link = stops.single;
            final data = link.getSemanticsData();
            expect(data.flagsCollection.isLink, isTrue, reason: 'notice $id');
            expect(data.hasAction(SemanticsAction.tap), isTrue);
            final paragraph = _paragraph(tester, id);
            expect(
              _wraps(paragraph, phrase),
              isFalse,
              reason: 'notice $id: the phrase on one line',
            );
            final box = _globalRect(tester, link);
            final drawn = paragraph.text.toPlainText(
              includeSemanticsLabels: false,
            );
            final shown = drawn.contains(_joined(phrase))
                ? _joined(phrase)
                : phrase;
            final start = drawn.indexOf(shown);
            for (var i = start; i < start + shown.length; i++) {
              if (drawn[i] == '\u2060') continue;
              expect(
                box.contains(_charCentre(paragraph, i)),
                isTrue,
                reason: 'notice $id: "${drawn[i]}" in its box $box',
              );
            }

            // By its action, as TalkBack's double-tap does first.
            owner.performAction(link.id, SemanticsAction.tap);
            await tester.pumpAndSettle();
            expect(host.visited.map((uri) => '$uri'), [
              route,
            ], reason: 'notice $id by its action');
            host.visited.clear();
            host.router.pop();
            await tester.pumpAndSettle();

            // By a touch at its box's centre, as Android touches a node it
            // activates by touch (the system's fallback, TalkBack's last
            // resort).
            await tester.tapAt(_globalRect(tester, link).center);
            await tester.pumpAndSettle();
            expect(host.visited.map((uri) => '$uri'), [
              route,
            ], reason: 'notice $id at its box\'s centre');
            host.visited.clear();
            host.router.pop();
            await tester.pumpAndSettle();
            await tester.pump(kDoubleTapTimeout * 2);
          }
          semantics.dispose();
        });
      }
    }

    // B: at a very large text size a phrase longer than a line still wraps,
    // as written, at its spaces, never inside a word; its stop is then its
    // widest line, and a touch at its centre still opens it.
    testWidgets('320 px at OS text ×2: a phrase longer than a line still '
        'wraps, at its spaces', (tester) async {
      final semantics = tester.ensureSemantics();
      final host = await _pump(
        tester,
        seed: _mixed(DateTime.now()),
        size: const Size(320, 3000),
        scale: 2,
      );
      const phrase = 'Download a free on-device model';
      final paragraph = _paragraph(tester, 2);
      expect(
        paragraph.text.toPlainText(includeSemanticsLabels: false),
        _en.voiceNoInputModelRemedy,
        reason: 'as written',
      );
      expect(_wraps(paragraph, phrase), isTrue);
      final link = semanticsStops(tester).singleWhere(
        (n) =>
            n.label ==
            _en.notificationsLinkSemantics(phrase, _en.settingsProviders),
      );
      await tester.tapAt(_globalRect(tester, link).center);
      await tester.pumpAndSettle();
      expect(host.visited.map((uri) => '$uri'), [
        '/settings/providers?section=speech',
      ]);
      semantics.dispose();
    });
  });

  // The owner (2026-11-14): the dividers between notices stopped 16 px from
  // the card's left edge but ran into its right edge; they are indented
  // 16 px at both ends, as the rows' content is.
  for (final width in [320.0, 390.0, 1200.0]) {
    testWidgets('at ${width.toInt()} px each divider stops 16 px from both of '
        'the card\'s edges, where the rows\' badges start', (tester) async {
      await _pump(tester, seed: _mixed(DateTime.now()), size: Size(width, 844));
      final card = tester.getRect(find.byType(SettingsCard));
      final lines = find.descendant(
        of: find.byType(Divider),
        matching: find.byType(DecoratedBox),
      );
      expect(lines, findsNWidgets(5));
      for (final element in lines.evaluate()) {
        final line = tester.getRect(
          find.byElementPredicate((e) => e == element),
        );
        expect(line.left - card.left, moreOrLessEquals(16), reason: '$line');
        expect(card.right - line.right, moreOrLessEquals(16), reason: '$line');
      }
      final badge = tester.getRect(find.byType(NoticeBadge).first);
      expect(badge.left - card.left, moreOrLessEquals(16));
    });
  }
}
