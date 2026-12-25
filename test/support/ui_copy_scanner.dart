/// A context-aware scanner for user-facing copy written inline in `lib/`
/// instead of coming from the translation catalog.
///
/// A regex over `Text('…')` is not enough: the literals that actually leak
/// English into a Chinese UI hide in `Tooltip(message:)`, in the app's own
/// widgets (`SettingsInfoBanner(text:)`, `SettingsSectionLabel(label:)`), in
/// ternaries (`Text(copied ? 'Copied' : 'Copy')`), and in toast/notification
/// helpers (`_toast('…')`, `Report.error(ref, 'tag', '…')`). Meanwhile `lib/`
/// is full of literals that must NOT be touched — prompts, log lines, ids, map
/// keys, header names, vendor and model names, and the canonical English in
/// const data tables such as `NavDestination(label: 'Chat')`, whose `id` is
/// what gets persisted.
///
/// Telling those apart needs the CALL a literal sits in, not just the parameter
/// name, so this walks the source with a small Dart lexer and reports, for each
/// single-line literal, the innermost enclosing call plus the argument
/// position it occupies. Membership is then decided by an INCLUSION list of
/// calls known to render strings — so a new data class is silently ignored,
/// while a new screen is covered the moment it uses a known widget.
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'dart_literal_scan.dart' show ScanResult, scanSource;

/// One display-copy source token (a literal or raw exception expression), with its call context.
class ScannedLiteral {
  const ScannedLiteral({
    required this.text,
    required this.offset,
    required this.callee,
    required this.argName,
    required this.positional,
    required this.matchedAgainst,
    this.isParamDefault = false,
    this.binder,
    this.scope = const [],
  });

  /// Source text: literal quotes excluded, or a raw exception expression.
  final String text;

  /// Character offset of the source token, for reporting a line number.
  final int offset;

  /// Dotted identifier opening the innermost enclosing call (`Tooltip`,
  /// `Report.error`, `MenuPickerField.field`), or null when the literal is not
  /// directly inside a call's argument list.
  ///
  /// For a parameter DEFAULT ([isParamDefault]) this is the class declaring the
  /// constructor instead, so the literal is judged exactly as if every omitting
  /// caller had written it out — which is what they render.
  final String? callee;

  /// The named argument this literal is passed as, or null when positional. For
  /// a parameter default, the parameter it initializes.
  final String? argName;

  /// Index among the call's POSITIONAL arguments, or -1 when named.
  final int positional;

  /// The literal is compared or pattern-matched, not rendered: `lang == 'zh'`,
  /// `case 'zh':`, `'zh' => …`. Such a literal is a stable id the code branches
  /// on — translating it would change program behavior, not the UI — and it
  /// occurs inside display arguments constantly (`Text(lang == 'zh' ? a : b)`).
  final bool matchedAgainst;

  /// The literal is a constructor parameter's DEFAULT value
  /// (`BookFlipLoader({this.caption = 'Looking it up…'})`) rather than an
  /// argument at a call site.
  final bool isParamDefault;

  /// The local this literal is the value of (`final tip = 'A key is invalid…'`),
  /// or null when it is not a plain initializer. Paired with [scope] to find the
  /// rendering positions that local reaches.
  final String? binder;

  /// The block path the literal sits in: one id per enclosing `{` block. A
  /// binding is visible to a use whose path starts with the binding's.
  final List<int> scope;
}

/// A bare identifier passed as an argument — `Tooltip(message: tip)`.
///
/// The other half of following a literal through a local: this says the value of
/// `tip` reaches a tooltip; the literal's [ScannedLiteral.binder] says where that
/// value came from.
class ScannedIdentifierArg {
  const ScannedIdentifierArg({
    required this.name,
    required this.offset,
    required this.scope,
    required this.callee,
    required this.argName,
    required this.positional,
  });

  /// The identifier as written (`tip`, `l10n.actionSave`).
  final String name;
  final int offset;

  /// The block path of the USE (see [ScannedLiteral.scope]).
  final List<int> scope;

  final String? callee;
  final String? argName;
  final int positional;
}

/// The argument positions of one call that a widget renders to the user.
class RenderedArgs {
  const RenderedArgs({this.named = const {}, this.positional = const {}});

  final Set<String> named;
  final Set<int> positional;

  bool covers(ScannedLiteral lit) => lit.argName == null
      ? positional.contains(lit.positional)
      : named.contains(lit.argName);
}

