import 'dart:convert';

import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/side_app.dart';

// The thirteenth review's centre decisions (owner, 2026-11-14): the saved
// notices' count on Settings › Notifications' row and the app's 8 px red dot
// on the Settings button of the bar and the rail (SET-37 B), and the row's
// shorter subtitle (UNC-267 B).

const _phone = Size(390, 844);
const _computer = Size(1200, 800);

/// Android's 24 dp status and gesture bars (the window is at 1×).
const _bars = FakeViewPadding(top: 24, bottom: 24);

/// Three saved notices in the store, as a restart finds them.
Future<void> _seedThree(ProviderContainer c) async {
  final at = DateTime(2026, 11, 14, 9).millisecondsSinceEpoch;
  await c
      .read(settingsRepoProvider)
      .setString(
        'notifications.unread',
        jsonEncode([
          for (final (i, level) in [
            NotificationLevel.warning,
            NotificationLevel.warning,
            NotificationLevel.error,
          ].indexed)
            AppNotification(
              id: i,
              message: 'Saved notice $i.',
              level: level,
              at: DateTime.fromMillisecondsSinceEpoch(at + i),
            ).toJson(),
        ]),
      );
}

Finder _settingsButton() => find.byWidgetPredicate(
  (w) => w is NavRailButton && w.item.id == 'settings',
);

/// The Settings button's dot, or nothing while it shows none.
Finder _dot() => find.descendant(
  of: find.descendant(of: _settingsButton(), matching: find.byType(Badge)),
  matching: find.byWidgetPredicate(
    (w) => w is Container && w.constraints == BoxConstraints.tight(Size(8, 8)),
  ),
);

String _spoken(WidgetTester tester) => tester
    .getSemantics(
      find
          .descendant(of: _settingsButton(), matching: find.byType(Semantics))
          .first,
    )
    .label;

/// The dot sits on the icon's top end corner, 8 × 8, in the app's red.
void _expectDot(WidgetTester tester) {
  expect(_dot(), findsOneWidget);
  final icon = tester.getRect(
    find.descendant(of: _settingsButton(), matching: find.byType(Icon)),
  );
  final dot = tester.getRect(_dot());
  expect(dot.size, const Size(8, 8));
  expect(dot.topRight, icon.topRight);
  final colour =
      (tester.widget<Container>(_dot()).decoration! as ShapeDecoration).color;
  final context = tester.element(_settingsButton());
  expect(colour, Theme.of(context).colorScheme.error);
}

