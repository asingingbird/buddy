// Where Settings › Network's proxy is kept (owner, 2026-11-26): its fields
// in the settings table, its password in the secure key store. A backup
// carries the fields with the settings and the password only with the keys
// (proxy backups B); a restore asks before it changes this device's proxy,
// writes the password only with the proxy it belongs to, and refuses a
// proxy turned on that Settings › Network would refuse as damaged.
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/file_secure_key_store.dart';
import 'package:buddy/data/secure/linux_hardware_id.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_container.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_secrets.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/network/proxy_settings.dart';
import 'package:buddy/services/network/proxy_settings_store.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys implements EnumerableSecureKeyStore {
  final values = <String, String>{};
  var reads = 0;
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async {
    reads++;
    return values[keyRef];
  }

  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
  @override
  Future<Set<String>> keyRefs() async => values.keys.toSet();
}

/// A computer's identity for Linux's key file, fixed for a test.
LinuxHardwareId _hardware(String machine) => LinuxHardwareId(
  appSalt: 'test.salt',
  sources: HardwareSources(
    machineId: () async => machine,
    uid: () => 1000,
    cpuModel: () async => 'cpu-1',
    boardId: () async => 'board-1',
    primaryMac: () async => 'aa:bb:cc:dd:ee:ff',
    rootDiskId: () async => 'disk-1',
  ),
);