/// Parameter names that are display copy whatever the call is: Flutter's own
/// spellings, which no data class in this repo reuses for anything else.
const Set<String> unambiguousDisplayParams = {
  'tooltip',
  'hintText',
  'labelText',
  'helperText',
  'semanticLabel',
  // Text's own spelling: what a screen reader says for the text.
  'semanticsLabel',
  'errorText',
  'counterText',
  'prefixText',
  'suffixText',
};

/// Parameter names that are display copy ONLY when the call is a widget or a
/// known UI helper — `title`/`text`/`message` also name payload fields on
/// entities, requests, and log records all over `lib/`.
///
/// Matched by SUFFIX at a camelCase boundary, so a widget's `submitLabel`,
/// `cancelLabel` and `refreshTooltip` are covered without listing every
/// composite a screen invents — which is how `FoldCard(refreshTooltip:
/// 'Refresh')` slipped past an exact-match list.
const Set<String> widgetDisplayParams = {
  'label',
  'caption',
  'title',
  'subtitle',
  'message',
  'text',
  'hint',
  'tooltip',
  'placeholder',
  'description',
  'headline',
};

/// Whether [param] is one of [widgetDisplayParams], exactly or as its
/// camelCase-final word (`submitLabel` → `label`, but `labelled` → no).
bool isWidgetDisplayParam(String param) {
  for (final base in widgetDisplayParams) {
    if (param == base) return true;
    if (param.length <= base.length) continue;
    if (!param.toLowerCase().endsWith(base)) continue;
    // The suffix must start its own word: `submitLabel`, never `sublabel`.
    final at = param.length - base.length;
    if (param[at] == param[at].toUpperCase()) return true;
  }
  return false;
}

/// Calls that render a string in a position `widgetDisplayParams` cannot name —
/// a bare positional argument, or a specific slot in a helper's signature.
///
/// Keyed by the dotted identifier as written at the call site, so
/// `Report.error(ref, tag, message)` can count its message and skip its tag.
const Map<String, RenderedArgs> renderedByCall = {
  // The text widgets: first positional argument is the rendered string.
  'Text': RenderedArgs(positional: {0}),
  'SelectableText': RenderedArgs(positional: {0}),
  'TextSpan': RenderedArgs(named: {'text'}),
  // Flutter widgets that take a String (not a Widget) for their label.
  'Tooltip': RenderedArgs(named: {'message'}),
  'Semantics': RenderedArgs(named: {'label', 'hint', 'value'}),
  'NavigationDestination': RenderedArgs(named: {'label', 'tooltip'}),
  'NavigationRailDestination': RenderedArgs(named: {'label'}),
  'BottomNavigationBarItem': RenderedArgs(named: {'label'}),
  'Tab': RenderedArgs(named: {'text'}),
  'ToastAction': RenderedArgs(named: {'label'}),
  // What a screen reader announces: (message, direction) and (view,
  // message, direction).
  'SemanticsService.announce': RenderedArgs(positional: {0}),
  'SemanticsService.sendAnnouncement': RenderedArgs(positional: {1}),
  // The capability bar's text cell: `CapText(value)` is rendered verbatim by
  // `CapabilityBar` (see its `CapText(:final value) => Text(value)` arm), and it
  // takes that value POSITIONALLY — so no parameter name can reach it and the
  // Draw bar printed `draft.quality.name` for a whole wave unseen.
  'CapText': RenderedArgs(positional: {0}),
  // The app's toast and notification surfaces.
  'showFadeToast': RenderedArgs(named: {'message'}),
  'Report.info': RenderedArgs(positional: {1}),
  'Report.error': RenderedArgs(positional: {2}),
  'Report.warn': RenderedArgs(positional: {2}),
  'Report.errorFrom': RenderedArgs(positional: {2}),
  'Report.errorContext': RenderedArgs(positional: {2}),
  'Report.warnFrom': RenderedArgs(positional: {2}),
  // Per-screen message helpers forward their argument to the shared toast.
  '_toast': RenderedArgs(positional: {0}),
  '_explain': RenderedArgs(positional: {0}),
  '_snack': RenderedArgs(positional: {0}),
};

/// Rendering calls matched on the METHOD name alone, because the receiver is
/// whatever expression reached it: `ref.read(notificationServiceProvider
/// .notifier).push('…')`, `_notify.flash('…')`.
///
/// Only names whose sole purpose is to show a message to the user belong here —
/// a method named `send` or `write` would sweep in protocol payloads.
const Map<String, RenderedArgs> renderedByMethod = {
  // NotificationService.push(message, level:, dedupeKey:) — the notification
  // centre, which is a user-facing list.
  'push': RenderedArgs(positional: {0}),
  'flash': RenderedArgs(positional: {0}),
};

