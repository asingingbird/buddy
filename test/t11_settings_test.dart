import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/ui/widgets/tts_voice_picker.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _DelayedSettings extends SettingsRepo {
  _DelayedSettings(super.db);
  final loaded = Completer<String?>();
  final writes = <String>[];

  @override
  Future<String?> getString(String key) => loaded.future;

  @override
  Future<void> setString(String key, String value) async => writes.add(value);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final url in [null, '', '   ', 'not-a-url']) {
    test('compatible provider preserves a trimmed URL draft: $url', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      FlutterSecureStorage.setMockInitialValues({});
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(providersControllerProvider.future);

      final result = container
          .read(providersControllerProvider.notifier)
          .addProvider(
            name: 'Gateway',
            kind: ProviderKind.openAiCompatible,
            apiKey: 'key',
            baseUrl: url,
          );

      await result;
      final saved = await container.read(providerRepoProvider).allProviders();
      expect(
        saved.singleWhere((p) => p.name == 'Gateway').baseUrl,
        url?.trim() ?? '',
      );
    });
  }

  test(
    'startup push waits for restore and persists bounded merged history',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final settings = _DelayedSettings(db);
      final container = ProviderContainer(
        overrides: [settingsRepoProvider.overrideWithValue(settings)],
      );
      addTearDown(container.dispose);
      final service = container.read(notificationServiceProvider.notifier);
      service.push('startup');
      await pumpEventQueue();
      expect(settings.writes, isEmpty);

      settings.loaded.complete(
        jsonEncode([
          for (var id = 0; id < 50; id++)
            AppNotification(
              id: id,
              message: 'saved-$id',
              level: NotificationLevel.info,
              at: DateTime(2026),
            ).toJson(),
        ]),
      );
      await pumpEventQueue();

      final history = container.read(notificationServiceProvider);
      expect(history, hasLength(50));
      expect(history.first.message, 'startup');
      expect(history.map((n) => n.id).toSet(), hasLength(50));
      expect(jsonDecode(settings.writes.last), hasLength(50));
      expect(
        settings.writes.last,
        jsonEncode(history.map((n) => n.toJson()).toList()),
      );
    },
  );

  testWidgets('cloud voice rows expose the selected checkmark state', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = SettingsRepo(db);
    await settings.setString(SpeechBackendResolver.kReadAloudModel, 'p/m');
    // The selected model exists: a deleted one is no cloud choice and lists the
    // on-device voices (owner, 2026-11-06, SET-25).
    final models = ProviderRepo(db);
    await models.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Cloud voice',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k',
        extraHeaders: {'x-voice-vendor': 'openai'},
      ),
    );
    await models.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'tts-1',
        displayName: 'TTS',
        kind: ModelKind.tts,
      ),
    );
    await settings.setString(
      'model.m.speakers',
      jsonEncode([
        {
          'name': 'Alloy',
          'voiceId': 'alloy',
          'gender': 'unspecified',
          'description': '',
        },
        {
          'name': 'Echo',
          'voiceId': 'echo',
          'gender': 'unspecified',
          'description': '',
        },
      ]),
    );
    await settings.setString('model.m.speaker.selected', 'alloy');
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      l10nProviderHost(container, const Scaffold(body: TtsVoicePicker())),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, 'Alloy')).selected,
      isTrue,
    );
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, 'Echo')).selected,
      isFalse,
    );
    await tester.tap(find.text('Echo'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, 'Echo')).selected,
      isTrue,
    );
    semantics.dispose();
  });

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('notification timestamp uses Material localization ($locale)', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      container.read(notificationServiceProvider.notifier).push('test alert');
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const NotificationsScreen(),
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      final at = container
          .read(notificationServiceProvider)
          .single
          .at
          .toLocal();
      final material = MaterialLocalizations.of(
        tester.element(
          find.descendant(
            of: find.byType(NotificationsScreen),
            matching: find.text('test alert'),
          ),
        ),
      );
      final expected =
          '${material.formatMediumDate(at)} ${material.formatTimeOfDay(TimeOfDay.fromDateTime(at))}';

      expect(
        find.byWidgetPredicate(
          (widget) => widget is Tooltip && widget.message == expected,
        ),
        findsOneWidget,
      );
    });
  }
}
