import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/choice_card.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/missing_key_banner.dart';
import 'package:buddy/ui/widgets/provider_actions_footer.dart';
import 'package:buddy/ui/widgets/settings_picker_row.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

/// The owner's 2026-11-11 tenth-review decisions on Settings › Navigation bar
/// (SET-33.14), the provider card's actions (SET-33.17), the icons beside
/// wrapping text (XC-50.6) and a wrapped settings row's help (XC-50.8).
///
/// Drawn with Roboto and Noto Sans CJK SC, as on a phone
/// (support/real_fonts.dart): the test font draws every glyph a full em wide,
/// so widths and wraps would not be a device's.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

void main() {
  setUpAll(loadRealFonts);

  // The app's default theme (text size 14), drawn in Roboto with Noto Sans
  // CJK SC for Chinese.
  ThemeData theme() => AppTheme.light().copyWith(
    textTheme: AppTheme.light().textTheme.apply(
      fontFamily: 'Roboto',
      fontFamilyFallback: const ['Noto Sans CJK SC'],
    ),
  );

  /// [child] in a [width] window at OS text [scale], in [locale].
  Future<void> pumpHost(
    WidgetTester tester,
    Widget child, {
    required double width,
    double scale = 1,
    Locale locale = const Locale('en'),
    double height = 900,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child,
          ),
        ),
        locale: locale,
        theme: theme(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The vertical centre of [text]'s first line, in global coordinates, and
  /// how many lines it has.
  (double, int) firstLine(WidgetTester tester, Finder text) {
    final p = tester.renderObject<RenderParagraph>(text);
    final box = p
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 1),
          boxHeightStyle: ui.BoxHeightStyle.max,
        )
        .first;
    final top = p.localToGlobal(Offset(0, box.top)).dy;
    final line = box.bottom - box.top;
    return (top + line / 2, (p.size.height / line).round());
  }

  double centreY(WidgetTester tester, Finder f) => tester.getCenter(f).dy;

  group('SET-33.14: a bar with room only for Chat, Tools and Settings', () {
    /// Settings › Navigation bar over the real app and shell, at 390×844
    /// under a 24 px status bar, at Android text ×2 in English, with the bar
    /// list [visible] saved.
    Future<void> pumpEditor(
      WidgetTester tester, {
      required List<String> visible,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 24);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.localesTestValue = [const Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      FlutterSecureStorage.setMockInitialValues({});
      final db = await returningUserDatabase();
      addTearDown(db.close);
      await SettingsRepo(db).setString(
        'nav.bar.config',
        jsonEncode({'visible': visible, 'hidden': <String>[]}),
      );
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BuddyApp(),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(container.read(routerProvider).push('/settings/navigation'));
      await tester.pumpAndSettle();
    }

    Finder inEditor(Finder matching) => find.descendant(
      of: find.byType(NavigationSettingsScreen),
      matching: matching,
    );

    List<String> barIds(WidgetTester tester) => [
      for (final b in tester.widgetList<NavRailButton>(
        inEditor(find.byType(NavRailButton)),
      ))
        b.item.id,
    ];

    /// Taps [id]'s tile with its greyed + and returns the message it shows.
    Future<void> tapGreyed(WidgetTester tester, String id) async {
      final tile = inEditor(
        find.byWidgetPredicate(
          (w) => w is ToolTile && w.dest.id == id && w.badgeIcon == Icons.add,
        ),
      );
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      expect(tester.widget<ToolTile>(tile).onBadgeTap, isNull);
      await tester.tap(tile);
      // The tap, the toast's delivery after that frame, and its entry.
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('with nothing on the bar to remove, the heading and a greyed '
        '+ say the bar has room only for Chat, Tools and Settings', (
      tester,
    ) async {
      await pumpEditor(tester, visible: ['chat', 'settings']);
      expect(barIds(tester), ['chat', 'tools', 'settings']);
      expect(
        inEditor(
          find.text(
            'At this text size the bar has room only for Chat, Tools and '
            'Settings.',
          ),
        ),
        findsOneWidget,
      );
      expect(inEditor(find.textContaining('remove a tool')), findsNothing);
      await tapGreyed(tester, 'draw');
      expect(
        find.text('No room for Draw on the bar at this text size.'),
        findsOneWidget,
      );
      expect(find.textContaining('remove a tool first'), findsNothing);
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('with a tool on the bar to remove, "remove a tool" stays', (
      tester,
    ) async {
      await pumpEditor(tester, visible: ['chat', 'draw', 'settings']);
      expect(barIds(tester), ['chat', 'tools', 'settings']);
      expect(
        inEditor(find.text('The bar is full — remove a tool to add another.')),
        findsOneWidget,
      );
      await tapGreyed(tester, 'call');
      expect(
        find.text('No room for Call on the bar — remove a tool first.'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 30));
    });
  });

  group('SET-33.17: a provider card\'s four actions', () {
    Future<AppLocalizations> pumpFooter(
      WidgetTester tester, {
      required double window,
      required String locale,
    }) async {
      final l10n = await AppLocalizations.delegate.load(Locale(locale));
      // The footer's width in Providers & models: the window less the page's
      // and the card's insets; inside its 4 px padding the actions have
      // 264-356 px at 320-412.
      await pumpHost(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: window - 48,
            child: ProviderActionsFooter(
              editLabel: l10n.providerEdit,
              browseLabel: l10n.providerBrowse,
              modelLabel: l10n.providerModel,
              removeLabel: l10n.providerRemove,
              onEdit: () {},
              onBrowse: () {},
              onAddModel: () {},
              onRemove: () {},
            ),
          ),
        ),
        width: window,
        locale: Locale(locale),
      );
      return l10n;
    }

    Rect button(WidgetTester tester, String label) => tester.getRect(
      find.ancestor(of: find.text(label), matching: find.byType(TextButton)),
    );
    double iconLeft(WidgetTester tester, IconData icon) =>
        tester.getTopLeft(find.byIcon(icon)).dx;

    /// The four buttons' widths in one row.
    double rowWidth(WidgetTester tester) => [
      for (final e in find.byType(TextButton).evaluate())
        (e.renderObject! as RenderBox).getMaxIntrinsicWidth(double.infinity),
    ].fold(0.0, (a, b) => a + b);

    for (final locale in ['en', 'zh']) {
      for (final window in [320.0, 360.0, 390.0, 412.0]) {
        testWidgets('at ${window.toInt()} px ($locale), where one row does '
            'not fit, two rows of two, each column centred in its half, '
            'Remove last; Edit\'s and Model\'s icons share one edge', (
          tester,
        ) async {
          final l10n = await pumpFooter(tester, window: window, locale: locale);
          final card = tester.getRect(find.byType(ProviderActionsFooter));
          final inner = card.deflate(4);
          final edit = button(tester, l10n.providerEdit);
          final browse = button(tester, l10n.providerBrowse);
          final model = button(tester, l10n.providerModel);
          final remove = button(tester, l10n.providerRemove);
          final need = rowWidth(tester);
          debugPrint(
            '$locale ${window.toInt()}: one row needs $need px of '
            '${inner.width}',
          );
          if (need <= inner.width) {
            // Where the one row fits, it stays, as on a wide window.
            for (final r in [browse, model, remove]) {
              expect(r.center.dy, edit.center.dy);
            }
            return;
          }
          // Rows: Edit · Browse, then Model · Remove.
          expect(browse.center.dy, edit.center.dy);
          expect(remove.center.dy, model.center.dy);
          expect(model.top, greaterThanOrEqualTo(edit.bottom));
          expect(card.height, lessThanOrEqualTo(4 * 2 + 48 * 2));
          // Columns: start half, then end half, each centred in its half.
          final half = inner.width / 2;
          expect(edit.left, model.left);
          expect(edit.width, model.width);
          expect(edit.center.dx, closeTo(inner.left + half / 2, 0.01));
          expect(browse.left, remove.left);
          expect(browse.center.dx, closeTo(inner.left + half * 1.5, 0.01));
          // The icons before the labels line up down each column.
          expect(
            iconLeft(tester, AppIcons.edit),
            iconLeft(tester, AppIcons.add),
          );
          expect(
            iconLeft(tester, AppIcons.browseModels),
            iconLeft(tester, AppIcons.delete),
          );
        });
      }
    }

    testWidgets('a wide window keeps one evenly spaced row', (tester) async {
      final l10n = await pumpFooter(tester, window: 1024, locale: 'en');
      final rects = [
        for (final label in [
          l10n.providerEdit,
          l10n.providerBrowse,
          l10n.providerModel,
          l10n.providerRemove,
        ])
          button(tester, label),
      ];
      final card = tester
          .getRect(find.byType(ProviderActionsFooter))
          .deflate(4);
      for (final r in rects) {
        expect(r.center.dy, rects.first.center.dy);
      }
      final gaps = [
        rects.first.left - card.left,
        for (var i = 1; i < rects.length; i++)
          rects[i].left - rects[i - 1].right,
        card.right - rects.last.right,
      ];
      for (final g in gaps) {
        expect(g, closeTo(gaps.first, 0.01));
      }
    });
  });

  group('XC-50.6: status icons and radios on their text\'s first line', () {
    testWidgets('the missing-key banner\'s key, at 320 px ×2', (tester) async {
      const p = ent.Provider(
        id: 'a',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.com',
        keyRef: 'k-a',
        keyPreview: '',
      );
      await pumpHost(
        tester,
        const Padding(
          padding: EdgeInsets.all(16),
          child: MissingKeyBanner(providers: [p]),
        ),
        width: 320,
        scale: 2,
      );
      final text = find.descendant(
        of: find.textContaining('OpenAI'),
        matching: find.byType(RichText),
      );
      final (line, lines) = firstLine(tester, text);
      expect(lines, greaterThan(1));
      expect(
        centreY(tester, find.byIcon(AppIcons.apiKeyMissing)),
        closeTo(line, 0.5),
      );
    });

    testWidgets('one line at ×1 stays centred on the key', (tester) async {
      const p = ent.Provider(
        id: 'a',
        name: 'Acme',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.com',
        keyRef: 'k-a',
        keyPreview: '',
      );
      await pumpHost(
        tester,
        const MissingKeyBanner(providers: [p]),
        width: 1200,
      );
      final text = find.descendant(
        of: find.textContaining('Acme'),
        matching: find.byType(RichText),
      );
      final (line, lines) = firstLine(tester, text);
      expect(lines, 1);
      expect(
        centreY(tester, find.byIcon(AppIcons.apiKeyMissing)),
        closeTo(line, 0.5),
      );
    });

    testWidgets('a choice card\'s radio, at 390 px ×2', (tester) async {
      await pumpHost(
        tester,
        Padding(
          padding: const EdgeInsets.all(16),
          child: ChoiceCard(
            selected: true,
            onTap: () {},
            title: 'US AQI (United States EPA)',
            subtitle: 'The scale most US apps use.',
          ),
        ),
        width: 390,
        scale: 2,
      );
      final (line, _) = firstLine(
        tester,
        find.descendant(
          of: find.text('US AQI (United States EPA)'),
          matching: find.byType(RichText),
        ),
      );
      expect(
        centreY(tester, find.byIcon(AppIcons.radioOn)),
        closeTo(line, 0.5),
      );
    });

    testWidgets('Voice & speech\'s no-model cards, at 320 px ×2', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('r26_no_model');
      addTearDown(() => dir.delete(recursive: true));
      PathProviderPlatform.instance = _FakePathProvider(dir.path);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      // Tall, so the lazy list builds both cards at ×2.
      const size = Size(320, 5000);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const MediaQuery(
            data: MediaQueryData(size: size, textScaler: TextScaler.linear(2)),
            child: VoiceSettingsScreen(),
          ),
          theme: theme(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      for (final message in [
        l10n.settingsVoiceNoInputModel,
        l10n.settingsVoiceNoReadAloudVoice,
      ]) {
        final card = find
            .ancestor(of: find.text(message), matching: find.byType(Row))
            .last;
        final (line, lines) = firstLine(
          tester,
          find.descendant(
            of: find.text(message),
            matching: find.byType(RichText),
          ),
        );
        expect(lines, greaterThan(1), reason: message);
        expect(
          centreY(
            tester,
            find.descendant(
              of: card,
              matching: find.byIcon(AppIcons.statusInfo),
            ),
          ),
          closeTo(line, 0.5),
          reason: message,
        );
      }
    });

    testWidgets('a settings info banner keeps its icon centred on the whole '
        'message', (tester) async {
      const text =
          'Models download once and stay on this device, so they work '
          'offline. Remove one here to free its space.';
      await pumpHost(
        tester,
        const Padding(
          padding: EdgeInsets.all(16),
          child: SettingsInfoBanner(text: text),
        ),
        width: 320,
        scale: 2,
      );
      final (_, lines) = firstLine(
        tester,
        find.descendant(of: find.text(text), matching: find.byType(RichText)),
      );
      expect(lines, greaterThan(1));
      expect(
        centreY(tester, find.byIcon(AppIcons.statusInfo)),
        closeTo(centreY(tester, find.text(text)), 0.5),
      );
    });
  });

  group('XC-50.8: a settings row\'s help', () {
    const help = 'Where Buddy downloads on-device models from.';
    Widget row() => SettingsPickerRow<String>(
      icon: Icons.cloud_download_outlined,
      title: 'Download from',
      value: 'a',
      items: const ['a', 'b'],
      itemLabel: (id) => id == 'a'
          ? 'Automatic (fastest mirror for your region)'
          : 'Hugging Face',
      onChanged: (_) {},
      help: help,
    );

    testWidgets('with the pill wrapped under the title, starts at the pill\'s '
        'edge and runs across the row', (tester) async {
      await pumpHost(tester, row(), width: 390);
      final icon = tester.getRect(find.byIcon(Icons.cloud_download_outlined));
      final pill = tester.getRect(find.byType(MenuPickerField<String>));
      final text = tester.getRect(find.text(help));
      expect(pill.top, greaterThan(icon.bottom), reason: 'the pill wraps');
      expect(pill.left, icon.left);
      expect(text.left, pill.left);
    });

    testWidgets('with the pill beside the title, stays under the title', (
      tester,
    ) async {
      await pumpHost(tester, row(), width: 1024);
      final pill = tester.getRect(find.byType(MenuPickerField<String>));
      final title = tester.getRect(find.text('Download from'));
      final text = tester.getRect(find.text(help));
      expect(pill.center.dy, closeTo(title.center.dy, 12));
      expect(text.left, title.left);
    });
  });
}
