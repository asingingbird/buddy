import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/config_secrets.dart';
import 'package:buddy/services/config/secret_setting_keys.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:buddy/services/weather/waqi_token_store.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale, SizedBox;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/returning_user_db.dart';

/// A key store in memory that counts reads of a slot it doesn't hold (on
/// Linux such a read raises "A saved API key couldn't be read") and can be
/// made to refuse writes, as a locked keyring does.
class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  var missingReads = 0;
  var locked = false;

  @override
  Future<void> write(String keyRef, String secret) async {
    if (locked) throw const KeyringLockedException();
    values[keyRef] = secret;
  }

  @override
  Future<String?> read(String keyRef) async {
    if (locked) return null;
    final value = values[keyRef];
    if (value == null) missingReads++;
    return value;
  }

  @override
  Future<void> delete(String keyRef) async {
    if (locked) throw const KeyringLockedException();
    values.remove(keyRef);
  }

  @override
  Future<bool> has(String keyRef) async =>
      !locked && values.containsKey(keyRef);
}

/// Weather's WAQI token is kept in the secure key store, as every other
/// credential is, so the privacy policy's word that credentials use the
/// Keychain, Keystore-backed storage or an encrypted file holds for it too
/// (owner, 2026-11-30, DOC-AB17 B). Builds before kept it in the settings
/// table (buddy.ba, not encrypted); at launch Buddy moves it once.
void main() {
  late AppDatabase db;
  late SettingsRepo settings;
  late _Keys keys;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsRepo(db);
    keys = _Keys();
  });
  tearDown(() => db.close());

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  group('the move from the settings table', () {
    test('carries a saved token into the key store once and removes it '
        'from the table', () async {
      await settings.setString(WaqiTokenStore.keyRef, ' waqi-legacy ');
      final c = container();
      await c.read(waqiTokenStoreProvider).moveFromSettings();
      expect(keys.values, {WaqiTokenStore.keyRef: 'waqi-legacy'});
      expect(await settings.getString(WaqiTokenStore.keyRef), isNull);
      // Weather reads it from there.
      await c.read(waqiTokenProvider.notifier).ready;
      expect(c.read(waqiTokenProvider), 'waqi-legacy');
      await c.read(airQualitySourceProvider.notifier).ready;
      expect(
        c.read(airQualitySourceProvider),
        AirQualitySource.waqi,
        reason: 'a saved token still picks WAQI when no source was chosen',
      );
    });

    test('Weather waits for it, even before the launch has run it', () async {
      await settings.setString(WaqiTokenStore.keyRef, 'waqi-legacy');
      final c = container();
      await c.read(waqiTokenProvider.notifier).ready;
      expect(c.read(waqiTokenProvider), 'waqi-legacy');
      expect(keys.values[WaqiTokenStore.keyRef], 'waqi-legacy');
      expect(await settings.getString(WaqiTokenStore.keyRef), isNull);
    });

    test('leaves no copy of the token in the database file', () async {
      final dir = Directory.systemTemp.createTempSync('waqi-file-db-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/buddy.ba');
      final fileDb = AppDatabase(NativeDatabase(file));
      final repo = SettingsRepo(fileDb);
      const marker = 'waqi-marker-5d2e9a';
      // Other settings around it, as a real table has.
      for (var i = 0; i < 20; i++) {
        await repo.setString('note.$i', 'x' * 40);
      }
      await repo.setString(WaqiTokenStore.keyRef, marker);
      await WaqiTokenStore(repo, keys).moveFromSettings();
      expect(await repo.getString('note.0'), 'x' * 40);
      await fileDb.close();
      expect(keys.values[WaqiTokenStore.keyRef], marker);
      expect(
        String.fromCharCodes(file.readAsBytesSync()),
        isNot(contains(marker)),
        reason: 'a plain delete leaves the text in a freed page',
      );
    });

    test('an empty saved token is only removed', () async {
      await settings.setString(WaqiTokenStore.keyRef, '  ');
      await container().read(waqiTokenStoreProvider).moveFromSettings();
      expect(keys.values, isEmpty);
      expect(await settings.getString(WaqiTokenStore.keyRef), isNull);
    });

    test('a key store that refuses the token leaves it in the table, where '
        'Weather still finds it, for the next launch to move', () async {
      await settings.setString(WaqiTokenStore.keyRef, 'waqi-legacy');
      keys.locked = true;
      final first = container();
      await first.read(waqiTokenProvider.notifier).ready;
      expect(first.read(waqiTokenProvider), 'waqi-legacy');
      expect(await settings.getString(WaqiTokenStore.keyRef), 'waqi-legacy');

      keys.locked = false;
      final next = container();
      await next.read(waqiTokenStoreProvider).moveFromSettings();
      expect(keys.values[WaqiTokenStore.keyRef], 'waqi-legacy');
      expect(await settings.getString(WaqiTokenStore.keyRef), isNull);
    });

    test('a token the key store already holds, restored before the move ran, '
        'is kept and the table\'s copy goes', () async {
      await settings.setString(WaqiTokenStore.keyRef, 'waqi-old');
      await keys.write(WaqiTokenStore.keyRef, 'waqi-restored');
      final c = container();
      await c.read(waqiTokenProvider.notifier).ready;
      expect(c.read(waqiTokenProvider), 'waqi-restored');
      expect(keys.values[WaqiTokenStore.keyRef], 'waqi-restored');
      expect(await settings.getString(WaqiTokenStore.keyRef), isNull);
    });

    testWidgets('runs at launch, before Weather is opened', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final app = await returningUserDatabase();
      addTearDown(app.close);
      await SettingsRepo(app).setString(WaqiTokenStore.keyRef, 'waqi-legacy');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(app),
            secureKeyStoreProvider.overrideWithValue(keys),
          ],
          child: const BuddyApp(),
        ),
      );
      await tester.pumpAndSettle();
      for (var i = 0; i < 5 && keys.values.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(keys.values, {WaqiTokenStore.keyRef: 'waqi-legacy'});
      expect(
        await tester.runAsync(
          () => SettingsRepo(app).getString(WaqiTokenStore.keyRef),
        ),
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('Weather', () {
    test('saves a typed token in the key store, never in the table', () async {
      final c = container();
      await c.read(waqiTokenProvider.notifier).ready;
      await c.read(waqiTokenProvider.notifier).set(' waqi-typed ');
      expect(keys.values, {WaqiTokenStore.keyRef: 'waqi-typed'});
      expect(await settings.getString(WaqiTokenStore.keyRef), isNull);
      // A new run reads it back.
      final next = container();
      await next.read(waqiTokenProvider.notifier).ready;
      expect(next.read(waqiTokenProvider), 'waqi-typed');
      // Clearing it removes it.
      await next.read(waqiTokenProvider.notifier).set('');
      expect(keys.values, isEmpty);
      final last = container();
      await last.read(waqiTokenProvider.notifier).ready;
      expect(last.read(waqiTokenProvider), '');
    });

    test('a token typed while an unmoved copy waits replaces it', () async {
      await settings.setString(WaqiTokenStore.keyRef, 'waqi-old');
      keys.locked = true;
      final c = container();
      await c.read(waqiTokenProvider.notifier).ready;
      keys.locked = false;
      await c.read(waqiTokenProvider.notifier).set('waqi-new');
      expect(keys.values[WaqiTokenStore.keyRef], 'waqi-new');
      expect(await settings.getString(WaqiTokenStore.keyRef), isNull);
    });

    test('with no token saved the key store is asked, not read', () async {
      final c = container();
      await c.read(waqiTokenProvider.notifier).ready;
      expect(c.read(waqiTokenProvider), '');
      expect(
        keys.missingReads,
        0,
        reason: 'a read of an empty slot raises "couldn\'t be read" on Linux',
      );
    });

    test('a key store that can\'t be read loads no token', () async {
      await keys.write(WaqiTokenStore.keyRef, 'waqi-stored');
      keys.locked = true;
      final c = container();
      await c.read(waqiTokenProvider.notifier).ready;
      expect(c.read(waqiTokenProvider), '');
    });

    // A token the key store refuses is never used: the one saved before
    // stays in use for the rest of the run, as the next launch would load
    // it, and the refusal reaches Save, which says so (owner, 2026-12-01,
    // WEATHER-TOKEN.3 A).
    test('a token the key store refuses leaves the saved one in use', () async {
      final c = container();
      final notifier = c.read(waqiTokenProvider.notifier);
      await notifier.ready;
      await notifier.set('waqi-old');
      keys.locked = true;
      for (final typed in ['waqi-new', '']) {
        await expectLater(
          notifier.set(typed),
          throwsA(isA<KeyringLockedException>()),
          reason: '“$typed”',
        );
        expect(c.read(waqiTokenProvider), 'waqi-old', reason: '“$typed”');
      }
      keys.locked = false;
      expect(keys.values, {WaqiTokenStore.keyRef: 'waqi-old'});
      await notifier.set('waqi-new');
      expect(c.read(waqiTokenProvider), 'waqi-new');
    });
  });

  group('backups and Delete all data', () {
    test('a backup routes the token to the key store, by its old name', () {
      expect(ConfigSecrets.isKeychainRef(WaqiTokenStore.keyRef), isTrue);
      // Still withheld from a backup's plaintext settings, and read there
      // until it has moved.
      expect(isDeclaredSecretSettingKey(WaqiTokenStore.keyRef), isTrue);
    });

    test('Delete all data deletes it, from a store that can\'t list its '
        'slots too', () async {
      final folder = Directory.systemTemp.createTempSync('waqi-wipe-');
      addTearDown(() => folder.deleteSync(recursive: true));
      await keys.write(WaqiTokenStore.keyRef, 'waqi-stored');
      expect(
        await DataWipe(
          db: db,
          keys: keys,
          supportDir: () async => folder,
          tempDir: () async => folder,
          tempIsPrivate: (_) => false,
        ).run(),
        0,
      );
      expect(keys.values, isEmpty);
    });
  });

  test('the Weather guides and DESIGN.md say where the token is kept', () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    final en = prose('website/content/en/tools/weather.md');
    expect(en, contains("A WAQI token is stored in your device's key store"));
    expect(en, isNot(contains('stored in app settings as a secret')));
    final zh = prose('website/content/zh/tools/weather.md');
    expect(zh, contains('WAQI 令牌保存在设备的密钥库中'));
    expect(zh, isNot(contains('作为秘密保存在应用设置中')));
    final design = prose('DESIGN.md');
    expect(design, contains('The WAQI token is kept in the secure key store'));
    expect(design, contains('(owner, 2026-11-30, DOC-AB17 B)'));
  });

  String prose(String path) =>
      File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  // The token is lost with the keys when Linux's key store can't read them,
  // so both notices that ask for them again, and the Troubleshooting entry
  // that quotes them, say where it is typed (owner, 2026-12-01,
  // WEATHER-TOKEN.1 A, the card's words).
  test('the key store\'s notices and the Troubleshooting guide name '
      'Weather\'s Air quality card', () {
    expect(
      en.keyStoreReenterKey,
      "A saved API key or token couldn't be read. Enter it again in "
      'Settings → Providers & models, Settings → Web access, Settings → MCP '
      "servers, Settings → Network or Weather's Air quality card.",
    );
    expect(
      en.keyStoreHardwareChanged,
      "This computer's hardware seems to have changed. For your security, "
      're-enter your API keys in Settings → Providers & models, Settings → '
      'Web access and Settings → MCP servers, your proxy\'s password in '
      "Settings → Network, and your WAQI token in Weather's Air quality "
      'card.',
    );
    expect(
      zh.keyStoreReenterKey,
      '有一个已保存的 API 密钥或令牌无法读取。请在“设置 → 服务商与模型”“设置 → 联网访问”'
      '“设置 → MCP 服务器”“设置 → 网络”或“天气”的“空气质量”卡片中重新输入。',
    );
    expect(
      zh.keyStoreHardwareChanged,
      '这台电脑的硬件似乎已更换。为了安全，请在“设置 → 服务商与模型”“设置 → 联网访问”'
      '和“设置 → MCP 服务器”中重新输入 API 密钥，在“设置 → 网络”中重新输入代理密码，'
      '并在“天气”的“空气质量”卡片中重新输入 WAQI 令牌。',
    );
    // The page and the card as the app names them.
    expect(en.weatherTitle, 'Weather');
    expect(en.weatherAirQuality, 'Air quality');
    expect(zh.weatherTitle, '天气');
    expect(zh.weatherAirQuality, '空气质量');
    expect(en.weatherTokenLabel, 'WAQI token');
    expect(zh.weatherTokenLabel, 'WAQI 令牌');

    final enGuide = prose('website/content/en/troubleshooting.md');
    expect(
      enGuide,
      contains(
        '**"This computer\'s hardware seems to have changed" or "A saved API '
        'key or token couldn\'t be read".** On Linux, keys and tokens are '
        'tied to your computer and account. Re-enter them in **Settings → '
        'Providers & models**, **Settings → Web access** and **Settings → '
        'MCP servers**, your proxy\'s password in **Settings → Network**, '
        'and your WAQI token in Weather\'s **Air quality** card.',
      ),
    );
    expect(enGuide, isNot(contains('"A saved API key couldn\'t be read"')));
    final zhGuide = prose('website/content/zh/troubleshooting.md');
    expect(
      zhGuide,
      contains(
        '**提示“这台电脑的硬件似乎已更换”或“有一个已保存的 API 密钥或令牌无法读取”。**'
        '在 Linux 上，密钥及令牌与你的电脑和账户绑定。请在**设置 → 服务商与模型**、'
        '**设置 → 联网访问**和**设置 → MCP 服务器**中重新输入密钥，在**设置 → 网络**'
        '中重新输入代理密码，并在**天气**的**空气质量**卡片中重新输入 WAQI 令牌。',
      ),
    );
    expect(zhGuide, isNot(contains('“有一个已保存的 API 密钥无法读取”')));
  });

  // A Save the key store refuses says so (WEATHER-TOKEN.3 A): the Weather
  // guides and DESIGN.md say what you see.
  test('the Weather guides and DESIGN.md say what a refused Save shows', () {
    expect(
      prose('website/content/en/tools/weather.md'),
      contains(
        "If the token or the source can't be saved, the sheet stays open "
        'with your token, so you can save again, and *"Could not save the '
        'setting."* appears; it stays in **Notifications**. Weather keeps '
        'the token and source saved before.',
      ),
    );
    expect(
      prose('website/content/zh/tools/weather.md'),
      contains(
        '如果令牌或数据源未能保存，面板会保持打开并保留你输入的令牌，可以再次保存，'
        '并显示“未能保存该设置。”，这条消息会保留在**通知**中；天气继续使用之前保存的'
        '令牌和数据源。',
      ),
    );
    expect(
      prose('DESIGN.md'),
      contains(
        'Save in the Air quality source sheet uses a token or source only '
        'once it is saved',
      ),
    );
  });

  // A backup without API keys leaves the token behind, so Back up's API
  // keys row and the Backup guide's row name it (owner, 2026-12-01,
  // WEATHER-TOKEN.2 A, the card's words).
  test('Back up\'s API keys row and the Backup guide name the WAQI token', () {
    expect(
      en.backupSecretsDesc,
      'Include provider, speech and search keys, MCP server tokens, the WAQI '
      "token and your proxy's password (with App settings) so a restore "
      'works immediately. Without them, MCP server addresses that may hold '
      'a secret are left out too.',
    );
    expect(
      zh.backupSecretsDesc,
      '包含服务商、语音与搜索密钥、MCP 服务器令牌、WAQI 令牌及代理密码（需同时包含应用设置），'
      '恢复后无需重新输入。不包含时，可能含有密钥的 MCP 服务器地址也不会备份。',
    );
    String row(String path, String start) => File(
      path,
    ).readAsLinesSync().singleWhere((line) => line.startsWith(start));
    expect(
      row('website/content/en/settings/backup.md', '| **API keys** |'),
      contains(
        "MCP server tokens, the WAQI token and your proxy's password (with "
        'App settings).',
      ),
    );
    expect(
      row('website/content/zh/settings/backup.md', '| **API 密钥** |'),
      contains('MCP 服务器令牌、WAQI 令牌及代理密码（需同时包含应用设置）。'),
    );
  });
}
