import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// MENU-2 A (owner, 2026-11-19) and its note: a Workshop session's ⋮ menu
/// gives each item its icon before its words (the pin, filled for Unpin;
/// the pencil; the bin), says "Delete" as the Agents, Skills and MCP
/// servers menus do, not "Delete session", and draws Delete red, icon and
/// word, "so user can notice it's a high risk action"; Delete keeps its
/// Undo.
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  late AppDatabase db;
  late ProviderContainer c;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  void window(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// Coach, pinned, above Poet.
  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
    await c.read(providersControllerProvider.future);
    for (final (i, title) in const ['Coach', 'Poet'].indexed) {
      await c
          .read(sessionRepoProvider)
          .upsertSession(
            SessionRow(
              id: 'w$i',
              kind: SessionKind.workshop,
              title: title,
              pinned: i == 0,
              createdAt: 1,
              updatedAt: 10 - i,
            ),
          );
    }
  });

  Future<void> host(
    WidgetTester tester,
    Locale locale, {
    bool dark = false,
  }) async {
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: WorkshopSessionsDrawer(
            currentId: null,
            onOpen: (_) {},
            onNew: () {},
          ),
        ),
        locale: locale,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The open menu's items, top to bottom: words, icon, the words' colour
  /// and the icon's.
  List<({String words, IconData? icon, Color? ink, Color? iconInk})> items(
    WidgetTester tester,
  ) {
    final buttons = find.byType(MenuItemButton);
    final out =
        <({String words, IconData? icon, Color? ink, Color? iconInk})>[];
    for (final e in buttons.evaluate()) {
      final button = e.widget as MenuItemButton;
      final scope = find.byWidget(button);
      final text = find.descendant(
        of: scope,
        matching: find.byWidget(button.child!),
      );
      final icon = button.leadingIcon as Icon?;
      Color? iconInk;
      if (icon != null) {
        final glyph = find.descendant(
          of: find.descendant(of: scope, matching: find.byWidget(icon)),
          matching: find.byType(RichText),
        );
        iconInk = tester.widget<RichText>(glyph).text.style?.color;
      }
      out.add((
        words: (button.child! as Text).data!,
        icon: icon?.icon,
        ink: tester.renderObject<RenderParagraph>(text).text.style?.color,
        iconInk: iconInk,
      ));
    }
    final tops = [
      for (final e in buttons.evaluate())
        tester.getTopLeft(find.byWidget(e.widget)).dy,
    ];
    for (var i = 1; i < tops.length; i++) {
      expect(tops[i], greaterThan(tops[i - 1]), reason: 'top to bottom');
    }
    return out;
  }

  const words = {
    'en': ['Pin', 'Unpin', 'Rename', 'Delete'],
    'zh': ['置顶', '取消置顶', '重命名', '删除'],
  };

  for (final size in const [Size(390, 844), Size(1280, 800)]) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      final w = words[locale.languageCode]!;
      final run = '${size.width.toInt()} ${locale.languageCode}';

      testWidgets('$run: each item starts with its icon, and Delete is a '
          'red "Delete"', (tester) async {
        window(tester, size);
        await seed(tester);
        await host(tester, locale);
        final theme = AppTheme.light();
        final ink = AppColors.ink(Brightness.light);
        final grey = AppColors.secondaryText(Brightness.light);
        final red = theme.colorScheme.error;

        await tester.tap(findTooltip(l10n.moreActionsNamed('Poet')));
        await tester.pumpAndSettle();
        expect(items(tester), [
          (words: w[0], icon: Icons.push_pin_outlined, ink: ink, iconInk: grey),
          (words: w[2], icon: Icons.edit_outlined, ink: ink, iconInk: grey),
          (words: w[3], icon: Icons.delete_outline, ink: red, iconInk: red),
        ]);
        expect(
          find.text(locale.languageCode == 'en' ? 'Delete session' : '删除会话'),
          findsNothing,
        );
        await tester.pumpWidget(const SizedBox());
        await host(tester, locale);

        // A pinned session's menu unpins it, with the filled pin.
        await tester.tap(findTooltip(l10n.moreActionsNamed('Coach')));
        await tester.pumpAndSettle();
        expect(items(tester).first, (
          words: w[1],
          icon: Icons.push_pin,
          ink: ink,
          iconInk: grey,
        ));
        expect(tester.takeException(), isNull);
      });

      testWidgets('$run: Delete still deletes with Undo', (tester) async {
        window(tester, size);
        await seed(tester);
        await host(tester, locale);
        await tester.tap(findTooltip(l10n.moreActionsNamed('Poet')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(w[3]));
        await tester.pump();
        for (var i = 0; i < 4; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('Poet'), findsNothing);
        // The toast speaks the app's language setting, which this host
        // leaves at English whatever the page's locale.
        final undo = find.text(
          lookupAppLocalizations(const Locale('en')).actionUndo,
        );
        expect(undo, findsOneWidget);
        await tester.tap(undo);
        for (var i = 0; i < 4; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 400));
        }
        expect(find.text('Poet'), findsOneWidget);
      });
    }
  }

  testWidgets('dark: Delete is the dark theme\'s red', (tester) async {
    window(tester, const Size(390, 844));
    await seed(tester);
    await host(tester, const Locale('en'), dark: true);
    final l10n = lookupAppLocalizations(const Locale('en'));
    await tester.tap(findTooltip(l10n.moreActionsNamed('Poet')));
    await tester.pumpAndSettle();
    final delete = items(tester).last;
    final red = AppTheme.dark().colorScheme.error;
    expect(delete.words, 'Delete');
    expect(delete.ink, red);
    expect(delete.iconInk, red);
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final w = words[locale.languageCode]!;
    testWidgets('${locale.languageCode}: the keyboard and a screen reader '
        'reach the items by their words', (tester) async {
      window(tester, const Size(1280, 800));
      await seed(tester);
      final semantics = tester.ensureSemantics();
      await host(tester, locale);
      final more = findTooltip(l10n.moreActionsNamed('Poet'));
      Focus.of(
        tester.element(find.descendant(of: more, matching: find.byType(Icon))),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      String focused() {
        final ctx = FocusManager.instance.primaryFocus?.context;
        final item = ctx?.findAncestorWidgetOfExactType<MenuItemButton>();
        return (item?.child as Text?)?.data ??
            ctx?.findAncestorWidgetOfExactType<Tooltip>()?.message ??
            'none';
      }

      final path = [focused()];
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        path.add(focused());
      }
      expect(path, [w[0], w[2], w[3]]);
      for (final word in [w[0], w[2], w[3]]) {
        expect(
          tester.getSemantics(find.text(word)),
          matchesSemantics(
            label: word,
            isFocusable: true,
            hasEnabledState: true,
            isEnabled: true,
            isFocused: word == w[3],
            hasTapAction: true,
            hasFocusAction: true,
          ),
          reason: 'read by its words alone; the icon adds nothing',
        );
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(focused(), l10n.moreActionsNamed('Poet'));
      semantics.dispose();
    });
  }
}
