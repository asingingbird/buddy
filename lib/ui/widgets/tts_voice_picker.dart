import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/repos/repos_provider.dart';
import '../../domain/llm/llm_enums.dart';
import '../../domain/speech/speaker.dart';
import '../../features/call/call_voices.dart';
import '../../l10n/app_localizations.dart';
import '../../services/settings/setting_save.dart';
import '../../services/speech/speech_backend_resolver.dart';
import '../../services/speech/speech_service_provider.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'settings_paths.dart';

enum TtsVoicePreferenceScope { readAloud, call }

/// Lists the voices for the CURRENTLY SELECTED read-aloud model, and applies the
/// user's choice.
///
/// Shared rendering for Voice & Speech settings and the in-call voice tab.
/// [scope] keeps their persisted selections independent.
///
/// Which list is shown follows the read-aloud pref:
///  * a cloud ref (`providerId/modelId`) → that model's imported [Speaker]s;
///  * anything else, a deleted model's ref included → the on-device American
///    English voices, the voices read-aloud then falls back to.
class TtsVoicePicker extends ConsumerStatefulWidget {
  const TtsVoicePicker({
    super.key,
    this.onSelected,
    this.emptyHint,
    this.scope = TtsVoicePreferenceScope.readAloud,
    this.padding = const EdgeInsets.symmetric(vertical: AppSpacing.xs),
  });

  /// Called after a selection is persisted, so the host can refresh or close.
  final VoidCallback? onSelected;

  /// Shown when a cloud model has no imported voices. The host supplies it
  /// because only settings can offer the "import them" affordance.
  final Widget? emptyHint;

  final TtsVoicePreferenceScope scope;

  /// The voice list's padding: Call's Voice tab starts it 16 px under the
  /// Options sheet's tabs, as its other list tabs (CALL-54.4 A). The loading
  /// spinner and the no-voices line take the first row's place: this top,
  /// the rows' 16 px in, at the start of the line, never centred (owner,
  /// 2026-11-28, CALL-55.1 A).
  final EdgeInsetsGeometry padding;

  @override
  ConsumerState<TtsVoicePicker> createState() => _TtsVoicePickerState();
}

class _TtsVoicePickerState extends ConsumerState<TtsVoicePicker> {
  bool _loading = true;

  /// Non-null when a cloud read-aloud model is selected.
  String? _cloudModelId;
  List<Speaker> _speakers = const [];
  String? _selectedVoiceId;

