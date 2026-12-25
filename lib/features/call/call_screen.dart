import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin;
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/nav_registry.dart' show hubToolLocation, navDestinationOf;
import '../../app/shell.dart' show shellNavOf;
import '../../core/activity_registry.dart';
import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../data/repos/call_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/llm/llm.dart';
import '../../domain/speech/speech.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_registry.dart' show agentLibraryProvider;
import '../../services/dictionary/pronunciation_clip_player.dart';
import '../../services/dictionary/youdao_dictionary_service.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../services/settings/ui_font_provider.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../services/speech/kokoro_languages.dart'
    show
        detectReadAloudTextLanguageOrNull,
        hasOnDeviceReadAloud,
        isCommonEnglishWord;
import '../../services/speech/speech_backend_resolver.dart';
import '../../services/speech/speech_service.dart';
import '../../services/speech/speech_service_provider.dart';
import '../../services/speech/tts_script.dart'
    show readAloudLanguageName, scriptLanguageName;
import '../../ui/app_icons.dart';
import '../../ui/relative_time.dart';
import '../../ui/theme.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/control_hit_target.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/first_line_icon.dart';
import '../../ui/widgets/fold_out_state_hint.dart';
import '../../ui/widgets/following_list_view.dart';
import '../../ui/widgets/history_drawer_page.dart';
import '../../ui/widgets/history_search_field.dart';
import '../../ui/widgets/labeled_speed_slider.dart';
import '../../ui/widgets/linked_text.dart';
import '../../ui/widgets/rename_dialog.dart';
import '../../ui/widgets/screen_operation_scope.dart';
import '../../ui/widgets/scroll_when_short.dart';
import '../../ui/widgets/settings_paths.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/text_search.dart';
import '../../ui/widgets/tool_app_bar_title.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/tts_voice_picker.dart';
import '../../ui/widgets/whole_words_text.dart';
import '../agents/agents_controller.dart' show agentsProvider;
import '../chat/chat_controller.dart' show chatControllerProvider;
import '../chat/chat_options_bar.dart';
import '../chat/mcp_chat_tools.dart' show PendingToolApproval;
import '../chat/mcp_tool_widgets.dart' show McpApprovalCard, McpApprovalWord;
import '../models/model_display_name.dart';
import '../models/model_picker_sheet.dart';
import '../models/model_setup_button.dart';
import '../providers/providers_controller.dart';
import '../report/content_report.dart';
import '../settings/notifications_screen.dart'
    show NoticeLink, noticePageName, openNoticeLink, remedyLinkIn;
import '../tools/tool_hub_return.dart';
import '../voice/mic_button.dart' show EqualizerIcon;
import 'call_controller.dart';
import 'call_correction_service.dart' show GrammarAlternative;
import 'call_free_talk.dart';
import 'call_settings.dart';
import 'call_turn_audio.dart';
import 'call_voices.dart';
import 'pronunciation_critic.dart';
import 'turn_audio_seam.dart';

/// Suggested things to talk about, shown as tappable pills above the circle,
/// or as a row of the transcript's list when the page is short (CALL-31).
///
/// The answer to "what shall we chat about?" — a question a learner cannot
/// answer in a foreign language on the spot, but can answer instantly by
/// picking from three. Quiet and optional: nothing here demands a tap.
class _TopicPills extends StatelessWidget {
  const _TopicPills({
    required this.topics,
    required this.onPick,
    this.inList = false,
  });

  final List<CallTopic> topics;
  final ValueChanged<CallTopic> onPick;

  /// A row of the transcript's list, which already insets its rows.
  final bool inList;

  static const _pillMaxWidth = 420.0;
  static const _pillPadding = EdgeInsets.symmetric(
    horizontal: AppSpacing.md,
    vertical: AppSpacing.sm,
  );
  static const _pillBorder = 1.0;

  static EdgeInsets _padding(bool inList) => inList
      ? const EdgeInsets.only(top: AppSpacing.sm)
      : const EdgeInsets.only(
          left: AppSpacing.lg,
          right: AppSpacing.lg,
          bottom: AppSpacing.md,
        );

  static TextStyle _labelStyle(BuildContext context) => TextStyle(
    color: AppColors.secondaryText(Brightness.dark),
    fontSize: AppTypography.scaled(context, 0.85),
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
  );

  // The same role, weight and size as a spoken turn: a topic is a line of the
  // conversation offered in advance, so it reads at the Content font size like
  // the turns around it. Medium weight on top of that made the pills look a
  // size larger than the talk.
  static TextStyle? _pillStyle(BuildContext context) => Theme.of(context)
      .textTheme
      .bodyLarge
      ?.copyWith(color: AppColors.ink(Brightness.dark), height: 1.4);

