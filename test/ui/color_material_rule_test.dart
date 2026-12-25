import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

// Approve raw values by their named constant, never by their containing file.
// New colours require an owner decision and a matching DESIGN.md entry.
const _approvedConstants = <String, Set<String>>{
  'lib/ui/tokens.dart': {
    'AppColors._canvasLight',
    'AppColors._canvasDark',
    'AppColors._surfaceLight',
    'AppColors._surfaceDark',
    'AppColors._surfaceSecondaryDark',
    'AppColors._inkLight',
    'AppColors._secondaryLight',
    'AppColors._secondaryDark',
    'AppColors._hairlineLight',
    'AppColors._hairlineDark',
    'AppColors._accentDark',
    'AppColors._errorLight',
    'AppColors._errorDark',
    'AppColors._accentTextLight',
    'AppColors._accentTextDark',
    'AppColors._optionTextLight',
    'AppColors._optionTextDark',
    'AppColors.systemGreen',
    'AppColors.systemOrange',
    'AppColors.systemRed',
    'AppColors.seed',
  },
  'lib/ui/content_palette.dart': {
    'WeatherScenePalette.clearDay',
    'WeatherScenePalette.clearNight',
    'WeatherScenePalette.partlyCloudyDay',
    'WeatherScenePalette.partlyCloudyNight',
    'WeatherScenePalette.cloudy',
    'WeatherScenePalette.fog',
    'WeatherScenePalette.wind',
    'WeatherScenePalette.snow',
    'WeatherScenePalette.sleet',
    'WeatherScenePalette.hail',
    'WeatherScenePalette.unknown',
    'WeatherScenePalette.drizzle',
    'WeatherScenePalette.rain',
    'WeatherScenePalette.thunderstorm',
    'AqiReadingPalette._lightBands',
    'AqiReadingPalette._darkBands',
    'RateTrendPalette._risingLight',
    'RateTrendPalette._risingDark',
    'DiffHighlightPalette._addedLight',
    'DiffHighlightPalette._addedDark',
    'DiffHighlightPalette._removedLight',
    'DiffHighlightPalette._removedDark',
    'CodeHighlightPalette._lightInks',
    'CodeHighlightPalette._darkInks',
    'CodeHighlightPalette._lightInk',
    'CodeHighlightPalette._darkInk',
    'CodeHighlightPalette._lightSurface',
    'CodeHighlightPalette._darkSurface',
    'CodeHighlightPalette._lightBorder',
    'CodeHighlightPalette._darkBorder',
  },
  'lib/ui/image_content_palette.dart': {
    'ImageContentPalette.annotationRed',
    'ImageContentPalette.annotationWhite',
    'ImageContentPalette.annotationBlack',
    'ImageContentPalette.annotationInks',
    'ImageContentPalette.neutralPlate',
  },
  'lib/ui/tag_content_palette.dart': {
    'TagContentPalette.blue',
    'TagContentPalette.green',
    'TagContentPalette.cyan',
    'TagContentPalette.purple',
    'TagContentPalette.yellow',
    'TagContentPalette.pink',
    'TagContentPalette.orange',
    'TagContentPalette._darkSelectionInk',
    'TagContentPalette._lightSelectionInk',
  },
  'lib/ui/currency_identity_palette.dart': {
    'CurrencyIdentityPalette.bitcoin',
    'CurrencyIdentityPalette.cash',
    'CurrencyIdentityPalette.litecoin',
    'CurrencyIdentityPalette.centralAfrica',
    'CurrencyIdentityPalette.westAfrica',
    'CurrencyIdentityPalette.caribbean',
    'CurrencyIdentityPalette.pacific',
    'CurrencyIdentityPalette.antilles',
    'CurrencyIdentityPalette.mark',
    'CurrencyIdentityPalette.rimLight',
    'CurrencyIdentityPalette.rimDark',
  },
};

// These two constructors encode supplied image/tag data, not fixed colours.
// Exact expressions prevent a new literal palette hiding in a method body.
const _dataConstructors = {
  'lib/ui/image_content_palette.dart:ImageContentPalette.sampledBackground':
      'Color.fromARGB(255,red,green,blue)',
  'lib/ui/tag_content_palette.dart:TagContentPalette.swatch': 'Color(argb)',
};

