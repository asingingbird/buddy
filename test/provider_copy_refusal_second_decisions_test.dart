import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Keys implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<bool> has(String keyRef) async => false;
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<void> delete(String keyRef) async {}
}

void main() {
  test(
    'parallel refused searches collapse per engine, with the Chinese field label',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final l10n = await AppLocalizations.delegate.load(const Locale('zh'));
      final scope = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(_Keys()),
          appLocalizationsProvider.overrideWithValue(l10n),
          // The 5-second repeat window, made short so it is passed quickly.
          notificationDedupeWindowProvider.overrideWithValue(
            const Duration(seconds: 1),
          ),
        ],
      );
      addTearDown(scope.dispose);
      final config = scope.read(searchConfigRepoProvider);
      for (final engine in SearchConfigRepo.defaultEngineOrder) {
        await config.setBaseUrl(engine, 'https://user:password@example.com');
        await config.setOverrideEnabled(engine, true);
      }
      scope.read(notificationServiceProvider);
      final search = scope.read(searchServiceProvider);
      final results = await Future.wait(
        List.generate(3, (_) => search.run('query')),
      );
      expect(results.every((result) => !result.ok), isTrue);
      final notices = scope.read(notificationServiceProvider);
      expect(notices, hasLength(SearchConfigRepo.defaultEngineOrder.length));
      expect(
        notices.map((notice) => notice.dedupeKey).toSet(),
        SearchConfigRepo.defaultEngineOrder
            .map((engine) => 'search.endpoint-refused.$engine')
            .toSet(),
      );
      for (final notice in notices) {
        final engine = notice.dedupeKey!.split('.').last;
        // The engine's name joins the warning with Chinese punctuation.
        expect(
          notice.message,
          startsWith('${SearchConfigRepo.engineLabel(engine)}：'),
        );
        expect(notice.message, endsWith('：请移除地址中的用户名或密码，并在“API 密钥”字段中填写密钥。'));
      }
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await search.run('later query');
      expect(
        scope.read(notificationServiceProvider),
        hasLength(SearchConfigRepo.defaultEngineOrder.length * 2),
      );
      // These refusals happen before transport; no endpoint receives the URL's
      // embedded credentials, nor is a bad engine key falsely marked invalid.
      expect(
        await scope.read(settingsRepoProvider).getString('search.engineOrder'),
        isNull,
      );
    },
  );
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('legacy import notice names the current tool setting ($locale)', (
      tester,
    ) async {
      late Directory directory;
      late AppDatabase db;
      late ProviderContainer scope;
      await tester.runAsync(() async {
        directory = await Directory.systemTemp.createTemp(
          'legacy-skill-notice',
        );
        db = AppDatabase(NativeDatabase.memory());
        scope = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        await scope.read(providersControllerProvider.future);
        await scope.read(agentRegistryProvider.future);
        await File('${directory.path}/legacy.bs').writeAsString(
          '{"format":"buddy.skill/1","name":"Legacy helper","description":"Helpful","instructions":"Be helpful.","tools":["web"]}',
        );
      });
      addTearDown(() async {
        scope.dispose();
        await db.close();
        await directory.delete(recursive: true);
      });
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          Consumer(
            builder: (context, ref, _) => ElevatedButton(
              onPressed: () => importAgentOrSkill(
                context,
                ref,
                incomingPath: '${directory.path}/legacy.bs',
              ),
              child: const Text('Import legacy'),
            ),
          ),
          locale: locale,
          scaffold: true,
        ),
      );
      await tester.tap(find.text('Import legacy'));
      final deadline = DateTime.now().add(const Duration(seconds: 8));
      while (find.byType(Dialog).evaluate().isEmpty &&
          DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.byType(Dialog), findsOneWidget);
      expect(
        find.text(
          locale.languageCode == 'en'
              ? "Legacy skill tool grants were not imported. Set Web access explicitly in the agent's settings if needed."
              : '未导入旧技能的工具权限。如有需要，请在智能体设置中明确启用“联网访问”。',
        ),
        findsOneWidget,
      );
      final l10n = await AppLocalizations.delegate.load(locale);
      await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
      await tester.pumpAndSettle();
      await tester.runAsync(pumpEventQueue);
    });
  }
}
