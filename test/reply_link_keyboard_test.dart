import 'package:buddy/domain/search/search.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'support/l10n_host.dart';

/// The owner's XC-70.14 A (2026-11-25): each link and citation badge in a
/// reply is a Tab stop, in reading order, drawing the 2 px ring the app's
/// other links use (LinkedText's: the accent colour, 4 px corners) only
/// while the keyboard is used; Enter or Space opens it as a tap does, with
/// the same question for an unusual address. The reply's own selection is
/// no longer an invisible stop before them.
class _Launcher extends UrlLauncherPlatform {
  final opened = <String>[];
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}

void main() {
  late _Launcher launcher;

  setUp(() {
    final previous = UrlLauncherPlatform.instance;
    launcher = _Launcher();
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() => UrlLauncherPlatform.instance = previous);
  });

  Future<void> show(
    WidgetTester tester,
    String data, {
    bool selectable = true,
    FocusHighlightStrategy highlight = FocusHighlightStrategy.alwaysTraditional,
  }) async {
    FocusManager.instance.highlightStrategy = highlight;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    await tester.pumpWidget(
      l10nHost(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextButton(onPressed: () {}, child: const Text('before')),
            AppMarkdown(
              data: data,
              fontSize: 15,
              selectable: selectable,
              citations: const {
                1: Citation(title: 'Example', url: 'https://example.com/'),
              },
            ),
            TextButton(onPressed: () {}, child: const Text('after')),
          ],
        ),
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    // Focus starts on the button before the reply.
    Focus.of(tester.element(find.text('before'))).requestFocus();
    await tester.pump();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  /// The focused node's rect: where the keyboard is.
  Rect focused() => FocusManager.instance.primaryFocus!.rect;

  Rect textRect(WidgetTester tester, String text) =>
      tester.getRect(find.textContaining(text, findRichText: true).first);

  const reply = 'See [the EU page](https://europa.eu/) and a source [1].';

  for (final selectable in [true, false]) {
    testWidgets('${selectable ? 'a reply' : 'unselectable Markdown'}: Tab '
        'goes to the link, then the badge, then on; Enter opens each', (
      tester,
    ) async {
      await show(tester, reply, selectable: selectable);
      final paragraph = textRect(tester, 'See the EU page');

      await press(tester, LogicalKeyboardKey.tab);
      // On the link: inside the reply's text, left of its middle.
      expect(paragraph.overlaps(focused()), isTrue);
      expect(focused().left, greaterThan(paragraph.left + 10));
      await press(tester, LogicalKeyboardKey.enter);
      expect(launcher.opened, ['https://europa.eu/']);

      await press(tester, LogicalKeyboardKey.tab);
      final badge = tester.getRect(find.text('1'));
      expect(focused().overlaps(badge), isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      expect(launcher.opened, ['https://europa.eu/', 'https://example.com/']);

      await press(tester, LogicalKeyboardKey.tab);
      expect(focused().overlaps(tester.getRect(find.text('after'))), isTrue);
    });
  }

  testWidgets('Space opens a link too', (tester) async {
    await show(tester, reply);
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.space);
    expect(launcher.opened, ['https://europa.eu/']);
  });

  testWidgets('Enter on an unusual address asks first, as a tap does', (
    tester,
  ) async {
    await show(tester, 'An [old page](http://example.org/) here.');
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.text('Open this link?'), findsOneWidget);
    expect(launcher.opened, isEmpty);
  });

  testWidgets('two links on two lines: Tab takes them in reading order, and '
      'a link in a list item and a table cell is a stop too', (tester) async {
    await show(
      tester,
      'First [one](https://one.test/).\n\n'
      '- an item with [two](https://two.test/)\n\n'
      '| Site |\n|---|\n| [three](https://three.test/) |',
    );
    for (final url in [
      'https://one.test/',
      'https://two.test/',
      'https://three.test/',
    ]) {
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.enter);
      expect(launcher.opened.last, url);
    }
    await press(tester, LogicalKeyboardKey.tab);
    expect(focused().overlaps(tester.getRect(find.text('after'))), isTrue);
  });

  group('the ring', () {
    final primary = AppTheme.light().colorScheme.primary;

    /// Paints a ring: a 2 px stroke in the accent colour, with 4 px
    /// corners, around a box whose middle is at [x].
    Object ringAt(bool Function(double x) x) =>
        paints..something((method, args) {
          if (method != #drawRRect) return false;
          final rrect = args[0] as RRect;
          final paint = args[1] as Paint;
          return paint.color.toARGB32() == primary.toARGB32() &&
              paint.style == PaintingStyle.stroke &&
              paint.strokeWidth == 2 &&
              rrect.tlRadiusX == 4 &&
              x(rrect.center.dx);
        });
    final anyRing = ringAt((_) => true);

    testWidgets('is drawn around the focused link, then the badge, while the '
        'keyboard is used', (tester) async {
      await show(tester, reply);
      final markdown = find.byType(AppMarkdown);
      final link = textRect(tester, 'See the EU page');
      final badge = tester.getRect(find.text('1'));
      final linkX = link.left + (badge.left - link.left) / 2;
      expect(markdown, isNot(anyRing));
      await press(tester, LogicalKeyboardKey.tab);
      expect(markdown, ringAt((x) => x > link.left + 20 && x < linkX));
      expect(markdown, isNot(ringAt((x) => (x - badge.center.dx).abs() < 2)));
      await press(tester, LogicalKeyboardKey.tab);
      expect(markdown, ringAt((x) => (x - badge.center.dx).abs() < 2));
      expect(markdown, isNot(ringAt((x) => x < linkX)));
      await press(tester, LogicalKeyboardKey.tab);
      expect(markdown, isNot(anyRing));
    });

    testWidgets('is not drawn after a touch', (tester) async {
      await show(tester, reply, highlight: FocusHighlightStrategy.alwaysTouch);
      await press(tester, LogicalKeyboardKey.tab);
      // The link has the focus, but no ring is drawn.
      expect(textRect(tester, 'See the EU page').overlaps(focused()), isTrue);
      expect(find.byType(AppMarkdown), isNot(anyRing));
    });
  });
}