void main() {
  test(
    'raw colours and custom shadows stay inside named design exceptions',
    () {
      final violations = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final path = entity.path.replaceAll('\\', '/');
        final visitor = _MaterialRules(path: path);
        final parsed = parseString(
          content: entity.readAsStringSync(),
          throwIfDiagnostics: false,
        );
        parsed.unit.accept(visitor);
        violations.addAll(visitor.violations.map((v) => '$path: $v'));
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    },
  );

  test('colour gate detects aliases, constructors, ARGB lists and CSS', () {
    final visitor = _rules('''
      // Colors.red in prose is not rendered.
      const prose = 'Color(0xff000000)';
      void build() {
        final a = material.Colors.red.shade700;
        final b = const ui.Color(0xff000000);
        final c = Colors.transparent;
        final d = [0xFF4C6FFF, 0xFF06D6A0];
        final css = '.code{color:#abc;background:rgba(0,0,0,.4)}';
      }
    ''');
    expect(visitor.violations, contains('raw Colors.red'));
    expect(visitor.violations, contains('raw Color constructor'));
    expect(
      visitor.violations.where((v) => v.startsWith('raw ARGB')),
      hasLength(3),
    );
    expect(visitor.violations, contains('raw CSS colour'));
  });

  test('an approved palette file does not approve new colour declarations', () {
    final visitor = _rules('''
      class WeatherScenePalette {
        static const clearDay = Color(0xFF4A90D9);
        static const unlisted = Colors.red;
      }
      class UnlistedPalette { static const ink = Color(0xFF112233); }
      const topLevelColour = Colors.blue;
    ''', path: 'lib/ui/content_palette.dart');
    expect(visitor.violations, contains('raw Colors.red'));
    expect(visitor.violations, contains('raw Colors.blue'));
    expect(
      visitor.violations.where((v) => v == 'raw Color constructor'),
      hasLength(1),
    );
    expect(
      visitor.violations.where((v) => v.startsWith('raw ARGB')),
      hasLength(1),
    );
  });

  test(
    'theme-coloured text shadows are rejected in every constructor spelling',
    () {
      for (final expression in [
        'Shadow(color: cs.shadow, blurRadius: 4)',
        'const ui.Shadow(color: cs.shadow, blurRadius: 4)',
        'new material.Shadow(color: cs.shadow, blurRadius: 4)',
        'BoxShadow(color: cs.shadow)',
      ]) {
        final visitor = _rules('void build() { final shadow = $expression; }');
        expect(visitor.violations, hasLength(1), reason: expression);
        expect(visitor.violations.single, startsWith('custom '));
      }
      expect(
        _rules('void build() { Material(shadowColor: cs.shadow); }').violations,
        contains('custom shadowColor'),
      );
      expect(
        _rules('void build() { TextStyle(shadows: effects); }').violations,
        contains('custom shadows'),
      );
    },
  );

  test('approved data constructors do not permit a hidden literal palette', () {
    final visitor = _rules('''
      class TagContentPalette {
        static Color swatch(int argb) => Color(0xFF112233);
      }
    ''', path: 'lib/ui/tag_content_palette.dart');
    expect(visitor.violations, contains('raw Color constructor'));
  });

  test('each approved content-palette colour has its DESIGN.md entry', () {
    // The header's rule (DOC-Z09: neutralPlate came without one). The image,
    // tag and currency palettes are named one by one in DESIGN.md.
    final design = File('DESIGN.md').readAsStringSync();
    for (final file in [
      'lib/ui/image_content_palette.dart',
      'lib/ui/tag_content_palette.dart',
      'lib/ui/currency_identity_palette.dart',
    ]) {
      for (final constant in _approvedConstants[file]!) {
        expect(
          design,
          contains('`${constant.split('.').last}`'),
          reason: constant,
        );
      }
    }
  });
}

_MaterialRules _rules(
  String source, {
  String path = 'lib/features/example.dart',
}) {
  final visitor = _MaterialRules(path: path);
  parseString(content: source, throwIfDiagnostics: false).unit.accept(visitor);
  return visitor;
}

class _MaterialRules extends RecursiveAstVisitor<void> {
  _MaterialRules({required this.path});

  final String path;
  final violations = <String>[];

  ClassDeclaration? _owner(AstNode? node) {
    for (var parent = node; parent != null; parent = parent.parent) {
      if (parent is ClassDeclaration) return parent;
    }
    return null;
  }

