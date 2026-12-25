import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' show XTypeGroup;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:scroll_to_index/scroll_to_index.dart';

import '../../core/byte_size.dart';
import '../../core/log.dart';
import '../../core/text_cut.dart';
import '../../data/attachments/attachment_image.dart';
import '../../data/attachments/attachment_store_provider.dart';
import '../../data/repos/settings_repo.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_markdown.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/file_chip.dart';
import '../../ui/widgets/first_line_icon.dart';
import '../../ui/widgets/message_bubble.dart';
import '../../ui/widgets/round_check.dart';
import '../../ui/widgets/save_document_action.dart';
import '../../ui/widgets/save_location.dart';
import '../../ui/widgets/top_bar.dart';
import '../draw/draw_missing_picture.dart';
import 'html_pdf.dart';
import 'share_conversation.dart';
import 'share_html.dart';

/// Opens the share screen over the whole app with the turn that holds
/// [messageId] checked. The user checks the turns to share, then picks the
/// format: a web page, or a PDF where the platform can print one.
Future<void> showSharePage(
  BuildContext context, {
  required List<ShareTurn> turns,
  required String messageId,
  String? title,
}) {
  final initial = turns.indexWhere((t) => t.messageIds.contains(messageId));
  return Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      builder: (_) => SharePage(
        turns: turns,
        initial: initial < 0 ? turns.length - 1 : initial,
        title: title,
      ),
    ),
  );
}

/// What the turn list's foot button does instead of Share when another
/// screen borrows the list to choose turns: its label and icon. The list then
/// opens with every turn checked and closes with the checked ones.
typedef TurnPick = ({String label, IconData icon});

/// Opens the share screen's turn list over the whole app with every turn
/// checked, for the user to keep all of them or some; returns the checked
/// turns when [pick]'s button is pressed, or null when the user goes back.
/// The Workshop attaches part or all of a chat or Draw session this way.
Future<List<ShareTurn>?> pickTurns(
  BuildContext context, {
  required List<ShareTurn> turns,
  required TurnPick pick,
}) => Navigator.of(context, rootNavigator: true).push(
  MaterialPageRoute<List<ShareTurn>>(
    builder: (_) => SharePage(turns: turns, initial: 0, pick: pick),
  ),
);

/// A made share: the file, its type, and the subject a share sheet gives it.
class ShareFile {
  const ShareFile({
    required this.name,
    required this.bytes,
    required this.mimeType,
    required this.subject,
  });
  final String name;
  final Uint8List bytes;
  final String mimeType;
  final String subject;
}

/// Hands [share] to the user: a save dialog on desktop, the share sheet on
/// mobile.
typedef ShareDelivery = Future<SaveDocumentOutcome> Function(ShareFile share);

Future<SaveDocumentOutcome> deliverShare(
  ShareFile share,
  AppLocalizations l10n, {
  SettingsRepo? settings,
}) async {
  final ext = p.extension(share.name).replaceFirst('.', '');
  return (await saveDocument(
    bytes: share.bytes,
    suggestedName: share.name,
    mimeType: share.mimeType,
    acceptedTypeGroups: [
      XTypeGroup(label: l10n.fileFilterDocuments, extensions: [ext]),
    ],
    shareSubject: share.subject,
    settings: settings,
  )).outcome;
}

/// The share screen: every turn of the conversation with a check beside it,
/// long replies cut to a few lines so more turns fit while choosing, and
/// what is checked counted at the foot beside Share.
class SharePage extends ConsumerStatefulWidget {
  const SharePage({
    super.key,
    required this.turns,
    required this.initial,
    this.title,
    this.deliver,
    this.pick,
  });

  final List<ShareTurn> turns;

  /// The turn checked to begin with: the one Share was pressed under.
  final int initial;

  /// The conversation's title; null titles the share by its first prompt.
  final String? title;

  final ShareDelivery? deliver;

  /// Set when another screen borrows the list to choose turns ([pickTurns]):
  /// every turn starts checked and the foot button closes the list with the
  /// checked ones, in place of Share.
  final TurnPick? pick;

  @override
  ConsumerState<SharePage> createState() => _SharePageState();
}

