import 'dart:ui' as ui;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/notice_badge.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The tenth review's shell cards, built with the owner's recommended options
/// (owner, 2026-11-11, tenth-review page):
/// - REG-244 C (since 2026-11-13, TOAST-2 A): a pop-up's badge and ✕ are
///   centred on its whole message, not on its first line.
/// - REG-247.10 A: Back on Draw's page opened from Tools starts 16 px in, as
///   on Call's page (no second 8 px inset).
/// - REG-247.15 A: the side rail's grey runs under the system bars and a
///   side cutout; its buttons keep to the safe area.
/// - APP-20 A: beside the side rail a pop-up is centred on the page, clear
///   of the rail, also with its toolbar folded for the keyboard.
/// - APP-21.2 A: closing bold or a citation after a Chinese intro's colon
///   still makes it an intro line.
/// - APP-21.3 A: in the tight layout (keyboard up, phone on its side) a
///   pop-up keeps one whole line of its message and rises for it.
///
/// The whole app, with the fonts a phone draws with, Roboto and Noto Sans CJK
/// SC (support/real_fonts.dart), the status and gesture bars as view padding
/// and the keyboard as a view inset.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  const bar = 24.0;

  late ProviderContainer container;

  /// The app on Chat in a [size] window between a 24 dp status bar and a
  /// 24 dp gesture bar ([cutout] dp of it at the left), at OS text [scale],
  /// in [locale], with [hidden] tools off the nav bar.
  Future<void> pumpApp(
    WidgetTester tester, {
    required Size size,
    double scale = 1,
    Locale locale = const Locale('en'),
    double cutout = 0,
    List<String> hidden = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    final padding = FakeViewPadding(left: cutout, top: bar, bottom: bar);
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await container.read(navConfigProvider.notifier).load();
    for (final id in hidden) {
      await container.read(navConfigProvider.notifier).hide(id);
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
  }

  NotificationService notices() =>
      container.read(notificationServiceProvider.notifier);

  /// The toast's box (its card's Material).
  Finder toastBox(String message) => find
      .ancestor(of: find.text(message), matching: find.byType(Material))
      .first;

  group('TOAST-2 A: the badge and the ✕ are centred on the whole message', () {
    /// The badge's and the message's centres agree, and the ✕'s too where it
    /// sits beside the message; an Undo that wraps takes Undo and the ✕ to a
    /// row under it.
    void expectCentred(WidgetTester tester, String message) {
      final l10n = lookupAppLocalizations(
        tester.platformDispatcher.locales.first,
      );
      final text = tester.getRect(find.text(message));
      final badge = tester.getCenter(find.byType(NoticeBadge));
      expect(badge.dy, closeTo(text.center.dy, 0.5));
      final dismiss = findTooltip(l10n.actionDismiss);
      final close = tester.getRect(
        find.descendant(of: dismiss, matching: find.byType(Icon)),
      );
      final undo = find.text(l10n.actionUndo);
      if (undo.evaluate().isNotEmpty &&
          tester.getRect(undo).top >= text.bottom) {
        expect(close.top, greaterThanOrEqualTo(text.bottom));
        expect(
          tester.getCenter(undo).dy,
          closeTo(close.center.dy, 0.5),
          reason: 'Undo and the ✕ share the bottom row',
        );
      } else {
        expect(close.center.dy, closeTo(text.center.dy, 0.5));
      }
      // Dismiss keeps its 48 px target.
      final target = find.ancestor(
        of: dismiss,
        matching: find.byType(IconButton),
      );
      expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
    }

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final lang = locale.languageCode;
      testWidgets('390×844 ($lang): "Copied"', (tester) async {
        await pumpApp(tester, size: const Size(390, 844), locale: locale);
        final l10n = lookupAppLocalizations(locale);
        notices().flash(l10n.actionCopied);
        await tester.pumpAndSettle();
        expectCentred(tester, l10n.actionCopied);
        // A one-line pop-up has its text in the middle.
        final box = tester.getRect(toastBox(l10n.actionCopied));
        expect(
          tester.getCenter(find.text(l10n.actionCopied)).dy,
          closeTo(box.center.dy, 0.5),
        );
      });

      testWidgets('390×844 ($lang): the several-line missing voice-input '
          'model warning', (tester) async {
        await pumpApp(tester, size: const Size(390, 844), locale: locale);
        final l10n = lookupAppLocalizations(locale);
        notices().missingSpeechInput(l10n.voiceNoInputModelRemedy);
        await tester.pumpAndSettle();
        expectCentred(tester, l10n.voiceNoInputModelRemedy);
      });

      testWidgets('390×844, OS text ×2 ($lang): an Undo pop-up', (
        tester,
      ) async {
        await pumpApp(
          tester,
          size: const Size(390, 844),
          scale: 2,
          locale: locale,
        );
        final l10n = lookupAppLocalizations(locale);
        notices().flashUndo(l10n.historyItemDeleted, onUndo: () {});
        await tester.pumpAndSettle();
        expectCentred(tester, l10n.historyItemDeleted);
      });
    }
  });

  // Back's 48 px target starts at the bar's 8 px inset, so its 32 px shape
  // starts 16 px in: on Call's page (its own button group) as before, and on
  // Draw's, where the bar's layout already insets it.
  for (final id in const ['call', 'draw']) {
    testWidgets('REG-247.10: Back on $id\'s page opened from Tools starts '
        '16 px in', (tester) async {
      await pumpApp(tester, size: const Size(390, 844), hidden: [id]);
      final router = container.read(routerProvider);
      final l10n = lookupAppLocalizations(const Locale('en'));
      router.go('/tools');
      await tester.pumpAndSettle();
      final tile = find.byWidgetPredicate(
        (w) => w is ToolTile && w.dest.id == id,
      );
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/tools/$id');
      // The tooltip holds Back's drawn 32 px shape.
      expect(
        tester.getRect(findTooltip(l10n.toolsBackToHub)).left,
        kTopBarOuterInset + (kTopBarTapTargetSize - kTopBarButtonSize) / 2,
      );
    });
  }

  group('REG-247.15: the rail\'s grey runs the window\'s height', () {
    /// The rail's grey box and the divider beside it.
    (Rect, Rect) railAndDivider(WidgetTester tester) {
      final button = find.byType(NavRailButton).first;
      final surface = tester.element(button).appSurface;
      final grey = find.ancestor(
        of: button,
        matching: find.byWidgetPredicate(
          (w) => w is ColoredBox && w.color == surface,
        ),
      );
      return (
        tester.getRect(grey.last),
        tester.getRect(find.byType(VerticalDivider)),
      );
    }

    testWidgets('1024×768: from the top to the bottom of the window, with '
        'the divider; the buttons keep to the safe area', (tester) async {
      await pumpApp(tester, size: const Size(1024, 768));
      final (grey, divider) = railAndDivider(tester);
      expect(divider.top, 0);
      expect(divider.bottom, 768);
      expect(grey.top, divider.top);
      expect(grey.bottom, divider.bottom);
      final buttons = find.byType(NavRailButton);
      expect(tester.getRect(buttons.first).top, greaterThanOrEqualTo(bar));
      expect(tester.getRect(buttons.last).bottom, lessThanOrEqualTo(768 - bar));
    });

    testWidgets('844×390 with a 32 dp cutout at the left: from the screen\'s '
        'edge; the buttons stay clear of the cutout', (tester) async {
      await pumpApp(tester, size: const Size(844, 390), cutout: 32);
      final (grey, divider) = railAndDivider(tester);
      expect(grey.left, 0);
      expect(grey.right, divider.left);
      expect(grey.top, 0);
      expect(grey.bottom, 390);
      for (final button in tester.widgetList(find.byType(NavRailButton))) {
        final rect = tester.getRect(find.byWidget(button));
        expect(rect.left, greaterThanOrEqualTo(32));
      }
    });
  });

  group('APP-20: beside the rail a pop-up is centred on the page', () {
    for (final size in const [Size(640, 360), Size(1280, 800)]) {
      final name = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets('$name: under the page\'s bar, clear of the rail', (
        tester,
      ) async {
        await pumpApp(tester, size: size);
        final l10n = lookupAppLocalizations(const Locale('en'));
        final appBar = find.descendant(
          of: find.byType(ChatScreen),
          matching: find.byType(AppBar),
        );
        final barRect = tester.getRect(appBar);
        notices().missingSpeechInput(l10n.voiceNoInputModelRemedy);
        await tester.pumpAndSettle();
        final toast = tester.getRect(toastBox(l10n.voiceNoInputModelRemedy));
        expect(toast.center.dx, closeTo(barRect.center.dx, 0.5));
        final divider = tester.getRect(find.byType(VerticalDivider));
        expect(toast.left, greaterThan(divider.right));
        expect(toast.top, greaterThan(barRect.top));
      });
    }

    // The eleventh review's Left: with the keyboard up on a phone on its side
    // the page's toolbar folds, its bar ending at the status bar's foot, and
    // the pop-up went back to the window's centre, over the rail.
    for (final (page, locale) in const [
      ('/chat', Locale('en')),
      ('/chat', Locale('zh')),
      ('/draw', Locale('en')),
    ]) {
      testWidgets('640×360, a 235 dp keyboard folds $page\'s toolbar '
          '(${locale.languageCode}): still centred on the page, clear of the '
          'rail', (tester) async {
        await pumpApp(tester, size: const Size(640, 360), locale: locale);
        container.read(routerProvider).go(page);
        await tester.pumpAndSettle();
        final screen = find.byType(page == '/chat' ? ChatScreen : DrawScreen);
        await tester.tap(
          find.descendant(of: screen, matching: find.byType(TextField)).first,
        );
        await tester.pump();
        tester.view.padding = const FakeViewPadding(top: bar);
        tester.view.viewInsets = const FakeViewPadding(bottom: 235);
        await tester.pumpAndSettle();
        final appBar = find.descendant(
          of: screen,
          matching: find.byType(AppBar),
        );
        // Folded: the bar is the status bar's height.
        expect(tester.getRect(appBar).bottom, moreOrLessEquals(bar));
        final l10n = lookupAppLocalizations(locale);
        notices().missingSpeechInput(l10n.voiceNoInputModelRemedy);
        await tester.pumpAndSettle();
        final toast = tester.getRect(toastBox(l10n.voiceNoInputModelRemedy));
        // Before: centre 320 against the page's 358.5, from x 40 over the
        // rail's buttons.
        expect(toast.center.dx, closeTo(tester.getRect(screen).center.dx, 0.5));
        final divider = tester.getRect(find.byType(VerticalDivider));
        expect(toast.left, greaterThan(divider.right));
      });
    }

    testWidgets('390×844 with the bottom bar: centred on the window as '
        'before', (tester) async {
      await pumpApp(tester, size: const Size(390, 844));
      final l10n = lookupAppLocalizations(const Locale('en'));
      notices().missingSpeechInput(l10n.voiceNoInputModelRemedy);
      await tester.pumpAndSettle();
      final toast = tester.getRect(toastBox(l10n.voiceNoInputModelRemedy));
      expect(toast.center.dx, closeTo(195, 0.5));
    });
  });

  group('APP-21.2: a colon before closing bold or a citation', () {
    const greetings =
        '\n\n- おはよう：早安\n- こんにちは：午安\n- こんばんは：晚安\n'
        '- ありがとう：謝謝\n\n記得多練習。';
    const steps = '\n\n- 毎日単語を覚える\n- 過去問を解く';

    /// The text [AppMarkdown] shapes as Japanese in [reply].
    Future<String> shaped(
      WidgetTester tester,
      String reply,
      Locale locale,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: SingleChildScrollView(
              child: AppMarkdown(data: reply, fontSize: 16),
            ),
          ),
          locale: locale,
        ),
      );
      final out = StringBuffer();
      void visit(InlineSpan span, bool inherited) {
        if (span is! TextSpan) return;
        final tagged =
            inherited || span.style?.locale == const Locale('ja', 'JP');
        if (tagged) out.write(span.text ?? '');
        for (final child in span.children ?? const <InlineSpan>[]) {
          visit(child, tagged);
        }
      }

      for (final widget in tester.allWidgets.whereType<RichText>()) {
        visit(widget.text, false);
      }
      return out.toString().replaceAll('\u200B', '');
    }

    int han(String text) =>
        RegExp(r'[\u3400-\u4DBF\u4E00-\u9FFF]').allMatches(text).length;

    testWidgets('a Chinese intro keeps its reply Chinese; a Japanese label '
        'stays a label', (tester) async {
      const intros = [
        '以下是常用的**日語問候：**',
        '以下是常用的__日語問候：__',
        '以下是常用的*日語問候：*',
        '以下是常用的日語問候：[1]',
        '以下是常用的日語問候：[3, 5]',
        '以下是常用的**日語問候：**[2]',
      ];
      const labels = ['日本語能力**試験対策：**', '日本語能力試験対策：[1]'];
      final counts = <String, int>{
        for (final intro in intros)
          intro: han(
            await shaped(tester, '$intro$greetings', const Locale('zh')),
          ),
        for (final label in labels)
          label: han(await shaped(tester, '$label$steps', const Locale('en'))),
      };
      expect(counts, {
        for (final intro in intros) intro: 0,
        for (final label in labels) label: han('$label$steps'),
      });
    });
  });

  testWidgets('APP-21.3: 568×320, OS text ×2, a 160 dp keyboard: the warning '
      'rises and shows its first line whole above ✕', (tester) async {
    await pumpApp(tester, size: const Size(568, 320), scale: 2);
    const keyboard = 160.0;
    tester.view.padding = const FakeViewPadding(top: bar);
    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(const Locale('en'));
    notices().missingSpeechInput(l10n.voiceNoInputModelRemedy);
    await tester.pumpAndSettle();
    final message = find.text(l10n.voiceNoInputModelRemedy);
    final paragraph = tester.renderObject<RenderParagraph>(message);
    final line = paragraph
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 1),
          boxHeightStyle: ui.BoxHeightStyle.max,
        )
        .first
        .toRect()
        .height;
    final shown = tester.getRect(
      find.ancestor(of: message, matching: find.byType(Scrollable)),
    );
    expect(shown.height, greaterThanOrEqualTo(line - 0.5));
    const foot = 320 - keyboard;
    expect(
      tester.getRect(findTooltip(l10n.actionDismiss)).bottom,
      lessThanOrEqualTo(foot + 0.01),
    );
    expect(shown.top, greaterThanOrEqualTo(bar));
  });
}