  String? _constant(AstNode node) {
    for (AstNode? parent = node; parent != null; parent = parent.parent) {
      if (parent is VariableDeclaration) {
        final list = parent.parent;
        final field = list?.parent;
        final owner = _owner(field?.parent);
        if (list is VariableDeclarationList &&
            list.isConst &&
            field is FieldDeclaration &&
            field.isStatic &&
            owner != null) {
          return '${owner.namePart.typeName.lexeme}.${parent.name.lexeme}';
        }
        return null;
      }
    }
    return null;
  }

  bool _approved(AstNode node) =>
      _approvedConstants[path]?.contains(_constant(node)) ?? false;

  bool _dataConstructor(AstNode node) {
    for (
      AstNode? parent = node.parent;
      parent != null;
      parent = parent.parent
    ) {
      if (parent is MethodDeclaration) {
        final owner = _owner(parent.parent);
        if (owner == null) return false;
        final key =
            '$path:${owner.namePart.typeName.lexeme}.${parent.name.lexeme}';
        return _dataConstructors[key] ==
            node.toSource().replaceAll(RegExp(r'\s+'), '');
      }
    }
    return false;
  }

  void _colour(AstNode node, String name) {
    if (!_approved(node) && name != 'transparent') {
      violations.add('raw Colors.$name');
    }
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.prefix.name == 'Colors') _colour(node, node.identifier.name);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.target?.toSource().split('.').last == 'Colors') {
      _colour(node, node.propertyName.name);
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final type = node.constructorName.type.toSource().split('.').last;
    if (type == 'Color' && !_approved(node) && !_dataConstructor(node)) {
      violations.add('raw Color constructor');
    }
    if (type == 'BoxShadow' || type == 'Shadow') violations.add('custom $type');
    super.visitInstanceCreationExpression(node);
  }

  // Without name resolution, an omitted `new` may parse as a method call.
  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    final target = node.target?.toSource().split('.').last;
    final isConstructor =
        name == 'Color' ||
        (target == 'Color' &&
            const {'from', 'fromARGB', 'fromRGBO'}.contains(name));
    if (isConstructor && !_approved(node) && !_dataConstructor(node)) {
      violations.add('raw Color constructor');
    }
    if (name == 'BoxShadow' || name == 'Shadow') violations.add('custom $name');
    super.visitMethodInvocation(node);
  }

  @override
  void visitIntegerLiteral(IntegerLiteral node) {
    if (RegExp(r'^0[xX][0-9a-fA-F]{8}$').hasMatch(node.literal.lexeme) &&
        !_approved(node)) {
      final args = node.parent;
      final call = args?.parent;
      // Random.nextInt's upper bound is an integer range, not colour data.
      if (!(args is ArgumentList &&
          call is MethodInvocation &&
          call.methodName.name == 'nextInt')) {
        violations.add('raw ARGB ${node.literal.lexeme}');
      }
    }
    super.visitIntegerLiteral(node);
  }

  void _css(String text) {
    if (RegExp(
      r'#(?:[0-9a-f]{8}|[0-9a-f]{6}|[0-9a-f]{4}|[0-9a-f]{3})\b|rgba?\(\s*\d|(?:color|background(?:-color)?|border(?:-color)?|outline(?:-color)?)\s*:[^;{}]*\b(?:black|white|red|green|blue|yellow|orange|purple|pink|gr[ae]y)\b',
      caseSensitive: false,
    ).hasMatch(text)) {
      violations.add('raw CSS colour');
    }
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    _css(node.value);
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitInterpolationString(InterpolationString node) {
    _css(node.value);
    super.visitInterpolationString(node);
  }

  @override
  void visitNamedArgument(NamedArgument node) {
    if (node.name.lexeme == 'shadowColor' &&
        !node.argumentExpression.toSource().endsWith('Colors.transparent')) {
      violations.add('custom shadowColor');
    }
    if (node.name.lexeme == 'shadows' &&
        node.argumentExpression is! NullLiteral &&
        !(node.argumentExpression is ListLiteral &&
            (node.argumentExpression as ListLiteral).elements.isEmpty)) {
      violations.add('custom shadows');
    }
    super.visitNamedArgument(node);
  }
}