class _SharePageState extends ConsumerState<SharePage>
    with MeasuredTopBarTitle<SharePage> {
  late final Set<int> _selected = widget.pick == null
      ? {widget.initial}
      : {for (var i = 0; i < widget.turns.length; i++) i};
  final _scroll = AutoScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _scroll.scrollToIndex(
          widget.initial,
          duration: const Duration(milliseconds: 1),
          preferPosition: AutoScrollPosition.middle,
        );
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  List<ShareTurn> get _chosen => [
    for (var i = 0; i < widget.turns.length; i++)
      if (_selected.contains(i)) widget.turns[i],
  ];

  void _toggle(int i) => setState(() {
    if (!_selected.remove(i)) _selected.add(i);
  });

  ShareConversation _conversation() {
    final turns = _chosen;
    final title = widget.title?.trim();
    return ShareConversation(
      title: title != null && title.isNotEmpty
          ? title
          : _titleFromPrompt(turns),
      date: DateTime.now(),
      turns: turns,
    );
  }

  void _openSheet() => showAppPickerSheet<void>(
    context: context,
    fitContent: true,
    builder: (_) => _ShareSheet(
      conversation: _conversation(),
      deliver:
          widget.deliver ??
          (file) => deliverShare(
            file,
            AppLocalizations.of(context),
            settings: settingsIn(context),
          ),
      onShared: () {
        if (mounted) Navigator.of(context).pop();
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final everything = _selected.length == widget.turns.length;
    final pictures = _chosen.fold(0, (n, t) => n + t.pictureCount);
    final title = l10n.shareSelectedCount(_selected.length);
    final pick = widget.pick;
    return Scaffold(
      appBar: AppBar(
        // A back arrow, as a tool opened from Tools has in the same place.
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        // Drawn smaller where the bar leaves it too little room, on a row
        // of its own where it leaves less than a button's width, never cut
        // (CHAT-33.5, DESIGN.md §7).
        title: measuredTopBarTitle(title),
        bottom: measuredTopBarTitleRow(title),
        centerTitle: true,
        actions: [
          // Checks every turn, or once they all are, unchecks them. Labelled,
          // not icon-only: a bare circle in the bar didn't say what it does.
          TopBarCluster.actions(
            children: [
              SelectAllButton(
                checked: everything,
                label: l10n.shareSelectAll,
                onPressed: () => setState(() {
                  if (everything) {
                    _selected.clear();
                  } else {
                    _selected.addAll([
                      for (var i = 0; i < widget.turns.length; i++) i,
                    ]);
                  }
                }),
              ),
            ],
          ),
        ],
      ),
      // Clear of a side system bar or cutout, as the top bar and the bottom
      // bar (XC-46).
      body: SafeArea(
        top: false,
        bottom: false,
        child: ListView.builder(
          controller: _scroll,
          // One gap on both sides, as inside each card and in the bar below,
          // so the edges line up from the cards to the bar (CHAT-33.4).
          padding: const EdgeInsets.all(AppSpacing.sm),
          itemCount: widget.turns.length,
          itemBuilder: (context, i) => AutoScrollTag(
            key: ValueKey(i),
            controller: _scroll,
            index: i,
            child: _SelectableTurn(
              turn: widget.turns[i],
              selected: _selected.contains(i),
              onTap: () => _toggle(i),
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: 10,
          ),
          decoration: BoxDecoration(
            color: context.appCanvas,
            border: Border(top: BorderSide(color: context.appHairline)),
          ),
          child: Row(
            children: [
              Expanded(
                // A pick takes the turns' words, not their pictures, so it
                // counts the turns alone.
                child: Text(
                  pick == null
                      ? '${l10n.shareTurnCount(_selected.length)} · '
                            '${l10n.sharePictureCount(pictures)}'
                      : l10n.shareTurnCount(_selected.length),
                  style: TextStyle(
                    fontSize: AppTypography.scaled(context, 0.9),
                    color: context.appSecondaryText,
                  ),
                ),
              ),
              FilledButton.icon(
                onPressed: _selected.isEmpty
                    ? null
                    : pick == null
                    ? _openSheet
                    : () => Navigator.of(context).pop(_chosen),
                icon: Icon(pick?.icon ?? AppIcons.share, size: 18),
                label: Text(pick?.label ?? l10n.actionShare),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A share titled by its first prompt's first line, when the conversation
/// has no title of its own.
String _titleFromPrompt(List<ShareTurn> turns) {
  final prompt = turns
      .map((t) => t.prompt.trim())
      .firstWhere((p) => p.isNotEmpty, orElse: () => '');
  final line = prompt.split('\n').first.trim();
  if (line.isEmpty) return 'Buddy';
  return line.length > 60 ? '${prefixKeepingPairs(line, 59).trim()}…' : line;
}

/// The failed turn's error icon. A message line shorter than it starts lower,
/// so its middle is the icon's, as the missing-key banner's (REG-249.11).
const _failureIconSize = 24.0;

/// A prompt's pictures and files the list shows; files past it end in a
/// "+N more" chip (owner, 2026-11-15, CHAT-37.2 follow-up).
const _shownPerPrompt = 8;

/// A turn on the share screen: a check at the left, the prompt and the start
/// of the reply (or its pictures), and the whole row toggling the check.
class _SelectableTurn extends ConsumerWidget {
  const _SelectableTurn({
    required this.turn,
    required this.selected,
    required this.onTap,
  });

  final ShareTurn turn;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = context.appAccent;
    final fontSize = ref.watch(uiTextSizeProvider);
    final tint = selected ? accent.withValues(alpha: 0.06) : null;
    // Draw's results only: the prompt's pictures are in its bubble.
    final thumbs = turn.pictures;
    final l10n = AppLocalizations.of(context);
    final failureStyle = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: context.appInk);
    // The model's name, and Stopped in the same grey, as Chat's card draws
    // them alike (owner, 2026-11-18, CHAT-48.4 A).
    final noteStyle = TextStyle(
      fontSize: AppTypography.scaled(context, 0.8),
      color: context.appSecondaryText,
    );
    final replied = turn.reply.trim().isNotEmpty;
    // What is drawn under a reply is said after it, each line a node of its
    // own: the reply is read in its own viewport ([_Clamped]), so a line left
    // in the turn's label would be said before it (owner, 2026-11-18,
    // CHAT-41.1 A). With no reply, it stays in the label, after the prompt.
    Widget underReply(Widget line) =>
        replied ? Semantics(container: true, child: line) : line;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Semantics(
        checked: selected,
        child: Material(
          color: tint ?? Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.md),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 8, right: 8),
                    child: RoundCheck(checked: selected),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // The prompt's pictures, then its files as Chat's
                        // chips, then its text, as Chat's bubble orders them
                        // (MessageAttachments); a prompt of pictures or
                        // files only gets a bubble of just those (owner,
                        // 2026-11-15, CHAT-37.2 A; 2026-11-16, UNC-346 A).
                        if (turn.prompt.isNotEmpty ||
                            turn.promptImages.isNotEmpty ||
                            turn.promptFiles.isNotEmpty)
                          Align(
                            alignment: Alignment.centerRight,
                            child: MessageBubble(
                              color: accent.withValues(alpha: 0.12),
                              maxWidth: 280,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Said as their count ("2 pictures") in
                                  // the turn's label, first, as drawn: each
                                  // part of the turn counted where it is.
                                  if (turn.promptImages.isNotEmpty)
                                    Semantics(
                                      label: l10n.sharePictureCount(
                                        turn.promptImages.length,
                                      ),
                                      child: Wrap(
                                        spacing: AppSpacing.xs,
                                        runSpacing: AppSpacing.xs,
                                        children: [
                                          for (final image
                                              in turn.promptImages.take(
                                                _shownPerPrompt,
                                              ))
                                            _Thumb(image),
                                        ],
                                      ),
                                    ),
                                  if (turn.promptImages.isNotEmpty &&
                                      turn.promptFiles.isNotEmpty)
                                    const SizedBox(height: AppSpacing.xs),
                                  // Said in the turn's label before its
                                  // prompt, as drawn, so a prompt of files
                                  // only has a label too (UNC-337).
                                  if (turn.promptFiles.isNotEmpty)
                                    FileChips(
                                      turn.promptFiles,
                                      max: _shownPerPrompt,
                                      inParentLabel: true,
                                    ),
                                  if (turn.prompt.isNotEmpty &&
                                      (turn.promptImages.isNotEmpty ||
                                          turn.promptFiles.isNotEmpty))
                                    const SizedBox(height: AppSpacing.xs),
                                  if (turn.prompt.isNotEmpty)
                                    Text(
                                      turn.prompt,
                                      maxLines: 4,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: fontSize),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        // Draw's results, below the bubble: said as their
                        // count in the turn's label ("2 pictures", as the
                        // footer counts them), not as an unlabelled image
                        // flag on the whole turn.
                        if (thumbs.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.sm),
                            child: Semantics(
                              label: l10n.sharePictureCount(thumbs.length),
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final image in thumbs.take(
                                    _shownPerPrompt,
                                  ))
                                    _Thumb(image),
                                ],
                              ),
                            ),
                          ),
                        if (replied)
                          Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.sm),
                            child: _Clamped(
                              // A preview is a thing to pick, and the row's
                              // own stop picks it: its links and badges take
                              // no keyboard focus, a hidden one under the cut
                              // included, which scrolled the preview to it
                              // for good; a click or tap still opens one
                              // (owner, 2026-11-27, CHAT-56.6 A).
                              child: ExcludeFocus(
                                child: AppMarkdown(
                                  data: turn.reply,
                                  fontSize: fontSize,
                                  citations: turn.citations,
                                  selectable: false,
                                ),
                              ),
                            ),
                          ),
                        if (turn.failure case final failure?)
                          underReply(
                            Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.xs,
                              ),
                              // The icon on the message's first line, as a
                              // failed search's in Chat's web-search list
                              // (SearchesBlock; CHAT-33.3, DESIGN.md §4).
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  FirstLineIcon(
                                    AppIcons.statusError,
                                    style: failureStyle,
                                    size: _failureIconSize,
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                  const SizedBox(width: AppSpacing.xs),
                                  Expanded(
                                    child: Padding(
                                      padding: EdgeInsets.only(
                                        top: math.max(
                                          0.0,
                                          (_failureIconSize -
                                                  textLineHeight(
                                                    context,
                                                    failureStyle,
                                                  )) /
                                              2,
                                        ),
                                      ),
                                      child: Text(failure, style: failureStyle),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        // A reply cut off without an error: grey text, no
                        // icon, as Chat's card marks it (owner's note on
                        // CHAT-48.4 A).
                        else if (turn.stopped)
                          underReply(
                            Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.xs,
                              ),
                              child: Text(l10n.chatStopped, style: noteStyle),
                            ),
                          ),
                        if (turn.model case final model?)
                          underReply(Text(model, style: noteStyle)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [child], an [AppMarkdown], cut to 150 points, its own last 40 points
/// fading out to nothing when something it paints ends below the cut: a
/// line's glyphs, a picture, or a drawn box (a code block's panel, a table's
/// borders, a quote's bar, a chip's outline, a heading's rule). One whose
/// drawn content all shows is drawn in full colour, with no fade, even when
/// the empty space under it (the markdown's block and list-item margins, the
/// rest of a line's box under its glyphs) is cut (owner, 2026-11-13,
/// CHAT-35). The fade is the reply's, not a colour painted over it, so
/// whatever is under the row shows through it: the hover and press highlight
/// and the selected tint (owner, 2026-11-14, CHAT-36.2 A).
class _Clamped extends StatelessWidget {
  const _Clamped({required this.child});
  final Widget child;

  static const _height = 150.0;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: _height),
    // A viewport, so a screen reader keeps the reply's paragraphs and skips
    // the ones cut off.
    child: SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      child: _CutFade(height: _height, child: child),
    ),
  );
}

/// Fades [child]'s own pixels out over its band from [height] − 40 to
/// [height] (a mask, so what is under it shows through), only when one of
/// these, drawn in [child], ends below [height],
/// past the band the clamp's viewport shows last (CHAT-35 line 1): the glyph
/// boxes of a paragraph's own text (between the widgets it holds), a loaded
/// picture, a decoration that paints (a fill, a shadow, a border; a border
/// along its top alone ends there; markdown's `---` rule is one), a table's
/// borders or row decorations, a material surface with a colour or
/// elevation, a custom painter, or a formula ([RenderMathBox], its whole box).
/// Other boxes (a [ColoredBox], say) aren't read, nor do empty margins,
/// padding and the line space under glyphs count. Worked out at the first
/// paint after each layout and kept until the next, so no frame is drawn
/// with the wrong fade and a repaint alone doesn't redo it.
class _CutFade extends SingleChildRenderObjectWidget {
  const _CutFade({required this.height, required Widget super.child});
  final double height;

  @override
  _RenderCutFade createRenderObject(BuildContext context) =>
      _RenderCutFade(height);

  @override
  void updateRenderObject(BuildContext context, _RenderCutFade renderObject) =>
      renderObject.height = height;
}

class _RenderCutFade extends RenderProxyBox {
  _RenderCutFade(this._height);

  static const _fade = 40.0;

  double _height;
  set height(double value) {
    if (value == _height) return;
    _height = value;
    _cut = null;
    _updateTaller();
    markNeedsPaint();
  }

  /// Whether [child] is taller than [_height], so that a fade may be
  /// painted: then this box is composited, as the mask's layer needs, and a
  /// reply that fits is painted as any other box.
  bool _taller = false;

  void _updateTaller() {
    final taller = hasSize && size.height > _height;
    if (taller == _taller) return;
    _taller = taller;
    markNeedsCompositingBitsUpdate();
  }

  @override
  bool get alwaysNeedsCompositing => child != null && _taller;

  /// Whether something [child] paints ends below [_height], worked out at
  /// the first paint after a layout and kept until the next one, so a repaint
  /// alone (a hover, a press) doesn't walk the reply again.
  bool? _cut;

  @override
  void performLayout() {
    super.performLayout();
    _cut = null;
    _updateTaller();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_taller || !(_cut ??= _paintsPast(_height))) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final band = Rect.fromLTWH(
      offset.dx,
      offset.dy + _height - _fade,
      size.width,
      _fade,
    );
    // The band's own pixels keep from all (top) to none (the cut). Under
    // dstIn only the mask's alpha counts, so it is Colors.transparent, made
    // opaque at the top.
    layer = (layer as ShaderMaskLayer? ?? ShaderMaskLayer())
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent.withValues(alpha: 1), Colors.transparent],
      ).createShader(Offset.zero & band.size)
      ..maskRect = band
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(layer!, super.paint, offset);
  }

  /// Whether something [child] paints ends below [cut]: a line's glyphs, a
  /// picture, a painted box (a decoration, a table's borders, a material
  /// surface, a custom painter) or a formula, not the empty space of a
  /// margin, a padding or a line's box under its glyphs.
  bool _paintsPast(double cut) {
    if (size.height <= cut) return false;
    var past = false;
    void visit(RenderObject node) {
      if (past || node is! RenderBox || !node.hasSize) return;
      final toThis = node.getTransformTo(this);
      double below(double y) =>
          MatrixUtils.transformPoint(toThis, Offset(0, y)).dy;
      // Nothing below a box that ends above the cut is looked at.
      if (below(node.size.height) <= cut) return;
      final paints = switch (node) {
        RenderParagraph() => _glyphsPast(node, below, cut),
        _ => switch (_paintedBottom(node)) {
          final bottom? => below(bottom) > cut,
          null => false,
        },
      };
      if (paints) {
        past = true;
        return;
      }
      node.visitChildren(visit);
    }

    visitChildren(visit);
    return past;
  }

  /// Whether a glyph of [paragraph]'s own text, between the widgets it holds
  /// (a list's items, a chip, looked at in turn), ends below [cut], [below]
  /// taking its y to this box's. Its text is measured in order, in pieces of
  /// at most [_piece] code units, and only up to the first glyph past the cut,
  /// so a long paragraph across the cut costs only its lines above it.
  static bool _glyphsPast(
    RenderParagraph paragraph,
    double Function(double y) below,
    double cut,
  ) {
    final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
    for (final run in _textRun.allMatches(text)) {
      for (var start = run.start; start < run.end;) {
        var end = math.min(start + _piece, run.end);
        // Not between the two halves of a character outside the BMP.
        if (end < run.end && (text.codeUnitAt(end) & 0xFC00) == 0xDC00) end++;
        for (final glyphs in paragraph.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        )) {
          if (below(glyphs.bottom) > cut) return true;
        }
        start = end;
      }
    }
    return false;
  }

  static const _piece = 64;

  /// Where what [box] itself paints ends, in its own coordinates; null when
  /// it paints nothing of its own (its children are looked at in turn). A
  /// paragraph's glyphs are [_glyphsPast]'s.
  static double? _paintedBottom(RenderBox box) {
    final height = box.size.height;
    switch (box) {
      case RenderImage():
        return box.image == null ? null : height;
      // Its radicals, braces and rules are drawn outside text.
      case RenderMathBox():
        return height;
      case RenderDecoratedBox():
        return _decorationBottom(box.decoration, height);
      case RenderTable():
        final border = box.border;
        final painted =
            (border != null &&
                [
                  border.top,
                  border.right,
                  border.bottom,
                  border.left,
                  border.horizontalInside,
                  border.verticalInside,
                ].any(_visible)) ||
            box.rowDecorations.any((d) => d != null);
        return painted ? height : null;
      case RenderPhysicalModel():
        return box.color.a > 0 || box.elevation > 0 ? height : null;
      case RenderPhysicalShape():
        return box.color.a > 0 || box.elevation > 0 ? height : null;
      case RenderCustomPaint():
        return box.painter != null || box.foregroundPainter != null
            ? height
            : null;
      default:
        return null;
    }
  }

  /// Where a [height]-tall box's [decoration] ends: its whole height, or for
  /// a border along its top alone (a rule above), that border.
  static double? _decorationBottom(Decoration decoration, double height) {
    if (decoration is! BoxDecoration) return height;
    if ((decoration.color?.a ?? 0) > 0 ||
        decoration.gradient != null ||
        decoration.image != null ||
        (decoration.boxShadow?.isNotEmpty ?? false)) {
      return height;
    }
    final (top, others) = switch (decoration.border) {
      null => (BorderSide.none, const <BorderSide>[]),
      Border(:final top, :final right, :final bottom, :final left) => (
        top,
        [right, bottom, left],
      ),
      BorderDirectional(:final top, :final start, :final bottom, :final end) =>
        (top, [start, bottom, end]),
      _ => (BorderSide.none, const [BorderSide(width: 1)]),
    };
    if (others.any(_visible)) return height;
    return _visible(top) ? top.width : null;
  }

  static bool _visible(BorderSide side) =>
      side.style != BorderStyle.none && side.color.a > 0;

  /// A run of a paragraph's text within one line break, without the
  /// placeholders of the widgets in it and the spaces (zero-width ones too)
  /// at its ends.
  static final _textRun = RegExp(
    '[^\uFFFC\u200B\\s](?:[^\uFFFC\\n]*[^\uFFFC\u200B\\s])?',
  );
}

/// A small square of one of a turn's pictures.
///
/// A stored picture is drawn from its attachment ([AttachmentImage]): the
/// file is read only to decode it, the image cache keeps the thumbnail under
/// the attachment's id and size, not a copy of the file, and the screen
/// opened again reuses it (CHAT-52). A picture already in hand (a Draw
/// reference) is drawn from its bytes, one key for as long as they live.
/// A picture is said only in its group's count ("3 pictures").
///
/// A Draw reference whose file is gone ([ShareImage.missing]) keeps its
/// place (DRAW-45.2 A) as the missing-picture tile its card shows, the icon
/// alone at this size, and a screen reader hears the tile's words after
/// the count; a picture that merely fails to load keeps the plain square
/// (owner, 2026-11-29, DRAW-SHARE-SQUARE B).
class _Thumb extends ConsumerWidget {
  const _Thumb(this.image);
  final ShareImage image;

  static const double _side = 56;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (image.lost) {
      // Its words, not an image flag on the whole turn.
      return Semantics(
        label: AppLocalizations.of(context).translateImageMissing,
        child: ExcludeSemantics(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: const DrawMissingPicture(size: _side),
          ),
        ),
      );
    }
    final placeholder = ColoredBox(color: context.appSurfaceSecondary);
    // The placeholder until the picture is decoded.
    Widget framed(BuildContext _, Widget child, int? frame, bool _) =>
        frame == null ? placeholder : child;
    final id = image.id;
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: SizedBox.square(
          dimension: _side,
          child: id == null
              ? Image.memory(
                  image.bytes!,
                  fit: BoxFit.cover,
                  cacheWidth: 168,
                  errorBuilder: (_, _, _) => placeholder,
                  frameBuilder: framed,
                )
              : Image(
                  // Its shorter side at the square's 56 px × DPR: the square
                  // crops it.
                  image: AttachmentImage.cover(
                    ref.read(attachmentStoreProvider),
                    id,
                    (_side * MediaQuery.devicePixelRatioOf(context)).round(),
                  ),
                  fit: BoxFit.cover,
                  // Not read: its file is gone.
                  errorBuilder: (_, _, _) => placeholder,
                  frameBuilder: framed,
                ),
        ),
      ),
    );
  }
}

