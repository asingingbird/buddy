import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:flutter_test/flutter_test.dart';

/// R9 (owner, 2026-11-15): every selectable text and text field in the app
/// right-clicks into the app's rounded menu. A new site that forgets the
/// builder shows Flutter's square-highlight menu on Linux and Windows, so
/// this guards each one.
void main() {
  test('every selectable text and text field passes the app menu', () {
    final missing = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll('\\', '/');
      missing.addAll(
        _sitesWithoutAppMenu(entity.readAsStringSync()).map((s) => '$path: $s'),
      );
    }
    expect(
      missing,
      isEmpty,
      reason:
          'Pass contextMenuBuilder: appTextContextMenu (appSelectionContextMenu '
          'for a SelectionArea), and selectable: false to a markdown_widget '
          'block under an app SelectionArea.',
    );
  });

  test('the scan sees every constructor form, and only real sites', () {
    expect(
      _sitesWithoutAppMenu('''
      // SelectableText('a comment') is not a site.
      const prose = "TextField()";
      Widget a() => SelectableText('x');
      Widget b() => SelectableText.rich(span, contextMenuBuilder: appTextContextMenu);
      Widget c() => const TextField();
      Widget d() => TextFormField(contextMenuBuilder: appTextContextMenu);
      Widget e() => SelectionArea(child: x);
      Widget f() => SelectionArea(contextMenuBuilder: appSelectionContextMenu, child: x);
      Widget g() => MarkdownBlock(data: d);
      Widget h() => MarkdownBlock(data: d, selectable: false);
      Widget i() => SelectableText(t, contextMenuBuilder: _menu);
      Widget j() => TextField(contextMenuBuilder: (c, s) => appTextContextMenu(c, s, buttonItems: x));
      Widget k() => TextField(contextMenuBuilder: (c, s) { return appTextContextMenu(c, s); });
      Widget l() => TextField(contextMenuBuilder: (c, s) => _menu(c, s));
      '''),
      [
        'line 3: SelectableText',
        'line 5: TextField',
        'line 7: SelectionArea',
        'line 9: MarkdownBlock',
        'line 11: SelectableText',
        'line 14: TextField',
      ],
    );
  });
}

const _textWidgets = {
  'SelectableText',
  'TextField',
  'TextFormField',
  'CupertinoTextField',
};
const _appMenus = {'appTextContextMenu', 'appSelectionContextMenu'};

List<String> _sitesWithoutAppMenu(String source) {
  final parsed = parseString(content: source, throwIfDiagnostics: false);
  final visitor = _Sites(parsed.lineInfo);
  parsed.unit.accept(visitor);
  return visitor.missing;
}

class _Sites extends RecursiveAstVisitor<void> {
  _Sites(this.lines);

  final LineInfo lines;
  final missing = <String>[];

  void _check(String type, ArgumentList arguments, int offset) {
    final named = {
      for (final a in arguments.arguments.whereType<NamedArgument>())
        a.name.lexeme: a.argumentExpression,
    };
    final selectable = named['selectable'];
    final ok = switch (type) {
      'MarkdownBlock' ||
      'MarkdownWidget' => selectable is BooleanLiteral && !selectable.value,
      _ => _isAppMenu(named['contextMenuBuilder']),
    };
    if (!ok) {
      missing.add('line ${lines.getLocation(offset).lineNumber}: $type');
    }
  }

  /// The app's menu itself, or a closure that returns a call to it (a field
  /// that changes its items, as the skill editor's Description pastes its
  /// own way).
  static bool _isAppMenu(Expression? builder) {
    if (builder is SimpleIdentifier) return _appMenus.contains(builder.name);
    if (builder is! FunctionExpression) return false;
    final returned = switch (builder.body) {
      ExpressionFunctionBody(:final expression) => expression,
      BlockFunctionBody(:final block) => switch (block.statements.lastOrNull) {
        ReturnStatement(:final expression) => expression,
        _ => null,
      },
      _ => null,
    };
    return returned is MethodInvocation &&
        returned.target == null &&
        _appMenus.contains(returned.methodName.name);
  }

  bool _isSite(String type) =>
      _textWidgets.contains(type) ||
      type == 'SelectionArea' ||
      type == 'MarkdownBlock' ||
      type == 'MarkdownWidget';

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // Unresolved, `SelectableText(…)` parses as a call and
    // `SelectableText.rich(…)` as a call on the class name.
    final target = node.target;
    final type = switch (target) {
      null => node.methodName.name,
      SimpleIdentifier(:final name) when node.methodName.name == 'rich' => name,
      _ => null,
    };
    if (type != null && _isSite(type)) {
      _check(type, node.argumentList, node.offset);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final type = node.constructorName.type.name.lexeme;
    if (_isSite(type)) _check(type, node.argumentList, node.offset);
    super.visitInstanceCreationExpression(node);
  }
}
