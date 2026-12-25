import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/operation_owner.dart';
import '../../domain/speech/speech.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/speech/dictation_join.dart';
import '../../services/speech/speech_service.dart';
import '../../services/speech/speech_service_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/menu_picker_field.dart';
import '../../ui/widgets/reduced_motion.dart';
import '../../ui/widgets/screen_operation_scope.dart';
import '../../ui/widgets/stop_controls.dart';

/// Push-to-talk dictation button for the composer. Tap to start listening; tap
/// again (or on silence/timeout) to stop. Live partial transcripts stream into
/// [controller] as the user speaks, with the final transcript committed on end.
///
/// On the first tap it requests mic permission; if denied/unavailable it
/// shows a short explainer via the shared top toast. SpeechService owns capture.
class MicButton extends ConsumerStatefulWidget {
  const MicButton({
    super.key,
    required this.controller,
    required this.enabled,
    this.color,
    this.controlsNotifier,
    this.onRevealCaret,
  });

  /// The composer's text controller. Dictation replaces the text after the
  /// point where listening began (so it appends to whatever was already typed).
  final TextEditingController controller;

  /// Whether dictation is allowed right now (e.g. a model is configured).
  final bool enabled;

  final Color? color;

  /// When set, the mic publishes its Pause/Language/Stop control row here while
  /// recording (null when idle). The composer renders it in a panel ABOVE the
  /// input row (same expand animation as the attachment panel).
  final ValueNotifier<Widget?>? controlsNotifier;

  /// Called after dictation writes into the composer, so the owner can scroll the
  /// field to keep the CARET visible. The caret is not always at the end — after
  /// a manual edit, speech is inserted at the user's caret and their text is
  /// preserved after it — so the owner reveals the caret, not the end.
  final VoidCallback? onRevealCaret;

  @override
  ConsumerState<MicButton> createState() => _MicButtonState();
}

class _MicButtonState extends ConsumerState<MicButton> {
  StreamSubscription<SttEvent>? _sub;
  final _owner = OperationOwner<SpeechInputSession>(
    cancel: (session) => unawaited(session.cancel()),
  );
  OperationTicket? _ticket;
  bool _disposed = false;
  bool _pickingLanguage = false;
  SpeechInputSession? _languageSession;
  bool _languageWasPaused = false;
  List<SttLocale> _languageLocales = const [];
  String _language = '';
  bool _listening = false;
  bool _starting = false;

  /// Whether mic capture is currently paused (kept text, frozen equalizer).
  bool _paused = false;
  double _soundLevel = 0;

  /// True between stopping the mic and the final transcript arriving — the
  /// decode runs off-thread (esp. slow for Qwen3), so we show a spinner.
  bool _transcribing = false;

  /// True until the recognizer is ready. SpeechService captures and buffers PCM
  /// while the engine warms; the spinner distinguishes this from live decoding.
  bool _preparing = false;

  /// The composer text present when listening started; partials are appended
  /// to this base so we don't clobber what the user already typed.
  String _base = '';

  /// Typewriter reveal state: [_target] is the full recognized text so far;
  /// [_revealedWords] is how many words of it are currently shown. A timer
  /// advances the reveal so text appears word-by-word (more natural than the
  /// whole phrase popping in at once).
  String _target = '';
  int _revealedWords = 0;
  Timer? _revealTimer;

  /// The exact text WE last wrote into the composer, or the text the session
  /// started from before our first write. If the controller's text no longer
  /// matches this, the USER edited it — see [_adoptUserEdit].
  String _lastAutoWritten = '';

  /// Text that follows the insertion point. Dictation writes BETWEEN [_base] and
  /// this, so speech lands where the caret is rather than always at the end.
  ///
  /// Normally empty (caret at the end). It becomes non-empty when the user taps
  /// into the middle of the text to fix something and keeps talking — matching
  /// Apple Dictation, Google Docs voice typing and Dragon, which all keep the mic
  /// hot and insert at the caret. (Disabling the keyboard mid-dictation would
  /// also fail WCAG 2.5.6, Concurrent Input Mechanisms.)
  String _suffix = '';

  /// How much of the CUMULATIVE transcript is already committed into [_base].
  ///
  /// Partials re-send the whole utterance, so once the user edits mid-sentence
  /// the already-written words become part of THEIR text and must be stripped
  /// from later partials, or they'd appear twice.
  String _consumed = '';

