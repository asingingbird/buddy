import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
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

  for (final size in [const Size(1200, 800), const Size(390, 480)]) {
    testWidgets('seven-option Workshop list uses window space at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await container
          .read(providerRepoProvider)
          .upsertModel(
            ent.Model(
              id: 'm',
              providerId: 'p',
              apiName: 'six-level-model',
              displayName: 'Six-level model',
              caps: ent.ModelCapabilities(
                acceptsReasoningEffort: true,
                supportedReasoningLevels: ReasoningEffort.values
                    .map((value) => value.name)
                    .toList(),
              ),
            ),
          );
      container.invalidate(providersControllerProvider);
      await container.read(providersControllerProvider.future);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            appBar: AppBar(
              title: WorkshopOptionsBar(
                showReasoning: false,
                onShowReasoningChanged: (_) {},
              ),
            ),
          ),
          theme: l10nTheme(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
      final panel = tester.getRect(find.byType(Slider));
      final picker = find.byType(PanelDropdown<ReasoningEffort?>);
      expect(
        tester.widget<PanelDropdown<ReasoningEffort?>>(picker).options,
        hasLength(7),
      );
      await tester.tap(picker);
      await tester.pumpAndSettle();
      final list = find.byKey(const ValueKey('panel-dropdown-list'));
      final rect = tester.getRect(list);
      expect(rect.left, greaterThanOrEqualTo(8));
      expect(rect.right, lessThanOrEqualTo(size.width - 8));
      expect(rect.top, greaterThanOrEqualTo(8));
      expect(rect.bottom, lessThanOrEqualTo(size.height - 8));
      final scroll = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      if (size.height == 800) {
        expect(rect.bottom, greaterThan(panel.bottom));
        for (var i = 0; i < 7; i++) {
          final row = tester.getRect(
            find.byKey(ValueKey('panel-dropdown-option-$i')),
          );
          expect(row.height, 48);
          expect(row.top, greaterThanOrEqualTo(rect.top));
          expect(row.bottom, lessThanOrEqualTo(rect.bottom));
        }
        if (scroll.evaluate().isNotEmpty) {
          expect(
            tester.state<ScrollableState>(scroll).position.maxScrollExtent,
            0,
          );
        }
      } else {
        expect(
          tester.state<ScrollableState>(scroll).position.maxScrollExtent,
          greaterThan(0),
        );
        await tester.drag(list, const Offset(0, -336));
        await tester.pumpAndSettle();
      }
      final last = find.byKey(const ValueKey('panel-dropdown-option-6'));
      expect(last.hitTestable(), findsOneWidget);
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(
        container.read(workshopControllerProvider).options.reasoningEffort,
        ReasoningEffort.max,
      );
      final style = tester.widget<MenuAnchor>(find.byType(MenuAnchor)).style!;
      expect(style.elevation!.resolve({}), 0);
      expect(
        (style.shape!.resolve({})! as RoundedRectangleBorder).side.width,
        1,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('outside taps dismiss only the list and absorb actions', (
    tester,
  ) async {
    // 600 px tall, so the effort list opens upward, clear of the Show
    // reasoning switch the first outside tap lands on.
    tester.view.physicalSize = const Size(1200, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var pageActions = 0;
    var panelActions = 0;
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          body: Stack(
            children: [
              // At the top, as in the Workshop's top bar: under a bar at the
              // window's foot the dropdown has only its 120 px least height
              // (AGT-44.1 A).
              Align(
                alignment: Alignment.topLeft,
                child: WorkshopOptionsBar(
                  showReasoning: false,
                  onShowReasoningChanged: (_) => panelActions++,
                ),
              ),
              Align(
                alignment: Alignment.bottomRight,
                child: TextButton(
                  onPressed: () => pageActions++,
                  child: const Text('Page action'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CapabilityBar));
    await tester.pumpAndSettle();
    final anchor = tester.widget<MenuAnchor>(find.byType(MenuAnchor));
    final picker = find.byType(PanelDropdown<ReasoningEffort?>);
    final list = find.byKey(const ValueKey('panel-dropdown-list'));
    await tester.tap(picker);
    await tester.pumpAndSettle();
    final togglePoint = tester.getCenter(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppSwitch &&
            widget.label ==
                lookupAppLocalizations(const Locale('en')).chatShowReasoning,
      ),
    );
    // Outside the open list, so the tap tests a panel control, not a row.
    expect(tester.getRect(list).contains(togglePoint), isFalse);
    final effortBefore = container
        .read(workshopControllerProvider)
        .options
        .reasoningEffort;
    await tester.tapAt(togglePoint);
    await tester.pumpAndSettle();
    expect(list, findsNothing);
    expect(anchor.controller!.isOpen, isTrue);
    expect(panelActions, 0);
    expect(
      container.read(workshopControllerProvider).options.reasoningEffort,
      effortBefore,
    );
    await tester.tap(picker);
    await tester.pumpAndSettle();
    final pagePoint = tester.getCenter(find.text('Page action'));
    await tester.tapAt(pagePoint);
    await tester.pumpAndSettle();
    expect(list, findsNothing);
    expect(anchor.controller!.isOpen, isTrue);
    expect(pageActions, 0);
    await tester.tapAt(pagePoint);
    await tester.pumpAndSettle();
    expect(anchor.controller!.isOpen, isFalse);
    // With the list closed, preserve the panel's normal outside-tap behaviour.
    expect(pageActions, 1);
    await tester.tap(find.byType(CapabilityBar));
    await tester.pumpAndSettle();
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(list, findsNothing);
    expect(anchor.controller!.isOpen, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'effort selection calls Workshop controller and keeps panel open',
    (tester) async {
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          WorkshopOptionsBar(
            showReasoning: false,
            onShowReasoningChanged: (_) {},
          ),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
      final picker = find.byType(PanelDropdown<ReasoningEffort?>);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Low'));
      await tester.pumpAndSettle();
      expect(
        container.read(workshopControllerProvider).options.reasoningEffort,
        ReasoningEffort.low,
      );
      expect(
        tester.widget<MenuAnchor>(find.byType(MenuAnchor)).controller!.isOpen,
        isTrue,
      );
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('panel-dropdown-option-0')));
      await tester.pumpAndSettle();
      expect(
        container.read(workshopControllerProvider).options.reasoningEffort,
        isNull,
      );
      expect(picker, findsOneWidget);
    },
  );

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final width in [390.0, 860.0]) {
      for (final alignment in [
        Alignment.centerLeft,
        Alignment.center,
        Alignment.centerRight,
      ]) {
        testWidgets(
          'Workshop pill centers dropdown with 8px clamp $locale/$width/$alignment',
          (tester) async {
            tester.view.physicalSize = Size(width, 1000);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            var showReasoning = false;
            final changes = <bool>[];
            await tester.pumpWidget(
              l10nProviderHost(
                container,
                StatefulBuilder(
                  builder: (context, setState) => Align(
                    alignment: alignment,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: WorkshopOptionsBar(
                        showReasoning: showReasoning,
                        onShowReasoningChanged: (value) {
                          changes.add(value);
                          setState(() => showReasoning = value);
                        },
                      ),
                    ),
                  ),
                ),
                locale: locale,
                theme: l10nTheme(),
                scaffold: true,
              ),
            );
            await tester.pumpAndSettle();
            final l10n = lookupAppLocalizations(locale);
            final bar = find.byType(CapabilityBar);
            // Agent, Skills and MCP servers (shown with none added, owner,
            // 2026-11-16), effort, temperature, web.
            expect(tester.widget<CapabilityBar>(bar).cells, hasLength(6));
            expect(findTooltip(l10n.chatKeepContext), findsNothing);
            final barRect = tester.getRect(bar);
            await tester.tap(bar);
            await tester.pumpAndSettle();
            final anchor = tester.widget<MenuAnchor>(find.byType(MenuAnchor));
            final popup = find.byWidget(anchor.menuChildren.single);
            final popupRect = tester.getRect(popup);
            expect(popupRect.width, 320);
            expect(
              popupRect.left,
              closeTo(
                (barRect.center.dx - popupRect.width / 2).clamp(
                  8.0,
                  width - 8 - popupRect.width,
                ),
                1,
              ),
            );
            expect(popupRect.left, greaterThanOrEqualTo(8));
            expect(popupRect.right, lessThanOrEqualTo(width - 8));
            expect(find.text(l10n.chatKeepContext), findsNothing);
            final toggle = find.byWidgetPredicate(
              (widget) =>
                  widget is AppSwitch && widget.label == l10n.chatShowReasoning,
            );
            expect(toggle, findsOneWidget);
            expect(tester.widget<AppSwitch>(toggle).value, isFalse);
            final before = container.read(workshopControllerProvider).options;
            await tester.tap(toggle);
            await tester.pumpAndSettle();
            expect(changes, [true]);
            expect(showReasoning, isTrue);
            expect(tester.widget<AppSwitch>(toggle).value, isTrue);
            expect(
              container.read(workshopControllerProvider).options,
              same(before),
            );
            await tester.tap(toggle);
            await tester.pumpAndSettle();
            expect(changes, [true, false]);
            expect(showReasoning, isFalse);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
}
