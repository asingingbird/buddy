import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Tristate;

import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/app/shell.dart' show BottomNavBarScope;
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/settings_picker_row.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestSpeech;
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// The open dropdown list: `MenuPickerField`'s list is the one Material
/// lifted 8 on these screens.
Finder _list() => find.byWidgetPredicate(
  (widget) => widget is Material && widget.elevation == 8,
);

ScrollPosition _listScroll(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: _list(), matching: find.byType(Scrollable)).first,
    )
    .position;

/// As side_app's settle without its last pumpAndSettle: Providers & models
/// keeps a progress indicator turning while its on-device models load.
Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
}

/// Every node of the semantics tree, as a screen reader reaches them.
List<SemanticsNode> _nodes(WidgetTester tester) {
  final result = <SemanticsNode>[];
  void visit(SemanticsNode node) {
    result.add(node);
    if (node.mergeAllDescendantsIntoThisNode) return;
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return result;
}

/// The one button node named [name], by its label or its tooltip.
SemanticsData _button(WidgetTester tester, String name) => _nodes(tester)
    .map((node) => node.getSemanticsData())
    .where(
      (data) =>
          data.flagsCollection.isButton &&
          (data.label == name || data.tooltip == name),
    )
    .single;

const _effortModel = ent.Model(
  id: 'm1',
  providerId: 'p1',
  apiName: 'gpt-test',
  displayName: 'GPT Test',
  caps: ent.ModelCapabilities(acceptsReasoningEffort: true),
  tagIds: [],
);

void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  // IMP-57 A, with XC-59 and XC-67: a dropdown list keeps 8 px from the
  // window's bars, the app's bottom bar and the window's edges, as the
  // options lists do, and scrolls inside. It measured its room from the
  // whole window (under the app's bottom bar) and from the field's own
  // padding (none under an app bar), and touched the bars it did stop at.
  group('IMP-57 A: dropdown lists stop 8 px short of the bars', () {
    for (final locale in ['en', 'zh']) {
      testWidgets('Translate at 560x360 ends 8 px above the bottom bar, '
          'and its last rows can be tapped, $locale', (tester) async {
        final c = await pumpApp(
          tester,
          size: const Size(560, 360),
          padding: const FakeViewPadding(top: 24, bottom: 24),
          locale: Locale(locale),
        );
        await go(tester, c, '/translate');
        await tester.tap(find.byType(MenuPickerField<TranslateLang?>).last);
        await settle(tester);
        // The page ends where the bottom bar starts.
        final bar = tester.getRect(find.byType(BottomNavBarScope)).bottom;
        expect(bar, 260);
        final list = tester.getRect(_list());
        expect(list.bottom, moreOrLessEquals(bar - 8));
        final scroll = _listScroll(tester);
        expect(scroll.maxScrollExtent, greaterThan(0));
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pumpAndSettle();
        final rows = find.descendant(
          of: _list(),
          matching: find.byType(InkWell),
        );
        final last = tester.getRect(rows.last);
        expect(last.bottom, lessThanOrEqualTo(bar - 8));
        expect(
          tester
              .hitTestOnBinding(last.center)
              .path
              .any((entry) => entry.target == tester.renderObject(rows.last)),
          isTrue,
          reason: 'a tap on the last row lands on the bar',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 2));
      });

      for (final (route, models) in [
        ('/chat', SideModels.chat),
        ('/draw', SideModels.image),
      ]) {
        testWidgets('dictation in $route on a phone on its side starts 8 px '
            'under the status bar, $locale', (tester) async {
          final c = await pumpApp(
            tester,
            size: const Size(844, 390),
            padding: const FakeViewPadding(top: 24, right: threeButtonBar),
            locale: Locale(locale),
            models: models,
          );
          await go(tester, c, route);
          final speech = c.read(speechServiceProvider) as TestSpeech;
          await tester.tap(
            find
                .descendant(
                  of: find.byType(MicButton),
                  matching: find.byType(IconButton),
                )
                .first,
          );
          await tester.pump();
          speech.events.add(const SttStateChanged(SttListenState.listening));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(find.byKey(const ValueKey('dictation-language')));
          // The recording Stop's ring spins while it records (owner,
          // 2026-11-22): the menu's opening, not a settled page.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          final list = tester.getRect(_list());
          expect(list.top, moreOrLessEquals(24 + 8));
          final rows = find.descendant(
            of: _list(),
            matching: find.byType(InkWell),
          );
          expect(
            tester.getRect(rows.first).top,
            greaterThanOrEqualTo(24 + 8),
            reason: 'the first row is under the status bar',
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 2));
        });
      }

      for (final (size, padding) in [
        (const Size(844, 390), const FakeViewPadding(top: 24, right: 48)),
        (const Size(1024, 360), const FakeViewPadding()),
      ]) {
        testWidgets('Settings\' Recognition language at $size ends 8 px '
            'above the window\'s foot, $locale', (tester) async {
          final c = await pumpApp(
            tester,
            size: size,
            padding: padding,
            locale: Locale(locale),
          );
          await go(tester, c, '/settings/voice');
          final trigger = find.descendant(
            of: find.byType(SettingsPickerRow<String>).first,
            matching: find.byType(MenuPickerField<String>),
          );
          // At the foot of the window, so the list reaches it.
          await tester.ensureVisible(trigger);
          await tester.pumpAndSettle();
          final pill = tester.getRect(trigger);
          await tester.tap(trigger);
          await settle(tester);
          final list = tester.getRect(_list());
          expect(list.top, pill.bottom);
          expect(list.bottom, moreOrLessEquals(size.height - 8));
          expect(_listScroll(tester).maxScrollExtent, greaterThan(0));
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 2));
        });
      }

      testWidgets('Translate at 390x844, where it fits, opens as before, '
          '$locale', (tester) async {
        final c = await pumpApp(
          tester,
          size: const Size(390, 844),
          padding: const FakeViewPadding(top: 24, bottom: 48),
          locale: Locale(locale),
        );
        await go(tester, c, '/translate');
        final trigger = find.byType(MenuPickerField<TranslateLang?>).last;
        final pill = tester.getRect(trigger);
        await tester.tap(trigger);
        await settle(tester);
        final list = tester.getRect(_list());
        expect(list.top, pill.bottom);
        expect(_listScroll(tester).maxScrollExtent, 0);
        expect(
          list.bottom,
          lessThan(tester.getRect(find.byType(BottomNavBarScope)).bottom - 8),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 2));
      });

      // A list whose rows all fit below, up to the bar or the keyboard,
      // opens below as it did before the 8 px gap, which only caps it. The
      // gap tipped these over to the other side: General's App language
      // and Voice's Recognition language at the foot of an upright phone,
      // and MCP's Authentication over a 300 px keyboard.
      for (final (route, name, keyboard) in [
        (
          '/settings/general',
          (AppLocalizations l) => l.languageAppLanguage,
          0.0,
        ),
        (
          '/settings/voice',
          (AppLocalizations l) => l.voiceRecognitionLanguage,
          0.0,
        ),
        (
          '/settings/mcp/add/custom',
          (AppLocalizations l) => l.mcpSettingsAuth,
          300.0,
        ),
      ]) {
        testWidgets('$route at the foot of 390x844'
            '${keyboard > 0 ? ' over a ${keyboard.toInt()} px keyboard' : ''}'
            ': a list that fits below opens below, $locale', (tester) async {
          final c = await pumpApp(
            tester,
            size: const Size(390, 844),
            padding: const FakeViewPadding(top: 24, bottom: 48),
            locale: Locale(locale),
          );
          await go(tester, c, route);
          final label = name(
            await AppLocalizations.delegate.load(Locale(locale)),
          );
          final trigger = find.byWidgetPredicate(
            (widget) =>
                widget is MenuPickerField &&
                (widget.semanticLabel ?? widget.label) == label,
          );
          if (keyboard > 0) {
            await tester.showKeyboard(find.byType(TextField).first);
            tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
            await tester.pumpAndSettle();
          }
          await Scrollable.ensureVisible(tester.element(trigger), alignment: 1);
          await tester.pumpAndSettle();
          final field = tester.getRect(trigger);
          await tester.tap(trigger);
          await settle(tester);
          final list = tester.getRect(_list());
          final foot = 844 - math.max(48, keyboard);
          expect(list.top, moreOrLessEquals(field.bottom), reason: 'above');
          expect(_listScroll(tester).maxScrollExtent, 0);
          expect(list.bottom, lessThanOrEqualTo(foot - 8));
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 2));
        });
      }

      // An open keyboard is one of the edges too. A dialog takes its inset
      // out of the field's MediaQuery, so the provider dialog's Kind list
      // ran under a 160 px keyboard on a phone on its side (169-357, the
      // keyboard from 230); it keeps 8 px clear of it now.
      testWidgets('the provider dialog\'s Kind list keeps 8 px clear of a '
          '160 px keyboard at 844x390, $locale', (tester) async {
        final c = await pumpApp(
          tester,
          size: const Size(844, 390),
          padding: const FakeViewPadding(top: 24, right: threeButtonBar),
          locale: Locale(locale),
        );
        c.read(routerProvider).go('/settings/providers');
        await _frames(tester);
        final add = find.byKey(const Key('addLanguageProvider'));
        final page = tester
            .stateList<ScrollableState>(find.byType(Scrollable))
            .where((state) => state.position.axis == Axis.vertical)
            .first
            .position;
        while (add.evaluate().isEmpty && page.pixels < page.maxScrollExtent) {
          page.jumpTo(page.pixels + 100);
          await tester.pump();
        }
        await tester.ensureVisible(add);
        await _frames(tester);
        await tester.tap(add);
        await _frames(tester);
        await tester.showKeyboard(
          find
              .descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(TextField),
              )
              .first,
        );
        tester.view.viewInsets = const FakeViewPadding(bottom: 160);
        await _frames(tester);
        // Opened through the field's own tap handler: in this test the
        // dialog under the fake keyboard doesn't pass a tap down to it.
        tester
            .widget<InkWell>(
              find
                  .descendant(
                    of: find.byType(MenuPickerField<ProviderKind>),
                    matching: find.byType(InkWell),
                  )
                  .first,
            )
            .onTap!();
        await _frames(tester);
        final list = tester.getRect(_list());
        expect(list.top, greaterThanOrEqualTo(24 + 8));
        expect(list.bottom, lessThanOrEqualTo(390 - 160 - 8));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        // The page's on-device model lists retry their failed load (no
        // plugins here) with a growing back-off; let the retries run out.
        await tester.pump(const Duration(minutes: 1));
      });
    }
  });

  // APP-27.1 A: in an open options list, Page Down and Page Up move the
  // highlight by as many options as the list shows, Home and End to the
  // first and last option; Enter or Space then chooses it. Before, they did
  // nothing while it was open (round 82's fix of APP-27 line 1).
  for (final (size, padding, platform) in [
    (const Size(1024, 520), const FakeViewPadding(), TargetPlatform.linux),
    (
      const Size(844, 390),
      const FakeViewPadding(top: 24, right: threeButtonBar),
      TargetPlatform.android,
    ),
  ]) {
    for (final locale in ['en', 'zh']) {
      testWidgets('APP-27.1 A: page keys, Home and End move the highlight, '
          '${platform.name} $size $locale', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        try {
          final c = await pumpApp(
            tester,
            size: size,
            padding: padding,
            locale: Locale(locale),
            seed: (c) => c.read(providerRepoProvider).upsertModel(_effortModel),
          );
          await go(tester, c, '/chat');
          tester.widget<CapabilityBar>(find.byType(CapabilityBar)).onTap!();
          await settle(tester);
          final picker = find.byType(PanelDropdown<ReasoningEffort?>);
          await tester.ensureVisible(picker);
          await tester.pumpAndSettle();
          final panel = tester
              .state<ScrollableState>(
                find
                    .ancestor(of: picker, matching: find.byType(Scrollable))
                    .first,
              )
              .position;
          await tester.tap(picker);
          await settle(tester);
          final list = find.byKey(const ValueKey('panel-dropdown-list'));
          final bounds = tester.getRect(list);
          final offset = panel.pixels;
          final dropdown = tester.widget<PanelDropdown<ReasoningEffort?>>(
            picker,
          );
          final options = dropdown.options;
          final last = options.length - 1;
          final viewport = find.descendant(
            of: list,
            matching: find.byType(Scrollable),
          );
          final page = math.min(
            (tester.getRect(viewport).height / 48).floor(),
            options.length,
          );
          // As the card has it: five options show at 1024x520.
          if (size.width == 1024) expect(page, 5);
          expect(page, lessThan(options.length));
          final colors = Theme.of(tester.element(list)).colorScheme;

          /// The option drawn highlighted, which is not the chosen one.
          int? highlighted() {
            for (var i = 0; i < options.length; i++) {
              final row = find.descendant(
                of: find.byKey(ValueKey('panel-dropdown-option-$i')),
                matching: find.byType(Container),
              );
              final decoration =
                  tester.widget<Container>(row.first).decoration
                      as BoxDecoration?;
              if (decoration?.color == colors.surfaceContainerHighest) {
                return i;
              }
            }
            return null;
          }

          Future<void> press(LogicalKeyboardKey key, int expected) async {
            await tester.sendKeyEvent(key);
            await tester.pumpAndSettle();
            expect(list, findsOneWidget, reason: '${key.keyLabel} closed it');
            expect(
              highlighted(),
              expected,
              reason: '${key.keyLabel} left the highlight elsewhere',
            );
            // The list scrolls to keep it in view; nothing else moves.
            final row = tester.getRect(
              find.byKey(ValueKey('panel-dropdown-option-$expected')),
            );
            final shown = tester.getRect(viewport);
            expect(row.top, greaterThanOrEqualTo(shown.top - 0.01));
            expect(row.bottom, lessThanOrEqualTo(shown.bottom + 0.01));
            expect(panel.pixels, offset);
            expect(tester.getRect(list), bounds);
          }

          final from = options.indexOf(dropdown.value);
          expect(from, 0);
          await press(LogicalKeyboardKey.pageDown, from + page);
          await press(LogicalKeyboardKey.end, last);
          await press(LogicalKeyboardKey.pageUp, last - page);
          // Home goes to the chosen first option, which is drawn as chosen;
          // the next arrow shows where it went.
          await tester.sendKeyEvent(LogicalKeyboardKey.home);
          await tester.pumpAndSettle();
          expect(highlighted(), isNull);
          await press(LogicalKeyboardKey.arrowDown, 1);
          await press(LogicalKeyboardKey.pageDown, math.min(1 + page, last));
          // Nothing is chosen until Enter or Space.
          expect(
            tester.widget<PanelDropdown<ReasoningEffort?>>(picker).value,
            dropdown.value,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(list, findsNothing);
          expect(
            tester.widget<PanelDropdown<ReasoningEffort?>>(picker).value,
            options[math.min(1 + page, last)],
          );
          expect(tester.takeException(), isNull);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }

  // APP-27.2 A: the options bar and its folded button say collapsed, then
  // expanded while their dropdown is open, as the dropdown pills do. They
  // said neither.
  group('APP-27.2 A: the options button says collapsed / expanded', () {
    for (final locale in ['en', 'zh']) {
      for (final (route, models) in [
        ('/chat', SideModels.chat),
        ('/draw', SideModels.image),
      ]) {
        for (final (size, folded) in [
          (const Size(1200, 800), false),
          (const Size(390, 844), true),
        ]) {
          testWidgets('$route ${folded ? 'folded button' : 'bar'} $locale', (
            tester,
          ) async {
            final semantics = tester.ensureSemantics();
            try {
              final c = await pumpApp(
                tester,
                size: size,
                padding: const FakeViewPadding(),
                locale: Locale(locale),
                models: models,
              );
              await go(tester, c, route);
              final l10n = await AppLocalizations.delegate.load(Locale(locale));
              final button = folded
                  ? find.byType(FoldedCapabilityButton)
                  : find.byType(CapabilityBar);
              Tristate state() => _button(
                tester,
                l10n.chatModelSettings,
              ).flagsCollection.isExpanded;
              expect(state(), Tristate.isFalse);
              await tester.tap(button);
              await settle(tester);
              expect(state(), Tristate.isTrue);
              await tester.tap(button);
              await settle(tester);
              expect(state(), Tristate.isFalse);
              await tester.pumpWidget(const SizedBox());
              await tester.pump(const Duration(seconds: 2));
            } finally {
              semantics.dispose();
            }
          });
        }
      }

      for (final (size, folded) in [
        (const Size(1200, 800), false),
        (const Size(390, 844), true),
      ]) {
        testWidgets('Chat with no model reads as before, '
            '${folded ? 'folded button' : 'bar'} $locale', (tester) async {
          final semantics = tester.ensureSemantics();
          try {
            final c = await pumpApp(
              tester,
              size: size,
              padding: const FakeViewPadding(),
              locale: Locale(locale),
              models: SideModels.none,
            );
            await go(tester, c, '/chat');
            final l10n = await AppLocalizations.delegate.load(Locale(locale));
            final data = _button(
              tester,
              folded ? l10n.agentChoose : l10n.agentNone,
            );
            expect(data.flagsCollection.isExpanded, Tristate.none);
            await tester.pumpWidget(const SizedBox());
            await tester.pump(const Duration(seconds: 2));
          } finally {
            semantics.dispose();
          }
        });
      }
    }
  });

  // APP-27.2 A in the Workshop, as workshop_options_bar_test.dart sets it up.
  group('APP-27.2 A: the Workshop\'s options button', () {
    late AppDatabase db;
    late ProviderContainer container;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      final repo = container.read(providerRepoProvider);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'm',
          displayName: 'Model',
          caps: ent.ModelCapabilities(
            tools: true,
            acceptsTemperature: true,
            acceptsReasoningEffort: true,
          ),
        ),
      );
      await container.read(providersControllerProvider.future);
      await container.read(agentRegistryProvider.future);
      final optionsLoaded = Completer<void>();
      final subscription = container.listen(workshopControllerProvider, (
        previous,
        next,
      ) {
        if (previous != null &&
            !identical(previous.options, next.options) &&
            !optionsLoaded.isCompleted) {
          optionsLoaded.complete();
        }
      });
      container
          .read(workshopControllerProvider.notifier)
          .start(preferredModel: 'p/m');
      await optionsLoaded.future.timeout(const Duration(seconds: 5));
      subscription.close();
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    for (final locale in ['en', 'zh']) {
      for (final compact in [false, true]) {
        testWidgets('${compact ? 'folded button' : 'bar'} $locale', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          try {
            tester.view.physicalSize = const Size(1200, 800);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            await tester.pumpWidget(
              l10nProviderHost(
                container,
                Scaffold(
                  appBar: AppBar(
                    title: WorkshopOptionsBar(
                      showReasoning: false,
                      onShowReasoningChanged: (_) {},
                      compact: compact,
                    ),
                  ),
                ),
                locale: Locale(locale),
                theme: l10nTheme(),
              ),
            );
            await tester.pumpAndSettle();
            final l10n = await AppLocalizations.delegate.load(Locale(locale));
            final button = compact
                ? find.byType(FoldedCapabilityButton)
                : find.byType(CapabilityBar);
            Tristate state() => _button(
              tester,
              l10n.chatModelSettings,
            ).flagsCollection.isExpanded;
            expect(state(), Tristate.isFalse);
            await tester.tap(button);
            await tester.pumpAndSettle();
            expect(state(), Tristate.isTrue);
            await tester.tap(button);
            await tester.pumpAndSettle();
            expect(state(), Tristate.isFalse);
          } finally {
            semantics.dispose();
          }
        });
      }
    }
  });
}
