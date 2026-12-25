import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/repos/repos_provider.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/llm/llm_enums.dart';
import '../../domain/speech/speaker.dart';
import '../../domain/speech/speech.dart';
import '../../domain/speech/speech_model.dart';
import '../../l10n/app_localizations.dart';
import '../../services/settings/setting_save.dart';
import '../../services/speech/models/speech_model_manager.dart';
import '../../services/speech/speech_backend_resolver.dart';
import '../../services/speech/speech_service_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/first_line_icon.dart';
import '../../ui/widgets/labeled_speed_slider.dart';
import '../../ui/widgets/min_row_height.dart';
import '../../ui/widgets/settings_picker_row.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/tts_voice_picker.dart';
import '../models/model_picker_sheet.dart';
import '../providers/providers_controller.dart';
import 'widgets/settings_section.dart';

/// Voice & Speech owns the per-use-case model choices and recognition language.
/// On-device read-aloud is Kokoro, which reads English; a cloud read-aloud model
/// reads every language. Downloads live in Providers & models.
class VoiceSettingsScreen extends ConsumerStatefulWidget {
  const VoiceSettingsScreen({super.key});

  @override
  ConsumerState<VoiceSettingsScreen> createState() =>
      _VoiceSettingsScreenState();
}

class _VoiceSettingsScreenState extends ConsumerState<VoiceSettingsScreen> {
  List<SttLocale> _sttLocales = const [];
  String? _sttPref; // null => system default
  double _ttsSpeed = 1.0;
  bool _loading = true;

  String? _dictationPref;
  String? _livePref;
  String? _readAloudPref;

  List<ent.Provider> _cloudProviders = [];
  List<ent.Model> _cloudModels = [];
  List<SpeechModel> _installedModels = [];
  String? _effectiveDictationId;
  String? _effectiveLiveId;

  /// The selected cloud read-aloud model's imported voices, and which one is
  /// active — used for the "Voice" row's subtitle and its empty state.
  List<Speaker>? _cloudSpeakers;
  String? _cloudSelectedVoiceId;

  /// Voice/speech-specific tags seeded once (id-prefixed 'vseed_' so they never
  /// collide with the LLM provider tags). Shown on cloud speech models.
  ///
  /// STT/TTS/Live/Batch are assigned AUTOMATICALLY when a model is added via
  /// Browse, from what the vendor reports — the kind, and (for STT) whether it
  /// supports batch and/or streaming transcription. The rest are manual labels.
  bool _kokoroInstalled = false;

