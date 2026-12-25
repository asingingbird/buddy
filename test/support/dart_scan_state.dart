/// The mutable bookkeeping [scanLiterals] carries while walking a Dart file:
/// which brackets are open, which argument is being built inside each, which
/// block scope is current, and which name a `=` is currently binding.
///
/// Split out from the walker because the walker is then pure DISPATCH — one
/// branch per character class, each a call to a named operation here — while the
/// invariants that make attribution correct (a named label is only a label as an
/// argument's first token; a switch body is transparent; an initializer cannot
/// outlive its frame) live together in one place where they can be read as a
/// set. Getting any of them wrong silently mis-attributes every literal after
/// it, which is exactly how the previous scanner reported a false zero.
library;

import 'ui_copy_scanner.dart' show ScannedIdentifierArg;

/// One `(`, `[` or `{` currently open, with the argument being accumulated.
class ScanFrame {
  ScanFrame({
    required this.callee,
    required this.isCall,
    required this.bracket,
    this.isSwitchHead = false,
    this.transparent = false,
    this.paramListOwner,
  });

  /// Dotted identifier before the `(`, or null for a grouping paren/collection.
  final String? callee;
  final bool isCall;

  /// The character that opened this frame, so a closer can tell a block `}` from
  /// an argument-list `)`.
  final String bracket;

  /// The `(x)` of a `switch (x) {…}`: closing it means the next `{` opens the
  /// switch's arms.
  final bool isSwitchHead;

  /// A `switch (…) {…}` expression body, or a grouping paren `(…)`: neither is
  /// an argument list of its own, so a literal inside still belongs to the
  /// argument the enclosing call receives. Without this, a parenthesised ternary
  /// (`Text(a ? 'x' : (b ? 'y' : 'z'))`) and every switched-over label read as
  /// un-argumented, and the gate misses them.
  final bool transparent;

  /// The class whose constructor parameter list this `{…}`/`[…]` is, when it is
  /// one: a `= 'literal'` inside it is a PARAMETER DEFAULT belonging to that
  /// class, not a map entry. Set optimistically for any brace opened directly
  /// inside a call frame; only a `=` (which a map literal never has between key
  /// and value) actually consumes it.
  final String? paramListOwner;

  /// Positional arguments closed so far by a comma.
  int positional = 0;

  /// Tokens seen in the current argument. A named label is only a label when it
  /// is the argument's FIRST token — which is what keeps the `:` of a ternary
  /// (`cond ? a : b`) from being read as `a:`.
  int argTokens = 0;

  /// The named parameter this argument is passed as, once its `:` is seen.
  String? argName;

  /// The dotted identifier the current argument consists of so far (`tip`,
  /// `l10n.actionSave`), while it is still nothing BUT that identifier.
  ///
  /// A pure-identifier argument is the second half of following a literal
  /// through a local: `Tooltip(message: tip)` says the value of `tip` reaches a
  /// tooltip, wherever it came from.
  String? argChain;
  bool argPureChain = true;
}

/// A `name = …` initializer currently being read, so the literals inside it can
/// be attributed to the name they bind.
class ScanBinder {
  ScanBinder({
    required this.name,
    required this.scope,
    required this.frameDepth,
  });

  final String name;

  /// The block path the name is declared in.
  final List<int> scope;

  /// Frames open when the `=` was seen. A literal deeper than this is inside a
  /// CALL in the initializer (`final x = _mask('••••')`), so it is not the value
  /// of the name and must not be attributed to it.
  final int frameDepth;
}

/// The walker's whole mutable state, with one named operation per thing the
/// walker does to it.
class ScanState {
  final List<ScanFrame> frames = [];

  /// Block path: one id per `{` block currently open. A binding is visible to a
  /// use whose path starts with the binding's.
  final List<int> blocks = [];

  /// Pure-identifier arguments closed so far.
  final List<ScannedIdentifierArg> identifierArgs = [];

  var _nextBlockId = 0;

  /// The `= …` initializer being read, if any.
  ScanBinder? binder;

  /// The parameter a `= …` default inside a constructor parameter list belongs
  /// to, and the class declaring it.
  String? defaultParam;
  String? defaultOwner;

  /// Set when a `switch (…)` head closed: the next `{` opens its arms.
  var pendingSwitchBody = false;

  /// A parameter default is being read right now.
  bool get inParamDefault => defaultParam != null && defaultOwner != null;

  /// The frame whose argument a literal belongs to: the innermost one that is
  /// not transparent.
  ScanFrame? get argFrame {
    for (var k = frames.length - 1; k >= 0; k--) {
      if (!frames[k].transparent) return frames[k];
    }
    return null;
  }

