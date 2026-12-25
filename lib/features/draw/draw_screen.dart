import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:material_ui/material_ui.dart';

import '../../data/attachments/attachment_store_provider.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/image/image.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_registry.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/file_picking.dart' show deletePhotoCopies;
import '../../ui/image_picking.dart';
import '../../ui/lost_photos.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/actions_pager_footer.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/capability_bar.dart';
import '../../ui/widgets/composer_shell.dart';
import '../../ui/widgets/config_panel_widgets.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/dismiss_keyboard.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/file_drop_target.dart';
import '../../ui/widgets/following_list_view.dart';
import '../../ui/widgets/form_dialog.dart';
import '../../ui/widgets/growing_input_field.dart';
import '../../ui/widgets/history_drawer_page.dart';
import '../../ui/widgets/image_pick_error.dart';
import '../../ui/widgets/image_viewer_button.dart';
import '../../ui/widgets/keyboard_fold.dart';
import '../../ui/widgets/menu_back_entry.dart';
import '../../ui/widgets/menu_keyboard_focus.dart';
import '../../ui/widgets/message_bubble.dart';
import '../../ui/widgets/options_dropdown_height.dart';
import '../../ui/widgets/primary_action_button.dart';
import '../../ui/widgets/save_image_action.dart';
import '../../ui/widgets/settings_paths.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/text_search.dart';
import '../../ui/widgets/thinking_indicator.dart';
import '../../ui/widgets/tool_app_bar_title.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/version_pager.dart';
import '../agents/agent_bar_button.dart';
import '../agents/agents_controller.dart';
import '../chat/chat_composer.dart' show PendingAttachmentProgress;
import '../chat/chat_image_picker.dart';
import '../chat/chat_skills.dart';
import '../models/model_picker_sheet.dart';
import '../models/model_setup_button.dart';
import '../providers/providers_controller.dart';
import '../report/content_report.dart';
import '../settings/widgets/settings_section.dart';
import '../share/share_conversation.dart';
import '../share/share_page.dart';
import '../tools/tool_hub_return.dart';
import '../voice/mic_button.dart';
import 'annotation_editor.dart';
import 'draw_attachment_image.dart';
import 'draw_controller.dart';
import 'draw_failure_panel.dart';
import 'draw_history_drawer.dart';
import 'draw_lightbox.dart';
import 'draw_missing_picture.dart';
import 'draw_skills.dart';
import 'draw_thumbnail.dart';
import 'image_viewer_page.dart';

String _imageOptionLabel(AppLocalizations l10n, String? value) =>
    value == null ? '—' : displayImageOption(l10n, value);

class DrawScreen extends ConsumerStatefulWidget {
  const DrawScreen({super.key});

  @override
  ConsumerState<DrawScreen> createState() => _DrawScreenState();
}

class _DrawScreenState extends ConsumerState<DrawScreen> {
  final TextEditingController _promptController = TextEditingController();
  final FocusNode _promptFocus = FocusNode();
  final FollowingListController _listCtl = FollowingListController();

  /// The header's keyboard fold (see build), as Chat's, with the footer's
  /// key: the gap, notes and prompt box below the pictures keep their state
  /// (focus, an open + panel, a recording) as a short window moves them
  /// into the pictures' page, and as the first picture comes in or a new
  /// canvas clears them.
  late final _fold = KeyboardFold(input: _promptFocus, onChanged: _refold);

  /// The empty canvas's Providers & models button, measured for the setup's
  /// fold of the model row (see build).
  final _setupKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _promptController.addListener(_onPromptChanged);
    _listCtl.searchBarHeight.addListener(_refold);
  }

  void _refold() {
    if (mounted) setState(() {});
  }

  /// Pushes user edits into the controller. Guarded so it does nothing when the
  /// text already matches the draft — this breaks the feedback loop where a
  /// programmatic sync (in [build]) would otherwise re-enter the controller.
  void _onPromptChanged() {
    final ctl = ref.read(drawControllerProvider.notifier);
    if (ref.read(drawControllerProvider).draft.prompt !=
        _promptController.text) {
      ctl.setPrompt(_promptController.text);
    }
  }

  @override
  void dispose() {
    // Generation and titles belong to the controller: leaving a Draw page
    // pushed over the Tools hub must not cancel a billed image.
    _promptController.removeListener(_onPromptChanged);
    _listCtl.searchBarHeight.removeListener(_refold);
    _listCtl.dispose();
    _fold.dispose();
    _promptController.dispose();
    _promptFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(drawControllerProvider);

    // A Draw page pushed over the Tools hub (Draw not on the bar) has Back.
    final showBack = isPushedToolPage(context);

    // Sync the field when the draft prompt changed externally (retry / Insert).
    // Done via a post-frame callback so we never mutate the controller (through
    // the text listener) during build — which Riverpod forbids and which was
    // crashing the screen and dropping the size/aspect controls.
    if (_promptController.text != state.draft.prompt) {
      final target = state.draft.prompt;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_promptController.text == target) return;
        final sel = _promptController.selection;
        _promptController.value = _promptController.value.copyWith(
          text: target,
          selection: sel.isValid && sel.end <= target.length
              ? sel
              : TextSelection.collapsed(offset: target.length),
        );
      });
    }

    final themeFontSize = ref.watch(uiTextSizeProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        // The shell's rail consumes window width; fit to this Draw panel, as
        // Chat does.
        final isNarrow = constraints.maxWidth < 600;
        ToolHeaderBars header({required bool foldedModel}) => ToolHeaderBars(
          themeFontSize: themeFontSize,
          textScaler: MediaQuery.textScalerOf(context),
          configBar: _DrawCapabilityBar(compact: isNarrow),
          modelBar: const _DrawModelPicker(),
          inToolbar: true,
          foldedConfig: isNarrow,
          foldedModel: foldedModel,
          leadingActions: [
            if (showBack) const ToolBackButton(),
            Builder(
              builder: (context) => TopBarIconButton(
                tooltip: l10n.chatHistory,
                icon: const Icon(AppIcons.history),
                onPressed: () {
                  _promptFocus.unfocus();
                  Scaffold.of(context).openDrawer();
                },
              ),
            ),
            TopBarIconButton(
              tooltip: l10n.drawNewCanvas,
              icon: const Icon(AppIcons.newCanvas),
              onPressed: ref.read(drawControllerProvider.notifier).newCanvas,
            ),
          ],
          trailingActions: [
            FollowingListSearchButton(
              controller: _listCtl,
              enabled: state.attempts.isNotEmpty,
            ),
            TopBarIconButton(
              tooltip: l10n.chatOutline,
              icon: const Icon(AppIcons.outline),
              color: state.attempts.isNotEmpty
                  ? null
                  : Theme.of(
                      context,
                    ).colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
              onPressed: _listCtl.showOutline,
            ),
          ],
        );

        final room = threeConversationLines(context, themeFontSize);
        // With an on-screen keyboard up for the prompt box or Search in a
        // window too short for the whole header, three lines of the pictures
        // and the box (a phone on its side), the model row folds, and the
        // toolbar too where the page still can't show the box's field whole,
        // as in Chat ([KeyboardFold]); both return when the keyboard closes.
        // While Search is open in a window too short to show a line of the
        // pictures' page under its bar, they fold the same way; both return
        // when Search closes or the room comes back (coordinator,
        // 2026-11-11). With the keyboard up for Search, that keeps the
        // search field above it. The shell gives this panel the height
        // above the keyboard without its inset; a page pushed over the shell
        // still has it.
        final page =
            constraints.maxHeight -
            MediaQuery.viewInsetsOf(context).bottom -
            MediaQuery.paddingOf(context).top;
        final line = room / 3;
        final fullHeader = header(foldedModel: false).preferredSize.height;
        final foldedHeader = header(foldedModel: true).preferredSize.height;
        // Before the first picture and without a model, the model row (its
        // Select image model button, with no model to offer) folds too where
        // the strip above the box can't show the setup's Providers & models
        // button whole, and the page stays one page then, as in Chat (owner,
        // 2026-11-12, REG-247.22).
        final foldForFieldOrSearch =
            _fold.foldsRows(
              context,
              page: page,
              header: fullHeader,
              room: room,
            ) ||
            _listCtl.searchLeavesNoLine(page - fullHeader, line);
        final foldForSetup =
            !foldForFieldOrSearch &&
            state.attempts.isEmpty &&
            state.draft.modelRef == null &&
            _fold.foldsRowsForSetup(
              page: page,
              header: fullHeader,
              setup: _setupKey,
            );
        final foldModel = foldForFieldOrSearch || foldForSetup;
        final keyboardFoldsToolbar = _fold.foldsToolbar(
          context,
          page: page,
          header: foldedHeader,
          rowsFolded: foldModel,
        );
        final foldToolbar =
            keyboardFoldsToolbar ||
            _listCtl.searchLeavesNoLine(page - foldedHeader, line);
        // Where even that leaves the field cut, the gap under the box folds
        // last, as in Chat.
        final foldFootGap = _fold.foldsFootGap(
          context,
          page: page,
          toolbarFolded: keyboardFoldsToolbar,
        );
        final headerBars = header(foldedModel: foldModel);

        // Below the pictures, or at the foot of the one page it makes with
        // them on a window too short for three lines of them, as in Chat.
        final footer = _fold.footer(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: AppSpacing.sm),
              // Padded, centred and quiet as the note under it (REG-247.6).
              if (state.modelUnavailable)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    0,
                    AppSpacing.md,
                    AppSpacing.xs,
                  ),
                  child: Text(
                    l10n.drawModelFallback,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              // References a model can't take, or else a mask it can't:
              // removing the references removes their mask too.
              if (state.referencesUnsupported || state.maskUnsupported)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    0,
                    AppSpacing.md,
                    AppSpacing.xs,
                  ),
                  child: Text(
                    state.referencesUnsupported
                        ? l10n.drawReferencesUnsupportedNote
                        : l10n.drawMaskUnsupportedNote,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              _Composer(
                state: state,
                promptController: _promptController,
                promptFocus: _promptFocus,
                onSend: _listCtl.armAutoFollow,
                foldFootGap: foldFootGap,
              ),
            ],
          ),
        );

        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            titleSpacing: 0,
            toolbarHeight: foldToolbar ? 0 : kToolbarHeight,
            // Kept, with its buttons' state, while folded, and laid out at
            // its own height there, out of sight, as Chat's.
            flexibleSpace: Visibility(
              visible: !foldToolbar,
              maintainState: true,
              child: OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: double.infinity,
                child: SafeArea(child: headerBars),
              ),
            ),
            bottom: foldToolbar
                ? const PreferredSize(
                    preferredSize: Size.zero,
                    child: SizedBox.shrink(),
                  )
                : headerBars.toolbarBottom,
          ),
          drawer: const DrawHistoryDrawer(),
          // On a pushed page the left edge swipes back, and where Android
          // takes the edge for its Back gesture Back wins; History opens
          // from its button there.
          drawerEnableOpenDragGesture:
              !showBack && historyDrawerEdgeDrag(context),
          body: DismissKeyboard(
            child: Focus(
              focusNode: _fold.scope,
              child: state.attempts.isEmpty
                  ? EmptyConversationPage(
                      footer: footer,
                      room: room,
                      onePage: foldForSetup,
                      placeholder: (minHeight) => _DrawEmptyState(
                        hasModel: state.draft.modelRef != null,
                        setupKey: _setupKey,
                        minHeight: minHeight,
                      ),
                    )
                  : FollowingListView<DrawAttempt>(
                      controller: _listCtl,
                      items: state.attempts,
                      idOf: (a) => a.id,
                      outlineOf: (a) => a.request.prompt,
                      searchCountOf: (a, query) =>
                          plainSearchCount(a.request.prompt, query),
                      itemBuilder: (context, attempt, flash) =>
                          _AttemptCard(attempt: attempt, flash: flash),
                      // Its prompt's bubble draws 8 px down the row
                      // (REG-312.6 A).
                      leadingMarginOf: (_) => AppSpacing.sm,
                      footer: footer,
                      footerRoom: room,
                      closeInSearchBar: foldToolbar,
                    ),
            ),
          ),
        );
      },
    );
  }
}

