import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/shell.dart' show kShellCompactBreakpoint;
import '../../core/list_search.dart';
import '../../data/repos/repos_provider.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../../services/ocr/ocr_service.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/file_picking.dart' show deletePhotoCopies;
import '../../ui/image_picking.dart';
import '../../ui/lost_photos.dart';
import '../../ui/on_screen_keyboard.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/dismiss_keyboard.dart';
import '../../ui/widgets/error_presenter.dart'
    show ErrorContext, cutOffReplyText;
import '../../ui/widgets/file_drop_target.dart';
import '../../ui/widgets/history_search_field.dart';
import '../../ui/widgets/image_pick_error.dart';
import '../../ui/widgets/menu_picker_field.dart';
import '../../ui/widgets/picture_paste.dart';
import '../../ui/widgets/screen_operation_scope.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/tool_app_bar_title.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/working_card_follow.dart';
import '../chat/chat_controller.dart' show chatControllerProvider;
import '../models/model_picker_sheet.dart';
import '../models/ocr_readiness.dart';
import '../models/ocr_readiness_notice.dart';
import '../providers/providers_controller.dart';
import '../tools/tool_hub_return.dart';
import 'card_list_scroll_arrow.dart';
import 'translate_card_bars.dart';
import 'translate_controller.dart';
import 'translate_image_card.dart';
import 'translate_read_aloud.dart';
import 'translate_scroll.dart';
import 'translate_settings.dart';

/// The Translate tool: text / voice / image → model → translation.
class TranslateScreen extends ConsumerStatefulWidget {
  const TranslateScreen({super.key});

  @override
  ConsumerState<TranslateScreen> createState() => _TranslateScreenState();
}

class _TranslateScreenState extends ConsumerState<TranslateScreen> {
  /// Whether Search shows above the cards; open again on coming back to a
  /// search left typed.
  late bool _searchOpen = ref
      .read(translateControllerProvider.notifier)
      .listSearch
      .isNotEmpty;

  /// Whether Search has anything to look through: a card with text or a
  /// picture. Only this answer is watched, so the page is not built again
  /// for each keystroke, streamed word or batch (TR-44).
  bool _hasHistory() => ref.watch(
    translateControllerProvider.select(
      (st) =>
          st.entries.any((entry) => !isBlankCard(entry)) ||
          st.imageEntries.any((entry) => entry.attachmentId != null),
    ),
  );

  void _toggleSearch() => setState(() => _searchOpen = !_searchOpen);

  late final TranslateController _controller = ref.read(
    translateControllerProvider.notifier,
  );
  final _listKey = GlobalKey<_TranslationListState>();