  /// The name a literal here is the value of, or null when it sits inside a call
  /// in the initializer rather than being the initializer itself.
  ScanBinder? get activeBinder {
    final b = binder;
    if (b == null) return null;
    for (var k = b.frameDepth; k < frames.length; k++) {
      if (!frames[k].transparent) return null;
    }
    return b;
  }

  /// A snapshot of the current block path, for a literal or a use.
  List<int> get scope => List<int>.unmodifiable(blocks);

  void countToken() {
    if (frames.isNotEmpty) frames.last.argTokens++;
  }

  /// Marks the current argument as no longer a bare identifier.
  void breakChain() {
    if (frames.isNotEmpty) frames.last.argPureChain = false;
  }

  /// Extends (or breaks) the current argument's dotted identifier with the
  /// identifier just read.
  void addIdentifier(String ident, {required bool afterDot}) {
    if (frames.isEmpty) return;
    final f = frames.last;
    if (f.argTokens == 0) {
      f.argChain = ident;
    } else if (afterDot && f.argChain != null) {
      f.argChain = '${f.argChain}.$ident';
    } else {
      f.argPureChain = false;
    }
  }

  /// Records a pure-identifier argument as one is closed by `,` or a bracket.
  void _flushIdentifierArg(ScanFrame f, int at) {
    final name = f.argChain;
    if (!f.argPureChain || name == null || !f.isCall) return;
    identifierArgs.add(
      ScannedIdentifierArg(
        name: name,
        offset: at,
        scope: scope,
        callee: f.callee,
        argName: f.argName,
        positional: f.argName == null ? f.positional : -1,
      ),
    );
  }

  /// Opens a frame for `(`/`[`/`{` at [bracket].
  void open(
    String bracket, {
    required bool isCall,
    required String? chain,
    required bool afterIdent,
  }) {
    final enclosing = frames.isEmpty ? null : frames.last;
    breakChain();
    frames.add(
      ScanFrame(
        callee: isCall ? chain : null,
        isCall: isCall,
        bracket: bracket,
        isSwitchHead: bracket == '(' && chain == 'switch',
        // A grouping paren and a switch body both COMPUTE the argument they sit
        // in rather than opening a new argument list of their own.
        transparent:
            (bracket == '{' && pendingSwitchBody) ||
            (bracket == '(' && !afterIdent),
        // `Widget({this.x = 'y'})`: a brace or bracket opened as the argument of
        // a call MAY be a parameter list.
        paramListOwner:
            bracket != '(' && !pendingSwitchBody && (enclosing?.isCall ?? false)
            ? enclosing!.callee
            : null,
      ),
    );
    if (bracket == '{') blocks.add(_nextBlockId++);
    pendingSwitchBody = false;
  }

  /// Closes the innermost frame at offset [at].
  void close(int at) {
    if (frames.isNotEmpty) {
      final closed = frames.last;
      _flushIdentifierArg(closed, at);
      frames.removeLast();
      pendingSwitchBody = closed.isSwitchHead;
      if (closed.bracket == '{' && blocks.isNotEmpty) blocks.removeLast();
      if (closed.paramListOwner != null) clearDefault();
    }
    // An initializer cannot outlive the frame it started in.
    final b = binder;
    if (b != null && frames.length < b.frameDepth) binder = null;
    breakChain();
  }

  /// Ends the current argument at offset [at] and starts the next.
  void nextArgument(int at) {
    if (frames.isNotEmpty) {
      final f = frames.last;
      _flushIdentifierArg(f, at);
      if (f.argName == null) f.positional++;
      f.argName = null;
      f.argTokens = 0;
      f.argChain = null;
      f.argPureChain = true;
      // The next parameter starts with no default of its own.
      if (f.paramListOwner != null) clearDefault();
    }
    // A comma at the binder's own depth ends its initializer (`var a = x, b;`).
    final b = binder;
    if (b != null && frames.length <= b.frameDepth) binder = null;
  }

  /// Names the current argument, having just seen `label:`.
  void nameArgument(String label) {
    final f = frames.last;
    f.argName = label;
    // The label is not part of the argument's value.
    f.argTokens = 0;
    f.argChain = null;
    f.argPureChain = true;
  }

  /// Records what a single `=` after [ident] binds: a constructor parameter's
  /// default, or a local.
  void bind(String ident) {
    final owner = frames.isEmpty ? null : frames.last.paramListOwner;
    if (owner != null) {
      defaultParam = ident;
      defaultOwner = owner;
    } else {
      binder = ScanBinder(name: ident, scope: scope, frameDepth: frames.length);
    }
    breakChain();
  }

  void clearDefault() {
    defaultParam = null;
    defaultOwner = null;
  }
}