  /// Whether any STT / TTS model is installed. Availability is about the MODEL
  /// being downloaded, not the platform — sherpa-onnx STT/TTS runs on Linux too.
  bool _hasStt = false;
  bool _hasTts = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final svc = ref.read(speechServiceProvider);
    final settings = ref.read(settingsRepoProvider);
    final providerRepo = ref.read(providerRepoProvider);
    try {
      final results = await Future.wait([
        svc.sttLocales(),
        svc.sttLocalePref(),
        svc.ttsSpeedPref(),
        svc.installedTtsIds(),
        svc.hasAnyStt(),
        svc.hasAnyTts(),
        settings.getString(SpeechBackendResolver.kDictationModel),
        settings.getString(SpeechBackendResolver.kLiveModel),
        settings.getString(SpeechBackendResolver.kReadAloudModel),
        providerRepo.allProviders(),
        providerRepo.allModels(),
        ref.read(speechCatalogProvider.future),
        svc.effectiveOnDeviceSttModelId(),
        svc.effectiveOnDeviceSttModelId(live: true),
      ]);
      if (!mounted) return;
      final installed = results[3] as Set<String>;
      final allProviders = results[9] as List<ent.Provider>;
      final allModels = results[10] as List<ent.Model>;

      final readAloudPrefRaw = results[8] as String?;

      // The selected cloud model's imported voices and its explicit pick, for
      // the "Voice" row. No pick prompts one, even though read-aloud then
      // falls back to the first imported voice.
      List<Speaker>? cloudSpeakers;
      String? cloudSelectedVoiceId;
      final cloudRef = SpeechBackendResolver.parseCloudRef(readAloudPrefRaw);
      if (cloudRef != null) {
        cloudSpeakers = Speaker.parseList(
          await settings.getString('model.${cloudRef.modelId}.speakers'),
        );
        cloudSelectedVoiceId = await settings.getString(
          'model.${cloudRef.modelId}.speaker.selected',
        );
      }
      if (!mounted) return;

      setState(() {
        _sttLocales = results[0] as List<SttLocale>;
        _sttPref = results[1] as String?;
        _ttsSpeed = results[2] as double;
        _kokoroInstalled = installed.contains('sherpa-kokoro-multi-lang-v1_0');
        _hasStt = results[4] as bool;
        _hasTts = results[5] as bool;
        _installedModels = (results[11] as List<CatalogEntry>)
            .where((e) => e.isInstalled)
            .map((e) => e.model)
            .toList();
        _effectiveDictationId = results[12] as String?;
        _effectiveLiveId = results[13] as String?;

        _dictationPref = results[6] as String?;
        _livePref = results[7] as String?;
        _readAloudPref = readAloudPrefRaw;
        _cloudSpeakers = cloudSpeakers;
        _cloudSelectedVoiceId =
            (cloudSelectedVoiceId != null && cloudSelectedVoiceId.isNotEmpty)
            ? cloudSelectedVoiceId
            : null;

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

        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// The cloud model [pref] names for a use of [kind] (TTS for read-aloud,
  /// STT for Dictation and Live), looked up by id, provider and kind as the
  /// resolvers do. A deleted model, one whose provider was deleted, or one
  /// whose Type was changed in Edit model is no cloud choice: that use falls
  /// back to on-device, and so does every row, card and picker tick here
  /// (owner, 2026-11-06, SET-25; SET-26; SET-29; SET-51 line 6).
  ent.Model? _cloudModelOf(String? pref, ModelKind kind) {
    final ref = SpeechBackendResolver.parseCloudRef(pref);
    if (ref == null) return null;
    return _cloudModels
        .where(
          (m) =>
              m.id == ref.modelId &&
              m.providerId == ref.providerId &&
              m.kind == kind,
        )
        .firstOrNull;
  }

  /// The read-aloud cloud model, or null when read-aloud is on-device.
  ent.Model? get _readAloudCloudModel =>
      _cloudModelOf(_readAloudPref, ModelKind.tts);

  /// The vendor of [_readAloudCloudModel], or null when read-aloud is
  /// on-device.
  String? get _readAloudCloudVendor {
    final model = _readAloudCloudModel;
    if (model == null) return null;
    final provider = _cloudProviders
        .where((p) => p.id == model.providerId)
        .firstOrNull;
    return provider == null ? null : SpeechBackendResolver.vendorId(provider);
  }

  bool get _canAdjustTtsSpeed => switch (_readAloudCloudVendor) {
    null || 'elevenlabs' || 'openai' => true,
    _ => false,
  };

  bool get _usesElevenLabs => _readAloudCloudVendor == 'elevenlabs';

  /// Reads the page again once a change elsewhere has settled: a download
  /// that lands after Get model → Back, or a deletion's Undo (SET-42 line 7).
  void _reloadWhenSettled(AsyncValue<Object?>? _, AsyncValue<Object?> next) {
    if (next.hasValue && !next.isLoading) unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(speechCatalogProvider, _reloadWhenSettled);
    ref.listen(providersControllerProvider, _reloadWhenSettled);
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    // Availability is model-based, not platform-based: sherpa-onnx STT/TTS runs
    // on every desktop + mobile platform (incl. Linux) once a model is
    // downloaded. If none is installed, point the user to Speech models.
    final sttSupported = _hasStt;
    // hasAnyTts() only counts INSTALLED ON-DEVICE voices, so a cloud-only setup
    // would otherwise be told to download a model and never see the voice/speed
    // controls at all. A selected cloud read-aloud model counts as supported
    // while it still exists.
    final ttsSupported = _hasTts || _readAloudCloudModel != null;

    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        title: Text(l10n.settingsVoice),
      ),
      // Clear of a side system bar or cutout, as the top bar (XC-51), and
      // its end 16 px above the navigation bar (AGT-40.2).
      body: SafeArea(
        top: false,
        bottom: false,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: withSystemBarBelow(
                  context,
                  const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                    vertical: AppSpacing.md,
                  ),
                ),
                children: [
                  SettingsInfoBanner(text: l10n.settingsVoiceExplanation),
                  const SizedBox(height: AppSpacing.lg),

                  // ---- Voice input (STT) ----
                  SettingsSectionLabel(label: l10n.settingsVoiceInputSttShort),
                  const SizedBox(height: AppSpacing.sm),
                  SettingsCard(
                    child: Column(
                      children: [
                        // What each model is for is said in the note under
                        // this card, so the rows stay plain. A model row
                        // whose grey line wraps keeps the 72 px of the
                        // others, its highlight filling the row (owner,
                        // 2026-11-28, SET-54.2 A).
                        FilledMinRow(
                          onTap: () => _pickModel(
                            SpeechBackendResolver.kDictationModel,
                            ModelKind.stt,
                          ),
                          tile: ListTile(
                            leading: const Icon(AppIcons.mic),
                            title: Text(l10n.settingsVoiceDictationModel),
                            subtitle: Text(
                              _modelLabel(
                                context,
                                _dictationPref,
                                ModelKind.stt,
                              ),
                            ),
                            trailing: Icon(
                              AppIcons.chevron,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const Divider(
                          height: 1,
                          indent: AppSpacing.md,
                          endIndent: AppSpacing.md,
                        ),
                        FilledMinRow(
                          onTap: () => _pickModel(
                            SpeechBackendResolver.kLiveModel,
                            ModelKind.stt,
                          ),
                          tile: ListTile(
                            leading: const Icon(Icons.stream),
                            title: Text(l10n.settingsVoiceLiveSttModel),
                            subtitle: Text(
                              _modelLabel(
                                context,
                                _livePref,
                                ModelKind.stt,
                                live: true,
                              ),
                            ),
                            trailing: Icon(
                              AppIcons.chevron,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const Divider(
                          height: 1,
                          indent: AppSpacing.md,
                          endIndent: AppSpacing.md,
                        ),
                        SettingsPickerRow<String>(
                          icon: Icons.language,
                          title: l10n.voiceRecognitionLanguage,
                          value: _sttPref ?? '',
                          items: [for (final locale in _sttLocales) locale.id],
                          itemLabel: (id) => sttLocaleLabel(l10n, id),
                          onChanged: _setSttLocale,
                        ),
                      ],
                    ),
                  ),
                  const _SttModelsNote(),
                  if (!sttSupported) ...[
                    const SizedBox(height: AppSpacing.sm),
                    _UnavailableCard(
                      text: l10n.settingsVoiceNoInputModel,
                      onDownload: () async {
                        await context.push(
                          '/settings/providers?section=speech',
                        );
                        if (mounted) await _load();
                      },
                    ),
                  ],
                  const SizedBox(height: AppSpacing.lg),

                  // ---- Read-aloud (TTS) ----
                  SettingsSectionLabel(
                    label: l10n.settingsVoiceReadAloudTtsShort,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  SettingsCard(
                    child: FilledMinRow(
                      onTap: () => _pickModel(
                        SpeechBackendResolver.kReadAloudModel,
                        ModelKind.tts,
                      ),
                      tile: ListTile(
                        leading: const Icon(AppIcons.readAloud),
                        title: Text(l10n.settingsVoiceReadAloudModel),
                        subtitle: Text(
                          _modelLabel(context, _readAloudPref, ModelKind.tts),
                        ),
                        trailing: Icon(
                          AppIcons.chevron,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  if (!ttsSupported)
                    _UnavailableCard(
                      text: l10n.settingsVoiceNoReadAloudVoice,
                      onDownload: () async {
                        await context.push(
                          '/settings/providers?section=speech',
                        );
                        if (mounted) await _load();
                      },
                    )
                  else ...[
                    if (_canAdjustTtsSpeed)
                      SettingsCard(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppSpacing.md,
                            AppSpacing.sm,
                            AppSpacing.md,
                            AppSpacing.sm,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.speed),
                                  // The list rows' 16 px after the icon, so
                                  // "Speaking speed" starts where "Read-aloud
                                  // model" and "Voice" do (owner, 2026-11-11,
                                  // SET-33.6).
                                  const SizedBox(width: AppSpacing.md),
                                  Expanded(
                                    child: Text(
                                      l10n.settingsVoiceSpeakingSpeed,
                                    ),
                                  ),
                                  Text(
                                    '${(_usesElevenLabs ? _ttsSpeed.clamp(0.7, 1.2) : _ttsSpeed).toStringAsFixed(2)}×',
                                    style: theme.textTheme.labelLarge,
                                  ),
                                ],
                              ),
                              LabeledSpeedSlider(
                                value: _usesElevenLabs
                                    ? _ttsSpeed.clamp(0.7, 1.2)
                                    : _ttsSpeed,
                                min: _usesElevenLabs ? 0.7 : 0.5,
                                max: _usesElevenLabs ? 1.2 : 2.0,
                                divisions: _usesElevenLabs ? 10 : 15,
                                onChanged: (v) => setState(() => _ttsSpeed = v),
                                onChangeEnd: _setTtsSpeed,
                              ),
                            ],
                          ),
                        ),
                      ),
                    Builder(
                      builder: (context) {
                        // A deleted model is no cloud choice: like read-aloud
                        // and the Read-aloud model row, the row falls back to
                        // the on-device voice (owner, 2026-11-06, SET-25).
                        final model = _readAloudCloudModel;
                        final isCloud = model != null;
                        final isDeepgram = _readAloudCloudVendor == 'deepgram';

                        final showRow = isCloud || _kokoroInstalled;
                        if (!showRow) return const SizedBox.shrink();

                        Widget subtitle;
                        VoidCallback? onTap;

                        if (!isCloud) {
                          subtitle = Builder(
                            builder: (context) {
                              final style =
                                  Theme.of(context).textTheme.bodyMedium ??
                                  const TextStyle();
                              return Text(
                                l10n.settingsVoiceChooseVoice,
                                style: style,
                              );
                            },
                          );
                          onTap = _pickVoice;
                        } else if (isDeepgram) {
                          subtitle = Text(
                            l10n.settingsVoiceSetByModel(model.displayName),
                          );
                          onTap = () => _pickModel(
                            SpeechBackendResolver.kReadAloudModel,
                            ModelKind.tts,
                          );
                        } else {
                          // Cloud (non-Deepgram): the model's imported speakers,
                          // shown by the SAME picker the Call voice tab uses so
                          // the two can never drift.
                          final selected = _cloudSpeakers
                              ?.where((s) => s.voiceId == _cloudSelectedVoiceId)
                              .firstOrNull;
                          subtitle = Text(
                            selected?.name ??
                                (_cloudSpeakers?.isEmpty ?? true
                                    ? l10n.settingsVoiceNoVoicesImported
                                    : l10n.settingsVoiceChooseVoice),
                          );
                          onTap = _pickCloudVoice;
                        }

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // One 8 px gap between the section's cards: the
                            // Read-aloud model card's own one is above when
                            // no Speaking speed card comes between them (a
                            // Deepgram model; owner, 2026-11-30, SET-57.3
                            // A).
                            if (_canAdjustTtsSpeed)
                              const SizedBox(height: AppSpacing.sm),
                            SettingsCard(
                              child: FilledMinRow(
                                onTap: onTap,
                                tile: ListTile(
                                  leading: const Icon(Icons.record_voice_over),
                                  title: Text(l10n.callVoice),
                                  subtitle: subtitle,
                                  trailing: Icon(
                                    AppIcons.chevron,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ],
              ),
      ),
    );
  }

  /// Picker value for "Live follows Dictation" (no Live choice saved).
  static const _sameAsDictation = 'same-as-dictation';

  /// Picker value for on-device read-aloud, whose voice follows the text's
  /// language (no read-aloud choice saved).
  static const _onDeviceReadAloud = 'on-device-read-aloud';

  String _modelLabel(
    BuildContext context,
    String? pref,
    ModelKind kind, {
    bool live = false,
  }) {
    final l10n = AppLocalizations.of(context);
    final model = _cloudModelOf(pref, kind);
    if (model != null) {
      final provider = _cloudProviders
          .where((p) => p.id == model.providerId)
          .firstOrNull;
      return '${model.displayName} · ${provider?.name ?? l10n.settingsVoiceCloud}';
    }
    // No Live choice of its own (or one no longer installed): Live listens
    // through Dictation, whatever Dictation is set to, cloud included.
    if (live &&
        !_installedModels.any((m) => m.kind == ModelKind.stt && m.id == pref)) {
      return l10n.settingsVoiceSameAsDictation;
    }
    final String? label;
    if (kind == ModelKind.tts) {
      label = _onDeviceVoice;
    } else {
      final id = live ? _effectiveLiveId : _effectiveDictationId;
      label = _installedModels
          .where((m) => m.id == id)
          .firstOrNull
          ?.displayName;
    }
    return label == null
        ? l10n.settingsVoiceOnDevice
        : '$label · ${l10n.settingsVoiceOnDevice}';
  }

  /// The installed on-device read-aloud engine's name (Kokoro), or null when
  /// it isn't installed.
  String? get _onDeviceVoice => _installedModels
      .where((m) => m.kind == ModelKind.tts)
      .firstOrNull
      ?.displayName;

  /// The shared model picker, as everywhere else: one list of the installed
  /// on-device models and the cloud models, each with its provider and tags.
  ///
  /// Installation and selection are separate: batch on-device models also
  /// serve Live's on-device fallback, so every installed one is offered to
  /// both. Cloud models keep their vendor's mode: Dictation needs BATCH
  /// transcription (one upload per utterance), Live STT needs STREAMING
  /// (interim results over a socket), and vendors really do differ per model
  /// (Deepgram's nova-2-general is batch-only, nova-2-medical streaming-only);
  /// choosing wrong yields no transcript at all. A model tagged neither Live
  /// nor Batch is unknown (OpenAI and ElevenLabs don't report modes) and is
  /// still offered: hiding a working model is worse than showing an uncertain
  /// one. On-device read-aloud is one pinned choice, not a listed model.
  Future<void> _pickModel(String prefKey, ModelKind kind) async {
    final l10n = AppLocalizations.of(context);
    final wantBatch = prefKey == SpeechBackendResolver.kDictationModel;
    final wantStreaming = prefKey == SpeechBackendResolver.kLiveModel;
    final installed = {
      for (final m in _installedModels)
        if (m.kind == kind) m.id,
    };
    final cloudProviderIds = {for (final p in _cloudProviders) p.id};
    bool offered(ent.Model m) {
      if (m.kind != kind) return false;
      // On-device read-aloud is pinned above the list, not offered as a model.
      if (m.isLocal) return kind == ModelKind.stt && installed.contains(m.id);
      if (!cloudProviderIds.contains(m.providerId)) return false;
      final live = m.tagIds.contains(ent.kLiveTagId);
      final batch = m.tagIds.contains(ent.kBatchTagId);
      if (!live && !batch) return true;
      return wantBatch ? batch : (!wantStreaming || live);
    }

    final pref = prefKey == SpeechBackendResolver.kDictationModel
        ? _dictationPref
        : prefKey == SpeechBackendResolver.kLiveModel
        ? _livePref
        : _readAloudPref;
    // What the row names (see [_modelLabel]): a deleted cloud model ticks
    // the on-device choice used instead.
    final cloudModel = _cloudModelOf(pref, kind);
    final onDeviceId = installed.contains(pref)
        ? pref
        : wantBatch
        ? _effectiveDictationId
        : null;
    final current = cloudModel != null
        ? '${cloudModel.providerId}/${cloudModel.id}'
        : kind == ModelKind.tts
        ? _onDeviceReadAloud
        : onDeviceId != null
        ? '${ent.kLocalProviderId}/$onDeviceId'
        : wantStreaming
        ? _sameAsDictation
        : '';

    String? choice;
    await showAppPickerSheet<void>(
      context: context,
      builder: (context) => ModelPickerSheet(
        title: wantBatch
            ? l10n.settingsVoiceDictationModel
            : wantStreaming
            ? l10n.settingsVoiceLiveSttModel
            : l10n.settingsVoiceReadAloudModel,
        currentRef: current,
        voice: true,
        modelFilter: offered,
        fixedOptions: [
          // Clears a Live choice, so Live follows Dictation again.
          if (wantStreaming)
            ModelPickerOption(
              value: _sameAsDictation,
              label: l10n.settingsVoiceSameAsDictation,
            ),
          if (_onDeviceVoice case final voice? when kind == ModelKind.tts)
            ModelPickerOption(
              value: _onDeviceReadAloud,
              label: voice,
              provider: l10n.settingsVoiceOnDevice,
              tagIds: const [ent.kLocalTagId, ent.kTtsTagId],
            ),
        ],
        onSelected: (value) => choice = value,
      ),
    );
    final picked = choice;
    if (!mounted || picked == null) return;

    final container = ProviderScope.containerOf(context, listen: false);
    await ref.read(speechServiceProvider).releaseSpeechEngines();
    // The row shows what is stored once reloaded, so a failed save leaves it
    // on the stored model; the error says it wasn't saved (SET-29).
    await saveShownSetting(
      container,
      () => mounted,
      () => _saveModel(prefKey, kind, picked),
    );
    if (mounted) await _load();
  }

  /// Stores [picked], a choice from [_pickModel]'s sheet, under [prefKey].
  Future<void> _saveModel(String prefKey, ModelKind kind, String picked) async {
    final settings = ref.read(settingsRepoProvider);
    if (picked == _onDeviceReadAloud || picked == _sameAsDictation) {
      await settings.remove(prefKey);
    } else if (picked.startsWith('${ent.kLocalProviderId}/')) {
      // On-device choices are saved by model id alone.
      await settings.setString(
        prefKey,
        picked.substring(ent.kLocalProviderId.length + 1),
      );
    } else {
      await settings.setString(prefKey, picked);

      // An STT model's language tag becomes that mode's language. A TTS
      // model's voice needs no copying: read-aloud reads it per model.
      final refParts = SpeechBackendResolver.parseCloudRef(picked);
      if (refParts != null) {
        final model = _cloudModels
            .where((m) => m.id == refParts.modelId)
            .firstOrNull;
        if (model != null) {
          if (kind == ModelKind.stt) {
            final langTag = model.tagIds
                .where((t) => t.startsWith('lang:'))
                .firstOrNull;
            final langKey = prefKey == SpeechBackendResolver.kDictationModel
                ? SpeechBackendResolver.kDictationLanguage
                : SpeechBackendResolver.kLiveLanguage;
            if (langTag != null) {
              await settings.setString(langKey, langTag.substring(5));
            } else {
              await settings.remove(langKey);
            }
          }
        }
      }
    }
  }

  Future<void> _setSttLocale(String choice) async {
    final id = choice.isEmpty ? null : choice;
    // The row changes only once saved, so a failed save leaves it on the
    // stored language.
    await saveShownSetting(
      ProviderScope.containerOf(context, listen: false),
      () => mounted,
      () async {
        await ref.read(speechServiceProvider).setSttLocalePref(id);
        if (mounted) setState(() => _sttPref = id);
      },
    );
  }

  Future<void> _setTtsSpeed(double speed) async {
    final speech = ref.read(speechServiceProvider);
    await saveShownSetting(
      ProviderScope.containerOf(context, listen: false),
      () => mounted,
      () => speech.setTtsSpeedPref(speed),
      restore: () async {
        final stored = await speech.ttsSpeedPref();
        // A newer drag shows its own value.
        if (mounted && _ttsSpeed == speed) setState(() => _ttsSpeed = stored);
      },
    );
  }

  /// Cloud read-aloud voice: the SAME picker the Call voice tab uses, so the two
  /// can't drift. [TtsVoicePicker] reads the selected model's imported speakers
  /// itself, so it always lists the voices for whichever model is active.
  Future<void> _pickCloudVoice() async {
    // Nothing imported yet → the Import/Browse buttons live in the model editor
    // on the Models screen, so send the user there instead of an empty sheet.
    if (_cloudSpeakers == null || _cloudSpeakers!.isEmpty) {
      await context.push('/settings/providers?section=speech');
      if (mounted) await _load();
      return;
    }
    await showVoicePickerSheet(context);
    if (!mounted) return;
    await _load();
  }

  Future<void> _pickVoice() async {
    await showVoicePickerSheet(context);
    // Re-read the persisted selection after the sheet closes so the "Voice"
    // tile subtitle always reflects the current pick (authoritative refresh,
    // matching the STT/Speech-models tiles).
    if (!mounted) return;
    await _load();
  }
}

/// The note under the Voice input card: what the Dictation and Live models
/// are for, in plain words, always visible. It starts at the cards' and
/// section labels' edge (owner, 2026-11-11, SET-33.7). The model names form a
/// key column so both explanations start at the same x and wrap under
/// themselves.
class _SttModelsNote extends StatelessWidget {
  const _SttModelsNote();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    TableRow entry(String name, String text, {bool last = false}) => TableRow(
      children: [
        Padding(
          padding: EdgeInsets.only(
            right: AppSpacing.sm,
            bottom: last ? 0 : AppSpacing.xs,
          ),
          child: Text(
            name,
            style: style?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.only(bottom: last ? 0 : AppSpacing.xs),
          child: Text(text, style: style),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Table(
        columnWidths: const {0: IntrinsicColumnWidth(), 1: FlexColumnWidth()},
        defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          entry(
            l10n.settingsVoiceDictationModel,
            l10n.settingsVoiceDictationInfo,
          ),
          entry(
            l10n.settingsVoiceLiveSttModel,
            l10n.settingsVoiceLiveInfo,
            last: true,
          ),
        ],
      ),
    );
  }
}

class _UnavailableCard extends StatelessWidget {
  const _UnavailableCard({required this.text, this.onDownload});
  final String text;
  final VoidCallback? onDownload;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    const iconSize = 18.0;
    final style = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    // A status row: the icon on the message's first line, however many lines
    // it wraps to (owner, 2026-11-11, XC-50.6).
    final message = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FirstLineIcon(
          AppIcons.statusInfo,
          style: style,
          size: iconSize,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(child: Text(text, style: style)),
      ],
    );
    return SettingsCard(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: onDownload == null
            ? message
            : LayoutBuilder(
                // Get model keeps its own width, at the card's end, and the
                // message takes the rest (owner, 2026-11-11, SET-33.5). The
                // button is capped at half the row, not unbounded: at a large
                // text scale its label alone is wider than what is left of a
                // 320px card, and an unbounded button squeezed the message to
                // zero width AND still overflowed. Capped, its label wraps
                // and the message keeps the room it needs. The button stays
                // centred on the message.
                builder: (context, box) => Row(
                  children: [
                    Expanded(child: message),
                    const SizedBox(width: AppSpacing.sm),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: box.maxWidth / 2),
                      child: TextButton(
                        onPressed: onDownload,
                        // Centred lines once it wraps (owner, 2026-11-11,
                        // XC-47).
                        child: Text(
                          l10n.settingsVoiceGetModel,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

/// The sheet that picks a read-aloud voice: the one [TtsVoicePicker] under
/// the Voice title, for the on-device voices and a cloud model's alike.
Future<void> showVoicePickerSheet(BuildContext context) =>
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => Column(
        children: [
          AppPickerHeader(title: AppLocalizations.of(context).callVoice),
          // The picker's list keeps 4 px above its first row; with the
          // header's 8 the bare title plays the top bar's part: 16 px.
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: TtsVoicePicker(onSelected: () => Navigator.pop(context)),
            ),
          ),
        ],
      ),
    );
