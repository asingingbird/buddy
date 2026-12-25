import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/engine_health_provider.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  testWidgets('partial and unusual endpoint drafts commit and round-trip', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = container.read(searchConfigRepoProvider);
    await repo.setBaseUrl('perplexity', 'https://saved.example.com');
    await repo.setOverrideEnabled('perplexity', true);
    await tester.pumpWidget(
      l10nProviderHost(container, const WebSearchSettingsScreen()),
    );
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('engine-perplexity'));
    await tester.tap(
      find.descendant(of: card, matching: find.text('Endpoint override')),
    );
    await tester.pumpAndSettle();
    final field = find
        .descendant(of: card, matching: find.byType(TextField))
        .first;
    expect(tester.widget<TextField>(field).decoration?.border, isNull);
    expect(tester.widget<TextField>(field).decoration?.enabledBorder, isNull);
    expect(tester.widget<TextField>(field).decoration?.disabledBorder, isNull);

    await tester.enterText(field, 'https:');
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(field).decoration?.errorText, isNull);
    expect(
      await repo.baseUrlTextFor('perplexity'),
      'https://saved.example.com',
    );
    tester.widget<TextField>(field).onSubmitted!('https:');
    await tester.pumpAndSettle();
    expect(await repo.baseUrlTextFor('perplexity'), 'https:');
    await tester.enterText(field, '  custom+transport:odd draft  ');
    await tester.pump();
    expect(
      tester.widget<TextField>(field).controller?.text,
      '  custom+transport:odd draft  ',
    );
    expect(await repo.baseUrlTextFor('perplexity'), 'https:');
    tester.widget<TextField>(field).onSubmitted!(
      '  custom+transport:odd draft  ',
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() => pumpEventQueue());
    expect(
      await repo.baseUrlTextFor('perplexity'),
      'custom+transport:odd draft',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      l10nProviderHost(container, const WebSearchSettingsScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: card, matching: find.text('Endpoint override')),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(field).controller?.text,
      'custom+transport:odd draft',
    );
    tester.widget<TextField>(field).onSubmitted!('  ');
    await tester.pumpAndSettle();
    expect(await repo.baseUrlTextFor('perplexity'), isNull);
    expect(
      find.descendant(
        of: card,
        matching: find.widgetWithText(SettingsHeaderBadge, 'Off'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('unreachable saved override reports a visible error on use', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    final endpoint = await tester.runAsync(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final url = 'http://127.0.0.1:${server.port}/search';
      await server.close(force: true);
      return url;
    });
    final repo = container.read(searchConfigRepoProvider);
    await repo.setBaseUrl('perplexity', endpoint);
    await repo.setOverrideEnabled('perplexity', true);
    await tester.pumpWidget(
      l10nProviderHost(container, const WebSearchSettingsScreen()),
    );
    await tester.pumpAndSettle();
    expect(await repo.baseUrlFor('perplexity', withKey: true), endpoint);
    await tester.runAsync(() async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        await container
            .read(engineHealthProvider.notifier)
            .probeKey('perplexity', 'fixture-key');
      } finally {
        HttpOverrides.global = previous;
      }
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text(
        "Perplexity: Couldn't reach the service. Check your connection and "
        'try again.',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('notification tooltip honors the device 24-hour preference', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    container.read(notificationServiceProvider.notifier).push('notice');
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const MediaQuery(
          data: MediaQueryData(alwaysUse24HourFormat: true),
          child: NotificationsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tips = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .map((tip) => tip.message ?? '');
    expect(tips.any((tip) => RegExp(r'\d{2}:\d{2}').hasMatch(tip)), isTrue);
    expect(
      tips.any((tip) => tip.contains('AM') || tip.contains('PM')),
      isFalse,
    );
  });

  for (final action in ['add', 'remove', 'reorder']) {
    testWidgets('web-search key $action failure is contained and explained', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      final repo = _FailSearchConfig(SettingsRepo(db), KeyringSecureKeyStore());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          searchConfigRepoProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await repo.setKeys('tavily', ['first-secret', 'second-secret']);
      repo.fail = true;
      await tester.binding.setSurfaceSize(const Size(1000, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(c, const WebSearchSettingsScreen()),
      );
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('engine-tavily'));
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('engine-exa')),
          matching: find.text('Exa'),
        ),
        findsOneWidget,
      );
      expect(find.text('exa'), findsNothing);
      await tester.tap(
        find.descendant(of: card, matching: find.text(l10n.webSearchApiKeys)),
      );
      await tester.pumpAndSettle();
      if (action == 'add') {
        await tester.tap(
          find.descendant(of: card, matching: find.text(l10n.webSearchAddKey)),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'third-secret');
        // Add turns on once a key is typed (SET-47 line 7).
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, l10n.actionAdd));
      } else if (action == 'remove') {
        await tester.tap(
          find
              .descendant(
                of: card,
                matching: findTooltip(l10n.webSearchRemoveKeyNumbered(1)),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(
          find.text(l10n.confirmRemovalTitle(l10n.providerApiKey)),
          findsOneWidget,
        );
        await tester.tap(
          find.widgetWithText(FilledButton, l10n.providerRemove),
        );
      } else {
        tester
            .widget<ReorderableListView>(
              find.descendant(
                of: card,
                matching: find.byType(ReorderableListView),
              ),
            )
            .onReorderItem!(0, 1);
      }
      await tester.pumpAndSettle();
      if (action == 'remove') {
        expect(
          find.text(l10n.errorGeneral),
          findsNothing,
          reason: 'the destructive write has not run yet',
        );
        await tester.tap(find.text(l10n.actionUndo));
        await tester.pumpAndSettle();
        expect(await repo.keysFor('tavily'), ['first-secret', 'second-secret']);
        await tester.tap(
          find
              .descendant(
                of: card,
                matching: findTooltip(l10n.webSearchRemoveKeyNumbered(1)),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(FilledButton, l10n.providerRemove),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 9));
        await tester.pumpAndSettle();
      }
      // REG-156: a failed key removal names the action; a failed add or
      // reorder says the keys weren't saved, not the unknown-error fallback
      // (owner requests 2026-11-14 item 2, row 26).
      expect(
        find.text(
          action == 'remove'
              ? l10n.removalSearchKeyFailed
              : l10n.webSearchKeysSaveFailed,
        ),
        findsOneWidget,
      );
      expect(await repo.keysFor('tavily'), ['first-secret', 'second-secret']);
      expect(tester.takeException(), isNull);
    });
  }

  // SET-51 line 4: Remove takes the key whose trash was tapped, though an
  // Undo of an earlier removal, tapped on its toast while the confirm is
  // open (the toast is above dialogs), puts a key back above it.
  testWidgets('Remove takes the key whose trash was tapped, though an Undo '
      'moved its row', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    final db = AppDatabase(NativeDatabase.memory());
    final repo = SearchConfigRepo(SettingsRepo(db), KeyringSecureKeyStore());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        searchConfigRepoProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(c.dispose);
    const a = 'key-AAAAAAAAAAAAAAAA';
    const b = 'key-BBBBBBBBBBBBBBBB';
    const keyC = 'key-CCCCCCCCCCCCCCCC';
    await tester.runAsync(() => repo.setKeys('tavily', [a, b, keyC]));
    await tester.binding.setSurfaceSize(const Size(1000, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(c, const WebSearchSettingsScreen()),
    );
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('engine-tavily'));
    await tester.tap(
      find.descendant(of: card, matching: find.text(l10n.webSearchApiKeys)),
    );
    await tester.pumpAndSettle();
    Finder trash(int n) => find.descendant(
      of: card,
      matching: findTooltip(l10n.webSearchRemoveKeyNumbered(n)),
    );
    Future<void> confirm() async {
      await tester.tap(find.widgetWithText(FilledButton, l10n.providerRemove));
      await tester.pumpAndSettle();
    }

    // A removed: B and C are keys 1 and 2, and Undo is offered.
    await tester.tap(trash(1));
    await tester.pumpAndSettle();
    await confirm();
    expect(trash(3), findsNothing);
    // C's trash, then Undo of A while the confirm is open: C is key 3 now.
    await tester.tap(trash(2));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.actionUndo));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(trash(3), findsOneWidget);
    await confirm();
    c.read(notificationServiceProvider.notifier).closeUndoWindows();
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(await tester.runAsync(() => repo.keysFor('tavily')), [a, b]);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'security-refused search endpoint shows a localized engine warning in ${locale.languageCode}',
      (tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        final l10n = await AppLocalizations.delegate.load(locale);
        final db = AppDatabase(NativeDatabase.memory());
        final repo = _OneEngineSearchConfig(
          SettingsRepo(db),
          KeyringSecureKeyStore(),
        );
        await repo.setBaseUrl('tavily', 'http://192.168.1.2/search');
        await repo.setOverrideEnabled('tavily', true);
        // With its key: a key-less engine may use plain HTTP on the local
        // network (owner, 2026-11-29, LAN-HTTP C).
        await repo.addKey('tavily', 'tvly-key');
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            searchConfigRepoProvider.overrideWithValue(repo),
            appLocalizationsProvider.overrideWithValue(l10n),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const Scaffold(body: Text('Home')),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        final outcome = await tester.runAsync(
          () => c.read(searchServiceProvider).run('private query'),
        );
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        expect(outcome?.ok, isFalse);
        expect(outcome?.text, startsWith('Web search failed:'));
        // Chinese joins the engine name with a full-width colon (XC-41.3).
        final separator = locale.languageCode == 'zh' ? '：' : ': ';
        // The centre keeps the whole warning; its toast says the short text
        // where the warning is over two lines (owner, 2026-11-13).
        expect(
          c.read(notificationServiceProvider).single.message,
          'Tavily$separator${l10n.endpointInsecureRefused}',
        );
        expect(
          c.read(notificationServiceProvider).single.level,
          NotificationLevel.warning,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}

class _FailSearchConfig extends SearchConfigRepo {
  _FailSearchConfig(super.settings, super.keys);
  bool fail = false;
  @override
  Future<void> setKeys(String engine, List<String> keys) async {
    if (fail) throw StateError('keychain unavailable');
    await super.setKeys(engine, keys);
  }
}

class _OneEngineSearchConfig extends SearchConfigRepo {
  _OneEngineSearchConfig(super.settings, super.keys);
  @override
  Future<SearchConfig> load() async =>
      const SearchConfig(engineOrder: ['tavily'], keyCounts: {'tavily': 0});
}