  /// Opens the model picker for the Translate model. Any chat model works.
  void _pickModel() {
    final current =
        ref.read(translateModelRefProvider) ??
        ref.read(chatControllerProvider).modelRef ??
        '';
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => ModelPickerSheet(
        title: AppLocalizations.of(context).translateModelTitle,
        currentRef: current,
        onSelected: (r) => ref.read(translateModelRefProvider.notifier).set(r),
        modelFilter: isChatModel,
      ),
    );
  }

  /// Display name for the toolbar model bar: the pinned Translate model, or the
  /// followed chat model, or a prompt to pick one.
  String? _modelName() {
    final ref0 =
        ref.watch(translateModelRefProvider) ??
        ref.watch(chatControllerProvider.select((state) => state.modelRef));
    if (ref0 == null || ref0.isEmpty) return null;
    final data = ref.watch(providersControllerProvider).asData?.value;
    if (data == null) return null;
    final slash = ref0.indexOf('/');
    if (slash < 0) return null;
    final pid = ref0.substring(0, slash), mid = ref0.substring(slash + 1);
    for (final m in data.models) {
      if (m.providerId == pid && m.id == mid) return m.displayName;
    }
    return null;
  }

  /// Where the language bar would leave the list less than a card's top bar
  /// and one line, it heads the list instead and scrolls away with the cards
  /// (owner, 2026-11-11, REG-242).
  static const double _listRoom = 96;

  /// The language bar's height, as last laid out: above the list or, while
  /// it heads the list, out of sight at the same width.
  double? _barHeight;

  /// Whether the bar heads the list ([_listRoom]), as the body's layout last
  /// decided it ([_TranslateBody]). Decided again only while no input
  /// method's window is up.
  bool _barInList = false;

  /// [_barInList] as the last build took it: the bar out of sight is kept
  /// from the focus.
  bool _barOutOfSight = false;

  /// Whether the list is tall enough for Search to stay above the cards
  /// ([HistorySearchField.pinnedMinHeight]), as last measured without an
  /// input method's window up.
  bool _searchPinnable = true;

  /// Has the focus while a field in the list (a card's or Search) has it.
  final _fieldScope = FocusNode(canRequestFocus: false, skipTraversal: true);

  /// What the last build measured from and folded: the page between the
  /// window's top inset and the keyboard, the toolbar's full height, and
  /// whether an input method's window was up.
  double _page = 0;
  double _toolbar = kToolbarHeight;
  bool _imeUp = false;
  ({bool bar, bool toolbar}) _folded = (bar: false, toolbar: false);
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _fieldScope.addListener(_refold);
  }

  @override
  void dispose() {
    _fieldScope
      ..removeListener(_refold)
      ..dispose();
    // Translations keep running: leaving a Translate page pushed over the
    // Tools hub must not cancel them (dictation ends with the scope below).
    _controller.settleEmptiedCards();
    super.dispose();
  }

  void _refold() {
    if (mounted) setState(() {});
  }

  /// After a frame laid the bar or a focused field out at a new size, or
  /// moved the bar: builds again if that changes what folds or what the
  /// focus may reach.
  void _measured() {
    if (_checking) return;
    _checking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checking = false;
      if (!mounted) return;
      if (_barOutOfSight != _barInList ||
          _fold(keyboardUp: onScreenKeyboardUp(context)) != _folded) {
        setState(() {});
      }
    });
  }

  /// The focused field in the list, as last laid out: its line's height and
  /// the whole field's.
  ({double line, double height})? _focusedField() {
    if (!_fieldScope.hasFocus) return null;
    final editable = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>();
    if (editable == null || !editable.renderEditable.hasSize) return null;
    RenderBox? field;
    editable.context.visitAncestorElements((element) {
      if (element.widget is! TextField) return true;
      final box = element.renderObject;
      if (box is RenderBox && box.hasSize) field = box;
      return false;
    });
    return (
      line: editable.renderEditable.preferredLineHeight,
      height: (field ?? editable.renderEditable).size.height,
    );
  }

  /// The keyboard fold, as Chat's, Draw's and the Workshop's header folds
  /// ([KeyboardFold]): while an on-screen keyboard is up for a field in the
  /// list and the page is too short for the toolbar, the bar and a line of
  /// the field, the bar folds; where the toolbar still leaves the field
  /// cut, the toolbar folds too. Both return when the keyboard closes; a
  /// bar heading the list scrolls with it instead (owner, 2026-11-11,
  /// TR-29). What it decides from doesn't change as it folds, so a fold
  /// never undoes itself.
  ({bool bar, bool toolbar}) _fold({required bool keyboardUp}) {
    final field = keyboardUp ? _focusedField() : null;
    if (field == null) return (bar: false, toolbar: false);
    final bar =
        !_barInList &&
        _page - _toolbar - (_barHeight ?? kMinInteractiveDimension) <
            field.line + AppSpacing.sm;
    final toolbar =
        (bar || _barInList) && _page - _toolbar < field.height + AppSpacing.sm;
    return (bar: bar, toolbar: toolbar);
  }

  @override
  Widget build(BuildContext context) {
    final back = toolBackLeading(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final keyboardUp = onScreenKeyboardUp(context);
        _imeUp = View.of(context).viewInsets.bottom > 0;
        // The shell gives a tab the height above the keyboard without its
        // inset; a page pushed over the shell still has it.
        _page =
            constraints.maxHeight -
            MediaQuery.viewInsetsOf(context).bottom -
            MediaQuery.paddingOf(context).top;
        _toolbar = toolModelToolbarHeight(
          ref.watch(uiTextSizeProvider),
          MediaQuery.textScalerOf(context),
        );
        final fold = _folded = _fold(keyboardUp: keyboardUp);
        _barOutOfSight = _barInList;
        final dropReady = ocrReadinessOrChecking(
          ref.watch(ocrReadinessProvider),
        ).isReady;
        final imeUp = _imeUp;
        return ScreenOperationScope(
          onLeave: _controller.cancelHiddenDictation,
          child: Scaffold(
            appBar: AppBar(
              // Folded, Back stays the system gesture, as in Chat.
              leading: fold.toolbar ? null : back,
              automaticallyImplyLeading: !fold.toolbar,
              leadingWidth: back != null ? topBarLeadingWidth(1) : null,
              toolbarHeight: fold.toolbar ? 0 : _toolbar,
              centerTitle: true,
              // Keep the model picker aligned with the other tools.
              title: fold.toolbar
                  ? null
                  : ToolModelTitle(
                      textScaler: MediaQuery.textScalerOf(context),
                      leadingWidth: back != null ? topBarLeadingWidth(1) : 0,
                      // Search.
                      trailingWidth: topBarLeadingWidth(1),
                      label:
                          _modelName() ??
                          AppLocalizations.of(context).modelSelect,
                      whole: _modelName() == null,
                      onTap: _pickModel,
                    ),
              actions: fold.toolbar
                  ? null
                  : [
                      TopBarCluster.actions(
                        children: [
                          HistorySearchToggle(
                            open: _searchOpen,
                            enabled: _hasHistory(),
                            onPressed: _toggleSearch,
                          ),
                        ],
                      ),
                    ],
            ),
            body: Focus(
              focusNode: _fieldScope,
              // A focused field growing or shrinking changes the list's
              // extent: the fold looks again.
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (_) {
                  if (keyboardUp) _measured();
                  return false;
                },
                // Clear of a side system bar or cutout, as the top bar; the
                // rail's side is already taken off by the shell (XC-46).
                child: SafeArea(
                  top: false,
                  bottom: false,
                  child: ClipRect(
                    child: _TranslateBody(
                      keepBarInList: imeUp ? _barInList : null,
                      onLaidOut: (barInList, barHeight) {
                        if (barInList == _barInList &&
                            (barHeight ?? _barHeight) == _barHeight) {
                          return;
                        }
                        _barInList = barInList;
                        _barHeight = barHeight ?? _barHeight;
                        _measured();
                      },
                      bar: fold.bar
                          ? null
                          : ExcludeFocus(
                              excluding: _barOutOfSight,
                              // Keep language controls full-size; a narrow
                              // bar takes two rows. Its pills 8 px under the
                              // top bar (the layer rule, DESIGN.md §4).
                              child: const Padding(
                                padding: EdgeInsets.only(
                                  top: AppSpacing.sm - _LanguageBar.slack,
                                ),
                                child: Center(child: _LanguageBar()),
                              ),
                            ),
                      // Built as it is laid out, after the bar, so it heads
                      // the list in the same frame the bar leaves.
                      list: LayoutBuilder(
                        // Files dragged over the list bring the blank card
                        // into view, where drops are offered at all (the
                        // drop zones' own rule).
                        builder: (context, constraints) {
                          // Search stays above the cards on a list as tall
                          // as the OCR tool's (the layer rule's Search
                          // line, DESIGN.md §4); an input method's window
                          // never moves it.
                          if (!imeUp) {
                            _searchPinnable =
                                constraints.maxHeight >=
                                HistorySearchField.pinnedMinHeight;
                          }
                          return FileDragObserver(
                            enabled: dropReady,
                            onEntered: () =>
                                _listKey.currentState?._revealDropInput(),
                            onEnded: () => _listKey.currentState?._endDrop(),
                            child: _TranslationList(
                              key: _listKey,
                              barInList: _barInList,
                              barAbove: !fold.bar && !_barInList,
                              searchOpen: _searchOpen,
                              searchPinned: !_barInList && _searchPinnable,
                              onCloseSearch: () =>
                                  setState(() => _searchOpen = false),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

enum _TranslateBodySlot { bar, list }

/// Translate's body: the language bar above the list, or the list alone,
/// the bar then heading it (owner, 2026-11-11, REG-242) or folded (TR-29:
/// no [bar]). Decided as the body is laid out: the bar first, at the body's
/// width; where it would leave the list less than
/// [_TranslateScreenState._listRoom], the list takes the whole body in the
/// same pass, so no frame shows the bar cut over an empty list. A bar
/// heading the list stays laid out out of sight (not painted, hit, read or
/// found by tests), at the width it would have above the list, so it
/// returns there when it fits. [keepBarInList]: the place kept while an
/// input method's window is up, so the keyboard never moves the bar.
/// [onLaidOut] hears the place and the bar's height before the list is laid
/// out, so a [LayoutBuilder] list builds with them: moving the bar always
/// changes the list's height (the bar is at least 50 px), so it builds again.
class _TranslateBody
    extends SlottedMultiChildRenderObjectWidget<_TranslateBodySlot, RenderBox> {
  const _TranslateBody({
    required this.bar,
    required this.list,
    required this.keepBarInList,
    required this.onLaidOut,
  });

  final Widget? bar;
  final Widget list;
  final bool? keepBarInList;
  final void Function(bool barInList, double? barHeight) onLaidOut;

  @override
  Iterable<_TranslateBodySlot> get slots => _TranslateBodySlot.values;

  @override
  Widget? childForSlot(_TranslateBodySlot slot) => switch (slot) {
    _TranslateBodySlot.bar => bar,
    _TranslateBodySlot.list => list,
  };

  @override
  _TranslateBodyElement createElement() => _TranslateBodyElement(this);

  @override
  _RenderTranslateBody createRenderObject(BuildContext context) =>
      _RenderTranslateBody(keepBarInList, onLaidOut);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTranslateBody renderObject,
  ) => renderObject
    ..keepBarInList = keepBarInList
    ..onLaidOut = onLaidOut;
}

/// Leaves a bar heading the list out of the onstage tree, as [Offstage].
class _TranslateBodyElement
    extends SlottedRenderObjectElement<_TranslateBodySlot, RenderBox> {
  _TranslateBodyElement(super.widget);

  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {
    final hidden = (renderObject as _RenderTranslateBody).barInList;
    visitChildren((child) {
      if (!hidden || child.slot != _TranslateBodySlot.bar) visitor(child);
    });
  }
}

class _RenderTranslateBody extends RenderBox
    with SlottedContainerRenderObjectMixin<_TranslateBodySlot, RenderBox> {
  _RenderTranslateBody(this._keepBarInList, this.onLaidOut);

  bool? _keepBarInList;
  set keepBarInList(bool? value) {
    if (value == _keepBarInList) return;
    _keepBarInList = value;
    markNeedsLayout();
  }

  void Function(bool barInList, double? barHeight) onLaidOut;

  /// The bar heads the list: this body lays it out but doesn't show it.
  bool get barInList => _barInList;
  bool _barInList = false;

  RenderBox? get _bar => childForSlot(_TranslateBodySlot.bar);
  RenderBox get _list => childForSlot(_TranslateBodySlot.list)!;

  /// The children shown, in paint order.
  Iterable<RenderBox> get _shown sync* {
    if (_bar case final bar? when !_barInList) yield bar;
    yield _list;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    size = constraints.biggest;
    final bar = _bar;
    double? barHeight;
    if (bar != null) {
      bar.layout(BoxConstraints(maxWidth: size.width), parentUsesSize: true);
      (bar.parentData! as BoxParentData).offset = Offset.zero;
      barHeight = bar.size.height;
    }
    final inList =
        _keepBarInList ??
        (barHeight != null &&
            barHeight + _TranslateScreenState._listRoom > size.height);
    if (inList != _barInList) {
      _barInList = inList;
      markNeedsSemanticsUpdate();
    }
    onLaidOut(inList, barHeight);
    // Taller than the body only while the keyboard keeps it above the list:
    // clipped there.
    final top = barHeight == null || inList
        ? 0.0
        : math.min(barHeight, size.height);
    _list.layout(
      BoxConstraints.tightFor(width: size.width, height: size.height - top),
    );
    (_list.parentData! as BoxParentData).offset = Offset(0, top);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in _shown) {
      context.paintChild(
        child,
        offset + (child.parentData! as BoxParentData).offset,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final child in _shown.toList().reversed) {
      final hit = result.addWithPaintOffset(
        offset: (child.parentData! as BoxParentData).offset,
        position: position,
        hitTest: (result, transformed) =>
            child.hitTest(result, position: transformed),
      );
      if (hit) return true;
    }
    return false;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) =>
      _shown.forEach(visitor);
}

/// A centered source ↔ target language bar for text and image translations.
///
/// Both pills take the wider one's width, so in one row Swap sits on the
/// bar's centre, and in two rows the target's row keeps Swap's room on its
/// end side, the pills stacked on one line; where equal pills wouldn't fit
/// one row but their own widths would, they keep those, and the row (owner,
/// 2026-11-11, REG-247 line 18 + TR-30 line 1). [inList]: the bar heads the
/// list instead of standing above it ([_barInList]), inside the list's own
/// padding, and its pills and Swap are controls Scroll to bottom keeps clear
/// of.
class _LanguageBar extends ConsumerWidget {
  const _LanguageBar({this.inList = false});

  final bool inList;

  /// Swap's slot: its 48 px target, right against the pills, with no gap
  /// outside it: the circle keeps 7 px each side (owner, 2026-11-11,
  /// XC-45.19).
  static const double _swapSlot = kMinInteractiveDimension;

  /// The room the bar keeps above and below its pills: Swap's 48 px target
  /// is that much taller, at each end, than a pill at the default text size
  /// (36 px). Kept at every size, so the layers around the bar measure
  /// their gaps from the pills: 8 px from the top bar to them and from them
  /// to Search, 16 px to the first card (the layer rule, DESIGN.md §4).
  static const double slack = (kMinInteractiveDimension - 36) / 2;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Only the two languages: a key typed or a word streamed into a card
    // doesn't build the bar and measure its names again (TR-47 line 9).
    final (sourceLanguage, targetLanguage) = ref.watch(
      translateControllerProvider.select((s) => (s.source, s.target)),
    );
    final ctl = ref.read(translateControllerProvider.notifier);
    final l10n = AppLocalizations.of(context);
    // An explicit empty destination disables translation; unset defaults to English.
    final target =
        targetLanguage ??
        ref.watch(translateTargetProvider) ??
        TranslateLang.en;
    Widget control(Widget child) =>
        inList ? TranslateCardControl(child: child) : child;

    final source = _LangPill(
      value: sourceLanguage,
      disabledLanguage: target,
      items: TranslateLang.values
          .where((language) => language != TranslateLang.empty)
          .toList(),
      name: l10n.translateSourceLanguage,
      emptyLabel: l10n.translateSourceNotSelected,
      onChanged: (v) => v == null ? null : ctl.setSource(v),
    );
    final targetPill = _LangPill(
      value: target,
      disabledLanguage: sourceLanguage,
      name: l10n.translateTargetLanguage,
      emptyLabel: l10n.translateTargetNotSelected,
      items: TranslateLang.targets,
      onChanged: (v) => ctl.setTarget(v),
    );
    final swap = control(
      SizedBox(
        width: _swapSlot,
        child: Center(
          child: IconButton(
            tooltip: l10n.translateActionSwap,
            icon: const RotatedBox(
              quarterTurns: 1,
              child: Icon(Icons.swap_calls),
            ),
            iconSize: 22,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
            style: IconButton.styleFrom(
              shape: const CircleBorder(),
              foregroundColor: context.appInk,
            ),
            onPressed: ctl.swapLanguages,
          ),
        ),
      ),
    );
    final sourceWidth = source.optionsWidth(context);
    final targetWidth = targetPill.optionsWidth(context);
    final equal = math.max(sourceWidth, targetWidth);
    Widget pill(Widget child, {bool above = true, bool below = true}) =>
        Padding(
          padding: EdgeInsets.only(
            top: above ? slack : 0,
            bottom: below ? slack : 0,
          ),
          child: control(child),
        );

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inList ? 0 : AppSpacing.md),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final room = constraints.maxWidth;
          if (sourceWidth + _swapSlot + targetWidth <= room) {
            // One row: equal pills where they fit, else their own widths.
            final width = 2 * equal + _swapSlot <= room ? equal : null;
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                pill(source.withWidth(width ?? sourceWidth)),
                swap,
                pill(targetPill.withWidth(width ?? targetWidth)),
              ],
            );
          }
          // Two rows, the target under the source and Swap's room kept
          // beside it; the bar grows with its names, never drawing them
          // smaller (XC-45 line 19).
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(child: pill(source.withWidth(equal))),
                  swap,
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: pill(targetPill.withWidth(equal), above: false),
                  ),
                  const SizedBox(width: _swapSlot),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _LangPill extends StatelessWidget {
  const _LangPill({
    required this.value,
    required this.items,
    required this.onChanged,
    required this.name,
    required this.emptyLabel,
    required this.disabledLanguage,
    this.width,
  });

  final TranslateLang? value;
  final List<TranslateLang?> items;
  final ValueChanged<TranslateLang?> onChanged;

  /// The pill's spoken name (Source or Target language); its value is the
  /// language shown.
  final String name;
  final String emptyLabel;
  final TranslateLang? disabledLanguage;

  /// At least this wide, to line up with the other pill.
  final double? width;

  bool get _empty => value == TranslateLang.empty;

  String Function(TranslateLang?) _label(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return (l) => l?.label(context) ?? l10n.translateActionSelect;
  }

  /// The pill's own width: its longest option ([MenuPickerField.optionsWidth]).
  double optionsWidth(BuildContext context) => MenuPickerField.optionsWidth(
    context,
    value: _empty ? null : value,
    items: items,
    itemLabel: _label(context),
  );

  _LangPill withWidth(double width) => _LangPill(
    value: value,
    items: items,
    onChanged: onChanged,
    name: name,
    emptyLabel: emptyLabel,
    disabledLanguage: disabledLanguage,
    width: width,
  );

  @override
  Widget build(BuildContext context) {
    return MenuPickerField<TranslateLang?>.pill(
      semanticLabel: _empty ? emptyLabel : name,
      value: _empty ? null : value,
      items: items,
      itemLabel: _label(context),
      itemEnabled: (l) => l != disabledLanguage,
      onChanged: onChanged,
      width: width,
      sizeToOptions: true,
      wrapLabel: true,
      borderSide: _empty
          ? BorderSide(color: Theme.of(context).colorScheme.error, width: 2)
          : null,
    );
  }
}

class _TranslationList extends ConsumerStatefulWidget {
  const _TranslationList({
    super.key,
    this.barInList = false,
    this.barAbove = false,
    required this.searchOpen,
    this.searchPinned = false,
    required this.onCloseSearch,
  });

  /// The language bar heads the list, above Search, and scrolls away with
  /// the cards (REG-242).
  final bool barInList;

  /// The language bar stands right above this list: the gap under it is
  /// measured from its pills ([_LanguageBar.slack]).
  final bool barAbove;

  /// Whether Search shows above the cards: the top bar's Search opens and
  /// closes it (owner, 2026-11-22, as Chat and Draw); closed, its text goes.
  final bool searchOpen;

  /// Search stays above the cards as they scroll; else it heads them, under
  /// the language bar heading them too (the layer rule's Search line,
  /// DESIGN.md §4).
  final bool searchPinned;

  /// Closes Search: its text was cleared here (a new card).
  final VoidCallback onCloseSearch;

  @override
  ConsumerState<_TranslationList> createState() => _TranslationListState();
}

class _TranslationListState extends ConsumerState<_TranslationList> {
  /// The list's place and Search live in the controller, so a page reopened
  /// from Tools looks as it was left, as the tab does.
  late final TranslateController _view = ref.read(
    translateControllerProvider.notifier,
  );
  late final _scrollController = ScrollController(
    initialScrollOffset: _view.listOffset,
  );
  final _showScrollToBottom = ValueNotifier<bool>(false);

  /// Whether a drag, a fling or an animated scroll is moving the list now:
  /// from its scroll's start to its end, as the list reports them.
  final _listMoving = ValueNotifier<bool>(false);

  /// The cards' controls, which Scroll to bottom keeps clear of.
  final _cardControls = TranslateCardControls();

  /// Bumped on every scroll of the list and change of its size, so the Move
  /// filter runs again over the Move containers they recompile, and Scroll to
  /// bottom checks its place.
  final _listChanges = ValueNotifier<int>(0);

  /// The card a screen reader's focus goes to next ([_focusCard]).
  final _readerFocus = ValueNotifier<_ReaderFocus?>(null);

  /// The list's last card as last built, and whether it is the blank card.
  ({String id, bool blank})? _endCard;

  /// Each listed card's widget as last made, with what it was made from:
  /// its entry (the controller keeps an unchanged entry as the same object),
  /// its place, whether it is dictated into, the camera and the controller.
  /// A card whose inputs are all the same is handed back as the same widget,
  /// which Flutter doesn't build again: a key typed or a word streamed into
  /// one card builds that card alone, not every card (TR-47 line 9).
  final _builtCards =
      <String, ({(Object, int, bool, bool, Object) inputs, Widget card})>{};

  /// Scroll to bottom was pressed and hasn't arrived: as it does, a screen
  /// reader's focus goes to the list's last card.
  bool _focusEndOnArrival = false;
  late final _search = TextEditingController(text: _view.listSearch);
  late String _query = _queryOf(_view.listSearch);

  static String _queryOf(String text) => text.trim().toLowerCase();

  /// A picture added is followed while it is translated (owner,
  /// 2026-11-24): the first of a pick or drop still being translated, or
  /// waiting to be; one stopped is done with.
  late final _follow = WorkingCardFollow(
    controller: _scrollController,
    isWorking: (id) => _phaseOf(id) == TranslatePhase.working,
    // A new card is idle until its run starts; a stopped one is idle too,
    // and the follow tells them apart by whether it saw the run.
    isWaiting: (id) => _phaseOf(id) == TranslatePhase.idle,
  );

  TranslatePhase? _phaseOf(String id) => ref
      .read(translateControllerProvider)
      .imageEntries
      .where((entry) => entry.id == id)
      .firstOrNull
      ?.phase;

  bool _pickingImages = false;
  bool _draggingImages = false;

  /// Keeps the blank card listed under Search for a moment after a drag
  /// ends, as its drop may still be on the way: GTK sends the drag's leave
  /// before the drop. A drag that just leaves expires here.
  Timer? _dropInputHold;
  static const _dropInputHoldTime = Duration(seconds: 1);

  /// Drops on the blank card still arriving ([_holdForDrop]).
  int _arrivingDrops = 0;

  /// The blank card, the one drop zone, is listed even if Search hides it.
  bool get _listsDropInput =>
      _draggingImages || _dropInputHold != null || _arrivingDrops > 0;

  /// Keeps the blank card listed until a drop on it is in, however long its
  /// files take to resolve or open: unlisting the card would lose the drop.
  void _holdForDrop(Future<void> received) {
    setState(() => _arrivingDrops++);
    unawaited(
      received.whenComplete(() {
        if (mounted) setState(() => _arrivingDrops--);
      }),
    );
  }

  /// The list's own scrolls to the bottom that are moving it now (scroll
  /// to bottom, Add, a drag's reveal), so [_onScroll] can tell them from
  /// the user's.
  int _ownScrolls = 0;

  /// Scroll to bottom, Add and a drag's reveal hold the list at the bottom
  /// while the last cards settle, until a scroll the list didn't make leaves
  /// it ([_onScroll]).
  bool _holdingBottom = false;

  /// Cards whose text was deleted by hand, settling once the move cannot be
  /// a jump (see [_settleWhenStill]).
  final _emptiedByHand = <String>{};

  /// Pointers down on the list, and dragged cards lifted into the overlay.
  final _presses = <int>{};
  int _liftedCards = 0;

  /// The card being edited: Search lists it whatever its text once its
  /// field has had the focus, so an edit that stops it matching doesn't
  /// take it, its field and the focus out of the list (owner, 2026-11-25,
  /// TR-44.9 A). Kept while the focus is anywhere in the card, its field or
  /// its own buttons, so Tab reaches them (owner, 2026-11-27, TR-47.7 A),
  /// and once it has left the card, until no press is down on the list: a
  /// press on one of its buttons takes the focus first on a desktop, and
  /// the button must still be there when the press ends.
  String? _editing;
  bool _editingFocused = false;

  /// Card [id]'s source field took or lost the focus.
  void _sourceFocusChanged(String id, bool focused) {
    if (!mounted) return;
    if (focused) {
      if (_editing != id || !_editingFocused) {
        setState(() {
          _editing = id;
          _editingFocused = true;
        });
      }
      return;
    }
    _settleWhenStill(id);
  }

  /// The focus entered card [id] or left it (its field and its buttons).
  void _cardFocusChanged(String id, bool focused) {
    if (!mounted || _editing != id) return;
    _editingFocused = focused;
    _endEditingWhenStill();
  }

  /// Search filters the card edited again once the focus has left it and
  /// no press is down.
  void _endEditingWhenStill() {
    if (!mounted || _editing == null || _editingFocused) return;
    if (_presses.isNotEmpty) return;
    setState(() => _editing = null);
  }

  /// Settles cards emptied by hand, [id] among them, once no card's field
  /// has focus, no press is down and no card is lifted. Moving a card
  /// rebuilds the cards below it, which would take a field's focus, and
  /// would point the reorder list's held indexes at other cards.
  void _settleWhenStill([String? id]) {
    if (id != null) _emptiedByHand.add(id);
    if (!mounted ||
        _emptiedByHand.isEmpty ||
        _presses.isNotEmpty ||
        _liftedCards > 0) {
      return;
    }
    // A card's field holds focus: the user moved straight into it.
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus?.findAncestorWidgetOfExactType<EditableText>() != null &&
        focus?.findAncestorWidgetOfExactType<_TextTranslationCard>() != null) {
      return;
    }
    final ids = [..._emptiedByHand];
    _emptiedByHand.clear();
    final ctl = ref.read(translateControllerProvider.notifier);
    for (final id in ids) {
      ctl.settleEmptiedCard(id);
    }
  }

  /// After this frame: a drag the press started has lifted its card by then.
  void _settleAfterFrame() {
    if (_emptiedByHand.isEmpty) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _settleWhenStill())
      ..ensureVisualUpdate();
  }

  void _pressEnded(PointerEvent event) {
    _presses.remove(event.pointer);
    _settleAfterFrame();
    // After the frame, once the press's tap has landed (on a field, which
    // takes the focus back, or on a button).
    if (_editing != null && !_editingFocused) {
      WidgetsBinding.instance
        ..addPostFrameCallback((_) => _endEditingWhenStill())
        ..ensureVisualUpdate();
    }
  }

  bool get _hasCamera =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  void _pickerError(Object error) {
    if (!mounted) return;
    reportImagePickError(context, ref, 'translate', ErrorContext.tool, error);
  }

  /// One pick, drop or paste adds at most the pictures the image history
  /// keeps: more would remove the first of the same pick as the later ones
  /// arrive, their requests spent. A warning says the first ones were added
  /// (owner, 2026-11-30, TR-54.10 A); a limit, not saved.
  void _sayImageLimit() {
    if (!mounted) return;
    Report.info(
      'translate',
      AppLocalizations.of(
        context,
      ).translateImageLimit(TranslateController.imageHistoryLimit),
      widgetRef: ref,
      warning: true,
    );
  }

  /// The `onAdded` of one pick or drop, told after each card it adds. Its
  /// images go to the bottom of the list, so its first card starts the
  /// follow, even from an older card higher up, and ends a hold on the
  /// bottom. Its later cards don't start it again: they are followed in
  /// turn only while it lasts, so a scroll meanwhile keeps the list where
  /// the user put it. A pick that adds nothing (cancelled or failed) leaves
  /// the list where it is.
  void Function(String id) _followNewImages() {
    var armed = false;
    return (id) {
      if (!mounted) return;
      if (!armed) {
        armed = true;
        _holdingBottom = false;
        _follow.start(id);
      } else {
        _follow.add(id);
      }
    };
  }

  void _clearSearch() {
    _search.clear();
    _view.listSearch = '';
    setState(() => _query = '');
    if (widget.searchOpen) widget.onCloseSearch();
  }

  @override
  void didUpdateWidget(_TranslationList old) {
    super.didUpdateWidget(old);
    // Closed from the top bar: its text goes.
    if (old.searchOpen && !widget.searchOpen && _search.text.isNotEmpty) {
      _search.clear();
      _view.listSearch = '';
      _query = '';
    }
  }

  /// Adds [images] as new cards at the bottom, telling [onAdded] after each.
  /// [ctl] saves them and adds their cards, so leaving the page meanwhile
  /// keeps every one.
  Future<void> _useImages(
    TranslateController ctl,
    List<PickedImage> images,
    void Function(String id) onAdded,
  ) async {
    if (images.isEmpty) return;
    if (mounted) _clearSearch();
    await ctl.addImages(images, onAdded: onAdded);
  }

  Future<void> _pickImages({bool camera = false}) async {
    if (_pickingImages) return;
    _pickingImages = true;
    final ctl = ref.read(translateControllerProvider.notifier)
      ..cancelDictation();
    unawaited(ref.read(ocrServiceProvider).prewarm());
    try {
      final settings = ref.read(settingsRepoProvider);
      final l10n = AppLocalizations.of(context);
      // Noted on Android while the picker is open (PLAT-41 A).
      final images = await pickingPhotosFor(
        settings,
        () => const LostPhotoPlace(LostPhotoTool.translate),
        () async => camera
            ? [
                if (await ImagePicker().pickImage(
                      source: ImageSource.camera,
                      maxWidth: 4096,
                    )
                    case final photo?)
                  // image_picker's copy goes once read (DATA-64 line 6).
                  await readPickedImage(
                    photo,
                  ).whenComplete(() => deletePhotoCopies([photo])),
              ]
            : await pickImages(
                l10n,
                settings: settings,
                limit: TranslateController.imageHistoryLimit,
                onOverLimit: _sayImageLimit,
              ),
      );
      await _useImages(ctl, images, _followNewImages());
    } catch (error) {
      _pickerError(error);
    } finally {
      _pickingImages = false;
    }
  }

  /// Files dropped on the blank card. Search may list that card only for the
  /// drag, so the drop clears it, as Choose image does. The whole drop is one
  /// follow, as a pick is.
  Future<void> _dropImage(List<XFile> files) async {
    final ctl = ref.read(translateControllerProvider.notifier);
    final follow = _followNewImages();
    _clearSearch();
    final limit = TranslateController.imageHistoryLimit;
    if (files.length > limit) _sayImageLimit();
    for (final file in files.take(limit)) {
      try {
        await _useImages(ctl, [await readPickedImage(file)], follow);
      } catch (error) {
        _pickerError(error);
      }
    }
  }

  /// Pictures pasted with Ctrl+V (⌘V): a card at the bottom for each, as
  /// dropped pictures make them. On-device OCR not ready opens its notice
  /// first, as Choose image does.
  Future<void> _pastePictures(List<XFile> pictures) async {
    if (!await ensureOcrReady(
      context,
      ref,
      unsupportedMessage: ocrUnsupportedOsMessage,
    )) {
      return;
    }
    if (mounted) await _dropImage(pictures);
  }

  /// Files dragged over the list: bring the blank card, the one drop zone,
  /// into view, under Search's results if Search has text. Search stays as
  /// it is, and no other card takes the drop.
  void _revealDropInput() {
    if (_draggingImages) return;
    _dropInputHold?.cancel();
    _dropInputHold = null;
    setState(() => _draggingImages = true);
    final ctl = ref.read(translateControllerProvider.notifier);
    if (!ref.read(translateControllerProvider).entries.any(isBlankCard)) {
      ctl.addEntry();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _draggingImages) unawaited(_scrollToBottom());
    });
  }

  void _endDrop() {
    if (!_draggingImages) return;
    _dropInputHold = Timer(_dropInputHoldTime, () {
      if (mounted) setState(() => _dropInputHold = null);
    });
    setState(() => _draggingImages = false);
  }

  /// Choose image / Take photo: picks when on-device OCR is ready, otherwise
  /// opens its readiness notice, whose action leads to the download.
  Future<void> _imageSource({bool camera = false}) async {
    if (!await ensureOcrReady(
      context,
      ref,
      unsupportedMessage: ocrUnsupportedOsMessage,
    )) {
      return;
    }
    if (mounted) await _pickImages(camera: camera);
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    // Photos the camera or photo picker handed back after Android ended
    // Buddy become cards as picked ones do (owner, 2026-11-30, PLAT-41 A).
    listenForLostPhotos(
      ref,
      tool: LostPhotoTool.translate,
      mounted: () => mounted,
      use: (photos) async {
        final images = [
          for (final file in photos.files) await readPickedImage(file),
        ];
        if (!mounted) return;
        await _useImages(
          ref.read(translateControllerProvider.notifier),
          images,
          _followNewImages(),
        );
      },
    );
  }

  @override
  void dispose() {
    _follow.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _showScrollToBottom.dispose();
    _listMoving.dispose();
    _listChanges.dispose();
    _readerFocus.dispose();
    _search.dispose();
    _dropInputHold?.cancel();
    super.dispose();
  }

  /// What [_listMoving] becomes once the frame in progress ends.
  bool? _movingAfterFrame;

  /// Sets [_listMoving]; a scroll the list starts or ends while a frame is
  /// laid out (a correction as its cards change size) takes effect after
  /// that frame, as rebuilding the arrow then is not allowed.
  void _setMoving(bool moving) {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _movingAfterFrame = null;
      _listMoving.value = moving;
      return;
    }
    final scheduled = _movingAfterFrame != null;
    _movingAfterFrame = moving;
    if (scheduled) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final value = _movingAfterFrame;
      _movingAfterFrame = null;
      if (mounted && value != null) _listMoving.value = value;
    });
  }

  /// Shows the scroll-to-bottom arrow while the list is more than 50 px from
  /// the bottom, and says whether it is.
  bool _updateScrollToBottom() {
    final pos = _scrollController.position;
    final awayFromBottom = pos.maxScrollExtent - pos.pixels > 50;
    // Update a ValueNotifier (NOT setState) so scrolling never rebuilds the
    // ListView — that rebuild re-ran the image FutureBuilders and caused the
    // jumpy scroll / overshoot.
    _showScrollToBottom.value = awayFromBottom;
    if (!awayFromBottom && _focusEndOnArrival) {
      _focusEndOnArrival = false;
      final end = _endCard;
      if (end != null) _focusCard(end.id, field: end.blank);
    }
    return awayFromBottom;
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    _view.listOffset = pos.pixels;
    // A scroll the image follow did not make ends it.
    _follow.scrolled();
    final awayFromBottom = _updateScrollToBottom();
    // Any scroll the list did not make itself (a drag, the wheel, the
    // keyboard, the scrollbar) that leaves the bottom ends a hold on the
    // bottom, so the list stays where the user put it. A drag or the wheel
    // can move it while one of the list's own scrolls is still under way:
    // they set the user's scroll direction.
    if (awayFromBottom &&
        (_ownScrolls == 0 || pos.userScrollDirection != ScrollDirection.idle)) {
      _holdingBottom = false;
      _focusEndOnArrival = false;
    }
  }

  void _ownScroll(bool moving) => _ownScrolls += moving ? 1 : -1;

  Future<void> _scrollToBottom() {
    _holdingBottom = true;
    return settleAtBottom(
      _scrollController,
      keepFollowing: () => mounted && _holdingBottom,
      moving: _ownScroll,
    );
  }

  /// Scroll to bottom, pressed: as the list arrives (the arrow goes), a
  /// screen reader's focus goes to the blank card's field, or to the last
  /// card. Otherwise it would fall back to the first control at the top of
  /// the view, often the cut-off Delete of the card above (TR-28 line 4).
  void _scrollToBottomFromArrow() {
    _focusEndOnArrival = true;
    unawaited(_scrollToBottom().whenComplete(() => _focusEndOnArrival = false));
  }

  /// Moves a screen reader's focus to card [id] once it is built: to its
  /// Move node, or with [field] to its source field. After a Move (to
  /// [movedTo] of [placed]) the reorderable list rebuilds the card, as it
  /// keys each item by its index too, and TalkBack's focus fell back to the
  /// top of the screen or to the card that took its place (TR-27 line 6).
  /// With a screen reader on, the moved card is also scrolled into view.
  /// One moved out of what the list has built is brought into view first: a
  /// Move to the start or end of a long list jumps there; any other, beside
  /// a card taller than the list builds around the view, brings in the edge
  /// of the card it [passed] (built, as it was next to the moved one) that
  /// the moved card now sits against, then the card itself. The request
  /// lapses after a few frames ([_ReaderFocus]).
  void _focusCard(
    String id, {
    bool field = false,
    int? movedTo,
    int? placed,
    String? passed,
    bool passedBelow = false,
  }) {
    final request = _ReaderFocus(
      id,
      field: field,
      reveal: movedTo != null && MediaQuery.accessibleNavigationOf(context),
      passed: passed,
      passedBelow: passedBelow,
    );
    _readerFocus.value = request;
    void bringIntoView() {
      if (!mounted || !request.open || movedTo == null) return;
      if (!_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (movedTo == 0) {
        position.jumpTo(position.minScrollExtent);
      } else if (movedTo == (placed ?? 0) - 1) {
        position.jumpTo(position.maxScrollExtent);
      } else if (request.passedTarget case final next?
          when next.attached && next.hasSize) {
        next.showOnScreen(
          rect: Rect.fromLTWH(
            0,
            request.passedBelow ? 0 : next.size.height,
            next.size.width,
            0,
          ),
        );
        // The card is built against that edge in the next frame.
        request.reveal = true;
      }
    }

    // The card is built in the frame after the Move; look in the next one.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => WidgetsBinding.instance
        ..addPostFrameCallback((_) => bringIntoView())
        ..ensureVisualUpdate(),
    );
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final st = ref.watch(translateControllerProvider);
    final ctl = ref.read(translateControllerProvider.notifier);
    // A card followed is kept in view as it changes.
    ref.listen(translateControllerProvider, (_, _) => _follow.update());
    final readiness = ocrReadinessOrChecking(ref.watch(ocrReadinessProvider));

    // A card edited and gone (deleted) is edited no more.
    if (_editing case final id? when !st.entries.any((e) => e.id == id)) {
      _editing = null;
      _editingFocused = false;
    }
    // Placed cards by their position, oldest first; the blank card last.
    // Search keeps the cards whose text matches, the blank card while a
    // drag lists it as the drop zone, a card while it is edited or
    // dictated into (TR-44.9 A), and a card being translated, with its
    // Stop, whose run starts by clearing what Search matched: it leaves
    // when the run ends if its new text doesn't match (owner, 2026-11-27,
    // TR-47.6 A, as the OCR tool's cards, TR-44.6 A). A picture's text is
    // what was read in it and its translations; one with none holds only
    // a status line ("No text found in the image.", "No text needed
    // translating."), which isn't its text (TR-47 line 8). A card matches
    // when every word typed is in its text, in any order (XC-73.6 A).
    final filter = ListSearch(_query);
    bool pictureMatches(ImageEntry entry) =>
        filter.isEmpty ||
        entry.phase == TranslatePhase.working ||
        (entry.boxes.isNotEmpty &&
            filter.matches([
              entry.resultText,
              for (final box in entry.boxes) ...[box.src, box.tgt],
            ]));
    final entries =
        <({String id, Object content, int order})>[
          for (final (index, entry) in st.entries.indexed)
            if (filter.matches([entry.source, entry.translation]) ||
                entry.phase == TranslatePhase.working ||
                (_listsDropInput && isBlankCard(entry)) ||
                entry.id == _editing ||
                (st.listening && st.listeningEntryId == entry.id))
              (id: entry.id, content: entry, order: index),
          for (final (index, entry) in st.imageEntries.indexed)
            if (entry.attachmentId != null && pictureMatches(entry))
              (id: entry.id, content: entry, order: st.entries.length + index),
        ]..sort((a, b) {
          final position = cardOrderOf(
            a.content,
          ).compareTo(cardOrderOf(b.content));
          return position != 0 ? position : a.order.compareTo(b.order);
        });
    final placed = entries
        .where((card) => cardOrderOf(card.content).isFinite)
        .length;
    _endCard = entries.isEmpty
        ? null
        : (id: entries.last.id, blank: isBlankCard(entries.last.content));
    // A card no longer listed is made afresh when it is again.
    final listedIds = {for (final card in entries) card.id};
    _builtCards.removeWhere((id, _) => !listedIds.contains(id));
    // + adds the blank card, of which there is never more than one; while
    // Search hides it, + closes Search and goes to it, adding none (owner,
    // 2026-11-25, TR-44.10 A).
    final hasBlank = st.entries.any(isBlankCard);
    final canAdd =
        !hasBlank || !entries.any((card) => isBlankCard(card.content));

    // The placed card just above the blank card: it can move only up, but
    // the framework offers it Move down and Move to the end too.
    final lastPlaced = placed > 0 && placed < entries.length
        ? placed - 1
        : null;

    // One rule for drag handles, callbacks and accessibility actions.
    bool canReorder(Object content) => canReorderCard(content);

    // The layers over the cards, each 8 px under the one above, and the
    // first card 16 px under the last (the layer rule, DESIGN.md §4): Search
    // above the list, or heading it with a language bar that does. The bar
    // keeps [_LanguageBar.slack] of its box above and below its pills.
    // No matches, under the field, is part of Search's layer: 8 px under it
    // (owner, 2026-11-18, REG-303.26 A). Also with only the empty input
    // card, as Scribe, Saved words and History say it (owner, 2026-11-18,
    // REG-303.23 A).
    final search = widget.searchOpen
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HistorySearchField(
                key: const ValueKey('translate.search'),
                controller: _search,
                autofocus: _search.text.isEmpty,
                onClose: widget.onCloseSearch,
                onChanged: (text) {
                  _view.listSearch = text;
                  setState(() => _query = _queryOf(text));
                },
              ),
              if (_query.isNotEmpty && placed == 0)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.sm),
                  child: Center(
                    child: Text(
                      l10n.historyNoMatches,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
            ],
          )
        : null;
    final pinned = search != null && widget.searchPinned;
    final listed = search != null && !pinned;
    // The room under the pills of a language bar right above the cards.
    final barUnder = search == null && (widget.barAbove || widget.barInList)
        ? _LanguageBar.slack
        : 0.0;

    // The room under the card at [index]: 16 px to the next card, and to
    // the +'s drawn disc under the last, whose target takes the rest.
    double cardGap(int index) => index == entries.length - 1
        ? AppSpacing.md - kCardListAddTargetInset
        : AppSpacing.md;

    // [newIndex] already accounts for the card's removal from [oldIndex].
    void reorder(int oldIndex, int newIndex) {
      if (oldIndex < 0 ||
          oldIndex >= entries.length ||
          !canReorder(entries[oldIndex].content)) {
        return;
      }
      newIndex = newIndex.clamp(0, placed - 1);
      if (newIndex == oldIndex) return;
      final rest = [...entries]..removeAt(oldIndex);
      final moved = entries[oldIndex].id;
      ctl.moveCard(
        moved,
        afterId: newIndex > 0 ? rest[newIndex - 1].id : null,
        beforeId: newIndex < placed - 1 ? rest[newIndex].id : null,
      );
      _focusCard(
        moved,
        movedTo: newIndex,
        placed: placed,
        passed: newIndex < oldIndex ? rest[newIndex].id : rest[newIndex - 1].id,
        passedBelow: newIndex < oldIndex,
      );
    }

    final list = DismissKeyboard(
      child: Stack(
        children: [
          _TranslateReorderSemantics(
            lastPlacedIndex: lastPlaced,
            onReorder: reorder,
            listChanges: _listChanges,
            child: ReorderableListView.builder(
              scrollController: _scrollController,
              // Bounded look-ahead retains stable heights without decoding history
              // far outside the viewport.
              scrollCacheExtent: ScrollCacheExtent.pixels(
                imageListCacheExtent(entries.length),
              ),
              // The header above the cards keeps the top's room. The + is
              // placed by its drawn disc, 16 px under the last card and over
              // the list's end, its 48 px target reaching into those gaps
              // (owner, 2026-11-28, XC-72.2 A). Beside the side rail the
              // list's end clears the system bar below the page (AGT-40.2).
              padding: withSystemBarBelow(
                context,
                const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  0,
                  AppSpacing.md,
                  AppSpacing.md - kCardListAddTargetInset,
                ),
              ),
              buildDefaultDragHandles: false,
              onReorderItem: reorder,
              // The lifted card casts a shadow from its own surface, not from
              // the gap kept under it. It is drawn in the overlay, outside the
              // screen's Material, so it brings its own for the text field.
              proxyDecorator: (child, index, animation) => AnimatedBuilder(
                animation: animation,
                builder: (context, child) => Stack(
                  children: [
                    Positioned.fill(
                      bottom: cardGap(index),
                      child: Material(
                        color: context.appSurface,
                        elevation:
                            6 * Curves.easeInOut.transform(animation.value),
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                    ),
                    Material(type: MaterialType.transparency, child: child),
                  ],
                ),
                child: _LiftedCard(
                  onLifted: () => _liftedCards++,
                  onDropped: () {
                    _liftedCards--;
                    _settleAfterFrame();
                  },
                  child: child,
                ),
              ),
              header: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.barInList)
                    const Padding(
                      key: ValueKey('translate.bar'),
                      padding: EdgeInsets.only(
                        top: AppSpacing.sm - _LanguageBar.slack,
                      ),
                      child: Center(child: _LanguageBar(inList: true)),
                    ),
                  if (listed)
                    Padding(
                      key: const ValueKey('translate.searchRow'),
                      padding: EdgeInsets.only(
                        top:
                            AppSpacing.sm -
                            (widget.barInList || widget.barAbove
                                ? _LanguageBar.slack
                                : 0),
                      ),
                      child: search,
                    ),
                  SizedBox(
                    height:
                        AppSpacing.md -
                        barUnder -
                        (entries.isEmpty ? kCardListAddTargetInset : 0),
                  ),
                ],
              ),
              footer: Center(
                key: const ValueKey('translate.add'),
                child: IconButton(
                  tooltip: l10n.actionAdd,
                  onPressed: canAdd
                      ? () {
                          _clearSearch();
                          if (!ref
                              .read(translateControllerProvider)
                              .entries
                              .any(isBlankCard)) {
                            ctl.addEntry();
                          }
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            _scrollToBottom();
                          });
                        }
                      : null,
                  iconSize: kCardListAddIconSize,
                  icon: const Icon(AppIcons.add),
                  style: IconButton.styleFrom(
                    shape: const CircleBorder(),
                    backgroundColor: canAdd
                        ? Theme.of(context).colorScheme.primaryContainer
                        : Colors.transparent,
                    foregroundColor: canAdd
                        ? Theme.of(context).colorScheme.onPrimaryContainer
                        : context.appHairline,
                  ),
                ),
              ),
              itemCount: entries.length,
              itemBuilder: (context, index) {
                final (:id, :content, order: _) = entries[index];
                // Just inside the framework's Move container, so a request
                // focuses that node, where a card's Moves are.
                return _ReaderFocusTarget(
                  key: ValueKey(('translate.card', id)),
                  id: id,
                  focus: _readerFocus,
                  child: Semantics(
                    key: ValueKey(id),
                    identifier: !canReorder(content)
                        ? _fixedCardSemantics
                        : index == lastPlaced
                        ? _lastPlacedCardSemantics
                        : '',
                    // A placed card's Moves are on the framework's container
                    // around it, with no name of its own: TalkBack read it
                    // from the handle and skipped it while the handle was
                    // out of view, as it is for a card coming in at the
                    // list's edge (TR-27 line 7). This name covers the
                    // whole card, so the container reads it whenever any of
                    // the card shows.
                    label: canReorder(content)
                        ? l10n.translateDragToReorder
                        : null,
                    // That stop has no action of its own, so TalkBack's
                    // double-tap on it fell through as a tap on the card's
                    // centre (on a text card, its microphone). A tap that
                    // does nothing takes it; the Moves are in its Actions.
                    onTap: canReorder(content) ? _ignoreTap : null,
                    // Keep field flags and callbacks out of the framework's
                    // Move-only container so removing it cannot remove
                    // editing.
                    child: Semantics(
                      container: true,
                      explicitChildNodes: true,
                      child: Padding(
                        padding: EdgeInsets.only(bottom: cardGap(index)),
                        // Keep the text card's ancestry stable when its first
                        // character turns the blank input into a placed card.
                        child: content is TranslationEntry
                            ? FileDropTarget(
                                hint: l10n.fileDropImageHint,
                                imagesOnly: true,
                                enabled:
                                    readiness.isReady && isBlankCard(content),
                                highlighted:
                                    _draggingImages && isBlankCard(content),
                                inset: EdgeInsets.zero,
                                onFiles: _dropImage,
                                onReceiving: _holdForDrop,
                                onError: (error, _) => _pickerError(error),
                                // The blank card takes a pasted picture
                                // too, when the clipboard holds no text.
                                child: PicturePaste.field(
                                  enabled: isBlankCard(content),
                                  onPictures: _pastePictures,
                                  child: _card(
                                    context,
                                    st,
                                    ctl,
                                    content,
                                    index,
                                    canReorder,
                                  ),
                                ),
                              )
                            : _follow.target(
                                id,
                                _card(
                                  context,
                                  st,
                                  ctl,
                                  content,
                                  index,
                                  canReorder,
                                ),
                              ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Positioned(
            top: 0,
            bottom: AppSpacing.md,
            left: AppSpacing.md,
            right: AppSpacing.md,
            child: CardListScrollToBottom(
              show: _showScrollToBottom,
              moving: _listMoving,
              listChanges: _listChanges,
              offset: () => _scrollController.hasClients
                  ? _scrollController.position.pixels
                  : null,
              controls: _cardControls,
              onPressed: _scrollToBottomFromArrow,
            ),
          ),
        ],
      ),
    );
    // A press on the list holds back cards emptied by hand (_settleWhenStill).
    final cards = Listener(
      onPointerDown: (event) => _presses.add(event.pointer),
      onPointerUp: _pressEnded,
      onPointerCancel: _pressEnded,
      child: NotificationListener<Notification>(
        onNotification: (notification) {
          if (notification
              case ScrollNotification(depth: 0) ||
                  ScrollMetricsNotification(depth: 0)) {
            if (notification is ScrollStartNotification) {
              _setMoving(true);
            } else if (notification is ScrollEndNotification) {
              _setMoving(false);
            }
            _listChanges.value++;
            // The list's size changes without a scroll too, first of all
            // when it opens: the arrow follows it as well.
            if (notification is ScrollMetricsNotification &&
                _scrollController.hasClients) {
              _updateScrollToBottom();
              _follow.update();
            }
          }
          return false;
        },
        child: TranslateCardControlScope(
          controls: _cardControls,
          // A picture pasted while no text field has focus makes a card, as
          // a dropped one does (owner, 2026-11-23).
          child: PicturePaste.region(
            onPictures: _pastePictures,
            onNoPicture: () => Report.info(
              'translate',
              l10n.clipboardNoPicture,
              context: context,
              warning: true,
            ),
            child: list,
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?(pinned
            ? Padding(
                key: const ValueKey('translate.searchRow'),
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.sm - (widget.barAbove ? _LanguageBar.slack : 0),
                  AppSpacing.md,
                  0,
                ),
                child: search,
              )
            : null),
        Expanded(child: cards),
      ],
    );
  }

  Widget _card(
    BuildContext context,
    TranslateState st,
    TranslateController ctl,
    Object content,
    int index,
    bool Function(Object) canReorder,
  ) {
    final listening =
        content is TranslationEntry &&
        st.listening &&
        st.listeningEntryId == content.id;
    final inputs = (content, index, listening, _hasCamera, ctl);
    final id = switch (content) {
      ImageEntry(:final id) || TranslationEntry(:final id) => id,
      _ => '',
    };
    if (_builtCards[id] case final built? when built.inputs == inputs) {
      return built.card;
    }
    final Widget card;
    if (content is ImageEntry) {
      card = TranslateImageCard(
        entry: content,
        reorderIndex: index,
        canReorder: canReorder(content),
      );
    } else {
      final entry = content as TranslationEntry;
      card = _TextTranslationCard(
        entry: entry,
        reorderIndex: index,
        canReorder: canReorder(entry),
        working: entry.phase == TranslatePhase.working,
        listening: listening,
        onSourceEdited: (val) {
          ctl.setSourceText(entry.id, val);
        },
        onTranslate: () {
          ctl.translate(entry.id);
        },
        onStop: () => ctl.cancelText(entry.id),
        onDictateToggle: () {
          final now = ref.read(translateControllerProvider);
          if (now.listening && now.listeningEntryId == entry.id) {
            ctl.stopDictation();
          } else {
            ctl.startDictation(entry.id);
          }
        },
        onClearSource: () => ctl.clearEntry(entry.id),
        onClearTranslation: () => ctl.clearTranslation(entry.id),
        onSourceFocusChanged: (focused) =>
            _sourceFocusChanged(entry.id, focused),
        onFocusChanged: (focused) => _cardFocusChanged(entry.id, focused),
        onDelete: () => ctl.deleteEntry(entry.id),
        onChooseImage: _imageSource,
        onTakePhoto: _hasCamera ? () => _imageSource(camera: true) : null,
      );
    }
    _builtCards[id] = (inputs: inputs, card: card);
    return card;
  }
}

/// A text translation card. Side by side (source left, translation right) on
/// a wide window; stacked (source above, translation below) on a compact one,
/// as a mirror of the side-by-side card: each pane keeps its bar on its outer
/// edge, and the divider carries translate at its start, the reorder handle in
/// its middle and delete at its end.
class _TextTranslationCard extends ConsumerStatefulWidget {
  const _TextTranslationCard({
    required this.entry,
    required this.reorderIndex,
    required this.canReorder,
    required this.working,
    required this.listening,
    required this.onSourceEdited,
    required this.onTranslate,
    required this.onStop,
    required this.onDictateToggle,
    required this.onClearSource,
    required this.onClearTranslation,
    required this.onSourceFocusChanged,
    required this.onFocusChanged,
    required this.onDelete,
    required this.onChooseImage,
    required this.onTakePhoto,
  });

  final TranslationEntry entry;

  /// The card's index in the reorderable list, for its drag handle.
  final int reorderIndex;
  final bool canReorder;
  final bool working;
  final bool listening;
  final ValueChanged<String> onSourceEdited;
  final VoidCallback onTranslate;
  final VoidCallback onStop;
  final VoidCallback onDictateToggle;
  final VoidCallback onClearSource;
  final VoidCallback onClearTranslation;

  /// The source field took or lost the focus: a card emptied by hand
  /// settles once it has lost it, and Search lists the card while it has it
  /// (TR-44.9 A).
  final ValueChanged<bool> onSourceFocusChanged;

  /// The focus entered the card or left it, its field and its own buttons:
  /// Search lists the card edited while the focus is in it (TR-47.7 A).
  final ValueChanged<bool> onFocusChanged;
  final VoidCallback onDelete;
  final VoidCallback onChooseImage;

  /// Null where the device has no camera.
  final VoidCallback? onTakePhoto;

  @override
  ConsumerState<_TextTranslationCard> createState() =>
      _TextTranslationCardState();
}

class _TextTranslationCardState extends ConsumerState<_TextTranslationCard> {
  // Keep the action and its stop in the same 48 px target, with a 34 px circle.
  static const double _centerGutter = 48;
  static const double _circleBtn = TranslateDeleteButton.size;

  /// The dictation microphone's icon, and its Stop's ring at rest.
  static const double _micIconSize = 20;

  /// The whole card's minimum height, bottom bar included.
  static const double _minCardHeight = 168;

  /// The gap between a stacked pane's text and the divider row. The divider's
  /// 34 px circles fill more of their 48 px slots than the bars' icons do, so
  /// this is wider than [kTranslateCardBarGap]: each text then sits the same
  /// visible distance (about 26 px) from the buttons above and below it.
  static const double _stackedDividerGap = AppSpacing.md;

  /// A stacked text's inset from the card's content edges: its start lines up
  /// with the translate circle's left edge and its end with the delete
  /// circle's right edge, each centred in a 48 px slot at the divider's ends.
  static const double _stackedTextInset =
      (kTranslateCardBarHeight - TranslateDeleteButton.size) / 2;
  late final TextEditingController _editInput = TextEditingController(
    text: widget.entry.source,
  );
  late final FocusNode _sourceFocus = FocusNode()..addListener(_onSourceFocus);
  int _speechReset = 0;

  bool get _canTranslate =>
      !widget.working && _editInput.text.trim().isNotEmpty;

  /// The translate arrow remains active whenever source text exists, including
  /// after completion or cancellation, so the same action can retry. It points
  /// at the translation: right when side by side, down when stacked. Its 48 px
  /// target is one of the card's controls, which Scroll to bottom keeps clear
  /// of.
  Widget _buildTranslateButton(BuildContext context, {required bool down}) =>
      TranslateCardControl(
        child: SizedBox.square(
          dimension: kTranslateCardBarHeight,
          child: Center(
            child: StopFocusHandoff(
              child: _translateArrowOrStop(context, down: down),
            ),
          ),
        ),
      );

  Widget _translateArrowOrStop(BuildContext context, {required bool down}) {
    final l10n = AppLocalizations.of(context);
    if (widget.working) {
      return CircleStopButton(onStop: widget.onStop, diameter: _circleBtn);
    }
    final canTranslate = _canTranslate;
    return IconButton(
      tooltip: l10n.navTranslate,
      icon: down
          ? const RotatedBox(
              quarterTurns: 1,
              child: Icon(AppIcons.translateArrow),
            )
          : const Icon(AppIcons.translateArrow),
      iconSize: 22,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(
        width: _circleBtn,
        height: _circleBtn,
      ),
      style: IconButton.styleFrom(
        shape: const CircleBorder(),
        backgroundColor: canTranslate
            ? Theme.of(context).colorScheme.primary
            : Colors.transparent,
        foregroundColor: canTranslate
            ? Theme.of(context).colorScheme.onPrimary
            : context.appHairline,
      ),
      onPressed: canTranslate
          ? () {
              widget.onTranslate();
            }
          : null,
    );
  }

  /// Whether the card has no text: its delete is greyed.
  bool get _empty =>
      _editInput.text.trim().isEmpty && widget.entry.translation.trim().isEmpty;

  Widget _deleteButton() =>
      TranslateDeleteButton(onPressed: _empty ? null : widget.onDelete);

  Widget _dragHandle(Axis axis) => TranslateDragHandle(
    index: widget.reorderIndex,
    enabled: widget.canReorder,
    axis: axis,
  );

  @override
  void initState() {
    super.initState();
    _editInput.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant _TextTranslationCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entry.source != _editInput.text) {
      _editInput.removeListener(_onTextChanged);
      _editInput.text = widget.entry.source;
      _editInput.addListener(_onTextChanged);
    }
  }

  @override
  void dispose() {
    _editInput.removeListener(_onTextChanged);
    _editInput.dispose();
    _sourceFocus.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    widget.onSourceEdited(_editInput.text);
  }

  void _onSourceFocus() {
    widget.onSourceFocusChanged(_sourceFocus.hasFocus);
  }

  /// The source top bar: image, camera, dictation, clear and copy.
  Widget _sourceBar(AppLocalizations l10n, double width) {
    final dictationStop = CircleStopButton.forIcon(
      iconSize: _micIconSize,
      onStop: widget.onDictateToggle,
      spinning: false,
    );
    return _BarActions(
      width: width,
      // Dictation's Stop takes the + slot while folded.
      folded: widget.listening ? dictationStop : null,
      actions: [
        IconButton(
          tooltip: l10n.ocrActionChooseImage,
          icon: Icon(AppIcons.attachPhoto, color: context.appSecondaryText),
          onPressed: widget.onChooseImage,
        ),
        if (widget.onTakePhoto case final takePhoto?)
          IconButton(
            tooltip: l10n.ocrActionTakePhoto,
            icon: Icon(AppIcons.attachCamera, color: context.appSecondaryText),
            onPressed: takePhoto,
          ),
        StopFocusHandoff(
          child: widget.listening
              ? dictationStop
              : IconButton(
                  // Plain words (owner, 2026-11-22: was "Voice input (STT)").
                  tooltip: l10n.settingsVoiceVoiceInput,
                  icon: const Icon(AppIcons.mic),
                  iconSize: _micIconSize,
                  onPressed: widget.onDictateToggle,
                ),
        ),
        IconButton(
          tooltip: l10n.actionClear,
          icon: const Icon(AppIcons.close),
          iconSize: 18,
          style: IconButton.styleFrom(
            foregroundColor: context.appSecondaryText,
          ),
          // Greyed while there is nothing to clear: no text, and no
          // dictation into the card, which it would stop (owner,
          // 2026-11-27, XC-71.5 A).
          onPressed: _editInput.text.isEmpty && !widget.listening
              ? null
              : () {
                  // Clear the visible input too (the controller state clear
                  // alone doesn't reset this local field).
                  setState(() => _speechReset++);
                  _editInput.clear();
                  widget.onClearSource();
                },
        ),
        CopyButton(text: _editInput.text, compact: true),
      ],
    );
  }

  /// The translation's top bar: Read, then Clear and Copy. Read stays out of
  /// the + on a narrow card, so its Stop stays in view while it reads.
  Widget _targetBar(AppLocalizations l10n, double width) => _BarActions(
    width: width,
    lead: [
      TranslateReadAloud(
        key: ValueKey(_speechReset),
        text: widget.entry.translation,
        // Greyed while the card translates, a re-run keeping its earlier
        // translation included: the next words would end its reading. It
        // keeps its place, as Copy does on an empty pane (owner, 2026-11-30,
        // XC-73.5 A).
        enabled: !widget.working,
        localeId:
            (widget.entry.translationLanguage ??
                    ref.watch(
                      translateControllerProvider.select((s) => s.target),
                    ) ??
                    ref.watch(translateTargetProvider) ??
                    TranslateLang.en)
                .name,
        compact: true,
      ),
    ],
    actions: [
      IconButton(
        tooltip: l10n.actionClear,
        icon: const Icon(AppIcons.close),
        iconSize: 18,
        style: IconButton.styleFrom(foregroundColor: context.appSecondaryText),
        // Greyed only while its pane shows nothing at all (no words, no
        // red line, no "Stopped") and no translation runs, which it would
        // stop: a tap removes either line (owner, 2026-11-27, XC-71.5 A;
        // XC71.5-ERROR C).
        onPressed:
            widget.entry.translation.isEmpty &&
                widget.entry.phase != TranslatePhase.error &&
                !widget.entry.stopped &&
                !widget.working
            ? null
            : widget.onClearTranslation,
      ),
      CopyButton(text: widget.entry.translation, compact: true),
    ],
  );

  /// The source field. [fill] stretches it over a side-by-side pane; stacked,
  /// it grows with its text instead.
  Widget _sourcePane(
    AppLocalizations l10n,
    double fontSize, {
    required bool fill,
  }) => TextField(
    controller: _editInput,
    focusNode: _sourceFocus,
    maxLines: null,
    expands: fill,
    textInputAction: TextInputAction.newline,
    textAlignVertical: TextAlignVertical.top,
    style: TextStyle(fontSize: fontSize, color: context.appSecondaryText),
    decoration: InputDecoration.collapsed(hintText: l10n.translateInputHint),
    contextMenuBuilder: appTextContextMenu,
  );

  /// The style the translation is drawn with, over the [DefaultTextStyle]
  /// as [SelectableText] merges it.
  TextStyle _translationStyle(double fontSize) {
    final style = TextStyle(
      fontSize: fontSize,
      color: context.appInk,
      fontWeight: FontWeight.w500,
    );
    return widget.entry.translationLanguage == TranslateLang.ja
        ? AppTypography.japanese(style)
        : style;
  }

  /// The translation. [fill] bounds it to a side-by-side pane; stacked, it
  /// grows with its text instead. While it waits for its first words it
  /// shows no spinner, only the translation it had, which they replace
  /// (owner, 2026-11-28, TR-01 A): the spinning Stop in the arrow's place
  /// says the card is being translated (owner, 2026-11-27, TR-47.6 A's
  /// note).
  Widget _targetPane(
    AppLocalizations l10n,
    double fontSize, {
    required bool fill,
  }) {
    final entry = widget.entry;
    final text = SelectableText(
      entry.translation,
      style: _translationStyle(fontSize),
      contextMenuBuilder: appTextContextMenu,
    );
    return Align(
      alignment: Alignment.topLeft,
      child: Column(
        mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // A failure's line first: over a translation kept from before
          // the run, the translation's own cut-off line comes back after a
          // restart (TR-01 A). A run cut with no words over a kept
          // translation shows its cut-off line as a failure's (owner,
          // 2026-11-29, TR01-READINGS B). Thinking that used the output
          // limit says so, as in the OCR tool (owner, 2026-11-28, TR-49.5 A).
          if (entry.phase == TranslatePhase.error)
            Text(
              entry.error ??
                  cutOffReplyText(
                    l10n,
                    entry.finishReason,
                    thinkingUsedOutputLimit: entry.thinkingUsedOutputLimit,
                  ) ??
                  l10n.translateErrorFailed,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          if (entry.stopped)
            Text(
              l10n.actionStopped,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          if (entry.translation.isNotEmpty) fill ? Flexible(child: text) : text,
        ],
      ),
    );
  }

  /// The card's surface: the same small inset above the top bar and below the
  /// bottom bar, so the two bars mirror each other.
  Widget _surface(Widget child) => Container(
    decoration: BoxDecoration(
      color: context.appSurface,
      borderRadius: BorderRadius.circular(AppRadius.md),
    ),
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.md,
      kTranslateCardBarInset,
      AppSpacing.md,
      kTranslateCardBarInset,
    ),
    child: child,
  );

  /// Source left, translation right. Both bars sit on top; the divider runs
  /// from translate, past the reorder handle, to the delete in the bottom bar.
  Widget _sideBySide(AppLocalizations l10n, double fontSize, double width) {
    // A pane's width, for fitting its top bar: the card less its horizontal
    // padding and the centre gutter, split between two panes.
    final paneWidth = (width - 2 * AppSpacing.md - _centerGutter) / 2;
    return _surface(
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight:
                  _minCardHeight -
                  2 * kTranslateCardBarInset -
                  kTranslateCardBarGap -
                  kTranslateCardBarHeight,
            ),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // LEFT: the source top bar over the source pane.
                  Expanded(
                    child: Column(
                      children: [
                        _sourceBar(l10n, paneWidth),
                        const SizedBox(height: kTranslateCardBarGap),
                        Expanded(
                          child: _sourcePane(l10n, fontSize, fill: true),
                        ),
                      ],
                    ),
                  ),
                  // CENTRE: translate in the top bar, then the divider down
                  // to the bottom bar, cut around the reorder handle.
                  SizedBox(
                    width: _centerGutter,
                    child: Column(
                      children: [
                        _buildTranslateButton(context, down: false),
                        const SizedBox(height: kTranslateCardBarGap),
                        Expanded(
                          child: TranslateCardDivider(
                            axis: Axis.vertical,
                            handle: _dragHandle(Axis.vertical),
                          ),
                        ),
                      ],
                    ),
                  ),
                  // RIGHT: the translation's top bar over its pane.
                  Expanded(
                    child: Column(
                      children: [
                        _targetBar(l10n, paneWidth),
                        const SizedBox(height: kTranslateCardBarGap),
                        Expanded(
                          child: _targetPane(l10n, fontSize, fill: true),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: kTranslateCardBarGap),
          TranslateCardBottomBar(onDelete: _empty ? null : widget.onDelete),
        ],
      ),
    );
  }

  /// Source above, translation below: the side-by-side card turned a quarter.
  /// The source bar is the top bar and the translation's the bottom bar; the
  /// divider between the panes carries translate (pointing down) at its left,
  /// the reorder handle in its middle and delete at its right.
  Widget _stacked(AppLocalizations l10n, double fontSize, double width) {
    final barWidth = width - 2 * AppSpacing.md;
    // An empty translation keeps one line of room, as the source field does,
    // so a blank card's two halves match: measured in the style the
    // translation is drawn with (owner, 2026-11-11, TR-30.5).
    final linePainter = TextPainter(
      text: TextSpan(
        text: ' ',
        style: DefaultTextStyle.of(
          context,
        ).style.merge(_translationStyle(fontSize)),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final oneLine = linePainter.height;
    linePainter.dispose();
    return _surface(
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sourceBar(l10n, barWidth),
          const SizedBox(height: kTranslateCardBarGap),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: _stackedTextInset),
            child: _sourcePane(l10n, fontSize, fill: false),
          ),
          const SizedBox(height: _stackedDividerGap),
          SizedBox(
            height: kTranslateCardBarHeight,
            child: Row(
              children: [
                _buildTranslateButton(context, down: true),
                Expanded(
                  child: TranslateCardDivider(
                    axis: Axis.horizontal,
                    handle: _dragHandle(Axis.horizontal),
                  ),
                ),
                SizedBox.square(
                  dimension: kTranslateCardBarHeight,
                  child: Center(child: _deleteButton()),
                ),
              ],
            ),
          ),
          const SizedBox(height: _stackedDividerGap),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: _stackedTextInset),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: oneLine),
              child: _targetPane(l10n, fontSize, fill: false),
            ),
          ),
          const SizedBox(height: kTranslateCardBarGap),
          _targetBar(l10n, barWidth),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final fontSize = ref.watch(uiTextSizeProvider);
    // Stacked where the shell uses its bottom bar: a phone, or a narrow window.
    final stacked = MediaQuery.sizeOf(context).width <= kShellCompactBreakpoint;
    // Takes no focus itself: it tells when the focus is anywhere in it.
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: widget.onFocusChanged,
      child: LayoutBuilder(
        builder: (context, constraints) => stacked
            ? _stacked(l10n, fontSize, constraints.maxWidth)
            : _sideBySide(l10n, fontSize, constraints.maxWidth),
      ),
    );
  }
}