class _DrawModelPicker extends ConsumerWidget {
  const _DrawModelPicker();

  void _showModelPicker(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    String? currentRef,
  ) {
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => ModelPickerSheet(
        currentRef: currentRef ?? '',
        title: l10n.drawSelectModel,
        modelFilter: (m) => m.caps.imageGen,
        onSelected: (modelRef) =>
            ref.read(drawControllerProvider.notifier).setModel(modelRef),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final draft = ref.watch(drawControllerProvider).draft;
    final data = ref.watch(providersControllerProvider).asData?.value;
    String label = l10n.drawSelectModel;
    var named = false;
    if (draft.modelRef != null && data != null) {
      final ref0 = draft.modelRef!;
      final slash = ref0.indexOf('/');
      if (slash > 0) {
        final providerId = ref0.substring(0, slash);
        final modelId = ref0.substring(slash + 1);
        final m = data.models
            .where((x) => x.providerId == providerId && x.id == modelId)
            .firstOrNull;
        if (m != null) {
          label = m.displayName;
          named = true;
        }
      }
    }

    return ScrollableModelBar(
      label: label,
      whole: !named,
      // Read after the name: the picker's title (the other tools say Select
      // model).
      hint: l10n.drawSelectModel,
      onTap: () => _showModelPicker(context, ref, l10n, draft.modelRef),
    );
  }
}

class _DrawCapabilityBar extends ConsumerStatefulWidget {
  const _DrawCapabilityBar({this.compact = false});
  final bool compact;

  @override
  ConsumerState<_DrawCapabilityBar> createState() => _DrawCapabilityBarState();
}

class _DrawCapabilityBarState extends ConsumerState<_DrawCapabilityBar> {
  final MenuController _menuController = MenuController();
  final _menuBack = MenuBackEntry();
  final _keys = MenuKeyboardFocus('Draw options');

  @override
  void dispose() {
    _menuBack.closed();
    _keys.dispose();
    super.dispose();
  }

  Offset _menuOffset = const Offset(0, 8);

  /// The dropdown's height cap ([optionsDropdownMaxHeight]), so in a short
  /// window it opens under the bar and scrolls instead of covering it, as
  /// the Workshop's and Chat's (owner, 2026-11-16, DRAW-31).
  double? _menuMaxHeight;

  /// Opens the config popover centered horizontally in the draw panel (the
  /// Scaffold body area, which on desktop excludes the nav rail).
  void _toggleMenu(BuildContext triggerContext, double popupWidth) {
    if (_menuController.isOpen) {
      _menuController.close();
      return;
    }
    final box = triggerContext.findRenderObject() as RenderBox?;
    final panel = Scaffold.maybeOf(triggerContext)?.context;
    final panelBox = panel?.findRenderObject() as RenderBox?;
    double dx = 0;
    if (box != null && box.hasSize && panelBox != null && panelBox.hasSize) {
      final triggerLeft = box.localToGlobal(Offset.zero).dx;
      final panelLeft = panelBox.localToGlobal(Offset.zero).dx;
      // On the visible page: beside the rail a side bar the page keeps clear
      // of is not its overlay's (owner, 2026-11-15, CHAT-37.1 A).
      final page = MediaQuery.paddingOf(panel!);
      final overlay = MediaQuery.paddingOf(Overlay.of(panel).context);
      final barLeft = page.left - overlay.left;
      final visible =
          panelBox.size.width - barLeft - (page.right - overlay.right);
      final desiredLeft = panelLeft + barLeft + (visible - popupWidth) / 2;
      dx = desiredLeft - triggerLeft;
    }
    final maxHeight = box != null && box.hasSize
        ? optionsDropdownMaxHeight(context, box)
        : null;
    setState(() {
      _menuOffset = Offset(dx, 8);
      _menuMaxHeight = maxHeight;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _menuController.open();
    });
  }

