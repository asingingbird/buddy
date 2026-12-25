import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every AppIcons purpose has a distinct glyph', () {
    // Known outlined/filled pairs that represent the exact same concept in
    // unselected vs selected state.
    const allowedPairs = {
      'navChat': 'navChatSelected',
      'navDraw': 'navDrawSelected',
      'navCall': 'navCallSelected',
      'navTranslate': 'navTranslateSelected',
      'navOcr': 'navOcrSelected',
      'navWeather': 'navWeatherSelected',
      'navSummarize': 'navSummarizeSelected',
      'navDictionary': 'navDictionarySelected',
      'navConvert': 'navConvertSelected',
      'navTools': 'navToolsSelected',
      'navSettings': 'navSettingsSelected',
      'incognito': 'incognitoActive',
      'starOutline': 'starFilled',
      'tagOutline': 'tag',
    };

    final source = File('lib/ui/app_icons.dart').readAsStringSync();
    final glyphMap = <String, String>{};
    final regex = RegExp(r'static const IconData (\w+)\s*=\s*([^;]+);');

    for (final match in regex.allMatches(source)) {
      final name = match.group(1)!;
      final glyph = match.group(2)!.trim();

      if (glyphMap.containsKey(glyph)) {
        final existing = glyphMap[glyph]!;
        final isAllowed =
            allowedPairs[existing] == name || allowedPairs[name] == existing;
        expect(
          isAllowed,
          isTrue,
          reason:
              'AppIcons.$name and AppIcons.$existing share the glyph $glyph. '
              'Under the icon rule, distinct purposes must use distinct glyphs.',
        );
      } else {
        glyphMap[glyph] = name;
      }
    }
  });

  test('every AppIcons constant has a production consumer', () {
    final declarations = RegExp(r'static const IconData (\w+)\s*=')
        .allMatches(File('lib/ui/app_icons.dart').readAsStringSync())
        .map((match) => match.group(1)!)
        .toSet();
    final used = <String>{};
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.replaceAll('\\', '/') == 'lib/ui/app_icons.dart') {
        continue;
      }
      used.addAll(_appIcons(entity.readAsStringSync()));
    }
    expect(
      declarations.difference(used),
      isEmpty,
      reason: 'Remove unused purposes instead of reserving unused glyphs.',
    );
  });

  test('AppIcons consumers ignore comments and strings, including aliases', () {
    expect(
      _appIcons('''
      // AppIcons.unused is not a consumer.
      const prose = 'AppIcons.unused';
      void build() { Icon(AppIcons.add); Icon(ui.AppIcons.delete); }
    '''),
      ['add', 'delete'],
    );
  });

  test(
    'an unused constant cannot be kept by prose or a test-only reference',
    () {
      final productionUses = _appIcons('''
      // AppIcons.unused
      const label = 'AppIcons.unused';
      void build() { Icon(AppIcons.add); }
    ''').toSet();
      expect({'add', 'unused'}.difference(productionUses), {'unused'});
    },
  );

  test('direct Icons usage cannot introduce new glyphs or occurrences', () {
    final inventory =
        jsonDecode(File('test/ui/legacy_inline_icons.json').readAsStringSync())
            as Map<String, dynamic>;
    final violations = <String>[];
    final remainingFiles = inventory.keys.toSet();
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll('\\', '/');
      if (path == 'lib/ui/app_icons.dart') continue;
      remainingFiles.remove(path);
      final budget = Map<String, int>.from(inventory[path] as Map? ?? const {});
      for (final glyph in _inlineIcons(entity.readAsStringSync())) {
        final remaining = budget[glyph] ?? 0;
        if (remaining == 0) {
          violations.add('$path: Icons.$glyph');
        } else {
          budget[glyph] = remaining - 1;
        }
      }
      for (final entry in budget.entries) {
        if (entry.value > 0) {
          violations.add('$path: remove stale Icons.${entry.key} allowance');
        }
      }
    }
    violations.addAll(
      remainingFiles.map((path) => '$path: remove stale file allowance'),
    );
    expect(
      violations,
      isEmpty,
      reason:
          'Register new purposes in AppIcons instead of expanding legacy inline uses:\n'
          '${violations.join('\n')}',
    );
  });

  // One look for one action (owner, 2026-11-25, XC-70.8 A): Chat's, the
  // Workshop's and Draw's attachment panels, Translate's card bar and OCR
  // draw the outlined camera and picture, beside the bar's outlined icons.
  test('taking a photo and choosing a picture draw one glyph each, wherever '
      'they are offered', () {
    const glyphs = {
      'ocrActionTakePhoto': 'attachCamera',
      'chatAttachCamera': 'attachCamera',
      'ocrActionChooseImage': 'attachPhoto',
      'chatAttachPhoto': 'attachPhoto',
    };
    final icon = RegExp(r'AppIcons\.(\w+)');
    final sites = <String>[];
    final wrong = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll('\\', '/');
      if (path.startsWith('lib/l10n/')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        for (final MapEntry(key: label, value: want) in glyphs.entries) {
          if (!RegExp('\\b$label\\b').hasMatch(lines[i])) continue;
          // The control's icon: the nearest AppIcons within four lines.
          String? nearest;
          for (var d = 0; d <= 4 && nearest == null; d++) {
            for (final j in {i - d, i + d}) {
              if (j < 0 || j >= lines.length) continue;
              nearest ??= icon.firstMatch(lines[j])?.group(1);
            }
          }
          if (nearest == null) continue;
          sites.add('$path:${i + 1} $label');
          if (nearest != want) {
            wrong.add('$path:${i + 1} $label draws AppIcons.$nearest');
          }
        }
      }
    }
    // Chat (and the Workshop, which uses its composer), Draw, Translate
    // and OCR, each offering both.
    expect(sites, hasLength(greaterThanOrEqualTo(8)), reason: '$sites');
    expect(wrong, isEmpty);
    final source = File('lib/ui/app_icons.dart').readAsStringSync();
    expect(source, isNot(contains('Icons.camera_alt_rounded')));
    expect(source, isNot(contains('Icons.wallpaper_rounded')));
  });

  test('inline icon inventory detects aliases but ignores prose', () {
    expect(
      _inlineIcons('''
      // Icons.close is mentioned here, not rendered.
      const prose = 'Icons.add';
      void build() { Icon(Icons.close); Icon(material.Icons.add); }
    '''),
      ['close', 'add'],
    );
  });
}

List<String> _appIcons(String source) {
  final visitor = _InlineIcons(registry: 'AppIcons');
  parseString(content: source, throwIfDiagnostics: false).unit.accept(visitor);
  return visitor.glyphs;
}

List<String> _inlineIcons(String source) {
  final visitor = _InlineIcons();
  parseString(content: source, throwIfDiagnostics: false).unit.accept(visitor);
  return visitor.glyphs;
}

class _InlineIcons extends RecursiveAstVisitor<void> {
  _InlineIcons({this.registry = 'Icons'});
  final String registry;
  final glyphs = <String>[];

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.prefix.name == registry) glyphs.add(node.identifier.name);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.target?.toSource().split('.').last == registry) {
      glyphs.add(node.propertyName.name);
    }
    super.visitPropertyAccess(node);
  }
}
