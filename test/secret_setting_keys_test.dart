import 'package:buddy/services/config/config_secrets.dart';
import 'package:buddy/services/config/secret_setting_keys.dart';
import 'package:flutter_test/flutter_test.dart';

/// Which settings keys hold credentials is DECLARED, not inferred from the
/// name. These pin the distinction at the unit level; config_secrets_test.dart
/// pins what it means for an actual backup.
void main() {
  group('the registry', () {
    test('a declared key is a secret', () {
      expect(isDeclaredSecretSettingKey('weather.waqiToken'), isTrue);
    });

    test('a name that merely reads like one is not', () {
      // The whole reason the registry exists: each of these trips the naming
      // heuristic, and none of them is a credential.
      for (final key in const [
        'chat.tokenLimit',
        'ui.passwordVisible',
        'convert.apikeyHintDismissed',
        'scribe.secretSauceEnabled',
      ]) {
        expect(isDeclaredSecretSettingKey(key), isFalse, reason: key);
      }
    });

    test('every declared key says what it is for', () {
      // Without it, a later reader cannot tell whether an entry still belongs.
      for (final entry in kSecretSettingKeys) {
        expect(entry.key, isNotEmpty);
        expect(entry.description, isNotEmpty, reason: entry.key);
      }
    });

    test('no key is declared twice', () {
      final keys = [for (final e in kSecretSettingKeys) e.key];
      expect(keys.toSet().length, keys.length);
    });
  });

  group('the naming backstop', () {
    test('catches the shapes a credential is usually given', () {
      for (final key in const [
        'foo.apiKey',
        'foo.api_key',
        'foo.someToken',
        'foo.clientSecret',
        'foo.password',
        'foo.credential',
      ]) {
        expect(looksLikeSecretSettingKey(key), isTrue, reason: key);
      }
    });

    test('leaves an ordinary preference alone', () {
      for (final key in const [
        'ui.themeMode',
        'chat.defaultModel',
        'weather.unit',
        'translate.history',
      ]) {
        expect(looksLikeSecretSettingKey(key), isFalse, reason: key);
      }
    });

    test('a declared key is never also a suspect', () {
      for (final entry in kSecretSettingKeys) {
        expect(suspectsUndeclaredSecret(entry.key), isFalse, reason: entry.key);
      }
    });

    test('an undeclared lookalike is a suspect', () {
      expect(suspectsUndeclaredSecret('chat.tokenLimit'), isTrue);
      expect(suspectsUndeclaredSecret('ui.themeMode'), isFalse);
    });
  });

  group('routing a restored secret back', () {
    // A backup may carry a settings key that today's registry does not list.
    // Routing by ref SHAPE rather than by registry membership keeps it out of
    // the keychain, where the app would never read it and the user could
    // never delete it.
    test('the keychain forms are recognised', () {
      expect(ConfigSecrets.isKeychainRef('p_openai.key'), isTrue);
      expect(ConfigSecrets.isKeychainRef('search.exa.0'), isTrue);
      expect(ConfigSecrets.isKeychainRef('search.brave.11'), isTrue);
    });

    test('a settings key is not one, declared or not', () {
      expect(ConfigSecrets.isKeychainRef('weather.someFutureToken'), isFalse);
    });

    // Weather's WAQI token lives in the key store, under the name the
    // settings table gave it, so a backup's keys section still names it so
    // (owner, 2026-11-30, DOC-AB17 B).
    test('the WAQI token is a key store slot, though declared', () {
      expect(ConfigSecrets.isKeychainRef('weather.waqiToken'), isTrue);
      expect(isDeclaredSecretSettingKey('weather.waqiToken'), isTrue);
    });

    test('a search-shaped name that is not a key slot is not one', () {
      // `search.<engine>.<n>` is a key slot; the engine's other settings are
      // ordinary values that happen to share the prefix.
      expect(ConfigSecrets.isKeychainRef('search.exa.overrideOn'), isFalse);
      expect(ConfigSecrets.isKeychainRef('search.engineOrder'), isFalse);
    });
  });
}