  /// The punctuation that began the current [_target]'s transcript rest, as
  /// the recognizer wrote it, and how many of its characters [_target] still
  /// starts with (the rest were the user's already). A later edit records
  /// [_lead] rather than what was shown, so [_consumed] stays the transcript's.
  String _lead = '';
  int _keptLead = 0;

  /// [_target] continues the last written word with nothing between ("3" →
  /// "3.5", "don" → "don't", "(北京" → "(北京）。"), so no separator goes
  /// before it.
  bool _joinsRecord = false;

  /// Sets the reveal [target] (the recognized text). When [flush] is true
  /// (final result) all remaining words are shown immediately.
  void _setTarget(String target, {bool flush = false}) {
    // Adopt any manual edit BEFORE writing, so it survives and this transcript
    // continues from wherever the user left the caret.
    _adoptUserEdit();
    final shown = _firstWords(_target, _revealedWords);
    // Drop the part of the cumulative transcript already baked into _base.
    final consumed = _consumed;
    final rest = consumed.isEmpty ? null : _afterRecord(target, consumed);
    if (rest == null) {
      _target = target;
      _lead = '';
      _keptLead = 0;
      _joinsRecord = false;
    } else {
      final next = _continuation(rest, _base);
      _target = next.joined ? next.text : next.text.trimLeft();
      _lead = next.lead;
      _keptLead = next.kept;
      _joinsRecord = next.joined;
    }
    if (flush) {
      _revealTimer?.cancel();
      _revealTimer = null;
      _revealedWords = _wordCount(_target);
      _applyRevealed();
      return;
    }
    // A partial can revise the words already shown without adding any ("four
    // five" → "forty"): write them again now, as no tick will.
    final revealed = math.min(_revealedWords, _wordCount(_target));
    if (revealed != _revealedWords || _firstWords(_target, revealed) != shown) {
      _revealedWords = revealed;
      _applyRevealed();
    }
    _revealTimer ??= Timer.periodic(
      const Duration(milliseconds: 55),
      (_) => _tickReveal(),
    );
  }

  /// [transcript] after [record] (the words already written), or null when it
  /// doesn't start with them. Spaces don't count: a recognizer can space its
  /// phrases ("我想问一下 明天天气") or a word ("我用 iPhone 拍照") where the
  /// record, joined as dictation joins text, has none.
  static String? _afterRecord(String transcript, String record) {
    var at = 0;
    for (var i = 0; i < record.length; i++) {
      if (_space.hasMatch(record[i])) continue;
      while (at < transcript.length && _space.hasMatch(transcript[at])) {
        at++;
      }
      if (at == transcript.length ||
          transcript.codeUnitAt(at) != record.codeUnitAt(i)) {
        return null;
      }
      at++;
    }
    return transcript.substring(at);
  }

  /// [rest] (the transcript after the written words) as it goes after the
  /// user's text before the caret, [base]. A recognizer punctuates the written
  /// words once it hears more ("我想问一下" → "我想问一下。明天", "(北京" →
  /// "(北京）。"), and those words are the user's now (SPEECH-33 line 2):
  /// - a closing quote or bracket the user already typed there isn't written
  ///   again;
  /// - when the user's text already ends a sentence or clause (or is empty),
  ///   the recognizer's own full stop, comma and the like are dropped; when it
  ///   doesn't (a corrected last word, words added), they stay, as the
  ///   sentence break they are.
  ///
  /// [joined] is true when the rest continues the last word with nothing
  /// between: punctuation kept there, or the word itself going on ("3" →
  /// "3.5", "don" → "don't"). [lead] is the run of punctuation the rest began
  /// with and [kept] how many of its characters [text] still starts with.
  static ({String text, bool joined, String lead, int kept}) _continuation(
    String rest,
    String base,
  ) {
    final before = base.trimRight();
    var end = before.length;
    while (end > 0 && _isPunctuation(before[end - 1])) {
      end--;
    }
    final typed = before.substring(end).split('');
    final ended = before.isEmpty || typed.any(_breaks.contains);
    final kept = StringBuffer();
    var at = 0;
    while (at < rest.length && _isLeadingMark(rest, at)) {
      final c = rest[at++];
      if (_closers.contains(c) && typed.remove(c)) continue;
      if (ended && _breaks.contains(c)) continue;
      kept.write(c);
    }
    final lead = rest.substring(0, at);
    final text = '$kept${rest.substring(at)}';
    final dropped = kept.length < lead.length;
    final joined =
        text.isNotEmpty &&
        !_space.hasMatch(text[0]) &&
        (!dropped || !_wordChar.hasMatch(text[0]));
    return (text: text, joined: joined, lead: lead, kept: kept.length);
  }

