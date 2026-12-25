/// A single-purpose Dart lexer: every string literal in a source file, together
/// with the call it is an argument to.
///
/// The UI-copy gate has to distinguish `Tooltip(message: 'Close')` from
/// `ProviderProbeResult(message: 'no key')` and `Report.error(ref, 'stt', msg)`
/// from `Report.info(tag, msg)`. A parameter name alone cannot do that, and a
/// regex cannot see which positional slot a literal occupies, so this walks the
/// source tracking bracket frames and, per frame, the argument being built. The
/// bookkeeping lives in `dart_scan_state.dart`; this file is the dispatch loop.
///
/// It also follows a literal ONE conservative hop past its own position, because
/// two shapes leaked English through a gate that only looked at arguments:
///
///  * a widget constructor DEFAULT — `BookFlipLoader({this.caption = 'Looking
///    it up…'})`. Nothing at the call site is English, so the argument scan sees
///    nothing, yet every caller that omits the argument renders the default.
///  * a LOCAL that is rendered — `final tip = 'A key is invalid…';
///    Tooltip(message: tip)`. Moving the literal one line up hid it completely.
///
/// Neither hop is dataflow analysis: a default is attributed to the parameter it
/// initializes, and a local is followed only when the literal IS the whole
/// initializer (through ternaries and grouping, never through a call) and the
/// binding's block encloses the use. Anything more tangled comes back
/// unattributed, which the gate treats as "not known to render".
library;

import 'dart_scan_state.dart';
import 'dart_token_spans.dart';
import 'ui_copy_scanner.dart' show ScannedIdentifierArg, ScannedLiteral;

/// Everything one pass over a source file found: the string literals, and the
/// bare identifiers passed as arguments.
///
/// The two together are what let the gate follow a literal through a LOCAL: a
/// literal knows which variable it initializes, an identifier argument knows
/// which variable reached a rendering position, and the block paths on both say
/// whether they are the same variable.
class ScanResult {
  const ScanResult({
    required this.source,
    required this.literals,
    required this.identifierArgs,
  });

  final String source;
  final List<ScannedLiteral> literals;
  final List<ScannedIdentifierArg> identifierArgs;
}

/// Whether [c] can start a Dart identifier.
bool _idStart(String c) => RegExp(r'[A-Za-z_$]').hasMatch(c);
bool _idPart(String c) => RegExp(r'[A-Za-z0-9_$]').hasMatch(c);

/// Keywords whose `(` opens a condition, not an argument list — so a literal
/// inside one is never a rendered argument (`if (mode == 'zh')`).
const Set<String> _controlKeywords = {
  'if',
  'for',
  'while',
  'switch',
  'catch',
  'assert',
  'return',
};

/// Every string literal in [source], in source order — [scanSource] without the
/// identifier arguments, for callers that only classify literals by position.
List<ScannedLiteral> scanLiterals(String source) => scanSource(source).literals;

