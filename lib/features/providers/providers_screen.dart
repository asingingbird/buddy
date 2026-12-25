import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/list_search.dart';
import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/llm/browse_model_entry.dart';
import '../../domain/llm/llm_enums.dart';
import '../../l10n/app_localizations.dart';
import '../../services/llm/api_client.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tag_content_palette.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/compact_tab.dart';
import '../../ui/widgets/confirm_destructive_dialog.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/form_dialog.dart';
import '../../ui/widgets/hover_row.dart';
import '../../ui/widgets/menu_picker_field.dart';
import '../../ui/widgets/min_row_height.dart';
import '../../ui/widgets/missing_key_banner.dart';
import '../../ui/widgets/model_tag_chip.dart';
import '../../ui/widgets/model_tags_dialog.dart';
import '../../ui/widgets/owned_controllers.dart';
import '../../ui/widgets/pill_list_editor.dart';
import '../../ui/widgets/provider_actions_footer.dart';
import '../../ui/widgets/provider_connection_fields.dart';
import '../../ui/widgets/reaching_target.dart';
import '../../ui/widgets/scroll_when_short.dart';
import '../../ui/widgets/search_box.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/tag_color_swatch.dart';
import '../../ui/widgets/tag_pill.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/whole_words_text.dart';
import '../settings/widgets/local_model_widgets.dart';
import '../settings/widgets/settings_section.dart';
import 'capability_check_row.dart';
import 'capability_levels_row.dart';
import 'capability_probe_header.dart';
import 'local_model_sections.dart';
import 'probe_text_field.dart';
import 'provider_test_button.dart';
import 'providers_controller.dart';

// The browse dialog's row type lives in the domain layer. Re-exported so
// existing `show BrowseModelEntry` imports of this file keep resolving.
export '../../domain/llm/browse_model_entry.dart';

/// Maps a [ProbeTarget] to the [ModelCapabilities] field name(s) it measures,
/// so a per-row or full Auto-detect run can stamp [CapabilitySource.probed]
/// on exactly the fields it wrote — never on fields the user merely left
/// unchanged. Keyed by [ProbeTarget] rather than hardcoded per-call-site so
/// the add/edit dialogs share one mapping.
const _probeTargetFields = <ProbeTarget, List<String>>{
  ProbeTarget.vision: ['vision'],
  ProbeTarget.documents: ['documents'],
  ProbeTarget.video: ['video'],
  ProbeTarget.audio: ['audioIn'],
  ProbeTarget.reasoning: ['acceptsReasoningEffort'],
  ProbeTarget.reasoningOutput: ['reasoningOutput'],
  ProbeTarget.temperature: ['acceptsTemperature'],
  ProbeTarget.tools: ['tools'],
  ProbeTarget.imageGen: ['imageGen'],
  ProbeTarget.imageEdit: ['imageEdit'],
  ProbeTarget.maxOutput: ['maxOutputTokens'],
};

class ProvidersScreen extends ConsumerStatefulWidget {
  const ProvidersScreen({super.key, this.initialSection});

  final String? initialSection;

  @override
  ConsumerState<ProvidersScreen> createState() => _ProvidersScreenState();
}

class _ProvidersScreenState extends ConsumerState<ProvidersScreen> {
  final _scrollController = ScrollController();
  final _ocrSectionKey = GlobalKey();
  final _speechSectionKey = GlobalKey();
  bool _didScrollToInitialSection = false;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _maybeScrollToSection() {
    if (_didScrollToInitialSection) return;
    final anchor = switch (widget.initialSection) {
      'ocr' => _ocrSectionKey,
      'speech' || 'voice' => _speechSectionKey,
      _ => null,
    };
    if (anchor == null) return;
    _didScrollToInitialSection = true;
    void doScroll() {
      if (!mounted || !_scrollController.hasClients) return;
      final sectionCtx = anchor.currentContext;
      if (sectionCtx != null) {
        Scrollable.ensureVisible(
          sectionCtx,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeInOut,
          alignment: 0.05,
        );
      } else if (widget.initialSection == 'ocr') {
        // Legacy behavior: the OCR anchor may be absent on builds without
        // local models; the section used to be last, so bottom is the
        // nearest honest fallback.
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeInOut,
        );
      }
    }