  static final _space = RegExp(r'\s');
  static final _wordChar = RegExp(r'[\p{L}\p{N}]', unicode: true);

  /// Marks that end a sentence or clause, and closing quotes and brackets.
  static const _breaks = '，。、！？；：．….,!?;:';
  static const _closers = '”’）」』】］》〉｝"\')]}';

  static bool _isPunctuation(String c) =>
      _breaks.contains(c) || _closers.contains(c);

  /// Whether [s]'s character at [i] is punctuation attached to the word before
  /// it. An ASCII mark before a letter or digit, or a full-width point before
  /// a digit, belongs to the word after ("3.5", "3．5", "don't", ".NET").
  static bool _isLeadingMark(String s, int i) {
    final c = s[i];
    if (!_isPunctuation(c)) return false;
    if (i + 1 == s.length) return true;
    if (c == '．') return !_digit.hasMatch(s[i + 1]);
    if (c.codeUnitAt(0) >= 0x80) return true;
    return !_wordChar.hasMatch(s[i + 1]);
  }

  static final _digit = RegExp(r'\p{Nd}', unicode: true);

  /// Spaces and tabs after the user's last word, which a word picked from the
  /// keyboard's suggestions leaves.
  static final _trailingSpaces = RegExp(r'[^\S\r\n]+$');

  /// Detects a manual composer edit and re-anchors dictation around the user's
  /// caret instead of abandoning the session.
  ///
  /// Splits their text at the caret: everything before becomes [_base] (new
  /// speech appends to it) and everything after becomes [_suffix] (preserved and
  /// re-appended on every write). Words revealed so far are recorded in
  /// [_consumed] because they now belong to the user's text.
  void _adoptUserEdit() {
    final last = _lastAutoWritten;
    final current = widget.controller.text;
    if (current == last) return; // we wrote it — no user edit

    final sel = widget.controller.selection;
    // A collapsed, in-range caret marks the insertion point. Otherwise (no
    // selection, or a range selected) fall back to the end of their text.
    final at =
        sel.isValid && sel.isCollapsed && sel.baseOffset <= current.length
        ? sel.baseOffset
        : current.length;
    final before = current.substring(0, at);
    _suffix = current.substring(at);
    // The separator before new words is chosen when they are written.
    _base = before;
    // Everything shown so far is now the user's; later partials repeat it, and
    // [_afterRecord] strips it from them whatever their spacing. The rest's
    // leading punctuation is recorded as the recognizer wrote it, including
    // the marks [_continuation] left out as the user's.
    final revealed = _firstWords(_target, _revealedWords);
    final written = revealed.length < _keptLead || revealed.isEmpty
        ? revealed
        : _lead + revealed.substring(_keptLead);
    _consumed = joinDictation([_consumed, written]).trim();
    _target = '';
    _lead = '';
    _keptLead = 0;
    _joinsRecord = false;
    _revealedWords = 0;
    _lastAutoWritten = current;
  }

  void _tickReveal() {
    _adoptUserEdit();
    final total = _wordCount(_target);
    if (_revealedWords >= total) {
      _revealTimer?.cancel();
      _revealTimer = null;
      return;
    }
    // Reveal one word per tick, but catch up faster when far behind (so a big
    // backlog from a long phrase doesn't feel stuck) — cap the jump.
    final backlog = total - _revealedWords;
    final step = backlog > 12 ? 3 : (backlog > 6 ? 2 : 1);
    _revealedWords = (_revealedWords + step).clamp(0, total);
    _applyRevealed();
  }

