import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/settings/model_host_provider.dart';
import '../../services/settings/title_model_provider.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../services/settings/ui_language_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/actions_pager_footer.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/menu_picker_field.dart';
import '../../ui/widgets/min_row_height.dart';
import '../../ui/widgets/named_slider.dart';
import '../../ui/widgets/quiet_notice.dart';
import '../../ui/widgets/send_key_handler.dart';
import '../../ui/widgets/settings_picker_row.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/whole_words_text.dart';
import '../models/model_display_name.dart';
import '../models/model_picker_sheet.dart';
import '../providers/providers_controller.dart';
import 'font_picker_sheet.dart';
import 'widgets/settings_section.dart';

/// App-wide preferences: message input, language, downloads and appearance.
class GeneralSettingsScreen extends ConsumerStatefulWidget {
  const GeneralSettingsScreen({super.key});

  @override
  ConsumerState<GeneralSettingsScreen> createState() =>
      _GeneralSettingsScreenState();
}

class _GeneralSettingsScreenState extends ConsumerState<GeneralSettingsScreen> {
  void _pickTitleModel() {
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => ModelPickerSheet(
        title: AppLocalizations.of(context).titleModelTitle,
        currentRef: ref.read(titleModelRefProvider) ?? '',
        onSelected: (value) =>
            ref.read(titleModelRefProvider.notifier).set(value),
        modelFilter: isChatModel,
      ),
    );
  }

  /// Language picker — options are each written in their own language, the
  /// convention for language menus (so a reader who can't read the currently
  /// active one can still find theirs).
  /// The picker label: `system` describes a behaviour so it is localized;
  /// English/中文 name themselves and are therefore not.
  String _languageLabel(AppLocalizations l10n, UiLanguage o) =>
      o == UiLanguage.system ? l10n.languageSystemDefault : o.label;

  String _modelHostLabel(AppLocalizations l10n, ModelHostPreference o) =>
      switch (o) {
        ModelHostPreference.auto => l10n.modelHostAutomatic,
        ModelHostPreference.modelScopeCn => l10n.modelHostCn,
        ModelHostPreference.modelScopeAi => l10n.modelHostAi,
      };

  String _themeModeLabel(AppLocalizations l10n, ThemeMode mode) =>
      switch (mode) {
        ThemeMode.system => l10n.themeModeSystem,
        ThemeMode.light => l10n.themeModeLight,
        ThemeMode.dark => l10n.themeModeDark,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final language = ref.watch(uiLanguageProvider);
    final modelHost = ref.watch(modelHostProvider);
    final titleModel = ref.watch(titleModelRefProvider);
    final titleEntry = ref.watch(modelForRefProvider(titleModel));
    final providers = ref.watch(providersControllerProvider).asData?.value;
    // Model · Provider, the provider named as the model picker names it.
    final titleModelName = titleEntry == null || providers == null
        ? null
        : '${titleEntry.displayName} · '
              '${modelProviderName(l10n, providers, titleEntry.providerId)}';
    final cs = theme.colorScheme;
    final size = ref.watch(uiTextSizeProvider);
    final notifier = ref.read(uiTextSizeProvider.notifier);
    // The Text size readout's box: as wide as the widest value ("00.0") in its
    // style at the device's text size, and at least 44 px, so "14.0" stays on
    // one line at Android text ×2 (owner, 2026-11-11, SET-33.12).
    final readoutStyle = theme.textTheme.labelMedium;
    final widestReadout = TextPainter(
      text: TextSpan(text: '00.0', style: readoutStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final readoutWidth = widestReadout.width.ceilToDouble();
    widestReadout.dispose();
    final mode = ref.watch(uiThemeModeProvider);
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        title: Text(l10n.generalTitle),
      ),
      // Clear of a side system bar or cutout, as the top bar (XC-51), and
      // its end above the navigation bar (AGT-40.2).
      body: SafeArea(
        top: false,
        bottom: false,
        child: ListView(
          padding: withSystemBarBelow(
            context,
            const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.md,
            ),
          ),
          children: [
            // Page-level banner covering BOTH of this screen's concerns, matching
            // how the voice and backup screens introduce themselves.
            SettingsInfoBanner(text: l10n.generalBanner),
            const SizedBox(height: AppSpacing.lg),
            SettingsSectionLabel(label: l10n.titleModelTitle),
            const SizedBox(height: AppSpacing.sm),
            // 72 px or more where its hint takes two lines, its highlight
            // filling the row; Clear stays a control of its own (owner,
            // 2026-11-28, SET-54.2 A).
            SettingsCard(
              child: FilledMinRow(
                onTap: _pickTitleModel,
                merge: false,
                tile: ListTile(
                  title: Text(
                    titleModelName ??
                        (titleModel == null
                            ? l10n.titleModelNotSet
                            : l10n.titleModelUnavailable),
                  ),
                  subtitle: Text(l10n.titleModelHint),
                  trailing: titleModel == null
                      ? const Icon(AppIcons.chevron)
                      : IconButton(
                          tooltip: l10n.actionClear,
                          icon: const Icon(AppIcons.close),
                          onPressed: () => ref
                              .read(titleModelRefProvider.notifier)
                              .set(null),
                        ),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),

            // ---- Message input ----
            SettingsSectionLabel(label: l10n.chatSendKeySection),
            const SizedBox(height: AppSpacing.sm),
            const _SendKeyChoice(),
            const SizedBox(height: AppSpacing.lg),

            // ---- Language ----
            SettingsSectionLabel(label: l10n.languageSection),
            const SizedBox(height: AppSpacing.sm),
            SettingsCard(
              child: SettingsPickerRow<UiLanguage>(
                icon: Icons.language,
                title: l10n.languageAppLanguage,
                value: language,
                items: UiLanguage.values,
                itemLabel: (option) => _languageLabel(l10n, option),
                // A font that can't draw the new language is set back to the
                // system's by fontLanguageGuardProvider.
                onChanged: (option) =>
                    ref.read(uiLanguageProvider.notifier).set(option),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),

            // ---- Model downloads ----
            SettingsSectionLabel(label: l10n.modelHostSection),
            const SizedBox(height: AppSpacing.sm),
            SettingsCard(
              child: SettingsPickerRow<ModelHostPreference>(
                icon: Icons.cloud_download_outlined,
                title: l10n.modelHostTitle,
                value: modelHost,
                items: ModelHostPreference.values,
                itemLabel: (option) => _modelHostLabel(l10n, option),
                help: modelHost == ModelHostPreference.auto
                    ? l10n.modelHostAutomaticDetail
                    : null,
                onChanged: (option) =>
                    ref.read(modelHostProvider.notifier).set(option),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            SettingsInfoBanner(text: l10n.modelHostBanner),
            const SizedBox(height: AppSpacing.lg),

            SettingsSectionLabel(label: l10n.appearanceSection),
            const SizedBox(height: AppSpacing.sm),
            SettingsCard(
              child: SettingsPickerRow<ThemeMode>(
                icon: AppIcons.themeMode,
                title: l10n.themeModeTitle,
                value: mode,
                items: ThemeMode.values,
                itemLabel: (option) => _themeModeLabel(l10n, option),
                onChanged: (option) =>
                    ref.read(uiThemeModeProvider.notifier).set(option),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),

            SettingsSectionLabel(label: l10n.fontSection),
            const SizedBox(height: AppSpacing.sm),
            const FontSettingsCard(),
            const SizedBox(height: AppSpacing.lg),

            SettingsSectionLabel(label: l10n.textSizeSection),
            const SizedBox(height: AppSpacing.sm),
            SettingsCard(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.textSizeHint,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),

                    // Live preview.
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(AppSpacing.md),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHighest.withValues(
                          alpha: 0.5,
                        ),
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        border: Border.all(
                          color: cs.outlineVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Text(
                        l10n.textSizeSample,
                        style: TextStyle(
                          fontSize: size,
                          height: 1.4,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),

                    Row(
                      children: [
                        const Icon(AppIcons.settingsAppearance, size: 16),
                        Expanded(
                          child: NamedSlider(
                            label: l10n.textSizeSection,
                            child: Slider(
                              value: size,
                              min: UiTextSizeNotifier.minSize,
                              max: UiTextSizeNotifier.maxSize,
                              // 0.1 steps across the range.
                              divisions: UiTextSizeNotifier.divisions,
                              label: size.toStringAsFixed(1),
                              semanticFormatterCallback: (v) =>
                                  l10n.pixelsSemanticValue(
                                    v == v.roundToDouble()
                                        ? v.toInt().toString()
                                        : v.toStringAsFixed(1),
                                  ),
                              onChanged: notifier.set,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: readoutWidth < 44 ? 44 : readoutWidth,
                          child: Text(
                            size.toStringAsFixed(1),
                            textAlign: TextAlign.end,
                            style: readoutStyle,
                          ),
                        ),
                      ],
                    ),
                    // Reset to default at the start, Smaller text and
                    // Larger text at the end of its line, or of a line of
                    // their own under it where both don't fit (owner,
                    // 2026-11-26).
                    ActionsPagerFooter(
                      actions: Builder(
                        builder: (context) {
                          // The pill highlight of the app's other text
                          // buttons, with their own inside padding so the
                          // label sits well within it (owner, 2026-11-15);
                          // moved out by that padding so the label still
                          // starts in line with the hint above, 恢复默认
                          // included (SET-33.9).
                          final direction = Directionality.of(context);
                          final padding =
                              (TextButton(
                                            onPressed: null,
                                            child: const SizedBox.shrink(),
                                          )
                                          .defaultStyleOf(context)
                                          .padding
                                          ?.resolve(const {}) ??
                                      EdgeInsets.zero)
                                  .resolve(direction);
                          return Transform.translate(
                            offset: Offset(
                              direction == TextDirection.rtl
                                  ? padding.right
                                  : -padding.left,
                              0,
                            ),
                            child: TextButton(
                              onPressed: () =>
                                  notifier.set(UiTextSizeNotifier.defaultSize),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.standard,
                                alignment: AlignmentDirectional.centerStart,
                              ),
                              child: Text(l10n.actionResetToDefault),
                            ),
                          );
                        },
                      ),
                      pager: _TextSizeSteps(
                        size: size,
                        onChanged: notifier.set,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
          ],
        ),
      ),
    );
  }
}

/// Smaller text and Larger text: the Text size one slider step (0.1) down or
/// up from the size the readout shows, to a size the slider can show, each
/// press applied and saved as a slide is; each is off at its end of the
/// range (owner, 2026-11-26: a slide's value is hard to hit on a small
/// screen). Holding one doesn't repeat: no button in the app does.
class _TextSizeSteps extends StatelessWidget {
  const _TextSizeSteps({required this.size, required this.onChanged});

  final double size;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final at = UiTextSizeNotifier.divisionOf(size);
    VoidCallback? to(int division) =>
        division < 0 || division > UiTextSizeNotifier.divisions
        ? null
        : () => onChanged(UiTextSizeNotifier.atDivision(division));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: l10n.textSizeSmaller,
          icon: const Icon(AppIcons.textSmaller),
          onPressed: to(at - 1),
        ),
        IconButton(
          tooltip: l10n.textSizeLarger,
          icon: const Icon(AppIcons.textLarger),
          onPressed: to(at + 1),
        ),
      ],
    );
  }
}

/// How Enter behaves in message boxes, in one card: what Enter does, the one
/// modifier key that does the other, and below a divider the keys as they
/// will actually work, so the choice reads as a result rather than a rule.
///
/// On a phone the modifier only matters while Enter sends: with Enter adding
/// a line, the on-screen Send button sends and no modifier is involved. Even
/// then it needs a connected keyboard, since the on-screen one's modifiers
/// cannot be seen.
class _SendKeyChoice extends ConsumerWidget {
  const _SendKeyChoice();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final enterSends = ref.watch(sendKeySettingProvider);
    final modifier = ref.watch(sendModifierSettingProvider);
    final send = l10n.chatSendKeyActionSend;
    final newline = l10n.chatSendKeyActionNewline;
    final enter = l10n.chatSendKeyEnter;
    final showModifier = !mobileSendKey || enterSends;
    final modifierAction = enterSends ? newline : send;
    final shortcuts = <({List<String> keys, String action})>[
      (keys: [enter], action: enterSends ? send : newline),
      if (showModifier)
        (
          keys: [modifier.label, enter],
          action: mobileSendKey
              ? l10n.chatSendKeyHardwareAction(modifierAction)
              : modifierAction,
        )
      else
        (keys: [l10n.chatSendKeyTapSend], action: send),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsCard(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SendKeyRow(
                  label: l10n.chatSendKeyEnterTitle,
                  control: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    // A wrapped label keeps 4 px above and below at OS text
                    // ×2 rather than touching the border; one line is as
                    // Material's own (owner, 2026-11-11, XC-47).
                    style: ButtonStyle(
                      padding: WidgetStatePropertyAll(
                        ButtonStyleButton.scaledPadding(
                          const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 4,
                          ),
                          MediaQuery.textScalerOf(context).scale(14) / 14,
                        ),
                      ),
                    ),
                    // Whole words in centred lines: "Send / message", the
                    // word drawn smaller where it can't fit (DESIGN.md §7).
                    segments: [
                      ButtonSegment(
                        value: true,
                        label: WholeWordsText(
                          send,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      ButtonSegment(
                        value: false,
                        label: WholeWordsText(
                          newline,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                    selected: {enterSends},
                    onSelectionChanged: (s) =>
                        ref.read(sendKeySettingProvider.notifier).set(s.first),
                  ),
                ),
                if (showModifier) ...[
                  const SizedBox(height: AppSpacing.md),
                  _SendKeyRow(
                    label: l10n.chatSendKeyModifierTitle,
                    hint: l10n.chatSendKeyModifierHint,
                    controlNamed: true,
                    control: MenuPickerField<SendModifier>.pill(
                      semanticLabel: l10n.chatSendKeyModifierTitle,
                      // 112 px at least, wider where the text size needs it
                      // for Shift, on the pill and in its menu (owner,
                      // 2026-11-12, REG-249.10).
                      width: 112,
                      sizeToOptions: true,
                      value: modifier,
                      items: SendModifier.values,
                      itemLabel: (m) => m.label,
                      onChanged: (m) =>
                          ref.read(sendModifierSettingProvider.notifier).set(m),
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                Divider(height: 1, color: context.appHairline),
                const SizedBox(height: AppSpacing.md),
                for (final (i, s) in shortcuts.indexed) ...[
                  if (i > 0) const SizedBox(height: AppSpacing.sm),
                  _Shortcut(
                    keys: s.keys,
                    action: s.action,
                    highlight: mobileSendKey && showModifier && i == 1,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A setting's label (and optional hint) with its control: side by side
/// where they fit, the control under the label on a narrow phone or at a
/// large text size, so neither clips.
class _SendKeyRow extends StatelessWidget {
  const _SendKeyRow({
    required this.label,
    required this.control,
    this.hint,
    this.controlNamed = false,
  });

  final String label;
  final String? hint;
  final Widget control;

  /// The control announces [label] as its own name, so the visible label
  /// stays out of semantics instead of being read twice.
  final bool controlNamed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(
          excluding: controlNamed,
          child: Text(label, style: theme.textTheme.titleSmall),
        ),
        if (hint != null) ...[
          const SizedBox(height: 2),
          Text(
            hint!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth >= 420
          ? Row(
              children: [
                Expanded(child: text),
                const SizedBox(width: AppSpacing.md),
                control,
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                text,
                const SizedBox(height: AppSpacing.sm),
                control,
              ],
            ),
    );
  }
}

/// One shortcut as it will work: its keys as key caps, then what it does.
class _Shortcut extends StatelessWidget {
  const _Shortcut({
    required this.keys,
    required this.action,
    this.highlight = false,
  });

  final List<String> keys;
  final String action;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (i, key) in keys.indexed) ...[
          if (i > 0)
            Text(
              '+',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          _KeyCap(label: key),
        ],
        Icon(
          Icons.arrow_forward,
          size: 14,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        if (highlight)
          QuietNotice(text: action, icon: AppIcons.connectedKeyboard)
        else
          Text(action, style: theme.textTheme.bodyMedium),
      ],
    );
  }
}

/// A key name drawn as a small keyboard key.
class _KeyCap extends StatelessWidget {
  const _KeyCap({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: context.appHairline),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        child: Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