/// A Translate card's top-bar actions, each in a 48 px slot. Their gaps shrink
/// from [_maxGap] toward [_minGap] to fit [width]; when even [_minGap] does not
/// fit, one + holds [actions] and opens to show them below it, like Chat's
/// attachment +, so the bar stays one row, the bottom bar's height.
class _BarActions extends StatefulWidget {
  const _BarActions({
    required this.width,
    required this.actions,
    this.lead = const [],
    this.folded,
  });

  final double width;
  final List<Widget> actions;

  /// Kept in the bar, before the +, when [actions] fold: an action whose own
  /// Stop must stay in view while it runs (Read).
  final List<Widget> lead;

  /// Takes the + slot while the actions are folded and closed, so work started
  /// from inside them (dictation) keeps its Stop in view.
  final Widget? folded;

  @override
  State<_BarActions> createState() => _BarActionsState();
}

class _BarActionsState extends State<_BarActions> {
  static const double _slot = kTranslateCardBarHeight;
  static const double _maxGap = 16;
  static const double _minGap = 4;
  bool _open = false;

  /// An action's 48 px slot, one of the card's controls, which Scroll to
  /// bottom keeps clear of.
  Widget _slotted(Widget child) => TranslateCardControl(
    child: SizedBox.square(
      dimension: _slot,
      child: Center(child: child),
    ),
  );

