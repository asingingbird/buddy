import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// The call language survives leaving the screen.
///
/// It did not: CallScreen took the language from a route parameter that
/// defaulted to 'en', and the nav bar routes to /call with no parameter. So the
/// options sheet changed the RUNNING call, and the next visit reset it — the
/// greeting, the suggested topics and the reply tips all came back in English
/// for someone practising Chinese, however many times they picked Chinese.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('defaults to English', () async {
    expect(container().read(callLanguageProvider), 'en');
  });

  test(
    'a choice survives a fresh container, as leaving the screen is',
    () async {
      await container().read(callLanguageProvider.notifier).set('zh');

      // A new container reads from the same database — the app relaunching, or
      // the provider being rebuilt after the tab was disposed.
      final next = container();
      next.read(callLanguageProvider); // instantiate, kicking off the load
      await pumpEventQueue();
      expect(next.read(callLanguageProvider), 'zh');
    },
  );

  test('Chinese is accepted and persisted', () async {
    final c = container();
    await c.read(callLanguageProvider.notifier).set('zh');

    expect(c.read(callLanguageProvider), 'zh');
    expect(await c.read(settingsRepoProvider).getString('call.language'), 'zh');
  });

  test('Auto-detect and the popular languages are accepted', () async {
    final c = container();
    for (final language in ['auto', 'fr', 'ja']) {
      await c.read(callLanguageProvider.notifier).set(language);
      expect(c.read(callLanguageProvider), language);
      expect(
        await c.read(settingsRepoProvider).getString('call.language'),
        language,
      );
    }
  });

  test('an unsupported value is refused, not stored', () async {
    // A stray deep link must not put the call into a language it never offers.
    final c = container();
    await c.read(callLanguageProvider.notifier).set('xx');

    expect(c.read(callLanguageProvider), 'en');
  });

  test('Call and read-aloud voices persist independently', () async {
    final c = container();
    final settings = c.read(settingsRepoProvider);

    await settings.setString('call.tts.speaker.en', '16');
    await settings.setString('voice.tts.speaker.en', '3');

    expect(await settings.getString('call.tts.speaker.en'), '16');
    expect(await settings.getString('voice.tts.speaker.en'), '3');
  });
}
