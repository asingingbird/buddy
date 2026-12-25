/// Strong passphrase rules for every new backup.
///
/// Private history deserves the same protection as credentials. Existing
/// backups still import with their original passphrase, without this validation.
library;

import 'common_passwords.dart';

/// A rule the passphrase did not satisfy.
///
/// Returned as a list rather than a first failure so the UI can show everything
/// still missing: fixing one rule at a time, with a fresh complaint each round,
/// is how a person ends up at `Password1!`.
enum PassphraseFlaw {
  tooShort,
  noUppercase,
  noLowercase,
  noDigit,
  noSymbol,
  common,
}

/// The shortest passphrase accepted for a new backup.
const int kMinBackupPassphraseLength = 10;

/// The worst offenders, for when the bundled list has not loaded yet.
///
/// [CommonPasswords] reads 10,000 entries from an asset, which is async and
/// may not have completed the first time a validator runs. Without this, a
/// passphrase typed in that window would be judged on composition alone —
/// and `Password1!` satisfies every composition rule there is.
const Set<String> _kFallbackPassphrases = {
  'password',
  'password1',
  'password12',
  'password123',
  'passw0rd',
  'p@ssword',
  'p@ssw0rd',
  'qwerty',
  'qwertyuiop',
  'qwerty123',
  'qwerty12345',
  '1234567890',
  '123456789',
  'iloveyou',
  'admin123',
  'letmein123',
  'welcome123',
  'monkey123',
  'dragon123',
  'football123',
  'abc123456',
  'changeme',
  'secret123',
  'trustno1',
  // The unleeted form of `trustno1`: folding rewrites `1` as `l`, so the
  // original spelling alone would never be matched once folded.
  'trustnol',
  'sunshine',
  'princess',
  'starwars',
  'whatever',
  'zaq12wsx',
  'qazwsxedc',
  '1qaz2wsx',
};

/// Everything wrong with [passphrase], empty when it is acceptable.
///
/// Every new backup export checks this, including backups without secrets.
List<PassphraseFlaw> passphraseFlaws(String passphrase) {
  final flaws = <PassphraseFlaw>[];

  if (passphrase.length < kMinBackupPassphraseLength) {
    flaws.add(PassphraseFlaw.tooShort);
  }
  if (!passphrase.contains(RegExp(r'[A-Z]'))) {
    flaws.add(PassphraseFlaw.noUppercase);
  }
  if (!passphrase.contains(RegExp(r'[a-z]'))) {
    flaws.add(PassphraseFlaw.noLowercase);
  }
  if (!passphrase.contains(RegExp(r'[0-9]'))) {
    flaws.add(PassphraseFlaw.noDigit);
  }
  // Punctuation or a mark, per Unicode -- NOT merely "outside A-Za-z0-9".
  // Defining it by exclusion credited `ñ` and `密` as symbols, so a passphrase
  // in the user's own language passed a rule that was never checked.
  if (!passphrase.contains(RegExp(r'[\p{P}\p{S}]', unicode: true))) {
    flaws.add(PassphraseFlaw.noSymbol);
  }
  if (_isCommon(passphrase)) {
    flaws.add(PassphraseFlaw.common);
  }

  return flaws;
}

/// Whether [passphrase] may protect any new backup export.
bool isPassphraseStrongEnough(String passphrase) =>
    passphraseFlaws(passphrase).isEmpty;

/// Matches a known-bad password through the dressing people add to satisfy a
/// composition rule.
///
/// `P@ssw0rd!` is `password` with the substitutions everyone makes and a
/// trailing symbol. Comparing raw strings would miss it, so the candidate is
/// folded — lowercased, unsubstituted, stripped of trailing punctuation and
/// digits, and of trailing punctuation alone — before the list is consulted,
/// both as typed and with its leading punctuation and symbols stripped
/// (`!!!Catch22` is `catch22`; owner, 2026-11-30, DATA-68.8 B).
/// Undoes the character substitutions people make to satisfy a composition
/// rule, so `p@ssw0rd` is compared as `password`.
String _unleet(String lower) => lower
    .replaceAll('@', 'a')
    .replaceAll('\$', 's')
    .replaceAll('0', 'o')
    .replaceAll('1', 'l')
    .replaceAll('3', 'e')
    .replaceAll('4', 'a')
    .replaceAll('5', 's')
    .replaceAll('7', 't');

/// The forms of [lower], a passphrase in lower case, the list is consulted
/// for: the whole string, and the whole string minus the decoration added at
/// its end, each as typed and unsubstituted.
Set<String> _commonForms(String lower) {
  final unleeted = _unleet(lower);

  // Only ever the WHOLE string, or the whole string minus the decoration added
  // to satisfy the composition rules. Matching a leading fragment instead
  // would reject `Master-Chief-99!` and `Summer-Rain-42!`, because the list's
  // 10,000 entries include 6,340 ordinary words that a good passphrase is
  // entitled to begin with.
  // `Password1!` and `sunshine!!` are a listed password with the decoration a
  // rules dialog demanded, which is the same guess with extra typing. The
  // decoration is stripped BEFORE unleeting as well as after: folding rewrites
  // a trailing `1` as `l`, so `p@ssw0rd!1` would otherwise become
  // `password!l` — no longer strippable, and no longer the word it just
  // revealed.
  // A listed password can end in digits of its own (`catch22`, `icu812`):
  // stripping those with the decoration leaves `catch`, which is not the
  // listed entry, so the punctuation and symbols alone are stripped as well.
  final core = lower.replaceAll(RegExp(r'[^a-z]+$'), '');
  final undecorated = lower.replaceAll(RegExp(r'[^a-z0-9]+$'), '');
  return {
    lower,
    unleeted,
    core,
    _unleet(core),
    unleeted.replaceAll(RegExp(r'[^a-z]+$'), ''),
    undecorated,
    _unleet(undecorated),
  };
}

bool _isCommon(String passphrase) {
  final lower = passphrase.toLowerCase();
  // Symbols in front of a listed password are the same guess with extra
  // typing as symbols after it (owner, 2026-11-30, DATA-68.8 B): the forms
  // are taken of the text with its leading punctuation and symbols stripped
  // too, as typed (unsubstituted, so a leading `@` or `$` goes as a symbol).
  // A passphrase that only starts with symbols and isn't a listed password
  // underneath (`!!!Blue-River-Lamp7`) is unaffected.
  final candidates = {
    ..._commonForms(lower),
    ..._commonForms(lower.replaceFirst(RegExp(r'^[^a-z0-9]+'), '')),
  };

  final listed = CommonPasswords.loadedOrNull;
  for (final candidate in candidates) {
    if (candidate.length < 4) continue;
    if (listed != null && listed.contains(candidate)) return true;
    if (_kFallbackPassphrases.contains(candidate)) return true;
  }

  // Padding one character out to length is long without being anything:
  // `aaaaaaaaaa`, `Aaaaaaaaa1`, `!!!!!!!!!!`. Counted on the letters alone so
  // the capital and digit added for the composition rules do not read as
  // variety they did not supply.
  //
  // Capped at 20 characters: past that, low variety is no longer the tell, and
  // a genuine long passphrase built from a short repeated phrase should pass.
  final letters = passphrase.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
  if (passphrase.length < 20 &&
      letters.length >= 4 &&
      letters.split('').toSet().length <= 2) {
    return true;
  }
  if (passphrase.isNotEmpty &&
      passphrase.split('').toSet().length <= 2 &&
      passphrase.length < 20) {
    return true;
  }

  return false;
}
