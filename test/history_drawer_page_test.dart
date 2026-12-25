import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show CallHarness;
import 'support/l10n_host.dart';

/// A week and more ago, so a row's detail line is a date.
final _old = DateTime(2025, 11, 3, 9).millisecondsSinceEpoch;
String _title = 'Museum visit';

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => 'none';
}

class _Sessions extends SessionsController {
  @override
  Future<List<SessionRow>> build() async => [
    SessionRow(id: 's1', title: _title, createdAt: _old, updatedAt: _old),
  ];
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState();
}

class _DrawHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => [
    DrawSessionEntry(
      sessionId: 'd1',
      title: _title,
      imageCount: 3,
      updatedAt: _old,
      thumbnailId: '',
    ),
  ];
}

/// The History drawers of Chat, Draw and Call share one page
/// (`HistoryDrawerPage`): the header and the search field stay above the list
/// while they leave it a row, and scroll with it as one page in less
/// (CHAT-32.3); a row's detail line breaks only between words, as its title
/// does (XC-45.2, CALL-32.7).
void main() {
  late AppDatabase db;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    _title = 'Museum visit';
  });
  tearDown(() => db.close());

  /// A [size] window under a 24 px status bar, at OS text [scale].
  void window(WidgetTester tester, Size size, double scale) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Future<void> chat(WidgetTester tester, Locale locale, double textSize) async {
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
        const Scaffold(body: HistoryDrawer()),
        locale: locale,
        theme: AppTheme.light(themeSize: textSize),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> draw(WidgetTester tester, Locale locale, double textSize) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(_Draw.new),
      ],
    );
    final history = ProviderContainer(
      parent: container,
      overrides: [drawHistoryProvider.overrideWith(_DrawHistory.new)],
    );
    addTearDown(() {
      history.dispose();
      container.dispose();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        history,
        const Scaffold(body: DrawHistoryDrawer()),
        locale: locale,
        theme: AppTheme.light(themeSize: textSize),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Call's screen with one saved call, reopened, and its History drawer
  /// open. Call's circle keeps animating, so this pumps for a while rather
  /// than settling. The call is a week and more old, as the other drawers'
  /// rows are, so its line under the title is a date.
  Future<void> call(WidgetTester tester, Locale locale, double textSize) async {
    final h = CallHarness();
    await tester.runAsync(() async {
      await h.save('c1');
      await h.container.read(callRepoProvider).setTitle('c1', _title);
      await h.db.customStatement(
        'UPDATE call_sessions SET updated_at = ? WHERE id = ?',
        [_old, 'c1'],
      );
      await h.ctl.loadSession('c1');
    });
    await tester.pumpWidget(
      l10nProviderHost(
        h.container,
        const CallScreen(),
        locale: locale,
        theme: AppTheme.light(themeSize: textSize),
        scaffold: true,
      ),
    );
    await tester.pump();
    tester
        .state<ScaffoldState>(
          find
              .descendant(
                of: find.byType(CallScreen),
                matching: find.byType(Scaffold),
              )
              .first,
        )
        .openDrawer();
    final row = find.descendant(
      of: find.byType(Drawer),
      matching: find.text(_title),
    );
    for (var i = 0; i < 100 && row.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(h.dispose);
    });
  }

  final drawers = [('Draw', draw), ('Call', call)];

  // As short as the drawer a phone on its side leaves under the app's
  // bottom bar (568x320 leaves it 220 px below the status bar), with room
  // for Call's own body behind it.
  for (final (name, open) in drawers) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('$name History in a short window at OS text x2 and Text '
          'size 20 scrolls its header and search field with the list, so a '
          'row shows whole (${locale.languageCode})', (tester) async {
        window(tester, const Size(568, 280), 2.0);
        await open(tester, locale, UiTextSizeNotifier.maxSize);
        expect(tester.takeException(), isNull);
        final title = find.descendant(
          of: find.byType(Drawer),
          matching: find.text('Museum visit'),
        );
        await tester.dragUntilVisible(
          title,
          find.byType(Drawer),
          const Offset(0, -40),
        );
        await tester.pump(const Duration(milliseconds: 400));
        // The whole row, within the scroll that holds it.
        final row = tester.getRect(
          find.ancestor(of: title, matching: find.byType(InkWell)).first,
        );
        final scroll = tester.getRect(
          find.ancestor(of: title, matching: find.byType(Scrollable)).first,
        );
        expect(row.top, greaterThanOrEqualTo(scroll.top - 0.01));
        expect(row.bottom, lessThanOrEqualTo(scroll.bottom + 0.01));
        expect(tester.takeException(), isNull);
      });
    }
  }

  /// The tops of the lines [p] draws [start]..[end] of its text on.
  Set<double> lines(RenderParagraph p, int start, int end) => p
      .getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: end))
      .map((box) => box.top)
      .toSet();
  for (final (name, open) in [('Chat', chat), ...drawers]) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final chinese in [true, false]) {
        testWidgets('$name History at 320 px OS x2 Text size 20 '
            '${chinese ? "shows every Chinese character at full size" : "still cuts English at two lines"} '
            '(${locale.languageCode})', (tester) async {
          _title = chinese
              ? '周末去博物馆参观'
              : 'A museum visit with friends next weekend';
          window(tester, const Size(320, 1400), 2.0);
          await open(tester, locale, UiTextSizeNotifier.maxSize);
          final title = find.descendant(
            of: find.byType(Drawer),
            matching: find.text(_title),
          );
          final p = tester.renderObject<RenderParagraph>(title);
          if (chinese) {
            expect(p.didExceedMaxLines, isFalse);
            for (var i = 0; i < _title.length; i++) {
              expect(
                p.getBoxesForSelection(
                  TextSelection(baseOffset: i, extentOffset: i + 1),
                ),
                isNotEmpty,
                reason: 'Missing ${_title[i]}',
              );
            }
            expect(p.text.style!.fontSize, 20);
            expect(p.textScaler.scale(20), 40);
            expect(
              p.getTransformTo(null).getMaxScaleOnAxis(),
              closeTo(1, 0.01),
            );
          } else {
            expect(p.didExceedMaxLines, isTrue);
            expect(lines(p, 0, _title.length), hasLength(2));
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final (name, open, detail) in [
    ('Chat', chat, '2025-11-03'),
    ('Draw', draw, '2025-11-03'),
  ]) {
    for (final textSize in const [
      UiTextSizeNotifier.defaultSize,
      UiTextSizeNotifier.maxSize,
    ]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('$name History keeps the words of a row\'s detail line '
            'whole on a 320 px phone at OS text x2 and Text size $textSize '
            '(${locale.languageCode})', (tester) async {
          window(tester, const Size(320, 2400), 2.0);
          await open(tester, locale, textSize);
          final p = tester
              .renderObjectList<RenderParagraph>(find.byType(RichText))
              .singleWhere(
                (p) => p.text
                    .toPlainText()
                    .replaceAll('\u200B', '')
                    .contains(detail),
              );
          final text = p.text.toPlainText();
          // A date that 0.6 of its size doesn't fit on one line is a line of
          // its own at that size, wrapping (UNC-187): this file's test font,
          // whose letters are an em wide, needs more room for "2025-" than
          // the row has, so where it wraps is font-dependent and
          // history_detail_floor_r26_test.dart checks it in Roboto.
          if (p.textScaler == TextScaler.noScaling) {
            expect(text.replaceAll('\u200B', ''), detail);
          } else {
            var start = 0;
            for (final word in text.split(' ')) {
              if (!RegExp(r'[\u4e00-\u9fff]').hasMatch(word)) {
                expect(
                  lines(p, start, start + word.length),
                  hasLength(1),
                  reason: '"$word" of "$text" is split',
                );
              }
              start += word.length + 1;
            }
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