  /// Writes the first [_revealedWords] words of [_target] into the composer.
  void _applyRevealed() {
    _adoptUserEdit();
    final shown = _firstWords(_target, _revealedWords);
    // Speech goes BETWEEN base and suffix, so it lands at the caret; the caret
    // is left just after the new words so the user can keep typing there. A
    // space keeps them off the last word, except next to Chinese or Japanese
    // or where they continue it: then they go on the word, before any space a
    // picked suggestion left ("world" + ". How", "3" + ".5").
    final joins = _joinsRecord && shown.isNotEmpty;
    final base = joins ? _base.replaceFirst(_trailingSpaces, '') : _base;
    final separator = joins ? '' : dictationSeparator(base, shown);
    final head = base + separator + shown;
    final text = head + _suffix;
    widget.controller.text = text;
    widget.controller.selection = TextSelection.collapsed(offset: head.length);
    _lastAutoWritten = text; // remember what we wrote to detect later edits
    // Keep the caret in view: a programmatic controller write does not reveal it
    // the way typing does, so long dictation would scroll out of sight.
    widget.onRevealCaret?.call();
  }

  /// Word count that also treats CJK characters as individual "words" so the
  /// reveal animates for languages without spaces (Chinese/Japanese).
  static int _wordCount(String s) => _tokens(s).length;

  static String _firstWords(String s, int n) {
    if (n <= 0) return '';
    final toks = _tokens(s);
    if (n >= toks.length) return s;
    // Slice at the end offset of the nth token (trim any trailing space).
    return s.substring(0, toks[n - 1].end).trimRight();
  }

  /// Tokenizes into words (whitespace-separated) plus individual CJK glyphs,
  /// each with its end offset in [s].
  static List<({int end})> _tokens(String s) {
    final out = <({int end})>[];
    final re = RegExp(
      r'[\u4E00-\u9FFF\u3040-\u30FF\uAC00-\uD7A3]|[^\s\u4E00-\u9FFF\u3040-\u30FF\uAC00-\uD7A3]+',
    );
    for (final m in re.allMatches(s)) {
      out.add((end: m.end));
    }
    return out;
  }

