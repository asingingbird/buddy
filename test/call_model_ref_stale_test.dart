import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  /// Reads the notifier back after its async load has settled.
  Future<String?> loadedReplyRef() async {
    container.read(callReplyModelRefProvider);
    await Future<void>.delayed(Duration.zero);
    return container.read(callReplyModelRefProvider);
  }

  test('a cloud ref is left alone', () async {
    await container
        .read(settingsRepoProvider)
        .setString('call.replyModelRef', 'openai/gpt-5');

    expect(await loadedReplyRef(), 'openai/gpt-5');
  });

  test(
    'a delayed old pronunciation selection cannot override a new opt-out',
    () async {
      container.dispose();
      final settings = _DelayedSettings(db);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsRepoProvider.overrideWithValue(settings),
        ],
      );
      final notifier = container.read(callPronModelRefProvider.notifier);
      await settings.started.future;
      await notifier.set(null);
      settings.result.complete('old/audio-model');
      await notifier.ready;
      expect(container.read(callPronModelRefProvider), isNull);
      expect(await SettingsRepo(db).getString('call.pronModelRef'), isNull);
    },
  );
}

class _DelayedSettings extends SettingsRepo {
  _DelayedSettings(super.db);
  final started = Completer<void>();
  final result = Completer<String?>();
  @override
  Future<String?> getString(String key) {
    if (key == 'call.pronModelRef') {
      if (!started.isCompleted) started.complete();
      return result.future;
    }
    return super.getString(key);
  }
}
