import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/settings_repo.dart';
import '../../data/secure/secure_key_store.dart';
import '../../data/secure/secure_key_store_provider.dart';
import 'network_proxy.dart';
import 'proxy_settings.dart';
import 'proxy_tunnel.dart';

/// Where Settings › Network's proxy is kept: its fields in the settings
/// table, its password in the secure key store, as provider keys are.
///
/// A backup carries the fields with the other settings and the password
/// only with the keys, as a provider's key travels (owner, 2026-11-26,
/// proxy backups B). The proxy is a destination for every connection, so
/// a restore that would change it asks first, as for a provider's address,
/// and the password follows that answer (`ConfigService`'s backup consent).
class ProxySettingsStore {
  ProxySettingsStore(this._settings, this._keys);

  final SettingsRepo _settings;
  final SecureKeyStore _keys;

  /// Every settings key of the proxy starts with this.
  static const prefix = SettingsRepo.proxyPrefix;
  static const enabledKey = '${prefix}enabled';
  static const kindKey = '${prefix}kind';
  static const hostKey = '${prefix}host';
  static const portKey = '${prefix}port';
  static const usernameKey = '${prefix}username';
  static const bypassKey = '${prefix}bypass';

  /// The secure key store slot of the password.
  static const passwordRef = '${prefix}password';

  /// Whether [key] is one of the proxy's settings.
  static bool isProxyKey(String key) => key.startsWith(prefix);

  /// The proxy [values] (settings keys to their stored text, as the
  /// settings table or a backup's settings hold them) describe, without its
  /// password. A value that isn't text (a hand-made backup's `true` or
  /// `3128`) reads as its text, as a restore writes it.
  static ProxySettings fromEntries(Map<String, Object?> values) {
    String text(String key) => values[key]?.toString() ?? '';
    return ProxySettings(
      enabled: text(enabledKey) == 'true',
      kind: ProxyKind.values.asNameMap()[text(kindKey)] ?? ProxyKind.http,
      host: text(hostKey),
      port: int.tryParse(text(portKey)),
      username: text(usernameKey),
      bypass: text(bypassKey),
    );
  }

  /// One line naming the proxy, as a backup's consent shows it:
  /// `socks5://me@127.0.0.1:1080`.
  static String describe(ProxySettings s) =>
      '${s.kind == ProxyKind.http ? 'http' : 'socks5'}://'
      '${s.hasCredentials ? '${s.username}@' : ''}${s.address}';

  Future<ProxySettings> load() async {
    final values = await _settings.entriesWithPrefix(prefix);
    final username = values[usernameKey] ?? '';
    var password = '';
    // Only a user name sends credentials, so only then is the key store
    // asked: a proxy without one never touches it. A password it can't
    // read (a locked keyring) loads as empty and stays stored ([save]).
    // Whether one is stored is asked first, as for MCP tokens (DATA-25,
    // REG-263 line 15): a password never stored (a SOCKS5 proxy saved
    // without one, a restore without API keys) raises no "couldn't be
    // read" notice on Linux, while a stored one that can't be read still
    // does (owner, 2026-11-28, DATA-64.1 A).
    if (username.isNotEmpty) {
      try {
        if (await _keys.has(passwordRef)) {
          password = await _keys.read(passwordRef) ?? '';
        }
      } on Object catch (e) {
        // A locked keyring: the proxy then refuses the empty password,
        // and says so, rather than Buddy going around it.
        AppLog.warn('network', 'proxy password unreadable: $e');
      }
    }
    return ProxySettings(
      enabled: values[enabledKey] == 'true',
      kind: ProxyKind.values.asNameMap()[values[kindKey]] ?? ProxyKind.http,
      host: values[hostKey] ?? '',
      port: int.tryParse(values[portKey] ?? ''),
      username: username,
      password: password,
      bypass: values[bypassKey] ?? '',
    );
  }

  /// Saves [next]: the password first, so a key store that can't take it
  /// leaves the saved settings as they were.
  ///
  /// The key store is written or emptied only when the credentials changed
  /// from [previous], what was saved before (null: not known, so always):
  /// a user name added or cleared, or another password. A password the key
  /// store couldn't read at launch loads as empty ([load]); saving another
  /// field, or turning the proxy off, leaves it stored for the next launch
  /// to read, and a key store in error stops neither.
  Future<void> save(ProxySettings next, {ProxySettings? previous}) async {
    final credentialsChanged =
        previous == null ||
        previous.hasCredentials != next.hasCredentials ||
        previous.password != next.password;
    if (credentialsChanged) {
      if (next.hasCredentials && next.password.isNotEmpty) {
        await _keys.write(passwordRef, next.password);
      } else {
        await _keys.delete(passwordRef);
      }
    }
    await _settings.setAll({
      enabledKey: '${next.enabled}',
      kindKey: next.kind.name,
      hostKey: next.host,
      portKey: next.port?.toString() ?? '',
      usernameKey: next.username,
      bypassKey: next.bypass,
    });
  }
}

final proxySettingsStoreProvider = Provider<ProxySettingsStore>(
  (ref) => ProxySettingsStore(
    ref.watch(settingsRepoProvider),
    ref.watch(secureKeyStoreProvider),
  ),
);

/// The proxy the app's connections take; tests give their own.
final networkProxyProvider = Provider<NetworkProxy>(
  (ref) => NetworkProxy.instance,
);

/// The Test button's check of a draft: how long the test host took to
/// answer through it; cancelling [cancel] ends its request.
typedef ProxyTester =
    Future<Duration> Function(ProxySettings draft, TunnelAttempt cancel);

/// The page's [ProxyTester]. Tests replace it; only a tap runs the real one.
final proxyTesterProvider = Provider<ProxyTester>(
  (ref) =>
      (draft, cancel) =>
          ref.read(networkProxyProvider).test(draft, cancel: cancel),
);

/// The saved proxy. Loading it applies it to [networkProxyProvider]'s
/// proxy, which holds every connection until then (`main`); [save] applies
/// what it saved.
class ProxySettingsNotifier extends AsyncNotifier<ProxySettings> {
  @override
  Future<ProxySettings> build() async {
    final store = ref.read(proxySettingsStoreProvider);
    final proxy = ref.read(networkProxyProvider);
    final loaded = await store.load();
    proxy.apply(loaded);
    return loaded;
  }

  Future<void> save(ProxySettings next) async {
    await ref
        .read(proxySettingsStoreProvider)
        .save(next, previous: state.asData?.value);
    ref.read(networkProxyProvider).apply(next);
    if (ref.mounted) state = AsyncData(next);
  }
}

final proxySettingsProvider =
    AsyncNotifierProvider<ProxySettingsNotifier, ProxySettings>(
      ProxySettingsNotifier.new,
    );