  /// One row of [items], their gaps shrunk to fit [widget.width].
  Widget _row(List<Widget> items) {
    final n = items.length;
    final spare = widget.width - n * _slot;
    final gap = n < 2 ? 0.0 : (spare / (n - 1)).clamp(_minGap, _maxGap);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < n; i++) ...[
          if (i > 0) SizedBox(width: gap),
          _slotted(items[i]),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final actions = widget.actions;
    final all = [...widget.lead, ...actions];
    final n = all.length;
    if (n < 2 || widget.width - n * _slot >= (n - 1) * _minGap) {
      return _row(all);
    }
    final l10n = AppLocalizations.of(context);
    final folded = widget.folded;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _row([
          ...widget.lead,
          StopFocusHandoff(
            child: folded != null && !_open
                ? folded
                : IconButton(
                    tooltip: _open
                        ? l10n.translateHideActions
                        : l10n.translateShowActions,
                    onPressed: () => setState(() => _open = !_open),
                    icon: AnimatedRotation(
                      // 45 degrees turns the + into a close mark.
                      turns: _open ? 0.125 : 0,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                      child: Icon(
                        AppIcons.addAttachment,
                        color: context.appSecondaryText,
                      ),
                    ),
                  ),
          ),
        ]),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _open
              ? Wrap(
                  alignment: WrapAlignment.center,
                  spacing: _minGap,
                  runSpacing: _minGap,
                  children: [for (final action in actions) _slotted(action)],
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// The dragged card in the overlay. It reports when it is lifted and when it
/// leaves, dropped or cancelled: the span in which the reorder list holds the
/// drag's indexes.
class _LiftedCard extends StatefulWidget {
  const _LiftedCard({
    required this.onLifted,
    required this.onDropped,
    required this.child,
  });

  final VoidCallback onLifted;
  final VoidCallback onDropped;
  final Widget child;

  @override
  State<_LiftedCard> createState() => _LiftedCardState();
}

class _LiftedCardState extends State<_LiftedCard> {
  @override
  void initState() {
    super.initState();
    widget.onLifted();
  }

  @override
  void dispose() {
    widget.onDropped();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A request to move a screen reader's focus to card [id]
/// (`_TranslationListState._focusCard`). It lapses [_frames] frames after
/// it is made, counted as they are drawn rather than on the clock, so a slow
/// frame doesn't lose it and a card built later doesn't take the focus then.
class _ReaderFocus {
  _ReaderFocus(
    this.id, {
    required this.field,
    required this.reveal,
    this.passed,
    this.passedBelow = false,
  }) {
    _count();
  }

  final String id;

  /// To the card's source field, not its Move node.
  final bool field;

  /// Scroll the card into view too.
  bool reveal;

  /// After a Move, the card it passed: below it for a Move up
  /// ([passedBelow]), above it for a Move down.
  final String? passed;
  final bool passedBelow;

  /// The card [passed] as last built.
  RenderBox? passedTarget;

  /// Sent (or found with no screen reader to send it to).
  bool done = false;

  /// A Move's focus goes in its fourth frame at the latest (the card is
  /// built, or brought into view two frames later and built in the next).
  static const _frames = 10;
  var _framesLeft = _frames;

  /// Counts the frames, asking for each until it is done or lapses.
  void _count() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (done || --_framesLeft <= 0) return;
        _count();
      })
      ..ensureVisualUpdate();
  }

  bool get open => !done && _framesLeft > 0;
}

/// Sends a screen reader's focus to its card when [focus] asks for card
/// [id], in the frame after the request, or after the card is built.
class _ReaderFocusTarget extends SingleChildRenderObjectWidget {
  const _ReaderFocusTarget({
    super.key,
    required this.id,
    required this.focus,
    required super.child,
  });

  final String id;
  final ValueListenable<_ReaderFocus?> focus;

  @override
  _RenderReaderFocusTarget createRenderObject(BuildContext context) =>
      _RenderReaderFocusTarget(id, focus);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderReaderFocusTarget renderObject,
  ) {
    renderObject
      ..id = id
      ..focus = focus;
  }
}

class _RenderReaderFocusTarget extends RenderProxyBox {
  _RenderReaderFocusTarget(this.id, this._focus);

