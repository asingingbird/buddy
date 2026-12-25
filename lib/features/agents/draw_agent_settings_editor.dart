import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/repos/agent_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/image/image.dart';
import '../../l10n/app_localizations.dart';
import '../../services/image/image_service.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../draw/draw_controller.dart';
import '../models/model_display_name.dart';
import '../models/model_picker_sheet.dart';
import '../providers/providers_controller.dart';
import '../settings/widgets/settings_section.dart';

/// Edits only Draw defaults. Missing keys inherit the canvas, null keys omit
/// the parameter, and concrete values are retained even when a model changes.
class DrawAgentSettingsEditor extends ConsumerWidget {
  const DrawAgentSettingsEditor({
    super.key,
    required this.settings,
    required this.modelRef,
    required this.onChanged,
    required this.onModelChanged,
  });

  final AgentSettings settings;
  final String? modelRef;
  final ValueChanged<AgentSettings> onChanged;
  final ValueChanged<String?> onModelChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final providers = ref.watch(providersControllerProvider).asData?.value;
    final models =
        providers?.models.where((m) => m.caps.imageGen).toList() ?? [];
    models.sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));
    final effectiveRef =
        modelRef ??
        (ref.read(drawControllerProvider.exists)
            ? ref.watch(drawControllerProvider).draft.modelRef
            : ref.watch(_rememberedDrawModelProvider).asData?.value);
    final model = effectiveRef == null || effectiveRef == ''
        ? models.firstOrNull
        : models
                  .where((m) => '${m.providerId}/${m.id}' == effectiveRef)
                  .firstOrNull ??
              (modelRef == null ? models.firstOrNull : null);
    final caps = model == null
        ? null
        : ImageService.capabilitiesFromConfig(model.caps, model.apiName);
    final hasSize = caps?.sizes.isNotEmpty == true;
    final rows = <Widget>[
      if (hasSize)
        _option(context, 'size', l10n.agentDrawPixelSize, caps!.sizes)
      else if (caps?.usesAspectRatio == true ||
          caps?.imageSizes.isNotEmpty == true) ...[
        if (caps!.aspectRatios.isNotEmpty)
          _option(
            context,
            'aspectRatio',
            l10n.drawAspectRatio,
            caps.aspectRatios,
          ),
        if (caps.imageSizes.isNotEmpty)
          _option(context, 'imageSize', l10n.drawResolution, caps.imageSizes),
      ],
      if (caps?.qualities.isNotEmpty == true)
        _option(
          context,
          'quality',
          l10n.drawQuality,
          caps!.qualities.map((q) => q.name).toList(),
        ),
      // Preserve unsupported family/quality overrides in editable rows rather
      // than silently dropping them while switching the model.
      for (final entry in settings.draw.entries)
        if (entry.key != 'n' && !_visibleKey(entry.key, caps))
          _option(context, entry.key, _label(l10n, entry.key), const []),
      _option(context, 'n', l10n.agentDrawImageCount, const [
        '1',
        '2',
        '3',
        '4',
      ]),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionLabel(label: l10n.agentSectionModel),
        const SizedBox(height: AppSpacing.xs),
        SettingsCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _modelPicker(
                context,
                model == null || providers == null
                    ? null
                    : '${model.displayName} · '
                          '${modelProviderName(l10n, providers, model.providerId)}',
              ),
              if (modelRef != null && modelRef!.isNotEmpty && model == null)
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: _explanation(context, l10n.agentDrawRemovedModelHelp),
                ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        SettingsSectionLabel(label: l10n.agentSectionSettings),
        const SizedBox(height: AppSpacing.xs),
        _explanation(context, l10n.agentDrawSettingsHint),
        const SizedBox(height: AppSpacing.sm),
        SettingsCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (caps == null)
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: _explanation(context, l10n.agentDrawChooseModelHint),
                ),
              for (var i = 0; i < rows.length; i++) ...[
                if (i != 0) const Divider(height: 1),
                rows[i],
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        _explanation(context, l10n.agentDrawCountBilling),
      ],
    );
  }

  bool _visibleKey(String key, ImageCapabilities? caps) => switch (key) {
    'size' => caps?.sizes.isNotEmpty == true,
    'aspectRatio' =>
      caps?.sizes.isEmpty == true && caps?.aspectRatios.isNotEmpty == true,
    'imageSize' =>
      caps?.sizes.isEmpty == true && caps?.imageSizes.isNotEmpty == true,
    'quality' => caps?.qualities.isNotEmpty == true,
    _ => false,
  };

  String _label(AppLocalizations l10n, String key) => switch (key) {
    'size' => l10n.agentDrawPixelSize,
    'aspectRatio' => l10n.drawAspectRatio,
    'imageSize' => l10n.drawResolution,
    'quality' => l10n.drawQuality,
    _ => key,
  };

  Widget _explanation(BuildContext context, String text) => Text(
    text,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(
      color: context.appSecondaryText,
      height: 1.5,
    ),
  );

  Widget _modelPicker(BuildContext context, String? modelName) {
    final l10n = AppLocalizations.of(context);
    final selected = modelRef == null
        ? 'keep'
        : modelRef == ''
        ? 'default'
        : 'model';
    final value = modelRef == null
        ? l10n.agentDrawKeepCurrent
        : modelRef == ''
        ? l10n.agentSettingModelDefault
        : modelName ?? l10n.removedModel;
    return _row(
      context,
      'model',
      l10n.agentDrawImageModel,
      value,
      AppIcons.model,
      () async {
        final choice =
            await _choose(context, l10n.agentDrawImageModel, selected, [
              (id: 'keep', label: l10n.agentDrawKeepCurrent, enabled: true),
              (
                id: 'default',
                label: l10n.agentSettingModelDefault,
                enabled: true,
              ),
              (id: 'model', label: l10n.drawSelectModel, enabled: true),
            ]);
        if (!context.mounted || choice == null) return;
        if (choice == 'keep') {
          onModelChanged(null);
        } else if (choice == 'default') {
          onModelChanged('');
        } else {
          await showAppPickerSheet<void>(
            context: context,
            builder: (context) => ModelPickerSheet(
              currentRef: modelRef ?? '',
              title: l10n.drawSelectModel,
              modelFilter: (m) => m.caps.imageGen,
              onSelected: onModelChanged,
            ),
          );
        }
      },
      valueBelow: true,
    );
  }

  Widget _option(
    BuildContext context,
    String key,
    String label,
    List<String> supported,
  ) {
    final l10n = AppLocalizations.of(context);
    final isSet = settings.draw.containsKey(key);
    final raw = settings.draw[key];
    final value = raw?.toString();
    final validType = key == 'n' ? raw is int : raw is String;
    final unsupported =
        raw != null && (!validType || !supported.contains(value));
    // A model's own `auto` (OpenAI size and quality) acts the same as Model
    // default in Draw, so it IS the default entry, labelled Auto, rather than a
    // second Auto further down the list. Both spellings save as unset.
    final ownAuto = key == 'n'
        ? null
        : supported.where(isAutoImageOption).firstOrNull;
    final selected = !isSet
        ? 'keep'
        : raw == null || (ownAuto != null && value == ownAuto)
        ? 'default'
        : unsupported
        ? 'stored'
        : 'value:$value';
    String valueLabel(String value) {
      if (key == 'quality') {
        final quality = ImageQuality.values
            .where((q) => q.name == value)
            .firstOrNull;
        if (quality != null) return imageQualityLabel(l10n, quality);
      }
      return displayImageOption(l10n, value);
    }

    final displayed = !isSet
        ? l10n.agentDrawKeepCurrent
        : raw == null
        ? (ownAuto == null
              ? l10n.agentSettingModelDefault
              : valueLabel(ownAuto))
        : valueLabel(value!);
    final icon = switch (key) {
      'size' => AppIcons.imageSize,
      'aspectRatio' => AppIcons.aspectRatio,
      'imageSize' => AppIcons.resolution,
      'quality' => AppIcons.quality,
      'n' => AppIcons.variations,
      _ => AppIcons.modelSettings,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _row(context, key, label, displayed, icon, () async {
          final choice = await _choose(context, label, selected, [
            (id: 'keep', label: l10n.agentDrawKeepCurrent, enabled: true),
            (
              id: 'default',
              label: ownAuto == null
                  ? l10n.agentSettingModelDefault
                  : valueLabel(ownAuto),
              enabled: true,
            ),
            for (final option in supported)
              if (option != ownAuto)
                (id: 'value:$option', label: valueLabel(option), enabled: true),
            if (unsupported) (id: 'stored', label: value ?? '', enabled: false),
          ]);
          if (choice == null || !context.mounted) return;
          final draw = <String, Object?>{...settings.draw};
          if (choice == 'keep') {
            draw.remove(key);
          } else if (choice == 'default') {
            draw[key] = null;
          } else {
            final value = choice.substring('value:'.length);
            draw[key] = key == 'n' ? int.parse(value) : value;
          }
          onChanged(
            AgentSettings(
              temperature: settings.temperature,
              temperatureSet: settings.temperatureSet,
              reasoningEffort: settings.reasoningEffort,
              reasoningEffortSet: settings.reasoningEffortSet,
              tools: settings.tools,
              draw: draw,
            ),
          );
        }),
        if (unsupported)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: _explanation(
              context,
              l10n.agentDrawUnsupportedValue(value ?? ''),
            ),
          ),
      ],
    );
  }

  /// A setting row: [label], [value] and a chevron, growing with its text
  /// rather than cutting it. A ListTile clips its trailing widget to the
  /// title's height, so the value is never trailing: it ends the label's line,
  /// right-aligned in at most 45 % of the row, or with [valueBelow] it is the
  /// full-width subtitle (the Image model row's Model · Provider, as Call's
  /// model rows read).
  Widget _row(
    BuildContext context,
    String key,
    String label,
    String value,
    IconData icon,
    VoidCallback onTap, {
    bool valueBelow = false,
  }) {
    final valueText = Text(
      value,
      textAlign: valueBelow ? null : TextAlign.end,
      style: Theme.of(
        context,
      ).textTheme.bodyMedium?.copyWith(color: context.appSecondaryText),
    );
    const chevron = Icon(AppIcons.chevron);
    if (valueBelow) {
      return ListTile(
        key: ValueKey('draw-agent-$key'),
        minTileHeight: 48,
        leading: Icon(icon),
        title: Text(label),
        subtitle: valueText,
        trailing: chevron,
        onTap: onTap,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) => ListTile(
        key: ValueKey('draw-agent-$key'),
        minTileHeight: 48,
        leading: Icon(icon),
        title: Row(
          children: [
            Expanded(child: Text(label)),
            const SizedBox(width: AppSpacing.md),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: constraints.maxWidth * 0.45,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(child: valueText),
                  const SizedBox(width: AppSpacing.xs),
                  chevron,
                ],
              ),
            ),
          ],
        ),
        onTap: onTap,
      ),
    );
  }

  Future<String?> _choose(
    BuildContext context,
    String title,
    String selected,
    List<({String id, String label, bool enabled})> choices,
  ) => showAppPickerSheet<String>(
    context: context,
    fitContent: true,
    builder: (context) => SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppPickerHeader(title: title),
          // The bare title plays the top bar's part: 16 px to the rows.
          const SizedBox(height: AppSpacing.sm),
          for (final choice in choices)
            ListTile(
              key: ValueKey('draw-agent-choice:${choice.id}'),
              minTileHeight: 48,
              title: Text(choice.label),
              enabled: choice.enabled,
              trailing: choice.id == selected
                  ? const Icon(AppIcons.radioOn)
                  : null,
              onTap: choice.enabled
                  ? () => Navigator.of(context).pop(choice.id)
                  : null,
            ),
        ],
      ),
    ),
  );
}

// Opening Settings must not create a canvas or load provider credentials.
final _rememberedDrawModelProvider = FutureProvider<String?>(
  (ref) => ref.watch(settingsRepoProvider).getString('draw.modelRef'),
);
