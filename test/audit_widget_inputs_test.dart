import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/growing_input_field.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  testWidgets(
    'EditableTextState survives when the first character enables sending',
    (tester) async {
      final input = TextEditingController();
      addTearDown(input.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: ValueListenableBuilder<TextEditingValue>(
              valueListenable: input,
              builder: (_, value, _) => GrowingInputField(
                controller: input,
                onSubmitted: value.text.isEmpty ? null : (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final before = tester.state<EditableTextState>(find.byType(EditableText));

      await tester.enterText(find.byType(TextField), 'a');
      await tester.pump();

      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(before),
      );
    },
  );

  testWidgets(
    'pill popup selected and unselected labels have the same centre',
    (tester) async {
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: Center(
              child: MenuPickerField<String>.pill(
                value: 'a',
                items: const ['a', 'b'],
                itemLabel: (value) => 'Item $value',
                onChanged: (_) {},
                width: 200,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Item a'));
      await tester.pumpAndSettle();
      final selected = find.descendant(
        of: find.byType(CompositedTransformFollower),
        matching: find.text('Item a'),
      );

      expect(
        tester.getCenter(selected).dx,
        tester.getCenter(find.text('Item b')).dx,
      );
    },
  );

  testWidgets(
    'model pill and capability cell heights match at 1.5 text scale',
    (tester) async {
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: const Scaffold(
              body: Row(
                children: [
                  SizedBox(
                    width: 180,
                    child: ScrollableModelBar(label: 'Model', onTap: null),
                  ),
                  CapabilityBar(
                    cells: [
                      CapCell(
                        icon: Icons.star,
                        tooltip: 'Capability',
                        status: CapDot(true),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final model = find.descendant(
        of: find.byType(ScrollableModelBar),
        matching: find.byType(InkWell),
      );
      final cell = find
          .descendant(
            of: findTooltip('Capability'),
            matching: find.byType(Container),
          )
          .first;

      expect(tester.getSize(cell).height + 4, tester.getSize(model).height);
    },
  );

  testWidgets('header declares and provides the scaled pill height', (
    tester,
  ) async {
    const line = ToolHeaderBars(
      themeFontSize: 12.8,
      textScaler: TextScaler.linear(1.5),
      configBar: SizedBox.shrink(),
      modelBar: ScrollableModelBar(label: 'Model', onTap: null),
    );
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const MediaQuery(
          data: MediaQueryData(
            size: Size(800, 600),
            textScaler: TextScaler.linear(1.5),
          ),
          child: Scaffold(appBar: null, body: line),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byType(ScrollableModelBar)).height,
      closeTo(48, 0.01),
    );
    expect(
      tester.getSize(find.byType(ToolHeaderBars)).height,
      line.preferredSize.height,
    );
  });

  testWidgets(
    'text translation retains partial output alongside a stream error',
    (tester) async {
      final ctl = container.read(translateControllerProvider.notifier);
      await tester.runAsync(() async => pumpEventQueue());
      ctl.state = ctl.state.copyWith(
        entries: const [
          TranslationEntry(
            id: 'partial',
            source: 'Source',
            translation: 'Partial translation',
            phase: TranslatePhase.error,
            error: 'Stream failed',
          ),
        ],
      );
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.text('Stream failed'), findsOneWidget);
      expect(find.text('Partial translation'), findsOneWidget);
    },
  );

  testWidgets('unit result follows the formula without a Copy button band', (
    tester,
  ) async {
    await tester.pumpWidget(l10nProviderHost(container, const ConvertScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Units'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '2');
    await tester.pumpAndSettle();
    final formula = find.byWidgetPredicate(
      (w) => w is Text && (w.data?.endsWith(' =') ?? false),
    );
    expect(formula, findsOneWidget);
    final result = find.byWidgetPredicate(
      (w) =>
          w is Text &&
          w.style?.fontWeight == FontWeight.w700 &&
          (w.style?.fontSize ?? 0) > 25,
    );
    expect(result, findsOneWidget);

    expect(
      tester.getRect(result).top - tester.getRect(formula).bottom,
      AppSpacing.xs,
    );
  });
}