  String id;

  ValueListenable<_ReaderFocus?> _focus;
  set focus(ValueListenable<_ReaderFocus?> value) {
    if (identical(value, _focus)) return;
    if (attached) {
      _focus.removeListener(_check);
      value.addListener(_check);
    }
    _focus = value;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _focus.addListener(_check);
    _check();
  }

  @override
  void detach() {
    _focus.removeListener(_check);
    super.detach();
  }

  void _check() {
    final request = _focus.value;
    if (request == null || !request.open) return;
    // The card a Move passed: its latest build, which the request brings in
    // if the moved card isn't built.
    if (request.passed == id) request.passedTarget = this;
    if (request.id != id) return;
    // After this frame's semantics are sent, so the event names the node a
    // screen reader has; this render object has none of its own, so it goes
    // to the framework's Move container around it.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!attached || !identical(request, _focus.value) || !request.open) {
          return;
        }
        request.done = true;
        if (request.reveal) showOnScreen();
        final target = request.field ? _field(this) ?? this : this;
        target.sendSemanticsEvent(const FocusSemanticEvent());
      })
      ..ensureVisualUpdate();
  }

  /// The first editable field below [node].
  static RenderEditable? _field(RenderObject node) {
    RenderEditable? found;
    node.visitChildren((child) {
      found ??= child is RenderEditable && !child.readOnly
          ? child
          : _field(child);
    });
    return found;
  }
}