  @override
  void dispose() {
    _disposed = true;
    _owner.supersede();
    unawaited(_sub?.cancel());
    _revealTimer?.cancel();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_starting) return;
    if (_listening) {
      await _stop();
      return;
    }
    final ticket = _ticket = _owner.supersede();
    setState(() => _starting = true);
    try {
      await _start(ticket);
    } catch (error) {
      if (_disposed || ticket.isStale) return;
      _reportError(error);
      _reset(ticket);
    } finally {
      if (!_disposed && mounted && ticket.isCurrent) {
        setState(() => _starting = false);
        if (!_listening) _reset(ticket);
      }
    }
  }

  Future<void> _start(OperationTicket ticket) async {
    final svc = ref.read(speechServiceProvider);
    final l10n = AppLocalizations.of(context);
    var avail = await svc.sttAvailability();
    if (_disposed || ticket.isStale) return;
    if (avail.remedy == SpeechRemedy.grantPermission) {
      final granted = await svc.requestMicPermission();
      if (_disposed || ticket.isStale) return;
      if (!granted) {
        _explain(l10n.voiceMicPermissionDenied);
        return;
      }
      avail = await svc.sttAvailability();
      if (_disposed || ticket.isStale) return;
    }
    if (!avail.isAvailable) {
      if (avail.remedy == SpeechRemedy.downloadModel) {
        _notifyDownloadNeeded();
      } else {
        _explain(_remedyMessage(l10n, avail.remedy));
      }
      return;
    }
    _base = widget.controller.text;
    _target = '';
    _revealedWords = 0;
    // Typing before the first recognized word is an edit too, so compare against
    // the text as it stands now rather than skipping until we first write.
    _lastAutoWritten = widget.controller.text;
    _suffix = '';
    _consumed = '';
    _lead = '';
    _keptLead = 0;
    _joinsRecord = false;
    _paused = false;
    setState(() {
      _listening = true;
      _preparing = true;
    });
    _soundLevel = 0;
    final session = svc.listenSession();
    _owner.attach(ticket, session);
    _publishControls();
    _sub = session.listen(
      (event) {
        if (!_disposed && ticket.isCurrent) _onEvent(event);
      },
      onError: (Object error) {
        if (_disposed || ticket.isStale) return;
        _reportError(error);
        _reset(ticket);
      },
      onDone: () => _reset(ticket),
    );
  }

  void _onEvent(SttEvent event) {
    switch (event) {
      case SttPartial(:final text):
        // Reveal gradually (typewriter) for a natural live feel instead of the
        // whole phrase popping in at once.
        _setTarget(text);
      case SttFinal(:final text):
        // Final result: reveal any remaining words immediately so the committed
        // text is always complete (no half-revealed transcript left behind).
        _setTarget(text, flush: true);
      case SttStateChanged(state: SttListenState.preparing):
        // Capture is buffered while the recognizer warms.
        if (mounted) setState(() => _preparing = true);
      case SttStateChanged(state: SttListenState.listening):
        if (mounted && _preparing) setState(() => _preparing = false);
      case SttStateChanged(state: SttListenState.done):
        _reset();
      case SttError(:final message, :final permanent, :final cause):
        if (permanent || cause != null) {
          _reportError(cause ?? StateError(message));
        }
        if (permanent) _reset();
      case SttStateChanged():
        break;
      case SttRescored():
      case SttVoiceActivity():
        break;
      case SttSoundLevel(:final level):
        if (mounted) setState(() => _soundLevel = level);
    }
  }

  Future<void> _stop() async {
    final session = _owner.handle;
    if (session == null) {
      _abort();
      return;
    }
    _clearControls();
    if (mounted) setState(() => _transcribing = true);
    try {
      await session.stop();
    } catch (error) {
      if (_disposed || !identical(_owner.handle, session)) return;
      _reportError(error);
      _reset();
    }
  }

  /// Toggles pause/resume of mic capture. Paused = no audio reaches the
  /// recognizer (transcribed text is kept); the equalizer freezes.
  Future<void> _togglePause() async {
    final session = _owner.handle;
    if (session == null) return;
    try {
      if (_paused) {
        await session.resume();
      } else {
        await session.pause();
      }
      if (_disposed || !identical(_owner.handle, session)) return;
      setState(() => _paused = !_paused);
      _publishControls();
    } catch (error) {
      if (_disposed || !identical(_owner.handle, session)) return;
      _reportError(error);
      _reset();
    }
  }

  /// Prepare the anchored menu without a covering route. The session captured
  /// here owns pause, selection and resume; a later session is never touched.
  Future<bool> _openLanguage(SpeechInputSession? session) async {
    if (session == null ||
        _disposed ||
        _pickingLanguage ||
        !identical(_owner.handle, session)) {
      return false;
    }
    _languageSession = session;
    _languageWasPaused = _paused;
    _pickingLanguage = true;
    try {
      if (!_languageWasPaused) {
        await session.pause();
        if (_disposed || !identical(_owner.handle, session)) return false;
        setState(() => _paused = true);
      }
      final svc = ref.read(speechServiceProvider);
      final locales = await svc.sttLocales();
      final current = await svc.sttLocalePref() ?? '';
      if (_disposed || !mounted || !identical(_owner.handle, session)) {
        return false;
      }
      _languageLocales = locales;
      _language = current;
      _publishControls();
      return true;
    } catch (error) {
      if (!_disposed && identical(_owner.handle, session)) {
        _reportError(error);
        _reset();
      }
      return false;
    }
  }

  Future<void> _setLanguage(SpeechInputSession? session, String chosen) async {
    if (session == null || _disposed || !identical(_owner.handle, session)) {
      return;
    }
    try {
      await session.setLanguage(chosen.isEmpty ? null : chosen);
      if (_disposed || !identical(_owner.handle, session)) return;
      _language = chosen;
    } catch (error) {
      if (_disposed || !identical(_owner.handle, session)) return;
      _reportError(error);
      _reset();
    }
  }

  Future<void> _closeLanguage(SpeechInputSession? session) async {
    if (session == null || !identical(_languageSession, session)) return;
    _languageSession = null;
    _pickingLanguage = false;
    if (_disposed || !identical(_owner.handle, session)) return;
    try {
      if (!_languageWasPaused) {
        await session.resume();
        if (_disposed || !identical(_owner.handle, session)) return;
        setState(() => _paused = false);
      }
      _publishControls();
    } catch (error) {
      if (_disposed || !identical(_owner.handle, session)) return;
      _reportError(error);
      _reset();
    }
  }

  void _reset([OperationTicket? ticket]) {
    final current = ticket ?? _ticket;
    if (_disposed || current == null || current.isStale) return;
    _abort(flush: true);
  }

  void _abort({bool flush = false}) {
    _owner.supersede();
    _ticket = null;
    _pickingLanguage = false;
    _languageSession = null;
    unawaited(_sub?.cancel());
    _sub = null;
    _revealTimer?.cancel();
    _revealTimer = null;
    if (flush &&
        !_disposed &&
        mounted &&
        _target.isNotEmpty &&
        _revealedWords < _wordCount(_target)) {
      _revealedWords = _wordCount(_target);
      _applyRevealed();
    }
    _target = '';
    if (!_disposed && mounted) {
      setState(() {
        _starting = false;
        _listening = false;
        _transcribing = false;
        _preparing = false;
        _paused = false;
      });
      _clearControls();
    }
  }

  void _reportError(Object error) {
    final l10n = ref.read(appLocalizationsProvider);
    // Speech reads one turn, on every screen that has the mic: the tools'
    // advice (owner, 2026-11-19, FAMILY-ADVICE A).
    final message = describeError(l10n, error, context: ErrorContext.tool);
    if (message.isEmpty) return;
    Report.errorFrom(
      ref,
      'stt',
      l10n.voiceInputError(message),
      error: error,
      dedupeKey: 'voice.stt.error',
    );
  }

  void _explain(String message) {
    Report.info('voice', message, widgetRef: ref, warning: true);
  }

  /// Missing configuration stays reviewable: the notification centre's copy
  /// links to the download.
  void _notifyDownloadNeeded() {
    final l10n = AppLocalizations.of(context);
    ref
        .read(notificationServiceProvider.notifier)
        .missingSpeechInput(l10n.voiceNoInputModelRemedy);
  }

  String _remedyMessage(AppLocalizations l10n, SpeechRemedy? remedy) =>
      speechRemedyMessage(
        l10n,
        capability: SpeechCapability.voiceInput,
        remedy: remedy,
      );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final ink = widget.color ?? context.appSecondaryText;
    // Disabled, the mic dims as the composer's + beside it does
    // (chat_composer.dart): an explicit icon colour overrides IconButton's own
    // disabled colour, so the dimming has to be applied here.
    final color = widget.enabled ? ink : ink.withValues(alpha: 0.4);

    final Widget button;
    if (_transcribing || (_starting && !_listening)) {
      // Pending preparation and final decode both remain explicitly stoppable.
      // The microphone's own 24 px icon size, with its 32 px highlight.
      button = CircleStopButton.forIcon(iconSize: 24, onStop: _abort);
    } else if (_preparing) {
      // The label already says the status; the tooltip stays for hover and
      // long-press only, or screen readers would say it twice. Read when
      // focused, never announced by itself: capture already runs while it
      // shows, so a screen reader speaking it would be dictated into the
      // text (owner, 2026-11-30, CALL-59.2 A).
      button = Tooltip(
        message: l10n.voiceWarmingUp,
        excludeFromSemantics: true,
        child: Semantics(
          label: l10n.voiceWarmingUp,
          child: SizedBox.square(
            dimension: 48,
            child: Center(
              child: SizedBox.square(
                dimension: kGlyphStopDiameter,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: context.appAccent,
                ),
              ),
            ),
          ),
        ),
      );
    } else if (_listening) {
      button = SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: EqualizerIcon(
            level: _soundLevel,
            color: context.appAccent,
            paused: _paused,
          ),
        ),
      );
    } else {
      button = IconButton(
        tooltip: l10n.settingsVoiceVoiceInput,
        onPressed: widget.enabled ? _toggle : null,
        icon: Icon(AppIcons.mic, color: color),
      );
    }

    // The wave is status only; Stop lives with Pause and Language in the panel.
    // Standalone consumers without a composer panel keep the controls inline.
    return ScreenOperationScope(
      onLeave: _abort,
      cancelOnCover: true,
      child: StopFocusHandoff(
        child: widget.controlsNotifier == null && _listening && !_transcribing
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [button, _buildControls()],
              )
            : button,
      ),
    );
  }

  /// Publishes the current control row to the composer (shown in a panel above
  /// the input). Re-publish after state changes (e.g. pause toggle) to refresh.
  void _publishControls() => widget.controlsNotifier?.value = _buildControls();

  /// Clears the published controls (collapses the composer panel).
  void _clearControls() => widget.controlsNotifier?.value = null;

  /// Builds the Pause / Language / Stop panel controls: plain icon buttons in
  /// the same 48 px slots as the attachment and mic buttons below them, so
  /// each control sits over one of theirs.
  Widget _buildControls() {
    return Builder(
      builder: (context) {
        final l10n = AppLocalizations.of(context);
        final session = _owner.handle;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ControlButton(
              icon: _paused ? Icons.play_arrow : Icons.pause,
              tooltip: _paused ? l10n.voiceResume : l10n.voicePause,
              onTap: _togglePause,
            ),
            MenuPickerField<String>.custom(
              key: const ValueKey('dictation-language'),
              semanticLabel: l10n.voiceRecognitionLanguage,
              value: _language,
              items: [for (final locale in _languageLocales) locale.id],
              itemLabel: (id) => sttLocaleLabel(l10n, id),
              width: 220,
              openAbove: true,
              onOpen: () => _openLanguage(session),
              onClose: () => _closeLanguage(session),
              onSelected: (chosen) => _setLanguage(session, chosen),
              triggerBuilder: (context, open) => _ControlButton(
                icon: Icons.language,
                tooltip: l10n.voiceRecognitionLanguage,
                onTap: open,
              ),
            ),
            // As Translate's dictation Stop: a ring the size of the mic's
            // icon in the row's highlight, spinning while it records (owner,
            // 2026-11-22), on the grey disc Pause and Language have (owner,
            // 2026-11-23).
            CircleStopButton.forIcon(
              iconSize: kMicStopIconSize,
              onStop: _stop,
              disc: _ControlButton.disc(context),
              discSide: _ControlButton.discSide(context),
            ),
          ],
        );
      },
    );
  }
}