// ------------------------------- Formats ------------------------------------

enum _Format { web, pdf }

/// The app's monospace face, embedded in pages that hold code.
const _codeFontAsset = 'assets/fonts/DroidSansMono-Regular.ttf';

/// The sheet the format is picked on: each format with what it is good for
/// and, once made, how big it is; and Share. Every format is made in the
/// background as the sheet opens, so its size is real and Share hands it
/// over at once. Both are made from one web page, which the PDF is printed
/// from where the platform can print one ([htmlPdfProvider]).
class _ShareSheet extends ConsumerStatefulWidget {
  const _ShareSheet({
    required this.conversation,
    required this.deliver,
    required this.onShared,
  });

  final ShareConversation conversation;
  final ShareDelivery deliver;

  /// Called once a share has been handed over, to leave the share screen.
  final VoidCallback onShared;

  @override
  ConsumerState<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends ConsumerState<_ShareSheet> {
  _Format _format = _Format.web;
  bool _sharing = false;
  int? _pdfPages;

  late final HtmlPdf? _printer = ref.read(htmlPdfProvider);
  late final List<_Format> _formats = [
    _Format.web,
    if (_printer != null) _Format.pdf,
  ];

  final _making = <_Format, Future<ShareFile>>{};
  final _made = <_Format, ShareFile>{};
  final _failed = <_Format>{};

  /// The page every format is made from, built once.
  late final Future<({String html, Uint8List bytes})> _page = _buildPage();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _prepareAll());
  }

  Future<({String html, Uint8List bytes})> _buildPage() async {
    // Everything taken from the screen is taken before the first wait.
    final l10n = AppLocalizations.of(context);
    final locale = Localizations.localeOf(context);
    final store = ref.read(attachmentStoreProvider);
    final conversation = widget.conversation;
    final labels = ShareLabels(
      subtitle:
          '${DateFormat.yMMMd(locale.toString()).format(conversation.date)}'
          ' · ${l10n.shareTurnCount(conversation.turns.length)}',
      disclaimer: l10n.shareDisclaimer,
      footer: l10n.shareFooter,
      sources: l10n.shareSources,
      codeTitle: l10n.codeBlockTitle,
      stopped: l10n.chatStopped,
      pictureLeftOut: l10n.sharePictureLeftOut,
    );
    // Each picture as it is stored, its details with it (owner, 2026-11-27,
    // ORIG-SHARE B); one whose file is gone, or that no browser can show,
    // keeps its place as a placeholder ([ShareLabels.pictureLeftOut],
    // CHAT-56.5 A).
    final images = await loadShareImages(conversation, store);
    final font = await rootBundle.load(_codeFontAsset);
    final codeFont = font.buffer.asUint8List(
      font.offsetInBytes,
      font.lengthInBytes,
    );
    final lang = locale.languageCode;
    return Isolate.run(() {
      final html = shareHtml(
        conversation,
        labels: labels,
        images: images,
        codeFont: codeFont,
        lang: lang,
      );
      return (html: html, bytes: utf8.encode(html));
    });
  }

  Future<void> _prepareAll() async {
    for (final format in _formats) {
      if (!mounted) return;
      try {
        await _ensure(format);
      } catch (_) {
        // Logged by _ensure; its row shows it could not be made.
      }
    }
  }

  /// Makes [format], once: later calls get the same result.
  Future<ShareFile> _ensure(_Format format) =>
      _making[format] ??= _make(format).then(
        (file) {
          if (mounted) setState(() => _made[format] = file);
          return file;
        },
        onError: (Object e, StackTrace s) {
          AppLog.error('share', 'could not make ${format.name}', e, s);
          if (mounted) setState(() => _failed.add(format));
          throw e;
        },
      );

  Future<ShareFile> _make(_Format format) async {
    final conversation = widget.conversation;
    final base = shareFileName(conversation.title);
    final page = await _page;
    switch (format) {
      case _Format.web:
        return ShareFile(
          name: '$base.html',
          bytes: page.bytes,
          mimeType: 'text/html',
          subject: conversation.title,
        );
      case _Format.pdf:
        final pdf = await _printer!.printToPdf(page.html);
        _pdfPages = pdf.pages;
        return ShareFile(
          name: '$base.pdf',
          bytes: pdf.bytes,
          mimeType: 'application/pdf',
          subject: conversation.title,
        );
    }
  }

  void _pick(_Format format) {
    setState(() => _format = format);
    _ensure(format).ignore();
  }

  Future<void> _share() async {
    final l10n = AppLocalizations.of(context);
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context)!;
    setState(() => _sharing = true);
    try {
      final file = await _ensure(_format);
      if (!mounted || !route.isCurrent) return;
      final outcome = await widget.deliver(file);
      if (!mounted || !route.isCurrent) return;
      switch (outcome) {
        case SaveDocumentOutcome.saved || SaveDocumentOutcome.shared:
          navigator.pop();
          widget.onShared();
        case SaveDocumentOutcome.failed:
          Report.errorFrom(ref, 'share', l10n.shareNotSaved);
        case SaveDocumentOutcome.cancelled:
          break;
      }
    } catch (e, stack) {
      if (!mounted || !route.isCurrent) return;
      Report.errorFrom(
        ref,
        'share',
        l10n.shareFailed(describeError(l10n, e, context: ErrorContext.tool)),
        error: e,
        stack: stack,
      );
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  /// A format's size once made, with how many pages a PDF has.
  String _meta(AppLocalizations l10n, _Format format) {
    if (_failed.contains(format)) return '—';
    final made = _made[format];
    if (made == null) return l10n.sharePreparing;
    final size = _size(made.bytes.length);
    return switch (format) {
      _Format.web => size,
      _Format.pdf => '${l10n.sharePageCount(_pdfPages ?? 1)} · $size',
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final count = widget.conversation.turns.length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPickerHeader(title: l10n.shareSheetTitle(count)),
        // The formats scroll when the window is short (a phone on its side);
        // Share stays below them, always in reach.
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, format) in _formats.indexed) ...[
                  if (i > 0) const SizedBox(height: AppSpacing.sm),
                  _FormatRow(
                    icon: switch (format) {
                      _Format.web => AppIcons.shareWebPage,
                      _Format.pdf => AppIcons.sharePdf,
                    },
                    title: switch (format) {
                      _Format.web => l10n.shareFormatWeb,
                      _Format.pdf => l10n.shareFormatPdf,
                    },
                    hint: switch (format) {
                      _Format.web => l10n.shareFormatWebHint,
                      _Format.pdf => l10n.shareFormatPdfHint,
                    },
                    meta: _meta(l10n, format),
                    selected: _format == format,
                    onTap: () => _pick(format),
                  ),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: FilledButton.icon(
            onPressed: _sharing ? null : _share,
            icon: _sharing
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(AppIcons.share, size: 18),
            label: Text(
              _sharing && !_made.containsKey(_format)
                  ? l10n.sharePreparing
                  : l10n.actionShare,
            ),
          ),
        ),
      ],
    );
  }
}

String _size(int bytes) => formatByteSize(bytes, style: ByteSizeStyle.share);

/// A format to pick: its icon, name and what it is good for, and its size
/// once made. Picked, it is outlined in the accent color.
class _FormatRow extends StatelessWidget {
  const _FormatRow({
    required this.icon,
    required this.title,
    required this.hint,
    required this.meta,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String hint;
  final String meta;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = context.appAccent;
    final muted = context.appSecondaryText;
    final radius = BorderRadius.circular(AppRadius.md);
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? accent.withValues(alpha: 0.08) : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: selected ? accent : context.appHairline),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(icon, color: selected ? accent : muted),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleSmall),
                      Text(
                        hint,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  meta,
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