const _fixedCardSemantics = 'translate.nonReorderableCard';
const _lastPlacedCardSemantics = 'translate.lastPlacedCard';

/// A placed card's "Drag to reorder" stop's tap: nothing.
void _ignoreTap() {}

/// Flutter's reorder list adds actions outside itemBuilder, even to items
/// without a drag handle, and offers the card above the blank one Moves down
/// that have nowhere to go. Own that part of the semantics tree while
/// retaining the card's editable fields and buttons, and its stable widget
/// ancestry, so every Move a screen reader lists moves the card.
class _TranslateReorderSemantics extends SingleChildRenderObjectWidget {
  const _TranslateReorderSemantics({
    required this.lastPlacedIndex,
    required this.onReorder,
    required this.listChanges,
    required super.child,
  });

  /// The placed card just above the blank card, if any: it moves only up.
  final int? lastPlacedIndex;
  final void Function(int oldIndex, int newIndex) onReorder;

  /// Fires on every scroll of the list and change of its size, which
  /// recompile the Move containers below.
  final Listenable listChanges;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTranslateReorderSemantics(
        lastPlacedIndex,
        onReorder,
        WidgetsLocalizations.of(context),
        listChanges,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTranslateReorderSemantics renderObject,
  ) {
    renderObject
      ..lastPlacedIndex = lastPlacedIndex
      ..onReorder = onReorder
      ..localizations = WidgetsLocalizations.of(context)
      ..listChanges = listChanges;
  }
}

