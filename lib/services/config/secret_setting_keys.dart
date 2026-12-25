/// Which `app_meta` settings keys hold credentials.
///
/// Secrets live in the secure key store, but a settings key may still hold
/// one: Weather's WAQI token, which builds before 2026-11-30 wrote to the
/// same key/value table as the user's colour scheme, stays there until
/// launch moves it to the key store (owner, 2026-11-30, DOC-AB17 B). Such
/// keys need to be told apart from everything else in the table, and the
/// answer drives two decisions at once --- such a key is withheld from the
/// plaintext `settings` section of a backup, and it is collected into the
/// encrypted `secrets` section.
///
/// Because one predicate decides both, a wrong answer is wrong twice over: a
/// credential mistaken for a preference is written to a file in the clear,
/// and a preference mistaken for a credential is diverted into a section the
/// user may decline to restore. So membership is DECLARED here rather than
/// guessed from the shape of the name --- `chat.tokenLimit` and
/// `ui.passwordVisible` read like credentials and are not.
library;

/// A settings key whose value is a credential.
class SecretSettingKey {
  const SecretSettingKey(this.key, {required this.description});

  /// The `app_meta` key, exactly as written to the settings table.
  final String key;

  /// What the credential is for, so a reader of this list can tell whether a
  /// given entry still belongs here.
  final String description;
}

/// Every settings key known to hold a credential.
///
/// Add an entry here when a new setting stores one. Nothing else needs
/// changing: export, redaction, and restore all read this list.
const List<SecretSettingKey> kSecretSettingKeys = [
  // In the key store under the same name (WaqiTokenStore.keyRef); listed
  // for a copy an earlier build left in the table until it moves.
  SecretSettingKey(
    'weather.waqiToken',
    description: 'WAQI (aqicn.org) API token for ground-station air quality',
  ),
];

final Set<String> _declared = {for (final e in kSecretSettingKeys) e.key};

/// Whether [key] is a declared credential.
bool isDeclaredSecretSettingKey(String key) => _declared.contains(key);

/// Whether [key] merely LOOKS like a credential.
///
/// The backstop for a secret someone adds without declaring it. It is
/// deliberately eager, and therefore unfit to decide on its own that a value
/// IS a secret: `chat.tokenLimit` and `ui.passwordVisible` both trip it.
/// [suspectsUndeclaredSecret] pairs it with the declared list to separate the
/// two cases.
bool looksLikeSecretSettingKey(String key) {
  final k = key.toLowerCase();
  return k.contains('apikey') ||
      k.contains('api_key') ||
      k.contains('token') ||
      k.contains('secret') ||
      k.contains('password') ||
      k.contains('credential');
}

/// Whether [key] looks like a credential but was never declared one.
///
/// True only for the case that should not happen: a key matching the naming
/// heuristic with no entry in [kSecretSettingKeys]. Either it is a secret
/// nobody registered, or it is an innocent setting whose name is misleading.
/// The caller decides which --- see `ConfigService.debugAuditSecretKeys`.
bool suspectsUndeclaredSecret(String key) =>
    !isDeclaredSecretSettingKey(key) && looksLikeSecretSettingKey(key);