  /// The height the pills take above the circle in a body [width] wide.
  static double heightAbove(
    BuildContext context,
    List<CallTopic> topics,
    double width,
  ) {
    final l10n = AppLocalizations.of(context);
    final padding = _padding(false);
    final inner = width - padding.horizontal;
    final text =
        inner.clamp(0.0, _pillMaxWidth) -
        _pillPadding.horizontal -
        _pillBorder * 2;
    var height =
        padding.vertical +
        _measureText(
          context,
          l10n.callTopicsLabel,
          _labelStyle(context),
          maxWidth: inner,
        ).height +
        AppSpacing.xs;
    for (final t in topics) {
      height +=
          _measureText(
            context,
            t.label,
            _pillStyle(context),
            maxWidth: text,
            textAlign: TextAlign.center,
          ).height +
          _pillPadding.vertical +
          _pillBorder * 2 +
          AppSpacing.xs;
    }
    return height;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: _padding(inList),
      child: Column(
        children: [
          // Centred lines once it wraps, above the centred pills (owner,
          // 2026-11-11, XC-49).
          Text(
            l10n.callTopicsLabel,
            textAlign: TextAlign.center,
            style: _labelStyle(context),
          ),
          const SizedBox(height: AppSpacing.xs),
          // A COLUMN, not a Wrap. Wrap only breaks when a pill will not fit,
          // so on a narrow screen two would sit side by side and the third
          // drop below — a ragged arrangement that also makes each pill a
          // different width. Stacked, they read as a list of choices and each
          // gets the full width for its label.
          Column(
            children: [
              for (final t in topics)
                Semantics(
                  button: true,
                  enabled: true,
                  child: Container(
                    width: double.infinity,
                    // Capped so the row does not run the full width of a
                    // desktop window, and centred within it. A label that says
                    // something real ("Cooking when you cannot be bothered")
                    // wraps inside the pill rather than stretching it.
                    constraints: const BoxConstraints(maxWidth: _pillMaxWidth),
                    margin: const EdgeInsets.only(bottom: AppSpacing.xs),
                    // The fill on the pill's Material, so its hover, focus and
                    // press ink show above it, in the pill's shape; under a
                    // filled box they were hidden (owner, 2026-11-14).
                    child: Material(
                      color: AppColors.surface(Brightness.dark),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                        side: BorderSide(
                          color: AppColors.secondaryText(
                            Brightness.dark,
                          ).withValues(alpha: 0.35),
                          width: _pillBorder,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                        overlayColor: _callOverlay,
                        onTap: () => onPick(t),
                        child: Padding(
                          // The border is drawn inside the pill's edge, as the
                          // box's border was, and keeps its room.
                          padding:
                              _pillPadding + const EdgeInsets.all(_pillBorder),
                          child: Text(
                            t.label,
                            textAlign: TextAlign.center,
                            style: _pillStyle(context),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The size [text] takes as a [Text] with [style] in [context], at most
/// [maxWidth] wide: in the OS Bold Text weight when that is on, as [Text]
/// draws it (CALL-36.1).
Size _measureText(
  BuildContext context,
  String text,
  TextStyle? style, {
  double maxWidth = double.infinity,
  TextAlign textAlign = TextAlign.start,
}) {
  var resolved = DefaultTextStyle.of(context).style.merge(style);
  if (MediaQuery.boldTextOf(context)) {
    resolved = resolved.merge(const TextStyle(fontWeight: FontWeight.bold));
  }
  final painter = TextPainter(
    text: TextSpan(text: text, style: resolved),
    textAlign: textAlign,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
  )..layout(maxWidth: maxWidth);
  final size = painter.size;
  painter.dispose();
  return size;
}

/// A reply tip, ending in an ellipsis.
///
/// The model is asked to stop mid-sentence but returns the break as `…`, as
/// `...`, or not at all. Normalising here means every tip trails off the same
/// way, whichever it chose.
String _endWithEllipsis(String hint) {
  final trimmed = hint
      .replaceFirst(RegExp(r'\s*(?:…|\.\.\.)\s*$'), '')
      .trimRight();
  return '$trimmed…';
}

/// Stands in for the tips row inside the transcript list.
///
/// The list is typed to [CallTurn], and the tips are not a turn — nobody said
/// them. A sentinel keeps them in the scroll flow, landing where the learner's
/// own reply will appear, without inventing a fake turn that could be
/// persisted, reviewed or sent to the model.
final _hintsSentinel = const CallTurn(
  id: '__hints__',
  role: Role.user,
  text: '',
);

/// Stands in for the topics row inside the transcript list, when the page is
/// too short to keep the topics above the circle (CALL-31). Like the tips,
/// they are not a turn.
final _topicsSentinel = const CallTurn(
  id: '__topics__',
  role: Role.assistant,
  text: '',
);

// The body's fixed part under the transcript: the gap below the circle, and
// the control row's spacing and padding. Icon-only controls close their gaps
// to [_controlSpacingTight] rather than wrap.
const _circleGap = AppSpacing.lg;
const _controlSpacing = AppSpacing.lg;
const _controlSpacingTight = AppSpacing.sm;
const _controlRunSpacing = AppSpacing.md;
const _controlsPadding = EdgeInsets.only(
  left: AppSpacing.md,
  right: AppSpacing.md,
  bottom: AppSpacing.xl,
);

/// The height of a line of a tutor turn ([CallBubble]'s bodyLarge at 1.5).
double _callLine(BuildContext context) =>
    1.5 *
    MediaQuery.textScalerOf(
      context,
    ).scale(Theme.of(context).textTheme.bodyLarge?.fontSize ?? 16);

/// Call's captioned controls as one row [room] wide, each tile [widths] wide
/// (its widest caption: Mute's or Unmute's, so muting moves nothing): the
/// gap before the first tile, between each two and after the last. The
/// squares are evenly spaced, the closest two captions [_controlSpacing]
/// apart; where that is wider than [room], the captions are [_controlSpacing]
/// apart, or closer down to [_controlSpacingTight]. Either way the first and
/// last squares are centred on the row, so the row is centred on the circle
/// (owner, 2026-11-11, CALL-39.2). Null where even that does not fit: the
/// tiles then wrap.
({double start, List<double> gaps, double end})? _captionedControlsRow(
  List<double> widths,
  double room,
) {
  final pad = (widths.first - widths.last) / 2;
  final tiles = widths.fold(0.0, (sum, w) => sum + w) + pad.abs();
  final halves = [
    for (var i = 1; i < widths.length; i++) (widths[i - 1] + widths[i]) / 2,
  ];
  final pitch = halves.fold(0.0, math.max) + _controlSpacing;
  var gaps = [for (final half in halves) pitch - half];
  if (tiles + gaps.fold(0.0, (sum, g) => sum + g) > room) {
    final gap = halves.isEmpty
        ? 0.0
        : math.min(_controlSpacing, (room - tiles) / halves.length);
    if (tiles > room || gap < _controlSpacingTight) return null;
    gaps = [for (final _ in halves) gap];
  }
  return (start: math.max(0.0, -pad), gaps: gaps, end: math.max(0.0, pad));
}

/// Where Call's topics go, whether its controls show their captions, the gap
/// under the circle, the controls' spacing and the padding under them, and
/// whether the circle sits beside the transcript, in a body of [size] (owner,
/// 2026-11-08, CALL-31). [controls] holds each control's names (Mute's both),
/// so muting never moves the layout.
///
/// The circle and the controls are always on screen, at their size. The
/// topics stay above the circle, and the controls keep their captions, while
/// the transcript still has room for three lines. Otherwise the topics join
/// the transcript and the tips as one scrolling list, and when that is not
/// enough either the controls drop their captions, in one row, closing their
/// gaps from 24 to 8 px when 24 would wrap them; each keeps its name as a
/// tooltip and for screen readers. When the transcript still has less than
/// three lines, the gap under the circle and the padding under the controls
/// give way, down to none (owner, 2026-11-10, CALL-34). When, with them gone,
/// it would still be shorter than one line, the circle moves to the
/// transcript's right and the transcript runs down to the controls (owner,
/// 2026-11-11, CALL-36 line 6); a strip shorter than the circle draws it at
/// the strip's height.
///
/// An [error] showing under the conversation, [error] px tall in full, is
/// counted first: it takes its own height, but never so much that, with the
/// circle beside the conversation, the strip falls under one line or the
/// circle under 48 px; the rest of a long error scrolls in its row
/// ([errorHeight]; owner, 2026-11-11, UNC-172).
({
  bool topicsInList,
  bool captions,
  double circleGap,
  double controlSpacing,
  EdgeInsets controlsPadding,
  bool circleBeside,
  double errorHeight,
})
_callBodyFit(
  BuildContext context,
  Size size, {
  required List<CallTopic> topics,
  required List<List<String>> controls,
  double error = 0,
}) {
  final line = _callLine(context);
  // Three lines of a tutor turn.
  final transcript = 3 * line;
  // The height of tiles [tiles] in the runs Wrap breaks them into, [spacing]
  // apart, with the row's padding.
  final rowWidth = size.width - _controlsPadding.horizontal;
  double controlsHeight(
    Iterable<Size> tiles, [
    double spacing = _controlSpacing,
  ]) {
    var runs = 1;
    var x = 0.0;
    var tile = 0.0;
    for (final t in tiles) {
      if (x > 0 && x + spacing + t.width > rowWidth) {
        runs++;
        x = 0;
      }
      x += (x > 0 ? spacing : 0) + t.width;
      if (t.height > tile) tile = t.height;
    }
    return runs * tile +
        (runs - 1) * _controlRunSpacing +
        _controlsPadding.vertical;
  }

  final icons = [
    for (final _ in controls) const Size.square(_ControlTile.target),
  ];
  final spacing =
      controlsHeight(icons) > controlsHeight(icons, _controlSpacingTight)
      ? _controlSpacingTight
      : _controlSpacing;
  // The least the rest of the body takes with the circle beside the strip:
  // a strip one line and the circle tall, and the controls without their
  // captions or the padding under them.
  final errorHeight = math.min(
    error,
    math.max(
      0.0,
      size.height -
          math.max(line, _ControlTile.target) -
          (controlsHeight(icons, spacing) - _controlsPadding.bottom),
    ),
  );
  final height = size.height - errorHeight;
  final captioned = [
    for (final names in controls) _ControlTile.captionedSize(context, names),
  ];
  // One row where [_captionedControlsRow] fits them, else the runs they wrap
  // into.
  final captionedHeight =
      _captionedControlsRow([for (final t in captioned) t.width], rowWidth) ==
          null
      ? controlsHeight(captioned)
      : captioned.fold(0.0, (tallest, t) => math.max(tallest, t.height)) +
            _controlsPadding.vertical;
  final left = height - _PhaseIndicator.size - _circleGap - captionedHeight;
  final topicsAbove = topics.isEmpty
      ? 0.0
      : _TopicPills.heightAbove(context, topics, size.width);
  if (left >= transcript) {
    return (
      topicsInList: topics.isNotEmpty && left - topicsAbove < transcript,
      captions: true,
      circleGap: _circleGap,
      controlSpacing: _controlSpacing,
      controlsPadding: _controlsPadding,
      circleBeside: false,
      errorHeight: errorHeight,
    );
  }
  final uncaptioned =
      height -
      _PhaseIndicator.size -
      _circleGap -
      controlsHeight(icons, spacing);
  final gaps = _circleGap + _controlsPadding.bottom;
  if (uncaptioned + gaps < line) {
    return (
      topicsInList: topics.isNotEmpty,
      captions: false,
      circleGap: 0.0,
      controlSpacing: spacing,
      controlsPadding: _controlsPadding.copyWith(bottom: 0),
      circleBeside: true,
      errorHeight: errorHeight,
    );
  }
  final kept = 1 - (transcript - uncaptioned).clamp(0.0, gaps) / gaps;
  return (
    topicsInList: topics.isNotEmpty,
    captions: false,
    circleGap: _circleGap * kept,
    controlSpacing: spacing,
    controlsPadding: _controlsPadding.copyWith(
      bottom: _controlsPadding.bottom * kept,
    ),
    circleBeside: false,
    errorHeight: errorHeight,
  );
}

/// Whether [turn] is an Outline landmark: something the learner said. The
/// tips row, which nobody said, has no text and is never one.
bool _isOutlined(CallTurn turn) =>
    turn.role == Role.user && turn.text.isNotEmpty;

/// Three ways to start a reply, offered when the learner has gone quiet.
///
/// Each is only the OPENING of a sentence — they finish it themselves. A
/// complete line handed over gets read back word for word, which practises
/// nothing; the unfinished form does the hard part (where do I begin) and
/// leaves the part that is the actual practice.
///
/// Deliberately quiet: dimmed text, no buttons, nothing to tap. These are not
/// actions — tapping one would put words in the learner's mouth, and this is a
/// SPEAKING exercise. They are there to be read and spoken past.
class _HintStrip extends StatelessWidget {
  const _HintStrip({required this.hints});

  final List<String> hints;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // Right-aligned, like the user's own turns: these are drafts of what they
    // are about to say, so they belong on the learner's side of the
    // conversation rather than centred between the two.
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs, bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            l10n.callHintsLabel,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: AppColors.secondaryText(Brightness.dark),
              fontSize: AppTypography.scaled(context, 0.85),
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          // Plain text under one selection area, still selectable and
          // copyable, now across tips: a SelectableText keeps 3 px at its
          // end for the caret, which left every tip short of the label and
          // the learner's bubbles (owner, 2026-11-11, CALL-39.6).
          SelectionArea(
            contextMenuBuilder: appSelectionContextMenu,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final h in hints)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(
                      // The ellipsis is the point: it shows the sentence is
                      // unfinished and the rest is theirs to supply.
                      // Normalised to a spaced `…` whichever form the model
                      // returned, so every tip ends alike.
                      _endWithEllipsis(h),
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        color: AppColors.secondaryText(Brightness.dark),
                        fontSize: AppTypography.scaled(context, 1.0),
                        height: 1.35,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The hover, focus and press tint of every control on Call's dark canvas: the
/// state layer the bar's icon buttons draw there (Call's dark ink at 8% on
/// hover, 10% on focus and press), so a pill, chip, control tile or the circle
/// lights as the buttons above it do, in every app appearance. The app
/// theme's own ink is a 4% wash of the APP's ink, black in a light app:
/// nothing shows on the canvas (owner, 2026-11-14).
final WidgetStateProperty<Color?> _callOverlay =
    WidgetStateProperty.resolveWith((states) {
      final ink = AppColors.ink(Brightness.dark);
      if (states.contains(WidgetState.pressed) ||
          states.contains(WidgetState.focused)) {
        return ink.withValues(alpha: 0.10);
      }
      if (states.contains(WidgetState.hovered)) {
        return ink.withValues(alpha: 0.08);
      }
      return null;
    });

/// A small labelled play button: an icon plus what it will play, so the US and
/// UK recordings are never confused.
class _PlayChip extends ConsumerWidget {
  const _PlayChip({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unavailable = ref.watch(
      callProvider.select(
        (s) => s.phase == CallPhase.thinking || s.phase == CallPhase.speaking,
      ),
    );
    // Its own transparent Material, so the ink is drawn over the panel's
    // tint rather than under it, in the chip's rounded rectangle.
    return Semantics(
      enabled: !unavailable,
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: unavailable ? null : onTap,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          overlayColor: _callOverlay,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 24,
                  color: unavailable
                      ? AppColors.ink(Brightness.dark).withValues(alpha: 0.38)
                      : color,
                ),
                const SizedBox(width: 3),
                Text(
                  label,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: AppColors.ink(
                      Brightness.dark,
                    ).withValues(alpha: unavailable ? 0.38 : 1),
                    fontSize: AppTypography.scaled(context, 0.9),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Speaking-call screen. Drives [CallController]'s turn loop — listen
/// (VAD) → STT → a fast conversational reply (own system prompt) → TTS → re-arm
/// — for a call in one of [kCallLanguages] or on Auto-detect. Turns live in the
/// call controller (not chat), so review-time grammar corrections can be
/// attached per user turn later without polluting chat history.
class CallScreen extends ConsumerStatefulWidget {
  const CallScreen({super.key, this.language, this.openOptions = false});

  /// The language to call in: a code from [kCallLanguages], where
  /// [kCallLanguageAuto] is Auto-detect; anything else is ignored.
  ///
  /// Null means "whatever the learner last chose", which is the normal case:
  /// the nav bar routes to /call with no query parameter. It used to default
  /// to 'en' here, so every visit from the tab bar silently reset a Chinese
  /// learner to English — greeting, topics and tips included — however many
  /// times they picked Chinese in the options sheet.
  final String? language;

  /// Whether to open the Options sheet, on its Models tab, as it shows: a
  /// notice's "Options → Models" link (`/call?options=models`; CALL-51). The
  /// user came to choose a reply model, so no call starts first.
  final bool openOptions;

  @override
  ConsumerState<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends ConsumerState<CallScreen> {
  final FollowingListController _listCtl = FollowingListController();

  /// On the latest turn's words, which the transcript follows rather than
  /// what comes after them in a window too short for both (CALL-34).
  final _latestWordsKey = GlobalKey(debugLabel: 'latest call words');

  /// Whether the History drawer is open (or opening). The status bar's icons
  /// then read against the drawer, which follows the app theme, rather than
  /// the dark bar behind it (CALL-36 line 5).
  bool _historyOpen = false;

  /// Whether a link asked for the Options sheet ([CallScreen.openOptions]):
  /// until it has opened and closed, no call starts by itself.
  bool _optionsFromLink = false;

  /// Opens the Options sheet a link asked for, once the link's query has gone
  /// (so the same link opens it again later), and lets a call start by
  /// itself again once it closes. The sheet opens where the user's Call is:
  /// its tab while Call is a bar button, else its page over Tools, with its
  /// Back to Tools; a link that reached Call's tab with Call off the bar (a
  /// bar too narrow for it) goes on to that page (REG-309).
  void _openOptionsFromLink() {
    _optionsFromLink = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final router = GoRouter.maybeOf(context);
      final tab = navDestinationOf('call')!.route;
      final here = GoRouterState.of(context).uri.path;
      final onBar = shellNavOf(context)?.barToolIds.contains('call') ?? true;
      if (here == tab && !onBar) {
        // The tab, which the shell closes once Call's page shows, first
        // drops the link's query, or it would follow the link again
        // whenever the shell builds it anew.
        router?.go(tab);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          router?.go(
            Uri(
              path: hubToolLocation('call'),
              queryParameters: const {'options': 'models'},
            ).toString(),
          );
        });
        return;
      }
      router?.go(here);
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await ref.read(callLanguageProvider.notifier).ready;
        if (!mounted) return;
        try {
          await _openOptions(_language);
        } finally {
          _optionsFromLink = false;
        }
      });
    });
  }

  @override
  void didUpdateWidget(covariant CallScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Call already showing, or kept in its tab: the link arrives as a new
    // widget.
    if (widget.openOptions && !oldWidget.openOptions) _openOptionsFromLink();
  }

  /// The language to call in: an explicit `?lang=` wins (a deep link asked for
  /// it), otherwise the learner's saved choice.
  String get _language {
    final explicit = widget.language;
    if (explicit != null && kCallLanguages.contains(explicit)) return explicit;
    final call = ref.read(callProvider);
    return call.turns.isNotEmpty
        ? call.language
        : ref.read(callLanguageProvider);
  }

  // The nav-bar tab stays mounted. A fresh visible tab starts automatically;
  // returning to a paused session resumes it through the visibility handler.

  /// Whether the Call tab is currently the visible branch. go_router's
  /// indexedStack disables the ticker for hidden branches, so TickerMode flips
  /// to false when the user navigates to Chat/Draw/Settings.
  bool _visible = true;
  AppLifecycleListener? _lifecycle;
  CallController? _controller;

  /// Whether Buddy is hidden now: minimized, or in the background on a phone.
  /// A hidden Buddy starts and resumes nothing (CALL-15).
  bool get _buddyHidden => switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.hidden || AppLifecycleState.paused => true,
    _ => false,
  };

  @override
  void dispose() {
    _lifecycle?.dispose();
    _listCtl.dispose();
    // Leaving a Call page pushed over Tools disposes this screen while the
    // app's provider scope stays, and dispose runs with the tree locked, where
    // a provider write throws in debug builds. Pause just after instead;
    // pause() returns when the controller is gone.
    final controller = _controller;
    if (controller != null) scheduleMicrotask(controller.pause);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (widget.openOptions) _openOptionsFromLink();
    // The call itself sees Buddy hidden, so a hide marks it even while no
    // Call screen shows it: it waits for a tap on whichever Call screen shows
    // it next, this one or a Call page opened later (CALL-32.2, CALL-32.3).
    ref.read(callProvider.notifier).watchHides();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        // A hidden Call tab resumes its review when it is shown again.
        if (_visible && ref.read(callProvider).phase == CallPhase.idle) {
          ref.read(callProvider.notifier).resume();
        }
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Warm up the read-aloud engine (spawns the synth isolate + loads the
      // ~310MB Kokoro model) so the greeting/first reply doesn't pay that
      // latency. Best-effort; no-op if already warm / no voice.
      //
      // NOT awaited before starting the call. The voice engine and the reply
      // model are separate — Kokoro is an ONNX isolate, the reply comes from a
      // cloud model — so waiting for the voice before starting simply added
      // its load to the start while the user watched a silent screen. Overlapped,
      // the greeting is being WRITTEN while the voice that will speak it is
      // still loading, and whichever finishes last sets the pace.
      //
      // Ordering still holds without the await: _greet() only reaches the
      // speech service after its own text is ready, and speakCall() waits on
      // the same warm-up future internally.
      await ref.read(callLanguageProvider.notifier).ready;
      if (!mounted || !_visible || _buddyHidden) return;
      final warming = ref
          .read(speechServiceProvider)
          .warmUpCall(language: _language);
      // Auto-start the call on ENTER (item 8): the friendly greeting is spoken
      // right away, no tap needed. Only when idle with a fresh (empty) session
      // — don't restart a call already in progress or one reopened from history.
      final st = ref.read(callProvider);
      if (st.phase == CallPhase.idle && st.turns.isEmpty) {
        // Not while a link opens Options to choose a model.
        if (!_optionsFromLink) {
          unawaited(ref.read(callProvider.notifier).start(language: _language));
        }
      } else if (st.phase == CallPhase.paused) {
        // A Call page opened again from Tools continues the call that leaving
        // it paused, as returning to the Call tab does. One that hiding Buddy
        // paused waits for a tap, as on the tab (owner, 2026-11-08, CALL-32.2).
        final ctl = ref.read(callProvider.notifier);
        if (!ctl.pausedByHide) ctl.resume();
      } else if (st.phase == CallPhase.idle) {
        // An idle History call resumes the checks leaving the page cancelled:
        // review only, never History's microphone.
        ref.read(callProvider.notifier).resume();
      }
      unawaited(warming);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller = ref.read(callProvider.notifier);
    // Detect navigation to another tab (Chat/Draw/Settings). The branch stays
    // mounted in the IndexedStack, so dispose() won't fire — but TickerMode
    // goes false when hidden. On leaving, PAUSE the call (halts the greeting /
    // in-flight reply + mic capture) but keep the session so returning can
    // continue it. On return, auto-resume a paused call, or greet a fresh one.
    final nowVisible = TickerMode.valuesOf(context).enabled;
    if (_visible == nowVisible) return;
    _visible = nowVisible;
    // Defer the provider mutation OUT of the build/dependency phase — mutating
    // Riverpod state synchronously here triggers a rebuild mid-build and wedges
    // the element tree ("buildScope missed some dirty elements"), freezing the
    // screen's buttons. A post-frame callback runs it safely after this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (nowVisible) await ref.read(callLanguageProvider.notifier).ready;
      if (!mounted || nowVisible != _visible) return;
      final ctl = ref.read(callProvider.notifier);
      final st = ref.read(callProvider);
      if (!nowVisible) {
        // Unconditional: `active` is false while start() is still awaiting its
        // availability checks, and skipping the pause there let the greeting
        // speak after the user had already left — the accidental-tap case.
        // pause() is a no-op for an already-idle call.
        ctl.pause();
      } else if (st.phase == CallPhase.paused && !ctl.pausedByHide) {
        ctl.resume(); // continue where we left off
      } else if (st.phase == CallPhase.idle && st.turns.isEmpty) {
        // Fresh tab (or a stopped/empty session): greet. (initState's
        // auto-start only runs once since the branch stays mounted.) Not
        // while a link opens Options to choose a model.
        if (!_optionsFromLink) unawaited(ctl.start(language: _language));
      } else if (st.phase == CallPhase.idle) {
        ctl.resume(); // review only; never reopen History's microphone
      }
    });
  }

  /// Start a session (from idle) or toggle pause/interrupt (while active).
  Future<void> _startOrToggle() async {
    await ref.read(callLanguageProvider.notifier).ready;
    if (!mounted) return;
    final ctl = ref.read(callProvider.notifier);
    final st = ref.read(callProvider);
    switch (st.phase) {
      case CallPhase.idle:
        unawaited(ctl.start(language: _language));
      case CallPhase.speaking:
      case CallPhase.thinking:
        ctl.interrupt();
      case CallPhase.paused:
        ctl.resume();
      case CallPhase.listening:
      case CallPhase.transcribing:
        // The mic-off icon means the learner muted. Tapping unmutes; when not
        // muted we're already listening, so it's a no-op.
        if (st.muted) ctl.unmute();
    }
  }

  /// One consolidated options panel. Muted while open so fiddling isn't
  /// forwarded; changing the language starts a fresh session if it was live
  /// or still starting, as a level change across Free talk does (REG-312.2
  /// A), and one a paused call keeps paused until Tap to resume (CALL-32.2).
  Future<void> _openOptions(String language) async {
    final wasMuted = ref.read(callProvider).muted;
    var sheetMuted = false;
    void muteForSheet() {
      // Pin mute before a restart from this sheet opens the mic, not after.
      if (mounted && !ref.read(callProvider).muted) {
        ref.read(callProvider.notifier).mute();
        sheetMuted = true;
      }
    }

    muteForSheet();
    var restarting = false;
    await showAppPickerSheet<void>(
      context: context,
      builder: (context) => _CallOptionsSheet(
        language: language,
        onPickLanguage: (String lang) async {
          final current = ref.read(callProvider);
          restarting = true;
          try {
            // Persist BEFORE restarting: the choice has to survive leaving the
            // screen, or the next visit reverts to the route's default and
            // greets a Chinese learner in English.
            await ref.read(callLanguageProvider.notifier).set(lang);
            final ctl = ref.read(callProvider.notifier);
            // A call still starting (its checks pending) starts again in
            // the language picked rather than waiting for a tap (CALL-55).
            await ctl.newSession(
              language: lang,
              restart: current.active || current.starting,
              paused: current.phase == CallPhase.paused,
            );
            if (sheetMuted && mounted && ref.read(callProvider).active) {
              muteForSheet();
            }
          } finally {
            restarting = false;
          }
        },
        onPickLevel: (CallLevel level) async {
          restarting = true;
          try {
            await ref.read(callProvider.notifier).changeLevel(level);
            if (sheetMuted && mounted && ref.read(callProvider).active) {
              muteForSheet();
            }
          } finally {
            restarting = false;
          }
        },
      ),
    );
    while (restarting && mounted) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    if (sheetMuted && !wasMuted && mounted && ref.read(callProvider).muted) {
      ref.read(callProvider.notifier).unmute();
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    // The bar's width decides whether its title keeps a room between the
    // buttons or takes a row of its own (CALL-36 line 3).
    builder: (context, box) => _build(context, box.maxWidth),
  );

  /// Free talk's top bar: Chat's two lines (owner, 2026-11-24), History and
  /// New with the options of the call (agent, skills, MCP servers, keep
  /// context, reasoning, temperature, web access) on the first, Search and
  /// Outline after them, and the model on the second. The bars are Chat's
  /// own ([ChatOptionsBar], [ChatModelBar]) on Free talk's options, drawn in
  /// Call's dark colours.
  PreferredSizeWidget _freeTalkBar(
    BuildContext context, {
    required double barWidth,
    required bool showBack,
    required Widget newButton,
    required List<Widget> trailing,
  }) {
    final l10n = AppLocalizations.of(context);
    final textSize = ref.watch(uiTextSizeProvider);
    final dark = AppTheme.dark(
      themeSize: textSize,
      font: ref.watch(appFontProvider),
    );
    // As Chat's: under 600 px every option folds into one button.
    final narrow = barWidth < 600;
    final header = ToolHeaderBars(
      themeFontSize: textSize,
      textScaler: MediaQuery.textScalerOf(context),
      configBar: _FreeTalkOptionsBar(compact: narrow),
      modelBar: const _FreeTalkModelBar(),
      inToolbar: true,
      foldedConfig: narrow,
      historyIndex: showBack ? 1 : 0,
      leadingActions: [
        if (showBack) const ToolBackButton(),
        Builder(
          builder: (context) => TopBarIconButton(
            tooltip: l10n.chatHistory,
            icon: Icon(AppIcons.history, color: AppColors.ink(Brightness.dark)),
            onPressed: () => Scaffold.of(context).openDrawer(),
          ),
        ),
        newButton,
      ],
      trailingActions: trailing,
    );
    return AppBar(
      automaticallyImplyLeading: false,
      titleSpacing: 0,
      backgroundColor: AppColors.canvas(Brightness.dark),
      foregroundColor: AppColors.ink(Brightness.dark),
      elevation: 0,
      systemOverlayStyle: _historyOpen
          ? _statusBarOver(context.appSurface)
          : null,
      flexibleSpace: Theme(
        data: dark,
        // Text without a style of its own, as the model row's app name with
        // no chat model set up, in the dark theme's ink, as Chat's is in the
        // app's: the app's own ink is dark in the light appearance.
        child: DefaultTextStyle.merge(
          style: dark.textTheme.bodyMedium,
          child: OverflowBox(
            alignment: Alignment.topCenter,
            maxHeight: double.infinity,
            child: SafeArea(child: header),
          ),
        ),
      ),
      bottom: header.toolbarBottom,
    );
  }

  Widget _build(BuildContext context, double barWidth) {
    final l10n = AppLocalizations.of(context);
    final st = ref.watch(callProvider);
    final textSize = ref.watch(uiTextSizeProvider);

    // Transcript = recorded turns + the live partial user transcript (shown as
    // a pending bubble only while still listening/transcribing; once sent, the
    // real user turn is already in state.turns).
    final showPending =
        st.phase == CallPhase.listening || st.phase == CallPhase.transcribing;
    final List<CallTurn> transcript = List.of(st.turns);
    if (showPending && st.partialTranscript.isNotEmpty) {
      transcript.add(
        CallTurn(
          id: 'pending_partial',
          role: Role.user,
          text: st.partialTranscript,
          streaming: true,
        ),
      );
    }

    // Tips sit in the TRANSCRIPT, at the end, where the learner's own reply is
    // about to appear — that is where they are looking, and it is the reply
    // they are being helped with. As a strip above the circle they were far
    // from the conversation and cost the transcript a band of its height.
    //
    // Shown while it is still the learner's turn: listening, muted, or
    // transcribing. Not while the model is speaking — they cannot act on them
    // yet, and they would compete with the voice.
    //
    // Free talk has no tips: none show, and its bar has no Tips button.
    final freeTalk = callIsFreeTalk(st, ref.watch(callLevelProvider));
    final tutor = !freeTalk;
    // Free talk talks only with a model chosen for it (owner, 2026-11-26):
    // with none it says so, as Chat's empty chat does where its conversation
    // goes ([_FreeTalkNoModel]), or, under a conversation opened from
    // History, on the error line; the call doesn't start meanwhile.
    final needsModel =
        freeTalk &&
        ref.watch(callFreeTalkOptionsProvider.select((o) => o.modelRef)) ==
            null;
    final anyChatModel = needsModel ? _anyChatModel(ref) : null;
    final showHints =
        tutor &&
        st.hints.isNotEmpty &&
        (st.phase == CallPhase.listening ||
            st.phase == CallPhase.transcribing ||
            st.muted) &&
        ref.watch(callHintsProvider);

    // Back to Tools only on a Call page pushed over the hub (Call off the bar).
    final showBack = isPushedToolPage(context);
    final title = callLanguageLabel(l10n, st.language);
    final titleStyle = TextStyle(
      color: AppColors.ink(Brightness.dark),
      fontSize: AppTypography.scaled(context, 1.25),
      fontWeight: FontWeight.w600,
    );
    // The bar's room: the AppBar lays its buttons out inside the cutout and a
    // side navigation bar, so they are not the bar's (owner, 2026-11-11,
    // CALL-39.8).
    final insets = MediaQuery.paddingOf(context);
    final room = barWidth - insets.left - insets.right;
    final leading = showBack ? 3 : 2;
    // Every button keeps a 48 px target that overlaps no other. Where the bar
    // is too narrow for them 4 px apart (the page from Tools under 320 px),
    // the gaps close to 2 px, and where even that is too wide, New and Tips
    // move to the title row, under the first and last buttons, the title
    // between them, as Chat's and Draw's inner pair does (owner, 2026-11-11,
    // CALL-37).
    double clusters(double gap) =>
        topBarLeadingWidth(leading, gap: gap) + topBarLeadingWidth(3, gap: gap);
    final innerMoved = room < clusters(kTopBarMinimumGap);
    final gap = innerMoved || room >= clusters(kTopBarItemGap)
        ? kTopBarItemGap
        : kTopBarMinimumGap;
    // Tips, Search and Outline on the right. Where the buttons fill the bar
    // (the page from Tools on a 320 px phone), the title takes a row of its
    // own rather than vanish (CALL-36 line 3; choice of the coordinator).
    // Free talk has its own bar ([_freeTalkBar]), without Tips.
    final titleInBar =
        !innerMoved && topBarTitleFits(room, leading: leading, trailing: 3);
    final newButton = TopBarIconButton(
      tooltip: l10n.callNewSession,
      icon: Icon(AppIcons.newChat, color: AppColors.ink(Brightness.dark)),
      onPressed: () => ref.read(callProvider.notifier).newSession(),
    );
    // Reply hints on/off, in the bar rather than buried in the options
    // sheet: it is the one setting you want to reach mid-call, either because
    // you are stuck now or because the suggestions are in your way. The
    // lit/dimmed bulb says which state you are in without a label taking up
    // the bar.
    final tipsButton = Builder(
      builder: (context) {
        final on = ref.watch(callHintsProvider);
        return TopBarIconButton(
          // Names the ACTION, not the state: a tooltip is read while deciding
          // whether to tap, so "Hide tips" answers the question being asked
          // where "Tips are on" only restates the icon.
          tooltip: on ? l10n.callHintsHide : l10n.callHintsShow,
          icon: Icon(
            on ? Icons.lightbulb : Icons.lightbulb_outline,
            color: on
                ? AppColors.ink(Brightness.dark)
                : AppColors.ink(Brightness.dark).withValues(alpha: 0.35),
          ),
          onPressed: () {
            ref.read(callHintsProvider.notifier).set(!on);
            if (!on) ref.read(callProvider.notifier).requestHints();
          },
        );
      },
    );

    final searchButton = FollowingListSearchButton(
      controller: _listCtl,
      enabled: transcript.isNotEmpty,
      color: AppColors.ink(Brightness.dark),
      activeColor: AppColors.accent(Brightness.dark),
    );
    final outlineButton = TopBarIconButton(
      tooltip: l10n.chatOutline,
      icon: Icon(
        AppIcons.outline,
        color: transcript.any(_isOutlined)
            ? AppColors.ink(Brightness.dark)
            : AppColors.ink(Brightness.dark).withValues(alpha: 0.4),
      ),
      onPressed: _listCtl.showOutline,
    );

    return Scaffold(
      backgroundColor: AppColors.canvas(Brightness.dark),
      drawer: const _CallHistoryDrawer(),
      onDrawerChanged: (open) => setState(() => _historyOpen = open),
      // On a pushed page the left edge swipes back, and where Android takes
      // the edge for its Back gesture Back wins; History opens from its
      // button there.
      drawerEnableOpenDragGesture: !showBack && historyDrawerEdgeDrag(context),
      appBar: freeTalk
          ? _freeTalkBar(
              context,
              barWidth: barWidth,
              showBack: showBack,
              newButton: newButton,
              trailing: [searchButton, outlineButton],
            )
          : AppBar(
              centerTitle: true,
              backgroundColor: AppColors.canvas(Brightness.dark),
              foregroundColor: AppColors.ink(Brightness.dark),
              elevation: 0,
              // The bar's own style (light icons, from its dark background) holds
              // while it shows; the open drawer covers it and takes the drawer's.
              systemOverlayStyle: _historyOpen
                  ? _statusBarOver(context.appSurface)
                  : null,
              // Left cluster: [Back to Tools], History, New — the same shape and the
              // same order chat and draw use, so the two actions that manage
              // conversations sit together instead of at opposite ends of the bar.
              //
              // History was previously the AppBar's own drawer hamburger, which
              // Flutter only draws when `leading` is null: entering Call from the
              // Tools hub set a back button there and the history button vanished
              // outright. It is now an explicit sibling, so both are always present.
              leadingWidth: toolBarLeadingWidth(
                innerMoved ? leading - 1 : leading,
                gap: gap,
              ),
              titleSpacing: 0,
              leading: Builder(
                builder: (context) => ToolBarLeading(
                  gap: gap,
                  children: [
                    if (showBack) const ToolBackButton(),
                    TopBarIconButton(
                      tooltip: l10n.chatHistory,
                      icon: Icon(
                        AppIcons.history,
                        color: AppColors.ink(Brightness.dark),
                      ),
                      onPressed: () => Scaffold.of(context).openDrawer(),
                    ),
                    if (!innerMoved) newButton,
                  ],
                ),
              ),
              // A word wider than its room is drawn smaller, as History's lines are
              // (REG-234.2, CALL-36.2).
              title: titleInBar
                  ? TopBarTitle(Text(title, style: titleStyle))
                  : null,
              bottom: titleInBar
                  ? null
                  : TopBarTitleRow(
                      text: title,
                      style: titleStyle,
                      height: TopBarTitleRow.heightFor(
                        context,
                        title,
                        titleStyle,
                        buttons: innerMoved,
                      ),
                      leading: innerMoved ? newButton : null,
                      trailing: innerMoved ? tipsButton : null,
                    ),
              actions: [
                TopBarCluster.actions(
                  gap: gap,
                  children: [
                    if (!innerMoved) tipsButton,
                    searchButton,
                    outlineButton,
                  ],
                ),
              ],
            ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // The error line: the call's own, or, under a Free talk
            // conversation with no model to go on with, what Free talk's
            // empty call says (with no chat model at all, its notice's
            // sentence, whose Settings → Providers & models opens that page).
            final error =
                st.error ??
                (needsModel &&
                        transcript.isNotEmpty &&
                        !st.active &&
                        anyChatModel != null
                    ? anyChatModel
                          ? l10n.toolErrorNoModel
                          : l10n.callErrorNoModelFreeTalk
                    : null);
            final controlNames = [
              [l10n.callEnd],
              [l10n.callMute, l10n.callUnmute],
              [l10n.actionRedo],
              [l10n.chatOptions],
            ];
            final fit = _callBodyFit(
              context,
              constraints.biggest,
              topics: st.topics,
              controls: controlNames,
              error: error == null
                  ? 0
                  : _CallError.heightFor(context, error, constraints.maxWidth),
            );
            // Things to talk about, offered while the greeting plays. Tapping
            // one cuts the greeting short and starts that conversation;
            // ignoring them and just talking is equally fine, and they clear
            // themselves the moment either happens.
            Widget topicPills({required bool inList}) => _TopicPills(
              topics: st.topics,
              onPick: (t) => ref.read(callProvider.notifier).pickTopic(t),
              inList: inList,
            );
            final items = [
              ...transcript,
              if (fit.topicsInList) _topicsSentinel,
              if (showHints) _hintsSentinel,
            ];
            // The latest words: the last turn's, while nothing comes after it.
            final latest = identical(items.lastOrNull, transcript.lastOrNull)
                ? transcript.lastOrNull
                : null;
            // An empty paused call is the new session a Language change keeps
            // paused after a hide: the tap starts it with its greeting, as it
            // starts an idle one (owner, 2026-11-12, IMP-13 A).
            final conversation = transcript.isEmpty && !fit.topicsInList
                ? (needsModel
                      ? (anyChatModel == null
                            ? const SizedBox.shrink()
                            : _FreeTalkNoModel(anyChatModel: anyChatModel))
                      : (st.phase == CallPhase.idle ||
                                st.phase == CallPhase.paused) &&
                            !st.starting &&
                            st.error == null
                      ? _EmptyCallHint(language: st.language)
                      : const SizedBox.shrink())
                : Padding(
                    // Beside the circle, 8 px from it.
                    padding: EdgeInsets.only(
                      left: AppSpacing.lg,
                      right: fit.circleBeside ? AppSpacing.sm : AppSpacing.lg,
                    ),
                    child: FollowingListView<CallTurn>(
                      controller: _listCtl,
                      items: items,
                      // Another call opened from History is another
                      // conversation: the list follows its latest words
                      // again, whatever the reader did in the last one.
                      conversationId: ref
                          .read(callProvider.notifier)
                          .currentSessionId,
                      latestWords: (
                        key: _latestWordsKey,
                        line: _callLine(context),
                      ),
                      idOf: (t) => t.id,
                      rowVersionOf: (t) => (
                        st.language,
                        identical(t, _hintsSentinel) ? st.hints : null,
                        identical(t, _topicsSentinel) ? st.topics : null,
                        identical(t, latest),
                        st.approvalTurnId == t.id ? st.approval : null,
                      ),
                      // What you said are the landmarks, as your
                      // prompts are in Chat.
                      outlineOf: (t) => _isOutlined(t) ? t.text : null,
                      searchCountOf: (t, query) =>
                          plainSearchCount(CallBubble.shownText(t), query),
                      // The search bar and Scroll to latest message
                      // sit on the call's dark canvas in every
                      // appearance, as its texts do (REG-175).
                      controlsTheme: AppTheme.dark(
                        themeSize: textSize,
                        font: ref.watch(appFontProvider),
                      ),
                      // What you said, and a reply's first line, draw 8 px
                      // down their row, the line of a hidden reply 16; the
                      // hints and the topics from its top (REG-312.6 A).
                      leadingMarginOf: (t) =>
                          identical(t, _hintsSentinel) ||
                              identical(t, _topicsSentinel)
                          ? 0
                          : t.role != Role.user && t.hidden
                          ? AppSpacing.md
                          : AppSpacing.sm,
                      itemBuilder: (context, t, flash) =>
                          identical(t, _hintsSentinel)
                          ? _HintStrip(hints: st.hints)
                          : identical(t, _topicsSentinel)
                          ? topicPills(inList: true)
                          : CallBubble(
                              turn: t,
                              flash: flash,
                              language: st.language,
                              wordsKey: identical(t, latest)
                                  ? _latestWordsKey
                                  : null,
                              approval: st.approvalTurnId == t.id
                                  ? st.approval
                                  : null,
                            ),
                    ),
                  );
            // Idle continues the displayed conversation; New is the fresh
            // start. Speaking/thinking interrupts, and paused resumes.
            final circle = Padding(
              padding: EdgeInsets.only(bottom: fit.circleGap),
              child: AnimatedScale(
                scale: st.phase == CallPhase.speaking ? 1.15 : 1.0,
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeInOut,
                child: Semantics(
                  button: true,
                  enabled:
                      !st.starting &&
                      (st.phase != CallPhase.listening &&
                              st.phase != CallPhase.transcribing ||
                          st.muted),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    overlayColor: _callOverlay,
                    onTap:
                        st.starting ||
                            ((st.phase == CallPhase.listening ||
                                    st.phase == CallPhase.transcribing) &&
                                !st.muted)
                        ? null
                        : _startOrToggle,
                    child: Tooltip(
                      message: switch (st.phase) {
                        CallPhase.idle =>
                          ref
                                  .read(callProvider.notifier)
                                  .willContinueConversation
                              ? l10n.callTapToContinue
                              : l10n.callTapToStart,
                        CallPhase.speaking ||
                        CallPhase.thinking => l10n.callTapToInterrupt,
                        CallPhase.paused => l10n.callTapToResume,
                        // Unmuted, the circle is the live voice input: named
                        // as the dictation mic is, not unnamed.
                        CallPhase.listening || CallPhase.transcribing =>
                          st.muted
                              ? l10n.callTapToUnmute
                              : st.warmingUp
                              ? l10n.voiceWarmingUp
                              : l10n.settingsVoiceVoiceInput,
                      },
                      // Only the circle follows the mic level (CALL-49
                      // line 3).
                      child: Consumer(
                        builder: (context, ref, _) => _PhaseIndicator(
                          phase: st.phase,
                          level: ref.watch(callSoundLevelProvider),
                          muted: st.muted,
                          warming: st.warmingUp,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            // Controls: End | Mic-mute | Redo | Options.
            final controls = [
              // End the call — a red hang-up button. Saves the current
              // conversation to history and stays idle.
              _ControlTile(
                icon: Icons.call_end,
                tooltip: l10n.callEnd,
                color: AppColors.systemRed,
                captioned: fit.captions,
                onTap: (st.active || st.turns.isNotEmpty)
                    ? () => ref.read(callProvider.notifier).endCall()
                    : null,
              ),
              // Mic mute toggle: stops sending voice. Distinct from the big
              // central input mic — this is a small mic/mic_off toggle.
              // Muted shows mic_off.
              _ControlTile(
                icon: st.muted ? Icons.mic_off : Icons.mic_none,
                tooltip: st.muted ? l10n.callUnmute : l10n.callMute,
                hint: l10n.callMuteHint,
                color: st.muted ? AppColors.systemRed : null,
                captioned: fit.captions,
                onTap: st.active
                    ? () => ref.read(callProvider.notifier).togglePause()
                    : null,
              ),
              // Redo: strike ONLY the most-recent exchange (item 2).
              _ControlTile(
                icon: Icons.replay,
                tooltip: l10n.actionRedo,
                captioned: fit.captions,
                onTap: ref.read(callProvider.notifier).canRedoLastTurn
                    ? () => ref.read(callProvider.notifier).cancelLastExchange()
                    : null,
              ),
              // One consolidated Options panel: Language / Voice / Speed /
              // Level in tabs (item 6).
              _ControlTile(
                icon: Icons.tune,
                tooltip: l10n.chatOptions,
                captioned: fit.captions,
                onTap: () => _openOptions(st.language),
              ),
            ];
            // Captioned, each tile as wide as its widest caption, evenly
            // spaced and centred on the circle ([_captionedControlsRow]), or
            // wrapping to a second centred line where one row has no room;
            // without captions one row, their gaps closing when 24 px would
            // wrap them.
            final widths = [
              for (final names in controlNames)
                _ControlTile.captionedSize(context, names).width,
            ];
            final row = fit.captions
                ? _captionedControlsRow(
                    widths,
                    constraints.maxWidth - _controlsPadding.horizontal,
                  )
                : null;
            // One row in the Wrap where [row] fits, else the tiles themselves,
            // wrapping.
            final controlRow = Wrap(
              alignment: WrapAlignment.center,
              spacing: fit.controlSpacing,
              runSpacing: _controlRunSpacing,
              children: row == null
                  ? controls
                  : [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(width: row.start),
                          for (final (i, tile) in controls.indexed) ...[
                            if (i > 0) SizedBox(width: row.gaps[i - 1]),
                            SizedBox(width: widths[i], child: tile),
                          ],
                          SizedBox(width: row.end),
                        ],
                      ),
                    ],
            );
            // Full width, so the circle and the control row are centred on the
            // screen. A Column is only as wide as its widest child: when the
            // transcript slot is empty (a call starting, or after an error)
            // that was the control row, and the whole stack sat against the
            // left edge. A SizedBox rather than stretching the children, which
            // would widen the circle's tap target to the full screen.
            return SizedBox(
              width: double.infinity,
              child: Column(
                children: [
                  // Beside the conversation, in the shortest windows, the
                  // circle is drawn no taller than the strip. The row is
                  // there in every window, so the transcript keeps its state
                  // when the circle moves.
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: conversation),
                        if (fit.circleBeside)
                          Padding(
                            padding: const EdgeInsets.only(
                              right: AppSpacing.lg,
                            ),
                            child: Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: circle,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  // As tall as the error, or as the fit leaves it, the rest
                  // a scroll in its row (UNC-172).
                  if (error != null)
                    SizedBox(
                      height: fit.errorHeight,
                      child: SingleChildScrollView(
                        child: _CallError(
                          error: error,
                          // As the Options button opens them, and the
                          // notice's link (CALL-51).
                          onOpenModels: () => _openOptions(st.language),
                          // A start warning's page, as its notice opens it.
                          onOpenPage: (route) => openNoticeLink(context, route),
                        ),
                      ),
                    ),
                  if (st.topics.isNotEmpty && !fit.topicsInList)
                    topicPills(inList: false),
                  if (!fit.circleBeside) circle,
                  Padding(padding: fit.controlsPadding, child: controlRow),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The status bar's style over [background]: dark icons on a light colour,
/// light on a dark one, as an [AppBar] of that colour asks for (its status bar
/// stays transparent).
SystemUiOverlayStyle _statusBarOver(Color background) {
  final style =
      ThemeData.estimateBrightnessForColor(background) == Brightness.dark
      ? SystemUiOverlayStyle.light
      : SystemUiOverlayStyle.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarBrightness: style.statusBarBrightness,
    statusBarIconBrightness: style.statusBarIconBrightness,
    systemStatusBarContrastEnforced: style.systemStatusBarContrastEnforced,
  );
}

/// Free talk's model row: Chat's ([ChatModelBar]) on the model chosen for
/// Free talk, the only one it talks with (owner, 2026-11-26). With none it
/// picks none: it reads Select model, and a model picked there is Free
/// talk's ([CallFreeTalkOptionsNotifier.setModel]).
class _FreeTalkModelBar extends ConsumerWidget {
  const _FreeTalkModelBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) => ChatModelBar(
    modelRef: ref.watch(callFreeTalkOptionsProvider.select((o) => o.modelRef)),
    onSelected: ref.read(callFreeTalkOptionsProvider.notifier).setModel,
    picksDefault: false,
    // The bar is dark; Select model follows the app's appearance, as the
    // bar's other sheets and Call's Options do (owner, 2026-11-25,
    // CALL-53.3 A).
    pickerInAppTheme: true,
  );
}

/// Whether a chat model is set up ([isChatModel]), as Chat's model row finds
/// one; null while the model list loads.
bool? _anyChatModel(WidgetRef ref) => ref.watch(
  providersControllerProvider.select(
    (list) => list.value?.models.any(isChatModel),
  ),
);

/// Free talk's option row: Chat's ([ChatOptionsBar]) on Free talk's options.
/// A call shows no reasoning, so Show reasoning isn't offered, and there is
/// no chat to improve an agent from.
class _FreeTalkOptionsBar extends ConsumerWidget {
  const _FreeTalkOptionsBar({required this.compact});
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final options = ref.watch(callFreeTalkOptionsProvider);
    // The agents and their skills, so the bar follows an edit made elsewhere.
    ref.watch(agentsProvider);
    ref.watch(agentLibraryProvider);
    final ctl = ref.read(callFreeTalkOptionsProvider.notifier);
    return ChatOptionsBar(
      options: options,
      activeAgent: ctl.activeAgent,
      agentOverridden: ctl.agentOverridden,
      onAgent: ctl.setAgent,
      onSkill: ctl.setSkill,
      onResetSkills: ctl.resetSkills,
      onMcpServer: ctl.setMcpServer,
      onKeepContext: ctl.setKeepContext,
      onReasoningEffort: ctl.setReasoningEffort,
      onTemperature: ctl.setTemperature,
      onWebEnabled: ctl.setWebEnabled,
      onResetToAgent: ctl.resetToAgent,
      compact: compact,
      focusName: 'Call options',
      // One set of options for every Free talk call (FREE-1 A), so a skill
      // turned on here stays on for the next (owner, 2026-11-25, CHAT-54.2
      // A).
      skillsHint: AppLocalizations.of(context).chatSkillsHintFreeTalk,
    );
  }
}

/// Call's error under the conversation, centred (owner, 2026-11-24), its
/// lines as even as its words let them be (owner, 2026-11-24, CALL-52 line
/// 3 A): the icon on the wrapped error's first line,
/// the text beside it, at the status rows' 16 px so it is no taller than
/// that line (DESIGN.md §4's status icon rule, CALL-32.8). Its "Options →
/// Models", where it names them, is underlined and opens them, as the
/// notification centre's copy of it does (owner, 2026-11-24); so are a
/// start warning's "Download a free on-device model" and "Settings → Voice
/// & speech", which open their pages (CALL-52 line 2), and Free talk's
/// "Settings → Providers & models" (owner, 2026-11-25, REG-312.1 A).
class _CallError extends StatelessWidget {
  const _CallError({
    required this.error,
    required this.onOpenModels,
    required this.onOpenPage,
  });

  final String error;

  /// Opens the Options sheet on its Models tab.
  final VoidCallback onOpenModels;

  /// Opens the page a start warning's link names ([_links]).
  final void Function(String route) onOpenPage;

  /// The places Call's errors link to.
  static final _links = [
    NotificationAction.callModels.location,
    NotificationAction.speechModels.location,
    NotificationAction.voiceSettings.location,
    // Free talk with no model at all (owner, 2026-11-25, REG-312.1 A).
    NotificationAction.providers.location,
  ];

  static const _padding = EdgeInsets.only(
    left: AppSpacing.xl,
    right: AppSpacing.xl,
    bottom: AppSpacing.sm,
  );
  static const _iconSize = 16.0;

  static TextStyle? _style(BuildContext context) => Theme.of(
    context,
  ).textTheme.bodyMedium?.copyWith(color: AppColors.ink(Brightness.dark));

  /// The phrase as the centre draws its links: the accent's ink, semibold.
  static final _linkStyle = TextStyle(
    color: AppColors.accentText(Brightness.dark),
    fontWeight: FontWeight.w600,
  );

  /// [error]'s link, in the language it was raised in: its "Options →
  /// Models", or a start warning's page, or null where it names none.
  static NoticeLink? _link(String error) => remedyLinkIn(error, _links);

  /// The text's widest room in a body [width] wide.
  static double _textWidth(double width) =>
      math.max(0.0, width - _padding.horizontal - _iconSize - AppSpacing.sm);

  /// [error] laid out at most [maxWidth] wide, as it draws: its size, its
  /// number of lines and whether its link is on one of them.
  static ({Size size, int lines, bool linkOnOneLine}) _measure(
    BuildContext context,
    String error,
    double maxWidth,
  ) => LinkedText.measure(
    context,
    error,
    link: _link(error)?.range,
    style: _style(context),
    linkStyle: _linkStyle,
    maxWidth: maxWidth,
  );

  /// The height [error] takes whole in a body [width] wide, which the body's
  /// fit counts before the conversation's (UNC-172).
  static double heightFor(BuildContext context, String error, double width) {
    final room = _textWidth(width);
    final text = _measure(context, error, _balanced(context, error, room));
    return math.max(text.size.height, _iconSize) + _padding.vertical;
  }

  /// The last [_balanced] answer: the screen rebuilds often, the error
  /// rarely changes. Forgotten when the system's fonts change, as
  /// [LinkedText] lays its text out again then.
  static (Object, double)? _lastBalanced;
  static bool _watchingFonts = false;

  /// The narrowest width, at most [room], that lays [error] out in as many
  /// lines as [room] does: its lines as even as its words let them be, not
  /// a full line over a lone word (owner, 2026-11-24, CALL-52 line 3 A).
  /// Where [room] keeps its link whole on a line, so does the width (owner,
  /// 2026-11-29, REMEDY-ONE-LINE B): a narrower one with as many lines may
  /// split the phrase, “Download a free / on-device model” at 320 px.
  /// [heightFor] counts the error at this width, as it draws.
  static double _balanced(BuildContext context, String error, double room) {
    final key = (
      error,
      room,
      DefaultTextStyle.of(context).style.merge(_style(context)),
      MediaQuery.textScalerOf(context),
      MediaQuery.boldTextOf(context),
      Localizations.maybeLocaleOf(context),
      Directionality.of(context),
    );
    if (!_watchingFonts) {
      PaintingBinding.instance.systemFonts.addListener(
        () => _lastBalanced = null,
      );
      _watchingFonts = true;
    }
    if (_lastBalanced case (final k, final width) when k == key) return width;
    final (:lines, :linkOnOneLine, size: _) = _measure(context, error, room);
    var fits = room;
    var short = 0.0;
    if (lines > 1) {
      while (fits - short > 1) {
        final mid = (fits + short) / 2;
        final at = _measure(context, error, mid);
        if (at.lines <= lines && (at.linkOnOneLine || !linkOnOneLine)) {
          fits = mid;
        } else {
          short = mid;
        }
      }
    }
    _lastBalanced = (key, fits);
    return fits;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _build(
      context,
      _balanced(context, error, _textWidth(constraints.maxWidth)),
    ),
  );

  Widget _build(BuildContext context, double textWidth) {
    final l10n = AppLocalizations.of(context);
    final style = _style(context);
    final link = _link(error);
    return Padding(
      padding: _padding,
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FirstLineIcon(
              AppIcons.statusError,
              style: style,
              size: _iconSize,
              color: AppColors.error(Brightness.dark),
            ),
            const SizedBox(width: AppSpacing.sm),
            // As wide as its longest line, so the two are centred together;
            // each line starts beside the icon, as the first does, and the
            // balanced lines keep the block even.
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: textWidth),
              child: DefaultTextStyle.merge(
                textWidthBasis: TextWidthBasis.longestLine,
                child: LinkedText(
                  error,
                  style: style,
                  link: link?.range,
                  onLinkTap: switch (link?.route) {
                    null => null,
                    final route
                        when route == NotificationAction.callModels.location =>
                      onOpenModels,
                    final route => () => onOpenPage(route),
                  },
                  linkSemanticsLabel: link == null
                      ? null
                      : l10n.notificationsLinkSemantics(
                          link.range.textInside(error),
                          link.route == NotificationAction.callModels.location
                              ? l10n.chatOptions
                              : noticePageName(l10n, link.route),
                        ),
                  linkStyle: _linkStyle,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// History drawer listing saved call sessions (newest first). Tapping one
/// loads it into the screen; the trash icon deletes it. Mirrors the chat/draw
/// history pattern.
class _CallHistoryDrawer extends ConsumerStatefulWidget {
  const _CallHistoryDrawer();

  @override
  ConsumerState<_CallHistoryDrawer> createState() => _CallHistoryDrawerState();
}

class _CallHistoryDrawerState extends ConsumerState<_CallHistoryDrawer> {
  /// Sessions currently shown. Held locally so a delete removes the row
  /// IMMEDIATELY (optimistic), rather than waiting on a re-query round-trip.
  /// Null = still loading.
  List<CallSessionInfo>? _sessions;
  String? _loadError;
  String _query = '';
  int _loadEpoch = 0;
  final _searchCtl = TextEditingController();

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // Fetch when the drawer opens (a fresh State is created each open), so a
    // just-ended call always appears.
    _load();
  }

  Future<void> _load() async {
    final epoch = ++_loadEpoch;
    try {
      final rows = await ref.read(callRepoProvider).searchSessions(_query);
      if (mounted && epoch == _loadEpoch) {
        setState(() {
          _sessions = rows;
          _loadError = null;
        });
      }
    } catch (error) {
      if (mounted && epoch == _loadEpoch) {
        setState(
          () => _loadError = describeError(
            AppLocalizations.of(context),
            error,
            context: ErrorContext.session,
          ),
        );
      }
    }
  }

  String? get _currentSessionId =>
      ref.read(callProvider.notifier).currentSessionId;

  Future<void> _rename(CallSessionInfo s) async {
    final title = await showRenameDialog(context, current: s.title);
    if (title == null) return;
    await ref.read(callProvider.notifier).renameSession(s.id, title);
    await _load();
  }

  /// The open Undo window and its delete are registered, so no backup starts
  /// while the call may still go.
  Future<void> _delete(String id) =>
      ActivityRegistry.instance.run(Activity.undo, () => _deleteWithUndo(id));

  Future<void> _deleteWithUndo(String id) async {
    final call = ref.read(callProvider.notifier);
    final wasOpen = call.currentSessionId == id;
    final l10n = AppLocalizations.of(context);
    final notices = ref.read(notificationServiceProvider.notifier);
    try {
      await call.detachSessionForDeletion(id);
    } catch (error) {
      call.cancelSessionDeletion(id);
      final notice = describeErrorNotice(
        l10n,
        error,
        context: ErrorContext.session,
      );
      AppLog.error('call', notice.message, error);
      notices.push(
        notice.message,
        summary: notice.summary,
        level: NotificationLevel.error,
      );
      return;
    }
    final replacement = call.detachedReplacement;
    notices.hideToast();
    final toast = notices.flashUndo(
      l10n.historyItemDeleted,
      onUndo: () async {
        call.cancelSessionDeletion(id);
        if (wasOpen && call.canRestoreDetached(replacement)) {
          try {
            await call.loadSession(id);
          } catch (error, stack) {
            final notice = describeErrorNotice(
              l10n,
              error,
              context: ErrorContext.session,
            );
            AppLog.error('call', notice.message, error, stack);
            notices.push(
              notice.message,
              summary: notice.summary,
              level: NotificationLevel.error,
            );
          }
        }
      },
    );
    if (await toast.closed == ToastDismissReason.action) return;
    try {
      await ActivityRegistry.instance.run(
        Activity.undo,
        () => call.deleteSession(id),
        automatic: true,
      );
    } catch (error) {
      call.cancelSessionDeletion(id);
      final message = l10n.removalHistoryFailed;
      AppLog.error('call', message, error);
      notices.push(message, level: NotificationLevel.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pendingDeletions = ref.watch(callPendingDeletionIdsProvider);
    ref.listen(callPendingDeletionIdsProvider, (previous, next) {
      if (previous?.any((id) => !next.contains(id)) ?? false) {
        // This can be a different drawer from the one that started deletion.
        // Re-query on settlement: Undo restores the row; success removes it.
        // Keep the last visible list until the query settles; a committed
        // deletion must not briefly reappear when its pending id goes away.
        setState(() {
          _sessions = _sessions
              ?.where((session) => !previous!.contains(session.id))
              .toList();
        });
        unawaited(_load());
      }
    });
    final l10n = AppLocalizations.of(context);
    // Chat and Draw both start a new one from their history drawer; Call did
    // not, so the only way to leave a reopened conversation was to find the
    // same action in the top bar behind the drawer you were already in.
    final newCall = IconButton(
      icon: Icon(AppIcons.newChat, color: context.appAccent),
      tooltip: l10n.callNewSession,
      onPressed: () {
        ref.read(callProvider.notifier).newSession();
        Navigator.of(context).pop();
      },
    );
    final search = HistorySearchField(
      controller: _searchCtl,
      onChanged: (query) {
        setState(() {
          _query = query.trim();
          _loadError = null;
        });
        unawaited(_load());
      },
    );
    Widget message(Widget child) => HistoryDrawerPage.message(
      title: l10n.callTitle,
      action: newCall,
      search: search,
      message: child,
    );
    final sessions = _sessions
        ?.where((row) => !pendingDeletions.contains(row.id))
        .toList();
    final Widget page;
    if (_loadError != null) {
      page = message(Text(_loadError!));
    } else if (sessions == null) {
      page = message(const CircularProgressIndicator());
    } else if (sessions.isEmpty) {
      // The page pads and centres it, as every History message (XC-50.15).
      page = message(
        Text(
          _query.isEmpty ? l10n.callEmpty : l10n.historyNoMatches,
          textAlign: TextAlign.center,
          style: AppTypography.body(
            context,
          ).copyWith(color: context.appSecondaryText),
        ),
      );
    } else {
      page = HistoryDrawerPage(
        title: l10n.callTitle,
        action: newCall,
        search: search,
        itemCount: sessions.length,
        itemBuilder: (context, i) => _row(context, sessions[i]),
      );
    }
    return Drawer(
      width: AppSpacing.historyDrawerWidth(MediaQuery.sizeOf(context).width),
      backgroundColor: context.appSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(
          right: Radius.circular(AppRadius.lg),
        ),
      ),
      child: SafeArea(child: page),
    );
  }

  /// The row of call [s], marked when it is the call open behind.
  Widget _row(BuildContext context, CallSessionInfo s) {
    final l10n = AppLocalizations.of(context);
    final isCurrent = _currentSessionId == s.id;
    // The buttons name the row they act on, as their tooltip and so their
    // spoken name (owner, 2026-11-11, XC-50.13).
    final title = s.title.isEmpty ? l10n.commonUntitled : s.title;
    void open() {
      if (!isCurrent) {
        ref.read(callProvider.notifier).loadSession(s.id);
      }
      Navigator.of(context).pop();
    }

    return Semantics(
      key: ValueKey('call-history-row:${s.id}'),
      selected: isCurrent,
      child: InkWell(
        onTap: open,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Container(
          decoration: isCurrent
              ? BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                )
              : null,
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Row(
            children: [
              IconButton(
                // A Free talk call has its own, whatever its language.
                icon: Icon(
                  s.freeTalk
                      ? AppIcons.callFreeTalk
                      : s.language == 'zh'
                      ? Icons.translate
                      : Icons.record_voice_over_outlined,
                  size: 18,
                ),
                color: context.appSecondaryText,
                visualDensity: VisualDensity.standard,
                tooltip: l10n.historyOpenNamed(title),
                onPressed: open,
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    HistoryDrawerPage.rowTitle(context, title),
                    const SizedBox(height: 2),
                    // Codes name the languages; an Auto-detect call is named
                    // as its title bar names it (REG-233.6).
                    HistoryDetailLine(partLines: true, onWash: isCurrent, [
                      if (s.language == kCallLanguageAuto)
                        l10n.callLanguageAuto
                      else
                        s.language.toUpperCase(),
                      _relTime(l10n, s.updatedAt),
                    ]),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(AppIcons.edit, size: 18),
                color: context.appSecondaryText,
                visualDensity: VisualDensity.standard,
                tooltip: l10n.historyRenameNamed(title),
                onPressed: () => _rename(s),
              ),
              IconButton(
                icon: const Icon(AppIcons.delete, size: 18),
                // Red, as every Delete, darker on the open row's highlight
                // (owner, 2026-11-19, MENU-2 A note and its answers).
                color: historyDeleteRed(context, onWash: isCurrent),
                visualDensity: VisualDensity.standard,
                tooltip: l10n.historyDeleteNamed(title),
                onPressed: () => _delete(s.id),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _relTime(AppLocalizations l10n, int ms) =>
      formatRelativeTime(l10n, DateTime.fromMillisecondsSinceEpoch(ms));
}

/// First-run hint shown before any turns exist.
class _EmptyCallHint extends StatelessWidget {
  const _EmptyCallHint({required this.language});
  final String language;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final line = l10n.callEmptyHint;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
        child: Text(
          line,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: AppColors.secondaryText(Brightness.dark),
            // The content size itself, not a multiple of it: this stands in
            // for the conversation that has not started, so it should read at
            // the size the turns replacing it will use.
            fontSize: AppTypography.scaled(context, 1.0),
            height: 1.5,
          ),
        ),
      ),
    );
  }
}

/// What an empty Free talk call with no model chosen for it says where the
/// conversation goes (owner, 2026-11-26: "show a message like what's in
/// chat"): Chat's no-model message, its look and its place, in Call's dark
/// colours. With chat models set up, to choose one in the top bar, whose
/// model row reads Select model; with none, Chat's own message and its
/// Providers & models button.
class _FreeTalkNoModel extends ConsumerWidget {
  const _FreeTalkNoModel({required this.anyChatModel});

  /// Whether a chat model is set up to choose from.
  final bool anyChatModel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = AppTheme.dark(
      themeSize: ref.watch(uiTextSizeProvider),
      font: ref.watch(appFontProvider),
    );
    final content = Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            AppIcons.settingsProviders,
            size: 32,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            anyChatModel ? l10n.toolErrorNoModel : l10n.chatNoProviderTitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge,
          ),
          if (!anyChatModel) ...[
            const SizedBox(height: AppSpacing.xs),
            SettingsPathText(
              l10n.chatNoProviderBody,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            const ModelSetupButton(),
          ],
        ],
      ),
    );
    // Taller than its room it scrolls, its foot first, so Providers &
    // models stays whole above the circle, as Chat's does above its message
    // box; where it fits it stays centred.
    return Theme(
      data: theme,
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          reverse: true,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(child: content),
          ),
        ),
      ),
    );
  }
}

/// A compact control square with an invisible 48px target and, when the page
/// has room, its name as a caption under it (CALL-31).
class _ControlTile extends StatefulWidget {
  const _ControlTile({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    required this.captioned,
    this.color,
    this.hint,
  });

  final IconData icon;

  /// The control's name: its caption, or its tooltip when it has none.
  /// Screen readers hear it either way.
  final String tooltip;
  final VoidCallback? onTap;
  final Color? color;

  /// Whether the name shows as a caption under the square.
  final bool captioned;

  /// What the control does, as a tooltip and for screen readers.
  final String? hint;

  /// [ControlHitTarget]'s target, the size of a tile without a caption.
  static const double target = 48;
  static const double _captionGap = 4;

  static TextStyle _captionStyle(BuildContext context) => TextStyle(
    fontSize: AppTypography.scaled(context, 1),
    fontWeight: FontWeight.w500,
  );

  /// The size of a captioned tile whose caption is the widest of [names].
  static Size captionedSize(BuildContext context, Iterable<String> names) {
    var width = target;
    var caption = 0.0;
    for (final name in names) {
      final size = _measureText(context, name, _captionStyle(context));
      if (size.width > width) width = size.width;
      if (size.height > caption) caption = size.height;
    }
    return Size(width, target + _captionGap + caption);
  }

  @override
  State<_ControlTile> createState() => _ControlTileState();
}

class _ControlTileState extends State<_ControlTile> {
  /// Whether a mouse is over the tile: its square, the target around it or
  /// its caption, all of which the tap answers.
  bool _hovered = false;

  /// Whether a press outside the square's target (on the caption) holds the
  /// tile down; a press on the square is its ink's own.
  bool _captionPressed = false;

  final _square = GlobalKey();

  /// The square's own ink: Call's focus and press tint. Its hover is the
  /// tile's ([_hovered]), drawn as the square's fill, so a pointer on the
  /// caption lights the square too.
  static final _ink = WidgetStateProperty.resolveWith<Color?>(
    (states) =>
        states.contains(WidgetState.pressed) ||
            states.contains(WidgetState.focused)
        ? _callOverlay.resolve(states)
        : Colors.transparent,
  );

  void _pressDown(TapDownDetails details) {
    final box = _square.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final local = box.globalToLocal(details.globalPosition);
    if (box.size.contains(local)) return;
    setState(() => _captionPressed = true);
  }

  void _pressEnd() {
    if (_captionPressed) setState(() => _captionPressed = false);
  }

  @override
  void didUpdateWidget(covariant _ControlTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A control turned off under a held caption press: the build that drops
    // its tap cancels the gesture, whose _pressEnd must not set state then
    // (REG-263 line 13). A disabled tile draws no press anyway.
    if (widget.onTap == null) _captionPressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap;
    final color = widget.color;
    final tooltip = widget.tooltip;
    final captioned = widget.captioned;
    final enabled = onTap != null;
    const iconSize = 24.0;
    const box = 40.0;
    // The name is a caption UNDER the button when there is room, and a tooltip
    // when there is not. The whole tile is the tap target, but the hover and
    // press highlight is drawn only on the rounded square, in its shape, and
    // never over the caption.
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.md),
      side: BorderSide(
        color: AppColors.secondaryText(Brightness.dark).withValues(alpha: 0.25),
      ),
    );
    final surface = AppColors.surface(Brightness.dark);
    final hint = widget.hint;
    final help = captioned
        ? hint
        : (hint == null ? tooltip : '$tooltip\n$hint');
    Widget tile = Opacity(
      opacity: enabled ? 1.0 : 0.4,
      // One stop per control: this node, with the name, the hint and the
      // tile's tap. The square's ink below gives no tap of its own, which
      // would be a second, nameless stop and the one a touch on the icon
      // finds; its keyboard focus joins this node, so a screen reader that
      // follows the keyboard (Narrator, VoiceOver on a Mac, TalkBack with a
      // keyboard) names the control Tab reached.
      child: Semantics(
        container: true,
        button: true,
        enabled: enabled,
        label: captioned ? null : tooltip,
        hint: hint,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            onTap: onTap,
            onTapDown: enabled ? _pressDown : null,
            onTapUp: enabled ? (_) => _pressEnd() : null,
            onTapCancel: enabled ? _pressEnd : null,
            behavior: HitTestBehavior.opaque,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ControlHitTarget(
                  key: _square,
                  minSize: const Size.square(_ControlTile.target),
                  child: Material(
                    color: switch ((enabled, _captionPressed, _hovered)) {
                      (false, _, _) || (true, false, false) => surface,
                      (true, true, _) => Color.alphaBlend(
                        _callOverlay.resolve(const {WidgetState.pressed})!,
                        surface,
                      ),
                      (true, false, true) => Color.alphaBlend(
                        _callOverlay.resolve(const {WidgetState.hovered})!,
                        surface,
                      ),
                    },
                    shape: shape,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onTap,
                      excludeFromSemantics: true,
                      customBorder: shape,
                      overlayColor: _ink,
                      child: SizedBox(
                        width: box,
                        height: box,
                        child: Icon(
                          widget.icon,
                          color: color ?? AppColors.ink(Brightness.dark),
                          size: iconSize,
                        ),
                      ),
                    ),
                  ),
                ),
                if (captioned) ...[
                  const SizedBox(height: _ControlTile._captionGap),
                  Text(
                    tooltip,
                    textAlign: TextAlign.center,
                    style: _ControlTile._captionStyle(context).copyWith(
                      color: (color ?? AppColors.secondaryText(Brightness.dark))
                          .withValues(alpha: enabled ? 0.9 : 0.5),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    if (help != null) {
      tile = Tooltip(message: help, excludeFromSemantics: true, child: tile);
    }
    return tile;
  }
}

/// A circular indicator reflecting the turn phase: a live equalizer while
/// listening, a spinner while transcribing/thinking, animated bars while the
/// model talks (tap to interrupt), and a mic when idle.
class _PhaseIndicator extends StatelessWidget {
  const _PhaseIndicator({
    required this.phase,
    this.level = 0,
    this.muted = false,
    this.warming = false,
  });
  final CallPhase phase;

  /// The recognizer is loading (after a paused call let it unload): the
  /// spinner Thinking shows stands in for the equalizer, under Warming up as
  /// in dictation (SPEECH-50.3 B).
  final bool warming;

  /// Live mic level (0..1) — drives the listening equalizer so it reacts to the
  /// user's actual voice (flat on silence) instead of dancing on a fixed timer.
  final double level;

  /// When muted, voice forwarding is off — freeze the equalizer so it doesn't keep
  /// dancing on the last captured level.
  final bool muted;

  /// The circle's diameter at every window and text size, so the transcript
  /// and the controls keep the room (owner, 2026-11-08, CALL-31); only beside
  /// a transcript strip shorter than this is it drawn at the strip's height
  /// (CALL-36 line 6).
  static const double size = 72;

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accent(Brightness.dark);
    final Widget inner;
    const iconSize = 24.0;
    switch (phase) {
      case CallPhase.listening:
      case CallPhase.transcribing:
        // Muted = voice forwarding off, so show a mic icon (not a dead equalizer). Live =
        // an equalizer reacting to the mic level; near-silent input barely moves.
        inner = muted
            ? Icon(Icons.mic_off, size: iconSize, color: accent)
            : warming
            // Read when focused, never announced by itself: the microphone
            // already records while it shows, so a screen reader speaking
            // it would be heard in the learner's first turn (owner,
            // 2026-11-30, CALL-59.2 A).
            ? Semantics(
                label: AppLocalizations.of(context).voiceWarmingUp,
                child: SizedBox(
                  width: size * (34 / 132),
                  height: size * (34 / 132),
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: accent,
                  ),
                ),
              )
            : EqualizerIcon(level: level.clamp(0.0, 1.0), color: accent);
      case CallPhase.thinking:
        inner = SizedBox(
          width: size * (34 / 132),
          height: size * (34 / 132),
          child: CircularProgressIndicator(strokeWidth: 3, color: accent),
        );
      case CallPhase.speaking:
        // The model is talking — a lively, self-driven dance.
        inner = EqualizerIcon(level: 0.7, color: accent);
      case CallPhase.paused:
        inner = Icon(Icons.mic_off, size: iconSize, color: accent);
      case CallPhase.idle:
        inner = Icon(AppIcons.mic, size: iconSize, color: accent);
    }
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: accent.withValues(alpha: 0.10),
        border: Border.all(color: accent.withValues(alpha: 0.30), width: 2),
      ),
      child: inner,
    );
  }
}

/// One call turn. User turns are a compact right-aligned chip; assistant
/// turns are full-width transcript text (matching the immersive view).
///
/// Visible for testing so the turn's buttons can be laid out on their own. The
/// whole screen starts timers, opens the database and drives the mic, none of
/// which a question about widths needs.
@visibleForTesting
class CallBubble extends StatelessWidget {
  const CallBubble({
    super.key,
    required this.turn,
    this.flash = false,
    this.language = 'en',
    this.wordsKey,
    this.approval,
  });
  final CallTurn turn;

  /// A tool call this Free talk reply waits on the user to allow: Chat's
  /// card, under what the reply has said so far.
  final PendingToolApproval? approval;
  final bool flash;

  /// The call's language (a code from [kCallLanguages]), passed to every
  /// read-aloud button under this turn. A chosen language reads the turn in
  /// that language, not a guess; Auto-detect ([kCallLanguageAuto]) pins none,
  /// so each read detects the language of its own text.
  final String language;

  /// The key of the turn's words, for the transcript to follow them rather
  /// than what comes after them (CALL-34).
  final Key? wordsKey;

  /// The text [turn]'s bubble shows: an ellipsis while a reply has none yet,
  /// nothing for a line the user hid (Search counts only what is shown).
  static String shownText(CallTurn turn) => turn.hidden
      ? ''
      : turn.text.isEmpty && turn.streaming
      ? '…'
      : turn.text;

  @override
  Widget build(BuildContext context) {
    final isUser = turn.role == Role.user;
    final theme = Theme.of(context);
    final text = shownText(turn);
    final cancelled = turn.cancelled;

    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Container(
              margin: const EdgeInsets.only(top: AppSpacing.sm),
              constraints: const BoxConstraints(maxWidth: 560),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: 10,
              ),
              decoration: BoxDecoration(
                color: AppColors.surface(
                  Brightness.dark,
                ).withValues(alpha: cancelled ? 0.5 : 1.0),
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              // Selectable: what you said is worth keeping — looking a word
              // up, pasting a sentence somewhere to study it later. A
              // transcript you cannot copy out of is a transcript you can only
              // read once.
              child: SelectableText.rich(
                searchMarkedSpan(context, text),
                key: wordsKey,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: AppColors.ink(
                    Brightness.dark,
                  ).withValues(alpha: cancelled ? 0.5 : 1.0),
                  height: 1.4,
                  decoration: cancelled ? TextDecoration.lineThrough : null,
                ),
                contextMenuBuilder: appTextContextMenu,
              ),
            ),
            // Scores (Pronunciation, Grammar), then the two replay buttons.
            //
            // All of it lives in ONE widget so a single measurement covers the
            // lot: the buttons take exactly the width of the score chips above
            // them, which is what keeps the block a single column. Rendered
            // separately they could only have agreed via a hardcoded width,
            // and that number was wrong the moment the font changed.
            //
            // Free talk checks nothing, so only Replay and Read show there.
            if (!cancelled) _ScoreFeedback(turn: turn, language: language),
            const SizedBox(height: AppSpacing.sm),
          ],
        ),
      );
    }

    if (turn.hidden) {
      return _CallHiddenLine(
        content: ReportedContent.callReply,
        onShow: (call) => call.setHidden(turn.id, false),
      );
    }

    // Hear the reply again. A spoken reply is gone the moment it ends, and a
    // learner who missed a word has no way back to it — the text is on screen
    // but the pronunciation is not. Not for a line Redo struck through.
    final complete = !turn.streaming && turn.text.isNotEmpty;
    final hearAgain = complete && !cancelled;
    // A line a model wrote can be reported, a struck one too, which stays in
    // the call and in History (REG-237.5); the canned greeting was written by
    // Buddy.
    final report = complete && turn.modelRef != null;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText.rich(
            searchMarkedSpan(context, text),
            key: wordsKey,
            style: theme.textTheme.bodyLarge?.copyWith(
              color: AppColors.ink(
                Brightness.dark,
              ).withValues(alpha: cancelled ? 0.4 : 1.0),
              height: 1.5,
              decoration: cancelled ? TextDecoration.lineThrough : null,
            ),
            contextMenuBuilder: appTextContextMenu,
          ),
          if (approval case final pending?) _CallApprovalCard(pending),
          if (hearAgain || report)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              // Report beside Hear again, or under it where the two don't
              // fit side by side, so Hear again keeps the whole row (owner,
              // 2026-11-11, CALL-36.6). The row is at least a target tall,
              // its buttons centred in it, so Hear again sits as far under
              // the greeting, which has no Report, as under a reply (owner,
              // 2026-11-12, CALL-40.1).
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: kMinInteractiveDimension,
                ),
                child: Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  runAlignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (hearAgain)
                      _SpeakTextButton(
                        text: turn.text,
                        label: AppLocalizations.of(context).callHearAgain,
                        language: language,
                      ),
                    if (report && hearAgain)
                      _CallReportButton(
                        content: ReportedContent.callReply,
                        modelRef: turn.modelRef,
                        onHide: (call) => call.setHidden(turn.id, true),
                      )
                    // Alone under a line Redo struck through, the flag's box
                    // starts at the line's edge, as Chat's first action does
                    // (owner, 2026-11-11, REG-247.4).
                    else if (report)
                      MessageActions(
                        edge: MessageActionsEdge.start,
                        children: [
                          _CallReportButton(
                            content: ReportedContent.callReply,
                            modelRef: turn.modelRef,
                            onHide: (call) => call.setHidden(turn.id, true),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Chat's tool approval card ([McpApprovalCard]) in a Free talk reply, on
/// Call's black canvas in every appearance.
class _CallApprovalCard extends ConsumerWidget {
  const _CallApprovalCard(this.pending);
  final PendingToolApproval pending;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final size = ref.watch(uiTextSizeProvider);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: Theme(
        data: AppTheme.dark(themeSize: size, font: ref.watch(appFontProvider)),
        child: McpApprovalCard(
          key: ObjectKey(pending),
          pending: pending,
          fontSize: size,
          word: McpApprovalWord.call,
        ),
      ),
    );
  }
}

/// Report (the flag) on Call's black canvas: beside a tutor line's Hear
/// again, alone under a line Redo struck through, and at the foot of a
/// turn's pronunciation or grammar feedback. Who wrote it, where its
/// provider takes reports, and Hide.
class _CallReportButton extends ConsumerWidget {
  const _CallReportButton({
    required this.content,
    required this.modelRef,
    required this.onHide,
  });
  final ReportedContent content;
  final String? modelRef;
  final void Function(CallController call) onHide;

  Future<void> _report(BuildContext context, WidgetRef ref) async {
    final hide = await showContentReportDialog(
      context,
      content: content,
      modelRef: modelRef,
    );
    if (!hide || !context.mounted) return;
    onHide(ref.read(callProvider.notifier));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => Theme(
    // On Call's black canvas in every appearance, like the pills beside it.
    data: AppTheme.dark(
      themeSize: ref.watch(uiTextSizeProvider),
      font: ref.watch(appFontProvider),
    ),
    child: MessageActionButton(
      icon: AppIcons.report,
      label: AppLocalizations.of(context).actionReport,
      // The dialog itself keeps the app's appearance.
      onPressed: () => _report(context, ref),
    ),
  );
}

/// Stands in for a tutor line, or a turn's pronunciation or grammar
/// feedback, the user hid, with Show.
class _CallHiddenLine extends ConsumerWidget {
  const _CallHiddenLine({required this.content, required this.onShow});
  final ReportedContent content;
  final void Function(CallController call) onShow;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Theme(
    data: AppTheme.dark(
      themeSize: ref.watch(uiTextSizeProvider),
      font: ref.watch(appFontProvider),
    ),
    child: Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: HiddenContentLine(
        content: content,
        onShow: () => onShow(ref.read(callProvider.notifier)),
      ),
    ),
  );
}

/// Speaks arbitrary text with the call's read-aloud voice.
///
/// Used twice, for two different jobs: replaying the tutor's reply, and reading
/// the learner's OWN sentence back correctly so they can compare it against
/// their recording.
class _SpeakTextButton extends ConsumerStatefulWidget {
  const _SpeakTextButton({
    required this.text,
    required this.label,
    required this.language,
  });
  final String text;
  final String label;

  /// The call's language, passed straight to [SpeechService.speakCall] so a
  /// replay speaks the language the learner selected. Auto-detect
  /// ([kCallLanguageAuto]) pins none: each read follows its own text.
  final String language;

  @override
  ConsumerState<_SpeakTextButton> createState() => _SpeakTextButtonState();
}

class _SpeakTextButtonState extends ConsumerState<_SpeakTextButton> {
  final _speechOwner = OperationOwner<StreamSubscription<TtsEvent>>(
    cancel: (subscription) => unawaited(subscription.cancel()),
  );
  bool _speaking = false;
  AppLifecycleListener? _playbackLifecycle;

  /// True between [CallController.beginLocalPlayback] and its matching
  /// [CallController.endLocalPlayback], so the mic is handed back exactly once
  /// — including from [dispose], where this button can vanish mid-playback.
  int? _micHold;

  @override
  void dispose() {
    _playbackLifecycle?.dispose();
    _speechOwner.supersede();
    _releaseMic();
    super.dispose();
  }

  /// Cached so navigation/disposal can release this button's microphone hold.
  CallController? _call;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _call = ref.read(callProvider.notifier);
    _playbackLifecycle ??= AppLifecycleListener(
      onHide: _cancelSpeech,
      onPause: _cancelSpeech,
    );
  }

  void _cancelSpeech() {
    _speechOwner.supersede();
    _releaseMic();
    if (mounted) setState(() => _speaking = false);
  }

  void _releaseMic() {
    final hold = _micHold;
    _micHold = null;
    if (hold != null) _call?.endLocalPlayback(hold);
  }

  Future<void> _toggle() async {
    if (_speaking) {
      _cancelSpeech();
      return;
    }
    final ticket = _speechOwner.supersede();
    final svc = ref.read(speechServiceProvider);
    // Auto-detect is no spoken language: read the text in the language it is
    // written in, as Chat's Read does, so Kokoro still reads an English turn.
    final language = widget.language == kCallLanguageAuto
        ? svc.detectReadAloudLanguage(widget.text)
        : widget.language;
    setState(() => _speaking = true);
    try {
      final available = await svc.ttsAvailability(language: language);
      if (!mounted || ticket.isStale) return;
      if (!available.isAvailable) {
        final l10n = AppLocalizations.of(context);
        if (available.remedy == SpeechRemedy.useCloudVoice) {
          // Kokoro reads English only: the same warning as Chat's Read, with
          // its way to a cloud voice, on every tap.
          final name = readAloudLanguageName(l10n, language);
          ref
              .read(notificationServiceProvider.notifier)
              .readAloudNeedsCloudVoice(
                l10n.voiceReadAloudEnglishOnly(name),
                summary: l10n.voiceReadAloudEnglishOnlyShort(name),
              );
        } else {
          final notice = speechRemedyNotice(
            l10n,
            capability: SpeechCapability.readAloud,
            remedy: available.remedy,
          );
          Report.errorContext(
            context,
            'call',
            notice.message,
            summary: notice.summary,
          );
        }
        _cancelSpeech();
        return;
      }
      final hold = await _call?.beginLocalPlayback();
      if (!mounted || ticket.isStale) {
        if (hold != null) _call?.endLocalPlayback(hold);
        return;
      }
      if (hold == null) {
        _cancelSpeech();
        return;
      }
      _micHold = hold;
      void finish() {
        if (!mounted || ticket.isStale) return;
        _speechOwner.release(ticket);
        _releaseMic();
        setState(() => _speaking = false);
      }

      void fail(Object error) {
        if (!mounted || ticket.isStale) return;
        final l10n = AppLocalizations.of(context);
        Report.errorContext(
          context,
          'call',
          l10n.callErrorReadAloudFailed(
            describeError(l10n, error, context: ErrorContext.tool),
          ),
          error: error,
        );
        _cancelSpeech();
      }

      // Kokoro skips a sentence in a script it can't pronounce and reads the
      // rest, so the warning leaves the read playing.
      void warnSkipped(SpeechScript script) {
        if (!mounted || ticket.isStale) return;
        final l10n = AppLocalizations.of(context);
        final name =
            scriptLanguageName(l10n, script) ?? l10n.voiceScriptThisLanguage;
        ref
            .read(notificationServiceProvider.notifier)
            .readAloudNeedsCloudVoice(
              l10n.voiceReadAloudEnglishOnly(name),
              summary: l10n.voiceReadAloudEnglishOnlyShort(name),
            );
      }

      // The voice left sentences out (their requests failed twice): one
      // warning once the read is done (owner, 2026-11-30, SPEECH-56 A).
      void warnSkippedSentences() {
        if (!mounted || ticket.isStale) return;
        ref
            .read(notificationServiceProvider.notifier)
            .readAloudSkipped(
              AppLocalizations.of(context).voiceReadAloudSkipped,
            );
      }

      final subscription = svc
          .speakCall(widget.text, localeId: language)
          .listen(
            (event) {
              switch (event) {
                case TtsError(:final message, :final cause):
                  fail(cause ?? StateError(message));
                case TtsUnsupportedScript(:final script):
                  warnSkipped(script);
                case TtsCompleted(:final skipped) when skipped > 0:
                  warnSkippedSentences();
                default:
                  break;
              }
            },
            onDone: finish,
            onError: fail,
          );
      _speechOwner.attach(ticket, subscription);
    } catch (error) {
      if (!mounted || ticket.isStale) return;
      final notice = describeErrorNotice(
        AppLocalizations.of(context),
        error,
        context: ErrorContext.tool,
      );
      Report.errorContext(
        context,
        'call',
        notice.message,
        summary: notice.summary,
        error: error,
      );
      _cancelSpeech();
    }
  }

  @override
  Widget build(BuildContext context) => ScreenOperationScope(
    cancelOnCover: false,
    onLeave: _cancelSpeech,
    child: _button(context),
  );

  Widget _button(BuildContext context) {
    final tutorBusy = ref.watch(
      callProvider.select(
        (s) => s.phase == CallPhase.thinking || s.phase == CallPhase.speaking,
      ),
    );
    final unavailable = tutorBusy && !_speaking;
    final colors = _PlaybackChipColors(
      context,
      stopping: _speaking,
      unavailable: unavailable,
    );
    final foreground = colors.foreground;
    return Semantics(
      button: true,
      enabled: !unavailable,
      child: Material(
        color: colors.fill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          side: BorderSide(color: colors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: unavailable ? null : _toggle,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          overlayColor: colors.overlay,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            // Centred, and sized by its parent: this button shares one chip's
            // width with Replay, so it must fill the half it is given rather than
            // set a width of its own.
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                IconTheme(
                  data: IconThemeData(color: foreground),
                  child: _speaking
                      ? LabeledStop.icon(context, size: 24)
                      : const Icon(AppIcons.readAloud, size: 24),
                ),
                const SizedBox(width: 4),
                // Matches _ReplayButton exactly (12px, w600): the two sit side by
                // side under a turn, and a theme-derived style rendered them at a
                // different height.
                //
                // Flexible because these two SHARE one row's width: at large
                // text scales on a narrow phone the label outgrows its half
                // and wraps between its words, a word wider than the room
                // drawn smaller, never cut (DESIGN.md §7; CALL-36.6).
                Flexible(
                  child: _PlaybackChipLabel(
                    label: widget.label,
                    stopping: _speaking,
                    color: foreground,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The colours of Call's playback pills (Replay, Read, Hear again), shared so
/// the pills that sit side by side under a turn always match. They sit on
/// Call's black canvas, so they use Call's dark roles in every theme: the
/// light theme's would draw a light-grey pill beside a dark one. Playing, a
/// pill is the dark-error Stop on Call's dark surface.
class _PlaybackChipColors {
  _PlaybackChipColors(
    BuildContext context, {
    required this.stopping,
    this.unavailable = false,
  }) : _stop = Theme.of(context).colorScheme.copyWith(
         surface: AppColors.surface(Brightness.dark),
         error: AppColors.error(Brightness.dark),
       );

  final bool stopping;
  final bool unavailable;
  final ColorScheme _stop;

  Color get foreground => stopping
      ? _stop.error
      : AppColors.ink(
          Brightness.dark,
        ).withValues(alpha: unavailable ? 0.38 : 1);
  Color get fill => stopping
      ? _stop.surface
      : AppColors.secondaryText(
          Brightness.dark,
        ).withValues(alpha: unavailable ? 0.07 : 0.14);
  Color get border => stopping
      ? _stop.error
      : AppColors.secondaryText(
          Brightness.dark,
        ).withValues(alpha: unavailable ? 0.18 : 0.35);

  /// Idle, Call's tint ([_callOverlay]); playing, the Stop's red.
  WidgetStateProperty<Color?> get overlay =>
      stopping ? CircleStopButton.stopOverlay(_stop) : _callOverlay;
}

/// Keeps the action label's footprint when Stop takes its place, including
/// tutor chips whose parent does not give them a fixed half-row width.
///
/// Where the pill is narrower than its label, the label wraps between its
/// words, “Hear” / “again”, and a word wider than the room on its own is
/// drawn smaller ([WholeWordsText]): never cut to “Hear a…” (owner,
/// 2026-11-11, CALL-36.6).
class _PlaybackChipLabel extends StatelessWidget {
  const _PlaybackChipLabel({
    required this.label,
    required this.stopping,
    required this.color,
  });

  final String label;
  final bool stopping;
  final Color color;

  @override
  Widget build(BuildContext context) {
    Widget text(String value) => WholeWordsText(
      value,
      textAlign: TextAlign.center,
      style: TextStyle(
        color: color,
        fontSize: AppTypography.scaled(context, 0.9),
        fontWeight: FontWeight.w600,
      ),
    );
    return Stack(
      alignment: Alignment.center,
      children: [
        Visibility(
          visible: !stopping,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: text(label),
        ),
        if (stopping)
          Positioned.fill(
            child: Center(child: text(LabeledStop.label(context))),
          ),
      ],
    );
  }
}

/// Score feedback under a user turn: two stacked lines — Pronunciation and
/// Grammar — each a tappable chip that expands its own "why" explanation.
/// Pronunciation reasons are derived from the score band (we have no per-phone
/// text yet); Grammar shows the stored correction + explanation on tap.
/// One row under a turn: either a score CHIP or its expanded detail PANEL.
///
/// The distinction drives layout — chips are measured together so they share a
/// width, panels are left alone because a panel is far wider than any chip and
/// measuring them together would stretch every chip to the panel's width.
///
/// [key] names the row, so a panel opening or closing above a row never hands
/// that row's element to another: a playing Read or Replay below it would be
/// disposed and go quiet (CALL-41).
class _FeedbackRow {
  const _FeedbackRow.chip(this.key, this.child) : isChip = true;
  const _FeedbackRow.panel(this.key, this.child) : isChip = false;

  final Key key;
  final Widget child;
  final bool isChip;
}

/// A turn's feedback rows one above the other at its end, [AppSpacing.xs]
/// under each: every chip as wide as the widest chip of the turn, whatever
/// panel is open between them, and each panel at its own width (owner,
/// 2026-11-11, CALL-39.5). One width measured per run of chips, as before,
/// let an opening panel split the run and narrow the chips around it.
///
/// Measured, not a fixed width: a hardcoded 252pt, measured under the test
/// font, was far wider than the real one and could only ever have been right
/// for one font, language and text scale.
class _FeedbackColumn extends MultiChildRenderObjectWidget {
  _FeedbackColumn({required List<_FeedbackRow> rows})
    : chips = [for (final r in rows) r.isChip],
      super(
        children: [
          for (final r in rows)
            Padding(
              key: r.key,
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: r.child,
            ),
        ],
      );

  /// Whether each child is a chip.
  final List<bool> chips;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFeedbackColumn(chips);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFeedbackColumn renderObject,
  ) => renderObject.chips = chips;
}

class _FeedbackColumnData extends ContainerBoxParentData<RenderBox> {}

class _RenderFeedbackColumn extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FeedbackColumnData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FeedbackColumnData> {
  _RenderFeedbackColumn(this._chips);

  List<bool> _chips;
  set chips(List<bool> value) {
    if (listEquals(value, _chips)) return;
    _chips = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FeedbackColumnData) {
      child.parentData = _FeedbackColumnData();
    }
  }

  List<RenderBox> get _children => [
    for (var c = firstChild; c != null; c = childAfter(c)) c,
  ];

  @override
  double computeMinIntrinsicWidth(double height) => _children.fold(
    0.0,
    (w, c) => math.max(w, c.getMinIntrinsicWidth(double.infinity)),
  );

  @override
  double computeMaxIntrinsicWidth(double height) => _children.fold(
    0.0,
    (w, c) => math.max(w, c.getMaxIntrinsicWidth(double.infinity)),
  );

  /// Lays out every child for [constraints] with [layout], placing each at
  /// the end under the one before it; returns the column's size.
  Size _layout(
    BoxConstraints constraints,
    Size Function(RenderBox child, BoxConstraints constraints) layout, {
    void Function(RenderBox child, Offset offset)? place,
  }) {
    final maxWidth = constraints.maxWidth;
    final children = _children;
    var chip = 0.0;
    for (final (i, c) in children.indexed) {
      if (_chips[i]) {
        chip = math.max(chip, c.getMaxIntrinsicWidth(double.infinity));
      }
    }
    chip = math.min(chip, maxWidth);
    final sizes = [
      for (final (i, c) in children.indexed)
        layout(
          c,
          _chips[i]
              ? BoxConstraints.tightFor(width: chip)
              : BoxConstraints(maxWidth: maxWidth),
        ),
    ];
    final width = constraints.constrainWidth(
      sizes.fold(0.0, (w, s) => math.max(w, s.width)),
    );
    var y = 0.0;
    for (final (i, c) in children.indexed) {
      place?.call(c, Offset(width - sizes[i].width, y));
      y += sizes[i].height;
    }
    return constraints.constrain(Size(width, y));
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _layout(constraints, (c, cs) => c.getDryLayout(cs));

  @override
  void performLayout() {
    size = _layout(
      constraints,
      (c, cs) {
        c.layout(cs, parentUsesSize: true);
        return c.size;
      },
      place: (c, offset) =>
          (c.parentData! as _FeedbackColumnData).offset = offset,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

class _ScoreFeedback extends ConsumerStatefulWidget {
  const _ScoreFeedback({required this.turn, required this.language});
  final CallTurn turn;

  /// The call's language, forwarded to every Read button under this turn's
  /// feedback: a chosen language reads in it, and Auto-detect detects each
  /// read's language from its text.
  final String language;

  @override
  ConsumerState<_ScoreFeedback> createState() => _ScoreFeedbackState();
}

class _ScoreFeedbackState extends ConsumerState<_ScoreFeedback> {
  static final _englishWord = RegExp(r"^[A-Za-z]+(?:['-][A-Za-z]+)*$");

  /// English words the read-aloud lists leave out (the days of the week) or
  /// count as shared with another language (`englishWordsCommonElsewhere`:
  /// "right", "water", "word") that are not common words in Spanish, French,
  /// German, Italian or Portuguese, the Latin-script languages Call offers; so
  /// in a turn too short to detect they are English too (REG-237.2). Matched
  /// with [isCommonEnglishWord]'s inflections ("words", "listening").
  static const _englishInShortTurns = {
    'ago', 'arrow', 'bay', 'been', 'bent', 'bold', 'boy', 'cab', 'circle', //
    'component', 'dad', 'dark', 'day', 'dig', 'door', 'down', 'end', //
    'equal', 'fail', 'fear', 'feed', 'filled', 'fog', 'go', 'gun', 'hair', //
    'health', 'heel', 'internal', 'jam', 'left', 'listen', 'lower', 'map', //
    'may', 'men', 'moon', 'mountain', 'must', 'nor', 'number', 'one', //
    'open', 'over', 'pointing', 'pound', 'professional', 'program', 'proud', //
    'pushing', 'right', 'root', 'run', 'sat', 'seal', 'sense', 'sun', //
    'thirty', 'thumbs', 'tick', 'till', 'tip', 'toe', 'under', 'upper', //
    'water', 'weight', 'window', 'won', 'word', 'worker', //
    'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', //
    'sunday',
  };

  /// The word clips' player. A clip that ends, or fails before or while it
  /// plays, hands the mic back; a failed one then says so.
  late final _clips = PronunciationClipPlayer(
    download: (url) =>
        ref.read(youdaoDictionaryServiceProvider).downloadAudio(url),
    onEnded: _releaseMic,
    onFailed: (error, stack) {
      // Nothing is playing, so do not sit on the mic.
      _releaseMic();
      _clipFailed(error, stack);
    },
  );

  /// A US or UK recording that couldn't play, before it played or while it
  /// played: Lookup's notice, or the proxy's sentence when the proxy failed,
  /// as Read beside it and Hear again give theirs (owner, 2026-11-27,
  /// CALL-54.2 A).
  void _clipFailed(Object error, StackTrace? stack) {
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    final notice = proxyFailureOf(error) == null
        ? (message: l10n.toolsDictionaryAudioFailed, summary: null)
        : describeErrorNotice(l10n, error, context: ErrorContext.tool);
    Report.errorFrom(
      ref,
      'call',
      notice.message,
      summary: notice.summary,
      error: error,
      stack: stack,
    );
  }

  AppLifecycleListener? _playbackLifecycle;
  int _clipEpoch = 0;

  void _stopClip() {
    _clipEpoch++;
    unawaited(_clips.stop());
    _releaseMic();
  }

  bool _showPron = false;
  bool _showGrammar = false;

  /// The Pronunciation and Grammar chips' keyboard focus, kept here across
  /// their rebuilds. A check started from a focused chip takes the chip away
  /// while it runs (Grammar's leaves, Pronunciation's is disabled), so focus
  /// falls back: to the page, or to the control focused before the chip (one
  /// reached by Tab). When the check ends it comes back to the chip in that
  /// place, or to the score chip that replaced it, unless it has moved since,
  /// as [StopFocusHandoff] gives an action back its focus (XC-31 A; CALL-49
  /// line 2, REG-303 line 14).
  final _pronFocus = FocusNode(debugLabel: 'Pronunciation chip');
  final _grammarFocus = FocusNode(debugLabel: 'Grammar chip');

  /// The chip whose check was started from the keyboard, and the node the
  /// focus fell back to while it runs.
  FocusNode? _checkFocus;
  FocusNode? _fellBackTo;

  void _holdFocusThroughCheck(FocusNode chip) {
    if (!chip.hasPrimaryFocus) return;
    if (_checkFocus == null) {
      FocusManager.instance.addListener(_checkFocusMoved);
    }
    _checkFocus = chip;
    _fellBackTo = null;
  }

  void _checkFocusMoved() {
    final chip = _checkFocus;
    if (chip == null) return;
    final focus = FocusManager.instance.primaryFocus;
    if (focus == chip || (_fellBackTo != null && focus == _fellBackTo)) return;
    if (_fellBackTo == null &&
        focus != null &&
        (chip.parent == null || !chip.canRequestFocus)) {
      _fellBackTo = focus;
      return;
    }
    _forgetCheckFocus();
  }

  void _forgetCheckFocus() {
    if (_checkFocus != null) {
      FocusManager.instance.removeListener(_checkFocusMoved);
    }
    _checkFocus = null;
    _fellBackTo = null;
  }

  /// Gives the chip in [chip]'s place its focus back once its check ended.
  void _checkEnded(FocusNode chip) {
    if (_checkFocus != chip) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _checkFocus != chip) return;
      final fellBackTo = _fellBackTo;
      _forgetCheckFocus();
      if (fellBackTo != null &&
          FocusManager.instance.primaryFocus == fellBackTo &&
          chip.parent != null &&
          chip.canRequestFocus) {
        chip.requestFocus();
      }
    });
  }

  /// True while a pronunciation clip is holding the mic closed — see
  /// [CallController.beginLocalPlayback]. A Youdao recording plays out of the
  /// same loudspeaker the mic is listening on, so an open mic transcribes it as
  /// the learner having said the word.
  int? _micHold;
  Future<int?>? _pendingMicHold;

  /// Captured while mounted so [dispose] can hand the mic back without reading
  /// a provider from a dead BuildContext.
  CallController? _call;

  @override
  void didUpdateWidget(covariant _ScoreFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.turn.pronPending && !widget.turn.pronPending) {
      _checkEnded(_pronFocus);
    }
    if (oldWidget.turn.grammarPending && !widget.turn.grammarPending) {
      _checkEnded(_grammarFocus);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _call = ref.read(callProvider.notifier);
    _playbackLifecycle ??= AppLifecycleListener(
      onHide: _stopClip,
      onPause: _stopClip,
    );
  }

  @override
  void dispose() {
    _playbackLifecycle?.dispose();
    // Collapsed (or the turn re-rendered) mid-clip: no completion callback is
    // coming, so release here or the call is left listening to a mic that is
    // switched off.
    _releaseMic();
    unawaited(_clips.dispose());
    _forgetCheckFocus();
    _pronFocus.dispose();
    _grammarFocus.dispose();
    super.dispose();
  }

  Future<bool> _holdMic() async {
    if (_micHold != null) return true;
    final epoch = _clipEpoch;
    _pendingMicHold ??= _call?.beginLocalPlayback().then((hold) {
      _pendingMicHold = null;
      if (!mounted || epoch != _clipEpoch) {
        if (hold != null) _call?.endLocalPlayback(hold);
        return null;
      }
      _micHold = hold;
      return hold;
    });
    return await _pendingMicHold != null;
  }

  void _releaseMic() {
    final hold = _micHold;
    _micHold = null;
    if (hold != null) _call?.endLocalPlayback(hold);
  }

  static Color _bandColor(int s) => s >= 70
      ? AppColors.systemGreen
      : (s >= 50
            ? AppColors.accent(Brightness.dark)
            : AppColors.error(Brightness.dark));

  @override
  Widget build(BuildContext context) => ScreenOperationScope(
    cancelOnCover: false,
    onLeave: _stopClip,
    child: LayoutBuilder(
      builder: (context, constraints) => _build(context, constraints.maxWidth),
    ),
  );

  Widget _build(BuildContext context, double maxWidth) {
    final l10n = AppLocalizations.of(context);
    final turn = widget.turn;
    final theme = Theme.of(context);
    // Chips and their expanded panels are kept apart on purpose: the chips are
    // sized as one group to the widest of THEM, and a panel is far wider than
    // any chip. Measured together, one open panel would stretch every chip.
    final rows = <_FeedbackRow>[];

    // Feedback requires a model that heard the recording, never timing alone.
    final critique = turn.pronCritique;
    if (critique != null) {
      final color = AppColors.accent(Brightness.dark);
      final score = critique.level == null ? null : critique.score;
      rows.add(
        _FeedbackRow.chip(
          const ValueKey('pron'),
          _chip(
            icon: Icons.graphic_eq,
            label: l10n.callPronunciation,
            score: score == null ? null : l10n.callPronScoreValue(score),
            semanticsLabel: score == null
                ? null
                : l10n.callPronScoreSemantics(
                    score,
                    callLevelTitle(l10n, critique.level!),
                  ),
            color: color,
            expanded: _showPron,
            focusNode: _pronFocus,
            onTap: () => setState(() => _showPron = !_showPron),
          ),
        ),
      );
      if (_showPron) {
        rows.add(
          _FeedbackRow.panel(
            const ValueKey('pronPanel'),
            critique.hidden
                ? _hiddenFeedback(
                    (call) => call.setPronunciationHidden(turn.id, false),
                  )
                : _pronCritiqueWhy(theme, critique, color),
          ),
        );
      }
    }
    if (critique == null && turn.pronError != null) {
      final path = turn.audioPath;
      final check = path == null
          ? const AsyncData(false)
          : ref.watch(turnAudioReadableProvider(path));
      // Whether the saved recording can be read: null while it is checked.
      final readable = check.hasError ? false : check.value;
      // Retry from the recording, unless it never can be. While the recording
      // is checked and while a Retry runs it can't be tapped, and ↻'s place
      // stays empty, so the turn's chips keep one width (owner, 2026-11-18,
      // REG-303.12 A).
      final retries =
          turn.pronAttempts < 3 &&
          !turn.pronAudioUnavailable &&
          readable != false &&
          ref.watch(callPronModelRefProvider) != null;
      rows.add(
        _FeedbackRow.chip(
          const ValueKey('pronFailed'),
          Tooltip(
            // The check reads one turn, as the grammar check does: the
            // tools' advice (owner, 2026-11-19, CALL-50.2 A).
            message: presentStoredError(
              l10n,
              turn.pronError!,
              context: ErrorContext.tool,
            ),
            child: _chip(
              icon: AppIcons.statusErrorOutline,
              label: l10n.callPronunciation,
              statusLabel: l10n.callPronCheckFailed,
              color: AppColors.systemRed,
              expanded: false,
              foldsOut: false,
              focusNode: _pronFocus,
              keepSlot: retries,
              onTap: !retries || turn.pronPending || readable != true
                  ? null
                  : () {
                      _holdFocusThroughCheck(_pronFocus);
                      ref
                          .read(callProvider.notifier)
                          .retryPronunciation(turn.id);
                    },
            ),
          ),
        ),
      );
    }

    // Line 2: Grammar.
    if (turn.grammarFailed && !turn.reviewed && !turn.grammarPending) {
      rows.add(
        _FeedbackRow.chip(
          const ValueKey('grammarFailed'),
          Tooltip(
            // The check reads one turn's text, as a tool does: the tools'
            // advice (owner, 2026-11-18, XC-68.2 A).
            message: turn.grammarError == 'call.grammar:interrupted'
                ? l10n.callGrammarInterrupted
                : presentStoredError(
                    l10n,
                    turn.grammarError ?? '',
                    context: ErrorContext.tool,
                  ),
            child: _chip(
              icon: AppIcons.statusErrorOutline,
              label: l10n.callGrammar,
              statusLabel: l10n.callGrammarCheckFailed,
              color: AppColors.systemRed,
              expanded: false,
              foldsOut: false,
              focusNode: _grammarFocus,
              onTap: turn.grammarAttempts >= 3
                  ? null
                  : () {
                      _holdFocusThroughCheck(_grammarFocus);
                      ref
                          .read(callProvider.notifier)
                          .reviewCorrections(turnId: turn.id);
                    },
            ),
          ),
        ),
      );
    }
    if (turn.reviewed) {
      final ok = turn.correction == null;
      final hasGrammarDetail =
          turn.correction != null || turn.grammarAlternatives.isNotEmpty;
      final g = turn.grammarScore;
      final color = g != null
          ? _bandColor(g)
          : (ok ? AppColors.systemGreen : AppColors.accent(Brightness.dark));
      rows.add(
        _FeedbackRow.chip(
          const ValueKey('grammar'),
          _chip(
            icon: ok ? Icons.check_circle_outline : Icons.edit_outlined,
            label: l10n.callGrammar,
            // The score sits in its own column, so a long label can never crowd
            // it out. Without a score there is nothing to right-align, and the
            // status word carries the row on its own.
            score: g?.toString(),
            statusLabel: g == null ? (ok ? l10n.callGrammarOk : null) : null,
            color: color,
            // Tappable whenever there is something inside — a correction OR the
            // other ways to say it. Gating on the correction alone made a
            // perfect turn a dead end, which is precisely the turn where the
            // alternatives are all that is left to learn from.
            expanded: _showGrammar,
            focusNode: _grammarFocus,
            onTap: !hasGrammarDetail
                ? null
                : () => setState(() => _showGrammar = !_showGrammar),
          ),
        ),
      );
      if (_showGrammar && hasGrammarDetail) {
        rows.add(
          _FeedbackRow.panel(
            const ValueKey('grammarPanel'),
            turn.grammarHidden
                ? _hiddenFeedback(
                    (call) => call.setGrammarHidden(turn.id, false),
                  )
                : _grammarWhy(
                    theme,
                    l10n,
                    turn.correction,
                    turn.explanation,
                    turn.grammarAlternatives,
                    color,
                  ),
          ),
        );
      }
    }

    // Two ways to review the same sentence: your own recording, and the same
    // words spoken correctly. Hearing them back to back is what exposes a
    // pronunciation difference — a score cannot, and side by side is how you
    // reach for one then the other.
    //
    // Preserve the idle paired row. Larger accessibility text wraps the two
    // controls rather than squeezing a labeled Stop into half of a chip.
    if (turn.audioPath != null || turn.text.isNotEmpty) {
      rows.add(
        _FeedbackRow.chip(
          const ValueKey('play'),
          Builder(
            builder: (context) {
              final controls = [
                if (turn.audioPath != null)
                  _ReplayButton(path: turn.audioPath!),
                if (turn.text.isNotEmpty)
                  _SpeakTextButton(
                    text: turn.text,
                    label: l10n.callHearCorrect,
                    language: widget.language,
                  ),
              ];
              if (MediaQuery.textScalerOf(context).scale(14) > 21) {
                return Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 16,
                  runSpacing: 16,
                  children: controls,
                );
              }
              return Row(
                children: [
                  for (var i = 0; i < controls.length; i++) ...[
                    if (i > 0) const SizedBox(width: 16),
                    Expanded(child: controls[i]),
                  ],
                ],
              );
            },
          ),
        ),
      );
    }

    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: _FeedbackColumn(rows: rows),
    );
  }

  /// A score row: `icon  Label            85  v`.
  ///
  /// [label] and [score] are laid out as SEPARATE columns rather than one
  /// "Pronunciation 85" string. As a single string the label and the number
  /// compete for the same space, and the ellipsis eats from the right — which
  /// is exactly where the number is, so a row that ran long read
  /// "Pronunciation…" and lost the one part the learner was looking for.
  ///
  /// Split, the number is laid out first and the label yields instead.
  ///
  /// [foldsOut] is false for a chip whose tap does something else (the failed
  /// Grammar check's retry), so it carries no expanded state, isn't spoken
  /// as Collapsed (CALL-41) and says nothing after a tap. While it has a tap
  /// it ends in ↻ rather than the fold-out chips' ▾, in the same 24 px slot,
  /// and is heard with the hint Retry (owner, 2026-11-14, CALL-42.1 A).
  /// [keepSlot] keeps that slot, empty, while it has no tap yet (owner,
  /// 2026-11-18, REG-303.12 A).
  Widget _chip({
    required IconData icon,
    required String label,
    required Color color,
    required bool expanded,
    String? score,
    String? semanticsLabel,
    String? statusLabel,
    VoidCallback? onTap,
    bool foldsOut = true,
    bool keepSlot = false,
    FocusNode? focusNode,
  }) {
    final foldOut = onTap != null && foldsOut;
    final text = TextStyle(
      color: AppColors.ink(Brightness.dark),
      fontSize: AppTypography.scaled(context, 0.9),
      fontWeight: FontWeight.w600,
    );
    final chip = Semantics(
      button: true,
      enabled: onTap != null,
      label: semanticsLabel,
      onTap: semanticsLabel == null ? null : onTap,
      excludeSemantics: semanticsLabel != null,
      expanded: foldOut ? expanded : null,
      // Said as Collapsed / Expanded on every Android version, and spoken
      // anew after a tap, as an ExpansionTile is (owner, 2026-11-13,
      // SET-35.1).
      hint: foldOut
          ? foldOutStateHint(context, expanded: expanded)
          : onTap == null
          ? null
          : AppLocalizations.of(context).actionRetry,
      // The tint on the chip's Material, so its hover, focus and press ink
      // show above it, in the chip's shape (owner, 2026-11-14).
      child: Material(
        color: color.withValues(alpha: 0.14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          side: BorderSide(color: color.withValues(alpha: 0.35)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          overlayColor: _callOverlay,
          focusNode: focusNode,
          onTap: onTap,
          child: Padding(
            // 8 by 4 inside the 1 px border, which keeps its room.
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 24, color: color),
                const SizedBox(width: 4),
                // Takes the slack, so the score and caret are pinned right on
                // every row instead of floating at the end of the label. It
                // breaks only between words, and a word wider than the slack
                // is drawn smaller, never cut to "Pron…" (XC-44).
                //
                // The label and the score sit on one baseline, the icons
                // centred beside them: centred each on its own, a Chinese
                // label's taller line put 发音 1.2 px under its 82/100, 2.4 px
                // at OS text ×2 (owner, 2026-11-14).
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Expanded(
                        child: WholeWordsText(
                          statusLabel ?? label,
                          style: text,
                        ),
                      ),
                      if (score != null) ...[
                        const SizedBox(width: 4),
                        Text(score, style: text),
                      ],
                    ],
                  ),
                ),
                if (onTap != null) ...[
                  const SizedBox(width: 2),
                  Icon(
                    foldOut
                        ? (expanded ? Icons.expand_less : Icons.expand_more)
                        : AppIcons.retry,
                    size: 24,
                    color: color,
                  ),
                ] else if (keepSlot)
                  const SizedBox(width: 2 + 24),
              ],
            ),
          ),
        ),
      ),
    );
    return foldOut
        ? FoldOutStateAnnouncer(expanded: expanded, child: chip)
        : chip;
  }

  /// The word-by-word critique from a model that heard the recording.
  ///
  /// Score context precedes concise praise and specific practice points.
  Widget _pronCritiqueWhy(ThemeData theme, PronCritique critique, Color color) {
    final l10n = AppLocalizations.of(context);
    // Auto-detect pins no language: the turn is English when its text is
    // detected as English. A turn too short to detect says nothing, so there
    // the word itself must be a common English word or one of
    // [_englishInShortTurns]: "Museum." and "That's right." get the
    // recordings, and "Sí, me gusta mucho." keeps its phrase's Read
    // (REG-234.3, REG-237.2).
    final detected = widget.language == kCallLanguageAuto
        ? detectReadAloudTextLanguageOrNull(widget.turn.text)
        : null;
    bool offersAccents(String word) =>
        _englishWord.hasMatch(word) &&
        (widget.language == 'en' ||
            widget.language == kCallLanguageAuto &&
                (detected == null
                    ? isCommonEnglishWord(
                        word.toLowerCase(),
                        also: _englishInShortTurns,
                      )
                    : detected == 'en'));
    // One tag column for the panel: every word's advice starts at one place.
    final tagColumn = _PronWordRow.tagColumnFor(context, critique.words);
    return Container(
      constraints: const BoxConstraints(maxWidth: 420),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (critique.score != null && critique.level != null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Text(
                l10n.callPronScoreContext(
                  callLevelTitle(l10n, critique.level!),
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.secondaryText(Brightness.dark),
                ),
              ),
            ),
          // The verdict FIRST. A learner wants to know how the turn went before
          // reading corrections; leading with the corrections reads as a list
          // of failures.
          if (critique.overall.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(
                bottom: critique.words.isEmpty ? 0 : AppSpacing.sm,
              ),
              child: Text(
                critique.overall,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.ink(Brightness.dark),
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
            ),
          for (final w in critique.words) ...[
            _PronWordRow(
              note: w,
              color: color,
              accents: offersAccents(w.word.trim()),
              language: widget.language,
              onHear: (us) => unawaited(
                _playUrl(YoudaoDictionaryService.audioUrl(w.word, us: us)),
              ),
              tagColumn: tagColumn,
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          // Report at the foot, naming the model that heard the recording,
          // its box on the panel text's edge (owner, 2026-11-11, REG-247.4).
          MessageActions(
            edge: MessageActionsEdge.start,
            children: [
              _CallReportButton(
                content: ReportedContent.result,
                modelRef: critique.modelRef,
                onHide: (call) =>
                    call.setPronunciationHidden(widget.turn.id, true),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// The line standing in for a pronunciation or grammar panel the user hid,
  /// as wide as the panel at most, with Show.
  Widget _hiddenFeedback(void Function(CallController call) onShow) =>
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: _CallHiddenLine(content: ReportedContent.result, onShow: onShow),
      );

  /// Plays a remote recording of a word — the Youdao pronunciation audio.
  /// One that can't play gives the mic back and says so ([_clipFailed]).
  Future<void> _playUrl(String url) async {
    final epoch = _clipEpoch;
    // Before the clip is fetched, not after it starts: the mic must already be
    // shut when the first sample reaches the speaker.
    if (!await _holdMic()) return;
    await _clips.play(url, proceed: () => mounted && epoch == _clipEpoch);
  }

  /// A short tag for what kind of problem a word had.
  static String _pronIssueLabel(AppLocalizations l10n, PronIssue issue) =>
      switch (issue) {
        PronIssue.mispronounced => l10n.callPronIssueSound,
        PronIssue.unclear => l10n.callPronIssueUnclear,
        PronIssue.stress => l10n.callPronIssueStress,
      };

  /// A grammar "why" bubble: the corrected sentence + a short explanation.
  /// The grammar panel: the correction when there was one, then the other ways
  /// the same thing could have been said.
  ///
  /// [correction] is null when the sentence was already right. That case still
  /// renders, because the alternatives are the whole point of opening a turn
  /// that scored 100 — being told "correct" and nothing else teaches nobody.
  Widget _grammarWhy(
    ThemeData theme,
    AppLocalizations l10n,
    String? correction,
    String? explanation,
    List<GrammarAlternative> alternatives,
    Color color,
  ) {
    final correctionStyle = theme.textTheme.bodyMedium?.copyWith(
      color: AppColors.ink(Brightness.dark),
      height: 1.35,
      fontWeight: FontWeight.w600,
    );
    return Container(
      constraints: const BoxConstraints(maxWidth: 420),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (correction != null && correction.isNotEmpty) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // On the sentence's first line, as DESIGN.md §4 puts an icon
                // beside wrapped text, and no taller than that line: at
                // OS text ×1 a 19 px wand (owner, 2026-11-11, CALL-39.3).
                FirstLineIcon(
                  Icons.auto_fix_high,
                  style: correctionStyle,
                  size: math.min(24, textLineHeight(context, correctionStyle)),
                  color: AppColors.accent(Brightness.dark),
                ),
                const SizedBox(width: AppSpacing.xs),
                Flexible(
                  child: SelectableText(
                    correction,
                    style: correctionStyle,
                    contextMenuBuilder: appTextContextMenu,
                  ),
                ),
              ],
            ),
            if (explanation != null && explanation.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                explanation,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.secondaryText(Brightness.dark),
                  height: 1.35,
                ),
              ),
            ],
          ],
          if (alternatives.isNotEmpty) ...[
            if (correction != null && correction.isNotEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
                child: Divider(
                  height: 1,
                  color: AppColors.secondaryText(Brightness.dark),
                ),
              ),
            Text(
              l10n.callGrammarOtherWays,
              style: theme.textTheme.labelSmall?.copyWith(
                color: AppColors.secondaryText(Brightness.dark),
                fontWeight: FontWeight.w600,
              ),
            ),
            for (final alt in alternatives)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      alt.text,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: AppColors.ink(Brightness.dark),
                        height: 1.35,
                      ),
                      contextMenuBuilder: appTextContextMenu,
                    ),
                    // WHEN to use it. A list of sentences with no guidance
                    // leaves the learner to guess which one fits, and guessing
                    // register is how you end up sounding wrong while being
                    // grammatically right.
                    if (alt.note.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          alt.note,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: AppColors.secondaryText(Brightness.dark),
                            height: 1.35,
                          ),
                        ),
                      ),
                    // Hearing it matters as much as reading it: this is a
                    // SPEAKING exercise, and the learner is about to try saying
                    // it themselves.
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.xs),
                      child: _SpeakTextButton(
                        text: alt.text,
                        label: l10n.callHearCorrect,
                        language: widget.language,
                      ),
                    ),
                  ],
                ),
              ),
          ],
          // Report at the foot, naming the grammar model that wrote it, its
          // box on the panel text's edge (owner, 2026-11-11, REG-247.4).
          MessageActions(
            edge: MessageActionsEdge.start,
            children: [
              _CallReportButton(
                content: ReportedContent.result,
                modelRef: widget.turn.grammarModelRef,
                onHide: (call) => call.setGrammarHidden(widget.turn.id, true),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A flagged word in the Pronunciation panel: the issue kind as a small tag,
/// so a stress problem is not mistaken for a wrong sound, the word and its
/// advice, and the word's buttons: its US and UK recordings, or Read for the
/// phrase to repeat. No word of the advice breaks: where it is too narrow
/// beside the tag and the buttons, the buttons go under it, and the tag above
/// it if that is not enough ([_PronWordLayout], CALL-33). Beside the advice
/// the tag takes the panel's [tagColumn], so every word's advice starts at
/// one place, and sits on the word's baseline (owner, 2026-11-11, CALL-39.4).
class _PronWordRow extends StatelessWidget {
  const _PronWordRow({
    required this.note,
    required this.color,
    required this.accents,
    required this.language,
    required this.onHear,
    required this.tagColumn,
  });

  final PronWordNote note;
  final Color color;

  /// Whether the word gets its US and UK recordings; otherwise its phrase to
  /// repeat, if any, gets Read.
  final bool accents;

  /// The call's language, for Read.
  final String language;

  /// Plays the word's recording, in the US accent when `us`.
  final void Function(bool us) onHear;

  /// The width of the panel's tags, with the gap after them ([tagColumnFor]).
  final double tagColumn;

  static TextStyle? _tagStyle(ThemeData theme) =>
      theme.textTheme.labelSmall?.copyWith(
        color: AppColors.ink(Brightness.dark),
        fontWeight: FontWeight.w700,
      );

  /// The tag column of a panel flagging [words]: its widest tag and the gap
  /// after it.
  static double tagColumnFor(BuildContext context, List<PronWordNote> words) {
    final l10n = AppLocalizations.of(context);
    final style = _tagStyle(Theme.of(context));
    return words.fold(
          0.0,
          (widest, w) => math.max(
            widest,
            _measureText(
              context,
              _ScoreFeedbackState._pronIssueLabel(l10n, w.issue),
              style,
            ).width,
          ),
        ) +
        AppSpacing.sm;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall;
    final ink = AppColors.ink(Brightness.dark);
    final secondary = AppColors.secondaryText(Brightness.dark);
    final w = note;
    final advice = <({String text, TextStyle? style, double gap})>[
      (
        text: w.word,
        style: small?.copyWith(color: ink, fontWeight: FontWeight.w700),
        gap: 0,
      ),
      if (w.detail.isNotEmpty)
        (
          text: w.detail,
          style: small?.copyWith(color: ink, height: 1.35),
          gap: 0,
        ),
      if (w.how.isNotEmpty)
        (
          text: w.how,
          style: small?.copyWith(color: secondary, height: 1.35),
          gap: 0,
        ),
      if (w.repeat != null)
        (
          text: l10n.callPronRepeat(w.repeat!),
          style: small?.copyWith(color: ink, fontWeight: FontWeight.w600),
          gap: AppSpacing.xs,
        ),
      // The sound that failed, in plain language: IPA plus a word the learner
      // already knows, plus how to make it. "The V sound was unclear" alone
      // does not teach.
      if (w.soundHint != null)
        (
          text: w.soundHint!,
          style: small?.copyWith(color: secondary, height: 1.35),
          gap: 2,
        ),
      // A learner told they were wrong needs a model of right.
      if (w.ipa != null)
        (text: w.ipa!, style: small?.copyWith(color: ink), gap: 4),
    ];
    return _PronWordLayout(
      longestWord: advice.fold(
        0,
        (longest, a) => math.max(
          longest,
          WholeWordsText.longestWord(context, a.text, style: a.style),
        ),
      ),
      // The US and UK buttons' column is at least 84 px wide, so the buttons
      // line up down the panel rather than drifting with the length of each
      // word. Large text widens it rather than overflowing the labels; every
      // row has the same two labels, so it widens alike in all (CALL-31).
      buttonsMinWidth: accents ? 84 : 0,
      tagColumn: tagColumn,
      tag: Padding(
        padding: const EdgeInsets.only(right: AppSpacing.sm),
        child: WholeWordsText(
          _ScoreFeedbackState._pronIssueLabel(l10n, w.issue),
          style: _tagStyle(theme),
        ),
      ),
      advice: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final a in advice)
            Padding(
              padding: EdgeInsets.only(top: a.gap),
              child: WholeWordsText(a.text, style: a.style),
            ),
        ],
      ),
      buttons: [
        // The target pronunciation, in both accents, from the same Youdao
        // recordings the Lookup tool uses.
        //
        // These are humans reading the word, where TTS is a synthesiser
        // approximating it — and a learner copying a model needs the model
        // to be right. Two accents because "correct" differs between them,
        // and a learner is usually aiming at one.
        if (accents) ...[
          _PlayChip(
            icon: AppIcons.readAloud,
            label: l10n.callPronHearUs,
            color: color,
            onTap: () => onHear(true),
          ),
          _PlayChip(
            icon: AppIcons.readAloud,
            label: l10n.callPronHearUk,
            color: color,
            onTap: () => onHear(false),
          ),
        ] else if ((w.repeat ?? '').trim().isNotEmpty)
          _SpeakTextButton(
            text: w.repeat!,
            label: l10n.callHearCorrect,
            language: language,
          ),
      ],
    );
  }
}

/// [tag], [advice] and [buttons] side by side, the buttons one above the
/// other in a column at least [buttonsMinWidth] wide at the row's end, while
/// the advice keeps its [longestWord]'s width there. Otherwise the buttons go
/// under the advice, side by side at the row's end, and if the advice is
/// still narrower than its longest word beside the tag, the tag goes above it
/// too (owner, 2026-11-10, CALL-33). Beside the advice the tag takes at least
/// [tagColumn] and sits on the advice's first baseline (owner, 2026-11-11,
/// CALL-39.4).
class _PronWordLayout extends MultiChildRenderObjectWidget {
  _PronWordLayout({
    required this.longestWord,
    required this.buttonsMinWidth,
    required this.tagColumn,
    required Widget tag,
    required Widget advice,
    required List<Widget> buttons,
  }) : super(children: [tag, advice, ...buttons]);

  final double longestWord;
  final double buttonsMinWidth;
  final double tagColumn;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPronWordLayout(
        longestWord: longestWord,
        buttonsMinWidth: buttonsMinWidth,
        tagColumn: tagColumn,
        textDirection: Directionality.of(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPronWordLayout renderObject,
  ) => renderObject
    ..longestWord = longestWord
    ..buttonsMinWidth = buttonsMinWidth
    ..tagColumn = tagColumn
    ..textDirection = Directionality.of(context);
}

class _PronWordLayoutData extends ContainerBoxParentData<RenderBox> {}

class _RenderPronWordLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _PronWordLayoutData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _PronWordLayoutData> {
  _RenderPronWordLayout({
    required this._longestWord,
    required this._buttonsMinWidth,
    required this._tagColumn,
    required this._textDirection,
  });

  /// The gap above the buttons under the advice, and between them there.
  static const double _gapAbove = AppSpacing.xs;
  static const double _gapBetween = AppSpacing.sm;

  double _longestWord;
  set longestWord(double value) {
    if (value == _longestWord) return;
    _longestWord = value;
    markNeedsLayout();
  }

  double _buttonsMinWidth;
  set buttonsMinWidth(double value) {
    if (value == _buttonsMinWidth) return;
    _buttonsMinWidth = value;
    markNeedsLayout();
  }

  double _tagColumn;
  set tagColumn(double value) {
    if (value == _tagColumn) return;
    _tagColumn = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _PronWordLayoutData) {
      child.parentData = _PronWordLayoutData();
    }
  }

  @override
  void performLayout() {
    assert(constraints.hasBoundedWidth);
    final tag = firstChild!;
    final advice = childAfter(tag)!;
    final buttons = [
      for (var b = childAfter(advice); b != null; b = childAfter(b)) b,
    ];
    final width = constraints.maxWidth;
    tag.layout(const BoxConstraints(), parentUsesSize: true);
    var column = buttons.isEmpty ? 0.0 : _buttonsMinWidth;
    for (final b in buttons) {
      b.layout(const BoxConstraints(), parentUsesSize: true);
      column = math.max(column, b.size.width);
    }
    final rtl = _textDirection == TextDirection.rtl;
    void place(RenderBox child, double x, double y) =>
        (child.parentData! as _PronWordLayoutData).offset = Offset(
          rtl ? width - x - child.size.width : x,
          y,
        );

    // How far the tag (or, when its baseline is the lower, the advice) moves
    // down for the two to share a baseline beside each other.
    ({double tag, double advice}) baselines() {
      final shift =
          (advice.getDistanceToBaseline(TextBaseline.alphabetic) ?? 0) -
          (tag.getDistanceToBaseline(TextBaseline.alphabetic) ?? 0);
      return (tag: math.max(0, shift), advice: math.max(0, -shift));
    }

    final tagWidth = math.max(tag.size.width, _tagColumn);
    final beside = width - tagWidth - column;
    if (beside >= _longestWord) {
      advice.layout(
        BoxConstraints.tightFor(width: beside),
        parentUsesSize: true,
      );
      final shift = baselines();
      place(tag, 0, shift.tag);
      place(advice, tagWidth, shift.advice);
      var y = 0.0;
      for (final b in buttons) {
        place(b, width - column, y);
        y += b.size.height;
      }
      size = constraints.constrain(
        Size(
          width,
          math.max(
            math.max(
              shift.tag + tag.size.height,
              shift.advice + advice.size.height,
            ),
            y,
          ),
        ),
      );
      return;
    }
    final above = width - tagWidth < _longestWord;
    if (above) {
      tag.layout(BoxConstraints(maxWidth: width), parentUsesSize: true);
    }
    final left = above ? 0.0 : tagWidth;
    advice.layout(
      BoxConstraints.tightFor(width: width - left),
      parentUsesSize: true,
    );
    final shift = above ? (tag: 0.0, advice: 0.0) : baselines();
    final top = above ? tag.size.height : shift.advice;
    place(tag, 0, shift.tag);
    place(advice, left, top);
    var y = top + advice.size.height;
    if (buttons.isNotEmpty) {
      y += _gapAbove;
      final row = buttons.fold(
        -_gapBetween,
        (row, b) => row + _gapBetween + b.size.width,
      );
      if (row <= width) {
        var x = width - row;
        var height = 0.0;
        for (final b in buttons) {
          place(b, x, y);
          x += b.size.width + _gapBetween;
          height = math.max(height, b.size.height);
        }
        y += height;
      } else {
        // Wider together than the row (the largest text): one above the
        // other, at its end.
        for (final b in buttons) {
          place(b, width - b.size.width, y);
          y += b.size.height;
        }
      }
    }
    size = constraints.constrain(
      Size(width, math.max(y, shift.tag + tag.size.height)),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// A small "play back your recording" chip for a user turn — lets the learner
/// hear their own pronunciation. Uses one [AudioPlayer], created on the first
/// tap and disposed with the tile.
class _ReplayButton extends ConsumerStatefulWidget {
  const _ReplayButton({required this.path});
  final String path;

  @override
  ConsumerState<_ReplayButton> createState() => _ReplayButtonState();
}

class _ReplayButtonState extends ConsumerState<_ReplayButton> {
  /// Created on the first tap, not with the row: a long call builds most of
  /// its turns at once, and each player holds a native one (UNC-389).
  AudioPlayer? _player;
  bool _loading = false;
  bool _playing = false;
  bool _paused = false;
  AppLifecycleListener? _playbackLifecycle;
  int _playbackEpoch = 0;

  /// While the recording is being started, and a failure the player reported
  /// meanwhile: one that also fails the start is answered there, one that
  /// does not once the start has returned.
  bool _starting = false;
  Object? _startFailure;

  void _pausePlayback() {
    _playbackEpoch++;
    unawaited(_player?.pause());
    _releaseMic();
  }

  /// True while this clip is holding the mic closed — see
  /// [CallController.beginLocalPlayback]. Replaying the learner's OWN recording
  /// into an open mic is the same feedback path as reading a tutor line: STT
  /// hears the recording and answers it as a fresh turn.
  int? _micHold;
  Future<int?>? _pendingMicHold;

  /// Captured while mounted so [dispose] can hand the mic back without reading
  /// a provider from a dead BuildContext.
  CallController? _call;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _call = ref.read(callProvider.notifier);
    _playbackLifecycle ??= AppLifecycleListener(
      onHide: _pausePlayback,
      onPause: _pausePlayback,
    );
  }

  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;
    final player = _player = AudioPlayer();
    player.onPlayerStateChanged.listen((s) {
      if (mounted) {
        setState(() {
          _playing = s == PlayerState.playing;
          _paused = s == PlayerState.paused;
        });
      }
    });
    player.onPlayerComplete.listen(
      (_) {
        // The clip ran out: give the mic back before the UI settles, so the
        // learner's next words are captured.
        _releaseMic();
        if (mounted) setState(() => _playing = false);
      },
      // A recording that breaks off while it plays (the file or the output
      // device fails) is reported here, with no completion after it: the chip
      // stayed on Pause and the mic shut until the learner tapped it.
      onError: (Object error, StackTrace stack) {
        if (_starting) {
          _startFailure ??= error;
        } else if (player.state == PlayerState.playing ||
            player.state == PlayerState.paused) {
          _brokeOff(player, error);
        }
      },
    );
    return player;
  }

  /// The recording failed while it played: stop it, give the mic back and
  /// say so, as for a recording that will not start.
  void _brokeOff(AudioPlayer player, Object error) {
    unawaited(player.stop().catchError((Object _) {}));
    _releaseMic();
    if (!mounted) return;
    setState(() {
      _playing = false;
      _paused = false;
    });
    Report.errorContext(
      context,
      'call',
      AppLocalizations.of(context).callRecordingUnavailable,
      error: error,
    );
  }

  @override
  void dispose() {
    _playbackLifecycle?.dispose();
    // Disposed mid-clip (the turn re-rendered): the completion callback above
    // never fires, so release here or the call is left listening to a mic that
    // is switched off.
    _releaseMic();
    _player?.dispose();
    super.dispose();
  }

  Future<bool> _holdMic() async {
    if (_micHold != null) return true;
    final epoch = _playbackEpoch;
    _pendingMicHold ??= _call?.beginLocalPlayback().then((hold) {
      _pendingMicHold = null;
      if (!mounted || epoch != _playbackEpoch) {
        if (hold != null) _call?.endLocalPlayback(hold);
        return null;
      }
      _micHold = hold;
      return hold;
    });
    return await _pendingMicHold != null;
  }

  void _releaseMic() {
    final hold = _micHold;
    _micHold = null;
    if (hold != null) _call?.endLocalPlayback(hold);
  }

  Future<void> _toggle() async {
    final epoch = _playbackEpoch;
    try {
      if (_player?.state == PlayerState.playing) {
        await _player!.pause();
        // Paused, not finished — but nothing is coming out of the speaker, so
        // the learner may as well have the mic back.
        _releaseMic();
        return;
      }
      // Resume if paused mid-clip; otherwise (stopped/completed) play from top.
      // The mic closes BEFORE either, so no frame of this clip reaches it.
      if (!await _holdMic()) return;
      final player = _ensurePlayer();
      if (player.state == PlayerState.paused) {
        await player.resume();
      } else {
        setState(() => _loading = true);
        _starting = true;
        _startFailure = null;
        final bool started;
        try {
          started = await playTurnAudio(player, widget.path);
        } finally {
          _starting = false;
        }
        final failure = _startFailure;
        _startFailure = null;
        if (started && failure != null) {
          _brokeOff(player, failure);
        } else if (!started) {
          _releaseMic();
          if (mounted) {
            Report.errorContext(
              context,
              'call',
              AppLocalizations.of(context).callRecordingUnavailable,
            );
          }
        }
        if (mounted) setState(() => _loading = false);
      }
      if (epoch != _playbackEpoch) {
        await _player?.pause();
        _releaseMic();
      }
    } catch (_) {
      // Nothing is playing after a failure — do not sit on the mic.
      _releaseMic();
      if (mounted) {
        Report.errorContext(
          context,
          'call',
          AppLocalizations.of(context).callRecordingUnavailable,
        );
      }
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => ScreenOperationScope(
    cancelOnCover: false,
    onLeave: _pausePlayback,
    child: _button(context),
  );

  Widget _button(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tutorBusy = ref.watch(
      callProvider.select(
        (s) => s.phase == CallPhase.thinking || s.phase == CallPhase.speaking,
      ),
    );
    final unavailable = tutorBusy && !_playing;
    final colors = _PlaybackChipColors(
      context,
      stopping: _playing,
      unavailable: unavailable,
    );
    final foreground = colors.foreground;
    // The accessibility label reflects the available playback action.
    final label = _playing
        ? l10n.callReplayPause
        : _loading
        ? l10n.callReplayLoading
        : _paused
        ? l10n.callReplayResume
        : l10n.actionReplay;
    // No outer padding: the Row that hosts this and the Read button applies it
    // once, for both. Keeping it here offset this button relative to its
    // sibling.
    return Semantics(
      button: true,
      enabled: !_loading && !unavailable,
      label: label,
      onTap: _loading || unavailable ? null : _toggle,
      // The visible chip keeps its own label/icon; the semantics node above is
      // the single source of truth for the action and its state.
      child: ExcludeSemantics(
        child: Material(
          color: colors.fill,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            side: BorderSide(color: colors.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _loading || unavailable ? null : _toggle,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            overlayColor: colors.overlay,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconTheme(
                    data: IconThemeData(color: foreground),
                    child: _playing
                        ? LabeledStop.icon(context, size: 24)
                        : Icon(
                            _loading ? Icons.hourglass_empty : Icons.play_arrow,
                            size: 24,
                          ),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: _PlaybackChipLabel(
                      label: l10n.actionReplay,
                      stopping: _playing,
                      color: foreground,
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

/// Consolidated call options in one bottom sheet. Each tab writes its persisted
/// pref immediately. Language changes are routed up via [onPickLanguage] (a
/// language switch restarts the call).
class _CallOptionsSheet extends ConsumerStatefulWidget {
  const _CallOptionsSheet({
    required this.language,
    required this.onPickLanguage,
    required this.onPickLevel,
  });
  final String language;
  final Future<void> Function(String language) onPickLanguage;

  /// A level change, which across Free talk starts a new call
  /// ([CallController.changeLevel]).
  final Future<void> Function(CallLevel level) onPickLevel;

  @override
  ConsumerState<_CallOptionsSheet> createState() => _CallOptionsSheetState();
}

/// Compact tab strip whose spacing sits *outside* each interactive button.
/// This avoids TabBar's split geometry where hover paints the full tab slot but
/// the selected indicator can be inset: here hover and selection always paint
/// the exact same rounded rectangle, with a real gap between neighboring tabs.
class _CallOptionsTabs extends StatefulWidget {
  const _CallOptionsTabs();

  @override
  State<_CallOptionsTabs> createState() => _CallOptionsTabsState();
}

class _CallOptionsTabsState extends State<_CallOptionsTabs> {
  TabController? _controller;
  int? _hovered;
  int? _focused;

  /// The tab a touch or click is holding down: it takes the hover tint, so a
  /// touch, which has no hover, sees its press in the tab's shape too.
  int? _pressed;

  /// The focused tab's tint follows the keyboard-highlight signal, as the
  /// message chips' fill does (XC-41.14, XC-45.5): a touch hides it while the
  /// tab keeps focus, so the strip never shows two tinted tabs.
  bool _showsFocus(int index) =>
      _focused == index &&
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_highlightModeChanged);
  }

  void _highlightModeChanged(FocusHighlightMode _) {
    if (_focused != null) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = DefaultTabController.of(context);
    if (identical(_controller, next)) return;
    _controller?.removeListener(_onTabChanged);
    _controller = next..addListener(_onTabChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightModeChanged);
    _controller?.removeListener(_onTabChanged);
    super.dispose();
  }

  void _onTabChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final selected = _controller?.index ?? 0;
    final labels = [
      l10n.callModels,
      l10n.callLanguage,
      l10n.callVoice,
      l10n.callSpeed,
      l10n.callLevel,
    ];
    final style = Theme.of(context).textTheme.labelLarge;
    final scaler = MediaQuery.textScalerOf(context);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: scaler,
    );
    // Each slot is its localized label plus the tab's two borders and nothing
    // else (the tab has no horizontal padding), rounded up: a label that fits
    // its slot never wraps, and five fit one row from 360 dp at the default
    // text size. App and OS text size still grow the compact minimum slot.
    const borderWidth = 1.0;
    var minimumWidth = scaler.scale(AppTypography.scaled(context, 64 / 14));
    for (final label in labels) {
      painter.text = TextSpan(text: label, style: style);
      painter.layout();
      final width = (painter.width + borderWidth * 2).ceilToDouble();
      if (width > minimumWidth) minimumWidth = width;
    }
    painter.dispose();
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = AppSpacing.xs;
        final columns = minimumWidth * 5 + gap * 4 <= constraints.maxWidth
            ? 5
            : 2;
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        // Models and Language are the longest English labels: give them the
        // first row's halves, then Voice/Speed/Level the second row's thirds.
        // This avoids needlessly tall wrapped words at large OS text scales.
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (var index = 0; index < labels.length; index++)
              SizedBox(
                width: columns == 5 || index < 2
                    ? width
                    : (constraints.maxWidth - gap * 2) / 3,
                child: Semantics(
                  selected: index == selected,
                  child: MouseRegion(
                    onEnter: (_) => setState(() => _hovered = index),
                    onExit: (_) => setState(() => _hovered = null),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        overlayColor: const WidgetStatePropertyAll(
                          Colors.transparent,
                        ),
                        onFocusChange: (focused) =>
                            setState(() => _focused = focused ? index : null),
                        onHighlightChanged: (pressed) =>
                            setState(() => _pressed = pressed ? index : null),
                        onTap: () => _controller?.animateTo(index),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 120),
                          curve: Curves.easeOut,
                          constraints: const BoxConstraints(minHeight: 34),
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            border: Border.all(
                              width: borderWidth,
                              color: index == selected
                                  ? colors.primary.withValues(alpha: 0.72)
                                  : colors.outlineVariant.withValues(
                                      alpha: 0.72,
                                    ),
                            ),
                            // Hover, press and focus must remain visible on the
                            // selected tab: a stronger tint than its fill.
                            color:
                                _hovered == index ||
                                    _pressed == index ||
                                    _showsFocus(index)
                                ? colors.primary.withValues(
                                    alpha: index == selected ? 0.26 : 0.10,
                                  )
                                : index == selected
                                ? colors.primary.withValues(alpha: 0.14)
                                : Colors.transparent,
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            labels[index],
                            textAlign: TextAlign.center,
                            style: style?.copyWith(
                              color: index == selected
                                  ? colors.onSurface
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _CallOptionsSheetState extends ConsumerState<_CallOptionsSheet> {
  /// A list tab's padding: its first row 16 px under the tabs, by the layer
  /// rule (owner, 2026-11-27, CALL-54.4 A).
  static const _tabContentPadding = EdgeInsets.fromLTRB(
    0,
    AppSpacing.md,
    0,
    AppSpacing.xs,
  );

  /// The Speed tab's slider page: 16 px under the tabs like every other
  /// tab's first content, in its own 24 px sides and bottom (owner,
  /// 2026-11-28, CALL-55.4 A; CALL-38).
  static const _speedPagePadding = EdgeInsets.fromLTRB(
    AppSpacing.lg,
    AppSpacing.md,
    AppSpacing.lg,
    AppSpacing.lg,
  );

  double? _speed;
  bool _cloudTts = false;
  String? _cloudVendor;

  /// Whether a cloud read-aloud model is chosen (null until read): it decides
  /// which languages the Language tab offers.
  bool? _cloudReadAloud;
  late String _language;

  @override
  void initState() {
    super.initState();
    _language = widget.language;
    final svc = ref.read(speechServiceProvider);
    final settings = ref.read(settingsRepoProvider);
    final providers = ref.read(providerRepoProvider);
    Future.microtask(() async {
      final values = await Future.wait([
        svc.callTtsSpeedPref(),
        svc.callUsesCloudTts(),
        svc.readAloudCloudChosen(),
      ]);
      final cloudRef = SpeechBackendResolver.parseCloudRef(
        await settings.getString(SpeechBackendResolver.kReadAloudModel),
      );
      final provider = cloudRef == null
          ? null
          : (await providers.allProviders())
                .where((p) => p.id == cloudRef.providerId)
                .firstOrNull;
      if (mounted) {
        setState(() {
          _speed = values[0] as double;
          _cloudTts = values[1] as bool;
          _cloudReadAloud = values[2] as bool;
          _cloudVendor = provider == null
              ? null
              : SpeechBackendResolver.vendorId(provider);
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Sized by AppPickerSheet like every picker, which also
    // keeps the last row clear of the home indicator.
    return DefaultTabController(
      length: 5,
      child: Column(
        children: [
          AppPickerHeader(title: AppLocalizations.of(context).chatOptions),
          // The layer rule's gaps (DESIGN.md §4): the tabs 8 px under the
          // bare title, which the header leaves, and each tab's first row
          // 16 px under them ([_tabContentPadding]). The sides stay 8 px,
          // the rule's named exception here, so the five tabs keep one row
          // from 360 dp (owner, 2026-11-27, CALL-54.4 A; REG-184 A).
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: _CallOptionsTabs(),
          ),
          Expanded(
            child: TabBarView(
              children: [
                _modelsTab(theme),
                _languageTab(theme),
                _CallVoiceTab(language: _language),
                _speedTab(theme),
                _levelTab(theme),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _languageTab(ThemeData theme) {
    final l10n = AppLocalizations.of(context);
    // Kokoro, the on-device voice, reads English only, so on-device read-aloud
    // offers English alone. A cloud read-aloud model offers Auto-detect and
    // every Call language, without checking which ones the chosen models
    // handle (owner, 2026-11-06).
    final cloud = _cloudReadAloud;
    if (cloud == null) return const SizedBox.shrink();
    // The id is the canonical pin the controller and the prompt branch on; the
    // label beside it is resolved so a Chinese UI does not list '中文 (Chinese)'
    // with an English gloss stapled on.
    final options = <(String, String)>[
      for (final id in cloud ? kCallLanguages : const ['en'])
        (id, callLanguageLabel(l10n, id)),
    ];
    return ListView(
      padding: _tabContentPadding,
      children: [
        for (final (id, label) in options)
          ListTile(
            selected: id == _language,
            // The theme's 16 px on both sides, so the ✓ ends where every
            // list's trailing ✓ and chevron do (owner, 2026-11-11, UNC-214).
            // The tick alone marks the choice (REG-232): the title keeps the
            // rows' text colour, where `selected` alone would draw it in the
            // primary blue, below 4.5:1 on the light sheet. `selected` still
            // tells screen readers.
            title: Text(
              label,
              style: TextStyle(
                color: theme.listTileTheme.titleTextStyle?.color,
              ),
            ),
            trailing: id == _language
                ? Icon(AppIcons.statusCheck, color: theme.colorScheme.primary)
                : null,
            onTap: () async {
              if (id == _language) return;
              setState(() => _language = id);
              await widget.onPickLanguage(id);
            },
          ),
      ],
    );
  }

  /// The Speed tab, its first line 16 px under the tabs in 24 px sides
  /// ([_speedPagePadding]), scrolling like the sheet's other tabs
  /// where the page is too short for it (a phone on its side, the largest
  /// text), so the slider and its hint are never cut off; where it fits it
  /// stays at the page's top (owner, 2026-11-11, CALL-38). A voice without
  /// speed control says so centred in the page, in those sides (CALL-39.1);
  /// its 16 px above and below keep it where it was, and it starts 16 px
  /// under the tabs only on a page too short to centre it (owner,
  /// 2026-11-28, CALL-55.4 A).
  Widget _speedTab(ThemeData theme) {
    final l10n = AppLocalizations.of(context);
    if (_cloudTts && _cloudVendor != 'openai' && _cloudVendor != 'elevenlabs') {
      return ScrollWhenShort(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.md,
          ),
          child: Text(l10n.callSpeedUnavailable, textAlign: TextAlign.center),
        ),
      );
    }
    final elevenLabs = _cloudTts && _cloudVendor == 'elevenlabs';
    final savedSpeed = _speed ?? 1.0;
    final speed = elevenLabs ? savedSpeed.clamp(0.7, 1.2) : savedSpeed;
    return SingleChildScrollView(
      padding: _speedPagePadding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            l10n.callSpeedDisplay(speed.toStringAsFixed(2)),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: AppSpacing.md),
          LabeledSpeedSlider(
            value: speed,
            min: elevenLabs ? 0.7 : 0.5,
            max: elevenLabs ? 1.2 : 2.0,
            divisions: elevenLabs ? 10 : 15,
            onChanged: (v) => setState(() => _speed = v),
            onChangeEnd: (v) =>
                ref.read(speechServiceProvider).setCallTtsSpeedPref(v),
          ),
          const SizedBox(height: AppSpacing.lg),
          Text(
            l10n.callSpeedHint,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: AppTypography.scaled(context, 0.9),
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _levelTab(ThemeData theme) {
    final l10n = AppLocalizations.of(context);
    final current = ref.watch(callLevelProvider);
    return ListView(
      padding: _tabContentPadding,
      children: [
        for (final level in CallLevel.values)
          ListTile(
            selected: level == current,
            // As on the Language tab, the tick alone marks the choice: the
            // title and the grey description keep the rows' colours.
            title: Text(
              callLevelTitle(l10n, level),
              style: TextStyle(
                color: theme.listTileTheme.titleTextStyle?.color,
              ),
            ),
            subtitle: Text(
              callLevelDescription(l10n, level),
              style: TextStyle(
                fontSize: AppTypography.scaled(context, 0.9),
                color: theme.listTileTheme.subtitleTextStyle?.color,
              ),
            ),
            trailing: level == current
                ? Icon(AppIcons.statusCheck, color: theme.colorScheme.primary)
                : null,
            onTap: () => widget.onPickLevel(level),
          ),
      ],
    );
  }

  /// Reply + grammar-check model pickers (moved here from the removed Call
  /// settings screen). Both default to following the app's chat model when
  /// unset; a chosen model shows a reset (×) to return to "follow chat model".
  Widget _modelsTab(ThemeData theme) {
    final l10n = AppLocalizations.of(context);
    final replyRef = ref.watch(callReplyModelRefProvider);
    final grammarRef = ref.watch(callGrammarModelRefProvider);
    // Only the model: a whole-state watch rebuilt the sheet at every Chat
    // change, streaming replies included (CALL-49 line 4, as TR-33).
    final chatRef = ref.watch(
      chatControllerProvider.select((state) => state.modelRef),
    );
    // Free talk chooses its model in its top bar and checks nothing, so these
    // are shown greyed, unchanged, with why (owner, 2026-11-24).
    final enabled = !callIsFreeTalk(
      ref.watch(callProvider),
      ref.watch(callLevelProvider),
    );
    return ListView(
      padding: _tabContentPadding,
      children: [
        if (!enabled)
          // The tab's first content, 16 px under the tabs as a row is.
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.xs,
            ),
            child: Text(
              l10n.callModelsFreeTalk,
              style: TextStyle(
                fontSize: AppTypography.scaled(context, 0.9),
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        _modelTile(
          icon: AppIcons.mic,
          title: l10n.callReplyModel,
          modelRef: replyRef,
          chatFallbackRef: chatRef,
          enabled: enabled,
          onPick: (r) => ref.read(callReplyModelRefProvider.notifier).set(r),
        ),
        _modelTile(
          icon: AppIcons.statusInfo,
          title: l10n.callGrammarModel,
          modelRef: grammarRef,
          chatFallbackRef: chatRef,
          enabled: enabled,
          onPick: (r) => ref.read(callGrammarModelRefProvider.notifier).set(r),
        ),
        // Pronunciation is NOT a "follow the chat model" setting: it sends
        // audio, so it stays off until chosen, and only a model that can hear
        // is eligible.
        _pronModelTile(enabled: enabled),
        Padding(
          padding: EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.sm,
            AppSpacing.md,
            0,
          ),
          child: Text(
            l10n.callModelsHint,
            style: TextStyle(
              fontSize: AppTypography.scaled(context, 0.9),
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.sm,
            AppSpacing.md,
            0,
          ),
          child: Text(
            l10n.callPronModelHint,
            style: TextStyle(
              fontSize: AppTypography.scaled(context, 0.9),
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  /// The pronunciation-model row.
  ///
  /// Differs from [_modelTile] in three ways, all deliberate: it has no
  /// chat-model fallback (unset means OFF, because this sends a recording to a
  /// provider), it can be cleared back to off, and the picker only offers models
  /// whose auto-detect probe found AUDIO INPUT support — a model that cannot hear
  /// would fail every request.
  Widget _pronModelTile({required bool enabled}) {
    final l10n = AppLocalizations.of(context);
    final pronRef = ref.watch(callPronModelRefProvider);
    final name = _modelValue(pronRef);
    final data = ref.watch(providersControllerProvider).asData?.value;
    final audioModels =
        data?.models.where((m) => m.caps.audioIn).toList() ?? const [];
    // The theme's tile icons keep their colour when a tile is disabled.
    final iconColor = enabled ? null : Theme.of(context).disabledColor;
    return ListTile(
      enabled: enabled,
      leading: Icon(AppIcons.voiceConversation, color: iconColor),
      title: Text(l10n.callPronModel),
      subtitle: Text(
        pronRef != null ? (name ?? pronRef) : l10n.callPronCloudOff,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pronRef != null)
            IconButton(
              tooltip: l10n.actionClear,
              icon: const Icon(AppIcons.close, size: 24),
              onPressed: enabled
                  ? () => ref.read(callPronModelRefProvider.notifier).set(null)
                  : null,
            ),
          Icon(AppIcons.chevron, color: iconColor),
        ],
      ),
      onTap: () {
        // Nothing to choose from is a configuration problem, not an empty list:
        // say how to fix it rather than opening a blank sheet.
        if (audioModels.isEmpty) {
          Report.info(
            'call',
            l10n.callPronModelNone,
            widgetRef: ref,
            warning: true,
          );
          return;
        }
        showAppPickerSheet<void>(
          context: context,
          builder: (context) => ModelPickerSheet(
            title: l10n.callPronModel,
            currentRef: pronRef ?? '',
            onSelected: (r) =>
                ref.read(callPronModelRefProvider.notifier).set(r),
            // Only models that can HEAR: the probe sets this, and most chat
            // models fail it.
            modelFilter: (m) => m.caps.audioIn,
          ),
        );
      },
    );
  }

  Widget _modelTile({
    required IconData icon,
    required String title,
    required String? modelRef,
    required String? chatFallbackRef,
    required ValueChanged<String?> onPick,
    bool enabled = true,
  }) {
    final l10n = AppLocalizations.of(context);
    final following = modelRef == null;
    final effectiveRef = modelRef ?? chatFallbackRef;
    final name = _modelValue(effectiveRef);
    final subtitle = following
        ? (name == null
              ? l10n.callFollowChatModel
              : l10n.callFollowChatModelWith(name))
        : (name ?? effectiveRef ?? '');
    // The theme's tile icons keep their colour when a tile is disabled.
    final iconColor = enabled ? null : Theme.of(context).disabledColor;
    return ListTile(
      enabled: enabled,
      leading: Icon(icon, color: iconColor),
      title: Text(title),
      subtitle: Text(subtitle),
      // Always a chevron — tapping the tile opens the model picker.
      trailing: Icon(AppIcons.chevron, color: iconColor),
      onTap: () {
        showAppPickerSheet<void>(
          context: context,
          builder: (context) => ModelPickerSheet(
            title: title,
            currentRef: effectiveRef ?? '',
            onSelected: onPick,
            // Only chat/LLM models power a Call — hide speech + image models.
            modelFilter: isChatModel,
          ),
        );
      },
    );
  }

  /// A configured model as **Model · Provider**, named as Providers & models
  /// and the model picker name it (XC-36, owner 2026-11-07); null when no
  /// configured model answers to [modelRef].
  String? _modelValue(String? modelRef) {
    final name = ref.watch(modelDisplayNameProvider(modelRef));
    final data = ref.watch(providersControllerProvider).asData?.value;
    if (modelRef == null || name == null || data == null) return null;
    final provider = modelProviderName(
      AppLocalizations.of(context),
      data,
      modelRef.substring(0, modelRef.indexOf('/')),
    );
    return '$name · $provider';
  }
}

/// Call's Voice tab for TTS + STT: the read-aloud voices, or, when the call's
/// language has no on-device voice and no cloud read-aloud model is chosen,
/// why none is listed and where to choose a cloud model (owner, REG-196.8).
class _CallVoiceTab extends ConsumerStatefulWidget {
  const _CallVoiceTab({required this.language});

  final String language;

  @override
  ConsumerState<_CallVoiceTab> createState() => _CallVoiceTabState();
}

class _CallVoiceTabState extends ConsumerState<_CallVoiceTab> {
  /// Read-aloud's availability for the call's language; null for English,
  /// which always has the on-device voice.
  Future<SpeechAvailability>? _availability;

  @override
  void initState() {
    super.initState();
    _check();
  }

  @override
  void didUpdateWidget(covariant _CallVoiceTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.language != widget.language) _check();
  }

  void _check() {
    _availability = hasOnDeviceReadAloud(widget.language)
        ? null
        : ref
              .read(speechServiceProvider)
              .ttsAvailability(language: widget.language);
  }

  @override
  Widget build(BuildContext context) {
    final availability = _availability;
    if (availability == null) return _picker();
    return FutureBuilder<SpeechAvailability>(
      future: availability,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const SizedBox.shrink();
        }
        if (snapshot.data?.remedy == SpeechRemedy.useCloudVoice) {
          return _remedy(context);
        }
        return _picker();
      },
    );
  }

  // Shared with the Voice & Speech settings picker, so this reflects whichever
  // read-aloud model is selected — cloud speakers included — instead of
  // offering the on-device voices while a cloud model is in use.
  Widget _picker() => const TtsVoicePicker(
    key: ValueKey(TtsVoicePreferenceScope.call),
    scope: TtsVoicePreferenceScope.call,
    padding: _CallOptionsSheetState._tabContentPadding,
  );

  /// Kokoro's English-only sentence, as the read-aloud warning words it, and
  /// the page where a cloud read-aloud model is chosen. The sheet closes first,
  /// so reopening it after the change shows the new voices.
  Widget _remedy(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        SettingsPathText(
          l10n.voiceReadAloudEnglishOnly(
            readAloudLanguageName(l10n, widget.language),
          ),
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        const SizedBox(height: AppSpacing.md),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton(
            onPressed: () {
              final router = GoRouter.of(context);
              Navigator.of(context).pop();
              router.push('/settings/voice');
            },
            child: Text(l10n.settingsVoice),
          ),
        ),
      ],
    );
  }
}
