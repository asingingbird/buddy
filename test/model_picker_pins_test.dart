import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Store implements SecureKeyStore {
  @override
  Future<String?> read(String ref) async => null;
  @override
  Future<void> write(String ref, String secret) async {}
  @override
  Future<void> delete(String ref) async {}
  @override
  Future<bool> has(String ref) async => false;
}

const _pinsKey = 'providers.pinnedModels';

const _provider = ent.Provider(
  id: 'p',
  name: 'Acme',
  kind: ProviderKind.openai,
  baseUrl: 'https://acme.example.test',
  keyRef: '',
);

ent.Model _model(String id, String name, {bool image = false, int used = 0}) =>
    ent.Model(
      id: id,
      providerId: 'p',
      apiName: id,
      displayName: name,
      caps: ent.ModelCapabilities(imageGen: image),
      lastUsedAt: used,
    );

/// Three chat models, Bravo the one used, and an image model.
final _models = [
  _model('m1', 'Alpha'),
  _model('m2', 'Bravo', used: 100),
  _model('m3', 'Charlie'),
  _model('img', 'Painter', image: true),
];

Future<void> _seed(AppDatabase db, {List<String>? pins}) async {
  final repo = ProviderRepo(db);
  await repo.upsertProvider(_provider);
  for (final m in _models) {
    await repo.upsertModel(m);
  }
  if (pins != null) {
    await SettingsRepo(db).setString(_pinsKey, jsonEncode(pins));
  }
}

ProviderContainer _container(AppDatabase db) => ProviderContainer(
  overrides: [
    appDatabaseProvider.overrideWithValue(db),
    secureKeyStoreProvider.overrideWithValue(_Store()),
    speechCatalogProvider.overrideWith((ref) async => const []),
    ocrCatalogProvider.overrideWith((ref) async => const []),
  ],
);

List<String> _pinsOf(ProviderContainer c) =>
    c.read(providersControllerProvider).value!.pinnedModelRefs;

Future<List<Object?>?> _saved(ProviderContainer c) async {
  final raw = await c.read(settingsRepoProvider).getString(_pinsKey);
  return raw == null ? null : jsonDecode(raw) as List<Object?>;
}

