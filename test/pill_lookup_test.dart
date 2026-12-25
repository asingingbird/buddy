import 'dart:convert';
import 'dart:ui' as ui;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/features/dictionary/widgets/explore_panel.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:buddy/ui/widgets/recently_card.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// Lookup's recent words in the shared pill editor (owner, 2026-11-20): the
/// Recently looked up pills are plain, a pinned one marked in its corner;
/// the card's pencil opens "Edit recently looked up", where a word is reordered, pinned
/// and removed. Pinned words come first and never lose a slot to the
/// 12-word cap, as Weather's Recently used places don't; an unpin says
/// Unpinned and a removal Removed, each with Undo (REG-156).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late AppDatabase db;
  late ProviderContainer c;

  ProviderContainer fresh() => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
    ],
  );

  group('the recent words', () {
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      c = fresh();
      c.read(notificationServiceProvider);
      await pumpEventQueue();
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    RecentLookupsController words() => c.read(recentLookupsProvider.notifier);
    List<String> shown() => c.read(recentLookupsProvider);

    Future<void> record(List<String> list) async {
      for (final w in list.reversed) {
        await words().add(w);
      }
    }

    /// The toast now showing: says [message] with Undo; [undo] taps it,
    /// otherwise it times out.
    Future<void> settle(String message, {required bool undo}) async {
      await pumpEventQueue();
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      expect(toast.notice.message, message);
      expect(toast.action!.label, 'Undo');
      if (undo) toast.action!.onPressed();
      toast.complete(
        undo ? ToastDismissReason.action : ToastDismissReason.dismissed,
      );
      await pumpEventQueue();
    }

    Future<List<String>> stored(String key) async =>
        (jsonDecode((await c.read(settingsRepoProvider).getString(key))!)
                as List)
            .cast<String>();

    test('a pinned word comes first and keeps its slot past the cap', () async {
      await record(['a', 'b', 'c', 'd']);
      await words().togglePin('c');
      await words().togglePin('A');
      expect(shown(), ['c', 'a', 'b', 'd']);
      expect(words().isPinned('C'), isTrue);
      expect(await stored('dictionary.recentLookups.pinned'), ['c', 'a']);
      for (var i = 0; i < 20; i++) {
        await words().add('w$i');
      }
      expect(shown().length, 12);
      expect(shown().take(3), ['c', 'a', 'w19']);
      // Every slot pinned: the word just looked up still shows.
      for (final w in [...shown()]) {
        if (!words().isPinned(w)) await words().togglePin(w);
      }
      await pumpEventQueue();
      await words().add('new');
      expect(shown().length, 13);
      expect(shown().last, 'new');
    });

    test('unpinning puts the word first among the others, with Unpinned; '
        'Undo pins it again in its place', () async {
      await record(['a', 'b', 'c', 'd']);
      await words().togglePin('b');
      await words().togglePin('d');
      expect(shown(), ['b', 'd', 'a', 'c']);
      await words().togglePin('b');
      expect(shown(), ['d', 'b', 'a', 'c']);
      expect(words().isPinned('b'), isFalse);
      await settle('Unpinned', undo: true);
      expect(shown(), ['b', 'd', 'a', 'c']);
      expect(words().isPinned('b'), isTrue);

      await words().togglePin('d');
      await settle('Unpinned', undo: false);
      expect(await stored('dictionary.recentLookups.pinned'), ['b']);
    });

    test('removing says Removed; Undo puts it back where it was, still '
        'pinned; otherwise it is gone after a restart', () async {
      await record(['a', 'b', 'c']);
      await words().togglePin('b');
      await words().remove('b');
      expect(shown(), ['a', 'c']);
      await settle('Removed', undo: true);
      expect(shown(), ['b', 'a', 'c']);
      expect(words().isPinned('b'), isTrue);

      await words().remove('c');
      await settle('Removed', undo: false);
      expect(await stored('dictionary.recentLookups'), ['b', 'a']);
      final restarted = fresh();
      addTearDown(restarted.dispose);
      restarted.read(recentLookupsProvider);
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(restarted.read(recentLookupsProvider), ['b', 'a']);
      expect(
        restarted.read(recentLookupsProvider.notifier).isPinned('b'),
        isTrue,
      );
    });

    test('a removed word looked up again comes back unpinned', () async {
      await record(['a', 'b']);
      await words().togglePin('b');
      await words().remove('b');
      await words().add('b');
      expect(shown(), ['a', 'b'].reversed.toList());
      expect(words().isPinned('b'), isFalse);
      // Nor does the old pin come back with a restart.
      expect(await stored('dictionary.recentLookups.pinned'), isEmpty);
    });

    test('looking a pinned word up again keeps its place among the pins and '
        'takes the new spelling', () async {
      await record(['a', 'b', 'c']);
      await words().togglePin('c');
      await words().togglePin('b');
      await words().add('C');
      expect(shown(), ['C', 'b', 'a']);
      expect(words().isPinned('c'), isTrue);
    });

    test('a reorder is kept, the pinned first, after a restart', () async {
      await record(['a', 'b', 'c', 'd']);
      await words().togglePin('a');
      await words().togglePin('b');
      await words().reorder(['b', 'a', 'd', 'c']);
      expect(shown(), ['b', 'a', 'd', 'c']);
      expect(await stored('dictionary.recentLookups.pinned'), ['b', 'a']);
      final restarted = fresh();
      addTearDown(restarted.dispose);
      restarted.read(recentLookupsProvider);
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(restarted.read(recentLookupsProvider), ['b', 'a', 'd', 'c']);
    });
  });

  group('the panel', () {
    setUpAll(() => loadRealFonts(materialIcons: true));

    Future<ProviderContainer> pumpPanel(
      WidgetTester tester, {
      List<String> recent = const ['serendipity', 'ephemeral', 'cadence'],
      List<String> pinned = const ['ephemeral'],
      String lang = 'en',
      ValueChanged<String> onPick = _ignore,
    }) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(Locale(lang)),
          ),
        ],
      );
      await tester.runAsync(() async {
        final settings = container.read(settingsRepoProvider);
        await settings.setString(
          'dictionary.recentLookups',
          jsonEncode(recent),
        );
        await settings.setString(
          'dictionary.recentLookups.pinned',
          jsonEncode(pinned),
        );
      });
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          RepaintBoundary(
            key: const ValueKey('shot'),
            child: ExplorePanel(onPick: onPick),
          ),
          locale: Locale(lang),
          theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          scaffold: true,
        ),
      );
      await settleAsync(tester);
      return container;
    }

    Future<void> close(WidgetTester tester, ProviderContainer container) async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await pumpEventQueue();
        container.dispose();
        await db.close();
      });
    }

    Finder chip(String word) =>
        find.ancestor(of: find.text(word), matching: find.byType(RecentlyPill));

    testWidgets('a tap on a pill looks its word up', (tester) async {
      final picked = <String>[];
      final container = await pumpPanel(tester, onPick: picked.add);
      await tester.tap(chip('cadence'));
      await tester.pump();
      expect(picked, ['cadence']);
      await close(tester, container);
    });

    testWidgets('the Recent pills are plain; the pencil opens "Edit recent '
        'words", as tall as the model picker', (tester) async {
      final container = await pumpPanel(tester);
      expect(findTooltip('Pin serendipity'), findsNothing);
      expect(findTooltip('Remove serendipity'), findsNothing);
      expect(chip('serendipity'), findsOneWidget);
      await tester.tap(findTooltip('Edit recently looked up'));
      await settleAsync(tester);
      expect(find.text('Edit recently looked up'), findsOneWidget);
      expect(find.byType(PillListEditor), findsOneWidget);
      expect(
        tester.getRect(find.byType(AppPickerSheet)).height,
        closeTo(800 * AppPickerSheet.standardHeightFraction, 1),
      );
      // The pinned word first, tinted.
      final editor = tester.widget<PillListEditor>(find.byType(PillListEditor));
      expect(
        [for (final i in editor.items) i.label],
        ['ephemeral', 'serendipity', 'cadence'],
      );
      expect(editor.items.first.pinned, isTrue);
      await close(tester, container);
    });

    testWidgets('pinning in the sheet marks the pill in the panel: first, a '
        'corner pin, and Pinned to a screen reader', (tester) async {
      final semantics = tester.ensureSemantics();
      final container = await pumpPanel(tester, pinned: const []);
      expect(await accentInCorner(tester, chip('cadence')), 0);
      await tester.tap(findTooltip('Edit recently looked up'));
      await settleAsync(tester);
      await tester.tap(findTooltip('Pin cadence'));
      await settleAsync(tester);
      expect(findTooltip('Unpin cadence'), findsOneWidget);
      Navigator.of(tester.element(find.byType(PillListEditor))).pop();
      await settleAsync(tester);
      expect(container.read(recentLookupsProvider).first, 'cadence');
      expect(
        tester.getTopLeft(chip('cadence')).dx,
        lessThan(tester.getTopLeft(chip('serendipity')).dx),
      );
      expect(await accentInCorner(tester, chip('cadence')), greaterThan(10));
      expect(await accentInCorner(tester, chip('serendipity')), 0);
      // What a screen reader hears: the pill's merged stop.
      SemanticsData pill(String word) => tester
          .getSemantics(
            find
                .descendant(of: chip(word), matching: find.byType(Semantics))
                .first,
          )
          .getSemanticsData();
      expect(pill('cadence').label, 'cadence');
      expect(pill('cadence').value, 'Pinned');
      expect(pill('serendipity').value, isEmpty);
      semantics.dispose();
      await close(tester, container);
    });

    testWidgets('removing the last word closes the sheet and Recent hides; '
        'Undo brings it back', (tester) async {
      final container = await pumpPanel(
        tester,
        recent: const ['solo'],
        pinned: const [],
      );
      await tester.tap(findTooltip('Edit recently looked up'));
      await settleAsync(tester);
      await tester.tap(findTooltip('Remove solo'));
      await settleAsync(tester);
      expect(find.byType(PillListEditor), findsNothing);
      expect(find.text('Recently looked up'), findsNothing);
      // The toast on screen: Removed, with Undo.
      expect(find.text('Removed'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await settleAsync(tester);
      expect(find.text('Recently looked up'), findsOneWidget);
      expect(chip('solo'), findsOneWidget);
      await close(tester, container);
    });

    testWidgets('zh: the pencil and the sheet in Chinese', (tester) async {
      final container = await pumpPanel(tester, lang: 'zh');
      await tester.tap(findTooltip('编辑最近查询'));
      await settleAsync(tester);
      expect(find.text('编辑最近查询'), findsOneWidget);
      expect(find.text('拖动排序，置顶的项目排在最前。'), findsOneWidget);
      expect(findTooltip('取消置顶 ephemeral'), findsOneWidget);
      await close(tester, container);
    });
  });
}

void _ignore(String _) {}

/// Lets the database's reads land between frames.
Future<void> settleAsync(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pumpAndSettle();
}

/// How many pixels of [finder]'s chip's top end corner are the accent.
Future<int> accentInCorner(WidgetTester tester, Finder finder) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  final origin = boundary.localToGlobal(Offset.zero);
  final visual = find
      .descendant(of: finder, matching: find.byType(Material))
      .first;
  final rect = tester.getRect(visual).shift(-origin);
  final accent = tester.element(finder).appAccent;
  var count = 0;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    for (var y = rect.top; y < rect.top + 18; y++) {
      for (var x = rect.right - 18; x < rect.right; x++) {
        final i = (y.round() * image.width + x.round()) * 4;
        if ((data.getUint8(i) - accent.r * 255).abs() < 40 &&
            (data.getUint8(i + 1) - accent.g * 255).abs() < 40 &&
            (data.getUint8(i + 2) - accent.b * 255).abs() < 40) {
          count++;
        }
      }
    }
  });
  return count;
}
