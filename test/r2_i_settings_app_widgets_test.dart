import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  testWidgets('picker arrows move focus before Enter selects', (tester) async {
    String? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 200,
            child: MenuPickerField<String>.field(
              label: 'Kind',
              value: 'b',
              items: const ['a', 'b', 'c'],
              itemLabel: (item) => item,
              onChanged: (item) => chosen = item,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(chosen, 'a');
  });
  testWidgets('picker Up moves focus to the previous row', (tester) async {
    String? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 200,
            child: MenuPickerField<String>.field(
              label: 'Kind',
              value: 'b',
              items: const ['a', 'b', 'c'],
              itemLabel: (item) => item,
              onChanged: (item) => chosen = item,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(chosen, 'a');
  });
  testWidgets('Browse hides raw failures and offers provider editing', (
    tester,
  ) async {
    var edited = false;
    await tester.pumpWidget(
      l10nHost(
        SizedBox(
          height: 400,
          child: BrowseModelsDialog(
            provider: const ent.Provider(
              id: 'p',
              name: 'Provider',
              kind: ProviderKind.openai,
              baseUrl: 'https://example.com',
              keyRef: 'p.key',
            ),
            existing: const {},
            fetch: (_) async => throw StateError('private transport details'),
            onAdd: (_) async {},
            onEdit: () async => edited = true,
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('private transport details'), findsNothing);
    expect(find.text('Edit'), findsOneWidget);
    await tester.tap(find.text('Edit'));
    expect(edited, isTrue);
  });
  for (final escape in [false, true]) {
    testWidgets(
      'picker closes on ${escape ? 'Escape' : 'Back'} without closing dialog',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                return TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => AlertDialog(
                      content: MenuPickerField<String>.field(
                        label: 'Kind',
                        value: 'b',
                        items: const ['a', 'b', 'c'],
                        itemLabel: (item) => item,
                        onChanged: (_) {},
                      ),
                    ),
                  ),
                  child: const Text('Open'),
                );
              },
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('b'));
        await tester.pumpAndSettle();

        if (escape) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await tester.binding.handlePopRoute();
        }
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.byType(CompositedTransformFollower), findsNothing);
      },
    );
  }
  testWidgets('picker focuses and marks the selected row on opening', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              child: MenuPickerField<String>.field(
                label: 'Kind',
                value: 'b',
                items: const ['a', 'b'],
                itemLabel: (item) => item,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.check), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(CompositedTransformFollower), findsNothing);
  });
  testWidgets('Browse shows provider failure and Retry reloads the list', (
    tester,
  ) async {
    var attempts = 0;
    await tester.pumpWidget(
      l10nHost(
        SizedBox(
          height: 400,
          child: BrowseModelsDialog(
            provider: const ent.Provider(
              id: 'p',
              name: 'Provider',
              kind: ProviderKind.openai,
              baseUrl: 'https://example.com',
              keyRef: 'p.key',
            ),
            existing: const {},
            fetch: (_) async {
              attempts++;
              if (attempts == 1) {
                throw const LlmError(
                  LlmErrorKind.authInvalid,
                  'Expired credential',
                );
              }
              return ['model-a'];
            },
            onAdd: (_) async {},
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Expired credential'), findsNothing);
    expect(
      find.text(
        'The provider rejected your API key. Check it in Settings → '
        'Providers & models.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.text('model-a'), findsOneWidget);
  });
}