/// The ring of the recording row's Stop: the size of Translate's dictation
/// icon, whose Stop it matches (owner, 2026-11-22).
const double kMicStopIconSize = 20;

/// A recording control in the composer button's 48 px slot, with its hover
/// highlight circle always shown: a hairline-ringed surface disc behind the
/// accent glyph, the size of the attachment and microphone highlights below.
class _ControlButton extends StatelessWidget {
  const _ControlButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  /// The row's disc and its hairline: the recording Stop sits on them too.
  static Color disc(BuildContext context) => context.appSurface;
  static BorderSide discSide(BuildContext context) =>
      BorderSide(color: context.appHairline);

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onTap,
    style: IconButton.styleFrom(
      backgroundColor: disc(context),
      side: discSide(context),
    ),
    icon: Icon(icon, color: context.appAccent),
  );
}

/// An animated audio-bars ("dance rhythm") indicator shown while dictation is
/// active, so the recording state is unmistakable. Bars bounce continuously and
/// react to the live mic [level] (0..1).
class EqualizerIcon extends StatefulWidget {
  const EqualizerIcon({
    super.key,
    required this.level,
    required this.color,
    this.paused = false,
  });

  final double level;
  final Color color;

  /// When true, the bars freeze (stop dancing) — used while capture is paused.
  final bool paused;

