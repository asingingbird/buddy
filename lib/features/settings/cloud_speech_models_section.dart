import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/list_search.dart';
import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/llm/llm_enums.dart';
import '../../domain/llm/llm_error.dart';
import '../../domain/speech/speaker.dart';
import '../../l10n/app_localizations.dart';
import '../../services/credentials/provider_catalog_service.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../services/speech/cloud/adapters/openai_speech_adapter.dart';
import '../../services/speech/cloud/cloud_speech_adapter.dart';
import '../../services/speech/speech_backend_resolver.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/confirm_destructive_dialog.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/form_dialog.dart';
import '../../ui/widgets/menu_picker_field.dart';
import '../../ui/widgets/min_row_height.dart';
import '../../ui/widgets/missing_key_banner.dart';
import '../../ui/widgets/model_tag_chip.dart';
import '../../ui/widgets/owned_controllers.dart';
import '../../ui/widgets/pill_list_editor.dart';
import '../../ui/widgets/provider_actions_footer.dart';
import '../../ui/widgets/provider_connection_fields.dart';
import '../../ui/widgets/scroll_when_short.dart';
import '../../ui/widgets/search_box.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/tag_pill.dart';
import '../providers/provider_test_button.dart';
import '../providers/providers_controller.dart';
import '../providers/providers_screen.dart'
    show BrowseModelEntry, BrowseModelsDialog;
import 'widgets/local_model_widgets.dart'
    show LocalModelControlSemantics, ProviderModelRow;
import 'widgets/settings_section.dart';

class CloudSpeechModelsSection extends ConsumerStatefulWidget {
  const CloudSpeechModelsSection({super.key});

  @override
  ConsumerState<CloudSpeechModelsSection> createState() =>
      _CloudSpeechModelsSectionState();
}