/// Widget classes declared in [source], so a literal in one of their
/// [widgetDisplayParams] is known to reach the screen.
///
/// Derived rather than listed: the app declares 200+ widgets, and a hand-kept
/// list would silently stop covering the next one.
Set<String> widgetClassesIn(String source) => RegExp(
  r'class\s+(\w+)(?:<[^{]*?>)?\s+extends\s+'
  r'(?:StatelessWidget|StatefulWidget|ConsumerWidget'
  r'|ConsumerStatefulWidget|HookWidget|HookConsumerWidget)',
).allMatches(source).map((m) => m.group(1)!).toSet();

/// Every widget class declared anywhere under `lib/`, keyed by name.
Set<String> widgetClassesInLib() {
  final names = <String>{};
  for (final f in Directory('lib').listSync(recursive: true)) {
    if (f is! File || !f.path.endsWith('.dart')) continue;
    names.addAll(widgetClassesIn(f.readAsStringSync()));
  }
  return names;
}

/// The class part of a callee: `MenuPickerField.field` → `MenuPickerField`, so a
/// named constructor is recognised as its class.
String classOf(String callee) => callee.split('.').first;

/// Whether [literal] carries something a translator would act on, rather than
/// pure interpolation, punctuation or a number (`'${a} → ${b}'`, `'   ·   '`):
/// two Latin letters, or one Han, kana or Hangul letter, which is a word on
/// its own (`'已保存'`, `'高'`). A Chinese literal in a display position is an
/// English screen showing Chinese, as an English one is a Chinese screen
/// showing English (XC-73 line 10: two ASCII letters alone let every Chinese
/// literal through); full-width punctuation alone (`'：'`, `'。'`) is not copy.
///
/// A route path or URL is excluded whatever position it sits in: `push` names
/// both the notification centre and go_router's navigation, and no message in
/// this app is a bare slash-path. A version-stamped identifier
/// (`PP-OCRv6`, `kokoro-multi-lang-v1_0`, `gpt-4o`) is excluded for the same reason —
/// it NAMES a model, so translating it would name one that does not exist.
/// Deciding both here rather than per-call keeps the rule from having to be
/// restated for every receiver.
bool isCopy(String literal) {
  if (_pathLike.hasMatch(literal)) return false;
  if (_versionedId.hasMatch(literal)) return false;
  final text = literal.replaceAll(RegExp(r'\$\{[^}]*\}|\$\w+'), '');
  return RegExp(r'[A-Za-z]{2}').hasMatch(text) || _cjkLetter.hasMatch(text);
}

/// A Han, Hiragana, Katakana or Hangul letter: the scripts whose single
/// letter is already a word to translate.
final _cjkLetter = RegExp(
  r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]',
  unicode: true,
);

/// A route path (`/settings/voice/models`) or an absolute URL — an address, not
/// a sentence. Requires no whitespace, so a message that merely contains a
/// slash ('Merge / Replace') is still copy.
final _pathLike = RegExp(r'^(?:/[^\s]*|[a-z][a-z0-9+.-]*://\S*)$');

/// A model or product identifier: one whitespace-free `-`/`_`-joined token that
/// either carries a digit (`PP-OCRv6`, `gpt-4o`) or is entirely lower-case
/// (`kokoro-en`, `silero-vad`). No message in this app has that shape —
/// a hyphenated word a user reads (`Re-check`, `Merge / Replace`) is capitalized
/// and digit-free — and every such string is a name a vendor chose.
final _versionedId = RegExp(
  r'^(?=[A-Za-z0-9._-]*[-_])'
  r'(?:(?=[A-Za-z0-9._-]*\d)[A-Za-z0-9._-]+|[a-z0-9._-]+)$',
);

/// Decides whether a scanned literal is copy that renders to the user.
///
/// [widgetClasses] is the set of widget classes in scope — pass
/// [widgetClassesInLib] for a whole-repo scan, or [widgetClassesIn] of the
/// snippet under test.
class UiCopyRule {
  const UiCopyRule(this.widgetClasses);

  final Set<String> widgetClasses;

  bool renders(ScannedLiteral lit) {
    // A compared or pattern-matched literal is a stable id the code branches on
    // — translating it would change behavior, not the UI.
    if (lit.matchedAgainst) return false;
    // A Flutter display parameter is display copy wherever it appears; no data
    // class in `lib/` names a field `tooltip` or `hintText`.
    if (lit.argName != null && unambiguousDisplayParams.contains(lit.argName)) {
      return true;
    }
    final callee = lit.callee;
    if (callee == null) return false;
    final known = renderedByCall[callee];
    if (known != null && known.covers(lit)) return true;
    final byMethod = renderedByMethod[callee.split('.').last];
    if (byMethod != null && byMethod.covers(lit)) return true;
    // `label`/`text`/`title`… only count inside something that builds a widget,
    // which is what keeps `NavDestination(label: 'Chat')` (const registry data
    // whose id is persisted) and `ProviderProbeResult(message: …)` out.
    return lit.argName != null &&
        isWidgetDisplayParam(lit.argName!) &&
        widgetClasses.contains(classOf(callee));
  }