/// Every string literal and pure-identifier argument in [source], in source
/// order.
///
/// Literals inside `${…}` interpolation are skipped: the enclosing literal is
/// reported whole (with the interpolation left as written), which is what the
/// copy test wants — `'Imported $n file${n == 1 ? '' : 's'}'` is one message.
ScanResult scanSource(String source) {
  final out = <ScannedLiteral>[];
  final st = ScanState();
  String? chain;
  var pendingDot = false;
  var lastWasIdent = false;
  String lastIdent = '';
  // True right after `==`, `!=`, `case`, or `contains(` — the next literal is an
  // operand of a test, not something rendered.
  var comparing = false;
  var i = 0;

  /// Resets the per-token chain trackers every branch ends with.
  void endToken({bool identifier = false}) {
    lastWasIdent = identifier;
    if (!identifier) {
      chain = null;
      pendingDot = false;
    }
  }

  while (i < source.length) {
    final c = source[i];

    if (c == ' ' || c == '\n' || c == '\t' || c == '\r') {
      i++;
      continue;
    }

    // Comments. Block comments nest in Dart, so this counts depth.
    if (c == '/' && i + 1 < source.length) {
      final n = source[i + 1];
      if (n == '/') {
        final nl = source.indexOf('\n', i);
        i = nl == -1 ? source.length : nl + 1;
        continue;
      }
      if (n == '*') {
        i = endOfBlockComment(source, i);
        continue;
      }
    }

    // Strings, including raw (`r'…'`) and triple-quoted.
    final raw =
        c == 'r' &&
        i + 1 < source.length &&
        (source[i + 1] == "'" || source[i + 1] == '"');
    if (c == "'" || c == '"' || raw) {
      final quoteAt = raw ? i + 1 : i;
      final quote = source[quoteAt];
      final triple = source.startsWith(quote * 3, quoteAt);
      final open = triple ? quote * 3 : quote;
      final start = quoteAt + open.length;
      final end = endOfString(source, start, open, raw: raw);
      final body = source.substring(start, end);
      // Only single-line literals are candidate copy: a multi-line literal in a
      // display position does not occur (doc comments and prompts use them).
      // Both quotes count: the repo lints for single quotes, which leaves
      // double quotes for a string holding an apostrophe, the shape of much
      // English copy ("Don't ask again", XC-72 line 6).
      if (!triple && !body.contains('\n')) {
        final frame = st.argFrame;
        final held = st.activeBinder;
        // A parameter default is attributed to the parameter it initializes and
        // the class that declares it — the position the gate must judge is the
        // declaration, since every omitting caller renders this value.
        final isDefault = st.inParamDefault;
        out.add(
          ScannedLiteral(
            text: body,
            offset: quoteAt,
            callee: isDefault
                ? st.defaultOwner
                : (frame != null && frame.isCall ? frame.callee : null),
            argName: isDefault ? st.defaultParam : frame?.argName,
            positional: isDefault || frame?.argName != null
                ? -1
                : (frame?.positional ?? -1),
            matchedAgainst:
                comparing || comparedAfter(source, end + open.length),
            isParamDefault: isDefault,
            binder: isDefault ? null : held?.name,
            scope: held?.scope ?? st.scope,
          ),
        );
      }
      i = end + open.length;
      st.countToken();
      st.breakChain();
      comparing = false;
      endToken();
      continue;
    }

    if (_idStart(c)) {
      var j = i;
      while (j < source.length && _idPart(source[j])) {
        j++;
      }
      lastIdent = source.substring(i, j);
      chain = pendingDot && chain != null ? '$chain.$lastIdent' : lastIdent;
      // `case 'zh':` and `.contains('zh')` test a literal rather than show it.
      comparing = lastIdent == 'case' || lastIdent == 'contains';
      st.addIdentifier(lastIdent, afterDot: pendingDot);
      pendingDot = false;
      st.countToken();
      i = j;
      endToken(identifier: true);
      continue;
    }

    // A type-argument list keeps the chain intact, so `Picker<T>.field(` is
    // still read as a call on `Picker`.
    if (c == '<' && lastWasIdent) {
      final close = endOfTypeArgs(source, i);
      if (close != -1) {
        i = close;
        continue;
      }
    }

    if (c == '(' || c == '[' || c == '{') {
      st.open(
        c,
        isCall: c == '(' && lastWasIdent && !_controlKeywords.contains(chain),
        chain: chain,
        afterIdent: lastWasIdent,
      );
      i++;
      endToken();
      continue;
    }

    if (c == ')' || c == ']' || c == '}') {
      st.close(i);
      st.countToken();
      i++;
      endToken();
      continue;
    }

    if (c == ',') {
      st.nextArgument(i);
      i++;
      endToken();
      continue;
    }

    if (c == ';') {
      st.binder = null;
      st.breakChain();
      i++;
      endToken();
      continue;
    }

    if (c == '.') {
      pendingDot = true;
      lastWasIdent = false;
      i++;
      continue;
    }

    // `a == 'zh'` / `a != 'zh'`: the literal is an operand of a test.
    if ((c == '=' || c == '!') && source.startsWith('=', i + 1)) {
      comparing = true;
      st.breakChain();
      i += 2;
      endToken();
      continue;
    }

    // A single `=` after an identifier binds a value to that name: either a
    // parameter default inside a constructor's parameter list, or a local.
    if (c == '=' && !source.startsWith('>', i + 1) && lastWasIdent) {
      st.bind(lastIdent);
      i++;
      endToken();
      continue;
    }

    // `?` ends the condition of a ternary: what follows is the VALUE, so a
    // comparison in the condition must not carry over into the branches
    // (`Text(n == 0 ? 'None' : label)`).
    if (c == '?' || c == ':') {
      final isLabel =
          c == ':' &&
          st.frames.isNotEmpty &&
          lastWasIdent &&
          st.frames.last.argTokens == 1;
      if (isLabel) {
        st.nameArgument(lastIdent);
      } else {
        st.breakChain();
      }
      comparing = false;
      lastWasIdent = false;
      i++;
      continue;
    }

    st.countToken();
    st.breakChain();
    i++;
    endToken();
  }
  return ScanResult(
    source: source,
    literals: out,
    identifierArgs: st.identifierArgs,
  );
}