  @override
  State<EqualizerIcon> createState() => _EqualizerIconState();
}

class _EqualizerIconState extends State<EqualizerIcon>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        ReducedMotionLoop {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  AnimationController get loop => _controller;

  // Freeze the dance when paused; resume repeating when unpaused.
  @override
  bool get loopWanted => !widget.paused;

  @override
  void didUpdateWidget(EqualizerIcon old) {
    super.didUpdateWidget(old);
    if (widget.paused != old.paused) syncLoop();
  }

  // Phase offset per bar so they bounce out of sync (the "dance").
  static const _phases = [0.0, 0.35, 0.7, 0.15];

  /// Each bar's share of its height while the system asks for less motion:
  /// the bounce stops, and the bars still rise and fall with the mic's
  /// level (XC-70.16 A).
  static const _rest = [0.55, 1.0, 0.8, 0.4];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 22,
      height: 22,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          // Base amplitude from the animation, boosted by the live mic level.
          final amp = 0.35 + widget.level * 0.65;
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              for (var i = 0; i < _phases.length; i++) ...[
                if (i > 0) const SizedBox(width: 2),
                _bar(t, _phases[i], amp, rest: loopStill ? _rest[i] : null),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _bar(double t, double phase, double amp, {double? rest}) {
    // Sine bounce in [0,1], scaled by amplitude; min height keeps bars visible.
    final phased = (t + phase) % 1.0;
    final wave = rest ?? (0.5 - (phased - 0.5).abs()) * 2; // triangle 0..1..0
    final h = (4 + wave * amp * 14).clamp(3.0, 18.0);
    return Container(
      width: 3,
      height: h,
      decoration: BoxDecoration(
        color: widget.color,
        borderRadius: BorderRadius.circular(1.5),
      ),
    );
  }
}