  /// Keeps the options dropdown open after the agent picker, which is opened
  /// from inside it. The user may go on to change another option; a tap in
  /// the picker sheet can close the menu, so it is reopened where it was.
  void _reopenMenu() {
    if (mounted && !_menuController.isOpen) _menuController.open();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(drawControllerProvider);
    final ctl = ref.read(drawControllerProvider.notifier);
    // Unresolved capabilities (no saved key, an unusable address, or while
    // they load): the bar and its dropdown keep the settings that don't depend
    // on the model, Agent and Variations, at either width.
    final caps = state.capabilities ?? const ImageCapabilities();
    final draft = state.draft;
    final agentId = ref.watch(drawAgentIdProvider);
    final agent = agentById(
      ref.watch(agentsForSurfaceProvider(AgentSurface.draw)),
      agentId,
    );
    final agentName = agent?.name;
    final agentCell = CapCell(
      icon: AppIcons.agent,
      tooltip: agentName ?? l10n.agentNone,
      status: CapDot(agentName != null),
      available: true,
    );
    final skillLibrary = ref.watch(agentLibraryProvider).skills;
    final skills = ref.watch(drawSkillsProvider);
    final skillsCtl = ref.read(drawSkillsProvider.notifier);

    // Config bar: only editable settings. Read-only capabilities (image
    // edit/mask support) are shown in the Providers → model list instead.
    // Agent first: a green light means a style prefix is shaping the prompt.
    // Skills right after it, as their row is in its card, also with none
    // in the library yet (owner, 2026-11-16): how many are on.
    final cells = <CapCell>[
      agentCell,
      CapCell(
        icon: AppIcons.skill,
        tooltip: l10n.chatSkills,
        status: CapText('${skills.countIn(skillLibrary)}'),
        available: true,
      ),
    ];

    if (caps.qualities.isNotEmpty) {
      cells.add(
        CapCell(
          icon: AppIcons.quality,
          tooltip: l10n.drawQuality,
          status: CapText(imageQualityLabel(l10n, draft.quality)),
          available: true,
        ),
      );
    }

    if (caps.usesAspectRatio) {
      cells.add(
        CapCell(
          icon: AppIcons.aspectRatio,
          tooltip: l10n.drawAspectRatio,
          status: CapText(_imageOptionLabel(l10n, draft.aspectRatio)),
          available: true,
        ),
      );
    }

    if (caps.imageSizes.isNotEmpty) {
      cells.add(
        CapCell(
          icon: AppIcons.resolution,
          tooltip: l10n.drawResolution,
          status: CapText(_imageOptionLabel(l10n, draft.imageSize)),
          available: true,
        ),
      );
    }

    if (!caps.usesAspectRatio && caps.sizes.isNotEmpty) {
      cells.add(
        CapCell(
          icon: AppIcons.imageSize,
          tooltip: l10n.drawSize,
          status: CapText(_imageOptionLabel(l10n, draft.size)),
          available: true,
        ),
      );
    }

    cells.add(
      CapCell(
        icon: AppIcons.variations,
        tooltip: l10n.drawVariations,
        status: CapText('${draft.n}'),
        available: true,
      ),
    );

    final needsWideCell = !caps.usesAspectRatio && caps.sizes.isNotEmpty;

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final segmentedStyle = SegmentedButton.styleFrom(
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.padded,
      padding: EdgeInsets.zero,
      backgroundColor: cs.surfaceContainerHighest,
      selectedBackgroundColor: cs.primaryContainer,
      selectedForegroundColor: cs.onPrimaryContainer,
      foregroundColor: context.appOptionText,
      side: BorderSide(color: cs.outline),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
    );
    // Short choices: one tap, in a card led by the setting's bar icon, as the
    // temperature row is in Chat.
    Widget segmentedCard(IconData icon, Widget segmented) => SettingsCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 24,
              child: Icon(icon, size: 20, color: cs.onSurfaceVariant),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(child: segmented),
          ],
        ),
      ),
    );

    final popupWidth = (MediaQuery.sizeOf(context).width - AppSpacing.sm * 2)
        .clamp(0.0, 320.0);
    // Auto leads every list, once: the model's own `auto` if it has one.
    final aspectOptions = autoFirstImageOptions(
      _sortedAspectRatios(caps.aspectRatios),
    );
    final sizeOptions = autoFirstImageOptions(caps.sizes);
    final resolutionOptions = autoFirstImageOptions(caps.imageSizes);

    return MenuAnchor(
      controller: _menuController,
      alignmentOffset: _menuOffset,
      childFocusNode: _keys.trigger,
      onOpen: () {
        _menuBack.opened(context, _menuController.close);
        _keys.opened();
      },
      onClose: () {
        _menuBack.closed();
        _keys.closed();
      },
      consumeOutsideTap: true,
      style: MenuStyle(
        alignment: Alignment.bottomLeft,
        elevation: const WidgetStatePropertyAll(0),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(color: context.appHairline),
          ),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        maximumSize: WidgetStatePropertyAll(
          Size(double.infinity, _menuMaxHeight ?? double.infinity),
        ),
      ),
      menuChildren: _keys.scope([
        SizedBox(
          width: popupWidth,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsSectionLabel(label: l10n.agentsTitle),
                const SizedBox(height: AppSpacing.xs),
                AgentOptionRow(
                  surface: AgentSurface.draw,
                  selectedId: agentId,
                  onSelected: (id) =>
                      ref.read(drawAgentIdProvider.notifier).set(id),
                  onPickerClosed: _reopenMenu,
                  // The options an agent brings, in its card under it, as
                  // in Chat: Skills (Draw has no MCP servers), also with
                  // none in the library yet. Image models state no context
                  // window, so the sheet shows no limit.
                  options: [
                    SkillsOptionRow(
                      config: SkillsSheetConfig(
                        choice: skills,
                        agent: agent,
                        instructions: agent?.instruction ?? '',
                        hint: l10n.drawSkillsHint,
                        sizeLine: l10n.drawSkillsSizeEveryPrompt,
                        sizeExplain: l10n.drawSkillsSizeExplain,
                        onChanged: skillsCtl.setSkill,
                        onReset: skillsCtl.resetToAgent,
                      ),
                      onSheetClosed: _reopenMenu,
                      mark:
                          agent != null &&
                              agentSkillsInLibrary(
                                ref.watch(agentLibraryProvider),
                                agent,
                              ).isNotEmpty
                          ? const FromAgentMark()
                          : null,
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                if (caps.usesAspectRatio && caps.aspectRatios.isNotEmpty) ...[
                  SettingsSectionLabel(label: l10n.drawAspectRatio),
                  const SizedBox(height: AppSpacing.xs),
                  PanelDropdown<String>(
                    semanticLabel: l10n.drawAspectRatio,
                    value: selectedImageOption(
                      draft.aspectRatio,
                      aspectOptions,
                    ),
                    options: aspectOptions,
                    label: (r) => displayImageOption(l10n, r),
                    onSelected: ctl.setAspectRatio,
                    width: popupWidth - AppSpacing.sm * 2,
                    groupId: _menuController,
                    leadingIcon: AppIcons.aspectRatio,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
                if (!caps.usesAspectRatio && caps.sizes.isNotEmpty) ...[
                  SettingsSectionLabel(label: l10n.drawSize),
                  const SizedBox(height: AppSpacing.xs),
                  PanelDropdown<String>(
                    semanticLabel: l10n.drawSize,
                    semanticValue:
                        draft.size != null &&
                            RegExp(r'^\d+[x×]\d+$').hasMatch(draft.size!)
                        ? l10n.imageSizeSemanticValue(
                            draft.size!.split(RegExp('[x×]')).first,
                            draft.size!.split(RegExp('[x×]')).last,
                          )
                        : displayImageOption(
                            l10n,
                            selectedImageOption(draft.size, sizeOptions),
                          ),
                    value: selectedImageOption(draft.size, sizeOptions),
                    options: sizeOptions,
                    label: (s) => displayImageOption(l10n, s),
                    onSelected: ctl.setSize,
                    width: popupWidth - AppSpacing.sm * 2,
                    groupId: _menuController,
                    leadingIcon: AppIcons.imageSize,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
                if (caps.usesAspectRatio && caps.imageSizes.isNotEmpty) ...[
                  SettingsSectionLabel(label: l10n.drawResolution),
                  const SizedBox(height: AppSpacing.xs),
                  segmentedCard(
                    AppIcons.resolution,
                    SegmentedButton<String>(
                      showSelectedIcon: false,
                      style: segmentedStyle,
                      segments: resolutionOptions
                          .map(
                            (s) => ButtonSegment(
                              value: s,
                              label: Text(
                                displayImageOption(l10n, s),
                                style: theme.textTheme.labelMedium,
                              ),
                            ),
                          )
                          .toList(),
                      selected: {
                        selectedImageOption(draft.imageSize, resolutionOptions),
                      },
                      onSelectionChanged: (set) => ctl.setImageSize(set.first),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
                if (caps.qualities.isNotEmpty) ...[
                  SettingsSectionLabel(label: l10n.drawQuality),
                  const SizedBox(height: AppSpacing.xs),
                  segmentedCard(
                    AppIcons.quality,
                    SegmentedButton<ImageQuality>(
                      showSelectedIcon: false,
                      style: segmentedStyle,
                      segments: caps.qualities
                          .map(
                            (q) => ButtonSegment(
                              value: q,
                              label: Text(
                                imageQualityLabel(l10n, q),
                                style: theme.textTheme.labelMedium,
                              ),
                            ),
                          )
                          .toList(),
                      selected: {draft.quality},
                      onSelectionChanged: (set) => ctl.setQuality(set.first),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
                SettingsSectionLabel(label: l10n.drawVariations),
                const SizedBox(height: AppSpacing.xs),
                segmentedCard(
                  AppIcons.variations,
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    style: segmentedStyle,
                    segments: [
                      for (final n in const [1, 2, 3, 4])
                        ButtonSegment(
                          value: n,
                          label: Text('$n', style: theme.textTheme.labelMedium),
                        ),
                    ],
                    selected: {draft.n},
                    onSelectionChanged: (set) => ctl.setN(set.first),
                  ),
                ),
              ],
            ),
          ),
        ),
      ]),
      builder: (context, controller, child) {
        void toggle() {
          _keys.pressed();
          _toggleMenu(context, popupWidth);
        }

        if (widget.compact) {
          // Narrow: every option, the agent included, folds into one
          // button; the dropdown it opens shows the agent.
          return _keys.listen(
            button: FoldedCapabilityButton(
              icon: AppIcons.modelSettings,
              tooltip: l10n.chatModelSettings,
              focusNode: _keys.trigger,
              onPressed: toggle,
              expanded: controller.isOpen,
            ),
          );
        }
        return _keys.listen(
          button: CapabilityBar(
            cells: cells,
            cellWidth: needsWideCell ? 64 : 44,
            focusNode: _keys.trigger,
            onTap: toggle,
            expanded: controller.isOpen,
          ),
        );
      },
    );
  }
}

/// Empty state for the Draw canvas: a friendly prompt, or a hint to add an
/// image-capable model when none is configured.
class _DrawEmptyState extends StatelessWidget {
  const _DrawEmptyState({
    required this.hasModel,
    required this.setupKey,
    this.minHeight,
  });
  final bool hasModel;

  /// Keys the Providers & models button, which the screen measures.
  final GlobalKey setupKey;

  /// Null: it fills its box and scrolls its setup within it. Otherwise it is
  /// part of a page that scrolls: at least this tall, and as tall as it needs.
  final double? minHeight;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final minHeight = this.minHeight;
    // In the one page the content sits at the placeholder's foot with no gap
    // below, so on a small phone on its side it shows in the strip above the
    // box rather than above the window (REG-247.22).
    final padding = EdgeInsets.fromLTRB(
      AppSpacing.xl,
      AppSpacing.xl,
      AppSpacing.xl,
      minHeight != null ? 0 : AppSpacing.xl,
    );
    final content = hasModel
        // The no-model message's margins and centred lines, as Chat's
        // greeting (DRAW-29.2).
        ? Padding(
            padding: padding,
            child: Text(
              l10n.drawEmptyState,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge,
            ),
          )
        : Padding(
            padding: padding,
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
                  l10n.drawNoModelTitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: AppSpacing.xs),
                SettingsPathText(
                  l10n.drawNoModelInstructions,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                ModelSetupButton(key: setupKey),
              ],
            ),
          );
    if (minHeight != null) {
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: Align(alignment: Alignment.bottomCenter, child: content),
      );
    }
    if (hasModel) return Center(child: content);
    return LayoutBuilder(
      // Taller than its box (a phone on its side where the model row doesn't
      // fold), it shows its foot first, so Providers & models stays whole
      // above the message box, as in the one page; where it fits it stays
      // centred (REG-247.40).
      builder: (context, constraints) => SingleChildScrollView(
        reverse: true,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(child: content),
        ),
      ),
    );
  }
}

/// Sorts aspect-ratio tokens like "16:9" ascending by their numeric width/height
/// value (tallest → widest), so the dropdown lists them in a sensible order
/// rather than the model's arbitrary declaration order. Unparseable tokens sort
/// last, preserving their relative order.
List<String> _sortedAspectRatios(List<String> ratios) {
  double? ratioValue(String r) {
    final parts = r.split(':');
    if (parts.length != 2) return null;
    final w = double.tryParse(parts[0].trim());
    final h = double.tryParse(parts[1].trim());
    if (w == null || h == null || h == 0) return null;
    return w / h;
  }

  final sorted = [...ratios];
  sorted.sort((a, b) {
    final va = ratioValue(a);
    final vb = ratioValue(b);
    if (va == null && vb == null) return 0;
    if (va == null) return 1;
    if (vb == null) return -1;
    return va.compareTo(vb);
  });
  return sorted;
}

/// candidate grid (Retry action below it). [flash] briefly highlights the pair
/// after an Outline jump.
class _AttemptCard extends ConsumerWidget {
  const _AttemptCard({required this.attempt, this.flash = false});
  final DrawAttempt attempt;
  final bool flash;

  /// Retry directly as a new attempt (no composer round-trip). Optionally asks
  /// for an extra instruction that is prepended to the prompt.
  Future<void> _retry(BuildContext context, WidgetRef ref) async {
    // A card Retry would send nothing for refuses at once, with no dialog:
    // the refusal comes first, and nothing typed is lost with it. A lost
    // picture or mask (owner, 2026-11-28, DRAW-45.3 A), then a model that
    // can't take the edit (owner, 2026-11-29, DRAW-RETRY-OWNMODEL B).
    if (await ref.read(drawControllerProvider.notifier).retryRefused(attempt)) {
      return;
    }
    if (!context.mounted) return;
    // Cancel and the barrier close with no result: anything but the
    // instruction is a cancel.
    final reason = await showDialog<Object?>(
      context: context,
      builder: (_) => const _RetryDialog(),
    );
    if (reason is! String) return; // cancelled
    if (!context.mounted) return;
    await ref
        .read(drawControllerProvider.notifier)
        .regenerate(attempt, extraInstruction: reason);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final hiddenReferences = ref.watch(
      drawControllerProvider.select((draw) {
        var hidden = 0;
        for (var i = 0; i < attempt.request.references.length; i++) {
          if (draw.isHiddenCopy(attempt.request.references[i])) {
            hidden |= 1 << i;
          }
        }
        return hidden;
      }),
    );
    // Shared user-bubble style with Chat: soft accent tint + asymmetric radius.
    final promptCardColor = flash
        ? Color.alphaBlend(
            context.appAccent.withValues(alpha: 0.25),
            context.appSurface,
          )
        : context.appAccent.withValues(alpha: 0.12);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ---- PROMPT card (right-aligned bubble, like a chat user message) ----
        Align(
          alignment: Alignment.centerRight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              MessageBubble(
                margin: const EdgeInsets.only(top: AppSpacing.sm),
                maxWidth: 560,
                color: promptCardColor,
                // The prompt and its pictures start at the bubble's left, as
                // in Chat's bubble (DRAW-29.1); the bubble stays at the right.
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Reference images used for this attempt, shown alongside
                    // the prompt. Reuses the request's bytes directly (no copy);
                    // a copy of a picture the user hid is covered, and one
                    // whose file is gone keeps its place as a missing
                    // picture (DRAW-39).
                    if (attempt.request.references.isNotEmpty ||
                        attempt.request.missingReferences.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                        child: Wrap(
                          alignment: WrapAlignment.start,
                          spacing: AppSpacing.xs,
                          runSpacing: AppSpacing.xs,
                          children: [
                            for (final (i, place) in _referencePlaces(
                              attempt.request,
                            ).indexed)
                              if (place == null)
                                _LostReferenceTile(cardId: attempt.id, place: i)
                              else if (hiddenReferences & (1 << place.$1) != 0)
                                const _HiddenReferenceTile(size: 56)
                              else
                                ImageViewerButton(
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.sm,
                                  ),
                                  onOpen: () => ImageViewerPage.show(
                                    context,
                                    place.$2.bytes,
                                    mimeType: place.$2.mime,
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(
                                      AppRadius.sm,
                                    ),
                                    child: DrawThumbnail(
                                      bytes: place.$2.bytes,
                                      size: 56,
                                    ),
                                  ),
                                ),
                          ],
                        ),
                      ),
                    SelectableText.rich(
                      searchMarkedSpan(context, attempt.request.prompt),
                      style: TextStyle(fontSize: ref.watch(uiTextSizeProvider)),
                      contextMenuBuilder: appTextContextMenu,
                    ),
                  ],
                ),
              ),
              MessageActions(
                edge: MessageActionsEdge.end,
                children: [
                  CopyButton(text: attempt.request.prompt),
                  MessageActionButton(
                    icon: AppIcons.insert,
                    label: l10n.actionInsert,
                    onPressed: () => ref
                        .read(drawControllerProvider.notifier)
                        .insertPrompt(attempt.request.prompt),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (attempt.hidden && !attempt.generating)
          // A card the user hid (Report → Hide): the prompt stays, and the
          // pictures and their actions give way to a line with Show.
          HiddenContentLine(
            content: ReportedContent.image,
            onShow: () => ref
                .read(drawControllerProvider.notifier)
                .setHidden(attempt.id, false),
          )
        else ...[
          // ---- PICTURES, straight on the page like a chat reply: no card,
          // tinted only for a moment when focused (the flash-highlight) ----
          MessageBubble(
            fullWidth: true,
            radius: AppRadius.md,
            margin: const EdgeInsets.only(top: AppSpacing.xs),
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
            color: flash
                ? theme.colorScheme.primary.withValues(alpha: 0.10)
                : theme.colorScheme.primary.withValues(alpha: 0),
            child: Column(
              // Start-aligned, like a chat reply's text: with no card around
              // them, a centred row floated in from the page edge on wide screens.
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (attempt.failure != null)
                  DrawFailurePanel(failure: attempt.failure!),
                // Responsive grid: size thumbnails so exactly 4 fit per row with
                // the given spacing, so images are as large as the card allows.
                // Where four would leave a picture narrower than its Save and
                // Use as reference side by side (two touch targets), as on a
                // phone, two fit per row, so the buttons stay one pair under a
                // bigger picture (owner, 2026-11-30, DRAW-50.3 A).
                LayoutBuilder(
                  builder: (context, constraints) {
                    const spacing = AppSpacing.sm;
                    final avail = constraints.maxWidth;
                    final perRow =
                        (avail - spacing * 3) / 4 >=
                            kMinInteractiveDimension * 2
                        ? 4
                        : 2;
                    final thumb = ((avail - spacing * (perRow - 1)) / perRow)
                        .clamp(80.0, 240.0);
                    final pending = attempt.generating
                        ? (attempt.request.n - attempt.candidates.length).clamp(
                            0,
                            attempt.request.n,
                          )
                        : 0;
                    return Wrap(
                      alignment: WrapAlignment.start,
                      spacing: spacing,
                      runSpacing: spacing,
                      children: [
                        for (final c in attempt.candidates)
                          _CandidateThumb(
                            candidate: c,
                            attempt: attempt,
                            size: thumb,
                          ),
                        for (var i = 0; i < pending; i++)
                          Container(
                            width: thumb,
                            height: thumb,
                            decoration: BoxDecoration(
                              color: context.appSurfaceSecondary,
                              borderRadius: BorderRadius.circular(AppRadius.md),
                              border: Border.all(color: context.appHairline),
                            ),
                            alignment: Alignment.center,
                            child: const GeneratingIndicator(),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
          // Retry action below the picture card (like chat's assistant Retry).
          // When the card has retry versions, a compact ‹ 1/N › pager sits
          // bottom-right opposite the Retry action to switch between them.
          if (!attempt.generating &&
              (attempt.candidates.isNotEmpty || attempt.failure != null))
            _AttemptFooter(
              attempt: attempt,
              onRetry: () => _retry(context, ref),
            ),
        ],
      ],
    );
  }
}

/// Draw's Retry dialog. It owns its field's controller and disposes it in its
/// own State, after the closing animation has unmounted the field (DRAW-33
/// line 6), as Web access's Add key dialog does.
class _RetryDialog extends StatefulWidget {
  const _RetryDialog();

  @override
  State<_RetryDialog> createState() => _RetryDialogState();
}

class _RetryDialogState extends State<_RetryDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return FormDialog(
      title: l10n.actionRetry,
      submitLabel: l10n.actionRetry,
      cancelLabel: l10n.actionCancel,
      onSubmit: () => Navigator.of(context).pop(_reason.text),
      children: [
        TextField(
          controller: _reason,
          decoration: InputDecoration(hintText: l10n.drawEditHint),
          autofocus: true,
          onSubmitted: (_) => Navigator.of(context).pop(_reason.text),
          contextMenuBuilder: appTextContextMenu,
        ),
      ],
    );
  }
}

/// Footer under a picture card: the Retry action (left) and, for a versioned
/// card, a ‹ 1/N › pager (right) to switch retry versions.
class _AttemptFooter extends ConsumerWidget {
  const _AttemptFooter({required this.attempt, required this.onRetry});

  final DrawAttempt attempt;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final generating = ref.watch(
      drawControllerProvider.select((state) => state.generating),
    );
    final pictures = attempt.candidates.isNotEmpty;
    final retry = MessageActionButton(
      icon: AppIcons.retry,
      label: l10n.actionRetry,
      onPressed: onRetry,
    );
    final row = MessageActions(
      edge: MessageActionsEdge.start,
      children: [
        // Under pictures, Share and Report move into Retry's place while
        // Draw is busy, as in Chat (XC-62 A). Alone under a failed card,
        // Retry keeps its space, so the row stays and the cards below don't
        // move (owner, 2026-11-18, REG-291.15 A and REG-303.19 A).
        if (!pictures)
          Visibility(
            visible: !generating,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: retry,
          )
        else if (!generating)
          retry,
        if (pictures)
          MessageActionButton(
            icon: AppIcons.share,
            label: l10n.actionShare,
            onPressed: () => _share(context, ref),
          ),
        if (pictures)
          MessageActionButton(
            icon: AppIcons.report,
            label: l10n.actionReport,
            onPressed: () => _report(context, ref),
          ),
      ],
    );
    // The idle footprint stays under the row, as under Chat's replies: the
    // buttons slide, but the pager and the cards below never move.
    final actions = !pictures
        ? row
        : Stack(
            alignment: AlignmentDirectional.topStart,
            children: [
              ExcludeSemantics(
                child: MessageActions(
                  children: [
                    for (var i = 0; i < 3; i++)
                      const SizedBox.square(
                        dimension: kMinInteractiveDimension,
                      ),
                  ],
                ),
              ),
              row,
            ],
          );
    if (!attempt.hasVersions) return actions;
    // The actions at the left and the pager at the right, on one line where
    // they fit; at 320 px or a large text scale the pager takes a line of its
    // own under them, still at the right, rather than overflowing (owner,
    // 2026-11-11, REG-247.8).
    return ActionsPagerFooter(
      runSpacing: AppSpacing.xs,
      actions: actions,
      pager: VersionPager(
        index: attempt.selectedVersion,
        count: attempt.versions.length,
        onSelect: (i) => ref
            .read(drawControllerProvider.notifier)
            .selectDrawVersion(attempt.id, i),
      ),
    );
  }

  /// Opens Share on the canvas's cards, with this one checked. A reference
  /// that is a copy of a picture the user hid is left out, as it is covered.
  Future<void> _share(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final draw = ref.read(drawControllerProvider);
    return showSharePage(
      context,
      turns: drawShareTurns(
        draw.attempts,
        isHiddenCopy: draw.isHiddenCopy,
        modelName: (r) => modelDisplayName(ref, r),
        failure: (a) => drawFailureLabel(l10n, a.failure),
      ),
      messageId: attempt.id,
    );
  }

  /// Opens Report for the pictures on show: who made them, where their
  /// provider takes reports, and Hide (the whole card, every version).
  Future<void> _report(BuildContext context, WidgetRef ref) async {
    final draw = ref.read(drawControllerProvider.notifier);
    final hide = await showContentReportDialog(
      context,
      content: ReportedContent.image,
      modelRef: attempt.request.modelRef,
    );
    if (hide) await draw.setHidden(attempt.id, true);
  }
}

/// [request]'s reference pictures in the order the edit was given them,
/// each with its index in [ImageRequest.references], and null in the place
/// of one whose file is gone ([ImageRequest.missingReferences]).
List<(int, ReferenceImage)?> _referencePlaces(ImageRequest request) {
  var next = 0;
  return [
    for (final reference in request.referencePlaces)
      reference == null ? null : (next++, reference),
  ];
}

/// A lost reference's place in a reopened edit's prompt bubble: the
/// missing-picture tile, a button named Add again that puts a picture back
/// there, from the photo library on a phone or a file on a computer, or, on
/// a computer, a picture dropped on it; Retry then sends the edit with it,
/// the same prompt, other references and mask (owner, 2026-11-27,
/// DRAW-REREF A, REREF-SHEET B).
class _LostReferenceTile extends ConsumerWidget {
  const _LostReferenceTile({required this.cardId, required this.place});

  final String cardId;
  final int place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final radius = BorderRadius.circular(AppRadius.sm);
    return FileDropTarget(
      // The drop zone's icon alone: no words fit a 56 px tile.
      hint: '',
      imagesOnly: true,
      radius: AppRadius.sm,
      inset: EdgeInsets.zero,
      onImages: (files, {required ignored}) async {
        if (files.isEmpty) {
          Report.info(
            'draw',
            l10n.fileDropImagesOnlyWarning,
            widgetRef: ref,
            warning: true,
          );
          return;
        }
        final image = await readPickedImage(files.first);
        if (!context.mounted) return;
        _refillWith(context, ref, cardId, place, image.bytes);
      },
      onError: (error, stack) => reportImagePickError(
        context,
        ref,
        'draw',
        ErrorContext.tool,
        error,
        stack,
      ),
      child: Tooltip(
        message: l10n.drawAddAgain,
        excludeFromSemantics: true,
        child: ImageViewerButton(
          label: l10n.drawAddAgain,
          borderRadius: radius,
          onOpen: () => _refillLost(context, ref, cardId, place),
          child: ClipRRect(
            borderRadius: radius,
            child: const DrawMissingPicture(size: 56),
          ),
        ),
      ),
    );
  }
}

/// Puts a picture back in lost place [place] of card [cardId]'s edit
/// (owner, 2026-11-27, DRAW-REREF A): Photo, the photo library at once on a
/// phone too, with no sheet offering Camera; Add reference keeps Camera
/// (owner, 2026-11-27, REREF-SHEET B).
Future<void> _refillLost(
  BuildContext context,
  WidgetRef ref,
  String cardId,
  int place,
) async {
  final ctl = ref.read(drawControllerProvider.notifier);
  final sessionId = ctl.currentSessionId;
  final l10n = AppLocalizations.of(context);
  var photos = const <XFile>[];
  try {
    final Uint8List? bytes;
    if (_onPhone) {
      final picked = await pickingPhotosFor(
        ref.read(settingsRepoProvider),
        () => _drawPhotoPlace(ref, card: cardId, slot: place),
        () => pickChatImages(multiple: false),
      );
      photos = picked.files;
      final file = photos.firstOrNull;
      if (file == null) {
        // One picked that couldn't be loaded says so, as Chat does
        // (owner, 2026-11-30, CHAT-65.6 A).
        if (picked.notLoaded > 0 && context.mounted) {
          Report.info(
            'draw',
            l10n.chatPhotosNotLoaded(picked.notLoaded),
            widgetRef: ref,
            warning: true,
          );
        }
        return;
      }
      bytes = await _phonePicture(file);
    } else {
      final picked = await pickImages(
        l10n,
        settings: ref.read(settingsRepoProvider),
        multiple: false,
      );
      if (picked.isEmpty) return;
      bytes = picked.first.bytes;
    }
    if (!context.mounted || ctl.currentSessionId != sessionId) return;
    _refillWith(context, ref, cardId, place, bytes);
  } catch (error, stack) {
    // A refused photo library says how to allow it (XC-50.16).
    if (context.mounted) {
      reportImagePickError(
        context,
        ref,
        'draw',
        ErrorContext.tool,
        error,
        stack,
      );
    }
  } finally {
    await deletePhotoCopies(photos);
  }
}

/// Where Draw's camera or photo picker photos go: the open session's
/// references, or lost place [slot] of its card [card]; noted on Android
/// while the picker is open (PLAT-41 A).
LostPhotoPlace _drawPhotoPlace(WidgetRef ref, {String? card, int? slot}) =>
    LostPhotoPlace(
      LostPhotoTool.draw,
      session: ref.read(drawControllerProvider.notifier).currentSessionId,
      empty: ref.read(drawControllerProvider).attempts.isEmpty,
      card: card,
      slot: slot,
    );

/// Puts [bytes] in lost place [place] of card [cardId], or says Draw can't
/// use its format, as Add reference does; null bytes are a picture nothing
/// could read.
void _refillWith(
  BuildContext context,
  WidgetRef ref,
  String cardId,
  int place,
  Uint8List? bytes,
) {
  final mime = bytes == null ? null : drawReferenceMime(bytes);
  if (bytes == null || mime == null) {
    Report.info(
      'draw',
      AppLocalizations.of(context).drawUnsupportedFormat,
      widgetRef: ref,
      warning: true,
    );
    return;
  }
  ref
      .read(drawControllerProvider.notifier)
      .refillReference(cardId, place, ReferenceImage(bytes: bytes, mime: mime));
}

/// Whether Draw runs on a phone or tablet, whose Photo and Camera take the
/// photo's own file as Chat does (owner, 2026-11-27, DRAW-PHONE-ORIG A).
bool get _onPhone =>
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.android;

/// [file], a photo a phone's picker or camera handed over, as Draw sends it:
/// as chosen within Chat's limits, else a JPEG of at most 2048 px, the
/// phone's with nothing of the original copied into it and Buddy's with only
/// the original's colour profile ([readChatImage]; owner, 2026-11-27,
/// DRAW-PHONE-ORIG A: "we should not copy anything to that photo";
/// COLOUR-PROFILE B). Null when neither Buddy nor the phone reads it.
Future<Uint8List?> _phonePicture(XFile file) async {
  try {
    return await readChatImage(file);
  } on FormatException {
    return null;
  }
}

/// Stands in for a reference image that is a copy of a picture the user hid
/// (Report → Hide): the hidden-content icon on a plain tile, with no viewer.
/// Its tooltip and spoken label say the image is hidden.
class _HiddenReferenceTile extends StatelessWidget {
  const _HiddenReferenceTile({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final label = AppLocalizations.of(context).reportHiddenImage;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        image: true,
        label: label,
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: context.appSurfaceSecondary,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(color: context.appHairline),
          ),
          child: Icon(
            AppIcons.hiddenContent,
            size: 20,
            color: context.appSecondaryText,
          ),
        ),
      ),
    );
  }
}

