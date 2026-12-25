import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_html.dart';
import 'package:buddy/ui/content_palette.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:flutter/foundation.dart' show Brightness;
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

String _hex(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

double _contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  return first > second
      ? (first + .05) / (second + .05)
      : (second + .05) / (first + .05);
}

void main() {
  final html = shareHtml(
    ShareConversation(
      title: 'Palette',
      date: DateTime(2026, 10, 31),
      turns: const [
        ShareTurn(
          messageIds: {'1'},
          prompt: 'Explain',
          reply:
              '> Quote\n\n[Link](https://dart.dev) and `inline`\n\n'
              '```dart\nfinal value = 1;\n```\n\n| A | B |\n| - | - |\n| 1 | 2 |',
          failure: 'Failure',
        ),
      ],
    ),
    labels: const ShareLabels(
      subtitle: 'One turn',
      disclaimer: 'AI-generated',
      footer: 'Buddy',
      sources: 'Sources',
      codeTitle: 'Code',
      stopped: 'Stopped',
      pictureLeftOut: 'Picture left out',
    ),
    images: const {},
  );
  final roots = RegExp(r':root\{([^}]*)\}').allMatches(html).toList();

  for (final brightness in Brightness.values) {
    test('export $brightness CSS uses the shared page and code palette', () {
      expect(roots, hasLength(2));
      final dark = brightness == Brightness.dark;
      final declarations = {
        for (final declaration in roots[dark ? 1 : 0].group(1)!.split(';'))
          if (declaration.startsWith('--'))
            declaration.substring(0, declaration.indexOf(':')): declaration
                .substring(declaration.indexOf(':') + 1),
      };
      final hairline = AppColors.hairline(brightness);
      final expected = <String, Color>{
        '--bg': AppColors.canvas(brightness),
        '--fg': AppColors.ink(brightness),
        '--muted': AppColors.secondaryText(brightness),
        '--hair': hairline,
        '--accent': AppColors.accent(brightness),
        '--link': AppColors.accent(brightness),
        '--code-bg': CodeHighlightPalette.surface(dark: dark),
        '--code-border': CodeHighlightPalette.border(dark: dark),
        '--code-fg': CodeHighlightPalette.ink(dark: dark),
        '--code-header-fg': CodeHighlightPalette.headerInk(dark: dark),
        '--code-header-bg': CodeHighlightPalette.headerSurface(dark: dark),
        '--chip-fg': CodeHighlightPalette.inlineInk(dark: dark),
        '--chip-border': CodeHighlightPalette.border(dark: dark),
        '--rule': hairline,
        '--quote-side': hairline,
        '--quote-fg': AppColors.secondaryText(brightness),
        '--table': hairline,
        '--error': AppColors.error(brightness),
      };
      for (final role in expected.entries) {
        expect(declarations[role.key], _hex(role.value), reason: role.key);
      }
      final accent = AppColors.accent(brightness);
      for (final tint in {'--bubble': 0.12, '--badge': 0.14}.entries) {
        final rgba = RegExp(
          r'rgba\((\d+),(\d+),(\d+),([\d.]+)\)',
        ).firstMatch(declarations[tint.key]!);
        expect(rgba, isNotNull, reason: tint.key);
        expect(int.parse(rgba!.group(1)!), (accent.r * 255).round());
        expect(int.parse(rgba.group(2)!), (accent.g * 255).round());
        expect(int.parse(rgba.group(3)!), (accent.b * 255).round());
        expect(double.parse(rgba.group(4)!), tint.value);
      }
      for (final token in CodeHighlightPalette.theme(dark: dark).entries) {
        if (token.key != 'root' && token.value.color != null) {
          expect(
            html,
            contains('.hljs-${token.key}{color:${_hex(token.value.color!)}}'),
          );
        }
      }
      expect(html, contains('.failure{color:var(--error);'));
      expect(html, contains('border:1px solid var(--code-border)'));
      expect(
        html,
        contains(
          'color:var(--code-header-fg);background:var(--code-header-bg)',
        ),
      );
      expect(html, contains('background:var(--chip-bg)'));
      expect(html, contains('border:1px solid var(--chip-border)'));
      expect(html, contains('border:1px solid var(--table)'));
      expect(html, contains('@media screen and (prefers-color-scheme:dark)'));
      expect(html, contains('@media print'));
    });

    // XC-45 (found and fixed, 2026-11-10): the export's `[n]` badges draw
    // their number as the app's do, in appAccentText on the unchanged 14%
    // accent pill; the accent read 3.87:1 on it in light.
    test('XC-45 export $brightness citation badges draw their number in '
        'appAccentText, at least 4.5:1 on their pill', () {
      final root = roots[brightness == Brightness.dark ? 1 : 0].group(1)!;
      Color declared(String name) {
        final value = RegExp('$name:([^;]+);').firstMatch(root)!.group(1)!;
        final rgba = RegExp(
          r'rgba\((\d+),(\d+),(\d+),([\d.]+)\)',
        ).firstMatch(value);
        if (rgba == null) {
          return Color(0xFF000000 | int.parse(value.substring(1), radix: 16));
        }
        return Color.fromRGBO(
          int.parse(rgba.group(1)!),
          int.parse(rgba.group(2)!),
          int.parse(rgba.group(3)!),
          double.parse(rgba.group(4)!),
        );
      }

      final cite = RegExp(r'a\.cite\{([^}]*)\}').firstMatch(html)!.group(1)!;
      expect(cite, contains('background:var(--badge)'));
      expect(cite, contains('color:var(--badge-fg)'));
      final ink = declared('--badge-fg');
      expect(_hex(ink), _hex(AppColors.accentText(brightness)));
      final pill = Color.alphaBlend(declared('--badge'), declared('--bg'));
      expect(_contrast(ink, pill), greaterThanOrEqualTo(4.5));
    });

    // XC-50.17 (owner, 2026-11-11, recommended option): a source line that a
    // badge jumps to keeps its tint, and its link takes the badge's ink and
    // its site name the text colour, each at least 4.5:1 on the tint; print
    // drops the tint and keeps the list's own colours.
    test('XC-50.17 export $brightness: the highlighted source line reads at '
        'least 4.5:1 on its tint', () {
      final root = roots[brightness == Brightness.dark ? 1 : 0].group(1)!;
      Color declared(String name) {
        final value = RegExp('$name:([^;]+);').firstMatch(root)!.group(1)!;
        final rgba = RegExp(
          r'rgba\((\d+),(\d+),(\d+),([\d.]+)\)',
        ).firstMatch(value);
        if (rgba == null) {
          return Color(0xFF000000 | int.parse(value.substring(1), radix: 16));
        }
        return Color.fromRGBO(
          int.parse(rgba.group(1)!),
          int.parse(rgba.group(2)!),
          int.parse(rgba.group(3)!),
          double.parse(rgba.group(4)!),
        );
      }

      expect(
        html,
        contains(':target{background:var(--bubble);border-radius:4px}'),
      );
      expect(
        html,
        contains(
          '@media screen{.sources li:target{color:var(--fg)}'
          '.sources li:target a{color:var(--badge-fg)}}',
        ),
      );
      final tint = Color.alphaBlend(declared('--bubble'), declared('--bg'));
      expect(
        _contrast(declared('--badge-fg'), tint),
        greaterThanOrEqualTo(4.5),
        reason: 'the link',
      );
      expect(
        _contrast(declared('--fg'), tint),
        greaterThanOrEqualTo(4.5),
        reason: 'the site name',
      );
      final print = html.substring(html.indexOf('@media print'));
      expect(print, isNot(contains('li:target')));
      expect(print, contains(':target{background:none}'));
    });
  }
}