class _CloudSpeechModelsSectionState
    extends ConsumerState<CloudSpeechModelsSection> {
  bool _loading = true;

  List<ent.Provider> _cloudProviders = [];
  List<ent.Model> _cloudModels = [];

  /// The voice vocabulary the model rows show: Local, STT, TTS, Live and Batch,
  /// all assigned automatically.
  List<ent.Tag> _cloudTags = [];

  /// A model dialog's save is running; see [_saveFromDialog].
  bool _dialogSaving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final cached = ref.read(providersControllerProvider).asData?.value;
      final ProvidersState visible;
      if (cached != null) {
        visible = cached;
      } else {
        visible = await ref.read(providersControllerProvider.future);
      }
      if (!mounted) return;
      final allProviders = visible.providers;
      final allModels = visible.models;

      setState(() {
        _cloudProviders = allProviders
            .where((p) => p.extraHeaders.containsKey('x-voice-vendor'))
            .toList();
        final cloudProviderIds = _cloudProviders.map((p) => p.id).toSet();
        _cloudModels = allModels
            .where(
              (m) =>
                  cloudProviderIds.contains(m.providerId) &&
                  (m.kind == ModelKind.stt || m.kind == ModelKind.tts),
            )
            .toList();
        _cloudTags = visible.voiceTags;

        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(providersControllerProvider, (_, _) => unawaited(_load()));
    final l10n = AppLocalizations.of(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsSectionLabel(label: l10n.settingsVoiceCloudSpeechOptional),
        const SizedBox(height: AppSpacing.sm),
        // Cloud voices need a key exactly as chat providers do. A restored
        // backup may lack keys, so without this the models here just fail,
        // with the explanation stranded on the Providers screen.
        MissingKeyBanner(
          providers: MissingKeyBanner.keylessAmong(_cloudProviders),
        ),
        ..._cloudProviders.map((p) => _buildProviderCard(p)),
        SettingsCard(
          child: ListTile(
            leading: const Icon(Icons.cloud_queue),
            title: Text(l10n.settingsVoiceAddCloudProvider),
            onTap: _addCloudProvider,
          ),
        ),
      ],
    );
  }

  static String _modeTagOf(CloudModelInfo m) {
    if (m.kind != ModelKind.stt) return '';
    final parts = <String>[
      if (m.batch == true) 'batch',
      if (m.streaming == true) 'streaming',
    ];
    return parts.isEmpty ? '' : 'mode:${parts.join('+')}';
  }

  /// Short mode suffix for a browse-models badge, e.g. ' · batch+live'
  /// (localized to e.g. ' · 批处理+实时'). The `mode:` TAG `_modeTagOf` derives
  /// from the same flags is never translated — only these two rendered words
  /// change per locale.
  static String _modeSuffixOf(AppLocalizations l10n, CloudModelInfo m) {
    final parts = <String>[
      if (m.batch == true) l10n.settingsVoiceModeBatchShort,
      if (m.streaming == true) l10n.settingsVoiceModeLiveShort,
    ];
    return parts.isEmpty ? '' : ' · ${parts.join('+')}';
  }

  Widget _buildProviderCard(ent.Provider p) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final pModels = _cloudModels.where((m) => m.providerId == p.id).toList();
    return Padding(
      key: ValueKey(p.id),
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: SettingsCard(
        // Foldable, matching the LLM Providers screen: SettingsCard wrapping an
        // ExpansionTile with transparent divider so the card owns the border.
        child: Theme(
          data: theme.copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            shape: const RoundedRectangleBorder(),
            collapsedShape: const RoundedRectangleBorder(),
            // 72 px or more, its two lines centred, when the address wraps
            // too (owner, 2026-11-27, SET51.17-SCOPE B).
            title: MinHeightHeaderLines(
              title: Text(
                p.name,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: cs.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                // Name · kind · base URL. Deliberately NO key preview: a
                // collapsed row is not the place to surface key material.
                '${_vendorLabel(context, p.extraHeaders['x-voice-vendor'])} · '
                '${p.baseUrl.isEmpty ? l10n.providerDefaultUrl : p.baseUrl}',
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
              // Model rows, rendered like the LLM Providers screen's
              // (ProviderModelRow): tag chips in the subtitle + [Edit, Remove].
              for (final m in pModels)
                Builder(
                  builder: (context) {
                    final modelTags = m.tagIds
                        .map(
                          (id) =>
                              _cloudTags.where((t) => t.id == id).firstOrNull,
                        )
                        .whereType<ent.Tag>()
                        .toList();
                    return ProviderModelRow(
                      leading: Icon(
                        m.kind == ModelKind.tts
                            ? AppIcons.readAloud
                            : AppIcons.mic,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                      ),
                      title: Text(
                        m.displayName,
                        style: theme.textTheme.bodyMedium,
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // The API name alone, as a language model's row:
                          // the STT or TTS tag says the kind (owner,
                          // 2026-11-25, SET-49 line 10 A).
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
                                  for (final t in modelTags)
                                    ModelTagChip(tag: t),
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
                          label: l10n.modelNamedEdit(m.displayName),
                          onTap: () => _editCloudModel(p, m),
                          child: IconButton(
                            icon: Icon(
                              AppIcons.edit,
                              size: 18,
                              color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                            ),
                            tooltip: l10n.modelActionEdit,
                            visualDensity: VisualDensity.standard,
                            onPressed: () => _editCloudModel(p, m),
                          ),
                        ),
                        LocalModelControlSemantics(
                          label: l10n.modelNamedRemove(m.displayName),
                          onTap: () => _deleteModel(m),
                          child: IconButton(
                            icon: Icon(
                              AppIcons.delete,
                              size: 18,
                              color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                            ),
                            tooltip: l10n.modelActionRemove,
                            visualDensity: VisualDensity.standard,
                            onPressed: () => _deleteModel(m),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              Divider(
                height: 1,
                thickness: 1,
                color: cs.outlineVariant.withValues(alpha: 0.6),
              ),
              // Footer actions, matching the Providers screen OverflowBar. No
              // Footer actions, shared with the LLM Providers screen via
              // ProviderActionsFooter so both render an identical row. No
              // "Auto-detect" (that probes LLM capabilities, N/A for speech).
              ProviderActionsFooter(
                editLabel: l10n.providerEdit,
                browseLabel: l10n.providerBrowse,
                modelLabel: l10n.providerModel,
                removeLabel: l10n.providerRemove,
                onEdit: () => _editCloudProvider(p),
                onBrowse: () => _showBrowseModels(p),
                onAddModel: () => _addCloudModel(p),
                onRemove: () => _deleteCloudProvider(p),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _addCloudProvider() async {
    final l10n = AppLocalizations.of(context);
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final keyCtrl = TextEditingController();
    String vendor = 'openai';

    final added = await showDialog<bool>(
      context: context,
      builder: (context) => OwnedControllers(
        controllers: [nameCtrl, urlCtrl, keyCtrl],
        child: StatefulBuilder(
          builder: (context, setState) => FormDialog(
            title: l10n.settingsVoiceAddCloudProviderTitle,
            submitLabel: l10n.actionAdd,
            cancelLabel: l10n.actionCancel,
            submitEnabled: keyCtrl.text.trim().isNotEmpty,
            // A cloud speech service always has its key.
            onSubmit: () =>
                submitProviderEndpoint(context, urlCtrl.text, withKey: true),
            children: [
              MenuPickerField<String>.field(
                value: vendor,
                label: l10n.settingsVoiceVendor,
                items: const ['openai', 'elevenlabs', 'deepgram'],
                itemLabel: (v) => _vendorLabel(context, v),
                onChanged: (v) => setState(() => vendor = v),
              ),
              const SizedBox(height: AppSpacing.sm),
              ProviderConnectionFields(
                name: nameCtrl,
                baseUrl: urlCtrl,
                apiKey: keyCtrl,
                autofocus: true,
                nameHint: l10n.settingsVoiceDisplayNameHint,
                baseUrlHint: _voiceVendorBaseUrl(vendor),
                onChanged: () => setState(() {}),
              ),
              const SizedBox(height: AppSpacing.sm),
              ProviderTestButton(
                provider: ent.Provider(
                  id: '',
                  name: '',
                  keyRef: '',
                  baseUrl: '',
                  kind: ProviderKind.openAiCompatible,
                  extraHeaders: {'x-voice-vendor': vendor},
                ),
                apiKey: keyCtrl,
                baseUrl: urlCtrl,
                defaultBaseUrl: _voiceVendorBaseUrl(vendor),
              ),
            ],
          ),
        ),
      ),
    );

    if (added == true && keyCtrl.text.trim().isNotEmpty) {
      if (!mounted) return;
      final apiKey = keyCtrl.text.trim();
      final baseUrl = urlCtrl.text.trim().isEmpty
          ? _voiceVendorBaseUrl(vendor)
          : urlCtrl.text.trim();
      await _withSaveFeedback(
        l10n.providerAddFailed,
        () => ref
            .read(providersControllerProvider.notifier)
            .addProvider(
              name: nameCtrl.text.trim().isEmpty
                  ? _vendorLabel(context, vendor)
                  : nameCtrl.text.trim(),
              kind: ProviderKind.openAiCompatible,
              baseUrl: baseUrl,
              apiKey: apiKey,
              extraHeaders: {'x-voice-vendor': vendor},
            ),
      );
      if (mounted) await _load();
    }
  }

  Future<void> _editCloudProvider(ent.Provider p) async {
    final l10n = AppLocalizations.of(context);
    // Edit the provider's name and base URL as well as (optionally) the key —
    // mirroring the Providers screen's Edit dialog. Leaving the key blank keeps
    // the stored secret unchanged.
    final nameCtrl = TextEditingController(text: p.name);
    final urlCtrl = TextEditingController(text: p.baseUrl);
    final keyCtrl = TextEditingController();
    final vendor = p.extraHeaders['x-voice-vendor'] ?? 'openai';

    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => OwnedControllers(
        controllers: [nameCtrl, urlCtrl, keyCtrl],
        child: StatefulBuilder(
          builder: (context, setState) => FormDialog(
            title: l10n.settingsVoiceEditProvider,
            submitLabel: l10n.actionSave,
            cancelLabel: l10n.actionCancel,
            onSubmit: () => submitProviderEndpoint(
              context,
              urlCtrl.text,
              withKey:
                  keyCtrl.text.trim().isNotEmpty || p.keyPreview.isNotEmpty,
            ),
            children: [
              ProviderConnectionFields(
                name: nameCtrl,
                baseUrl: urlCtrl,
                apiKey: keyCtrl,
                savedKeyPreview: p.keyPreview,
                autofocus: true,
                baseUrlHint: _voiceVendorBaseUrl(vendor),
                onChanged: () => setState(() {}),
              ),
              const SizedBox(height: AppSpacing.sm),
              ProviderTestButton(
                provider: p,
                apiKey: keyCtrl,
                baseUrl: urlCtrl,
                defaultBaseUrl: _voiceVendorBaseUrl(vendor),
              ),
            ],
          ),
        ),
      ),
    );

    if (saved == true) {
      final newKey = keyCtrl.text.trim();
      final baseUrl = urlCtrl.text.trim().isEmpty
          ? _voiceVendorBaseUrl(vendor)
          : urlCtrl.text.trim();
      if (!mounted) return;
      await _withSaveFeedback(
        l10n.providerUpdateFailed,
        () => ref
            .read(providersControllerProvider.notifier)
            .updateProvider(
              p,
              name: nameCtrl.text.trim().isEmpty
                  ? p.name
                  : nameCtrl.text.trim(),
              baseUrl: baseUrl,
              newKey: newKey.isEmpty ? null : newKey,
            ),
      );
      if (mounted) await _load();
    }
  }

  /// Runs [save], reporting a failure as an error toast; true when it succeeded.
  Future<bool> _withSaveFeedback(
    String failure,
    Future<void> Function() save,
  ) async {
    final notices = ref.read(notificationServiceProvider.notifier);
    try {
      await save();
      return true;
    } catch (error, stack) {
      AppLog.error('speech', failure, error, stack);
      notices.push(failure, level: NotificationLevel.error);
      return false;
    }
  }

  Future<void> _deleteCloudProvider(ent.Provider p) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await confirmDestructive(
      context,
      title: l10n.confirmRemovalTitle(p.name),
      body: l10n.confirmDestructiveProvider,
      actionLabel: l10n.providerRemove,
    );
    if (!confirmed || !mounted) return;
    await _withSaveFeedback(
      l10n.providerRemoveFailed,
      () => ref.read(providersControllerProvider.notifier).deleteProvider(p),
    );
    if (mounted) await _load();
  }

  Future<void> _showBrowseModels(ent.Provider provider) async {
    final l10n = AppLocalizations.of(context);
    final existing =
        ref
            .read(providersControllerProvider)
            .asData
            ?.value
            .modelsFor(provider.id)
            .map((m) => m.apiName)
            .toSet() ??
        <String>{};

    // Ask the VENDOR's adapter for its catalog — each vendor's route and shape
    // differ (Deepgram nests stt/tts with Token auth; ElevenLabs uses xi-api-key
    // and model_id), so the LLM /models call can't be reused here.
    // Keep the vendor's reported kind for each id: persisting a speech model as
    // the default `chat` kind would hide it from every Voice picker.
    final kinds = <String, ModelKind>{};
    // apiName -> `mode:` tag (empty when the vendor didn't report modes).
    final modes = <String, String>{};
    if (!mounted) return;

    await showAppPickerSheet<void>(
      context: context,
      builder: (context) => BrowseModelsDialog.entries(
        provider: provider,
        existing: existing,
        onEdit: () async {
          Navigator.pop(context);
          await _editCloudProvider(provider);
        },
        fetchEntries: (cancelToken) async {
          final models = await ref
              .read(providerCatalogServiceProvider)
              .speechModels(provider, cancelToken: cancelToken);
          if (cancelToken.isCancelled) return const <BrowseModelEntry>[];
          kinds
            ..clear()
            ..addEntries(models.map((m) => MapEntry(m.apiName, m.kind)));
          modes
            ..clear()
            ..addEntries(models.map((m) => MapEntry(m.apiName, _modeTagOf(m))));
          return [
            for (final m in models)
              BrowseModelEntry(
                apiName: m.apiName,
                displayName: m.displayName,
                // Badge the MODE for STT: batch serves Dictation, live serves
                // Live STT, and vendors differ per model — picking the wrong
                // one yields no transcript at all.
                badge: m.kind == ModelKind.stt
                    ? 'STT${_modeSuffixOf(l10n, m)}'
                    : 'TTS',
                kind: m.kind,
                // Models the heuristic didn't recognise as speech are hidden
                // until the user taps "Show all" in the search box.
                primary: m.looksLikeSpeech,
              ),
          ];
        },
        onAddEntry: (entry) async {
          final modelId = DateTime.now().microsecondsSinceEpoch.toString();
          await ref
              .read(providerRepoProvider)
              .upsertModel(
                ent.Model(
                  id: modelId,
                  providerId: provider.id,
                  apiName: entry.apiName,
                  displayName: entry.nameToSave,
                  // EXPLICIT: Model.kind defaults to chat.
                  kind: kinds[entry.apiName] ?? ModelKind.tts,
                  caps: ent.ModelCapabilities.infer(entry.apiName),
                  // The vendor's reported modes, as the internal `mode:` tag
                  // the Live and Batch tags and the Dictation/Live pickers
                  // read (none means unknown, which they treat as "offer it").
                  tagIds: [
                    if (modes[entry.apiName]?.isNotEmpty ?? false)
                      modes[entry.apiName]!,
                  ],
                  favorite: false,
                ),
              );
          ref.invalidate(providersControllerProvider);
          if (mounted) await _load();
          return true;
        },
      ),
    );
  }

  /// Saves from inside the open dialog [dialogContext] and closes it only once
  /// [save] succeeds. A failure keeps the dialog open with everything typed,
  /// under the error toast, so the user can retry (owner, 2026-11-06, SET-22).
  /// While the save runs the dialog is busy: repeated taps are ignored and
  /// Cancel, the barrier and Back can't close it. A success closes the dialog
  /// only while it is still the current route, so a late completion never
  /// pops the screen underneath, and refreshes the model lists whatever became
  /// of the dialog.
  Future<void> _saveFromDialog(
    BuildContext dialogContext,
    StateSetter setDialogState,
    String failure,
    Future<void> Function() save,
  ) async {
    if (_dialogSaving || !mounted) return;
    final providers = ProviderScope.containerOf(context, listen: false);
    setDialogState(() => _dialogSaving = true);
    final saved = await _withSaveFeedback(failure, save);
    _dialogSaving = false;
    if (!saved) {
      if (dialogContext.mounted) setDialogState(() {});
      return;
    }
    if (dialogContext.mounted &&
        (ModalRoute.isCurrentOf(dialogContext) ?? false)) {
      Navigator.pop(dialogContext, true);
    }
    providers.invalidate(providersControllerProvider);
    if (mounted) await _load();
  }

  Future<void> _addCloudModel(ent.Provider p) async {
    final l10n = AppLocalizations.of(context);
    final nameCtrl = TextEditingController();
    final apiCtrl = TextEditingController();
    final extraCtrl = TextEditingController();
    ModelKind kind = ModelKind.stt;
    final modelId = DateTime.now().microsecondsSinceEpoch.toString();
    List<Speaker>? stagedSpeakers;
    String? stagedVoice;

    Future<void> save() {
      final apiName = apiCtrl.text.trim();
      final extra = extraCtrl.text.trim();
      final models = ref.read(providerRepoProvider);
      // One transaction, so a failed voice write leaves no half-added model.
      return models.transaction(() async {
        await models.upsertModel(
          ent.Model(
            id: modelId,
            providerId: p.id,
            apiName: apiName,
            displayName: nameCtrl.text.trim(),
            kind: kind,
            caps: ent.ModelCapabilities.infer(apiName),
            tagIds: [
              if (kind == ModelKind.stt && extra.isNotEmpty) 'lang:$extra',
            ],
            favorite: false,
          ),
        );
        if (kind == ModelKind.tts && stagedSpeakers != null) {
          await _saveStagedSpeakers(modelId, stagedSpeakers!, stagedVoice);
        }
      });
    }

    await showDialog<bool>(
      context: context,
      builder: (context) => OwnedControllers(
        controllers: [nameCtrl, apiCtrl, extraCtrl],
        child: StatefulBuilder(
          builder: (context, setState) => FormDialog(
            title: l10n.settingsVoiceAddSpeechModel(p.name),
            submitLabel: l10n.actionAdd,
            cancelLabel: l10n.actionCancel,
            submitEnabled:
                nameCtrl.text.trim().isNotEmpty &&
                apiCtrl.text.trim().isNotEmpty,
            busy: _dialogSaving,
            onSubmit: () =>
                _saveFromDialog(context, setState, l10n.modelAddFailed, save),
            children: [
              MenuPickerField<ModelKind>.field(
                value: kind,
                label: l10n.settingsVoiceModelType,
                items: const [ModelKind.stt, ModelKind.tts],
                itemLabel: (k) => k == ModelKind.stt
                    ? l10n.settingsVoiceStt
                    : l10n.settingsVoiceTts,
                onChanged: (v) {
                  setState(() {
                    kind = v;
                    extraCtrl.clear();
                  });
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(
                  labelText: l10n.settingsVoiceDisplayName,
                  errorText: nameCtrl.text.trim().isEmpty
                      ? l10n.modelDisplayNameRequired
                      : null,
                ),
                onChanged: (_) => setState(() {}),
                contextMenuBuilder: appTextContextMenu,
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: apiCtrl,
                decoration: InputDecoration(
                  labelText: l10n.modelApiName,
                  hintText: l10n.settingsVoiceApiModelNameHint,
                ),
                onChanged: (_) => setState(() {}),
                contextMenuBuilder: appTextContextMenu,
              ),
              const SizedBox(height: AppSpacing.sm),
              if (kind == ModelKind.stt)
                TextField(
                  controller: extraCtrl,
                  decoration: InputDecoration(
                    labelText: l10n.settingsVoiceLanguageOptional,
                    hintText: l10n.settingsVoiceLanguageHint,
                  ),
                  contextMenuBuilder: appTextContextMenu,
                )
              else
                _ttsVoiceBlock(
                  p,
                  modelId,
                  apiName: () => apiCtrl.text.trim(),
                  onChanged: (speakers, voice) {
                    stagedSpeakers = speakers;
                    stagedVoice = voice;
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editCloudModel(ent.Provider p, ent.Model m) async {
    final l10n = AppLocalizations.of(context);
    final nameCtrl = TextEditingController(text: m.displayName);
    final apiCtrl = TextEditingController(text: m.apiName);

    final isStt = m.kind == ModelKind.stt;
    final tagPrefix = isStt ? 'lang:' : 'voice:';
    final initialExtra =
        m.tagIds
            .where((t) => t.startsWith(tagPrefix))
            .map((t) => t.substring(tagPrefix.length))
            .firstOrNull ??
        '';

    final extraCtrl = TextEditingController(text: initialExtra);
    ModelKind kind = m.kind;
    List<Speaker>? stagedSpeakers;
    String? stagedVoice;

    Future<void> save() {
      final extra = extraCtrl.text.trim();
      final apiName = apiCtrl.text.trim();
      final models = ref.read(providerRepoProvider);
      return models.transaction(() async {
        await models.updateModelPreservingLearned(
          ent.Model(
            id: m.id,
            providerId: m.providerId,
            apiName: apiName,
            displayName: nameCtrl.text.trim(),
            kind: kind,
            caps: m.caps,
            // Keep every other tag; the STT language becomes its 'lang:' tag.
            tagIds: [
              ...m.tagIds.where((t) => !t.startsWith('lang:')),
              if (kind == ModelKind.stt && extra.isNotEmpty) 'lang:$extra',
            ],
            favorite: m.favorite,
            lastUsedAt: m.lastUsedAt,
          ),
        );
        if (_voiceFamilyChanged(p, m.apiName, apiName)) {
          // The old family's voices are a 400 on the new model, so none of
          // them is kept: not the list, the pick, nor Call's own voice.
          await _clearVoices(m.id);
        } else if (kind == ModelKind.tts && stagedSpeakers != null) {
          await _saveStagedSpeakers(m.id, stagedSpeakers!, stagedVoice);
        }
      });
    }

    await showDialog<bool>(
      context: context,
      builder: (context) => OwnedControllers(
        controllers: [nameCtrl, apiCtrl, extraCtrl],
        child: StatefulBuilder(
          builder: (context, setState) => FormDialog(
            title: l10n.settingsVoiceEditSpeechModel,
            submitLabel: l10n.actionSave,
            cancelLabel: l10n.actionCancel,
            submitEnabled:
                nameCtrl.text.trim().isNotEmpty &&
                apiCtrl.text.trim().isNotEmpty,
            busy: _dialogSaving,
            onSubmit: () => _saveFromDialog(
              context,
              setState,
              l10n.modelUpdateFailed,
              save,
            ),
            children: [
              MenuPickerField<ModelKind>.field(
                value: kind,
                label: l10n.settingsVoiceModelType,
                items: const [ModelKind.stt, ModelKind.tts],
                itemLabel: (k) => k == ModelKind.stt
                    ? l10n.settingsVoiceStt
                    : l10n.settingsVoiceTts,
                onChanged: (v) {
                  setState(() {
                    kind = v;
                    extraCtrl.clear();
                  });
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(
                  labelText: l10n.settingsVoiceDisplayName,
                  errorText: nameCtrl.text.trim().isEmpty
                      ? l10n.modelDisplayNameRequired
                      : null,
                ),
                onChanged: (_) => setState(() {}),
                contextMenuBuilder: appTextContextMenu,
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: apiCtrl,
                decoration: InputDecoration(
                  labelText: l10n.modelApiName,
                  hintText: l10n.settingsVoiceApiModelNameHint,
                ),
                onChanged: (_) => setState(() {}),
                contextMenuBuilder: appTextContextMenu,
              ),
              const SizedBox(height: AppSpacing.sm),
              if (kind == ModelKind.stt)
                TextField(
                  controller: extraCtrl,
                  decoration: InputDecoration(
                    labelText: l10n.settingsVoiceLanguageOptional,
                    hintText: l10n.settingsVoiceLanguageHint,
                  ),
                  contextMenuBuilder: appTextContextMenu,
                )
              else
                _ttsVoiceBlock(
                  p,
                  m.id,
                  apiName: () => apiCtrl.text.trim(),
                  onChanged: (speakers, voice) {
                    stagedSpeakers = speakers;
                    stagedVoice = voice;
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _saveStagedSpeakers(
    String modelId,
    List<Speaker> speakers,
    String? voice,
  ) async {
    final settings = ref.read(settingsRepoProvider);
    await settings.setString(
      'model.$modelId.speakers',
      jsonEncode(speakers.map((s) => s.toJson()).toList()),
    );
    if (voice == null) {
      await settings.remove('model.$modelId.speaker.selected');
    } else {
      await settings.setString('model.$modelId.speaker.selected', voice);
    }
  }

  /// Whether renaming [from] to [to] on [provider] moves the model between
  /// OpenAI TTS and Gemini TTS, whose voice names the other rejects. Only the
  /// OpenAI-compatible route serves both families.
  static bool _voiceFamilyChanged(
    ent.Provider provider,
    String from,
    String to,
  ) =>
      SpeechBackendResolver.vendorId(provider) == 'openai' &&
      OpenAiSpeechAdapter.isGeminiTts(from) !=
          OpenAiSpeechAdapter.isGeminiTts(to);

  Future<void> _clearVoices(String modelId) async {
    final settings = ref.read(settingsRepoProvider);
    await settings.remove('model.$modelId.speakers');
    await settings.remove('model.$modelId.speaker.selected');
    await settings.remove(
      '${SpeechBackendResolver.kCallTtsVoicePrefix}.$modelId',
    );
  }

  /// Voice selection is independent of the model except for Deepgram's fused ids.
  Widget _ttsVoiceBlock(
    ent.Provider provider,
    String modelId, {
    required ValueGetter<String> apiName,
    required void Function(List<Speaker>, String?) onChanged,
  }) {
    final l10n = AppLocalizations.of(context);
    if (SpeechBackendResolver.vendorId(provider) == 'deepgram') {
      return Builder(
        builder: (context) {
          final theme = Theme.of(context);
          return Text(
            l10n.settingsVoiceDeepgramWarning,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          );
        },
      );
    }
    return SpeakersBlock(
      modelId: modelId,
      provider: provider,
      apiName: apiName,
      onChanged: onChanged,
    );
  }

  Future<void> _deleteModel(ent.Model m) async {
    await _withSaveFeedback(
      AppLocalizations.of(context).modelRemoveFailed,
      () => ref.read(providersControllerProvider.notifier).deleteModel(m),
    );
    if (mounted) await _load();
  }
}

/// Human-readable name for a speech vendor id. Shared by the provider list and
/// the add/edit dialog so a raw id like `openai` never reaches the UI.
String _vendorLabel(BuildContext context, String? vendor) {
  final l10n = AppLocalizations.of(context);
  return switch (vendor) {
    // The vendor ids are stored values; only 'openai' names a SHAPE of API
    // rather than the company, so it is the one that reads as copy.
    'openai' => l10n.providerKindOpenAiCompatible,
    'elevenlabs' => 'ElevenLabs',
    'deepgram' => 'Deepgram',
    null => l10n.settingsVoiceCloud,
    _ => vendor,
  };
}

/// Default API base URL for a cloud speech vendor.
String _voiceVendorBaseUrl(String vendor) => switch (vendor) {
  'openai' => 'https://api.openai.com',
  'elevenlabs' => 'https://api.elevenlabs.io',
  'deepgram' => 'https://api.deepgram.com',
  _ => '',
};

/// Ranks [voices] by quality and returns a CURATED subset to import: the top 5
/// with gender `male`, the top 5 with gender `female`, plus every voice the
/// account owns (see below). Order within the result follows the ranking.
///
/// Ranking, highest first:
///   1. `recordingQuality`: studio > good > ok  (poor/bad are EXCLUDED)
///   2. `category`: professional/high_quality/famous > premade > generated
///   3. `likedByCount` descending
///   4. name ascending (stable tiebreak)
///
/// ABSENT METADATA: every one of those fields is nullable upstream and may be
/// missing for most voices. A voice with no `recordingQuality` is NOT excluded —
/// it simply scores between the known-good tiers and the excluded ones, so it
/// still ranks by category + likes. When the whole catalog reports nothing but
/// names (the OpenAI case, and the plausible ElevenLabs case), the ranking
/// degrades gracefully to alphabetical, and with ≤5 voices per gender that means
/// "import them all".
///
/// Voices with NO gender label can't fill a gendered slot, but they still come
/// in when the account owns them — or, when the catalog labels no genders AT ALL
/// (OpenAI's 6 fixed voices), via a top-`2 × perGender` fallback so the button
/// isn't a no-op.
List<CloudVoiceInfo> pickTopVoices(
  List<CloudVoiceInfo> voices, {
  int perGender = 5,
  int importAllBelow = 30,
}) {
  // SMALL CATALOG → import everything. Verified against a live ElevenLabs
  // account: it returned 21 premade voices with recording_quality,
  // liked_by_count AND is_owner all null, so the "quality" ranking degenerated
  // to alphabetical — picking 5+5 alphabetically would be arbitrary while
  // hiding 11 perfectly good voices. The 5+5 cap exists to tame LARGE catalogs
  // (hundreds of community voices), so only apply it when the list is big.
  if (voices.length <= importAllBelow) return [...voices];

  // The user's OWN voices bypass every cap and filter: they deliberately cloned
  // or commissioned these, so quality tiers and the 5+5 budget must not drop
  // them (and they often carry no gender label at all).
  bool owned(CloudVoiceInfo v) {
    if (v.isOwner == true) return true;
    final c = v.category?.trim().toLowerCase();
    return c == 'cloned' || c == 'professional';
  }

  final ranked = [...voices]..sort(_compareVoiceQuality);
  // When the catalog labels NO gender at all (OpenAI's 6 fixed voices, or an
  // ElevenLabs account whose voices carry no `gender` label), the 5+5 budget
  // can't be filled and would import nothing. Fall back to the top 2×perGender
  // ranked voices — for OpenAI that's simply all 6.
  final hasGenders = voices.any((v) {
    final g = v.gender?.trim().toLowerCase();
    return g == 'male' || g == 'female';
  });
  final picked = <String, CloudVoiceInfo>{};
  var males = 0;
  var females = 0;
  var ungendered = 0;
  for (final v in ranked) {
    if (v.voiceId.isEmpty) continue;
    final own = owned(v);
    if (!own && _qualityRank(v.recordingQuality) < 0) continue; // poor/bad
    final gender = v.gender?.trim().toLowerCase();
    final fits =
        own ||
        (gender == 'male' && males < perGender) ||
        (gender == 'female' && females < perGender) ||
        (!hasGenders && ungendered < perGender * 2);
    if (!fits) continue;
    if (picked.containsKey(v.voiceId)) continue;
    picked[v.voiceId] = v;
    // Owned voices are extra, not part of the 5+5 budget, so they don't consume
    // a gendered slot.
    if (own) continue;
    if (gender == 'male') {
      males++;
    } else if (gender == 'female') {
      females++;
    } else {
      ungendered++;
    }
  }
  return picked.values.toList();
}

/// Sorts two voices best-first on quality → category → likes → name. Used by
/// [pickTopVoices]; every criterion tolerates null by scoring it in the middle
/// (quality) or last (category/likes).
int _compareVoiceQuality(CloudVoiceInfo a, CloudVoiceInfo b) {
  final q = _qualityRank(b.recordingQuality) - _qualityRank(a.recordingQuality);
  if (q != 0) return q;
  final c = _categoryRank(b.category) - _categoryRank(a.category);
  if (c != 0) return c;
  final l = (b.likedByCount ?? 0) - (a.likedByCount ?? 0);
  if (l != 0) return l;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}

/// `recordingQuality` → score. Negative means "excluded by quality"; null scores
/// 1, i.e. below the known-good tiers but well clear of exclusion, because the
/// field is usually absent and must never disqualify a voice.
int _qualityRank(String? quality) => switch (quality?.trim().toLowerCase()) {
  'studio' => 4,
  'good' => 3,
  'ok' => 2,
  null => 1,
  'poor' || 'bad' => -1,
  // Unknown future tier: treat like "unreported" rather than excluding it.
  _ => 1,
};

/// `category` → score, highest first: bespoke/curated > premade > synthesized.
int _categoryRank(String? category) => switch (category?.trim().toLowerCase()) {
  'professional' || 'high_quality' || 'famous' => 3,
  'cloned' => 3,
  'premade' => 2,
  'generated' => 1,
  _ => 0,
};

/// The per-model Speakers editor: a single-select list of voices, loaded from
/// SettingsRepo prefs `model.<id>.speakers` / `.speaker.selected`. Every edit,
/// removal included, is a draft reported through [SpeakersBlock.onChanged]:
/// the model dialog's Save writes it and Cancel drops it (owner, 2026-11-06,
/// XC-36.10).
///
/// Only shown for vendors where voice is a parameter independent of the model
/// (OpenAI, ElevenLabs) — see `_ttsVoiceBlock`. [provider] is needed to resolve
/// that vendor's adapter + API key for "Import voices" when [fetchVoices] is
/// omitted; [apiName] then names the model, read when importing because the
/// model editor's field can still change.
class SpeakersBlock extends ConsumerStatefulWidget {
  const SpeakersBlock({
    super.key,
    required this.modelId,
    this.provider,
    this.apiName,
    this.fetchVoices,
    this.initialVoice,
    this.initialSpeakers,
    this.onVoiceChanged,
    this.onSpeakersChanged,
    this.onChanged,
  });

  final String modelId;
  final ent.Provider? provider;
  final ValueGetter<String>? apiName;
  final Future<List<CloudVoiceInfo>> Function({LlmCancelToken? cancelToken})?
  fetchVoices;
  final String? initialVoice;
  final List<Speaker>? initialSpeakers;
  final ValueChanged<String?>? onVoiceChanged;
  final ValueChanged<List<Speaker>>? onSpeakersChanged;
  final void Function(List<Speaker> speakers, String? selectedVoice)? onChanged;

  @override
  ConsumerState<SpeakersBlock> createState() => _SpeakersBlockState();
}

class _SpeakersBlockState extends ConsumerState<SpeakersBlock> {
  List<Speaker> _speakers = [];
  String? _selectedVoiceId;

  /// Counts changes to the speakers, so the editor sheet open over the block
  /// shows them.
  final _revision = ValueNotifier(0);
  final _voiceOperations = KeyedOperationOwner<String, LlmCancelToken>(
    cancel: (token) => token.cancel(),
  );
  bool get _importing => _voiceOperations.handle('import') != null;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _voiceOperations.cancelAll();
    _revision.dispose();
    super.dispose();
  }

  void _stopImport() {
    _voiceOperations.cancel('import');
    setState(() {});
  }

  Future<void> _load() async {
    final repo = ref.read(settingsRepoProvider);
    if (widget.initialSpeakers != null) {
      _speakers = List.of(widget.initialSpeakers!);
    } else {
      final jsonStr = await repo.getString('model.${widget.modelId}.speakers');
      _speakers = Speaker.parseList(jsonStr);
    }
    final savedSelected = await repo.getString(
      'model.${widget.modelId}.speaker.selected',
    );
    if (!mounted) return;
    _selectedVoiceId = widget.initialVoice ?? savedSelected;
    // The Call voice picker can select a vendor voice without saving a speaker
    // catalog. Keep that selected voice visible and editable here.
    final initialVoice = widget.initialVoice;
    if (initialVoice != null &&
        !_speakers.any((speaker) => speaker.voiceId == initialVoice)) {
      _speakers.add(
        Speaker(
          name: initialVoice,
          voiceId: initialVoice,
          gender: SpeakerGender.unspecified,
          description: '',
        ),
      );
    }
    _speakers = _pinnedFirst(_speakers);
    _notifyChanged();
    if (mounted) setState(() {});
  }

  /// [speakers] with the pinned first, each group in its order.
  static List<Speaker> _pinnedFirst(List<Speaker> speakers) => [
    ...speakers.where((s) => s.pinned),
    ...speakers.where((s) => !s.pinned),
  ];

  void _notifyChanged() {
    _revision.value++;
    widget.onVoiceChanged?.call(_selectedVoiceId);
    widget.onSpeakersChanged?.call(List.unmodifiable(_speakers));
    widget.onChanged?.call(List.unmodifiable(_speakers), _selectedVoiceId);
  }

  /// Fetches the vendor's voice catalog for this provider: empty when the
  /// vendor publishes none, an error when the address or a redirect is refused.
  Future<List<CloudVoiceInfo>> _fetchVoices(LlmCancelToken cancelToken) async {
    if (widget.fetchVoices != null) {
      return widget.fetchVoices!(cancelToken: cancelToken);
    }
    final provider = widget.provider;
    if (provider == null) return const [];
    return ref
        .read(providerCatalogServiceProvider)
        .speechVoices(
          provider,
          apiName: widget.apiName?.call() ?? '',
          cancelToken: cancelToken,
        );
  }

  /// MERGES [voices] into the speaker list: any voiceId already present is
  /// skipped, so manually added speakers survive an import and a user's edited
  /// name/description for a known voiceId is never clobbered. The current
  /// selection is left untouched. Returns how many were actually added.
  int _mergeVoices(List<CloudVoiceInfo> voices) {
    final known = _speakers.map((s) => s.voiceId).toSet();
    final added = <Speaker>[];
    for (final v in voices) {
      if (v.voiceId.isEmpty || !known.add(v.voiceId)) continue;
      added.add(
        Speaker(
          name: v.name.isEmpty ? v.voiceId : v.name,
          voiceId: v.voiceId,
          gender: _genderFrom(v.gender),
          description: v.description ?? '',
        ),
      );
    }
    if (added.isEmpty) return 0;
    setState(() {
      _speakers.addAll(added);
      // Only adopt a default selection when there was none at all; an existing
      // selection (by voiceId) must survive the import.
      if (_selectedVoiceId == null && _speakers.isNotEmpty) {
        _selectedVoiceId = _speakers.first.voiceId;
      }
      _notifyChanged();
    });
    return added.length;
  }

  /// QUICK PATH: fetch, then import only a curated pick — the top 5 male + top 5
  /// female by [pickTopVoices]'s ranking, plus every voice the account owns. An
  /// ElevenLabs account can expose hundreds of voices; dumping them all would
  /// bury the Speakers list.
  Future<void> _importTopVoices() async {
    if (_importing) return;
    final ticket = _voiceOperations.begin('import');
    final cancelToken = LlmCancelToken();
    _voiceOperations.attach('import', ticket, cancelToken);
    setState(() {});
    try {
      final voices = await _fetchVoices(cancelToken);
      if (!mounted || ticket.isStale || cancelToken.isCancelled) return;
      final l10n = AppLocalizations.of(context);
      if (voices.isEmpty) {
        _toast(l10n.speechVoicesImportNone, warning: true);
        return;
      }
      final picked = pickTopVoices(voices);
      final added = _mergeVoices(picked);
      if (added == 0) {
        _toast(l10n.speechVoicesImportAllPresent(picked.length), warning: true);
        return;
      }
      _toast(l10n.speechVoicesImported(added));
    } catch (error, stack) {
      if (mounted && ticket.isCurrent && !cancelToken.isCancelled) {
        final notice = describeErrorNotice(
          AppLocalizations.of(context),
          error,
          context: ErrorContext.tool,
        );
        Report.errorFrom(
          ref,
          'speech',
          notice.message,
          summary: notice.summary,
          error: error,
          stack: stack,
        );
      }
    } finally {
      _voiceOperations.release('import', ticket);
      if (mounted) setState(() {});
    }
  }

  /// FULL-CONTROL PATH: a multi-select sheet over the whole fetched catalog, so
  /// the user ticks exactly which voices to import. Uses the same merge.
  Future<void> _browseVoices() async {
    if (_voiceOperations.handle('browse') != null) return;
    // Each load, the first and every Retry, is the browse operation in
    // flight, so Stop, closing the sheet and leaving this block cancel it.
    // The sheet shows a failure; one that lands before its next build must
    // not also surface as an uncaught error.
    Future<List<CloudVoiceInfo>> load() {
      // A Retry on a sheet that outlived this block: nothing to load.
      if (!mounted) {
        return Future<List<CloudVoiceInfo>>.error(
          const LlmError(LlmErrorKind.cancelled, ''),
        )..ignore();
      }
      final ticket = _voiceOperations.begin('browse');
      final cancelToken = LlmCancelToken();
      _voiceOperations.attach('browse', ticket, cancelToken);
      return _fetchVoices(cancelToken)..ignore();
    }

    final voices = load();
    try {
      final chosen = await showAppPickerSheet<List<CloudVoiceInfo>>(
        context: context,
        builder: (context) => _BrowseVoicesSheet(
          providerName: widget.provider?.name ?? '',
          voices: voices,
          load: load,
          existing: _speakers.map((s) => s.voiceId).toSet(),
          onStop: () => _voiceOperations.cancel('browse'),
        ),
      );
      // Chosen voices come from a load that finished: Import is offered only
      // over a loaded list.
      if (!mounted || chosen == null || chosen.isEmpty) return;
      final l10n = AppLocalizations.of(context);
      final added = _mergeVoices(chosen);
      _toast(
        added == 0
            ? l10n.speechVoicesImportChosenPresent
            : l10n.speechVoicesImported(added),
        warning: added == 0,
      );
    } finally {
      _voiceOperations.cancel('browse');
    }
  }

  /// Maps a vendor gender label onto the local enum; anything unknown or absent
  /// stays [SpeakerGender.unspecified].
  static SpeakerGender _genderFrom(String? label) =>
      switch (label?.trim().toLowerCase()) {
        'female' => SpeakerGender.female,
        'male' => SpeakerGender.male,
        'neutral' => SpeakerGender.neutral,
        _ => SpeakerGender.unspecified,
      };

  void _toast(String message, {bool warning = false}) {
    if (!mounted) return;
    Report.info('speech', message, widgetRef: ref, warning: warning);
  }

  Future<void> _showSpeakerForm([Speaker? existing, int? index]) async {
    final l10n = AppLocalizations.of(context);
    final nameCtrl = TextEditingController(text: existing?.name);
    final voiceIdCtrl = TextEditingController(text: existing?.voiceId);
    final descCtrl = TextEditingController(text: existing?.description);
    SpeakerGender gender = existing?.gender ?? SpeakerGender.unspecified;

    // Cancel and the barrier close with no result: anything but a speaker is
    // a cancel.
    final result = await showDialog<Object?>(
      context: context,
      builder: (context) => OwnedControllers(
        controllers: [nameCtrl, voiceIdCtrl, descCtrl],
        child: StatefulBuilder(
          builder: (context, setState) {
            return FormDialog(
              title: existing == null
                  ? l10n.settingsVoiceAddSpeaker
                  : l10n.settingsVoiceEditSpeaker,
              submitLabel: l10n.actionSave,
              cancelLabel: l10n.actionCancel,
              // Greyed out until the name and the voice ID both hold more
              // than spaces (owner, 2026-11-25, XC-70.5 A).
              submitEnabled:
                  nameCtrl.text.trim().isNotEmpty &&
                  voiceIdCtrl.text.trim().isNotEmpty,
              onSubmit: () {
                if (nameCtrl.text.trim().isEmpty ||
                    voiceIdCtrl.text.trim().isEmpty) {
                  return;
                }
                Navigator.of(context).pop(
                  Speaker(
                    name: nameCtrl.text.trim(),
                    voiceId: voiceIdCtrl.text.trim(),
                    gender: gender,
                    description: descCtrl.text.trim(),
                    pinned: existing?.pinned ?? false,
                  ),
                );
              },
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(
                    labelText: l10n.settingsVoiceName,
                    hintText: l10n.settingsVoiceNameHint,
                  ),
                  autofocus: existing == null,
                  onChanged: (_) => setState(() {}),
                  contextMenuBuilder: appTextContextMenu,
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: voiceIdCtrl,
                  decoration: InputDecoration(
                    labelText: l10n.settingsVoiceId,
                    hintText: l10n.settingsVoiceIdHint,
                  ),
                  onChanged: (_) => setState(() {}),
                  contextMenuBuilder: appTextContextMenu,
                ),
                const SizedBox(height: AppSpacing.sm),
                MenuPickerField<SpeakerGender>.field(
                  value: gender,
                  label: l10n.settingsVoiceGender,
                  items: SpeakerGender.values,
                  itemLabel: (g) => switch (g) {
                    SpeakerGender.unspecified =>
                      l10n.settingsVoiceGenderUnspecified,
                    SpeakerGender.female => l10n.settingsVoiceGenderFemale,
                    SpeakerGender.male => l10n.settingsVoiceGenderMale,
                    SpeakerGender.neutral => l10n.settingsVoiceGenderNeutral,
                  },
                  onChanged: (value) => setState(() => gender = value),
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: descCtrl,
                  decoration: InputDecoration(
                    labelText: l10n.settingsVoiceDescriptionOptional,
                  ),
                  maxLines: 2,
                  minLines: 1,
                  contextMenuBuilder: appTextContextMenu,
                ),
              ],
            );
          },
        ),
      ),
    );

    if (result is Speaker && mounted) {
      setState(() {
        if (index != null) {
          _speakers[index] = result;
          if (_selectedVoiceId == existing?.voiceId) {
            _selectedVoiceId = result.voiceId;
          }
        } else {
          _speakers.add(result);
          if (_selectedVoiceId == null || _speakers.length == 1) {
            _selectedVoiceId = result.voiceId;
          }
        }
        _notifyChanged();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Container(
      // Even left/right insets so the header buttons keep the same distance from
      // the right border as the title does from the left; a modest top inset
      // keeps the header close under the border.
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.md,
      ),
      decoration: BoxDecoration(
        border: Border.all(color: cs.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The buttons beside the title when they fit; otherwise on the row
          // under it, still at the right edge (owner, 2026-11-11, SET-33.3).
          _SpeakersHeader(
            title: Text(
              l10n.settingsVoiceSpeakers,
              style: theme.textTheme.titleSmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            actions: Wrap(
              alignment: WrapAlignment.end,
              // Gap between the header actions — their tap boxes are square, so
              // without this they'd sit flush against each other.
              spacing: 16,
              runSpacing: 16,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                // TWO seed paths from the vendor's own catalog (the ElevenLabs
                // list is per-account, so it can't be hardcoded). Both MERGE —
                // never replace — so manual speakers survive.
                //
                // Quick: a curated top-5-male + top-5-female pick (plus the
                // account's own voices), because a full account list can run
                // into the hundreds.
                StopFocusHandoff(
                  child: _importing
                      // The Import icon's size, with the icon buttons'
                      // highlight.
                      ? CircleStopButton.forIcon(
                          iconSize: 20,
                          onStop: _stopImport,
                        )
                      : IconButton(
                          icon: const Icon(AppIcons.aiActionOutline, size: 20),
                          visualDensity: VisualDensity.standard,
                          padding: const EdgeInsets.all(AppSpacing.xs),
                          constraints: const BoxConstraints(
                            minWidth: kIconButtonHighlight,
                            minHeight: kIconButtonHighlight,
                          ),
                          tooltip: l10n.settingsVoiceImportTopVoices,
                          onPressed: _importTopVoices,
                        ),
                ),
                // Full control: tick exactly which voices to import.
                IconButton(
                  icon: const Icon(Icons.cloud_download_outlined, size: 20),
                  visualDensity: VisualDensity.standard,
                  // Larger square tap box → a bigger, clearly visible hover
                  // highlight (the old 28x28 zero-padding box was cramped).
                  padding: const EdgeInsets.all(AppSpacing.xs),
                  constraints: const BoxConstraints(
                    minWidth: kIconButtonHighlight,
                    minHeight: kIconButtonHighlight,
                  ),
                  tooltip: l10n.settingsVoiceBrowseVoices,
                  onPressed: _importing ? null : _browseVoices,
                ),
                // The shared pill editor, in a sheet (owner, 2026-11-20).
                if (_speakers.isNotEmpty)
                  IconButton(
                    icon: const Icon(AppIcons.edit, size: 20),
                    visualDensity: VisualDensity.standard,
                    // The other header actions' highlight (owner,
                    // 2026-11-11, REG-247.14).
                    padding: const EdgeInsets.all(AppSpacing.xs),
                    constraints: const BoxConstraints(
                      minWidth: kIconButtonHighlight,
                      minHeight: kIconButtonHighlight,
                    ),
                    tooltip: l10n.settingsVoiceEditSpeakers,
                    onPressed: _editSpeakers,
                  ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          // Selection pills at their natural widths, each name whole,
          // wrapping between words as the tag pills do (owner, 2026-11-25,
          // SET-49 line 7 A; Flutter's chip cut a long name inside a word);
          // the selected one filled and checked, a pinned one with the
          // small pin in its corner (PILL-1 B).
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final s in _speakers)
                Tooltip(
                  message: _speakerTooltip(l10n, s),
                  // Cap the width so a long description WRAPS instead of
                  // running past the edges of the model dialog.
                  constraints: const BoxConstraints(maxWidth: 260),
                  // A wrapper outside the pill's node, where no screen
                  // reader stops: the pill's own node carries the text.
                  excludeFromSemantics: true,
                  child: TagPill(
                    label: s.name,
                    semanticsTooltip: _speakerTooltip(l10n, s),
                    pinned: s.pinned,
                    selected: s.voiceId == _selectedVoiceId,
                    fill: s.voiceId == _selectedVoiceId
                        ? cs.secondaryContainer
                        : Colors.transparent,
                    outline: s.voiceId == _selectedVoiceId
                        ? null
                        : cs.outlineVariant,
                    onSelected: (selected) {
                      if (selected) {
                        setState(() {
                          _selectedVoiceId = s.voiceId;
                          _notifyChanged();
                        });
                      }
                    },
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              avatar: const Icon(Icons.add, size: 16),
              label: Text(l10n.actionAdd),
              visualDensity: VisualDensity.standard,
              onPressed: () => _showSpeakerForm(),
            ),
          ),
        ],
      ),
    );
  }

  /// The speakers in the shared pill editor: reorder, pin, remove, open a
  /// speaker's details, add one. Nothing is saved until the model is, and
  /// Cancel leaves them as they were, so a removal or an unpin shows no Undo
  /// (owner, 2026-11-06, XC-36.10).
  Future<void> _editSpeakers() {
    final l10n = AppLocalizations.of(context);
    return showPillListEditorSheet(
      context,
      title: l10n.settingsVoiceEditSpeakers,
      builder: (_) => ValueListenableBuilder<int>(
        valueListenable: _revision,
        builder: (context, _, _) => PillListEditor(
          items: [
            for (final s in _speakers)
              PillListItem(
                id: s,
                label: s.name,
                pinned: s.pinned,
                tooltip: _speakerTooltip(l10n, s),
              ),
          ],
          onReorder: (order) => setState(() {
            _speakers = _pinnedFirst(order.cast<Speaker>());
            _notifyChanged();
          }),
          onPinnedChanged: (id, _) => _togglePin(id as Speaker),
          onRemove: (id) => _removeSpeaker(id as Speaker),
          onOpen: (id) {
            final i = _speakers.indexOf(id as Speaker);
            if (i >= 0) _showSpeakerForm(_speakers[i], i);
          },
          footer: FilledButton.tonalIcon(
            onPressed: () => _showSpeakerForm(),
            icon: const Icon(AppIcons.add, size: 18),
            label: Text(l10n.settingsVoiceAddSpeaker),
          ),
        ),
      ),
    );
  }

  /// Pins [speaker] after the pinned, or unpins it to the front of the
  /// others.
  void _togglePin(Speaker speaker) {
    final i = _speakers.indexOf(speaker);
    if (i < 0) return;
    final toggled = speaker.pinnedAs(!speaker.pinned);
    final others = [..._speakers]..removeAt(i);
    setState(() {
      _speakers = [
        ...others.where((s) => s.pinned),
        toggled,
        ...others.where((s) => !s.pinned),
      ];
      _notifyChanged();
    });
  }

  /// Removes [speaker]; the voice in use moves to the first left.
  void _removeSpeaker(Speaker speaker) {
    final i = _speakers.indexOf(speaker);
    if (i < 0) return;
    _voiceOperations.cancel('import');
    final selected = _selectedVoiceId == speaker.voiceId;
    setState(() {
      _speakers.removeAt(i);
      if (selected) {
        _selectedVoiceId = _speakers.isNotEmpty
            ? _speakers.first.voiceId
            : null;
      }
      _notifyChanged();
    });
  }
}

/// The Speakers block's header: [title] at the start and [actions] at the end
/// of one row while both fit; otherwise [title] alone and [actions] on the row
/// under it, still at the end, so the buttons keep the right border's inset
/// at every width (owner, 2026-11-11, SET-33.3). A [Wrap] put the lone run of
/// buttons at the start.
class _SpeakersHeader extends MultiChildRenderObjectWidget {
  _SpeakersHeader({required Widget title, required Widget actions})
    : super(children: [title, actions]);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSpeakersHeader(Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSpeakersHeader renderObject,
  ) => renderObject.textDirection = Directionality.of(context);
}

class _SpeakersHeaderData extends ContainerBoxParentData<RenderBox> {}

class _RenderSpeakersHeader extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _SpeakersHeaderData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _SpeakersHeaderData> {
  _RenderSpeakersHeader(this._textDirection);

  /// Between the title and the buttons beside it, and between the rows when
  /// they stack.
  static const double _gap = AppSpacing.sm;
  static const double _rowGap = AppSpacing.xs;

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _SpeakersHeaderData) {
      child.parentData = _SpeakersHeaderData();
    }
  }

  @override
  void performLayout() {
    final title = firstChild!;
    final actions = childAfter(title)!;
    final width = constraints.maxWidth;
    final loose = BoxConstraints(maxWidth: width);
    title.layout(loose, parentUsesSize: true);
    actions.layout(loose, parentUsesSize: true);
    final beside = title.size.width + _gap + actions.size.width <= width;
    final rtl = _textDirection == TextDirection.rtl;
    void place(RenderBox child, double y) =>
        (child.parentData! as _SpeakersHeaderData).offset = Offset(
          (child == title) == rtl ? width - child.size.width : 0,
          y,
        );
    final double height;
    if (beside) {
      height = math.max(title.size.height, actions.size.height);
      place(title, (height - title.size.height) / 2);
      place(actions, (height - actions.size.height) / 2);
    } else {
      height = title.size.height + _rowGap + actions.size.height;
      place(title, 0);
      place(actions, title.size.height + _rowGap);
    }
    size = constraints.constrain(Size(width, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// A multi-select sheet over a vendor's full voice catalog: tick voices, confirm,
/// and the caller merges the ticked ones into its Speakers list.
///
/// Mirrors `BrowseModelsDialog`'s geometry and filter behavior (title row with a
/// close action, a filter field, loading/empty states, Stopped and a failure
/// with Retry), but selects a batch rather than adding one row at a time —
/// importing 40 voices one tap each would be absurd. Voices already in the list
/// are shown ticked and disabled.
class _BrowseVoicesSheet extends StatefulWidget {
  const _BrowseVoicesSheet({
    required this.providerName,
    required this.voices,
    required this.load,
    required this.existing,
    required this.onStop,
  });

  final String providerName;

  /// The in-flight catalog fetch; a failure shows its remedy in place of the
  /// empty state.
  final Future<List<CloudVoiceInfo>> voices;

  /// Fetches the catalog again, for Retry.
  final Future<List<CloudVoiceInfo>> Function() load;

  /// voiceIds already present in the Speakers list.
  final Set<String> existing;

  /// Cancels the fetch in flight.
  final VoidCallback onStop;

  @override
  State<_BrowseVoicesSheet> createState() => _BrowseVoicesSheetState();
}

class _BrowseVoicesSheetState extends State<_BrowseVoicesSheet> {
  final _filterCtl = TextEditingController();
  final _scrollCtl = ScrollController();
  final _picked = <String>{};
  var _filter = '';
  late Future<List<CloudVoiceInfo>> _voices = widget.voices;

  /// Stop keeps the sheet open, saying Stopped with Retry, as Browse models
  /// does (owner, 2026-11-18, XC-68.6 A).
  var _stopped = false;

  void _retry() => setState(() {
    _stopped = false;
    _voices = widget.load();
  });

  void _stop() {
    widget.onStop();
    setState(() {
      _stopped = true;
      _voices = Future.value(const <CloudVoiceInfo>[]);
    });
  }

  @override
  void dispose() {
    _filterCtl.dispose();
    _scrollCtl.dispose();
    super.dispose();
  }

  /// The metadata line under a voice's name: gender · category · quality, with
  /// absent fields simply omitted, then the voiceId (what actually gets sent to
  /// the API, so it's always shown).
  static String _meta(CloudVoiceInfo v) {
    final parts = [
      if ((v.gender ?? '').isNotEmpty) v.gender!,
      if ((v.category ?? '').isNotEmpty) v.category!,
      if ((v.recordingQuality ?? '').isNotEmpty) v.recordingQuality!,
    ];
    return parts.isEmpty ? v.voiceId : '${parts.join(' · ')}\n${v.voiceId}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return FutureBuilder<List<CloudVoiceInfo>>(
      future: _voices,
      builder: (context, snap) {
        final loading = snap.connectionState != ConnectionState.done;
        final all = snap.data ?? const <CloudVoiceInfo>[];
        // Every word typed, in the name, id, category or gender, in any
        // order (XC-73.6 A).
        final filter = ListSearch(_filter);
        final filtered = all
            .where(
              (v) => filter.matches([
                v.name,
                v.voiceId,
                v.category ?? '',
                v.gender ?? '',
              ]),
            )
            .toList();
        return Column(
          children: [
            AppPickerHeader(
              title: l10n.settingsVoiceVoicesForProvider(widget.providerName),
            ),
            if (!loading && all.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
                child: SearchBox(
                  controller: _filterCtl,
                  onChanged: (v) => setState(() => _filter = v),
                ),
              ),
            const SizedBox(height: AppSpacing.sm),
            // Stopped, a failure and No matches are centred in the room left
            // and scroll where it is shorter, as Browse models' messages do
            // (owner, 2026-11-18, XC-68.6 A and SET-45.2 A).
            Expanded(
              child: _stopped
                  ? ScrollWhenShort(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(l10n.actionStopped),
                          TextButton(
                            onPressed: _retry,
                            child: Text(l10n.actionRetry),
                          ),
                        ],
                      ),
                    )
                  : loading
                  ? Center(child: CircleStopButton(diameter: 40, onStop: _stop))
                  : snap.hasError
                  ? ScrollWhenShort(
                      child: SharedErrorPanel(
                        error: snap.error!,
                        onRetry: _retry,
                        errorContext: ErrorContext.tool,
                      ),
                    )
                  : all.isEmpty
                  ? Center(
                      child: Padding(
                        padding: EdgeInsets.all(AppSpacing.lg),
                        child: Text(
                          l10n.settingsVoiceNoVoicesForProvider,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  // Only a filter that matches no voice leaves none: a blank
                  // one matches them all.
                  : filtered.isEmpty
                  ? ScrollWhenShort(
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        child: Text(
                          l10n.historyNoMatches,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : Scrollbar(
                      controller: _scrollCtl,
                      child: ListView.builder(
                        controller: _scrollCtl,
                        physics: const AlwaysScrollableScrollPhysics(),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                        itemCount: filtered.length,
                        itemBuilder: (context, i) {
                          final v = filtered[i];
                          final already = widget.existing.contains(v.voiceId);
                          return CheckboxListTile(
                            dense: true,
                            // Already-imported voices read as ticked but can't
                            // be toggled — re-importing them is a no-op anyway.
                            value: already || _picked.contains(v.voiceId),
                            onChanged: already
                                ? null
                                : (checked) => setState(() {
                                    if (checked == true) {
                                      _picked.add(v.voiceId);
                                    } else {
                                      _picked.remove(v.voiceId);
                                    }
                                  }),
                            // 13/14 of the body text, following Text size:
                            // a dense tile sets 13 px over the theme (owner,
                            // 2026-11-30, SET-57.1 A).
                            title: Text(
                              already
                                  ? l10n.speechVoiceAlreadyAdded(v.name)
                                  : v.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: AppTypography.scaled(
                                  context,
                                  13 / 14,
                                ),
                              ),
                            ),
                            subtitle: Text(
                              _meta(v),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            isThreeLine: false,
                            controlAffinity: ListTileControlAffinity.leading,
                          );
                        },
                      ),
                    ),
            ),
            if (!loading && all.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  0,
                  AppSpacing.md,
                  AppSpacing.md,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FilledButton(
                      onPressed: _picked.isEmpty
                          ? null
                          : () => Navigator.pop(
                              context,
                              all
                                  .where((v) => _picked.contains(v.voiceId))
                                  .toList(),
                            ),
                      child: Text(
                        l10n.speechVoicesImportAction(_picked.length),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// A speaker pill's tooltip: the gender, then the description if any.
String _speakerTooltip(AppLocalizations l10n, Speaker speaker) =>
    '${speakerGenderLabel(l10n, speaker.gender)}'
    '${speaker.description.isNotEmpty ? ' · ${speaker.description}' : ''}';