Finder _notificationsRow() => find.ancestor(
  of: find.byIcon(AppIcons.settingsNotifications),
  matching: find.byType(ListTile),
);

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  for (final (locale, spoken, count) in [
    (const Locale('en'), 'Settings, 3 alerts', '3 alerts'),
    (const Locale('zh'), '设置，3 条提醒', '3 条提醒'),
  ]) {
    final lang = locale.languageCode;

    testWidgets('SET-37 B: the bar\'s Settings dot on every tab ($lang)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final c = await pumpApp(
        tester,
        size: _phone,
        padding: _bars,
        locale: locale,
        seed: _seedThree,
      );
      await settle(tester);
      // On Chat: the dot, and the tab is heard with the count.
      _expectDot(tester);
      expect(c.read(notificationServiceProvider), hasLength(3));
      expect(_spoken(tester), spoken);

      // On Settings: the dot stays, and the row shows the count before its
      // chevron, in accent text, heard with the row.
      await go(tester, c, '/settings');
      _expectDot(tester);
      final row = _notificationsRow();
      final countText = find.descendant(of: row, matching: find.text(count));
      expect(countText, findsOneWidget);
      final chevron = find.descendant(
        of: row,
        matching: find.byIcon(AppIcons.chevron),
      );
      expect(tester.getRect(chevron).left - tester.getRect(countText).right, 4);
      expect(tester.getSemantics(row).label, contains(count));

      // A deleted notice leaves the count during its Undo window.
      final first = c.read(notificationServiceProvider).first;
      c.read(notificationServiceProvider.notifier).dismiss(first.id);
      await tester.pump();
      final two = lang == 'en' ? '2 alerts' : '2 条提醒';
      expect(
        find.descendant(of: row, matching: find.text(two)),
        findsOneWidget,
      );
      expect(_spoken(tester), lang == 'en' ? 'Settings, 2 alerts' : '设置，2 条提醒');

      // Clear all: the count and the dot go at once, Undo still open.
      c.read(notificationServiceProvider.notifier).clearAll();
      await tester.pump();
      expect(find.descendant(of: row, matching: find.text(two)), findsNothing);
      expect(
        find.descendant(of: row, matching: find.byType(Text)),
        findsNWidgets(2),
      );
      expect(_dot(), findsNothing);
      expect(_spoken(tester), lang == 'en' ? 'Settings' : '设置');
      await settle(tester);
      await tester.pump(const Duration(seconds: 9));
      await settle(tester);
      semantics.dispose();
    });

    testWidgets('SET-37 B: the rail\'s Settings dot ($lang)', (tester) async {
      final semantics = tester.ensureSemantics();
      final c = await pumpApp(
        tester,
        size: _computer,
        padding: FakeViewPadding.zero,
        locale: locale,
        seed: _seedThree,
      );
      await settle(tester);
      _expectDot(tester);
      expect(_spoken(tester), spoken);
      await go(tester, c, '/settings');
      _expectDot(tester);
      expect(
        find.descendant(of: _notificationsRow(), matching: find.text(count)),
        findsOneWidget,
      );
      semantics.dispose();
    });
  }

  testWidgets('SET-37 B: nothing saved, no dot and no count', (tester) async {
    final semantics = tester.ensureSemantics();
    final c = await pumpApp(tester, size: _phone, padding: _bars);
    await settle(tester);
    expect(_dot(), findsNothing);
    expect(_spoken(tester), 'Settings');
    await go(tester, c, '/settings');
    expect(
      find.descendant(of: _notificationsRow(), matching: find.byType(Text)),
      findsNWidgets(2),
    );
    semantics.dispose();
  });

  testWidgets('SET-37 B: the Navigation editor\'s preview shows no dot', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final c = await pumpApp(
      tester,
      size: _phone,
      padding: _bars,
      seed: _seedThree,
    );
    await go(tester, c, '/settings/navigation');
    // The editor covers the shell; its bar's Settings button, a
    // non-navigating preview of the layout, draws no dot (Choice).
    final preview = find.byWidgetPredicate(
      (w) =>
          w is NavRailButton && w.item.id == 'settings' && w.item.onTap == null,
    );
    expect(preview, findsOneWidget);
    expect(
      find.descendant(
        of: preview,
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.constraints == BoxConstraints.tight(const Size(8, 8)),
        ),
      ),
      findsNothing,
    );
    expect(
      tester
          .getSemantics(
            find
                .descendant(of: preview, matching: find.byType(Semantics))
                .first,
          )
          .label,
      'Settings',
    );
    semantics.dispose();
  });

  // UNC-267 B: the row's subtitle takes one line at 320 px, where the old
  // one wrapped, and one line beside the count at 390 px, in Roboto and Noto
  // Sans CJK SC as on a phone.
  for (final (width, locale, saved) in [
    (320.0, const Locale('en'), 0),
    (390.0, const Locale('en'), 3),
    (390.0, const Locale('zh'), 3),
  ]) {
    testWidgets('UNC-267 B: the Notifications subtitle on one line at '
        '$width px, ${saved == 0 ? 'no' : saved} notices '
        '(${locale.languageCode})', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = ProviderContainer(
        overrides: [
          notificationServiceProvider.overrideWith(() => _Saved(saved)),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const SettingsScreen(),
          locale: locale,
          theme: _realFontTheme(),
        ),
      );
      await tester.pumpAndSettle();
      final row = _notificationsRow();
      final l10n = AppLocalizations.of(tester.element(row));
      if (saved > 0) {
        expect(
          find.descendant(
            of: row,
            matching: find.text(
              locale.languageCode == 'en' ? '3 alerts' : '3 条提醒',
            ),
          ),
          findsOneWidget,
        );
      }
      final text = l10n.settingsNotificationsSubtitle;
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.descendant(of: row, matching: find.text(text)),
          matching: find.byType(RichText),
        ),
      );
      final lines = paragraph
          .getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: text.length),
          )
          .map((box) => box.top)
          .toSet();
      expect(lines, hasLength(1), reason: 'the subtitle wraps');
    });
  }
}

/// [count] saved notices, as the store would restore them.
class _Saved extends NotificationService {
  _Saved(this.count);
  final int count;

  @override
  List<AppNotification> build() => [
    for (var i = 0; i < count; i++)
      AppNotification(
        id: i,
        message: 'Saved notice $i.',
        level: NotificationLevel.warning,
        at: DateTime(2026, 11, 14, 9),
      ),
  ];
}

/// The app's light theme with Roboto and Noto Sans CJK SC named on its text
/// roles and the list rows' styles, as a phone draws them: the test font draws
/// every glyph a full em wide.
ThemeData _realFontTheme() {
  final t = AppTheme.light();
  TextStyle? r(TextStyle? s) => s?.copyWith(
    fontFamily: 'Roboto',
    fontFamilyFallback: const ['Noto Sans CJK SC'],
  );
  return t.copyWith(
    textTheme: t.textTheme.apply(
      fontFamily: 'Roboto',
      fontFamilyFallback: const ['Noto Sans CJK SC'],
    ),
    listTileTheme: t.listTileTheme.copyWith(
      titleTextStyle: r(t.listTileTheme.titleTextStyle),
      subtitleTextStyle: r(t.listTileTheme.subtitleTextStyle),
    ),
  );
}
