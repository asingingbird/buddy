// §2.5 secret-boundary gate — cross-platform (pure Dart, no grep/bash).
//
// Only `lib/data/secure/` and `lib/services/` may import the secret store or
// raw HTTP clients. UI / application / domain / features must go through
// LlmService instead of touching keys or HTTP directly. This is the
// mechanically-enforced code boundary the architecture relies on.
//
// Run: `dart run tool/check_secret_boundary.dart`
// (Windows/macOS/Linux — no external tools required.)
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// Network packages may only be reached through services.
const _forbidden = [
  'package:flutter_secure_storage',
  'package:dio',
  'package:http/',
  'package:web_socket_channel/',
  'package:web/',
];

/// Directories (relative to lib/) allowed to use the forbidden imports.
const _allowedPrefixes = ['data/secure/', 'services/'];

const _dioTypeImports = {
  // Classifies Dio error types for localized messages; no key reads or HTTP.
  'ui/widgets/error_presenter.dart',
};
const _secureInterfaces = {
  'lib/data/secure/secure_key_store.dart',
  'lib/data/secure/mask_secret.dart',
};

String _resolvedLibrary(String source, String uri) {
  if (uri.startsWith('package:buddy/')) {
    return 'lib/${uri.substring('package:buddy/'.length)}';
  }
  return Uri(path: 'lib/$source').resolve(uri).path;
}

class _NetworkCalls extends RecursiveAstVisitor<void> {
  _NetworkCalls(this.report, {required this.allowRemoteImages});

  final void Function(AstNode node) report;
  final bool allowRemoteImages;
  static const transports = {
    'Dio',
    'HttpClient',
    'WebSocket',
    'Socket',
    'SecureSocket',
    'RawSocket',
    'HttpServer',
  };

  /// Whether `type.member` (a call, creation or tear-off) can reach the
  /// network: any transport member, or a remote image outside the approved
  /// widget.
  bool _reaches(String? type, String? member) =>
      transports.contains(type) ||
      (!allowRemoteImages &&
          (type == 'NetworkImage' || (type == 'Image' && member == 'network')));

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final constructor = node.constructorName;
    if (_reaches(constructor.type.name.lexeme, constructor.name?.name)) {
      report(node);
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.target?.toSource().split('.').last;
    final method = node.methodName.name;
    // Unresolved implicit constructors are method invocations in parseString.
    if (_reaches(target, method) || _reaches(method, null)) report(node);
    super.visitMethodInvocation(node);
  }

  // Tear-offs (`HttpClient.new`, `Socket.connect`, `io.RawSocket.connect`)
  // reach the network as soon as the stored function is called.
  @override
  void visitConstructorReference(ConstructorReference node) {
    final constructor = node.constructorName;
    if (_reaches(constructor.type.name.lexeme, constructor.name?.name)) {
      report(node);
    }
    super.visitConstructorReference(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (_reaches(node.prefix.name, node.identifier.name)) report(node);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    final target = node.target?.toSource().split('.').last;
    if (_reaches(target, node.propertyName.name)) report(node);
    super.visitPropertyAccess(node);
  }
}

Future<void> main() async {
  final libDir = Directory('lib');
  if (!libDir.existsSync()) {
    stderr.writeln('✗ run from the project root (no lib/ here)');
    exit(2);
  }

  final violations = <String>[];

  await for (final entity in libDir.list(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;

    // Path relative to lib/, using forward slashes on every OS.
    final rel = entity.path
        .replaceFirst(RegExp(r'^lib[\\/]'), '')
        .replaceAll('\\', '/');
    final allowed = _allowedPrefixes.any(rel.startsWith);
    if (allowed) continue;

    final source = await entity.readAsString();
    final parsed = parseString(content: source, throwIfDiagnostics: false);
    final allowRemoteImages = rel == 'ui/widgets/markdown_remote_content.dart';
    var hasReviewedDioImport = false;
    for (final directive
        in parsed.unit.directives.whereType<UriBasedDirective>()) {
      final uris = <String?>[directive.uri.stringValue];
      if (directive is NamespaceDirective) {
        uris.addAll(
          directive.configurations.map(
            (configuration) => configuration.uri.stringValue,
          ),
        );
      }
      for (final uri in uris.whereType<String>()) {
        final reviewedDioImport =
            uri == 'package:dio/dio.dart' &&
            directive is ImportDirective &&
            _dioTypeImports.contains(rel);
        hasReviewedDioImport |= reviewedDioImport;
        final resolved = _resolvedLibrary(rel, uri);
        final concreteSecretStore =
            resolved.startsWith('lib/data/secure/') &&
            !_secureInterfaces.contains(resolved);
        if (concreteSecretStore ||
            (_forbidden.any(uri.contains) && !reviewedDioImport)) {
          final line = parsed.lineInfo.getLocation(directive.offset).lineNumber;
          violations.add('lib/$rel:$line: import/export \'$uri\'');
        }
      }
    }
    if (_dioTypeImports.contains(rel) && !hasReviewedDioImport) {
      violations.add('lib/$rel: stale Dio type-import exemption');
    }
    parsed.unit.accept(
      _NetworkCalls((node) {
        final line = parsed.lineInfo.getLocation(node.offset).lineNumber;
        violations.add('lib/$rel:$line: raw network call');
      }, allowRemoteImages: allowRemoteImages),
    );
  }

  if (violations.isNotEmpty) {
    stderr.writeln(
      '✗ Secret-boundary violation (§2.5): concrete secret store / raw '
      'network access outside data/secure/ or services/',
    );
    for (final v in violations) {
      stderr.writeln('  $v');
    }
    exit(1);
  }

  stdout.writeln('✓ Secret-boundary gate passed (§2.5)');
}