class _RenderTranslateReorderSemantics extends RenderProxyBox {
  _RenderTranslateReorderSemantics(
    this._lastPlacedIndex,
    this.onReorder,
    this._localizations,
    this._listChanges,
  );

  void Function(int oldIndex, int newIndex) onReorder;

  int? get lastPlacedIndex => _lastPlacedIndex;
  int? _lastPlacedIndex;
  set lastPlacedIndex(int? value) {
    if (value == _lastPlacedIndex) return;
    _lastPlacedIndex = value;
    markNeedsSemanticsUpdate();
  }

  WidgetsLocalizations get localizations => _localizations;
  WidgetsLocalizations _localizations;
  set localizations(WidgetsLocalizations value) {
    if (value == _localizations) return;
    _localizations = value;
    markNeedsSemanticsUpdate();
  }

  /// Each Move container is a semantics boundary of its own, so a scroll or
  /// a change of the list's size recompiles it below this node, with the
  /// framework's Moves back, unless this node is rebuilt in the same frame:
  /// it then runs after them.
  Listenable get listChanges => _listChanges;
  Listenable _listChanges;
  set listChanges(Listenable value) {
    if (value == _listChanges) return;
    if (attached) {
      _listChanges.removeListener(markNeedsSemanticsUpdate);
      value.addListener(markNeedsSemanticsUpdate);
    }
    _listChanges = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _listChanges.addListener(markNeedsSemanticsUpdate);
  }

