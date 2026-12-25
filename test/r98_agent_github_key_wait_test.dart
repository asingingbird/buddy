// An agent's MCP servers (Edit agent) while the key store hasn't said
// GitHub's key is saved (a locked keyring retries for seconds; one that
// can't answer never does): GitHub reads Needs a key with its switch
// greyed, and a tap says it needs a key and where it is added (XC-72.3 A's
// pop-up), as a chat's MCP servers sheet does since SET-54.4 A. With a key
// saved it reads On or Off as before, the agent's choice kept (the owner's
// AGENT-GITHUB-SWITCH A, 2026-11-29).
import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/mcp/mcp_server_status.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/scroll_column.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final githubKey = McpServerConfig.keyRefFor('github');

  for (final lang in ['en', 'zh']) {
    final l10n = lookupAppLocalizations(Locale(lang));

    /// The editor of an agent that turns Context7 and GitHub on, with
    /// [keys]; GitHub's row scrolled into view.
    Future<(ProviderContainer, Future<void> Function())> pumpEditor(
      WidgetTester tester,
      _Keys keys,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
        ],
      );
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final agent = (await tester.runAsync(() async {
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
        final saved = await c
            .read(agentLoaderProvider)
            .saveAgent(
              Agent(
                id: 'gh-agent',
                name: lang == 'en' ? 'Code reviewer' : '代码审查',
                surface: AgentSurface.chat,
                settings: const AgentSettings(
                  tools: {'mcp:context7': true, 'mcp:github': true},
                ),
              ),
            );
        await c.read(agentsProvider.future);
        return saved;
      }))!;
      final router = GoRouter(
        initialLocation: '/editor',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const SizedBox(),
            routes: [
              GoRoute(
                path: 'editor',
                builder: (_, _) => AgentEditorScreen(agent: agent),
              ),
            ],
          ),
        ],
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp.router(
            theme: AppTheme.light(),
            routerConfig: router,
            locale: Locale(lang),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await _settle(tester);
      await tester.scrollUntilVisible(
        _row('GitHub'),
        300,
        scrollable: find
            .descendant(
              of: find.byType(ScrollColumn).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await _settle(tester);
      Future<void> close() async {
        await tester.pumpWidget(const SizedBox());
        router.dispose();
        c.dispose();
        await tester.pump(const Duration(seconds: 31));
        await tester.runAsync(db.close);
      }

      return (c, close);
    }

    String status(String title) => [
      for (final text
          in find
              .descendant(of: _row(title), matching: find.byType(Text))
              .evaluate()
              .map((e) => e.widget as Text))
        ?text.data,
    ].join(' | ');

    for (final (store, label) in [
      (_Store.held, 'has not answered'),
      (_Store.failing, 'can\'t answer'),
      (_Store.answering, 'answers that no key is saved'),
    ]) {
      testWidgets('GitHub reads Needs a key, its switch greyed, while the key '
          'store $label; a tap says where the key is added ($lang)', (
        tester,
      ) async {
        final keys = _Keys()..store = store;
        final (c, close) = await pumpEditor(tester, keys);
        expect(status('GitHub'), contains(l10n.mcpSettingsStatusNeedsKey));
        expect(status('GitHub'), isNot(contains(l10n.agentMcpServerOn)));
        final toggle = _switch(tester, 'GitHub');
        expect(toggle.value, isFalse);
        expect(toggle.onChanged, isNull, reason: 'greyed');
        // Context7 needs no key: On, as the agent chose.
        expect(status('Context7'), contains(l10n.agentMcpServerOn));
        expect(_switch(tester, 'Context7').onChanged, isNotNull);

        await tester.tap(find.text('GitHub'));
        await tester.pump();
        final toast = c.read(notificationServiceProvider.notifier).pendingToast;
        expect(toast?.notice.message, l10n.mcpServerNeedsKeyNotice('GitHub'));
        expect(
          toast?.notice.message,
          contains('${l10n.settingsTitle} → ${l10n.mcpSettingsTitle}'),
        );
        expect(toast?.notice.level, NotificationLevel.warning);
        expect(toast?.action, isNull, reason: 'only ✕');
        expect(_switch(tester, 'GitHub').value, isFalse);
        await close();
      });
    }

    testWidgets('once the store says GitHub\'s key is saved it reads On as '
        'the agent chose, its switch live ($lang)', (tester) async {
      final keys = _Keys()..store = _Store.held;
      final (c, close) = await pumpEditor(tester, keys);
      expect(status('GitHub'), contains(l10n.mcpSettingsStatusNeedsKey));
      keys
        ..values[githubKey] = 'ghp_saved'
        ..store = _Store.answering;
      c.invalidate(mcpSecretSavedProvider(githubKey));
      await _settle(tester);
      expect(status('GitHub'), contains(l10n.agentMcpServerOn));
      expect(status('GitHub'), isNot(contains(l10n.mcpSettingsStatusNeedsKey)));
      final toggle = _switch(tester, 'GitHub');
      expect(toggle.value, isTrue, reason: 'the agent\'s choice is kept');
      expect(toggle.onChanged, isNotNull);
      // A tap turns it off, as on any row.
      await tester.tap(find.text('GitHub'));
      await _settle(tester);
      expect(_switch(tester, 'GitHub').value, isFalse);
      expect(status('GitHub'), contains(l10n.agentMcpServerOff));
      await close();
    });
  }
}

Finder _row(String title) => find.widgetWithText(ListTile, title);

AppSwitch _switch(WidgetTester tester, String title) =>
    tester.widget<AppSwitch>(
      find.descendant(of: _row(title), matching: find.byType(AppSwitch)),
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
}

/// How the key store's `has` answers: at once, never (a locked keyring
/// still retrying), or with an error (a store that can't answer).
enum _Store { answering, held, failing }

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  var store = _Store.answering;

  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) => switch (store) {
    _Store.answering => Future.value(values[keyRef]),
    _Store.held => Completer<String?>().future,
    _Store.failing => Future.error(StateError('key store unavailable')),
  };
  @override
  Future<bool> has(String keyRef) => switch (store) {
    _Store.answering => Future.value(values.containsKey(keyRef)),
    _Store.held => Completer<bool>().future,
    _Store.failing => Future.error(StateError('key store unavailable')),
  };
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}
