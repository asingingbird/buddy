import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_test/flutter_test.dart';

/// Guardrails for the translation catalogs.
///
/// Without these, adding a key to the English template and forgetting the
/// Chinese one leaks English into a Chinese UI silently — Flutter falls back to
/// the template rather than failing. This test is the gate instead.
void main() {
  Map<String, dynamic> load(String path) =>
      jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

  test('backup messages use typographic ellipses', () {
    for (final locale in ['en', 'zh']) {
      final catalog = load('lib/l10n/app_$locale.arb');
      for (final entry in catalog.entries) {
        if (entry.key.startsWith('backup')) {
          expect(
            entry.value,
            isNot(contains('...')),
            reason: '$locale ${entry.key}',
          );
        }
      }
    }
  });

  /// Message keys only: `@@locale` is metadata and `@key` entries are the
  /// template's descriptions.
  Set<String> messageKeys(Map<String, dynamic> arb) =>
      arb.keys.where((k) => !k.startsWith('@')).toSet();

  /// The placeholder names a message interpolates.
  ///
  /// A plain `\{(\w+)` scan is not enough: in `{sex, select, male{He} …}` the
  /// branch bodies are braced too, and `He` is copy, not an argument. So this
  /// walks the string tracking whether the next `{` opens an ARGUMENT or a
  /// plural/select BRANCH body, and honours ICU's apostrophe quoting (a `'`
  /// only quotes when it precedes `{`, `}`, `#` or another `'` — otherwise it
  /// is just the apostrophe in "don't").
  final argName = RegExp(r'\s*(\w+)');
  final argType = RegExp(r'\s*,\s*(\w+)');
  Set<String> placeholdersIn(String message) {
    final found = <String>{};
    // One entry per open brace; true where a `{` starts a branch body.
    final branchList = <bool>[false];
    var i = 0;
    while (i < message.length) {
      final c = message[i];
      if (c == "'") {
        final next = i + 1 < message.length ? message[i + 1] : '';
        if (next == "'") {
          i += 2; // an escaped apostrophe
        } else if (next == '{' || next == '}' || next == '#') {
          final close = message.indexOf("'", i + 1);
          i = close == -1 ? message.length : close + 1; // a quoted run
        } else {
          i++; // a plain apostrophe
        }
        continue;
      }
      if (c == '}') {
        if (branchList.length > 1) branchList.removeLast();
        i++;
        continue;
      }
      if (c != '{') {
        i++;
        continue;
      }
      if (branchList.last) {
        // `other{…}`: the body is a message in its own right.
        branchList.add(false);
        i++;
        continue;
      }
      final name = argName.matchAsPrefix(message, i + 1);
      if (name == null) {
        branchList.add(false);
        i++;
        continue;
      }
      found.add(name.group(1)!);
      final type = argType.matchAsPrefix(message, name.end)?.group(1);
      branchList.add(
        const {'plural', 'select', 'selectordinal'}.contains(type),
      );
      i = name.end;
    }
    return found;
  }

  /// The placeholder names an `@key` entry declares for gen_l10n.
  Set<String> declaredPlaceholders(Object? meta) {
    if (meta is! Map) return const {};
    final declared = meta['placeholders'];
    return declared is Map ? declared.keys.map((k) => '$k').toSet() : const {};
  }

  /// Every getter name read off an [AppLocalizations] instance anywhere in
  /// `lib/`, excluding the generated catalog itself.
  ///
  /// Lexical rather than semantic, but the surface it has to cover is tiny and
  /// enforced by convention: the class is only ever reached through
  /// `AppLocalizations.of(context)`, through `appLocalizationsProvider` (the
  /// spelling controllers and services use, where no widget is in scope), or
  /// bound to a local (or a private getter) named `l10n` / `_l10n`. All of those
  /// are matched, so a getter used through any of them is seen; nothing else in
  /// the codebase is named `l10n`.
  Set<String> keysReadByLib() {
    final read = <String>{};
    final patterns = [
      RegExp(r'\b_?l10n\s*\.\s*(\w+)'),
      RegExp(r'AppLocalizations\s*\.\s*of\s*\([^()]*\)\s*\.\s*(\w+)'),
      RegExp(r'appLocalizationsProvider\s*\)\s*\.\s*(\w+)', dotAll: true),
    ];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      // The generated catalog defines the getters; it does not consume them.
      if (f.path.startsWith('lib/l10n/')) continue;
      final source = f.readAsStringSync();
      for (final p in patterns) {
        read.addAll(p.allMatches(source).map((m) => m.group(1)!));
      }
    }
    return read;
  }

  late Map<String, dynamic> en;
  late Map<String, dynamic> zh;

  setUpAll(() {
    en = load('lib/l10n/app_en.arb');
    zh = load('lib/l10n/app_zh.arb');
  });

  test('REG-173 Chinese copy consistently addresses the user as 你', () {
    for (final entry in zh.entries) {
      if (entry.value is String) {
        expect(entry.value, isNot(contains('您')), reason: entry.key);
      }
    }
  });

  test('zh translates every key the en template defines', () {
    final missing = messageKeys(en).difference(messageKeys(zh)).toList()
      ..sort();
    expect(
      missing,
      isEmpty,
      reason:
          'these keys would silently render in English:\n'
          '${missing.join('\n')}',
    );
  });

  test('zh defines no key the template does not have', () {
    // A stale key is dead weight and usually means a rename was half-applied.
    final extra = messageKeys(zh).difference(messageKeys(en)).toList()..sort();
    expect(
      extra,
      isEmpty,
      reason:
          'these zh keys are not in the en template:\n'
          '${extra.join('\n')}',
    );
  });

  test('a "Settings → X" path names a screen that actually exists, in both '
      'locales', () {
    // The zh Lookup copy pointed at "设置 → 常规" and told users to set a
    // "实用模型", but the screen is titled 通用 and the setting 辅助模型 — the
    // translation had been made from the English words rather than from the
    // Chinese UI, so the instruction sent people looking for labels that were
    // not on screen. The same drift had produced "设置 → 服务商" (real title:
    // 服务商与模型) and three different names for the Voice screen.
    //
    // The keys whose VALUE is a settings screen's title, i.e. the only strings
    // a navigation instruction may name.
    const titleKeys = [
      'settingsProviders',
      'generalTitle',
      'settingsVoice',
      'settingsWebSearch',
      'settingsBackup',
      'settingsNavBar',
      'settingsNotifications',
      'settingsAbout',
      'mcpSettingsTitle',
      // Settings › Agents and Settings › Skills (owner, 2026-11-14).
      'agentsTitle',
      'agentsTabSkills',
      // Settings › Network, the proxy (owner, 2026-11-26).
      'settingsNetwork',
    ];

    for (final entry in {'en': en, 'zh': zh}.entries) {
      final arb = entry.value;
      final titles = {for (final k in titleKeys) (arb[k] as String).trim()};
      // `Settings → Foo`, `设置 → Foo`. Rather than guess where the screen name
      // ends (titles contain '&' and spaces), match the KNOWN titles and treat
      // anything else following the arrow as a mismatch.
      final path = RegExp(r'(?:Settings|设置)\s*[”"」]?\s*(?:→|›|->)\s*[“"「]?');
      final locale = entry.key;

      for (final key in messageKeys(arb)) {
        final value = arb[key];
        if (value is! String) continue;
        for (final m in path.allMatches(value)) {
          final rest = value.substring(m.end);
          final named = titles.firstWhere(rest.startsWith, orElse: () => '');
          expect(
            named,
            isNotEmpty,
            reason:
                '[$locale] $key points at '
                '"${rest.split(RegExp(r'[。,，.\n”"」]')).first.trim()}", which '
                'is not a settings screen. Real titles: '
                '${titles.join(' / ')}',
          );
        }
      }
    }
  });

  test('every en message carries an @description for translators', () {
    // Context is what keeps a translation accurate: "Clear" alone is ambiguous
    // (clear the text? clear history?).
    final undocumented = <String>[];
    for (final k in messageKeys(en)) {
      final meta = en['@$k'];
      final desc = meta is Map ? meta['description'] : null;
      if (desc is! String || desc.trim().isEmpty) undocumented.add(k);
    }
    undocumented.sort();
    expect(
      undocumented,
      isEmpty,
      reason:
          'add "@<key>": {"description": …} for:\n'
          '${undocumented.join('\n')}',
    );
  });

  test('placeholder extraction reads the ICU forms gen_l10n accepts', () {
    // The catalog holds no placeholder yet, so the three tests below would pass
    // against a scanner that finds nothing at all. This pins the scanner itself
    // against the forms the next waves (Draw/Call) will introduce.
    expect(placeholdersIn('Added {count} items'), {'count'});
    expect(placeholdersIn('{city}: {temp}'), {'city', 'temp'});
    expect(placeholdersIn('{count, plural, =1{1 file} other{{count} files}}'), {
      'count',
    });
    expect(placeholdersIn('{sex, select, male{He} other{They}} replied'), {
      'sex',
    });
    expect(placeholdersIn('Sent at {when, DateTime, ::jms}'), {'when'});
    // An argument nested INSIDE a branch body is still an argument.
    expect(
      placeholdersIn(
        '{count, plural, =1{{city} once} other{{city} {count} times}}',
      ),
      {'count', 'city'},
    );
    expect(placeholdersIn('No arguments here'), isEmpty);
    // A literal brace is escaped by wrapping it in single quotes, so it is not
    // an argument …
    expect(placeholdersIn("Use '{'brace'}' literally"), isEmpty);
    // … but a bare apostrophe is just punctuation and must not swallow the
    // rest of the message.
    expect(placeholdersIn("Don't drop {name}"), {'name'});
  });

  test('every ICU placeholder used in en is declared in its @-metadata', () {
    // gen_l10n types a getter's parameters from the @-metadata, NOT from the
    // braces in the string: an undeclared {name} is emitted as literal text, so
    // the value silently renders as "Added {count} items".
    final undeclared = <String>[];
    for (final k in messageKeys(en)) {
      final used = placeholdersIn(en[k] as String);
      final declared = declaredPlaceholders(en['@$k']);
      final missing = used.difference(declared);
      if (missing.isNotEmpty) undeclared.add('$k: ${missing.join(', ')}');
    }
    undeclared.sort();
    expect(
      undeclared,
      isEmpty,
      reason:
          'add "placeholders": {…} to the @-entry for:\n'
          '${undeclared.join('\n')}',
    );
  });

  test('no @-metadata declares a placeholder the message never uses', () {
    // A declared-but-unused placeholder becomes a required argument at every
    // call site for a value that can never appear — pure friction.
    final unused = <String>[];
    for (final k in messageKeys(en)) {
      final extra = declaredPlaceholders(
        en['@$k'],
      ).difference(placeholdersIn(en[k] as String));
      if (extra.isNotEmpty) unused.add('$k: ${extra.join(', ')}');
    }
    unused.sort();
    expect(
      unused,
      isEmpty,
      reason:
          'these placeholders are declared but never interpolated:\n'
          '${unused.join('\n')}',
    );
  });

  test('zh interpolates exactly the placeholders en does', () {
    // A dropped placeholder loses data in the Chinese UI; an invented one is
    // rendered literally. Both are invisible until a user reports it.
    final mismatched = <String>[];
    for (final k in messageKeys(en)) {
      final a = placeholdersIn(en[k] as String);
      final b = placeholdersIn(zh[k] as String? ?? '');
      if (!setEquals(a, b)) {
        mismatched.add('$k: en={${a.join(', ')}} zh={${b.join(', ')}}');
      }
    }
    mismatched.sort();
    expect(
      mismatched,
      isEmpty,
      reason:
          'placeholder sets must match across locales:\n'
          '${mismatched.join('\n')}',
    );
  });

  test('no message is left as an untranslated copy of the English', () {
    expect(en['convertRatesByExchangeRateApi'], 'Rates By Exchange Rate API');
    expect(zh['convertRatesByExchangeRateApi'], 'Rates By Exchange Rate API');
    // A zh value identical to the en value is almost always a forgotten
    // translation. Product names and other deliberate carry-overs are listed
    // here explicitly so the exception is a decision, not an oversight.
    // Product and vendor names are deliberately identical in both catalogs,
    // and so is a file format's name ('PDF').
    // A language's own name is too: the user is picking a language to SPEAK, so
    // 'English' stays English in the Chinese UI and '中文' stays Chinese in the
    // English one — translating either would name the wrong language.
    // A pure host-to-host arrow ('{oldHost} → {newHost}') has no words to translate.
    // A numeric score scale ('{score}/100') also has no words to translate.
    const intentionallyIdentical = {
      'appTitle',
      'backupDestinationRoute',
      'callLanguageEnglish',
      'callLanguageChinese',
      'callLanguageEs',
      'callLanguageFr',
      'callLanguageDe',
      'callLanguageIt',
      'callLanguagePt',
      'callLanguageJa',
      'callLanguageKo',
      'callPronScoreValue',
      'shareFormatPdf',
      // The Markdown file-filter label is a format name (XC-30.14, owner).
      'fileFilterMarkdown',
      // Provider terms require this exact English link text in every locale.
      'convertRatesByExchangeRateApi',
      // A name in quotes, which zh writes with the same “” (the Workshop's
      // Undo status line and deletions; UNDO-AI A2, owner, 2026-11-20).
      'workshopUndoItem',
      // Proxy protocols' names (Settings › Network's Type), as 'PDF' is a
      // format's.
      'networkProxyTypeHttp',
      'networkProxyTypeSocks5',
      // The OCR tool's name, OCR in Chinese too (owner, 2026-11-28, XC-72.11
      // note: "use OCR, even for chinese").
      'navOcr',
    };
    final same = <String>[];
    for (final k in messageKeys(en)) {
      if (intentionallyIdentical.contains(k)) continue;
      if (zh[k] == en[k]) same.add(k);
    }
    same.sort();
    expect(
      same,
      isEmpty,
      reason: 'zh still holds the English text for:\n${same.join('\n')}',
    );
  });

  test('every catalog key is read by production code', () {
    final undocumented = messageKeys(en).difference(keysReadByLib()).toList()
      ..sort();
    expect(
      undocumented,
      isEmpty,
      reason:
          'these keys are translated but nothing renders them:\n'
          '${undocumented.join('\n')}',
    );
  });
}