const _proxy = ProxySettings(
  enabled: true,
  kind: ProxyKind.socks5,
  host: 'proxy.example.test',
  port: 1080,
  username: 'me',
  password: 'hunter2-secret',
  bypass: '*.corp.example, 10.0.0.0/8',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _Keys keys;
  late SettingsRepo settings;
  late ProxySettingsStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
    settings = SettingsRepo(db);
    store = ProxySettingsStore(settings, keys);
  });
  tearDown(() => db.close());

  test('saving keeps the password in the key store, never the settings '
      'table, and loading brings every field back', () async {
    await store.save(_proxy);
    expect(keys.values, {ProxySettingsStore.passwordRef: 'hunter2-secret'});
    final rows = await settings.allEntries();
    expect(rows.keys, everyElement(startsWith('network.proxy.')));
    expect(jsonEncode(rows), isNot(contains('hunter2-secret')));
    expect(rows[ProxySettingsStore.hostKey], 'proxy.example.test');
    expect(await ProxySettingsStore(settings, keys).load(), _proxy);
  });

  test('with no user name the key store is neither kept nor asked', () async {
    await store.save(_proxy);
    await store.save(_proxy.copyWith(username: '', password: ''));
    expect(keys.values, isEmpty);
    keys.reads = 0;
    final loaded = await store.load();
    expect(loaded.hasCredentials, isFalse);
    expect(keys.reads, 0);
  });

  test('nothing saved loads as off', () async {
    expect(await store.load(), ProxySettings.off);
  });

  test('a backup carries the proxy\'s settings, not its password', () {
    for (final key in [
      ProxySettingsStore.enabledKey,
      ProxySettingsStore.kindKey,
      ProxySettingsStore.hostKey,
      ProxySettingsStore.portKey,
      ProxySettingsStore.usernameKey,
      ProxySettingsStore.bypassKey,
    ]) {
      expect(SettingsRepo.isBackedUp(key), isTrue, reason: key);
      expect(ProxySettingsStore.isProxyKey(key), isTrue, reason: key);
    }
    // The password is a key store slot, restored with the keys.
    expect(ConfigSecrets.isKeychainRef(ProxySettingsStore.passwordRef), isTrue);
    expect(
      ConfigSecrets.providerIdFromKeyRef(ProxySettingsStore.passwordRef),
      isNull,
    );
  });

  // On Linux the key store is a file, and reading a slot it doesn't hold
  // raises "A saved API key couldn't be read", once a run. A proxy with a
  // user name asks first whether a password is stored, so one never stored
  // (a SOCKS5 proxy saved without one, a restore without API keys) raises
  // nothing, and one stored that can't be read still does (owner,
  // 2026-11-28, DATA-64.1 A; REG-263 line 15 did so for MCP tokens).
  group('with Linux\'s key file', () {
    late Directory dir;
    var missing = 0;
    FileSecureKeyStore file({String machine = 'm-1'}) => FileSecureKeyStore(
      resolvePath: () async => '${dir.path}/secure_store.enc',
      hardwareId: _hardware(machine),
      onKeyMissing: () => missing++,
    );
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('proxy-key-file-');
      missing = 0;
    });
    tearDown(() => dir.delete(recursive: true));

    test('a SOCKS5 proxy with a user name and no password loads, at the '
        'next launch, without the key notice', () async {
      const socks = ProxySettings(
        enabled: true,
        kind: ProxyKind.socks5,
        host: '127.0.0.1',
        port: 1080,
        username: 'me',
      );
      await ProxySettingsStore(settings, file()).save(socks);
      // Another key in the file, as on a device with a provider.
      await file().write('p1.key', 'sk-test');
      expect(await ProxySettingsStore(settings, file()).load(), socks);
      expect(missing, 0);
    });

    test('a stored password loads, and one this computer can\'t read '
        'still raises the notice', () async {
      await ProxySettingsStore(settings, file()).save(_proxy);
      expect(await ProxySettingsStore(settings, file()).load(), _proxy);
      expect(missing, 0);
      // The data folder copied to another computer.
      final elsewhere = await ProxySettingsStore(
        settings,
        file(machine: 'm-2'),
      ).load();
      expect(elsewhere, _proxy.copyWith(password: ''));
      expect(missing, 1);
    });
  });

  // And Weather's Air quality card, for the WAQI token, since the owner's
  // WEATHER-TOKEN.1 A (2026-12-01).
  test('DATA-64.1 A: the key notices and the troubleshooting page name '
      'Settings → Network, where the proxy\'s password is typed', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));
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
    String page(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      page('website/content/en/troubleshooting.md'),
      contains(
        'On Linux, keys and tokens are tied to your computer and account. '
        'Re-enter them in **Settings → Providers & models**, **Settings → '
        'Web access** and **Settings → MCP servers**, your proxy\'s '
        'password in **Settings → Network**, and your WAQI token in '
        "Weather's **Air quality** card.",
      ),
    );
    expect(
      page('website/content/zh/troubleshooting.md'),
      contains(
        '在 Linux 上，密钥及令牌与你的电脑和账户绑定。请在**设置 → 服务商与模型**、'
        '**设置 → 联网访问**和**设置 → MCP 服务器**中重新输入密钥，在'
        '**设置 → 网络**中重新输入代理密码，并在**天气**的**空气质量**卡片中重新输入 '
        'WAQI 令牌。',
      ),
    );
  });

  // A keys-only backup leaves the password out (DATA-62.7 A), so Back up's
  // API keys row, shown whatever App settings is, names the password with
  // App settings, in the Backup guide's words (owner, 2026-11-28,
  // DATA-64.4 A).
  test('Back up\'s API keys row names the proxy\'s password with App '
      'settings, as the guide\'s row does, in English and Chinese', () {
    String row(String path, String start) => File(
      path,
    ).readAsLinesSync().singleWhere((line) => line.startsWith(start));
    for (final (locale, clause, guide, start) in [
      (
        'en',
        "MCP server tokens, the WAQI token and your proxy's password (with "
            'App settings) so a restore works immediately.',
        'website/content/en/settings/backup.md',
        '| **API keys** |',
      ),
      (
        'zh',
        'MCP 服务器令牌、WAQI 令牌及代理密码（需同时包含应用设置），恢复后无需重新输入。',
        'website/content/zh/settings/backup.md',
        '| **API 密钥** |',
      ),
    ]) {
      final text = lookupAppLocalizations(Locale(locale)).backupSecretsDesc;
      expect(text, contains(clause), reason: locale);
      final password = locale == 'en' ? "your proxy's password" : '代理密码';
      final withSettings = locale == 'en'
          ? ' (with App settings)'
          : '（需同时包含应用设置）';
      // Named once, and only with the App settings clause.
      expect(password.allMatches(text), hasLength(1), reason: locale);
      expect(text, contains('$password$withSettings'), reason: locale);
      expect(row(guide, start), contains('$password$withSettings'));
    }
  });

  // Proxy backups B (owner, 2026-11-26): the settings travel as settings,
  // the password only with the keys, and a restore that would change this
  // device's proxy asks first, as a provider's new address does.
  group('a backup', () {
    late Directory root;
    late AppDatabase target;
    late _Keys targetKeys;
    late PathProviderPlatform previous;
    ConfigService config(AppDatabase on, SecureKeyStore k) => ConfigService(
      ProviderRepo(on),
      SessionRepo(on),
      DrawingsRepo(on),
      AttachmentStore(on),
      null,
      SettingsRepo(on),
      null,
      CallRepo(on),
      k,
    );
    setUp(() async {
      root = await Directory.systemTemp.createTemp('proxy-backup-');
      previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      target = AppDatabase(NativeDatabase.memory());
      targetKeys = _Keys();
    });
    tearDown(() async {
      await target.close();
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });

    Future<File> export({bool withKeys = true}) async {
      final plan = await config(
        db,
        keys,
      ).prepareBackup(BackupSelection(secrets: withKeys));
      final file = File(
        '${root.path}/backup-${withKeys ? 'keys' : 'nokeys'}.bbk',
      );
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        iterations: 100000,
      );
      return file;
    }

    ProxySettingsStore targetStore() =>
        ProxySettingsStore(SettingsRepo(target), targetKeys);

    test('holds the proxy with the settings, its password only with the '
        'keys', () async {
      await store.save(_proxy);
      final text = await config(db, keys).exportConfig();
      expect(text, contains('"network.proxy.host": "proxy.example.test"'));
      expect(text, isNot(contains('hunter2-secret')));
      final plain = await config(
        db,
        keys,
      ).prepareBackup(const BackupSelection());
      expect(plain.secrets, isEmpty);
      final withKeys = await config(
        db,
        keys,
      ).prepareBackup(const BackupSelection(secrets: true));
      expect(withKeys.secrets, {
        ProxySettingsStore.passwordRef: 'hunter2-secret',
      });
      // Keys without App settings: the backup has no proxy for the
      // password to restore with, so it isn't copied (owner, 2026-11-27,
      // DATA-62.7 A), and the file holds no key to offer.
      final keysOnly = await config(
        db,
        keys,
      ).prepareBackup(const BackupSelection(settings: false, secrets: true));
      expect(keysOnly.secrets, isEmpty);
    });

    for (final mode in ImportMode.values) {
      test('restored ($mode) with the proxy approved, sets it and its '
          'password', () async {
        await store.save(_proxy);
        final file = await export();
        final asked = <BackupDestinationChange>[];
        await config(target, targetKeys).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          mode: mode,
          resolveDestinations: (changes) async {
            asked.addAll(changes);
            return {
              for (final c in changes)
                if (c.kind == 'proxy') c.token,
            };
          },
        );
        final change = asked.singleWhere((c) => c.kind == 'proxy');
        expect(change.oldUrl, isNull);
        expect(change.newUrl, 'socks5://me@proxy.example.test:1080');
        expect(change.newOverride, '*.corp.example, 10.0.0.0/8');
        expect(await targetStore().load(), _proxy);
      });

      test('restored ($mode) with the proxy declined, keeps this device\'s '
          'and takes no password', () async {
        await store.save(_proxy);
        final file = await export();
        const mine = ProxySettings(enabled: true, host: '10.0.0.9', port: 3128);
        await targetStore().save(mine);
        await SettingsRepo(target).setString('ui.theme', 'light');
        await config(target, targetKeys).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          mode: mode,
          resolveDestinations: (changes) async => const {},
        );
        expect(await targetStore().load(), mine);
        expect(targetKeys.values, isEmpty);
      });
    }

    // Its password isn't in the backup's settings, so the check a restore
    // makes leaves it out; one the page now refuses (CH-9 B, a password
    // saved before) restores and keeps working, tunnelled.
    test('an HTTP proxy with a username restores, its password one the '
        'page would refuse now', () async {
      const http = ProxySettings(
        enabled: true,
        host: '10.0.0.8',
        port: 3128,
        username: 'me',
        password: 'pa;ss',
      );
      await store.save(http);
      final file = await export();
      await config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: (changes) async => {
          for (final c in changes) c.token,
        },
      );
      expect(await targetStore().load(), http);
    });

    test('the same proxy restores its password without asking', () async {
      await store.save(_proxy);
      final file = await export();
      await targetStore().save(_proxy.copyWith(password: ''));
      final asked = <BackupDestinationChange>[];
      await config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: (changes) async {
          asked.addAll(changes);
          return const {};
        },
      );
      expect(asked.where((c) => c.kind == 'proxy'), isEmpty);
      expect(await targetStore().load(), _proxy);
    });

    test(
      'restoring only the keys leaves the proxy and its password out',
      () async {
        await store.save(_proxy);
        final file = await export();
        await config(target, targetKeys).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          scopes: const {'providers'},
          resolveDestinations: (changes) async => {
            for (final c in changes) c.token,
          },
        );
        expect(await targetStore().load(), ProxySettings.off);
        expect(targetKeys.values, isEmpty);
      },
    );

    test('a backup without keys sets the proxy, and its password waits to '
        'be typed', () async {
      await store.save(_proxy);
      final file = await export(withKeys: false);
      await config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: (changes) async => {
          for (final c in changes) c.token,
        },
      );
      expect(await targetStore().load(), _proxy.copyWith(password: ''));
    });

    // Its password waits without the Linux key notice at every launch
    // (owner, 2026-11-28, DATA-64.1 A).
    test('a proxy restored without keys loads on Linux without the key '
        'notice', () async {
      const http = ProxySettings(
        enabled: true,
        host: '10.0.0.8',
        port: 3128,
        username: 'me',
        password: 'pa-ss',
      );
      await store.save(http);
      final file = await export(withKeys: false);
      var missing = 0;
      FileSecureKeyStore linux() => FileSecureKeyStore(
        resolvePath: () async => '${root.path}/secure_store.enc',
        hardwareId: _hardware('m-1'),
        onKeyMissing: () => missing++,
      );
      await linux().write('p1.key', 'sk-test');
      await config(target, linux()).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: (changes) async => {
          for (final c in changes) c.token,
        },
      );
      for (var launch = 0; launch < 2; launch++) {
        expect(
          await ProxySettingsStore(SettingsRepo(target), linux()).load(),
          http.copyWith(password: ''),
        );
      }
      expect(missing, 0);
    });

    test('a backup whose proxy is off asks before turning this device\'s '
        'off', () async {
      await store.save(_proxy.copyWith(enabled: false));
      final file = await export();
      const mine = ProxySettings(enabled: true, host: '10.0.0.9', port: 3128);
      await targetStore().save(mine);
      final asked = <BackupDestinationChange>[];
      await config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: (changes) async {
          asked.addAll(changes);
          return const {};
        },
      );
      final change = asked.singleWhere((c) => c.kind == 'proxy');
      expect(change.oldUrl, 'http://10.0.0.9:3128');
      expect(change.newUrl, isEmpty);
      expect(await targetStore().load(), mine);
      await config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: (changes) async => {
          for (final c in changes) c.token,
        },
      );
      expect((await targetStore().load()).enabled, isFalse);
    });

    test('a proxy off here and in the backup restores its fields without '
        'asking: no connection changes way', () async {
      await store.save(_proxy.copyWith(enabled: false));
      final file = await export();
      final asked = <BackupDestinationChange>[];
      await config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: (changes) async {
          asked.addAll(changes);
          return const {};
        },
      );
      expect(asked.where((c) => c.kind == 'proxy'), isEmpty);
      expect(await targetStore().load(), _proxy.copyWith(enabled: false));
    });

    test(
      'a restore without a consent step keeps this device\'s proxy',
      () async {
        await store.save(_proxy);
        final file = await export();
        await config(
          target,
          targetKeys,
        ).importBackup(file, 'Tr0ubad0ur&3', target);
        expect(await targetStore().load(), ProxySettings.off);
        expect(targetKeys.values, isEmpty);
      },
    );

    // DATA-62 line 9: a proxy turned on that Settings › Network would
    // refuse is in no backup Buddy wrote, so the file is refused as damaged
    // before anything is written, as a damaged MCP server row is (UNC-313).
    final damaged = <String, Map<String, String>>{
      'no port': {ProxySettingsStore.portKey: ''},
      'a port that isn\'t a number': {ProxySettingsStore.portKey: '3128x'},
      'port 99999 and a host with a space': {
        ProxySettingsStore.hostKey: 'bad host',
        ProxySettingsStore.portKey: '99999',
      },
      'an HTTP user name with a colon': {
        ProxySettingsStore.usernameKey: 'me:you',
      },
      'a direct list it can\'t read': {
        ProxySettingsStore.bypassKey: 'http://[::1',
      },
    };
    Future<void> handMade(Map<String, String> fields, {bool on = true}) =>
        settings.setAll({
          ProxySettingsStore.enabledKey: '$on',
          ProxySettingsStore.kindKey: 'http',
          ProxySettingsStore.hostKey: 'proxy.example.test',
          ProxySettingsStore.portKey: '3128',
          ProxySettingsStore.usernameKey: '',
          ProxySettingsStore.bypassKey: '',
          ...fields,
        });
    for (final MapEntry(key: name, value: fields) in damaged.entries) {
      test('a backup whose proxy is on with $name is refused as damaged, '
          'nothing written', () async {
        await handMade(fields);
        final file = await export();
        var asked = false;
        await expectLater(
          config(target, targetKeys).importBackup(
            file,
            'Tr0ubad0ur&3',
            target,
            resolveDestinations: (changes) async {
              asked = true;
              return {for (final c in changes) c.token};
            },
          ),
          throwsA(isA<BackupCorruptException>()),
        );
        expect(asked, isFalse);
        expect(await SettingsRepo(target).allEntries(), isEmpty);
        expect(await targetStore().load(), ProxySettings.off);
      });
    }

    test('a backup whose proxy is off keeps its fields as they are: no '
        'connection takes them', () async {
      await handMade(damaged['no port']!, on: false);
      final file = await export();
      await config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: (changes) async => {
          for (final c in changes) c.token,
        },
      );
      final restored = await targetStore().load();
      expect(restored.enabled, isFalse);
      expect(restored.host, 'proxy.example.test');
    });

    test('a backup\'s proxy reads as a restore writes it: a value that '
        'isn\'t text, as its text', () {
      expect(
        ProxySettingsStore.fromEntries({
          ProxySettingsStore.enabledKey: true,
          ProxySettingsStore.kindKey: 'socks5',
          ProxySettingsStore.hostKey: 'proxy.example.test',
          ProxySettingsStore.portKey: 1080,
        }),
        const ProxySettings(
          enabled: true,
          kind: ProxyKind.socks5,
          host: 'proxy.example.test',
          port: 1080,
        ),
      );
    });
  });

  test('Delete all data deletes the password too', () async {
    final support = Directory.systemTemp.createTempSync('proxy-wipe-');
    addTearDown(() => support.delete(recursive: true));
    await store.save(_proxy);
    // A key store that can't list its slots still loses the password.
    final unlisted = _Unlisted(keys);
    await DataWipe(
      db: db,
      keys: unlisted,
      supportDir: () async => support,
      tempDir: () async => support,
      tempIsPrivate: (_) => true,
    ).run();
    expect(keys.values, isEmpty);
    expect(await settings.allEntries(), isEmpty);
  });
}

class _Unlisted implements SecureKeyStore {
  _Unlisted(this._inner);
  final SecureKeyStore _inner;
  @override
  Future<void> write(String keyRef, String secret) =>
      _inner.write(keyRef, secret);
  @override
  Future<String?> read(String keyRef) => _inner.read(keyRef);
  @override
  Future<bool> has(String keyRef) => _inner.has(keyRef);
  @override
  Future<void> delete(String keyRef) => _inner.delete(keyRef);
}
