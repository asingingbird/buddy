// The proxy's words in the catalogs (owner, 2026-11-27): English says
// "username" everywhere (XC-71.8 A), and every Settings path a message names,
// Settings → Network included, is one the notices keep whole (XC-71.1 A).
import 'dart:convert';
import 'dart:io';

import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/network/proxy_tunnel.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:buddy/ui/widgets/settings_paths.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/real_fonts.dart';

Map<String, String> _messages(String locale) {
  final all =
      jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync())
          as Map<String, dynamic>;
  return {
    for (final MapEntry(:key, :value) in all.entries)
      if (!key.startsWith('@') && value is String) key: value,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('XC-71.8 A: "username" in English', () {
    test('no English message says "user name"', () {
      final found = [
        for (final MapEntry(:key, :value) in _messages('en').entries)
          if (value.toLowerCase().contains('user name')) '$key: $value',
      ];
      expect(found, isEmpty);
    });

    // XC-72 line 5: a DESIGN.md line added the same day still said it.
    test('DESIGN.md and the English guides say username too', () {
      // \s+ also finds the two words on either side of a line break.
      final userName = RegExp(r'\buser\s+name\b', caseSensitive: false);
      final found = [
        for (final file in [
          File('DESIGN.md'),
          ...Directory('website/content/en')
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.md')),
        ])
          for (final m in userName.allMatches(file.readAsStringSync()))
            '${file.path}:'
                '${'\n'.allMatches(m.input.substring(0, m.start)).length + 1}',
      ];
      expect(found, isEmpty);
    });

    test('the proxy\'s five messages say username', () {
      final l = lookupAppLocalizations(const Locale('en'));
      expect(l.networkProxyUsername, 'Username (optional)');
      expect(
        l.networkProxyUsernameColon,
        "An HTTP proxy's username can't contain a colon.",
      );
      expect(
        l.networkProxyCredentialsTooLong,
        'A SOCKS5 username and password can each be at most 255 bytes.',
      );
      expect(
        l.proxyProblemAuthRequired('127.0.0.1:7890'),
        'The proxy at 127.0.0.1:7890 needs a username and password.',
      );
      expect(
        l.proxyProblemAuthFailed('127.0.0.1:7890'),
        'The proxy at 127.0.0.1:7890 refused the username or password.',
      );
    });

    test('what the model and the logs read says username too', () {
      for (final kind in ProxyFailureKind.values) {
        final e = ProxyException(kind, '127.0.0.1:7890');
        for (final text in [e.message, e.messageWithoutAddress]) {
          expect(text.toLowerCase(), isNot(contains('user name')));
        }
      }
      expect(
        ProxyException(
          ProxyFailureKind.authRequired,
          '127.0.0.1:7890',
        ).messageWithoutAddress,
        "The network's proxy needs a username and password.",
      );
    });

    test('Chinese keeps 用户名', () {
      final l = lookupAppLocalizations(const Locale('zh'));
      expect(l.networkProxyUsername, '用户名（可选）');
      expect(l.proxyProblemAuthRequired('a:1'), '代理 a:1 需要用户名和密码。');
    });
  });

  group('XC-71.1 A: Settings → Network is a path the notices keep whole', () {
    test('every Settings path a message names is one the fitter finds', () {
      for (final (locale, root) in [('en', 'Settings → '), ('zh', '设置 → ')]) {
        final missed = <String>[];
        for (final MapEntry(:key, :value) in _messages(locale).entries) {
          final found = {for (final r in settingsPathRanges(value)) r.start};
          for (var at = value.indexOf(root); at >= 0;) {
            if (!found.contains(at)) missed.add('$locale $key: $value');
            at = value.indexOf(root, at + root.length);
          }
        }
        expect(missed, isEmpty, reason: locale);
      }
    });

    test('the proxy sentence keeps its path whole in Notifications\' and '
        'the pop-up\'s fit, at every width from 200 to 560 px', () async {
      await loadRealFonts();
      for (final locale in const [Locale('en'), Locale('zh')]) {
        final l = lookupAppLocalizations(locale);
        final style = realFontStyle(14);
        for (final problem in [
          l.proxyProblemUnreachable('127.0.0.1:7890'),
          l.proxyProblemAuthRequired('127.0.0.1:7890'),
        ]) {
          final text = l.proxyErrorRemedy(problem);
          final split = <double>[];
          for (var width = 200.0; width <= 560; width += 2) {
            final drawn = fitSettingsPaths(
              text,
              width: width,
              style: style,
              span: (t, _) => TextSpan(text: t, style: style),
              textScaler: TextScaler.noScaling,
              textDirection: TextDirection.ltr,
              locale: locale,
            ).text;
            final painter = TextPainter(
              text: TextSpan(text: drawn, style: style),
              textDirection: TextDirection.ltr,
              locale: locale,
            )..layout(maxWidth: width);
            final page = l.settingsNetwork;
            final first = drawn.indexOf(l.settingsTitle[0]);
            final last = drawn.indexOf(page[page.length - 1], first);
            double dy(int o) => painter
                .getOffsetForCaret(TextPosition(offset: o), Rect.zero)
                .dy;
            if (dy(first) != dy(last)) split.add(width);
            painter.dispose();
          }
          expect(split, isEmpty, reason: '$locale: $text');
        }
      }
    });
  });

  test('describeError\'s proxy notice names the page as the fitter reads '
      'it', () {
    final l = lookupAppLocalizations(const Locale('en'));
    final text = describeError(
      l,
      ProxyException(ProxyFailureKind.unreachable, '127.0.0.1:7890'),
      context: ErrorContext.chat,
    );
    expect(settingsPathRanges(text).map((r) => r.textInside(text)), [
      'Settings → Network',
    ]);
  });
}
