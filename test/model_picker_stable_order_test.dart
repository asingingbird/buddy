import 'package:buddy/core/stable_sort.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

const _count = 40;

String _name(int i) => 'Model ${i.toString().padLeft(2, '0')}';

/// One provider with 40 models, as an OpenRouter provider easily brings,
/// all tagged Coding, Model 05 the only one used. Their ids give no age,
/// as an on-device model's catalog name doesn't, so Recently added has
/// only ties to order too.
class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    providers: const [
      ent.Provider(
        id: 'p',
        name: 'OpenRouter',
        kind: ProviderKind.openai,
        baseUrl: 'https://openrouter.example.test/v1',
        keyRef: 'k',
      ),
    ],
    tags: const [ent.Tag(id: 't', label: 'Coding', colorValue: 0xFF34C759)],
    models: [
      for (var i = 0; i < _count; i++)
        ent.Model(
          id: 'm${i.toString().padLeft(2, '0')}',
          providerId: 'p',
          apiName: 'model-${i.toString().padLeft(2, '0')}',
          displayName: _name(i),
          tagIds: const ['t'],
          lastUsedAt: i == 5 ? 100 : 0,
        ),
    ],
  );
}

/// XC-73.9 A (owner, 2026-11-30): the model picker lists the models used,
/// most recent first, then every model not used yet in the order
/// Providers & models lists them, in its main list, By provider, By tag,
/// Recently added and among equal search scores. Its sort was Dart's
/// List.sort, which past 33 items is a quicksort that moves some ties:
/// with 40 models Model 13 came second and Model 00 fourteenth.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final used = [
    _name(5),
    for (var i = 0; i < _count; i++) ?(i == 5 ? null : _name(i)),
  ];
  final added = [for (var i = 0; i < _count; i++) _name(i)];

  Future<void> open(WidgetTester tester) async {
    // Tall enough for every row to be built.
    tester.view.physicalSize = const Size(390, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [providersControllerProvider.overrideWith(_Models.new)],
    );
    addTearDown(c.dispose);
    await c.read(providersControllerProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: l10nHost(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppPickerSheet<void>(
                context: context,
                builder: (_) =>
                    ModelPickerSheet(currentRef: '', onSelected: (_) {}),
              ),
              child: const Text('open'),
            ),
          ),
          scaffold: true,
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  /// The models' names as listed, top to bottom.
  List<String> listed() {
    final rows = find.byWidgetPredicate(
      (w) => w is Text && RegExp(r'^Model \d\d$').hasMatch(w.data ?? ''),
    );
    final found = [
      for (final e in rows.evaluate())
        (
          (e.widget as Text).data!,
          (e.renderObject! as RenderBox).localToGlobal(Offset.zero),
        ),
    ]..sort((a, b) => a.$2.dy.compareTo(b.$2.dy));
    return [for (final (name, _) in found) name];
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  testWidgets('the main list: the used model, then the rest as added', (
    tester,
  ) async {
    await open(tester);
    expect(listed(), used);
  });

  testWidgets('By provider lists them so too', (tester) async {
    await open(tester);
    await tap(tester, l10n.modelGroupByProvider);
    await tap(tester, 'OpenRouter');
    expect(listed(), used);
  });

  testWidgets('By tag lists them so too', (tester) async {
    await open(tester);
    await tap(tester, l10n.modelGroupByTag);
    await tap(tester, 'Coding');
    expect(listed(), used);
  });

  testWidgets('Recently added keeps models of no known age as listed', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, l10n.modelRecentlyAdded);
    expect(listed(), added.take(20));
  });

  testWidgets('equal search scores keep the order they are listed in', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'model');
    await tester.pumpAndSettle();
    expect(listed(), added);
  });

  test('stableSorted keeps ties in their order past 33 items', () {
    final items = [
      for (var i = 0; i < 100; i++) (key: i % 3 == 0 ? 1 : 0, at: i),
    ];
    final sorted = stableSorted(items, (a, b) => b.key.compareTo(a.key));
    expect(
      [for (final e in sorted) e.at],
      [
        for (var i = 0; i < 100; i++) ?(i % 3 == 0 ? i : null),
        for (var i = 0; i < 100; i++) ?(i % 3 == 0 ? null : i),
      ],
    );
  });
}