/// The owner's request (2026-12-01): "in the model picker, we should also
/// able to pin a model to the top of the list, like convert->currency".
/// Every saved model's row has a pin button beside its tap; the main list
/// shows the pinned first, under Pinned, in the order they were pinned,
/// then the rest under All models; one list of pins serves every picker,
/// each showing the pins its filter keeps.
void main() {
  /// Opens a picker over [c] with [filter] and [fixed] options; returns what
  /// a row reported, read through [chosen].
  Future<void> open(
    WidgetTester tester,
    ProviderContainer c, {
    bool Function(ent.Model)? filter,
    List<ModelPickerOption> fixed = const [],
    String currentRef = '',
    Locale locale = const Locale('en'),
    void Function(String)? chosen,
  }) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showAppPickerSheet<void>(
              context: context,
              builder: (_) => ModelPickerSheet(
                currentRef: currentRef,
                modelFilter: filter,
                fixedOptions: fixed,
                onSelected: (r) => chosen?.call(r),
              ),
            ),
            child: const Text('open'),
          ),
        ),
        scaffold: true,
        locale: locale,
        theme: l10nTheme(),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Finder row(String ref) => find.byKey(ValueKey('model-row-$ref'));
  Finder pin(String ref) => find.byKey(ValueKey('model-pin-$ref'));
  late WidgetTester current;
  double top(Finder f) => current.getTopLeft(f).dy;

  Future<void> settle(WidgetTester tester) async {
    await tester.pumpAndSettle();
    await tester.runAsync(() => pumpEventQueue());
    await tester.pumpAndSettle();
  }

  /// Lets an Undo toast close, so no timer outlives the test.
  Future<void> closeToasts(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    await tester.runAsync(() => pumpEventQueue());
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('${locale.languageCode}: a row\'s pin pins and unpins without '
        'choosing or closing; the pinned come first under Pinned, in pin '
        'order, then All models; they survive a restart', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      final db = AppDatabase(NativeDatabase.memory());
      var c = _container(db);
      addTearDown(() async {
        c.dispose();
        await tester.runAsync(db.close);
      });
      await tester.runAsync(() async {
        await _seed(db);
        c.read(notificationServiceProvider);
        await c.read(providersControllerProvider.future);
      });
      String? chosen;
      await open(tester, c, locale: locale, chosen: (r) => chosen = r);
      current = tester;
      // No pins: no headings.
      expect(find.text(l10n.modelPinned), findsNothing);
      expect(find.text(l10n.modelAll), findsNothing);
      expect(findTooltip(l10n.modelPin('Charlie')), findsOneWidget);
      expect(tester.getSize(pin('p/m3')), const Size(48, 48));
      // The pin's glyph ends at the theme's 16 px from the sheet's edge.
      final glyph = tester.getRect(
        find.descendant(of: pin('p/m3'), matching: find.byType(Icon)),
      );
      expect(
        tester.getRect(find.byType(ModelPickerSheet)).right - glyph.right,
        16,
      );

      await tester.tap(pin('p/m3'));
      await settle(tester);
      await tester.tap(pin('p/m1'));
      await settle(tester);
      expect(chosen, isNull);
      expect(find.byType(ModelPickerSheet), findsOneWidget);
      expect(_pinsOf(c), ['p/m3', 'p/m1']);
      expect(findTooltip(l10n.modelUnpin('Charlie')), findsOneWidget);
      expect(
        tester.widget<Icon>(
          find.descendant(of: pin('p/m3'), matching: find.byType(Icon)),
        ),
        isA<Icon>().having((i) => i.icon, 'icon', AppIcons.pinned),
      );
      // Pinned, Charlie, Alpha, All models, then Bravo (used) and the rest.
      final pinned = find.text(l10n.modelPinned);
      final all = find.text(l10n.modelAll);
      expect(pinned, findsOneWidget);
      expect(all, findsOneWidget);
      expect(top(pinned), lessThan(top(row('p/m3'))));
      expect(top(row('p/m3')), lessThan(top(row('p/m1'))));
      expect(top(row('p/m1')), lessThan(top(all)));
      expect(top(all), lessThan(top(row('p/m2'))));
      expect(top(row('p/m2')), lessThan(top(row('p/img'))));
      // Each model is listed once.
      expect(row('p/m1'), findsOneWidget);
      expect(row('p/m3'), findsOneWidget);
      await tester.runAsync(() async {
        expect(await _saved(c), ['p/m3', 'p/m1']);
      });

      // Unpinning says Unpinned with Undo, keeps the sheet and chooses
      // nothing; Undo puts the pin back in its place.
      await tester.tap(pin('p/m3'));
      await settle(tester);
      expect(chosen, isNull);
      expect(find.byType(ModelPickerSheet), findsOneWidget);
      expect(_pinsOf(c), ['p/m1']);
      // The toast speaks the app's language setting, here its default.
      final toast = c.read(appLocalizationsProvider);
      expect(find.text(toast.removalItemUnpinned), findsOneWidget);
      await tester.tap(find.text(toast.actionUndo).last);
      await settle(tester);
      expect(_pinsOf(c), ['p/m3', 'p/m1']);
      await closeToasts(tester);

      // A row's own tap still chooses its model.
      await tester.tap(find.text('Alpha'));
      await tester.pumpAndSettle();
      expect(chosen, 'p/m1');
      expect(find.byType(ModelPickerSheet), findsNothing);

      // Kept across a restart.
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      c = _container(db);
      await tester.runAsync(() => c.read(providersControllerProvider.future));
      expect(_pinsOf(c), ['p/m3', 'p/m1']);
    });
  }

  testWidgets('one list of pins: each picker shows only the pins its filter '
      'keeps (Draw its image models)', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final db = AppDatabase(NativeDatabase.memory());
    final c = _container(db);
    addTearDown(() async {
      c.dispose();
      await tester.runAsync(db.close);
    });
    await tester.runAsync(() async {
      await _seed(db, pins: ['p/m3', 'p/img']);
      await c.read(providersControllerProvider.future);
    });
    current = tester;
    // Draw's filter.
    await open(tester, c, filter: (m) => m.caps.imageGen);
    expect(find.text(l10n.modelPinned), findsOneWidget);
    expect(row('p/img'), findsOneWidget);
    expect(row('p/m3'), findsNothing);
    // All its models are pinned: no All models heading over nothing.
    expect(find.text(l10n.modelAll), findsNothing);
    Navigator.of(tester.element(find.byType(ModelPickerSheet))).pop();
    await tester.pumpAndSettle();

    // A text tool's filter, with the same pins.
    await open(tester, c, filter: isChatModel);
    expect(row('p/img'), findsNothing);
    expect(top(find.text(l10n.modelPinned)), lessThan(top(row('p/m3'))));
    expect(top(row('p/m3')), lessThan(top(find.text(l10n.modelAll))));
    expect(top(find.text(l10n.modelAll)), lessThan(top(row('p/m2'))));
  });

  testWidgets('the fixed choices stay above the pinned; search and the browse '
      'views keep each row\'s pin but no Pinned group', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final db = AppDatabase(NativeDatabase.memory());
    final c = _container(db);
    addTearDown(() async {
      c.dispose();
      await tester.runAsync(db.close);
    });
    await tester.runAsync(() async {
      await _seed(db, pins: ['p/m3']);
      c.read(notificationServiceProvider);
      await c.read(providersControllerProvider.future);
    });
    current = tester;
    String? chosen;
    await open(
      tester,
      c,
      filter: isChatModel,
      fixed: const [ModelPickerOption(value: '', label: 'Dictionary only')],
      currentRef: '',
      chosen: (r) => chosen = r,
    );
    final fixed = find.text('Dictionary only');
    expect(top(fixed), lessThan(top(find.text(l10n.modelPinned))));
    expect(top(find.text(l10n.modelPinned)), lessThan(top(row('p/m3'))));
    // A fixed choice is not a saved model: it has no pin.
    expect(findTooltip(RegExp('Dictionary only')), findsNothing);
    // Its row keeps the pin's room, so its ✓ lines up with the models'.
    Rect tile(Finder text) => tester.getRect(
      find.ancestor(of: text, matching: find.byType(ListTile)).first,
    );
    expect(tile(fixed).right, tile(find.text('Charlie')).right);
    expect(
      find.ancestor(of: fixed, matching: find.byType(IconButton)),
      findsNothing,
    );

    // Search: the pin is found in its ranked place, with its button.
    await tester.enterText(find.byType(TextField), 'Charlie');
    await tester.pumpAndSettle();
    expect(find.text(l10n.modelPinned), findsNothing);
    expect(row('p/m3'), findsOneWidget);
    expect(pin('p/m3'), findsOneWidget);
    await tester.tap(pin('p/m3'));
    await settle(tester);
    expect(_pinsOf(c), isEmpty);
    expect(chosen, isNull);
    expect(find.byType(ModelPickerSheet), findsOneWidget);
    await tester.tap(pin('p/m3'));
    await settle(tester);
    expect(_pinsOf(c), ['p/m3']);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();

    // By provider, then Acme: every row with its pin, no headings.
    await tester.tap(find.text(l10n.modelGroupByProvider));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Acme'));
    await tester.pumpAndSettle();
    expect(find.text(l10n.modelPinned), findsNothing);
    expect(find.text(l10n.modelAll), findsNothing);
    for (final r in ['p/m1', 'p/m2', 'p/m3']) {
      expect(pin(r), findsOneWidget, reason: r);
    }
    await tester.tap(pin('p/m1'));
    await settle(tester);
    expect(_pinsOf(c), ['p/m3', 'p/m1']);
    expect(chosen, isNull);
    // Recently added too.
    await tester.tap(find.byIcon(AppIcons.back).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.back).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.modelRecentlyAdded));
    await tester.pumpAndSettle();
    expect(find.text(l10n.modelPinned), findsNothing);
    expect(pin('p/m2'), findsOneWidget);
    await closeToasts(tester);
  });

  group('the controller', () {
    late AppDatabase db;
    late ProviderContainer c;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      c = _container(db);
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    test('a pin of a model that is gone is dropped as it is read: it '
        'selects nothing, and a model added later with its id is not '
        'pinned', () async {
      await _seed(db, pins: ['p/gone', 'p/m1']);
      await c.read(providersControllerProvider.future);
      expect(_pinsOf(c), ['p/m1']);
      final ctl = c.read(providersControllerProvider.notifier);
      final gone = _model('gone', 'Gone');
      await c.read(providerRepoProvider).upsertModel(gone);
      await ctl.setModelTags(gone, const []);
      expect(
        c.read(providersControllerProvider).value!.models.map(modelRefOf),
        contains('p/gone'),
      );
      expect(_pinsOf(c), ['p/m1']);
      await ctl.toggleModelPin('p/m2');
      expect(await _saved(c), ['p/m1', 'p/m2']);
    });

    test(
      'a pinned model removed meanwhile is left out of the next save',
      () async {
        await _seed(db, pins: ['p/m1']);
        await c.read(providersControllerProvider.future);
        await c.read(providerRepoProvider).deleteModel('m1');
        await c
            .read(providersControllerProvider.notifier)
            .toggleModelPin('p/m2');
        expect(await _saved(c), ['p/m2']);
      },
    );

    test('a pinned model whose removal can be undone keeps its pin through '
        'another pin: Undo brings it back pinned, in its place', () async {
      await _seed(db, pins: ['p/m1']);
      c.read(notificationServiceProvider);
      await c.read(providersControllerProvider.future);
      final ctl = c.read(providersControllerProvider.notifier);
      await ctl.deleteModel(_models.first);
      await pumpEventQueue();
      expect(_pinsOf(c), isEmpty);
      await ctl.toggleModelPin('p/m2');
      expect(await _saved(c), ['p/m1', 'p/m2']);
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      toast.action!.onPressed();
      toast.complete(ToastDismissReason.action);
      for (var i = 0; i < 5; i++) {
        await pumpEventQueue();
      }
      expect(_pinsOf(c), ['p/m1', 'p/m2']);
      final restarted = _container(db);
      addTearDown(restarted.dispose);
      await restarted.read(providersControllerProvider.future);
      expect(_pinsOf(restarted), ['p/m1', 'p/m2']);
    });
  });
}