class _CandidateThumb extends ConsumerStatefulWidget {
  const _CandidateThumb({
    required this.candidate,
    required this.attempt,
    this.size = 120,
  });
  final DrawCandidate candidate;
  final DrawAttempt attempt;
  final double size;

  @override
  ConsumerState<_CandidateThumb> createState() => _CandidateThumbState();
}

class _CandidateThumbState extends ConsumerState<_CandidateThumb> {
  /// The picture's file is gone (or unreadable): the tile says so, and Save
  /// and Use as reference, which need the file, are off.
  bool _missing = false;

  @override
  void didUpdateWidget(covariant _CandidateThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.candidate.fileId != widget.candidate.fileId) {
      _missing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final candidate = widget.candidate;
    final attempt = widget.attempt;
    final number = attempt.candidates.indexOf(candidate) + 1;
    final size = widget.size;
    // Null while the capabilities are unresolved: disabled with its ordinary
    // label, as the composer's + is. Only a model that takes no reference
    // images gets the capability text.
    final maxReferences = ref.watch(
      drawControllerProvider.select((draw) => draw.capabilities?.maxReferences),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: Image(
            image: DrawAttachmentImage(
              ref.read(attachmentStoreProvider),
              candidate.fileId,
              // Rounded up to 64 physical pixels: a window resized keeps each
              // decode, and its file read, rather than making one per width
              // (REG-303 line 20).
              ((size * MediaQuery.devicePixelRatioOf(context)) / 64).ceil() *
                  64,
            ),
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (context, error, stack) {
              if (!_missing) {
                final fileId = widget.candidate.fileId;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && widget.candidate.fileId == fileId) {
                    setState(() => _missing = true);
                  }
                });
              }
              return DrawMissingPicture(size: size);
            },
            frameBuilder: (context, child, frame, synchronous) {
              if (frame == null) {
                return Container(
                  width: size,
                  height: size,
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                );
              }
              return ImageViewerButton(
                borderRadius: BorderRadius.circular(AppRadius.sm),
                onOpen: () {
                  final index = attempt.candidates.indexOf(candidate);
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => DrawLightbox(
                        attempt: attempt,
                        initialIndex: index < 0 ? 0 : index,
                      ),
                    ),
                  );
                },
                child: child,
              );
            },
          ),
        ),
        // Per-image shortcuts: download + use as reference.
        if (candidate.text.isNotEmpty)
          SizedBox(
            width: size,
            child: SelectableText(
              candidate.text,
              contextMenuBuilder: appTextContextMenu,
            ),
          ),
        SizedBox(
          width: size,
          child: Wrap(
            alignment: WrapAlignment.spaceEvenly,
            children: [
              IconButton(
                icon: const Icon(AppIcons.download, size: 16),
                tooltip: l10n.drawSaveImageNumbered(number),
                visualDensity: VisualDensity.standard,
                color: context.appSecondaryText,
                onPressed: _missing ? null : _download,
              ),
              IconButton(
                icon: const Icon(AppIcons.useAsReference, size: 16),
                tooltip: maxReferences == 0
                    ? l10n.drawReferenceUnsupported
                    : l10n.drawUseImageAsReferenceNumbered(number),
                visualDensity: VisualDensity.standard,
                color: context.appSecondaryText,
                onPressed: (maxReferences ?? 0) > 0 && !_missing
                    ? _useAsReference
                    : null,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _useAsReference() async {
    final store = ref.read(attachmentStoreProvider);
    final ctl = ref.read(drawControllerProvider.notifier);
    final sessionId = ctl.currentSessionId;
    final candidate = widget.candidate;
    try {
      final bytes = await store.bytesOf(candidate.fileId);
      if (!mounted ||
          ctl.currentSessionId != sessionId ||
          widget.candidate.fileId != candidate.fileId) {
        return;
      }
      if (bytes != null) {
        final added = ctl.addReference(
          ReferenceImage(bytes: bytes, mime: candidate.mime),
        );
        if (!added && mounted) {
          Report.info(
            'draw',
            AppLocalizations.of(context).drawReferenceLimit,
            widgetRef: ref,
            warning: true,
          );
        }
      }
    } catch (error, stack) {
      if (!mounted) return;
      final notice = describeErrorNotice(
        AppLocalizations.of(context),
        error,
        context: ErrorContext.tool,
      );
      Report.errorFrom(
        ref,
        'draw',
        notice.message,
        summary: notice.summary,
        error: error,
        stack: stack,
      );
    }
  }

  Future<void> _download() async {
    final store = ref.read(attachmentStoreProvider);
    final bytes = await store.bytesOf(widget.candidate.fileId);
    if (bytes == null || !mounted) return;
    // The third copy of this routine; they had already drifted (only one asked
    // for photo-album permission). One helper now, for every image save; it
    // reports a failed save itself, as it does for the viewer's Save.
    await saveImageBytes(
      context,
      bytes: bytes,
      suggestedName: 'buddy_${widget.candidate.fileId}',
      mimeType: widget.candidate.mime,
    );
  }
}

/// Room around a reference picture for its corner buttons' targets: half a
/// 48 px target, so a disc centred on a corner keeps its whole target.
const double _referenceButtonOverhang = kMinInteractiveDimension / 2;

class _Composer extends ConsumerStatefulWidget {
  const _Composer({
    required this.state,
    required this.promptController,
    this.promptFocus,
    required this.onSend,
    this.foldFootGap = false,
  });
  final DrawState state;
  final TextEditingController promptController;
  final FocusNode? promptFocus;

  /// Called when a generation is triggered, so the screen can re-arm
  /// auto-follow (pin to the newest output), matching chat's send behavior.
  final VoidCallback onSend;

  /// Whether the gap under the box ([KeyboardFold.footGap]) is folded, and
  /// the hint kept to one line: by the screen's keyboard fold only, as its
  /// last stage.
  final bool foldFootGap;

  @override
  ConsumerState<_Composer> createState() => _ComposerState();
}

class _ComposerState extends ConsumerState<_Composer> {
  bool _attachOpen = false;
  final ValueNotifier<Widget?> _recordControls = ValueNotifier(null);

  /// How many references are being read for the box: each shows as a tile
  /// with a ring until it is added or refused, and Generate waits for them,
  /// as Chat's Send does (owner, 2026-11-30, CHAT-62 A).
  int _readingReferences = 0;

  void _reading(int change) {
    if (!mounted || change == 0) return;
    setState(
      () => _readingReferences = math.max(0, _readingReferences + change),
    );
  }

  @override
  void initState() {
    super.initState();
    // Rebuild when the prompt changes so the send button greys/ungreys.
    widget.promptController.addListener(_onChanged);
    listenForLostPhotos(
      ref,
      tool: LostPhotoTool.draw,
      mounted: () => mounted,
      use: _addLostPhotos,
    );
  }

  /// Photos the camera or photo picker handed back after Android ended Buddy
  /// on their way to Draw (owner, 2026-11-30, PLAT-41 A): the session opens
  /// again (a canvas with no picture is a new canvas again) and they become
  /// references, or fill the lost place of the card they were picked for,
  /// as a pick does. A session or card that is gone says so.
  Future<void> _addLostPhotos(LostPhotos photos) async {
    final place = photos.place;
    final ctl = ref.read(drawControllerProvider.notifier);
    final session = place.session;
    final saved =
        session != null &&
        (await ref.read(drawingsRepoProvider).forSession(session)).isNotEmpty;
    if (!mounted) return;
    if (saved) {
      if (ctl.currentSessionId != session) await ctl.openSession(session);
    } else if (place.empty && place.card == null) {
      if (ref.read(drawControllerProvider).attempts.isNotEmpty) {
        ctl.newCanvas();
      }
    } else {
      _lostPhotosNotAdded();
      return;
    }
    if (!mounted) return;
    final card = place.card;
    final slot = place.slot;
    if (card == null || slot == null) {
      await _addReferenceFiles(photos.files, _phonePicture);
      return;
    }
    final lostThere = ref
        .read(drawControllerProvider)
        .attempts
        .any((a) => a.id == card && a.request.missingReferences.contains(slot));
    if (!lostThere) {
      _lostPhotosNotAdded();
      return;
    }
    final bytes = await _phonePicture(photos.files.first);
    if (!mounted) return;
    _refillWith(context, ref, card, slot, bytes);
  }

  void _lostPhotosNotAdded() => reportLostPhotosNotAdded(
    ref.read(notificationServiceProvider.notifier),
    AppLocalizations.of(context),
  );

  @override
  void dispose() {
    widget.promptController.removeListener(_onChanged);
    _recordControls.dispose();
    super.dispose();
  }

  void _onChanged() => setState(() {});

  void _toggleAttach() {
    setState(() {
      _attachOpen = !_attachOpen;
    });
  }

  void _closeAttach() {
    if (_attachOpen) {
      setState(() {
        _attachOpen = false;
      });
    }
  }

  Future<void> _takePhotoReference(BuildContext context, WidgetRef ref) async {
    final ctl = ref.read(drawControllerProvider.notifier);
    final sessionId = ctl.currentSessionId;
    _closeAttach();
    XFile? x;
    try {
      // The camera's own shot, as Chat takes it (DRAW-PHONE-ORIG A).
      x = await pickingPhotosFor(
        ref.read(settingsRepoProvider),
        () => _drawPhotoPlace(ref),
        takeChatPhoto,
      );
      if (x == null) return;
      final Uint8List? bytes;
      _reading(1);
      try {
        bytes = await _phonePicture(x);
      } finally {
        _reading(-1);
      }
      if (!context.mounted || ctl.currentSessionId != sessionId) return;
      final mime = bytes == null ? null : drawReferenceMime(bytes);
      if (bytes == null || mime == null) {
        if (context.mounted) {
          Report.info(
            'draw',
            AppLocalizations.of(context).drawUnsupportedFormat,
            widgetRef: ref,
            warning: true,
          );
        }
        return;
      }
      if (!ctl.addReference(ReferenceImage(bytes: bytes, mime: mime)) &&
          context.mounted) {
        Report.info(
          'draw',
          AppLocalizations.of(context).drawReferenceLimit,
          widgetRef: ref,
          warning: true,
        );
      }
    } catch (e, stack) {
      // A refused camera says how to allow it (XC-50.16).
      if (context.mounted) {
        reportImagePickError(context, ref, 'draw', ErrorContext.tool, e, stack);
      }
    } finally {
      await deletePhotoCopies([x]);
    }
  }

  Future<void> _pickReference(BuildContext context, WidgetRef ref) async {
    final ctl = ref.read(drawControllerProvider.notifier);
    final sessionId = ctl.currentSessionId;
    _closeAttach();
    var photos = const <XFile>[];
    // The photos the picker says are coming, shown as tiles while it copies
    // them: on an iPhone how many, on Android one for them all (CHAT-62 A,
    // BD-CHAT-62 B).
    var announced = 0;
    try {
      if (_onPhone) {
        // The photo library's own files, read as Chat reads them, one at a
        // time (owner, 2026-11-27, DRAW-PHONE-ORIG A).
        final picked = await pickingPhotosFor(
          ref.read(settingsRepoProvider),
          () => _drawPhotoPlace(ref),
          () => pickChatImages(
            onPicked: (count) {
              announced += count;
              _reading(count);
            },
          ),
        );
        // _addReferenceFiles shows the photos handed over from here on.
        _reading(-announced);
        announced = 0;
        photos = picked.files;
        if (!context.mounted || ctl.currentSessionId != sessionId) return;
        await _addReferenceFiles(photos, _phonePicture);
        // Then how many couldn't be loaded, as Chat says it (owner,
        // 2026-11-30, CHAT-65.6 A).
        if (picked.notLoaded > 0 && context.mounted) {
          Report.info(
            'draw',
            AppLocalizations.of(context).chatPhotosNotLoaded(picked.notLoaded),
            widgetRef: ref,
            warning: true,
          );
        }
        return;
      }
      // The file system on a computer, each file as it is, read as a drop's
      // are: each shows as a tile from the moment the dialog closes, and
      // Generate waits for them (owner, 2026-12-01, BD-CHAT-62 B).
      final files = await chooseImageFiles(
        AppLocalizations.of(context),
        settings: ref.read(settingsRepoProvider),
      );
      if (!context.mounted ||
          ctl.currentSessionId != sessionId ||
          files.isEmpty) {
        return;
      }
      await _addReferenceFiles(
        files,
        (file) async => (await readPickedImage(file)).bytes,
      );
    } catch (error, stack) {
      _dropError(error, stack);
    } finally {
      _reading(-announced);
      await deletePhotoCopies(photos);
    }
  }

  /// Adds the usable pictures of [pictures] as references and says which
  /// kinds of refusal there were; a null picture is one nothing could read.
  ({bool format, bool limit}) _useReferences(List<Uint8List?> pictures) {
    final ctl = ref.read(drawControllerProvider.notifier);
    var format = false;
    var limit = false;
    for (final bytes in pictures) {
      final mime = bytes == null ? null : drawReferenceMime(bytes);
      if (bytes == null || mime == null) {
        format = true;
      } else if (!ctl.addReference(ReferenceImage(bytes: bytes, mime: mime))) {
        limit = true;
      }
    }
    return (format: format, limit: limit);
  }

  /// One warning for a pick's or a drop's refusals: an unusable format (for a
  /// drop, also the files the drop target [ignored]) and the reference limit,
  /// in one message when both apply.
  void _reportRefusals({
    bool format = false,
    bool ignored = false,
    bool limit = false,
  }) {
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    final message = limit
        ? (format || ignored
              ? l10n.drawReferenceFormatAndLimit
              : l10n.drawReferenceLimit)
        : format
        ? l10n.drawUnsupportedFormat
        : ignored
        ? l10n.fileDropImagesOnlyWarning
        : null;
    if (message == null) return;
    Report.info('draw', message, widgetRef: ref, warning: true);
  }

  /// Reports a failed photo pick or image drop; a refused photo library says
  /// how to allow it (XC-50.16).
  void _dropError(Object error, StackTrace stack) {
    if (!mounted) return;
    reportImagePickError(context, ref, 'draw', ErrorContext.tool, error, stack);
  }

  Future<void> _dropReferences(List<XFile> images, {required bool ignored}) =>
      _addReferenceFiles(
        images,
        (file) async => (await readPickedImage(file)).bytes,
        ignored: ignored,
      );

  /// Adds [files] as references, each read by [read] (null for a picture it
  /// can't read), one at a time: a full set refuses the rest unread. One
  /// warning says what was refused, the [ignored] files of a drop with them.
  /// Each shows as a tile with a ring until it is added or refused, and
  /// Generate waits for it (owner, 2026-11-30, CHAT-62 A).
  Future<void> _addReferenceFiles(
    List<XFile> files,
    Future<Uint8List?> Function(XFile file) read, {
    bool ignored = false,
  }) async {
    final ctl = ref.read(drawControllerProvider.notifier);
    final sessionId = ctl.currentSessionId;
    var format = false;
    var limit = false;
    var coming = files.length;
    _reading(coming);
    try {
      for (final file in files) {
        if (!mounted) return;
        // A full set refuses the rest unread.
        if (ref.read(drawControllerProvider).referencesFull) {
          limit = true;
          break;
        }
        try {
          final bytes = await read(file);
          if (!mounted || ctl.currentSessionId != sessionId) return;
          final refused = _useReferences([bytes]);
          format |= refused.format;
          limit |= refused.limit;
        } catch (error, stack) {
          _dropError(error, stack);
        } finally {
          coming--;
          _reading(-1);
        }
      }
    } finally {
      _reading(-coming);
    }
    _reportRefusals(format: format, ignored: ignored, limit: limit);
  }

  /// Opens the annotation editor for reference [index]. On Apply: markup is
  /// flattened onto a copy (replaces the reference, keeping the original for
  /// re-editing); a mask is stored on the draft for OpenAI inpainting.
  Future<void> _annotateReference(
    BuildContext context,
    WidgetRef ref,
    int index,
  ) async {
    final ctl = ref.read(drawControllerProvider.notifier);
    final sessionId = ctl.currentSessionId;
    final st = ref.read(drawControllerProvider);
    if (index >= st.draft.references.length) return;
    final refImg = st.draft.references[index];
    // Editing re-opens the pre-annotation pixels when present.
    final source = refImg.originalBytes ?? refImg.bytes;
    final allowMask = st.capabilities?.supportsMask ?? false;

    // A full-screen dialog has no edge swipe, so a stroke from the screen's
    // edge draws rather than closing the editor (DRAW-43 A).
    final result = await Navigator.of(context).push<AnnotationResult>(
      MaterialPageRoute<AnnotationResult>(
        fullscreenDialog: true,
        builder: (_) =>
            AnnotationEditor(imageBytes: source, allowMask: allowMask),
      ),
    );
    if (result == null ||
        !context.mounted ||
        ctl.currentSessionId != sessionId) {
      return;
    }
    final current = ref.read(drawControllerProvider).draft.references;
    if (index >= current.length || !identical(current[index], refImg)) return;
    if (result.mode == AnnotationMode.mask) {
      ctl.setMask(result.bytes, referenceIndex: index);
    } else {
      ctl.replaceReference(
        index,
        ReferenceImage(
          bytes: result.bytes,
          mime: 'image/png',
          originalBytes: source,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final ctl = ref.read(drawControllerProvider.notifier);
    final caps = widget.state.capabilities;
    final draft = widget.state.draft;
    final theme = Theme.of(context);
    final isMobile =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;

    Widget? attachmentsWidget;
    if (draft.references.isNotEmpty || _readingReferences > 0) {
      // A copy of a picture the user hid keeps only its remove button: no
      // viewer, no markup. Generate still sends it unless it is removed.
      final covered = [
        for (final r in draft.references) widget.state.isHiddenCopy(r),
      ];
      attachmentsWidget = SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (int i = 0; i < draft.references.length; i++)
              // The × and pencil discs are centred on the picture's top-right
              // and bottom-right corners, their 48 px targets hanging outside
              // it, so a tap on the picture opens it everywhere but those
              // corners (REG-238). The Stack holds room for the overhang (24
              // above, right and below), as a target outside it takes no tap.
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(
                      top: _referenceButtonOverhang,
                      right: _referenceButtonOverhang,
                      bottom: _referenceButtonOverhang,
                    ),
                    child: covered[i]
                        ? const _HiddenReferenceTile(size: 64)
                        : ImageViewerButton(
                            // Named by its place, as its × is (XC-50.13).
                            label: l10n.openImageNumbered(i + 1),
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            onOpen: () => ImageViewerPage.show(
                              context,
                              draft.references[i].bytes,
                              mimeType: draft.references[i].mime,
                              onAnnotate: () =>
                                  _annotateReference(context, ref, i),
                            ),
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  AppRadius.sm,
                                ),
                                border: Border.all(
                                  color: theme.colorScheme.outlineVariant
                                      .withValues(alpha: 0.5),
                                ),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  AppRadius.sm,
                                ),
                                child: DrawThumbnail(
                                  bytes: draft.references[i].bytes,
                                  size: 64,
                                ),
                              ),
                            ),
                          ),
                  ),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: IconButton(
                      tooltip: l10n.removeImageNumbered(i + 1),
                      icon: const Icon(AppIcons.close, size: 16),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 24,
                        minHeight: 24,
                      ),
                      style: IconButton.styleFrom(
                        backgroundColor: theme.colorScheme.surface,
                        minimumSize: const Size(32, 32),
                        tapTargetSize: MaterialTapTargetSize.padded,
                        visualDensity: VisualDensity.standard,
                      ),
                      onPressed: () => ctl.removeReference(i),
                    ),
                  ),
                  if (!covered[i])
                    Positioned(
                      bottom: 0,
                      right: 0,
                      child: IconButton(
                        icon: const Icon(AppIcons.annotate, size: 15),
                        tooltip: l10n.annotateImageNumbered(i + 1),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 24,
                          minHeight: 24,
                        ),
                        style: IconButton.styleFrom(
                          backgroundColor: theme.colorScheme.surface,
                          minimumSize: const Size(32, 32),
                          tapTargetSize: MaterialTapTargetSize.padded,
                          visualDensity: VisualDensity.standard,
                        ),
                        onPressed: () => _annotateReference(context, ref, i),
                      ),
                    ),
                ],
              ),
            // A photo still being read, after the references (CHAT-62 A).
            for (var k = 0; k < _readingReferences; k++)
              PendingAttachmentProgress(
                number: draft.references.length + k + 1,
                size: 64,
              ),
            if (draft.mask != null)
              InputChip(
                label: Text(l10n.drawMaskChip),
                deleteIcon: const Icon(AppIcons.close, size: 16),
                deleteButtonTooltipMessage: l10n.drawRemoveMask,
                onDeleted: () => ctl.setMask(null),
              ),
          ],
        ),
      );
    }

    final canAttach =
        caps != null && draft.references.length < caps.maxReferences;

    if (!canAttach && _attachOpen) {
      _attachOpen = false;
    }

    final List<ComposerAttachmentOption> panelOptions = [];
    if (canAttach) {
      panelOptions.add(
        ComposerAttachmentOption(
          icon: AppIcons.attachPhoto,
          label: l10n.chatAttachPhoto,
          onTap: () => _pickReference(context, ref),
        ),
      );
      if (isMobile) {
        panelOptions.add(
          ComposerAttachmentOption(
            icon: AppIcons.attachCamera,
            label: l10n.chatAttachCamera,
            onTap: () => _takePhotoReference(context, ref),
          ),
        );
      }
    }

    final iconColor = canAttach
        ? context.appSecondaryText
        : context.appSecondaryText.withValues(alpha: 0.4);

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.sm,
          0,
          AppSpacing.sm,
          widget.foldFootGap ? 0 : KeyboardFold.footGap,
        ),
        child: ComposerShell(
          actionAlignment: CrossAxisAlignment.end,
          drop: FileDropHandler(
            hint: l10n.fileDropImageHint,
            imagesOnly: true,
            enabled: canAttach,
            onImages: _dropReferences,
            onError: _dropError,
          ),
          panel: ValueListenableBuilder<Widget?>(
            valueListenable: _recordControls,
            builder: (context, controls, _) {
              final showRecording = controls != null;
              final showAttach = _attachOpen && !showRecording;
              return AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  opacity: (showRecording || showAttach) ? 1.0 : 0.0,
                  child: showRecording
                      ? Padding(
                          padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: controls,
                          ),
                        )
                      : showAttach
                      ? ComposerAttachmentPanel(options: panelOptions)
                      : const SizedBox(width: double.infinity, height: 0),
                ),
              );
            },
          ),
          attachments: attachmentsWidget,
          leadingActions: [
            IconButton(
              icon: AnimatedRotation(
                turns: _attachOpen ? 0.125 : 0.0,
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOut,
                child: Icon(AppIcons.addAttachment, color: iconColor),
              ),
              onPressed: canAttach ? _toggleAttach : null,
              tooltip: _attachOpen
                  ? l10n.chatCloseAttachmentMenu
                  : l10n.drawAddReference,
            ),
            MicButton(
              controller: widget.promptController,
              enabled: !widget.state.generating,
              controlsNotifier: _recordControls,
            ),
          ],
          textField: GrowingInputField(
            controller: widget.promptController,
            focusNode: widget.promptFocus,
            hintText: l10n.drawComposerHint,
            oneLineHint: widget.foldFootGap,
            // The box drops to the typed line beside the buttons at the
            // first letter, though the hint takes two lines at OS text ×2
            // (REG-247.5, owner, 2026-11-11).
            maintainHintHeight: false,
            enabled: true,
            flat: true,
            fontSize: ref.watch(uiTextSizeProvider),
            onSubmitted: !widget.state.generating && _readingReferences == 0
                ? (_) {
                    _closeAttach();
                    ctl.generate();
                    widget.onSend();
                  }
                : null,
          ),
          actions: [
            StopFocusHandoff(
              child: widget.state.generating
                  ? CircleStopButton(
                      onStop: ctl.stop,
                      diameter: kPrimaryActionSize,
                    )
                  : Builder(
                      builder: (context) {
                        // A reference still being read holds it, as
                        // Chat's Send (CHAT-62 A).
                        final canGenerate =
                            draft.modelRef != null &&
                            widget.promptController.text.trim().isNotEmpty &&
                            !widget.state.referencesBlockGenerate &&
                            _readingReferences == 0;
                        return IconButton.filled(
                          onPressed: canGenerate
                              ? () {
                                  _closeAttach();
                                  ctl.generate();
                                  widget.onSend();
                                }
                              : null,
                          // The reason it waits, in the order of the note
                          // above the composer: references, then the mask.
                          tooltip: widget.state.referencesUnsupported
                              ? l10n.drawReferenceUnsupported
                              : widget.state.maskUnsupported
                              ? l10n.drawMaskUnsupportedNote
                              : l10n.actionGenerate,
                          icon: const Icon(AppIcons.send),
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(kPrimaryActionSize),
                            backgroundColor: canGenerate
                                ? theme.colorScheme.primary
                                : context.appSurface,
                            foregroundColor: canGenerate
                                ? theme.colorScheme.onPrimary
                                : context.appSecondaryText,
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
