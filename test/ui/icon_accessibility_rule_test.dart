import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every icon-only button has a tooltip or surrounding spoken name', () {
    final failures = <String>[];
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final parsed = parseString(
        content: file.readAsStringSync(),
        throwIfDiagnostics: false,
      );
      parsed.unit.accept(
        _IconNames((node) {
          final line = parsed.lineInfo.getLocation(node.offset).lineNumber;
          failures.add('${file.path}:$line');
        }),
      );
    }
    expect(
      failures,
      isEmpty,
      reason: 'Icon-only buttons need a spoken name:\n${failures.join('\n')}',
    );
  });

  test(
    'name gate rejects bare icons and accepts explicitly named controls',
    () {
      final failures = <AstNode>[];
      parseString(
        content: '''
      void build() {
        IconButton(icon: Icon(Icons.add), onPressed: act);
        IconButton(tooltip: '', icon: Icon(Icons.add), onPressed: act);
        TopBarIconButton(tooltip: label, icon: Icon(Icons.add), onPressed: act);
        Semantics(label: label, child: IconButton(icon: Icon(Icons.add), onPressed: act));
        Tooltip(message: label, child: IconButton.filled(icon: Icon(Icons.add), onPressed: act));
      }
    ''',
        throwIfDiagnostics: false,
      ).unit.accept(_IconNames(failures.add));
      expect(failures, hasLength(2));
    },
  );
}

class _IconNames extends RecursiveAstVisitor<void> {
  _IconNames(this.report);
  final void Function(AstNode) report;
  static const buttons = {'IconButton', 'TopBarIconButton'};
  static const variants = {'filled', 'filledTonal', 'outlined'};

  bool _hasName(ArgumentList arguments, Set<String> names) =>
      arguments.arguments.whereType<NamedArgument>().any(
        (argument) =>
            names.contains(argument.name.lexeme) &&
            argument.argumentExpression is! NullLiteral &&
            (argument.argumentExpression is! StringLiteral ||
                (argument.argumentExpression as StringLiteral).stringValue
                        ?.trim()
                        .isNotEmpty ==
                    true),
      );

  bool _wrappedName(AstNode node) {
    for (var parent = node.parent; parent != null; parent = parent.parent) {
      if (parent is MethodInvocation) {
        if (parent.methodName.name == 'Semantics' &&
            _hasName(parent.argumentList, {'label'})) {
          return true;
        }
        if (parent.methodName.name == 'Tooltip' &&
            _hasName(parent.argumentList, {'message'})) {
          return true;
        }
      }
      if (parent is InstanceCreationExpression) {
        final name = parent.constructorName.type.name.lexeme;
        if (name == 'Semantics' && _hasName(parent.argumentList, {'label'})) {
          return true;
        }
        if (name == 'Tooltip' && _hasName(parent.argumentList, {'message'})) {
          return true;
        }
      }
    }
    return false;
  }

  void _check(AstNode node, ArgumentList arguments) {
    if (!_hasName(arguments, {'tooltip', 'semanticLabel'}) &&
        !_wrappedName(node)) {
      report(node);
    }
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (buttons.contains(node.constructorName.type.name.lexeme)) {
      _check(node, node.argumentList);
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.target?.toSource().split('.').last;
    if (buttons.contains(node.methodName.name) ||
        (buttons.contains(target) && variants.contains(node.methodName.name))) {
      _check(node, node.argumentList);
    }
    super.visitMethodInvocation(node);
  }
}