  /// On-device selected speaker id.
  int? _sid;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant TtsVoicePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scope != widget.scope) {
      setState(() {
        _loading = true;
        _sid = null;
        _selectedVoiceId = null;
      });
      _load();
    }
  }

  Future<void> _load() async {
    final settings = ref.read(settingsRepoProvider);
    final ref0 = SpeechBackendResolver.parseCloudRef(
      await settings.getString(SpeechBackendResolver.kReadAloudModel),
    );
    // Closed while loading: ref is unusable now, and nothing is left to show.
    if (!mounted) return;
    // A deleted model is no cloud choice, as for the Read-aloud model row
    // (owner, 2026-11-06, SET-25).
    if (ref0 != null &&
        (await ref.read(providerRepoProvider).modelsOfKind(ModelKind.tts)).any(
          (m) => m.id == ref0.modelId && m.providerId == ref0.providerId,
        )) {
      final speakers = Speaker.parseList(
        await settings.getString('model.${ref0.modelId}.speakers'),
      );
      // Shows the voice the resolver actually sends for this model.
      final selected = widget.scope == TtsVoicePreferenceScope.call
          ? await settings.getString('call.tts.voice.${ref0.modelId}')
          : await SpeechBackendResolver.readAloudVoiceOf(
              settings,
              ref0.modelId,
            );
      if (!mounted) return;
      setState(() {
        _cloudModelId = ref0.modelId;
        _speakers = speakers;
        _selectedVoiceId = selected;
        _loading = false;
      });
      return;
    }
    if (!mounted) return;
    final svc = ref.read(speechServiceProvider);
    final sid = widget.scope == TtsVoicePreferenceScope.call
        ? await svc.callTtsSpeakerPref()
        : await svc.ttsSpeakerPref();
    if (!mounted) return;
    setState(() {
      _cloudModelId = null;
      _sid = sid;
      _loading = false;
    });
  }

  /// Saves the chosen voice by [write], then [show]s it. A save that fails
  /// leaves the tick on the stored voice and says “Could not save the
  /// setting.”, kept in Notifications, as every other setting on Voice &
  /// speech does; the host isn't told, so its sheet stays open (owner,
  /// 2026-11-28, SET-54.15 A).
  Future<void> _select(Future<void> Function() write, VoidCallback show) async {
    var saved = false;
    await saveShownSetting(
      ProviderScope.containerOf(context, listen: false),
      () => mounted,
      () async {
        await write();
        saved = true;
      },
    );
    if (!saved || !mounted) return;
    setState(show);
    widget.onSelected?.call();
  }

  Future<void> _selectCloud(Speaker s) {
    final settings = ref.read(settingsRepoProvider);
    return _select(
      () => widget.scope == TtsVoicePreferenceScope.call
          ? settings.setString('call.tts.voice.$_cloudModelId', s.voiceId)
          : settings.setString(
              'model.$_cloudModelId.speaker.selected',
              s.voiceId,
            ),
      () => _selectedVoiceId = s.voiceId,
    );
  }

  Future<void> _selectOnDevice(CallVoice v) {
    final svc = ref.read(speechServiceProvider);
    return _select(
      () => widget.scope == TtsVoicePreferenceScope.call
          ? svc.setCallTtsSpeakerPref(v.sid)
          : svc.setTtsSpeakerPref(v.sid),
      () => _sid = v.sid,
    );
  }

  /// [child] where the first voice row starts: the list's top, and the
  /// rows' 16 px in from the sides (CALL-55.1 A).
  Widget _inFirstRowPlace(Widget child) => Align(
    alignment: AlignmentDirectional.topStart,
    child: Padding(
      padding: widget.padding.add(
        const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      ),
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (_loading) {
      return _inFirstRowPlace(const CircularProgressIndicator());
    }
    final theme = Theme.of(context);
    final check = theme.colorScheme.primary;

    if (_cloudModelId != null) {
      if (_speakers.isEmpty) {
        return widget.emptyHint ??
            _inFirstRowPlace(
              SettingsPathText(
                l10n.settingsVoiceNoVoicesImportedLong,
                style: theme.textTheme.bodyMedium,
              ),
            );
      }
      return ListView.builder(
        shrinkWrap: true,
        padding: widget.padding,
        itemCount: _speakers.length,
        itemBuilder: (context, i) {
          final s = _speakers[i];
          final detail = s.detail(l10n);
          return ListTile(
            selected: s.voiceId == _selectedVoiceId,
            // The theme's 16 px on both sides, so the ✓ ends where every
            // list's trailing ✓ and chevron do (owner, 2026-11-11, UNC-214).
            // The tick alone marks the choice, as in Call's Language and Level
            // tabs (REG-232): the title and the grey detail keep the rows'
            // colours, where `selected` alone would draw them in the primary
            // blue. `selected` still tells screen readers.
            title: Text(
              s.name.isNotEmpty ? s.name : s.voiceId,
              style: TextStyle(
                color: theme.listTileTheme.titleTextStyle?.color,
              ),
            ),
            subtitle: detail.isEmpty
                ? null
                : Text(
                    detail,
                    style: TextStyle(
                      color: theme.listTileTheme.subtitleTextStyle?.color,
                    ),
                  ),
            trailing: SizedBox(
              width: 24,
              child: s.voiceId == _selectedVoiceId
                  ? Icon(AppIcons.statusCheck, color: check)
                  : null,
            ),
            onTap: () => _selectCloud(s),
          );
        },
      );
    }

    final voices = kCallVoicesEn;
    return ListView(
      shrinkWrap: true,
      padding: widget.padding,
      children: [
        for (final v in voices)
          ListTile(
            minTileHeight: 56,
            selected: v.sid == _sid,
            leading: null,
            title: v.row(
              AppLocalizations.of(context),
              theme.textTheme.bodyLarge ?? const TextStyle(),
            ),
            trailing: SizedBox(
              width: 24,
              child: v.sid == _sid
                  ? Icon(AppIcons.statusCheck, color: check)
                  : null,
            ),
            onTap: () => _selectOnDevice(v),
          ),
      ],
    );
  }
}
