import 'dart:collection';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_install_failure.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/side_app.dart';
import 'support/tooltip_finder.dart';

List<SemanticsNode> nodes(WidgetTester tester) {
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

class EntryTracker {
  final created = HashSet<Object>.identity();
  final disposed = HashSet<Object>.identity();
  void call(ObjectEvent event) {
    if (event is ObjectCreated && event.object is OverlayEntry) {
      created.add(event.object);
    }
    if (event is ObjectDisposed) disposed.add(event.object);
  }

  void expectDisposed() {
    expect(created, isNotEmpty);
    expect(created.difference(disposed), isEmpty);
  }
}

PanelDropdown<String> panel({ValueChanged<String>? onSelected}) =>
    PanelDropdown(
      value: 'Alpha',
      options: const ['Alpha', 'Beta', 'Gamma'],
      label: (v) => v,
      onSelected: onSelected ?? (_) {},
      width: 240,
      groupId: 'r80',
      semanticLabel: 'Effort',
    );

void main() {
  test('DOC-V08 Chinese guides keep the established terms', () {
    for (final path in [
      'providers.md',
      'tools/draw.md',
      'tools/translate.md',
      'tools/chat.md',
      'settings/index.md',
    ]) {
      final text = File('website/content/zh/$path').readAsStringSync();
      expect(text, isNot(matches(r'端点|轻点|完成 token|思考 token')), reason: path);
    }
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    test(
      'REG-291.17 unrelated file errors keep the general message ${locale.languageCode}',
      () async {
        final l10n = await AppLocalizations.delegate.load(locale);
        for (final code in [1, 5, 13, 28, 30, 112, 122]) {
          expect(
            describeError(
              l10n,
              FileSystemException('read failed', '/private', OSError('', code)),
              context: ErrorContext.tool,
            ),
            l10n.errorGeneral,
          );
        }
      },
    );
    test(
      'SPEECH-39.3 install codes follow their platform ${locale.languageCode}',
      () async {
        final l10n = await AppLocalizations.delegate.load(locale);
        for (final os in ['linux', 'android', 'macos', 'ios', 'windows']) {
          final full = os == 'windows'
              ? [112, 39]
              : os == 'linux' || os == 'android'
              ? [28, 122]
              : [28, 69];
          final denied = os == 'windows' ? [5, 19] : [1, 13, 30];
          final unknown = os == 'windows'
              ? [13, 28, 30]
              : os == 'linux' || os == 'android'
              ? [5, 69, 112]
              : [5, 112, 122];
          for (final pair in [
            (full, l10n.errorStorageFull),
            (denied, l10n.errorStorageNotWritable),
            (unknown, l10n.errorGeneral),
          ]) {
            for (final code in pair.$1) {
              expect(
                describeError(
                  l10n,
                  ModelInstallFailure(
                    FileSystemException('', '/private', OSError('', code)),
                    operatingSystem: os,
                  ),
                  context: ErrorContext.tool,
                ),
                pair.$2,
                reason: '$os/$code',
              );
            }
          }
        }
      },
    );
    testWidgets(
      'APP-23 custom button owns its state and list name ${locale.languageCode}',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final l10n = await AppLocalizations.delegate.load(locale);
        await tester.pumpWidget(
          l10nHost(
            Scaffold(
              body: Column(
                children: [
                  MenuPickerField<String>.custom(
                    value: 'English',
                    items: const ['English', 'Chinese'],
                    itemLabel: (v) => v,
                    width: 220,
                    semanticLabel: l10n.voiceRecognitionLanguage,
                    onSelected: (_) {},
                    triggerBuilder: (_, open) => IconButton(
                      tooltip: l10n.voiceRecognitionLanguage,
                      onPressed: open,
                      icon: const Icon(Icons.language),
                    ),
                  ),
                  const TextField(),
                ],
              ),
            ),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        final stateNodes = nodes(tester)
            .where(
              (n) =>
                  n.getSemanticsData().flagsCollection.isExpanded !=
                  Tristate.none,
            )
            .toList();
        expect(stateNodes, hasLength(1));
        expect(
          stateNodes.single.getSemanticsData().tooltip,
          l10n.voiceRecognitionLanguage,
        );
        expect(stateNodes.single.rect.size, const Size(48, 48));
        await tester.tap(findTooltip(l10n.voiceRecognitionLanguage));
        await tester.pumpAndSettle();
        expect(
          nodes(tester).where(
            (n) =>
                n.getSemanticsData().flagsCollection.namesRoute &&
                n.label == l10n.voiceRecognitionLanguage,
          ),
          hasLength(1),
        );
        semantics.dispose();
      },
    );
  }

  testWidgets('APP-26.1 Tab and Shift Tab stay in the open panel list', (
    tester,
  ) async {
    var hiddenToggles = 0;
    var selections = 0;
    await tester.pumpWidget(
      l10nHost(
        Scaffold(
          body: Column(
            children: [
              panel(onSelected: (_) => selections++),
              TextButton(
                onPressed: () => hiddenToggles++,
                child: const Text('Hidden'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byType(PanelDropdown<String>));
    await tester.pumpAndSettle();
    final focus = FocusManager.instance.primaryFocus;
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(focus));
    }
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(focus));
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(hiddenToggles, 0);
    expect(selections, 1);
  });

  for (final picker in [true, false]) {
    testWidgets(
      'APP-26.3 REG-291.18 each ${picker ? 'picker' : 'panel'} entry is disposed',
      (tester) async {
        final tracker = EntryTracker();
        FlutterMemoryAllocations.instance.addListener(tracker.call);
        addTearDown(
          () => FlutterMemoryAllocations.instance.removeListener(tracker.call),
        );
        final child = picker
            ? MenuPickerField<String>.pill(
                value: 'Alpha',
                items: const ['Alpha', 'Beta', 'Gamma'],
                itemLabel: (v) => v,
                onChanged: (_) {},
                width: 200,
              )
            : panel();
        await tester.pumpWidget(l10nHost(Scaffold(body: Center(child: child))));
        for (var i = 0; i < 5; i++) {
          await tester.tap(find.byWidget(child));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Gamma'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byWidget(child));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        tracker.expectDisposed();
      },
    );
  }

  testWidgets('APP-26.3 navigation flights dispose their entries', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tracker = EntryTracker();
    FlutterMemoryAllocations.instance.addListener(tracker.call);
    addTearDown(
      () => FlutterMemoryAllocations.instance.removeListener(tracker.call),
    );
    await tester.pumpWidget(
      l10nProviderHost(c, const NavigationSettingsScreen()),
    );
    await tester.pumpAndSettle();
    expect(find.byType(NavRailButton), findsWidgets);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('bar_draw')),
        matching: find.byIcon(AppIcons.navTakeOffBar),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    tracker.expectDisposed();
  });

  testWidgets('REG-291.9 one Undo tap works above an already open list', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final c = await pumpApp(
      tester,
      size: const Size(1200, 800),
      padding: const FakeViewPadding(top: 24),
      seed: (c) async {
        await c
            .read(providerRepoProvider)
            .upsertModel(
              const ent.Model(
                id: 'm1',
                providerId: 'p1',
                apiName: 'test',
                displayName: 'Test',
                caps: ent.ModelCapabilities(acceptsReasoningEffort: true),
                tagIds: [],
              ),
            );
      },
    );
    await go(tester, c, '/');
    var undone = 0;
    c
        .read(notificationServiceProvider.notifier)
        .flashUndo('Chat deleted', onUndo: () => undone++);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester.widget<CapabilityBar>(find.byType(CapabilityBar).first).onTap!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byWidgetPredicate((w) => w is PanelDropdown).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Undo').hitTestable(), findsOneWidget);
    expect(nodes(tester).any((n) => n.label.contains('Undo')), isTrue);
    await tester.tap(find.text('Undo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(undone, 1);
    await tester.pump(const Duration(seconds: 10));
    handle.dispose();
  });
}
