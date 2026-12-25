import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/settings/setting_save.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/choice_card.dart';
import '../../ui/widgets/markdown_remote_content.dart';
import 'weather_controller.dart';
import 'weather_settings.dart';

/// Air-quality source settings: switch between Open-Meteo's computed estimate and
/// WAQI station readings (requires a free API token).
class AqiSettingsSheet extends ConsumerStatefulWidget {
  const AqiSettingsSheet({super.key});

  static Future<void> show(BuildContext context) => showAppPickerSheet<void>(
    context: context,
    fitContent: true,
    builder: (_) => const AqiSettingsSheet(),
  );

  @override
  ConsumerState<AqiSettingsSheet> createState() => _AqiSettingsSheetState();
}

class _AqiSettingsSheetState extends ConsumerState<AqiSettingsSheet> {
  bool _tokenVisible = false;
  bool _saving = false;
  late final TextEditingController _token = TextEditingController(
    text: ref.read(waqiTokenProvider),
  );
  late final FocusNode _tokenFocusNode = FocusNode();
  late AirQualitySource _selectedSource = ref.read(airQualitySourceProvider);

  @override
  void dispose() {
    _token.dispose();
    _tokenFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPickerHeader(title: l10n.weatherAirQualitySource),
        // The sheet is capped in height: in a short window or at a large text size
        // the form scrolls, so Save can always be reached.
        Flexible(
          child: SingleChildScrollView(
            // The first card 16 px under the bare title's 8 (owner,
            // 2026-11-25, XC-70.1 A).
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.md,
              AppSpacing.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ChoiceCard(
                  selected: _selectedSource == AirQualitySource.openMeteo,
                  onTap: () => setState(() {
                    _selectedSource = AirQualitySource.openMeteo;
                  }),
                  title: AirQualitySource.openMeteoName,
                  subtitle: l10n.weatherAqiOpenMeteoDesc,
                ),
                const SizedBox(height: AppSpacing.sm),
                ChoiceCard(
                  selected: _selectedSource == AirQualitySource.waqi,
                  onTap: () {
                    setState(() {
                      _selectedSource = AirQualitySource.waqi;
                    });
                    if (_token.text.trim().isEmpty) {
                      _tokenFocusNode.requestFocus();
                    }
                  },
                  title: AirQualitySource.waqiName,
                  subtitle: l10n.weatherAqiWaqiDesc,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: _token,
                        focusNode: _tokenFocusNode,
                        obscureText: !_tokenVisible,
                        autocorrect: false,
                        enableSuggestions: false,
                        onTap: () {
                          if (_selectedSource != AirQualitySource.waqi) {
                            setState(
                              () => _selectedSource = AirQualitySource.waqi,
                            );
                          }
                        },
                        decoration: InputDecoration(
                          suffixIcon: IconButton(
                            tooltip: _tokenVisible
                                ? l10n.weatherHideToken
                                : l10n.weatherShowToken,
                            onPressed: () =>
                                setState(() => _tokenVisible = !_tokenVisible),
                            icon: Icon(
                              _tokenVisible
                                  ? AppIcons.secretHide
                                  : AppIcons.secretShow,
                            ),
                          ),
                          labelText: l10n.weatherTokenLabel,
                          hintText: l10n.weatherTokenHint,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                          ),
                          isDense: true,
                        ),
                        contextMenuBuilder: appTextContextMenu,
                      ),
                      if (ref
                              .watch(weatherControllerProvider)
                              .report
                              ?.waqiTokenRejected ??
                          false)
                        Padding(
                          padding: const EdgeInsets.only(top: AppSpacing.xs),
                          child: Text(l10n.weatherAqiTooltipTokenRejected),
                        ),
                      const SizedBox(height: AppSpacing.xs),
                      TextButton.icon(
                        onPressed: () => openMarkdownLink(
                          context,
                          'https://aqicn.org/data-platform/token/',
                        ),
                        icon: const Icon(AppIcons.externalLink, size: 16),
                        label: Text(l10n.weatherGetFreeToken),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _saving
                        ? null
                        : () async {
                            setState(() => _saving = true);
                            final container = ProviderScope.containerOf(
                              context,
                              listen: false,
                            );
                            final controller = ref.read(
                              weatherControllerProvider.notifier,
                            );
                            final tokenNotifier = ref.read(
                              waqiTokenProvider.notifier,
                            );
                            final sourceNotifier = ref.read(
                              airQualitySourceProvider.notifier,
                            );
                            final tokenText = _token.text.trim();
                            final effectiveSource =
                                (tokenText.isNotEmpty &&
                                    _selectedSource == AirQualitySource.waqi)
                                ? AirQualitySource.waqi
                                : AirQualitySource.openMeteo;
                            // The source chosen until now: WAQI only with a
                            // token, as the controller reads it.
                            final usedToken = ref
                                .read(waqiTokenProvider)
                                .trim();
                            final usedSource = usedToken.isEmpty
                                ? AirQualitySource.openMeteo
                                : ref.read(airQualitySourceProvider);
                            // A new token for WAQI is a new source too, as
                            // when it replaces a rejected one (owner,
                            // 2026-11-20).
                            final switched =
                                effectiveSource != usedSource ||
                                (effectiveSource == AirQualitySource.waqi &&
                                    tokenText != usedToken);
                            // A token the key store refuses, or a source
                            // that can't be saved, says "Could not save the
                            // setting.", kept in Notifications, even if the
                            // sheet was closed meanwhile; the sheet stays
                            // open with the token typed, to try again, and
                            // Weather keeps what was saved before (owner,
                            // 2026-12-01, WEATHER-TOKEN.3 A).
                            var saved = false;
                            await saveShownSetting(
                              container,
                              () => true,
                              () async {
                                await tokenNotifier.set(tokenText);
                                await sourceNotifier.set(effectiveSource);
                                saved = true;
                              },
                            );
                            if (mounted) setState(() => _saving = false);
                            if (!saved || !context.mounted) return;
                            Navigator.pop(context);
                            // A new source drops the old one's reading and
                            // spins the AQI tile until the new one's comes.
                            unawaited(
                              switched
                                  ? controller.switchAirQualitySource(
                                      effectiveSource,
                                    )
                                  : controller.refresh(),
                            );
                          },
                    child: Text(l10n.actionSave),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
