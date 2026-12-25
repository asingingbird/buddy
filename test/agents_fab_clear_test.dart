import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/speed_dial_button.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

final _en = lookupAppLocalizations(const Locale('en'));

/// AGT-33 line 7 (Android 15 emulator, 640×360 on its side, OS text ×2,
/// Text size 20): the Agents screen's tabs and search row stayed fixed and
/// left the list 116 dp, the floating New agent button covered the row's ⋮
/// and Delete, and scrolling couldn't uncover them (30 dp of list above the
/// button). Now each list (Settings › Agents, Settings › Skills) ends with
/// the room the button takes, and where the fixed search row would leave no
/// row's room above the button the row scrolls with the list as one page, so
/// every row's actions can be scrolled clear of the button and tapped. A
/// roomy window keeps the search row fixed.
///
/// The emulator's window: 1680×945 px at 2.625 (640×360 dp), 24 dp status
/// bar; the fonts a phone draws with (support/real_fonts.dart).
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts();
  });

  Future<void> pump(
    WidgetTester tester, {
    required Size size,
    required double scale,
    required bool skills,
  }) async {
    tester.view.physicalSize = size * 2.625;
    tester.view.devicePixelRatio = 2.625;
    tester.view.padding = const FakeViewPadding(top: 63);
    tester.view.viewPadding = const FakeViewPadding(top: 63);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    await tester.runAsync(() async {
      await c.read(agentRegistryProvider.future);
      final loader = c.read(agentLoaderProvider);
      await loader.saveSkill(
        const Skill(id: 's1', name: 'Cite sources', instructions: 'Cite.'),
      );
      await loader.saveAgent(
        const Agent(id: 'a1', name: 'Tester', surface: AgentSurface.chat),
      );
      await c.read(agentRegistryProvider.notifier).refresh();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        skills ? const SkillsScreen() : const AgentsScreen(),
        theme: AppTheme.light(themeSize: 20),
      ),
    );
    await tester.pumpAndSettle();
  }

  final button = find.byType(SpeedDialButton);

  /// Scrolls the tab's list toward its end until [target] is clear of the
  /// button and whole on the page, or the list ends.
  Future<bool> scrollClear(WidgetTester tester, Finder target) async {
    bool clear() {
      if (target.hitTestable().evaluate().isEmpty) return false;
      final rect = tester.getRect(target.first);
      // Not under the search row (scrolled away in a one-page list), the
      // top bar or the button.
      final search = find.byType(TextField);
      return rect.bottom <= tester.getRect(button).top + 0.01 &&
          rect.top >= tester.getRect(find.byType(AppBar)).bottom - 0.01 &&
          (search.evaluate().isEmpty || !tester.getRect(search).overlaps(rect));
    }

    for (var i = 0; i < 20 && !clear(); i++) {
      final scrollable = find.byWidgetPredicate(
        (w) =>
            w is Scrollable &&
            axisDirectionToAxis(w.axisDirection) == Axis.vertical,
      );
      await tester.drag(
        scrollable.first,
        const Offset(0, -24 - kDragSlopDefault),
      );
      await tester.pumpAndSettle();
    }
    return clear();
  }

  for (final (scale, size) in const [
    (2.0, Size(640, 360)),
    (1.0, Size(640, 360)),
    (2.0, Size(568, 320)),
  ]) {
    final run =
        '${size.width.toInt()}×${size.height.toInt()} ×${scale.toInt()}';
    for (final (skills, name, actions) in [
      // The row's actions are in its ⋮ (owner, 2026-11-19, MENU-1 A;
      // buttons from request 33 until then).
      (false, 'Agents', [_en.moreActionsNamed('Tester')]),
      (true, 'Skills', [_en.moreActionsNamed('Cite sources')]),
    ]) {
      testWidgets('$run Text size 20: $name\'s row actions scroll clear of '
          'the New button and can be tapped', (tester) async {
        await pump(tester, size: size, scale: scale, skills: skills);
        expect(tester.takeException(), isNull);
        final targets = [for (final a in actions) findTooltip(a)];
        for (final target in targets) {
          expect(
            await scrollClear(tester, target),
            isTrue,
            reason: '$target clear of the button',
          );
        }
        if (!skills) {
          await tester.tap(targets.first.hitTestable().first);
          await tester.pumpAndSettle();
          await tester.tap(find.text(_en.actionDelete));
          await tester.pumpAndSettle();
          expect(find.text(_en.agentDeleteConfirm('Tester')), findsOneWidget);
          // Not the New agent sheet, which a tap on the button opens.
          expect(find.text(_en.agentNewFromScratch), findsNothing);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('a 411×914 phone keeps the search row above the list', (
    tester,
  ) async {
    await pump(tester, size: const Size(411, 914), scale: 2, skills: false);
    final search = tester.getRect(find.byType(TextField));
    await tester.drag(find.text('Tester'), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(TextField)), search);
  });
}