  @override
  void detach() {
    _listChanges.removeListener(markNeedsSemanticsUpdate);
    super.detach();
  }

  /// The framework's own upward Moves for the last placed card, as it offers
  /// them to every card but the first.
  Map<CustomSemanticsAction, VoidCallback> _upwardMoves() {
    final index = _lastPlacedIndex;
    if (index == null || index == 0) return const {};
    return {
      CustomSemanticsAction(label: _localizations.reorderItemToStart): () =>
          onReorder(index, 0),
      CustomSemanticsAction(label: _localizations.reorderItemUp): () =>
          onReorder(index, index - 1),
    };
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = true;
  }

  @override
  void assembleSemanticsNode(
    SemanticsNode node,
    SemanticsConfiguration config,
    Iterable<SemanticsNode> children,
  ) {
    void ownMoves(SemanticsNode child) {
      final data = child.getSemanticsData();
      final descendants = <SemanticsNode>[];
      // The card's rule is marked on the framework's Move container itself,
      // or on the node just inside it that the item's own Semantics forms.
      var rule = data.identifier;
      child.visitChildren((descendant) {
        descendants.add(descendant);
        final marker = descendant.getSemanticsData().identifier;
        if (marker == _fixedCardSemantics ||
            marker == _lastPlacedCardSemantics) {
          rule = marker;
        }
        ownMoves(descendant);
        return true;
      });
      // This is the framework's reorder-action container, not the card's
      // field/button nodes. It contributes only Moves: none for a fixed card,
      // only the upward ones for the last placed card. Its custom actions are
      // read from their ids: while the list animates a scroll, the Scrollable
      // blocks user actions, so the node reports no customAction then.
      if (data.customSemanticsActionIds?.isNotEmpty != true) return;
      final moves = switch (rule) {
        _fixedCardSemantics => const <CustomSemanticsAction, VoidCallback>{},
        _lastPlacedCardSemantics => _upwardMoves(),
        _ => null,
      };
      if (moves == null) return;
      final own = SemanticsConfiguration()
        ..isBlockingUserActions = !data.hasAction(SemanticsAction.customAction);
      if (data.identifier.isNotEmpty) own.identifier = data.identifier;
      if (moves.isNotEmpty) own.customSemanticsActions = moves;
      child.updateWith(
        config: own,
        childrenInInversePaintOrder: descendants.reversed.toList(),
      );
    }

    for (final child in children) {
      ownMoves(child);
    }
    super.assembleSemanticsNode(node, config, children);
  }
}
