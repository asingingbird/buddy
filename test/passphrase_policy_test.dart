import 'dart:convert';
import 'dart:io';

import 'package:buddy/services/crypto/common_passwords.dart';
import 'package:buddy/services/crypto/passphrase_policy.dart';
import 'package:flutter_test/flutter_test.dart';

/// A backup is only as strong as its passphrase.
///
/// Every backup export meets these rules, keyless and settings-only ones too
/// (DATA-17 A, owner, 2026-10-30): the backup screen checks them, and
/// BackupV3.write and the config backup writer refuse a passphrase that
/// fails them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // The real 10k list, from the asset that ships with the app: the point of
    // these tests is what a user's passphrase meets in production, not a
    // stand-in.
    await CommonPasswords.load();
  });

  tearDownAll(CommonPasswords.debugClearForTesting);

  group('composition', () {
    test('a passphrase meeting every rule is accepted', () {
      expect(isPassphraseStrongEnough(r'Tr0ubad0ur&3'), isTrue);
      expect(isPassphraseStrongEnough(r'Nine-Lives!7'), isTrue);
    });

    test('each missing character class is reported', () {
      expect(
        passphraseFlaws(r'nouppercase1!'),
        contains(PassphraseFlaw.noUppercase),
      );
      expect(
        passphraseFlaws(r'NOLOWERCASE1!'),
        contains(PassphraseFlaw.noLowercase),
      );
      expect(
        passphraseFlaws(r'NoDigitsHere!'),
        contains(PassphraseFlaw.noDigit),
      );
      expect(
        passphraseFlaws(r'NoSymbolHere1'),
        contains(PassphraseFlaw.noSymbol),
      );
    });

    test('short is rejected however well composed', () {
      // Every class present, one character short.
      expect(passphraseFlaws(r'Ab1!fghi'), contains(PassphraseFlaw.tooShort));
      expect(kMinBackupPassphraseLength, 10);
    });

    test('all failures are returned at once, not one at a time', () {
      // Fixing one rule per attempt, each with a fresh complaint, is how a
      // person ends up at Password1!.
      final flaws = passphraseFlaws('short');
      expect(
        flaws,
        containsAll([
          PassphraseFlaw.tooShort,
          PassphraseFlaw.noUppercase,
          PassphraseFlaw.noDigit,
          PassphraseFlaw.noSymbol,
        ]),
      );
    });

    test('a non-Latin passphrase is not credited a symbol for its script', () {
      // Accented and CJK characters are letters, not punctuation; treating
      // them as symbols would let a rules dialog pass something the rules
      // never checked.
      expect(
        passphraseFlaws('Contraseña123'),
        contains(PassphraseFlaw.noSymbol),
      );
      expect(
        passphraseFlaws('密码Password12'),
        contains(PassphraseFlaw.noSymbol),
      );
    });
  });

  group('common passwords', () {
    test('the password that satisfies every rule is still refused', () {
      // Ten characters, upper, lower, digit, symbol -- and among the first
      // guesses any cracker makes.
      expect(passphraseFlaws(r'Password1!'), contains(PassphraseFlaw.common));
      expect(isPassphraseStrongEnough(r'Password1!'), isFalse);
    });

    test('leetspeak does not disguise a known password', () {
      expect(passphraseFlaws(r'P@ssw0rd!1'), contains(PassphraseFlaw.common));
      expect(passphraseFlaws(r'Pa55word12'), contains(PassphraseFlaw.common));
      expect(passphraseFlaws(r'Dr@gon1234'), contains(PassphraseFlaw.common));
    });

    test('a listed password with a letter appended is NOT caught', () {
      // `Tru5tno1!A` unleets to `trustnol!a`; the trailing letter survives
      // suffix-stripping, so the listed word is never isolated. Catching it
      // would mean matching a leading fragment, which rejects far more good
      // passphrases (`Master-Chief-99!`) than bad ones it finds. Recorded so
      // the gap is a decision rather than a surprise.
      expect(isPassphraseStrongEnough(r'Tru5tno1!A'), isTrue);
    });

    test('a suffix added to get past the dialog does not save it', () {
      expect(passphraseFlaws(r'Sunshine1!'), contains(PassphraseFlaw.common));
      expect(passphraseFlaws(r'Qwerty123!!'), contains(PassphraseFlaw.common));
    });

    test('a listed password ending in digits keeps them under decoration', () {
      // `catch22`, `icu812`, `hun999` and `jeter2` are listed. Stripping the
      // `!!!` took their digits with it, and `catch`, `icu`, `hun` and `jeter`
      // are not the listed entries (DATA-68 line 1).
      for (final p in [r'Catch22!!!', r'Icu812!!!!', r'Hun999!!!!']) {
        expect(passphraseFlaws(p), contains(PassphraseFlaw.common), reason: p);
      }
      expect(passphraseFlaws(r'Jeter2!!!!'), contains(PassphraseFlaw.common));
      // Substitutions as well: `c@tch22` with `$$$` added folds to `catch22`.
      expect(passphraseFlaws(r'C@tch22$$$'), contains(PassphraseFlaw.common));
    });

    test('an entry listed only as typed is matched as typed', () {
      // The shipped list carries many entries in both spellings (`icu812` and
      // `icu8l2`); one listed only with its substitutions still matches.
      CommonPasswords.debugSetForTesting({'r0b0t22'});
      addTearDown(() async {
        CommonPasswords.debugClearForTesting();
        await CommonPasswords.load();
      });
      expect(passphraseFlaws(r'R0b0t22!!!'), contains(PassphraseFlaw.common));
    });

    test('no listed password passes dressed as a rules dialog asks', () {
      // Every letters-and-digits entry of the shipped list, its first letter a
      // capital, a 1 added when it has no digit, then `!` to the minimum
      // length: the same guess with extra typing.
      final text = utf8.decode(
        gzip.decode(
          File('assets/security/common_passwords.txt.gz').readAsBytesSync(),
        ),
      );
      var tried = 0;
      final accepted = <String>[];
      for (final entry in LineSplitter.split(text)) {
        if (!RegExp(r'^[a-z][a-z0-9]*$').hasMatch(entry)) continue;
        var p = entry[0].toUpperCase() + entry.substring(1);
        if (!p.contains(RegExp('[0-9]'))) p = '${p}1';
        p = '$p!';
        while (p.length < kMinBackupPassphraseLength) {
          p = '$p!';
        }
        tried++;
        if (isPassphraseStrongEnough(p)) accepted.add(p);
      }
      expect(tried, greaterThan(10000));
      expect(accepted, isEmpty);
    });

    // DATA-68 line 8 (owner, 2026-11-30, DATA-68.8 B): symbols in front of a
    // listed password are the same guess with extra typing as symbols after
    // it, so the check ignores them at both ends.
    test('a listed password with symbols in front is refused like one with '
        'them after', () {
      for (final p in [
        r'!!!Catch22',
        r'!!!Password1',
        r'#$%Sunshine1',
        r'!!!Icu812!!',
        r'***C@tch22',
      ]) {
        expect(passphraseFlaws(p), contains(PassphraseFlaw.common), reason: p);
      }
    });

    test('a passphrase that only starts with symbols is not refused for '
        'them', () {
      expect(isPassphraseStrongEnough(r'!!!Blue-River-Lamp7'), isTrue);
      expect(passphraseFlaws(r'!!!Blue-River-Lamp7'), isEmpty);
      expect(isPassphraseStrongEnough(r'#Master-Chief-99'), isTrue);
    });

    test('no listed password passes with a rules dialog\'s dressing in '
        'front', () {
      // As the sweep above, the `!` put before the entry instead of after.
      final text = utf8.decode(
        gzip.decode(
          File('assets/security/common_passwords.txt.gz').readAsBytesSync(),
        ),
      );
      var tried = 0;
      final accepted = <String>[];
      for (final entry in LineSplitter.split(text)) {
        if (!RegExp(r'^[a-z][a-z0-9]*$').hasMatch(entry)) continue;
        var p = entry[0].toUpperCase() + entry.substring(1);
        if (!p.contains(RegExp('[0-9]'))) p = '${p}1';
        p = '!$p';
        while (p.length < kMinBackupPassphraseLength) {
          p = '!$p';
        }
        tried++;
        if (isPassphraseStrongEnough(p)) accepted.add(p);
      }
      expect(tried, greaterThan(10000));
      expect(accepted, isEmpty);
    });

    test('one character repeated is long without being anything', () {
      expect(passphraseFlaws(r'Aaaaaaaaa1'), contains(PassphraseFlaw.common));
    });

    test('a long passphrase of few distinct characters is allowed', () {
      // The repetition rule must not swallow a genuine long passphrase; past
      // 20 characters, low variety is no longer the tell.
      expect(
        passphraseFlaws('Ab1!' * 6),
        isNot(contains(PassphraseFlaw.common)),
      );
    });

    test('a real word that merely contains a common one is fine', () {
      // "sunshine" is on the list; "Sunshines" is not the same guess.
      expect(isPassphraseStrongEnough(r'Sunshiny-Day7'), isTrue);
    });
  });

  group('the bundled list', () {
    test('loads and holds the full corpus', () async {
      final list = await CommonPasswords.load();
      expect(list.length, greaterThan(10000));
    });

    test('catches passwords far outside the fallback handful', () {
      // None of these are in the small inline set; they are only rejected
      // because the 10k list is loaded.
      for (final p in [r'Jennifer1!', r'Bulldogs1!', r'Chevrolet1!']) {
        expect(passphraseFlaws(p), contains(PassphraseFlaw.common), reason: p);
      }
    });

    test('a good passphrase beginning with a listed word is accepted', () {
      // The list holds 6,340 alphabetic entries of six or more characters --
      // ordinary words like `master`, `summer`, `orange`. Matching a leading
      // fragment would reject passphrases that merely START with one, which
      // is most of the memorable ones.
      for (final p in [
        r'Master-Chief-99!',
        r'Summer-Rain-42!',
        r'Orange-Marmalade-7!',
        r'Dragonfly-Wings22!',
      ]) {
        expect(isPassphraseStrongEnough(p), isTrue, reason: p);
      }
    });

    test('the fallback still guards the worst before the asset loads', () {
      // Loading is async; a passphrase typed in that window must not be
      // judged on composition alone.
      CommonPasswords.debugClearForTesting();
      addTearDown(() async {
        await CommonPasswords.load();
      });
      expect(passphraseFlaws(r'Password1!'), contains(PassphraseFlaw.common));
      expect(passphraseFlaws(r'Qwerty123!!'), contains(PassphraseFlaw.common));
    });

    test(
      'a missing asset degrades to the fallback, it does not throw',
      () async {
        CommonPasswords.debugClearForTesting();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMessageHandler('flutter/assets', (_) async => null);
        addTearDown(() async {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMessageHandler('flutter/assets', null);
          CommonPasswords.debugClearForTesting();
          await CommonPasswords.load();
        });

        await expectLater(CommonPasswords.load(), throwsA(anything));
        // The validator keeps working on the inline set rather than failing the
        // export outright.
        expect(isPassphraseStrongEnough(r'Password1!'), isFalse);
        expect(isPassphraseStrongEnough(r'Tr0ubad0ur&3'), isTrue);
      },
    );
  });

  test('empty is rejected, not treated as absent', () {
    // The caller decides whether a passphrase is required; if it asks, an
    // empty string is a failure rather than a skip.
    expect(isPassphraseStrongEnough(''), isFalse);
  });
}
