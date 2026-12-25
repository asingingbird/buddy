import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_card_bars.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [TranslationEntry(id: 'text', source: 'Hello')],
  );
}

void main() {
  // The layer rule (DESIGN.md §4): the list's header keeps the room at its
  // top, so its first card is 16 px under the language pickers.
  testWidgets('the shared Translate list starts 16 px under the pickers', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        translateControllerProvider.overrideWith(_Translate.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pumpAndSettle();
    void checkInset() {
      final lists = tester.widgetList<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      expect(lists, isNotEmpty);
      for (final list in lists) {
        // Its foot 16 px under the +'s drawn disc, whose 48 px target
        // takes the rest (owner, 2026-11-28, XC-72.2 A).
        expect(
          list.padding,
          const EdgeInsets.fromLTRB(
            AppSpacing.md,
            0,
            AppSpacing.md,
            AppSpacing.md - kCardListAddTargetInset,
          ),
        );
      }
      final pills = find.byWidgetPredicate(
        (widget) => widget is MenuPickerField,
      );
      expect(pills, findsNWidgets(2));
      final card = find.byKey(const ValueKey('text'));
      expect(
        tester.getTopLeft(card).dy - tester.getBottomLeft(pills.first).dy,
        AppSpacing.md,
      );
    }

    checkInset();
    expect(find.byType(TabBar), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