    final anim = ModalRoute.of(context)?.animation;
    if (anim != null && !anim.isCompleted) {
      void listener(AnimationStatus status) {
        if (status == AnimationStatus.completed) {
          anim.removeStatusListener(listener);
          WidgetsBinding.instance.addPostFrameCallback((_) => doScroll());
        }
      }

      anim.addStatusListener(listener);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => doScroll());
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(providersControllerProvider);
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        title: Text(l10n.providerTitle),
        actions: [
          TopBarCluster.actions(
            children: [
              TopBarIconButton(
                icon: const Icon(AppIcons.tagOutline),
                tooltip: l10n.providerManageTags,
                onPressed: () => _showManageTags(context, ref),
              ),
            ],
          ),
        ],
      ),
      // Clear of a side system bar or cutout, as the top bar, so every
      // details button lines up 16 px inside its card (XC-51).
      body: SafeArea(
        top: false,
        bottom: false,
        child: state.when(
          loading: () => Center(
            child: CircularProgressIndicator(
              semanticsLabel: l10n.commonLoading,
            ),
          ),
          error: (e, _) {
            AppLog.logLazy('provider', () => 'provider load failed: $e');
            // Inset and centred like the empty state below (REG-243).
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Text(
                  l10n.modelCatalogLoadFailed,
                  textAlign: TextAlign.center,
                ),
              ),
            );
          },
          data: (data) {
            _maybeScrollToSection();
            // The synthetic `local` provider (owner of on-device SPEECH models)
            // is an internal artifact — never a provider tile.
            final others = data.providers
                .where(
                  (p) =>
                      p.id != ent.kLocalProviderId &&
                      // Voice/speech providers are managed in Voice & Speech
                      // settings (tagged with x-voice-vendor); hide them here so
                      // this screen only lists chat/image providers.
                      !p.extraHeaders.containsKey('x-voice-vendor'),
                )
                .toList();
            final visibleProviders = others;
            final items = <Widget>[
              SettingsInfoBanner(text: l10n.providerInfoBanner),
              const SizedBox(height: AppSpacing.lg),
              SettingsSectionLabel(label: l10n.providerCategoryLanguageModels),
              const SizedBox(height: AppSpacing.sm),
              if (visibleProviders.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: Text(
                    l10n.providerEmptyState,
                    textAlign: TextAlign.center,
                  ),
                ),
              for (final p in visibleProviders) ...[
                if (p.id == others.first.id)
                  MissingKeyBanner(
                    providers: MissingKeyBanner.keylessAmong(others),
                  ),
                _ProviderTile(
                  key: ValueKey(p.id),
                  provider: p,
                  models: data.modelsFor(p.id),
                ),
              ],
              SettingsCard(
                child: ListTile(
                  key: const Key('addLanguageProvider'),
                  leading: const Icon(AppIcons.add),
                  title: Text(l10n.providerAdd),
                  onTap: () => _showAddProvider(context, ref),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              if (buildVoiceModelsSection() != null)
                KeyedSubtree(
                  key: _speechSectionKey,
                  child: buildVoiceModelsSection()!,
                ),
              const SizedBox(height: AppSpacing.lg),
              SettingsSectionLabel(
                key: _ocrSectionKey,
                label: l10n.providerCategoryOcrModels,
              ),
              const SizedBox(height: AppSpacing.sm),
              ?buildOcrModelsSection(),
            ];
            return ListView.builder(
              controller: _scrollController,
              scrollCacheExtent: const ScrollCacheExtent.viewport(4.0),
              // Its end above the navigation bar (AGT-40.2).
              padding: withSystemBarBelow(
                context,
                const EdgeInsets.only(
                  bottom: 160,
                  left: AppSpacing.lg,
                  right: AppSpacing.lg,
                  top: AppSpacing.md,
                ),
              ),
              itemCount: items.length,
              findChildIndexCallback: (key) {
                final index = items.indexWhere((item) => item.key == key);
                return index < 0 ? null : index;
              },
              itemBuilder: (context, index) => items[index],
            );
          },
        ),
      ),
    );
  }

  Future<void> _showAddProvider(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final notices = ref.read(notificationServiceProvider.notifier);
    final nameCtl = TextEditingController();
    final keyCtl = TextEditingController();
    final baseUrlCtl = TextEditingController();
    var kind = ProviderKind.openai;
    String? testMessage;
    bool? testOk;
    var testing = false;
    final testOperation = OperationOwner<LlmCancelToken>(
      cancel: (token) => token.cancel(),
    );

    final added = await showDialog<bool>(
      context: context,
      builder: (context) => OwnedControllers(
        controllers: [nameCtl, keyCtl, baseUrlCtl],
        child: StatefulBuilder(
          builder: (context, setState) {
            final l10n = AppLocalizations.of(context);
            Future<void> runTest() async {
              final ticket = testOperation.supersede();
              final token = LlmCancelToken();
              testOperation.attach(ticket, token);
              setState(() {
                testing = true;
                testMessage = null;
                testOk = null;
              });
              try {
                final result = await ref
                    .read(providersControllerProvider.notifier)
                    .probeDraft(
                      kind: kind,
                      apiKey: keyCtl.text,
                      baseUrl: baseUrlCtl.text,
                      cancelToken: token,
                    );
                if (!context.mounted || ticket.isStale || token.isCancelled) {
                  return;
                }
                setState(() {
                  testOk = result.ok;
                  testMessage = result.ok
                      ? (result.models != null
                            ? l10n.providerTestConnectedModels(
                                result.models!.length,
                              )
                            : l10n.providerTestConnected)
                      : describeError(
                          l10n,
                          result is FailedProviderProbe
                              ? result.error
                              : result.message,
                          context: ErrorContext.tool,
                        );
                });
              } on Object catch (error) {
                if (context.mounted && ticket.isCurrent && !token.isCancelled) {
                  setState(() {
                    testOk = false;
                    testMessage = describeError(
                      l10n,
                      error,
                      context: ErrorContext.tool,
                    );
                  });
                }
              } finally {
                testOperation.release(ticket);
                if (context.mounted && ticket.isCurrent) {
                  setState(() => testing = false);
                }
              }
            }

            return FormDialog(
              title: l10n.providerAdd,
              submitLabel: l10n.providerSubmitAdd,
              cancelLabel: l10n.actionCancel,
              // An OpenAI-compatible server (Ollama, LM Studio) may go
              // without a key (owner, 2026-11-29, LAN-HTTP C).
              submitEnabled:
                  keyCtl.text.trim().isNotEmpty || providerKeyOptional(kind),
              onSubmit: () => submitProviderEndpoint(
                context,
                baseUrlCtl.text,
                withKey: keyCtl.text.trim().isNotEmpty,
              ),
              // The kind comes first: it decides the default address the Base
              // URL hint shows. Then the fields every provider dialog shares.
              children: [
                MenuPickerField<ProviderKind>.field(
                  label: l10n.providerKind,
                  value: kind,
                  items: ProviderKind.values,
                  itemLabel: (k) => providerKindLabel(l10n, k),
                  onChanged: (v) {
                    testOperation.supersede();
                    setState(() {
                      kind = v;
                      testing = false;
                      testMessage = null;
                      testOk = null;
                    });
                  },
                ),
                const SizedBox(height: AppSpacing.sm),
                ProviderConnectionFields(
                  name: nameCtl,
                  baseUrl: baseUrlCtl,
                  apiKey: keyCtl,
                  baseUrlHint: defaultBaseUrlFor(kind).isEmpty
                      ? l10n.providerBaseUrlHint
                      : defaultBaseUrlFor(kind),
                  onChanged: () {
                    testOperation.supersede();
                    setState(() {
                      testing = false;
                      testMessage = null;
                      testOk = null;
                    });
                  },
                ),
                const SizedBox(height: AppSpacing.sm),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ConnectionTestAction(
                      busy: testing,
                      onTest: runTest,
                      onStop: () {
                        testOperation.supersede();
                        setState(() => testing = false);
                      },
                    ),
                    ConnectionTestResult(ok: testOk, message: testMessage),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
    testOperation.supersede();

    if (added == true &&
        (keyCtl.text.trim().isNotEmpty || providerKeyOptional(kind))) {
      if (!context.mounted) return;
      try {
        await ref
            .read(providersControllerProvider.notifier)
            .addProvider(
              name: nameCtl.text.trim().isEmpty
                  ? providerKindLabel(l10n, kind)
                  : nameCtl.text.trim(),
              kind: kind,
              apiKey: keyCtl.text.trim(),
              baseUrl: baseUrlCtl.text.trim(),
            );
      } catch (e) {
        AppLog.logLazy('provider', () => 'provider add failed: $e');
        notices.push(l10n.providerAddFailed, level: NotificationLevel.error);
      }
    }
  }

  Future<void> _showManageTags(BuildContext context, WidgetRef ref) async {
    final labelCtl = TextEditingController();
    var color = TagContentPalette.providerChoices.first;

    /// The create Add or Enter started, while it saves.
    Future<void>? adding;

    /// Adds the tag named in the field, in the chosen colour, and clears the
    /// field for the next; nothing for a blank name. Once however often Add
    /// or Enter asks while it saves, as a model's Tags dialog (SET-49 line
    /// 12); a failure says why, as the screen's other tag actions do, and
    /// keeps the name typed.
    Future<void> addTag(
      BuildContext context,
      StateSetter setState,
      ProvidersController ctl,
    ) {
      if (adding case final running?) return running;
      final label = labelCtl.text.trim();
      if (label.isEmpty) return Future.value();
      Future<void> create() async {
        try {
          await ctl.createTag(label, color);
        } catch (e, s) {
          if (!context.mounted) return;
          final notice = describeErrorNotice(
            AppLocalizations.of(context),
            e,
            context: ErrorContext.tool,
          );
          Report.errorContext(
            context,
            'providers',
            notice.message,
            summary: notice.summary,
            error: e,
            stack: s,
          );
          return;
        }
        if (context.mounted) setState(labelCtl.clear);
      }

      final started = adding = create();
      return started.whenComplete(() => adding = null);
    }

    await showDialog<void>(
      context: context,
      builder: (context) => OwnedControllers(
        controllers: [labelCtl],
        child: Consumer(
          builder: (context, ref, _) {
            final l10n = AppLocalizations.of(context);
            final loaded = ref.watch(providersControllerProvider).asData?.value;
            final tags = loaded?.tags ?? const <ent.Tag>[];
            final pinned = loaded?.pinnedTagIds ?? const <String>{};
            final ctl = ref.read(providersControllerProvider.notifier);
            // The shared form shell: the title stays put while the chips, the
            // field and the colours scroll, so on a phone with the keyboard up the
            // field is never drawn below the dialog (owner, 2026-11-06, SET-23).
            return StatefulBuilder(
              builder: (context, setState) => FormDialog(
                title: l10n.providerManageTags,
                width: 360,
                // The six colours on one line wherever narrower insets
                // can give them that (owner, 2026-11-21); elsewhere they
                // wrap.
                minBodyWidth:
                    TagContentPalette.providerChoices.length *
                    kMinInteractiveDimension,
                submitLabel: l10n.providerActionAddTag,
                cancelLabel: l10n.providerActionClose,
                // Greyed out until the name holds more than spaces, and
                // Enter in a blank field does nothing (owner, 2026-11-25,
                // XC-70.5 A).
                submitEnabled: labelCtl.text.trim().isNotEmpty,
                onSubmit: () => addTag(context, setState, ctl),
                children: [
                  // Two parts (owner, 2026-11-21, TAGS-1 B): Tags, its
                  // pencil at the end of its heading as every pill list's,
                  // opening the shared pill editor over the dialog (PILL-4
                  // B), the tags plain, a pinned one marked in its corner;
                  // then a line and New tag.
                  if (tags.isNotEmpty) ...[
                    Row(
                      children: [
                        Expanded(
                          child: _ManageTagsHeading(l10n.providerTagsHeading),
                        ),
                        IconButton(
                          tooltip: l10n.providerEditTags,
                          icon: const Icon(AppIcons.edit, size: 20),
                          onPressed: () => _editTags(context),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        // Each name whole, wrapping between words
                        // (owner, 2026-11-24, SET-47 line 5 A).
                        for (final t in tags)
                          TagPill(
                            label: ent.tagLabel(l10n, t),
                            fill: TagContentPalette.swatch(
                              t.colorValue,
                            ).withValues(alpha: 0.18),
                            outline: Theme.of(
                              context,
                            ).colorScheme.outlineVariant,
                            pinned: pinned.contains(t.id),
                          ),
                      ],
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
                      child: Divider(height: 1),
                    ),
                  ],
                  _ManageTagsHeading(l10n.providerNewTagHeading),
                  const SizedBox(height: AppSpacing.md),
                  TextField(
                    controller: labelCtl,
                    decoration: InputDecoration(
                      labelText: l10n.providerNewTagLabel,
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => addTag(context, setState, ctl),
                    contextMenuBuilder: appTextContextMenu,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  TagColorRow(
                    colors: TagContentPalette.providerChoices,
                    selected: color,
                    onSelected: (c) => setState(() => color = c),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// A heading inside Manage tags: small capitals in the secondary ink, as
/// Lookup's Recent.
class _ManageTagsHeading extends StatelessWidget {
  const _ManageTagsHeading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: Theme.of(context).textTheme.labelSmall?.copyWith(
      color: context.appSecondaryText,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.6,
    ),
  );
}

/// The model tags in the shared pill editor, over Manage tags: reorder,
/// pin, delete. Deleting a tag takes it off every model, so it asks first, as
/// the dialog's × did, and the app's own Local tag can't be deleted.
Future<void> _editTags(BuildContext context) => showPillListEditorSheet(
  context,
  title: AppLocalizations.of(context).providerEditTags,
  builder: (_) => Consumer(
    builder: (context, ref, _) {
      final l10n = AppLocalizations.of(context);
      final loaded = ref.watch(providersControllerProvider).asData?.value;
      final tags = loaded?.tags ?? const <ent.Tag>[];
      final pinned = loaded?.pinnedTagIds ?? const <String>{};
      final ctl = ref.read(providersControllerProvider.notifier);
      return PillListEditor(
        items: [
          for (final t in tags)
            PillListItem(
              id: t.id,
              label: ent.tagLabel(l10n, t),
              pinned: pinned.contains(t.id),
              removable: !ent.isAppOwnedTag(t.id),
              leading: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: TagContentPalette.swatch(t.colorValue),
                  shape: BoxShape.circle,
                ),
              ),
            ),
        ],
        deletes: true,
        onReorder: (order) => ctl.reorderTags(order.cast<String>()),
        onPinnedChanged: (id, _) => ctl.toggleTagPin(id as String),
        onRemove: (id) async {
          final t = tags.where((t) => t.id == id).firstOrNull;
          if (t == null) return;
          final confirmed = await confirmDestructive(
            context,
            title: l10n.confirmDestructiveTitle(ent.tagLabel(l10n, t)),
            body: l10n.confirmDestructiveTag,
            actionLabel: l10n.actionDelete,
          );
          if (confirmed) {
            await _removeOrReport(
              ref,
              l10n.removalTagFailed,
              () => ctl.deleteTag(t.id),
            );
          }
        },
      );
    },
  ),
);

/// Runs a provider, model or tag removal and says [failure] when it throws
/// (a list reload that fails before the Undo toast), rather than leaving the
/// error uncaught with nothing shown.
Future<void> _removeOrReport(
  WidgetRef ref,
  String failure,
  Future<void> Function() remove,
) async {
  final notices = ref.read(notificationServiceProvider.notifier);
  try {
    await remove();
  } catch (error, stack) {
    AppLog.error('provider', failure, error, stack);
    notices.push(failure, level: NotificationLevel.error);
  }
}

class _ProviderTile extends ConsumerWidget {
  const _ProviderTile({
    super.key,
    required this.provider,
    required this.models,
  });
  final ent.Provider provider;
  final List<ent.Model> models;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final ctl = ref.read(providersControllerProvider.notifier);
    final allTags =
        ref.watch(providersControllerProvider).asData?.value.tags ??
        const <ent.Tag>[];
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: SettingsCard(
        child: Theme(
          data: theme.copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            shape: const RoundedRectangleBorder(),
            collapsedShape: const RoundedRectangleBorder(),
            // 72 px or more, its two lines centred, when the address wraps
            // too (owner, 2026-11-27, SET51.17-SCOPE B).
            title: MinHeightHeaderLines(
              title: Text(
                provider.name,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: cs.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                // Name · kind · base URL. Deliberately NO key preview: a
                // collapsed row is not the place to surface key material.
                '${providerKindLabel(l10n, provider.kind)} · '
                '${provider.baseUrl.isEmpty ? (provider.kind == ProviderKind.openAiCompatible ? l10n.providerKeyNotSet : l10n.providerDefaultUrl) : provider.baseUrl}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
            children: [
              Divider(
                height: 1,
                thickness: 1,
                color: cs.outlineVariant.withValues(alpha: 0.6),
              ),
              ...models.map((m) {
                final modelTags = m.tagIds
                    .map((id) => allTags.where((t) => t.id == id).firstOrNull)
                    .whereType<ent.Tag>()
                    .toList();
                void showTags() => _showModelTags(context, ref, m, allTags);
                void edit() => _showEditModel(context, ref, m);
                void remove() => _removeOrReport(
                  ref,
                  l10n.modelRemoveFailed,
                  () => ctl.deleteModel(m),
                );
                return ProviderModelRow(
                  leading: Icon(
                    AppIcons.model,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
                  title: Text(m.displayName, style: theme.textTheme.bodyMedium),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        m.apiName,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      if (modelTags.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            children: [
                              for (final t in modelTags) ModelTagChip(tag: t),
                            ],
                          ),
                        ),
                    ],
                  ),
                  // Each tooltip is the same on every row, and a screen
                  // reader hears the button name its model (owner,
                  // 2026-11-18, XC-68.4 A).
                  buttons: [
                    LocalModelControlSemantics(
                      label: l10n.modelNamedTags(m.displayName),
                      onTap: showTags,
                      child: IconButton(
                        icon: Icon(
                          AppIcons.tagOutline,
                          size: 18,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                        tooltip: l10n.modelActionTags,
                        visualDensity: VisualDensity.standard,
                        onPressed: showTags,
                      ),
                    ),
                    LocalModelControlSemantics(
                      label: l10n.modelNamedEdit(m.displayName),
                      onTap: edit,
                      child: IconButton(
                        icon: Icon(
                          AppIcons.edit,
                          size: 18,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                        tooltip: l10n.modelActionEdit,
                        visualDensity: VisualDensity.standard,
                        onPressed: edit,
                      ),
                    ),
                    LocalModelControlSemantics(
                      label: l10n.modelNamedRemove(m.displayName),
                      onTap: remove,
                      child: IconButton(
                        icon: Icon(
                          AppIcons.delete,
                          size: 18,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                        tooltip: l10n.modelActionRemove,
                        visualDensity: VisualDensity.standard,
                        onPressed: remove,
                      ),
                    ),
                  ],
                );
              }),
              Divider(
                height: 1,
                thickness: 1,
                color: cs.outlineVariant.withValues(alpha: 0.6),
              ),
              ProviderActionsFooter(
                editLabel: l10n.providerEdit,
                browseLabel: l10n.providerBrowse,
                modelLabel: l10n.providerModel,
                removeLabel: l10n.providerRemove,
                onEdit: () => _showEditProvider(context, ref, provider),
                onBrowse: () => _showBrowseModels(context, ref, provider),
                onAddModel: () => _showAddModel(context, ref, provider.id),
                onRemove: () async {
                  final confirmed = await confirmDestructive(
                    context,
                    title: l10n.confirmRemovalTitle(provider.name),
                    body: l10n.confirmDestructiveProvider,
                    actionLabel: l10n.providerRemove,
                  );
                  if (!confirmed || !context.mounted) return;
                  await _removeOrReport(
                    ref,
                    l10n.providerRemoveFailed,
                    () => ctl.deleteProvider(provider),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAddModel(
    BuildContext context,
    WidgetRef ref,
    String providerId,
  ) async {
    final l10n = AppLocalizations.of(context);
    final notices = ref.read(notificationServiceProvider.notifier);
    final apiCtl = TextEditingController();
    final nameCtl = TextEditingController();
    final maxOutCtl = TextEditingController();
    var contextWindow = 0;
    // Capabilities start from the name heuristic and update as the user types
    // an API name (until they hand-edit a checkbox or run Auto-detect, after
    // which their choices are preserved).
    var caps = const ent.ModelCapabilities();
    var vision = caps.vision;
    var documents = caps.documents;
    var video = caps.video;
    var audioIn = caps.audioIn;
    var imageGen = caps.imageGen;
    var imageEdit = caps.imageEdit;
    var acceptsReasoningEffort = caps.acceptsReasoningEffort;
    var supportedReasoningLevels = caps.supportedReasoningLevels;
    var unsupportedReasoningLevels = caps.unsupportedReasoningLevels;
    var reasoningOutput = caps.reasoningOutput;
    var acceptsTemperature = caps.acceptsTemperature;
    var tools = caps.tools;
    // Image transport/size params (per-model). Not surfaced as checkboxes; they
    // are seeded from the name heuristic and carried through on save so image
    // routing works without a separate editor.
    var imageEndpoint = caps.imageEndpoint;
    var imageParamStyle = caps.imageParamStyle;
    var imageSizes = caps.imageSizes;
    var imageAspectRatios = caps.imageAspectRatios;
    var imageResolutions = caps.imageResolutions;
    var imageNativeBatch = caps.imageNativeBatch;
    var inferred = false;
    var dirty = false;
    var probing = false;
    ProbeProgress? probingProgress;
    ProbeTarget? probingOne;
    // Per-field provenance for this dialog session: populated as the user
    // hand-toggles a checkbox (manual) or a probe (full or per-row) actually
    // measures a field (probed). Fields the user never touches keep whatever
    // [caps] already carries (the name-heuristic's `inferred` stamps) — this
    // is what makes "only changed fields" true instead of blanket-stamping
    // every capability the moment any one of them changes.
    final touchedFieldSources = <String, CapabilitySource>{};
    final probeOperation = OperationOwner<LlmCancelToken>(
      cancel: (token) => token.cancel(),
    );

    final added = await showDialog<bool>(
      context: context,
      builder: (context) => OwnedControllers(
        controllers: [apiCtl, nameCtl, maxOutCtl],
        child: StatefulBuilder(
          builder: (context, setState) {
            final l10n = AppLocalizations.of(context);
            // Re-infer from the API name on each rebuild until the user has
            // touched the capabilities, so the checkboxes reflect a sensible
            // default as they type the model id.
            final guess = ent.ModelCapabilities.infer(apiCtl.text.trim());
            if (!touchedFieldSources.containsKey('video')) video = guess.video;
            if (!dirty) {
              vision = guess.vision;
              documents = guess.documents;
              imageGen = guess.imageGen;
              imageEdit = guess.imageEdit;
              acceptsReasoningEffort = guess.acceptsReasoningEffort;
              reasoningOutput = guess.reasoningOutput;
              tools = guess.tools;
              imageEndpoint = guess.imageEndpoint;
              imageParamStyle = guess.imageParamStyle;
              imageSizes = guess.imageSizes;
              imageAspectRatios = guess.imageAspectRatios;
              imageResolutions = guess.imageResolutions;
              imageNativeBatch = guess.imageNativeBatch;
              inferred = apiCtl.text.trim().isNotEmpty;
            }
            // [fields] names the capability field(s) this checkbox/action edits
            // (see [_probeTargetFields]); a hand-toggle is always [manual]
            // provenance, regardless of what an earlier probe stamped there.
            void touch(VoidCallback change, {List<String> fields = const []}) =>
                setState(() {
                  dirty = true;
                  change();
                  for (final f in fields) {
                    touchedFieldSources[f] = CapabilitySource.manual;
                  }
                });
            // Probes ONE capability and applies only that field. A full run is
            // eight requests; when a single flag is in doubt this is seconds.
            // [apply] must write only the field it was asked about — every other
            // field on the result is at its default, not measured.
            //
            // A run that came back INCONCLUSIVE for [target] (see
            // [ProbedCapabilities.probed]) writes nothing at all: the result's
            // field still carries an optimistic default, so applying it would
            // overwrite the current value and stamp a guess as a measurement.
            Future<void> probeOne(
              ProbeTarget target,
              void Function(ProbedCapabilities) apply,
            ) async {
              if (apiCtl.text.trim().isEmpty) {
                notices.flash(
                  l10n.modelAutoDetectRequireApi,
                  level: NotificationLevel.warning,
                );
                return;
              }
              final provider = ref
                  .read(providersControllerProvider)
                  .asData
                  ?.value
                  .providers
                  .where((p) => p.id == providerId)
                  .firstOrNull;
              if (provider == null) return;
              final ticket = probeOperation.supersede();
              final token = LlmCancelToken();
              probeOperation.attach(ticket, token);
              setState(() => probingOne = target);
              try {
                final r = await ref
                    .read(providersControllerProvider.notifier)
                    .probeCapabilities(
                      provider,
                      apiCtl.text.trim(),
                      only: target,
                      cancelToken: token,
                    );
                if (!context.mounted || ticket.isStale || token.isCancelled) {
                  return;
                }
                if (!r.measured(target)) {
                  setState(() => probingOne = null);
                  notices.flash(
                    l10n.modelProbeInconclusive(
                      _withoutParenthetical(_probeTargetLabel(l10n, target)),
                    ),
                    level: NotificationLevel.warning,
                  );
                  return;
                }
                setState(() {
                  dirty = true;
                  apply(r);
                  for (final f
                      in _probeTargetFields[target] ?? const <String>[]) {
                    touchedFieldSources[f] = CapabilitySource.probed;
                  }
                  probingOne = null;
                });
              } catch (e) {
                if (!context.mounted || ticket.isStale || token.isCancelled) {
                  return;
                }
                setState(() => probingOne = null);
                final notice = describeErrorNotice(
                  l10n,
                  e,
                  context: ErrorContext.tool,
                );
                Report.errorContext(
                  context,
                  'providers',
                  notice.message,
                  summary: notice.summary,
                  error: e,
                );
              } finally {
                probeOperation.release(ticket);
              }
            }

            void stopProbe() {
              probeOperation.supersede();
              setState(() => probingOne = null);
            }

            return FormDialog(
              title: l10n.modelAddTooltip,
              submitLabel: l10n.providerSubmitAdd,
              cancelLabel: l10n.actionCancel,
              submitEnabled:
                  nameCtl.text.trim().isNotEmpty &&
                  apiCtl.text.trim().isNotEmpty,
              onSubmit: () => Navigator.pop(context, true),
              children: [
                TextField(
                  controller: nameCtl,
                  decoration: InputDecoration(
                    labelText: l10n.modelDisplayName,
                    errorText: nameCtl.text.trim().isEmpty
                        ? l10n.modelDisplayNameRequired
                        : null,
                  ),
                  onChanged: (_) => setState(() {}),
                  contextMenuBuilder: appTextContextMenu,
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: apiCtl,
                  decoration: InputDecoration(
                    labelText: l10n.modelApiName,
                    hintText: l10n.modelApiNameHint,
                  ),
                  onChanged: (_) {
                    probeOperation.supersede();
                    // Refresh the inferred defaults without accepting the old API's probe.
                    setState(() {
                      probing = false;
                      probingOne = null;
                      probingProgress = null;
                    });
                  },
                  contextMenuBuilder: appTextContextMenu,
                ),
                const SizedBox(height: AppSpacing.sm),
                TextFormField(
                  initialValue: '',
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(
                    labelText: l10n.modelContextWindowOpt,
                  ),
                  onChanged: (value) => setState(() {
                    contextWindow = int.tryParse(value) ?? 0;
                    touchedFieldSources['contextWindow'] =
                        CapabilitySource.manual;
                  }),
                  contextMenuBuilder: appTextContextMenu,
                ),
                const SizedBox(height: AppSpacing.sm),
                ProbeTextField(
                  controller: maxOutCtl,
                  label: l10n.modelMaxTokensOpt,
                  hint: l10n.modelMaxTokensHint,
                  probeLabel: _withoutParenthetical(l10n.modelMaxTokensOpt),
                  probing: probingOne == ProbeTarget.maxOutput,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () => probeOne(ProbeTarget.maxOutput, (r) {
                    if (r.maxOutputTokens > 0) {
                      maxOutCtl.text = '${r.maxOutputTokens}';
                    }
                  }),
                ),
                const SizedBox(height: AppSpacing.sm),
                CapabilityProbeHeader(
                  onStop: probing
                      ? () {
                          probeOperation.supersede();
                          setState(() {
                            probing = false;
                            probingOne = null;
                            probingProgress = null;
                          });
                        }
                      : null,
                  heading: l10n.modelCapabilities,
                  probeLabel: l10n.modelAutoDetect,
                  percent: probingProgress == null
                      ? null
                      : (_probeProgressValue(probingProgress!) * 100).round(),
                  onPressed: probing || probingOne != null
                      ? null
                      : () async {
                          if (apiCtl.text.trim().isEmpty) {
                            notices.flash(
                              l10n.modelAutoDetectRequireApi,
                              level: NotificationLevel.warning,
                            );
                            return;
                          }
                          final provider = ref
                              .read(providersControllerProvider)
                              .asData
                              ?.value
                              .providers
                              .where((p) => p.id == providerId)
                              .firstOrNull;
                          if (provider == null) return;
                          final ticket = probeOperation.supersede();
                          final token = LlmCancelToken();
                          probeOperation.attach(ticket, token);
                          setState(() => probing = true);
                          try {
                            final r = await ref
                                .read(providersControllerProvider.notifier)
                                .probeCapabilities(
                                  provider,
                                  apiCtl.text.trim(),
                                  cancelToken: token,
                                  onProgress: (progress) {
                                    if (context.mounted &&
                                        ticket.isCurrent &&
                                        !token.isCancelled) {
                                      setState(
                                        () => probingProgress = progress,
                                      );
                                    }
                                  },
                                );
                            if (!context.mounted ||
                                ticket.isStale ||
                                token.isCancelled) {
                              return;
                            }
                            setState(() {
                              dirty = true;
                              // Every field is written ONLY when this run
                              // actually measured its target: an unmeasured
                              // target still carries an optimistic default (see
                              // [ProbedCapabilities.probed]), and applying that
                              // would silently replace the user's own value and
                              // stamp the guess as a measurement.
                              if (r.measured(ProbeTarget.vision)) {
                                vision = r.vision;
                                touchedFieldSources['vision'] =
                                    CapabilitySource.probed;
                              }
                              if (r.measured(ProbeTarget.documents)) {
                                documents = r.documents;
                                touchedFieldSources['documents'] =
                                    CapabilitySource.probed;
                              }
                              if (r.measured(ProbeTarget.tools)) {
                                tools = r.tools;
                                touchedFieldSources['tools'] =
                                    CapabilitySource.probed;
                              }
                              if (r.measured(ProbeTarget.video)) {
                                video = r.video;
                                touchedFieldSources['video'] =
                                    CapabilitySource.probed;
                              }
                              // Whether the model can HEAR. Gates the
                              // pronunciation model picker.
                              if (r.measured(ProbeTarget.audio)) {
                                audioIn = r.audioIn;
                                touchedFieldSources['audioIn'] =
                                    CapabilitySource.probed;
                              }
                              if (r.measured(ProbeTarget.imageGen) &&
                                  r.imageGen != null) {
                                imageGen = r.imageGen!;
                                touchedFieldSources['imageGen'] =
                                    CapabilitySource.probed;
                              }
                              if (r.measured(ProbeTarget.imageEdit) &&
                                  r.imageEdit != null) {
                                imageEdit = r.imageEdit!;
                                touchedFieldSources['imageEdit'] =
                                    CapabilitySource.probed;
                              }
                              if (r.measured(ProbeTarget.reasoning) &&
                                  r.reasoning != null) {
                                acceptsReasoningEffort = r.reasoning!;
                                touchedFieldSources['acceptsReasoningEffort'] =
                                    CapabilitySource.probed;
                                if (r.measured(ProbeTarget.reasoningOutput) &&
                                    r.reasoningOutput != null) {
                                  reasoningOutput = r.reasoningOutput!;
                                  touchedFieldSources['reasoningOutput'] =
                                      CapabilitySource.probed;
                                }
                                supportedReasoningLevels = r
                                    .supportedReasoningLevels
                                    .map((level) => level.name)
                                    .toList();
                                unsupportedReasoningLevels = r
                                    .unsupportedReasoningLevels
                                    .map((level) => level.name)
                                    .toList();
                              }
                              if (r.measured(ProbeTarget.temperature) &&
                                  r.temperature != null) {
                                acceptsTemperature = r.temperature!;
                                touchedFieldSources['acceptsTemperature'] =
                                    CapabilitySource.probed;
                              }
                              if (r.measured(ProbeTarget.maxOutput) &&
                                  r.maxOutputTokens > 0) {
                                maxOutCtl.text = '${r.maxOutputTokens}';
                                touchedFieldSources['maxOutputTokens'] =
                                    CapabilitySource.probed;
                              }
                              probing = false;
                              probingProgress = null;
                            });
                          } catch (e) {
                            if (!context.mounted ||
                                ticket.isStale ||
                                token.isCancelled) {
                              return;
                            }
                            setState(() {
                              probing = false;
                              probingProgress = null;
                            });
                            final notice = describeErrorNotice(
                              l10n,
                              e,
                              context: ErrorContext.tool,
                            );
                            Report.errorContext(
                              context,
                              'providers',
                              notice.message,
                              summary: notice.summary,
                              error: e,
                            );
                          } finally {
                            probeOperation.release(ticket);
                          }
                        },
                ),
                Text(
                  inferred ? l10n.modelCapsInferred : l10n.modelCapsManual,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
                CapabilityCheckRow(
                  label: l10n.modelCapVision,
                  value: vision,
                  onChanged: (v) =>
                      touch(() => vision = v, fields: const ['vision']),
                  probing: probingOne == ProbeTarget.vision,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () =>
                      probeOne(ProbeTarget.vision, (r) => vision = r.vision),
                ),
                CapabilityCheckRow(
                  label: l10n.modelCapDocs,
                  value: documents,
                  onChanged: (v) =>
                      touch(() => documents = v, fields: const ['documents']),
                  probing: probingOne == ProbeTarget.documents,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () => probeOne(
                    ProbeTarget.documents,
                    (r) => documents = r.documents,
                  ),
                ),
                CapabilityCheckRow(
                  label: l10n.modelCapVideo,
                  value: video,
                  onChanged: (v) =>
                      touch(() => video = v, fields: const ['video']),
                  probing: probingOne == ProbeTarget.video,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () =>
                      probeOne(ProbeTarget.video, (r) => video = r.video),
                ),
                // Hand-correctable like every other capability: the probe can
                // miss audio support on a gateway that returns a generic 400,
                // and without a checkbox there would be no way to fix it.
                CapabilityCheckRow(
                  label: l10n.modelCapAudio,
                  value: audioIn,
                  onChanged: (v) =>
                      touch(() => audioIn = v, fields: const ['audioIn']),
                  probing: probingOne == ProbeTarget.audio,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () =>
                      probeOne(ProbeTarget.audio, (r) => audioIn = r.audioIn),
                ),
                CapabilityLevelsRow(
                  label: l10n.modelCapThinkingLevels,
                  onView: () => _showReasoningLevels(
                    context,
                    supportedReasoningLevels,
                    unsupportedReasoningLevels,
                  ),
                  probing: probingOne == ProbeTarget.reasoning,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () => probeOne(ProbeTarget.reasoning, (r) {
                    if (r.reasoning != null) {
                      acceptsReasoningEffort = r.reasoning!;
                      supportedReasoningLevels = r.supportedReasoningLevels
                          .map((level) => level.name)
                          .toList();
                      unsupportedReasoningLevels = r.unsupportedReasoningLevels
                          .map((level) => level.name)
                          .toList();
                    }
                  }),
                ),
                CapabilityCheckRow(
                  label: l10n.modelCapTemperature,
                  value: acceptsTemperature,
                  onChanged: (v) => touch(
                    () => acceptsTemperature = v,
                    fields: const ['acceptsTemperature'],
                  ),
                  probing: probingOne == ProbeTarget.temperature,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () => probeOne(ProbeTarget.temperature, (r) {
                    if (r.temperature != null) {
                      acceptsTemperature = r.temperature!;
                    }
                  }),
                ),
                CapabilityCheckRow(
                  label: l10n.modelCapReasoningOutput,
                  value: reasoningOutput,
                  onChanged: (v) => touch(
                    () => reasoningOutput = v,
                    fields: const ['reasoningOutput'],
                  ),
                  probing: probingOne == ProbeTarget.reasoningOutput,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () => probeOne(ProbeTarget.reasoningOutput, (r) {
                    if (r.reasoningOutput != null) {
                      reasoningOutput = r.reasoningOutput!;
                    }
                  }),
                ),
                CapabilityCheckRow(
                  label: l10n.modelCapTools,
                  value: tools,
                  onChanged: (v) =>
                      touch(() => tools = v, fields: const ['tools']),
                  probing: probingOne == ProbeTarget.tools,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () =>
                      probeOne(ProbeTarget.tools, (r) => tools = r.tools),
                ),
                CapabilityCheckRow(
                  label: l10n.modelCapImageGen,
                  value: imageGen,
                  onChanged: (v) =>
                      touch(() => imageGen = v, fields: const ['imageGen']),
                  probing: probingOne == ProbeTarget.imageGen,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () => probeOne(ProbeTarget.imageGen, (r) {
                    if (r.imageGen != null) imageGen = r.imageGen!;
                  }),
                ),
                CapabilityCheckRow(
                  label: l10n.modelCapImageEdit,
                  value: imageEdit,
                  onChanged: (v) =>
                      touch(() => imageEdit = v, fields: const ['imageEdit']),
                  probing: probingOne == ProbeTarget.imageEdit,
                  busy: probing || probingOne != null,
                  onStop: stopProbe,
                  onProbe: () => probeOne(ProbeTarget.imageEdit, (r) {
                    if (r.imageEdit != null) imageEdit = r.imageEdit!;
                  }),
                ),
              ],
            );
          },
        ),
      ),
    );
    probeOperation.supersede();
    if (added == true) {
      if (apiCtl.text.trim().isEmpty) {
        notices.flash(
          l10n.modelRequireApiName,
          level: NotificationLevel.warning,
        );
        return;
      }
      // Start from a fresh [infer] on the FINAL api name so every field the
      // user/probe never touched carries the correct [CapabilitySource.
      // inferred] provenance (matching what a fresh `infer()` on this exact
      // name would stamp) — copyWith below overrides only the field VALUES,
      // leaving that provenance map intact, and stampProvenance then overlays
      // ONLY the fields this dialog actually changed.
      final finalApiName = apiCtl.text.trim();
      caps = ent.ModelCapabilities.infer(finalApiName)
          .copyWith(
            vision: vision,
            documents: documents,
            video: video,
            audioIn: audioIn,
            imageGen: imageGen,
            imageEdit: imageEdit,
            acceptsReasoningEffort: acceptsReasoningEffort,
            supportedReasoningLevels: supportedReasoningLevels,
            unsupportedReasoningLevels: unsupportedReasoningLevels,
            reasoningOutput: reasoningOutput,
            acceptsTemperature: acceptsTemperature,
            tools: tools,
            maxOutputTokens: int.tryParse(maxOutCtl.text.trim()) ?? 0,
            contextWindow: contextWindow,
            imageEndpoint: imageEndpoint,
            imageParamStyle: imageParamStyle,
            imageSizes: imageSizes,
            imageAspectRatios: imageAspectRatios,
            imageResolutions: imageResolutions,
            imageNativeBatch: imageNativeBatch,
          )
          .stampProvenance(touchedFieldSources);
      try {
        await ref
            .read(providersControllerProvider.notifier)
            .addModel(
              providerId: providerId,
              apiName: apiCtl.text.trim(),
              displayName: nameCtl.text.trim(),
              caps: caps,
            );
        notices.flash(l10n.modelAddSuccess(apiCtl.text.trim()));
      } catch (e) {
        AppLog.logLazy('provider', () => 'model add failed: $e');
        notices.push(l10n.modelAddFailed, level: NotificationLevel.error);
      }
    }
  }

  Future<void> _showEditProvider(
    BuildContext context,
    WidgetRef ref,
    ent.Provider provider,
  ) async {
    final l10n = AppLocalizations.of(context);
    final notices = ref.read(notificationServiceProvider.notifier);
    final nameCtl = TextEditingController(text: provider.name);
    final baseUrlCtl = TextEditingController(text: provider.baseUrl);
    final keyCtl = TextEditingController();
    // Remove key was tapped: the saved key goes on Save, stays on Cancel
    // (owner, 2026-11-30, REMOVE-KEY A). Only a provider that works without
    // a key offers it; the other kinds need one. Any key slot offers it,
    // saved key or not: a restore without keys leaves a slot with no key,
    // which Save then makes key-less too (owner, 2026-11-30, SET-57.10 A).
    final canRemoveKey =
        provider.kind == ProviderKind.openAiCompatible &&
        provider.keyRef.isNotEmpty;
    var removeKey = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => OwnedControllers(
        controllers: [nameCtl, baseUrlCtl, keyCtl],
        child: StatefulBuilder(
          builder: (context, setState) {
            final l10n = AppLocalizations.of(context);
            return FormDialog(
              // As the cloud speech provider's dialog on the same page, not
              // the card button's "Edit" (owner, 2026-11-25, SET-49 line 9
              // A).
              title: l10n.settingsVoiceEditProvider,
              submitLabel: l10n.providerSubmitSave,
              cancelLabel: l10n.actionCancel,
              onSubmit: () => submitProviderEndpoint(
                context,
                baseUrlCtl.text,
                withKey:
                    keyCtl.text.trim().isNotEmpty ||
                    (provider.keyPreview.isNotEmpty && !removeKey),
              ),
              children: [
                ProviderConnectionFields(
                  name: nameCtl,
                  baseUrl: baseUrlCtl,
                  apiKey: keyCtl,
                  savedKeyPreview: provider.keyPreview,
                  keyRemoved: removeKey,
                  onToggleKeyRemoval: canRemoveKey
                      ? () => setState(() {
                          removeKey = !removeKey;
                          if (removeKey) keyCtl.clear();
                        })
                      : null,
                  baseUrlHint: defaultBaseUrlFor(provider.kind).isEmpty
                      ? l10n.providerBaseUrlHint
                      : defaultBaseUrlFor(provider.kind),
                  onChanged: () => setState(() {
                    // A key typed after Remove key replaces it instead.
                    if (keyCtl.text.isNotEmpty) removeKey = false;
                  }),
                ),
                const SizedBox(height: AppSpacing.sm),
                ProviderTestButton(
                  // As it will be saved: without its key once removed.
                  provider: removeKey
                      ? ent.Provider(
                          id: provider.id,
                          name: provider.name,
                          kind: provider.kind,
                          baseUrl: provider.baseUrl,
                          keyRef: '',
                          extraHeaders: provider.extraHeaders,
                          enabled: provider.enabled,
                        )
                      : provider,
                  apiKey: keyCtl,
                  baseUrl: baseUrlCtl,
                ),
              ],
            );
          },
        ),
      ),
    );
    if (saved == true) {
      if (!context.mounted) return;
      try {
        await ref
            .read(providersControllerProvider.notifier)
            .updateProvider(
              provider,
              name: nameCtl.text.trim(),
              baseUrl: baseUrlCtl.text.trim(),
              newKey: keyCtl.text.trim().isEmpty ? null : keyCtl.text.trim(),
              removeKey: removeKey,
            );
        notices.flash(l10n.providerUpdateSuccess);
      } catch (e) {
        AppLog.logLazy('provider', () => 'provider update failed: $e');
        notices.push(l10n.providerUpdateFailed, level: NotificationLevel.error);
      }
    }
  }

  Future<void> _showEditModel(
    BuildContext context,
    WidgetRef ref,
    ent.Model model,
  ) async {
    final l10n = AppLocalizations.of(context);
    final notices = ref.read(notificationServiceProvider.notifier);
    final apiCtl = TextEditingController(text: model.apiName);
    final nameCtl = TextEditingController(text: model.displayName);
    final maxOutCtl = TextEditingController(
      text: model.caps.maxOutputTokens > 0
          ? '${model.caps.maxOutputTokens}'
          : '',
    );
    var contextWindow = model.caps.contextWindow;
    var vision = model.caps.vision;
    var documents = model.caps.documents;
    var video = model.caps.video;
    var audioIn = model.caps.audioIn;
    var imageGen = model.caps.imageGen;
    var imageEdit = model.caps.imageEdit;
    var acceptsReasoningEffort = model.caps.acceptsReasoningEffort;
    var supportedReasoningLevels = model.caps.supportedReasoningLevels;
    var unsupportedReasoningLevels = model.caps.unsupportedReasoningLevels;
    var reasoningOutput = model.caps.reasoningOutput;
    var acceptsTemperature = model.caps.acceptsTemperature;
    var tools = model.caps.tools;
    var probing = false;
    ProbeProgress? probingProgress;
    // Dialog-LOCAL intent only: full Auto-detect sets this so a subsequent
    // Save clears the model's learned overrides atomically as part of that
    // save. It must NOT trigger any repo/controller call by itself — Cancel
    // or dismissing the barrier has to leave persisted learned data
    // untouched, and the only way to guarantee that is to never write
    // anything until Save actually runs.
    var clearedLearnedOverrides = false;
    ProbeTarget? probingOne;
    // Per-field provenance for this dialog session (see the add-model dialog
    // for the full rationale). Fields never touched here keep whatever
    // provenance [model.caps] already carries — an ordinary rename or a
    // single checkbox flip must not stamp every OTHER capability as manual.
    final touchedFieldSources = <String, CapabilitySource>{};
    final probeOperation = OperationOwner<LlmCancelToken>(
      cancel: (token) => token.cancel(),
    );

    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => OwnedControllers(
        controllers: [apiCtl, nameCtl, maxOutCtl],
        child: Builder(
          builder: (context) {
            final l10n = AppLocalizations.of(context);
            return StatefulBuilder(
              builder: (context, setState) {
                // Hand-toggle: always [manual] provenance for the field(s) it
                // edits, regardless of what an earlier probe stamped there.
                void touch(
                  VoidCallback change, {
                  List<String> fields = const [],
                }) => setState(() {
                  change();
                  for (final f in fields) {
                    touchedFieldSources[f] = CapabilitySource.manual;
                  }
                });
                // Probes ONE capability and applies only that field; see the
                // add-model dialog for why. [apply] must write only what it asked
                // about — every other field on the result is a default, not a
                // measurement. A run that could not settle [target] writes nothing.
                Future<void> probeOne(
                  ProbeTarget target,
                  void Function(ProbedCapabilities) apply,
                ) async {
                  final provider = ref
                      .read(providersControllerProvider)
                      .asData
                      ?.value
                      .providers
                      .where((p) => p.id == model.providerId)
                      .firstOrNull;
                  if (provider == null) return;
                  final ticket = probeOperation.supersede();
                  final token = LlmCancelToken();
                  probeOperation.attach(ticket, token);
                  setState(() => probingOne = target);
                  try {
                    final r = await ref
                        .read(providersControllerProvider.notifier)
                        .probeCapabilities(
                          provider,
                          apiCtl.text.trim(),
                          only: target,
                          cancelToken: token,
                        );
                    if (!context.mounted ||
                        ticket.isStale ||
                        token.isCancelled) {
                      return;
                    }
                    if (!r.measured(target)) {
                      setState(() => probingOne = null);
                      notices.flash(
                        l10n.modelProbeInconclusive(
                          _withoutParenthetical(
                            _probeTargetLabel(l10n, target),
                          ),
                        ),
                        level: NotificationLevel.warning,
                      );
                      return;
                    }
                    setState(() {
                      apply(r);
                      for (final f
                          in _probeTargetFields[target] ?? const <String>[]) {
                        touchedFieldSources[f] = CapabilitySource.probed;
                      }
                      probingOne = null;
                    });
                  } catch (e) {
                    if (!context.mounted ||
                        ticket.isStale ||
                        token.isCancelled) {
                      return;
                    }
                    setState(() => probingOne = null);
                    final notice = describeErrorNotice(
                      l10n,
                      e,
                      context: ErrorContext.tool,
                    );
                    Report.errorContext(
                      context,
                      'providers',
                      notice.message,
                      summary: notice.summary,
                      error: e,
                    );
                  } finally {
                    probeOperation.release(ticket);
                  }
                }

                void stopProbe() {
                  probeOperation.supersede();
                  setState(() => probingOne = null);
                }

                return FormDialog(
                  title: l10n.modelActionEdit,
                  submitLabel: l10n.providerSubmitSave,
                  cancelLabel: l10n.actionCancel,
                  submitEnabled:
                      nameCtl.text.trim().isNotEmpty &&
                      apiCtl.text.trim().isNotEmpty,
                  onSubmit: () => Navigator.pop(context, true),
                  children: [
                    TextField(
                      controller: nameCtl,
                      decoration: InputDecoration(
                        labelText: l10n.modelDisplayName,
                        errorText: nameCtl.text.trim().isEmpty
                            ? l10n.modelDisplayNameRequired
                            : null,
                      ),
                      onChanged: (_) => setState(() {}),
                      contextMenuBuilder: appTextContextMenu,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    TextField(
                      controller: apiCtl,
                      decoration: InputDecoration(labelText: l10n.modelApiName),
                      onChanged: (_) {
                        probeOperation.supersede();
                        setState(() {
                          probing = false;
                          probingOne = null;
                          probingProgress = null;
                        });
                      },
                      contextMenuBuilder: appTextContextMenu,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    TextFormField(
                      initialValue: contextWindow > 0 ? '$contextWindow' : '',
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: InputDecoration(
                        labelText: l10n.modelContextWindowOpt,
                      ),
                      onChanged: (value) => touch(
                        () => contextWindow = int.tryParse(value) ?? 0,
                        fields: const ['contextWindow'],
                      ),
                      contextMenuBuilder: appTextContextMenu,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    ProbeTextField(
                      controller: maxOutCtl,
                      label: l10n.modelMaxTokensOpt,
                      hint: l10n.modelMaxTokensHint,
                      probeLabel: _withoutParenthetical(l10n.modelMaxTokensOpt),
                      probing: probingOne == ProbeTarget.maxOutput,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () => probeOne(ProbeTarget.maxOutput, (r) {
                        if (r.maxOutputTokens > 0) {
                          maxOutCtl.text = '${r.maxOutputTokens}';
                        }
                      }),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    CapabilityProbeHeader(
                      onStop: probing
                          ? () {
                              probeOperation.supersede();
                              setState(() {
                                probing = false;
                                probingOne = null;
                                probingProgress = null;
                              });
                            }
                          : null,
                      heading: l10n.modelCapabilities,
                      probeLabel: l10n.modelAutoDetect,
                      percent: probingProgress == null
                          ? null
                          : (_probeProgressValue(probingProgress!) * 100)
                                .round(),
                      onPressed: probing || probingOne != null
                          ? null
                          : () async {
                              if (apiCtl.text.trim().isEmpty) {
                                notices.flash(
                                  l10n.modelAutoDetectRequireApi,
                                  level: NotificationLevel.warning,
                                );
                                return;
                              }
                              final provider = ref
                                  .read(providersControllerProvider)
                                  .asData
                                  ?.value
                                  .providers
                                  .where((p) => p.id == model.providerId)
                                  .firstOrNull;
                              if (provider == null) return;
                              final ticket = probeOperation.supersede();
                              final token = LlmCancelToken();
                              probeOperation.attach(ticket, token);
                              setState(() => probing = true);
                              try {
                                final r = await ref
                                    .read(providersControllerProvider.notifier)
                                    .probeCapabilities(
                                      provider,
                                      apiCtl.text.trim(),
                                      cancelToken: token,
                                      onProgress: (progress) {
                                        if (context.mounted &&
                                            ticket.isCurrent &&
                                            !token.isCancelled) {
                                          setState(
                                            () => probingProgress = progress,
                                          );
                                        }
                                      },
                                    );
                                if (!context.mounted ||
                                    ticket.isStale ||
                                    token.isCancelled) {
                                  return;
                                }
                                clearedLearnedOverrides = true;
                                setState(() {
                                  // Applied per-target and only when measured; see
                                  // the add-model dialog for the full rationale.
                                  if (r.measured(ProbeTarget.vision)) {
                                    vision = r.vision;
                                    touchedFieldSources['vision'] =
                                        CapabilitySource.probed;
                                  }
                                  if (r.measured(ProbeTarget.documents)) {
                                    documents = r.documents;
                                    touchedFieldSources['documents'] =
                                        CapabilitySource.probed;
                                  }
                                  if (r.measured(ProbeTarget.tools)) {
                                    tools = r.tools;
                                    touchedFieldSources['tools'] =
                                        CapabilitySource.probed;
                                  }
                                  if (r.measured(ProbeTarget.video)) {
                                    video = r.video;
                                    touchedFieldSources['video'] =
                                        CapabilitySource.probed;
                                  }
                                  // Whether the model can HEAR. Gates the
                                  // pronunciation model picker.
                                  if (r.measured(ProbeTarget.audio)) {
                                    audioIn = r.audioIn;
                                    touchedFieldSources['audioIn'] =
                                        CapabilitySource.probed;
                                  }
                                  if (r.measured(ProbeTarget.imageGen) &&
                                      r.imageGen != null) {
                                    imageGen = r.imageGen!;
                                    touchedFieldSources['imageGen'] =
                                        CapabilitySource.probed;
                                  }
                                  if (r.measured(ProbeTarget.imageEdit) &&
                                      r.imageEdit != null) {
                                    imageEdit = r.imageEdit!;
                                    touchedFieldSources['imageEdit'] =
                                        CapabilitySource.probed;
                                  }
                                  if (r.measured(ProbeTarget.reasoning) &&
                                      r.reasoning != null) {
                                    acceptsReasoningEffort = r.reasoning!;
                                    touchedFieldSources['acceptsReasoningEffort'] =
                                        CapabilitySource.probed;
                                    if (r.measured(
                                          ProbeTarget.reasoningOutput,
                                        ) &&
                                        r.reasoningOutput != null) {
                                      reasoningOutput = r.reasoningOutput!;
                                      touchedFieldSources['reasoningOutput'] =
                                          CapabilitySource.probed;
                                    }
                                    supportedReasoningLevels = r
                                        .supportedReasoningLevels
                                        .map((level) => level.name)
                                        .toList();
                                    unsupportedReasoningLevels = r
                                        .unsupportedReasoningLevels
                                        .map((level) => level.name)
                                        .toList();
                                  }
                                  if (r.measured(ProbeTarget.temperature) &&
                                      r.temperature != null) {
                                    acceptsTemperature = r.temperature!;
                                    touchedFieldSources['acceptsTemperature'] =
                                        CapabilitySource.probed;
                                  }
                                  if (r.measured(ProbeTarget.maxOutput) &&
                                      r.maxOutputTokens > 0) {
                                    maxOutCtl.text = '${r.maxOutputTokens}';
                                    touchedFieldSources['maxOutputTokens'] =
                                        CapabilitySource.probed;
                                  }
                                  probing = false;
                                  probingProgress = null;
                                });
                              } catch (e) {
                                if (!context.mounted ||
                                    ticket.isStale ||
                                    token.isCancelled) {
                                  return;
                                }
                                setState(() {
                                  probing = false;
                                  probingProgress = null;
                                });
                                final notice = describeErrorNotice(
                                  l10n,
                                  e,
                                  context: ErrorContext.tool,
                                );
                                Report.errorContext(
                                  context,
                                  'providers',
                                  notice.message,
                                  summary: notice.summary,
                                  error: e,
                                );
                              } finally {
                                probeOperation.release(ticket);
                              }
                            },
                    ),
                    CapabilityCheckRow(
                      label: l10n.modelCapVision,
                      value: vision,
                      onChanged: (v) =>
                          touch(() => vision = v, fields: const ['vision']),
                      probing: probingOne == ProbeTarget.vision,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () => probeOne(
                        ProbeTarget.vision,
                        (r) => vision = r.vision,
                      ),
                    ),
                    CapabilityCheckRow(
                      label: l10n.modelCapDocs,
                      value: documents,
                      onChanged: (v) => touch(
                        () => documents = v,
                        fields: const ['documents'],
                      ),
                      probing: probingOne == ProbeTarget.documents,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () => probeOne(
                        ProbeTarget.documents,
                        (r) => documents = r.documents,
                      ),
                    ),
                    CapabilityCheckRow(
                      label: l10n.modelCapVideo,
                      value: video,
                      onChanged: (v) =>
                          touch(() => video = v, fields: const ['video']),
                      probing: probingOne == ProbeTarget.video,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () =>
                          probeOne(ProbeTarget.video, (r) => video = r.video),
                    ),
                    // See the add-model dialog: the probe can miss audio support, so
                    // it must remain hand-correctable.
                    CapabilityCheckRow(
                      label: l10n.modelCapAudio,
                      value: audioIn,
                      onChanged: (v) =>
                          touch(() => audioIn = v, fields: const ['audioIn']),
                      probing: probingOne == ProbeTarget.audio,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () => probeOne(
                        ProbeTarget.audio,
                        (r) => audioIn = r.audioIn,
                      ),
                    ),
                    CapabilityLevelsRow(
                      label: l10n.modelCapThinkingLevels,
                      onView: () => _showReasoningLevels(
                        context,
                        supportedReasoningLevels,
                        unsupportedReasoningLevels,
                      ),
                      probing: probingOne == ProbeTarget.reasoning,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () => probeOne(ProbeTarget.reasoning, (r) {
                        if (r.reasoning != null) {
                          acceptsReasoningEffort = r.reasoning!;
                          supportedReasoningLevels = r.supportedReasoningLevels
                              .map((level) => level.name)
                              .toList();
                          unsupportedReasoningLevels = r
                              .unsupportedReasoningLevels
                              .map((level) => level.name)
                              .toList();
                        }
                      }),
                    ),
                    CapabilityCheckRow(
                      label: l10n.modelCapTemperature,
                      value: acceptsTemperature,
                      onChanged: (v) => touch(
                        () => acceptsTemperature = v,
                        fields: const ['acceptsTemperature'],
                      ),
                      probing: probingOne == ProbeTarget.temperature,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () => probeOne(ProbeTarget.temperature, (r) {
                        if (r.temperature != null) {
                          acceptsTemperature = r.temperature!;
                        }
                      }),
                    ),
                    CapabilityCheckRow(
                      label: l10n.modelCapReasoningOutput,
                      value: reasoningOutput,
                      onChanged: (v) => touch(
                        () => reasoningOutput = v,
                        fields: const ['reasoningOutput'],
                      ),
                      probing: probingOne == ProbeTarget.reasoningOutput,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () => probeOne(ProbeTarget.reasoningOutput, (r) {
                        if (r.reasoningOutput != null) {
                          reasoningOutput = r.reasoningOutput!;
                        }
                      }),
                    ),
                    CapabilityCheckRow(
                      label: l10n.modelCapTools,
                      value: tools,
                      onChanged: (v) =>
                          touch(() => tools = v, fields: const ['tools']),
                      probing: probingOne == ProbeTarget.tools,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () =>
                          probeOne(ProbeTarget.tools, (r) => tools = r.tools),
                    ),
                    CapabilityCheckRow(
                      label: l10n.modelCapImageGen,
                      value: imageGen,
                      onChanged: (v) =>
                          touch(() => imageGen = v, fields: const ['imageGen']),
                      probing: probingOne == ProbeTarget.imageGen,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () => probeOne(ProbeTarget.imageGen, (r) {
                        if (r.imageGen != null) imageGen = r.imageGen!;
                      }),
                    ),
                    CapabilityCheckRow(
                      label: l10n.modelCapImageEdit,
                      value: imageEdit,
                      onChanged: (v) => touch(
                        () => imageEdit = v,
                        fields: const ['imageEdit'],
                      ),
                      probing: probingOne == ProbeTarget.imageEdit,
                      busy: probing || probingOne != null,
                      onStop: stopProbe,
                      onProbe: () => probeOne(ProbeTarget.imageEdit, (r) {
                        if (r.imageEdit != null) imageEdit = r.imageEdit!;
                      }),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );

    probeOperation.supersede();
    if (saved == true) {
      if (apiCtl.text.trim().isEmpty) {
        notices.flash(
          l10n.modelRequireApiName,
          level: NotificationLevel.warning,
        );
        return;
      }
      try {
        // Re-seed the per-model image transport/size params from the name
        // heuristic when they are missing (e.g. a model saved before these
        // fields existed) so image routing works without re-adding the model.
        // The user's explicit flags (vision/imageGen/…) are always honored.
        final apiName = apiCtl.text.trim();
        final seed = ent.ModelCapabilities.infer(apiName);
        final base = model.caps;
        final needsImageSeed =
            imageGen &&
            base.imageSizes.isEmpty &&
            base.imageAspectRatios.isEmpty;
        await ref
            .read(providersControllerProvider.notifier)
            .updateModel(
              model,
              apiName: apiName,
              displayName: nameCtl.text.trim(),
              caps: model.caps
                  .copyWith(
                    vision: vision,
                    documents: documents,
                    video: video,
                    audioIn: audioIn,
                    imageGen: imageGen,
                    imageEdit: imageEdit,
                    acceptsReasoningEffort: acceptsReasoningEffort,
                    supportedReasoningLevels: supportedReasoningLevels,
                    unsupportedReasoningLevels: unsupportedReasoningLevels,
                    reasoningOutput: reasoningOutput,
                    acceptsTemperature: acceptsTemperature,
                    tools: tools,
                    contextWindow: contextWindow,
                    maxOutputTokens: int.tryParse(maxOutCtl.text.trim()) ?? 0,
                    imageEndpoint: needsImageSeed ? seed.imageEndpoint : null,
                    imageParamStyle: needsImageSeed
                        ? seed.imageParamStyle
                        : null,
                    imageSizes: needsImageSeed ? seed.imageSizes : null,
                    imageAspectRatios: needsImageSeed
                        ? seed.imageAspectRatios
                        : null,
                    imageResolutions: needsImageSeed
                        ? seed.imageResolutions
                        : null,
                    imageNativeBatch: needsImageSeed
                        ? seed.imageNativeBatch
                        : null,
                  )
                  .stampProvenance(touchedFieldSources),
              // Applied atomically, inside the same save transaction, by
              // updateModelPreservingLearned — never as a separate write
              // triggered the moment Auto-detect ran.
              clearLearnedOverrides: clearedLearnedOverrides,
            );
        notices.flash(l10n.modelUpdateSuccess);
      } catch (e) {
        AppLog.error('providers', 'model update failed', e);
        final notice = describeErrorNotice(l10n, e, context: ErrorContext.tool);
        notices.push(
          notice.message,
          summary: notice.summary,
          level: NotificationLevel.error,
        );
      }
    }
  }

  Future<void> _showModelTags(
    BuildContext context,
    WidgetRef ref,
    ent.Model model,
    List<ent.Tag> allTags,
  ) async {
    final l10n = AppLocalizations.of(context);
    final selected = await showModelTagsDialog(
      context: context,
      title: l10n.modelTagsTitle(model.displayName),
      initialSelected: {...model.tagIds},
      tagsOf: (ref) =>
          ref.watch(providersControllerProvider).asData?.value.tags ?? allTags,
      onCreateTag: (ref, label, color) => ref
          .read(providersControllerProvider.notifier)
          .createTag(label, color),
    );

    if (selected != null && context.mounted) {
      await ref
          .read(providersControllerProvider.notifier)
          .setModelTags(model, selected);
      if (context.mounted) {
        Report.info(
          'providers',
          AppLocalizations.of(context).modelTagsUpdated,
          context: context,
        );
      }
    }
  }

  Future<void> _showBrowseModels(
    BuildContext context,
    WidgetRef ref,
    ent.Provider provider,
  ) async {
    final ctl = ref.read(providersControllerProvider.notifier);
    final parentContext = context;
    final existing =
        ref
            .read(providersControllerProvider)
            .asData
            ?.value
            .modelsFor(provider.id)
            .map((m) => m.apiName)
            .toSet() ??
        <String>{};

    await showAppPickerSheet<void>(
      context: context,
      builder: (context) => BrowseModelsDialog(
        provider: provider,
        existing: existing,
        fetch: (cancelToken) =>
            ctl.fetchModels(provider, cancelToken: cancelToken),
        onEdit: () async {
          Navigator.pop(context);
          await _showEditProvider(parentContext, ref, provider);
        },
        onAdd: (apiName) async {
          await ctl.addModel(
            providerId: provider.id,
            apiName: apiName,
            // Blank: the controller makes a readable name from the API name.
            displayName: '',
          );
          if (context.mounted) {
            Report.info(
              'providers',
              AppLocalizations.of(context).modelAddSuccess(apiName),
              context: context,
            );
          }
        },
      ),
    );
  }
}

class BrowseModelsDialog extends StatefulWidget {
  /// Plain-id flavor (the LLM Providers screen): rows show the raw model id.
  BrowseModelsDialog({
    super.key,
    required this.provider,
    required this.existing,
    required Future<List<String>> Function(LlmCancelToken cancelToken) fetch,
    required Future<void> Function(String apiName) onAdd,
    this.onEdit,
  }) : fetchEntries = ((cancelToken) async => (await fetch(
         cancelToken,
       )).map((id) => BrowseModelEntry(apiName: id)).toList()),
       onAddEntry = ((entry) async {
         await onAdd(entry.apiName);
         return true;
       }),
       filteredLabel = null;

  /// Rich flavor: the caller supplies labels/badges it already knows (e.g.
  /// cloud speech models, whose kind comes straight from the vendor catalog).
  const BrowseModelsDialog.entries({
    super.key,
    required this.provider,
    required this.existing,
    required this.fetchEntries,
    required this.onAddEntry,
    this.filteredLabel,
    this.onEdit,
  });

  final ent.Provider provider;
  final Set<String> existing;
  final Future<List<BrowseModelEntry>> Function(LlmCancelToken cancelToken)
  fetchEntries;
  final Future<bool> Function(BrowseModelEntry entry) onAddEntry;
  final String? filteredLabel;
  final Future<void> Function()? onEdit;

  @override
  State<BrowseModelsDialog> createState() => _BrowseModelsDialogState();
}

class _BrowseModelsDialogState extends State<BrowseModelsDialog>
    with SingleTickerProviderStateMixin {
  late Future<List<BrowseModelEntry>> _future;
  final _operation = OperationOwner<LlmCancelToken>(
    cancel: (token) => token.cancel(),
  );
  bool _stopped = false;
  final _filterCtl = TextEditingController();
  final _scrollCtl = ScrollController();
  final _sttScrollCtl = ScrollController();
  final _ttsScrollCtl = ScrollController();
  final _added = <String>{};
  final _pending = <String>{};
  var _filter = '';

  /// When true, also show entries the speech heuristic didn't recognise.
  var _showAll = false;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void dispose() {
    _operation.supersede();
    _filterCtl.dispose();
    _scrollCtl.dispose();
    _sttScrollCtl.dispose();
    _ttsScrollCtl.dispose();
    super.dispose();
  }

  Future<List<BrowseModelEntry>> _load() async {
    final ticket = _operation.supersede();
    final token = LlmCancelToken();
    _operation.attach(ticket, token);
    try {
      final entries = await widget.fetchEntries(token);
      return ticket.isCurrent && !token.isCancelled ? entries : const [];
    } catch (error) {
      if (ticket.isStale || token.isCancelled) return const [];
      rethrow;
    } finally {
      _operation.release(ticket);
    }
  }

  void _reload() => setState(() {
    _stopped = false;
    _future = _load();
  });

  void _stop() {
    _operation.supersede();
    setState(() {
      _stopped = true;
      _future = Future.value(const <BrowseModelEntry>[]);
    });
  }

  Future<void> _add(BrowseModelEntry entry) async {
    final id = entry.apiName;
    if (widget.existing.contains(id) ||
        _added.contains(id) ||
        _pending.contains(id)) {
      return;
    }
    setState(() => _pending.add(id));
    try {
      final saved = await widget.onAddEntry(entry);
      if (saved && mounted) setState(() => _added.add(id));
    } catch (error) {
      AppLog.log('providers', 'model add failed: $error');
      if (mounted) {
        final notice = describeErrorNotice(
          AppLocalizations.of(context),
          error,
          context: ErrorContext.tool,
        );
        Report.errorContext(
          context,
          'providers',
          notice.message,
          summary: notice.summary,
          error: error,
        );
      }
    } finally {
      if (mounted) setState(() => _pending.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    // No height/keyboard handling here: this dialog is always hosted in an
    // AppPickerSheet, which already sizes to 61.8% and pads for the keyboard.
    // Doing it again subtracted the keyboard TWICE and forced an inner box
    // taller than the sheet's own constraint, so with the keyboard up the list
    // was clipped — only the first model showed above a blank area. Just fill
    // whatever the sheet gives us.
    return FutureBuilder<List<BrowseModelEntry>>(
      future: _future,
      builder: (context, snap) {
        final loading = snap.connectionState != ConnectionState.done;
        final all = snap.data ?? const <BrowseModelEntry>[];
        // Entries the speech heuristic didn't recognise are hidden until
        // "Show all" — see BrowseModelEntry.primary.
        final hiddenCount = all.where((m) => !m.primary).length;
        // Every word typed, in the API or shown name, in any order
        // (XC-73.6 A). Messages follow the trimmed filter too: a filter of
        // only a space matches everything, so an empty tab says it is
        // empty (SET-43 line 1).
        final filter = ListSearch(_filter);
        final filtering = !filter.isEmpty;
        final filtered = all
            .where((m) => _showAll || m.primary)
            .where((m) => filter.matches([m.apiName, m.displayName]))
            .toList();

        Widget buildList(
          List<BrowseModelEntry> list,
          String emptyMessage,
          ScrollController ctl,
        ) {
          if (list.isEmpty) {
            return ScrollWhenShort(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Text(emptyMessage, textAlign: TextAlign.center),
              ),
            );
          }
          return Scrollbar(
            controller: ctl,
            child: ListView.builder(
              controller: ctl,
              physics: const AlwaysScrollableScrollPhysics(),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              // With the 8 px above it, the first row's highlight starts
              // 16 px under the filter field or the tabs (the layer rule,
              // DESIGN.md §4).
              padding: const EdgeInsets.only(
                top: AppSpacing.sm,
                bottom: AppSpacing.lg,
              ),
              itemCount: list.length,
              itemBuilder: (context, i) {
                final entry = list[i];
                final id = entry.apiName;
                final already =
                    widget.existing.contains(id) || _added.contains(id);
                final badge = entry.badge;
                // Borderless row, matching the model picker sheet.
                //
                // Hover is driven by MouseRegion rather than ListTile's own
                // overlay: the row is deliberately NOT tappable (only "+"
                // adds), and a ListTile with onTap == null renders no hover
                // state at all. This keeps the highlight while leaving the
                // add action solely on the button.
                return HoverRow(
                  radius: AppRadius.sm,
                  // Added rows keep a clearly visible blue wash so what's
                  // already in your list reads at a glance while scanning.
                  staticColor: already
                      ? theme.colorScheme.primary.withValues(alpha: 0.22)
                      : null,
                  child: ListTile(
                    dense: true,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                    ),
                    title: Text(
                      entry.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                    subtitle: badge == null
                        ? null
                        : Text(
                            badge,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                    // The ✓ in the + button's 48 px slot, so added and new
                    // models end in one column (owner, 2026-11-11, SET-33.1).
                    trailing: already
                        ? SizedBox.square(
                            dimension: kMinInteractiveDimension,
                            child: Center(
                              child: Icon(
                                AppIcons.statusCheck,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          )
                        : _AddPillButton(
                            onPressed: _pending.contains(id)
                                ? null
                                : () => _add(entry),
                          ),
                    // Adding is deliberate: only the "+" button commits it,
                    // so a stray click while scanning can't add a model.
                    onTap: null,
                  ),
                );
              },
            ),
          );
        }

        final hasKinds = all.any(
          (m) => m.kind == ModelKind.stt || m.kind == ModelKind.tts,
        );
        // The error, empty and stopped messages are centred in the room left
        // and scroll where the sheet is shorter, so Retry and Edit can be
        // reached on a phone on its side or at large text (XC-41.18's rule;
        // owner, 2026-11-11, REG-247.12).
        Expanded contentWidget;

        // Stop is local control flow, not the replacement future's loading state.
        if (_stopped) {
          contentWidget = Expanded(
            child: ScrollWhenShort(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.actionStopped),
                  TextButton(onPressed: _reload, child: Text(l10n.actionRetry)),
                ],
              ),
            ),
          );
        } else if (loading) {
          contentWidget = Expanded(
            child: Center(child: CircleStopButton(onStop: _stop, diameter: 40)),
          );
        } else if (snap.hasError) {
          final error = snap.error;
          AppLog.logLazy('provider', () => 'model listing failed: $error');
          contentWidget = Expanded(
            child: ScrollWhenShort(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SharedErrorPanel(
                    error: error ?? l10n.providerTestFailed,
                    onRetry: _reload,
                    errorContext: ErrorContext.tool,
                  ),
                  TextButton(
                    onPressed: widget.onEdit,
                    child: Text(l10n.providerEdit),
                  ),
                ],
              ),
            ),
          );
        } else if (all.isEmpty) {
          contentWidget = Expanded(
            child: ScrollWhenShort(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Text(l10n.modelBrowseEmpty, textAlign: TextAlign.center),
              ),
            ),
          );
        } else if (!hasKinds || _showAll) {
          // ClipRect for the same reason as the tabbed case: keep the
          // scrolling rows' hover highlight inside the list's bounds.
          contentWidget = Expanded(
            child: ClipRect(
              child: buildList(
                filtered,
                filtering ? l10n.modelSearchNoMatches : '',
                _scrollCtl,
              ),
            ),
          );
        } else {
          final sttEntries = filtered
              .where((m) => m.kind == ModelKind.stt)
              .toList();
          final ttsEntries = filtered
              .where((m) => m.kind == ModelKind.tts)
              .toList();
          // Count what's VISIBLE, not the raw catalog. An OpenAI-compatible
          // gateway returns every model it hosts (hundreds, on a large
          // gateway) with the non-speech ones flagged looksLikeSpeech=false
          // and their kind defaulted to TTS — so counting `all` showed
          // "TTS (222)" above a list of 2. `filtered` already honours the
          // heuristic + the "Show all" toggle + the search text.
          final sttTotal = sttEntries.length;
          final ttsTotal = ttsEntries.length;

          int initialIndex = 0;
          if (sttTotal == 0 && ttsTotal > 0) {
            initialIndex = 1;
          }

          contentWidget = Expanded(
            child: DefaultTabController(
              length: 2,
              initialIndex: initialIndex,
              child: Column(
                children: [
                  TabBar(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                    ),
                    // Shorter than Material's 46px default tab: these are a
                    // compact two-way filter, not a primary nav bar.
                    labelPadding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                    // 32 px at the default text, growing with it (DESIGN.md).
                    tabs: compactTabs(
                      context,
                      height: 32,
                      labels: [
                        l10n.providerTabStt(sttTotal),
                        l10n.providerTabTts(ttsTotal),
                      ],
                    ),
                  ),
                  // The list's own 8 px top padding plus this puts the first
                  // row 16 px under the tabs, as the filter field's 8 above
                  // them (the layer rule, DESIGN.md §4).
                  const SizedBox(height: AppSpacing.sm),
                  // CLIP the scroll area. Without this the list paints
                  // outside its box while scrolling, so a hovered first row
                  // drew its rounded highlight straight over the TabBar
                  // above (the SizedBox gap only separates them at rest).
                  Expanded(
                    child: ClipRect(
                      child: TabBarView(
                        children: [
                          buildList(
                            sttEntries,
                            filtering
                                ? l10n.modelSearchNoMatches
                                : l10n.modelBrowseSttEmpty,
                            _sttScrollCtl,
                          ),
                          buildList(
                            ttsEntries,
                            filtering
                                ? l10n.modelSearchNoMatches
                                : l10n.modelBrowseTtsEmpty,
                            _ttsScrollCtl,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        // Show all and the label it toggles to, the pill with the text
        // buttons' own default padding (owner, 2026-11-15).
        final showAllLabels = [
          l10n.modelBrowseShowAll(hiddenCount),
          widget.filteredLabel ?? l10n.modelBrowseSpeechOnly,
        ];
        // In the search box, the pill as tall as its label and its Material
        // padding (36 px in English, the box's height; owner, 2026-12-01,
        // BD-SEARCH-HEIGHT C), its 48 px target, centred on it, reaching
        // past the box into the gaps above and below it (DESIGN.md §2: a
        // 48 px hit target is not a 48 px painted control); on its own row
        // under the box, its target in that row.
        Widget showAllButton({required bool inField}) => TextButton(
          style: TextButton.styleFrom(
            foregroundColor: context.appAccentText,
            minimumSize: const Size(0, _kShowAllHeight),
            tapTargetSize: inField
                ? MaterialTapTargetSize.shrinkWrap
                : MaterialTapTargetSize.padded,
          ),
          onPressed: () => setState(() => _showAll = !_showAll),
          child: Text(showAllLabels[_showAll ? 1 : 0]),
        );
        final hasShowAll = hiddenCount > 0;

        // Show all's 48 px target reaches into the gaps around the box
        // ([ReachingTarget]).
        return ReachScope(
          child: Column(
            children: [
              AppPickerHeader(
                title: l10n.modelBrowseTitle(widget.provider.name),
              ),
              LayoutBuilder(
                builder: (context, constraints) {
                  // Show all sits in the field where the hint still fits beside
                  // it on its two lines, broken only between words; otherwise
                  // on a row of its own under the field, at its end, as a
                  // centred title moves to a row of its own when the bar leaves
                  // it too little room (owner, 2026-11-15, BROWSE-1 A).
                  final inField =
                      hasShowAll &&
                      _filterLeavesHintRoom(
                        context,
                        fieldWidth: constraints.maxWidth - 2 * AppSpacing.md,
                        hint: l10n.commonSearch,
                        labels: showAllLabels,
                      );
                  // 8 px under the title, as the other pickers' search
                  // (the layer rule, DESIGN.md §4).
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        // The app's search box: its hint wraps between words
                        // onto a second line where Show all leaves it too
                        // little room for one (XC-50.14), rather than being
                        // cut.
                        SearchBox(
                          controller: _filterCtl,
                          suffixIcon: inField
                              ? Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: AppSpacing.sm,
                                  ),
                                  child: ReachingTarget(
                                    child: showAllButton(inField: true),
                                  ),
                                )
                              : null,
                          onChanged: (v) => setState(() => _filter = v),
                        ),
                        if (hasShowAll && !inField)
                          showAllButton(inField: false),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              Expanded(child: StopFocusHandoff(child: contentWidget.child)),
            ],
          ),
        );
      },
    );
  }
}

/// Show all's least drawn height (owner, 2026-11-15, BROWSE-1 A).
const double _kShowAllHeight = 34;

/// The room the outline filter field keeps beside its hint: the search
/// icon's 48 px slot and Material 3's 4 px gaps before and after the hint.
const double _kFilterHintChrome = kMinInteractiveDimension + 2 * 4;

/// The lines the filter hint may wrap onto (XC-50.14).
const int _kFilterHintLines = 2;

/// Whether a filter field [fieldWidth] wide leaves [hint] room beside a Show
/// all button in it holding the widest of [labels] (the label it shows and
/// the one it toggles to, so a tap never moves it): room for the hint on its
/// [_kFilterHintLines] lines, broken only between words. English breaks at
/// its spaces (Filter / models…); Chinese where the text engine puts word
/// ends (筛选 / 模型…), never inside a word ([WholeWordsText]).
bool _filterLeavesHintRoom(
  BuildContext context, {
  required double fieldWidth,
  required String hint,
  required List<String> labels,
}) {
  final theme = Theme.of(context);
  final padding = const TextButton(
    onPressed: null,
    child: SizedBox(),
  ).defaultStyleOf(context).padding!.resolve(const {})!;
  var label = 0.0;
  for (final text in labels) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: theme.textTheme.labelLarge),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    if (painter.width > label) label = painter.width;
    painter.dispose();
  }
  final room =
      fieldWidth -
      _kFilterHintChrome -
      (label + padding.horizontal) -
      AppSpacing.sm;
  final style = theme.textTheme.bodyLarge;
  return room >= WholeWordsText.longestWord(context, hint, style: style) &&
      WholeWordsText.lineCount(context, hint, style: style, width: room) <=
          _kFilterHintLines;
}

class _AddPillButton extends StatefulWidget {
  final VoidCallback? onPressed;
  const _AddPillButton({required this.onPressed});

  @override
  State<_AddPillButton> createState() => _AddPillButtonState();
}

class _AddPillButtonState extends State<_AddPillButton> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      // The button's own tooltip, not an outer Tooltip: an outer one's text
      // lands on an ancestor semantics node, so TalkBack found the button
      // itself unnamed.
      child: IconButton(
        tooltip: AppLocalizations.of(context).modelAddTooltip,
        icon: Icon(
          AppIcons.add,
          color: _hovering
              ? theme.colorScheme.primary
              : theme.colorScheme.onSurfaceVariant,
        ),
        onPressed: widget.onPressed,
      ),
    );
  }
}

String _probeTargetLabel(AppLocalizations l10n, ProbeTarget target) =>
    switch (target) {
      ProbeTarget.vision => l10n.modelCapVision,
      ProbeTarget.documents => l10n.modelCapDocs,
      ProbeTarget.video => l10n.modelCapVideo,
      ProbeTarget.audio => l10n.modelCapAudio,
      ProbeTarget.tools => l10n.modelCapTools,
      ProbeTarget.maxOutput => l10n.modelMaxTokensOpt,
      ProbeTarget.imageGen => l10n.modelCapImageGen,
      ProbeTarget.imageEdit => l10n.modelCapImageEdit,
      ProbeTarget.reasoning => l10n.modelCapReasoning,
      ProbeTarget.temperature => l10n.modelCapTemperature,
      ProbeTarget.reasoningOutput => l10n.modelCapReasoningOutput,
    };

String _withoutParenthetical(String label) =>
    label.replaceAll(RegExp(r'\s*(\([^)]*\)|（[^）]*）)'), '').trim();

double _probeProgressValue(ProbeProgress progress) => switch (progress) {
  CapabilityProbeProgress(:final completed, :final total) =>
    (completed / total).clamp(0, 1),
  ReasoningLevelProbeProgress(:final completed, :final total) =>
    (completed / total).clamp(0, 1),
};

Future<void> _showReasoningLevels(
  BuildContext context,
  List<String> supported,
  List<String> unsupported,
) => showDialog<void>(
  context: context,
  builder: (dialogContext) {
    final l10n = AppLocalizations.of(dialogContext);
    String labels(List<String> levels) => levels.isEmpty
        ? '—'
        : levels
              .map((name) {
                final known = ReasoningEffort.values
                    .where((effort) => effort.name == name)
                    .firstOrNull;
                return known == null ? '—' : reasoningEffortLabel(l10n, known);
              })
              .join(l10n.listSeparator);
    return AlertDialog(
      title: Text(l10n.modelCapThinkingLevels),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.modelThinkingLevelsSupported),
          Padding(
            padding: const EdgeInsets.only(left: AppSpacing.md),
            child: Text(labels(supported)),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(l10n.modelThinkingLevelsUnsupported),
          Padding(
            padding: const EdgeInsets.only(left: AppSpacing.md),
            child: Text(labels(unsupported)),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(l10n.actionClose),
        ),
      ],
    );
  },
);
