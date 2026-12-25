import 'package:buddy/data/db/database.dart' hide Agent;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

class _Catalog extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}

class _Held extends MockCurrencyController {
  @override
  FxState build() => const FxState(
    phase: FxPhase.done,
    result: FxResult(
      from: 'USD',
      to: 'EUR',
      amount: 1,
      converted: 1.2,
      rate: 1.2,
    ),
  );
  @override
  Future<void> convert({
    required double amount,
    required String from,
    required String to,
    bool force = false,
  }) async {}
  void hold() => state = FxState(phase: FxPhase.working, result: state.result);
}

class _Notes extends ScribeController {
  _Notes({this.output = false});
  final bool output;
  @override
  ScribeState build() => ScribeState(
    entries: [
      ScribeEntry(
        id: 'one',
        title: 'Meeting notes',
        expanded: output,
        mode: ScribeMode.format,
        input: 'hello',
        output: output ? 'Result text.' : '',
        phase: ScribePhase.done,
      ),
      if (!output)
        const ScribeEntry(id: 'two', title: 'Travel plans', expanded: false),
    ],
  );
}

class _Answer extends DictionaryController {
  @override
  DictState build() => const DictState(
    phase: DictPhase.done,
    word: 'hello',
    markdown: 'Result text.',
  );
}

class _Agents extends AgentsNotifier {
  @override
  Future<List<Agent>> build() async => const [
    Agent(
      id: 'one',
      name: 'Tutor',
      surface: AgentSurface.chat,
      description: 'A helpful tutor',
    ),
  ];
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  for (final lang in ['en', 'zh']) {
    testWidgets(
      'TOOLS-42.4 $lang held FX request speaks loading instead of stale figures',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final held = _Held();
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            currencyCatalogProvider.overrideWith(_Catalog.new),
            currencyControllerProvider.overrideWith(() => held),
            fxHistoryControllerProvider.overrideWith(
              MockFxHistoryController.new,
            ),
          ],
        );
        addTearDown(container.dispose);
        addTearDown(db.close);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const ConvertScreen(),
            locale: Locale(lang),
            theme: l10nTheme(),
          ),
        );
        await tester.runAsync(() async {
          await pumpEventQueue();
        });
        await tester.pump();
        final handle = tester.ensureSemantics();
        held.hold();
        await tester.pump();
        final loading = lang == 'zh' ? '加载中…' : 'Loading…';
        final finder = find.bySemanticsLabel(loading);
        expect(finder, findsOneWidget);
        var root = tester.getSemantics(finder);
        while (root.parent != null) {
          root = root.parent!;
        }
        final labels = <String>[];
        bool collect(SemanticsNode node) {
          labels.add(node.label);
          node.visitChildren(collect);
          return true;
        }

        collect(root);
        expect(labels.join(' '), isNot(contains('1.2 EUR')));
        expect(labels.join(' '), isNot(contains('1 USD =')));
        handle.dispose();
        await tester.pumpWidget(const SizedBox());
      },
    );
    testWidgets('XC-61.10 $lang note tooltips name two distinct notes', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          scribeControllerProvider.overrideWith(_Notes.new),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(db.close);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const ScribeScreen(),
          locale: Locale(lang),
          theme: l10nTheme(),
        ),
      );
      await tester.pump();
      for (final title in ['Meeting notes', 'Travel plans']) {
        expect(
          findTooltip('${lang == 'zh' ? '重命名' : 'Rename'} $title'),
          findsOneWidget,
        );
        expect(
          findTooltip('${lang == 'zh' ? '删除' : 'Delete'} $title'),
          findsOneWidget,
        );
      }
      await tester.pumpWidget(const SizedBox());
    });
    for (final width in [390.0, 1280.0]) {
      testWidgets(
        'TOOLS-42.15 $lang $width answer lower inset matches Scribe plus border',
        (tester) async {
          tester.view.physicalSize = Size(width, 1200);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              scribeControllerProvider.overrideWith(() => _Notes(output: true)),
              dictionaryControllerProvider.overrideWith(_Answer.new),
            ],
          );
          addTearDown(container.dispose);
          addTearDown(db.close);
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              const ScribeScreen(),
              locale: Locale(lang),
              theme: l10nTheme(),
            ),
          );
          await tester.pump();
          final scribe = find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_ScribeCard',
          );
          final scribeGap =
              tester.getRect(scribe).bottom -
              tester.getRect(find.byType(MessageActions)).bottom;
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              const DictionaryScreen(),
              locale: Locale(lang),
              theme: l10nTheme(),
            ),
          );
          await tester.pump();
          final answer = find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_MarkdownCard',
          );
          final answerGap =
              tester.getRect(answer).bottom -
              tester.getRect(find.byType(MessageActions)).bottom;
          expect(answerGap, closeTo(scribeGap + 1, 0.1));
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }
  for (final left in [false, true]) {
    testWidgets(
      'XC-61.3 Agents side bar on ${left ? 'left' : 'right'} rows follow search edge',
      (tester) async {
        tester.view.physicalSize = const Size(844, 390);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = FakeViewPadding(
          left: left ? 48 : 0,
          right: left ? 0 : 48,
        );
        tester.view.viewPadding = tester.view.padding;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            agentsProvider.overrideWith(_Agents.new),
          ],
        );
        addTearDown(container.dispose);
        addTearDown(db.close);
        await tester.pumpWidget(
          l10nProviderHost(container, const AgentsScreen(), theme: l10nTheme()),
        );
        await tester.pumpAndSettle();
        final field = tester.getRect(find.byType(TextField));
        final remove = tester.getRect(
          find.ancestor(
            // The row's last button: its ⋮ since MENU-1 A (owner,
            // 2026-11-19), Delete before.
            of: findTooltip('More actions for Tutor'),
            matching: find.byType(IconButton),
          ),
        );
        expect(remove.right, closeTo(field.right, 0.1));
        final tile = tester.getRect(find.byType(ListTile).first);
        expect(tile.left + 16, closeTo(field.left, 0.1));
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