  /// Whether a use in [use] can see a binding declared in [binding] — the use's
  /// block path starts with the binding's.
  static bool _visible(List<int> binding, List<int> use) {
    if (binding.length > use.length) return false;
    for (var k = 0; k < binding.length; k++) {
      if (binding[k] != use[k]) return false;
    }
    return true;
  }

  /// The rendering positions the value of a local reaches, as literals judged at
  /// the point of USE.
  ///
  /// Deliberately conservative: only a use of the same name, visible from the
  /// binding's block, LATER in the file. It does not track reassignment or
  /// shadowing, so it can attribute a literal to a use that a re-bound name
  /// actually feeds — which errs toward reporting a leak, never toward hiding
  /// one.
  ScannedLiteral _atUse(ScannedLiteral lit, ScannedIdentifierArg use) =>
      ScannedLiteral(
        text: lit.text,
        offset: lit.offset,
        callee: use.callee,
        argName: use.argName,
        positional: use.positional,
        matchedAgainst: false,
      );

  /// The literals in [result] that render to the user unlocalized — including
  /// the ones that reach a rendering position through a local.
  Iterable<ScannedLiteral> hits(ScanResult result) {
    final out = <ScannedLiteral>[];
    // The lexer intentionally does not trace method calls. AST ancestry catches
    // direct exception conversions without matching comments, logs or safely
    // presented errors, and does not double-count string interpolation.
    final parsed = parseString(
      content: result.source,
      throwIfDiagnostics: false,
    );
    parsed.unit.accept(_RawExceptionArguments(out.add));
    // Self-test snippets can be standalone statements rather than complete
    // compilation units. Parse those in a function while retaining offsets.
    if (parsed.errors.isNotEmpty) {
      const prefix = 'void _scan() {\n';
      parseString(
        content: '$prefix${result.source}\n;}',
        throwIfDiagnostics: false,
      ).unit.accept(
        _RawExceptionArguments((hit) {
          if (!out.any((other) => other.offset == hit.offset)) out.add(hit);
        }, sourceOffset: prefix.length),
      );
    }
    for (final lit in result.literals) {
      if (lit.callee?.startsWith('l10n.') == true &&
          RegExp(
            r'\$(?:e\b|error\b|exception\b|\{(?:e|error|exception)(?:\}|\.))',
          ).hasMatch(lit.text)) {
        out.add(lit);
        continue;
      }
      if (!isCopy(lit.text)) continue;
      if (renders(lit)) {
        out.add(lit);
        continue;
      }
      final name = lit.binder;
      if (name == null) continue;
      // One hop: does this local's value reach a rendering argument?
      for (final use in result.identifierArgs) {
        if (use.name != name) continue;
        if (use.offset < lit.offset) continue;
        if (!_visible(lit.scope, use.scope)) continue;
        if (renders(_atUse(lit, use))) {
          out.add(lit);
          break;
        }
      }
    }
    return out;
  }
}

/// Every literal in [source] this rule considers unlocalized display copy.
///
/// The one-call form the whole-repo gate and the self-tests share, so both judge
/// a file exactly the same way.
Iterable<ScannedLiteral> hitsIn(
  String source, {
  Set<String> widgets = const {},
}) =>
    UiCopyRule(widgetClassesIn(source).union(widgets)).hits(scanSource(source));

class _RawExceptionArguments extends RecursiveAstVisitor<void> {
  _RawExceptionArguments(this.report, {this.sourceOffset = 0});
  final void Function(ScannedLiteral) report;
  final int sourceOffset;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == 'toString' &&
        const {'e', 'error', 'exception'}.contains(node.target?.toSource())) {
      for (var parent = node.parent; parent != null; parent = parent.parent) {
        if (parent is StringInterpolation) break;
        if (parent is MethodInvocation && parent.target?.toSource() == 'l10n') {
          report(
            ScannedLiteral(
              text: node.toSource(),
              offset: node.offset - sourceOffset,
              callee: 'l10n.${parent.methodName.name}',
              argName: null,
              positional: 0,
              matchedAgainst: false,
            ),
          );
          break;
        }
        // A typed/localized presenter is not raw exception display.
        if (parent is MethodInvocation) break;
      }
    }
    super.visitMethodInvocation(node);
  }
}
