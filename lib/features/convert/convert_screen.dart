import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/fuzzy.dart';
import '../../l10n/app_localizations.dart';
import '../../services/convert/fx_client.dart' show FxSource;
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/compact_tab.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/fold_out_state_hint.dart';
import '../../ui/widgets/reduced_motion.dart';
import '../../ui/widgets/search_box.dart';
import '../../ui/widgets/sources_section.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/whole_words_text.dart';
import '../tools/tool_hub_return.dart';
import '../weather/tool_error_view.dart';
import 'convert_controller.dart';
import 'currency_identity.dart';
import 'currency_picker.dart';
import 'fx_history_controller.dart';
import 'rate_sparkline.dart';
import 'regional_amount.dart';
import 'unit_convert.dart';

/// Currency + unit converter. Currency uses source-dated daily reference rates;
/// unit conversions are computed locally (deterministic, offline).
class ConvertScreen extends ConsumerStatefulWidget {
  const ConvertScreen({super.key});

  @override
  ConsumerState<ConvertScreen> createState() => _ConvertScreenState();
}

class _ConvertScreenState extends ConsumerState<ConvertScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);

  @override
  void dispose() {
    // Rate and history fetches belong to their controllers and keep
    // running when a Convert page pushed over the Tools hub is left.
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: toolBackLeading(context),
        title: Text(l10n.convertTitle),
        bottom: TabBar(
          controller: _tabs,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          // 38 px at the default text, growing with it (DESIGN.md).
          tabs: compactTabs(
            context,
            height: 38,
            labels: [l10n.convertCurrencyTab, l10n.convertUnitsTab],
          ),
        ),
      ),
      // Clear of a side system bar or cutout, as the top bar (XC-51).
      body: SafeArea(
        top: false,
        bottom: false,
        child: TabBarView(
          controller: _tabs,
          children: const [_CurrencyTab(), _UnitsTab()],
        ),
      ),
    );
  }
}

// ---- Currency --------------------------------------------------------------

class _CurrencyTab extends ConsumerStatefulWidget {
  const _CurrencyTab();
  @override
  ConsumerState<_CurrencyTab> createState() => _CurrencyTabState();
}

class _CurrencyTabState extends ConsumerState<_CurrencyTab> {
  final _amount = TextEditingController(text: '1');
  String _from = 'USD';
  String _to = 'EUR';
  bool _seeded = false;
  bool _historyExpanded = false;

  /// Rate history's range as last chosen, kept here as whether it is open
  /// is: the card is made again whenever an error over the rate comes or
  /// goes, and leaves with a rate that has none, open or folded (TOOLS-48
  /// line 7).
  FxRange _historyRange = FxRange.month;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  /// Applies persisted prefs the first time they've loaded. If the controller
  /// already holds a rate for this pair (e.g. returning to the tab), loaded
  /// or kept offline under an error, recompute locally instead of re-fetching
  /// so the loading marquee doesn't reappear and a kept rate keeps its error
  /// and Retry: only Retry, Refresh exchange rate or another currency asks
  /// the network (TOOLS-48 line 2 A, TOOLS-50 line 1).
  void _seed(ConvertPrefs p) {
    if (_seeded || !p.loaded || !mounted) return;
    _seeded = true;
    setState(() {
      _from = p.curFrom;
      _to = p.curTo;
      _amount.text = p.curAmount;
    });
    if (!ref.read(currencyControllerProvider).holdsRateFor(_from, _to)) {
      _run();
      return;
    }
    final ctl = ref.read(currencyControllerProvider.notifier);
    if (_amt != null) {
      ctl.recompute(amount: _amt!, from: _from, to: _to);
    } else if (!_keptOffline) {
      // As for an emptied amount: a kept rate stays for the next figure.
      ctl.clear();
    }
  }

  double? get _amt => parseRegionalAmount(_amount.text);

  void _persist() => ref
      .read(convertPrefsProvider.notifier)
      .update(
        (p) => p.copyWith(
          curFrom: _from,
          curTo: _to,
          curAmount: _amount.text.trim(),
        ),
      );

  /// Fetches the rate for the current pair (network unless cached). [force]
  /// bypasses the cache — used by the refresh button.
  void _run({bool force = false}) {
    setState(() {});
    final amount = _amt;
    if (amount == null) {
      ref.read(currencyControllerProvider.notifier).clear();
      return;
    }
    ref
        .read(currencyControllerProvider.notifier)
        .convert(amount: amount, from: _from, to: _to, force: force);
  }

  /// Whether the rate shown is one kept for offline use under an error: a new
  /// amount converts with it at once, and the error and Retry stay where
  /// they are; only Retry, Refresh exchange rate or another currency asks the
  /// network again (owner, 2026-11-25, TOOLS-48 line 2 A).
  bool get _keptOffline {
    final st = ref.read(currencyControllerProvider);
    return st.phase == FxPhase.error && st.holdsRateFor(_from, _to);
  }

  /// Live recompute as the user types — instant when the rate is already
  /// loaded or kept offline; otherwise fetches it.
  void _onAmountChanged() {
    setState(() {});
    _persist();
    final ctl = ref.read(currencyControllerProvider.notifier);
    if (_amt == null) {
      // A kept rate stays for the next figure; the card shows none meanwhile.
      if (!_keptOffline) ctl.clear();
      return;
    }
    if (ref.read(currencyControllerProvider).holdsRateFor(_from, _to)) {
      ctl.recompute(amount: _amt!, from: _from, to: _to);
    } else {
      _run();
    }
  }

  void _swap() {
    setState(() {
      final tmp = _from;
      _from = _to;
      _to = tmp;
    });
    _persist();
    _run();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(currencyControllerProvider);
    // Seed from persisted prefs once they've loaded. Both paths defer the seed
    // out of the build phase (it mutates the FX provider, which is illegal
    // during build).
    ref.listen(convertPrefsProvider, (_, p) => _seed(p));
    final prefs = ref.read(convertPrefsProvider);
    if (!_seeded && prefs.loaded) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _seed(prefs));
    }

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        TextField(
          controller: _amount,
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.w600, color: context.appInk),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            RegionalAmountFormatter(),
            LengthLimitingTextInputFormatter(15),
          ],
          decoration: InputDecoration(labelText: l10n.convertAmount),
          onChanged: (_) => _onAmountChanged(),
          // Over a kept rate the figure is already converted.
          onSubmitted: (_) {
            if (!_keptOffline) _run();
          },
          contextMenuBuilder: appTextContextMenu,
        ),
        const SizedBox(height: AppSpacing.md),
        _FromSwapTo(
          // The trigger with the wider code decides, so both fields keep
          // their whole ISO codes.
          fieldWidth: math.max(
            _CurrencyField.requiredWidth(context, _from),
            _CurrencyField.requiredWidth(context, _to),
          ),
          from: _CurrencyField(
            label: l10n.convertFrom,
            value: _from,
            onChanged: (v) {
              setState(() => _from = v);
              _persist();
              _run();
            },
          ),
          swap: IconButton(
            constraints: const BoxConstraints.tightFor(
              width: kIconButtonHighlight,
              height: kIconButtonHighlight,
            ),
            onPressed: _swap,
            icon: const RotatedBox(
              quarterTurns: 1,
              child: Icon(Icons.swap_calls),
            ),
            tooltip: l10n.convertSwap,
          ),
          to: _CurrencyField(
            label: l10n.convertTo,
            value: _to,
            onChanged: (v) {
              setState(() => _to = v);
              _persist();
              _run();
            },
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        // Always show the result card; overlay a flags-marquee loader while a
        // rate is being fetched (no card flicker).
        if (state.phase == FxPhase.error)
          ToolErrorView(
            message: state.error ?? l10n.convertErrorTitle,
            onRetry: () => _run(force: true),
          ),
        if (state.phase != FxPhase.error || state.result != null)
          _FxResultCard(
            result: _amt == null ? null : state.result,
            from: _from,
            to: _to,
            loading: state.phase == FxPhase.working,
            onRefresh: () => _run(force: true),
          ),
        // Foldable rate-history chart (only for pairs the FX history API covers).
        if (state.phase != FxPhase.error || state.result != null) ...[
          const SizedBox(height: AppSpacing.sm),
          _RateHistoryCard(
            from: _from,
            to: _to,
            expanded: _historyExpanded,
            onExpansionChanged: (value) =>
                setState(() => _historyExpanded = value),
            range: _historyRange,
            onRangeChanged: (value) => setState(() => _historyRange = value),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        _CurrencySources(
          result: _amt == null ? null : state.result,
          from: _from,
          to: _to,
          historyVisible:
              _historyExpanded &&
              (state.phase != FxPhase.error || state.result != null),
        ),
      ],
    );
  }
}

class _CurrencySources extends ConsumerWidget {
  const _CurrencySources({
    required this.result,
    required this.from,
    required this.to,
    required this.historyVisible,
  });
  final FxResult? result;
  final String from;
  final String to;
  final bool historyVisible;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(fxHistoryControllerProvider);
    final l10n = AppLocalizations.of(context);
    final r = result;
    return SourcesSection(
      sources: [
        if (r != null && r.from == from && r.to == to && r.source != null)
          SourceAttribution(
            title: r.source == FxSource.exchangeRateApi
                ? l10n.convertRatesByExchangeRateApi
                : 'Frankfurter',
            url: r.source == FxSource.exchangeRateApi
                ? 'https://www.exchangerate-api.com'
                : 'https://frankfurter.dev',
            contribution: SourceContribution.spotRate,
            dataset: switch (r.source!) {
              FxSource.frankfurter => 'v1 · ECB',
              FxSource.frankfurterV2 => 'v2',
              FxSource.exchangeRateApi => null,
            },
            date: r.asOf,
          ),
        if (historyVisible &&
            history.phase == FxHistoryPhase.done &&
            history.from == from &&
            history.to == to &&
            history.points.isNotEmpty)
          SourceAttribution(
            title: 'Frankfurter',
            url: 'https://frankfurter.dev',
            contribution: SourceContribution.rateHistory,
            dataset: 'v2',
            date: history.points.first.date.toIso8601String().split('T').first,
            endDate: history.points.last.date
                .toIso8601String()
                .split('T')
                .first,
          ),
      ],
    );
  }
}

/// A collapsible "Rate history" card (scribe-style fold). Expanding it loads a
/// hand-rolled sparkline for the current pair; a Last week/month/year switch
/// slices the pair's cached full-year series, so it fetches nothing once the
/// pair has loaded. The series is cached per pair for the local day. Pairs
/// the FX history API doesn't cover show an "unavailable" note.
class _RateHistoryCard extends ConsumerStatefulWidget {
  const _RateHistoryCard({
    required this.from,
    required this.to,
    required this.expanded,
    required this.onExpansionChanged,
    required this.range,
    required this.onRangeChanged,
  });
  final String from;
  final String to;
  final bool expanded;
  final ValueChanged<bool> onExpansionChanged;

  /// The range last chosen, kept by the Currency tab, so a card made again,
  /// open or folded, goes on from it (TOOLS-47 line 1, TOOLS-48 line 7).
  final FxRange range;
  final ValueChanged<FxRange> onRangeChanged;

  @override
  ConsumerState<_RateHistoryCard> createState() => _RateHistoryCardState();
}

class _RateHistoryCardState extends ConsumerState<_RateHistoryCard> {
  /// A load for this pair starts after this frame: until then the card
  /// shows the loader, as it does once the load has started.
  bool _loadPending = false;

  /// Loads the pair over [range], by default the one last chosen.
  void _load([FxRange? range]) => ref
      .read(fxHistoryControllerProvider.notifier)
      .load(widget.from, widget.to, range ?? widget.range);

  /// Loads after this frame: the load sets the history's state, and a
  /// provider must not be modified while the widget tree is building (Swap
  /// with the card open showed an error in debug builds).
  void _loadAfterFrame() {
    _loadPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _loadPending = false);
      _load();
    });
  }

  @override
  void initState() {
    super.initState();
    // Made again while open (it leaves while the rate has an error, and an
    // error coming or going moves the rows): the history may be another
    // pair's, picked since.
    final history = ref.read(fxHistoryControllerProvider);
    if (widget.expanded &&
        (history.from != widget.from || history.to != widget.to)) {
      _loadAfterFrame();
    }
  }

  @override
  void didUpdateWidget(_RateHistoryCard old) {
    super.didUpdateWidget(old);
    // Pair changed while open → reload for the new pair.
    if (widget.expanded && (old.from != widget.from || old.to != widget.to)) {
      _loadAfterFrame();
    }
  }

  void _toggle() {
    final expanded = !widget.expanded;
    widget.onExpansionChanged(expanded);
    if (expanded) _load();
  }

  /// Shows [r], unless the chart shows it already: the history's range,
  /// or, while it loads, the one asked for.
  void _setRange(FxRange r) {
    final shown = ref.read(fxHistoryControllerProvider).range ?? widget.range;
    if (r == shown) return;
    widget.onRangeChanged(r);
    _load(r);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return Material(
      color: context.appSurface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: context.appHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A button with its expanded state, said as Collapsed / Expanded on
          // every Android version and spoken anew after a tap, as an
          // ExpansionTile is (owner, 2026-11-13, SET-35.1). Its own node, so
          // the open card's chart and Retry stay outside the header's button.
          FoldOutStateAnnouncer(
            expanded: widget.expanded,
            child: Semantics(
              container: true,
              button: true,
              expanded: widget.expanded,
              hint: foldOutStateHint(context, expanded: widget.expanded),
              child: InkWell(
                onTap: _toggle,
                // At least 48 px with the row centred, as Web access's
                // fold-out headers; larger text still grows it (owner,
                // 2026-11-14, TOOLS-40.1 A).
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    heightFactor: 1,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.md,
                        AppSpacing.sm,
                        AppSpacing.md,
                        AppSpacing.sm,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            widget.expanded
                                ? Icons.expand_less
                                : Icons.expand_more,
                            size: 20,
                            color: context.appSecondaryText,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          // The title and the pair on one baseline, the
                          // arrow centred: 汇率历史's taller Chinese line
                          // put it 1.7 px under USD→EUR (owner, 2026-11-14).
                          Expanded(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: [
                                Expanded(
                                  child: Text(
                                    l10n.convertRateHistory,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Text(
                                  '${widget.from}→${widget.to}',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: context.appSecondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (widget.expanded) ...[
            Divider(height: 1, color: context.appHairline),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: _body(theme, l10n),
            ),
          ],
        ],
      ),
    );
  }

  Widget _body(ThemeData theme, AppLocalizations l10n) {
    final history = ref.watch(fxHistoryControllerProvider);
    final state = _loadPending
        ? const FxHistoryState(phase: FxHistoryPhase.loading)
        : history;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.phase == FxHistoryPhase.done) ...[
          SegmentedButton<FxRange>(
            segments: [
              for (final r in FxRange.values)
                ButtonSegment(
                  value: r,
                  label: Text(r.label(l10n)),
                  enabled: state.availableRanges.contains(r),
                ),
            ],
            selected: {state.range!},
            showSelectedIcon: false,
            onSelectionChanged: (s) => _setRange(s.first),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            l10n.convertAsOf(
              state.points.last.date.toIso8601String().split('T').first,
            ),
            style: TextStyle(
              fontSize: AppTypography.scaled(context, 0.9),
              color: context.appSecondaryText,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        switch (state.phase) {
          FxHistoryPhase.idle => Center(
            child: TextButton(onPressed: _load, child: Text(l10n.actionRetry)),
          ),
          FxHistoryPhase.error => SharedErrorPanel(
            error: state.error!,
            onRetry: _load,
            errorContext: ErrorContext.tool,
          ),
          FxHistoryPhase.loading => Semantics(
            label: l10n.commonLoading,
            child: SizedBox(
              height: 220,
              // Reuse the SAME loader as the rate lookup (flags marquee).
              child: Center(
                child: _FlagsMarquee(from: widget.from, to: widget.to),
              ),
            ),
          ),
          // The chart keeps room right of its last point for the last date,
          // so it ends at the card's content padding (RateSparkline).
          FxHistoryPhase.done => RateSparkline(
            points: state.points,
            range: state.range,
          ),
          FxHistoryPhase.unsupported => SizedBox(
            height: 80,
            child: Center(
              // Centred lines once it wraps (owner, 2026-11-11, XC-49).
              child: Text(
                l10n.convertHistoryUnavailable,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        },
      ],
    );
  }
}

/// Compact identity/code trigger; both entry points use the same currency sheet.
class _CurrencyField extends StatelessWidget {
  const _CurrencyField({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final String value;
  final ValueChanged<String> onChanged;

  /// The width a field needs to show [code] and its identity whole.
  static double requiredWidth(BuildContext context, String code) =>
      _PickerField.requiredWidth(
        context,
        20 + AppSpacing.xs + _PickerField.labelWidth(context, code),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return _PickerField<String>(
      label: label,
      sheetTitle: l10n.convertCurrencyTab,
      value: value,
      triggerLabel: value,
      onChanged: onChanged,
      trigger: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CurrencyIdentity(value, size: 20),
          const SizedBox(width: AppSpacing.xs),
          Text(value, style: _PickerField.labelStyle(context)),
        ],
      ),
      sheetBuilder: (_) => CurrencyPicker(value: value),
    );
  }
}

/// From, Swap and To on one row, or one under another when two fields
/// [fieldWidth] wide don't fit beside the 48 px Swap, so the triggers keep
/// their whole codes and symbols at large text rather than clip or shrink
/// them (TOOLS-29 for currencies, TOOLS-36 for units).
class _FromSwapTo extends StatelessWidget {
  const _FromSwapTo({
    required this.fieldWidth,
    required this.from,
    required this.swap,
    required this.to,
  });

  /// The width the wider of the two fields needs ([_PickerField.requiredWidth]).
  final double fieldWidth;
  final Widget from;
  final Widget swap;
  final Widget to;

  @override
  Widget build(BuildContext context) {
    final swap = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: this.swap,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 2 * fieldWidth + 48 + 20) {
          return Row(
            children: [
              Expanded(child: from),
              swap,
              Expanded(child: to),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            from,
            const SizedBox(height: AppSpacing.sm),
            Center(child: swap),
            const SizedBox(height: AppSpacing.sm),
            to,
          ],
        );
      },
    );
  }
}

/// A generic pill-style dropdown field used by all Convert selectors (currency,
/// unit, category) so they look identical. The trigger shows [triggerLabel];
/// tapping opens a picker sheet of [options] rendered via [optionLabel].
class _PickerField<T> extends StatelessWidget {
  const _PickerField({
    required this.label,
    required this.sheetTitle,
    required this.value,
    required this.triggerLabel,
    this.options = const [],
    this.optionLabel,
    required this.onChanged,
    this.trigger,
    this.sheetBuilder,
    this.searchTerms,
    this.searchEmptyText,
  }) : assert(sheetBuilder != null || optionLabel != null);

  final String label;
  final String sheetTitle;
  final T value;
  final String triggerLabel;
  final List<T> options;
  final String Function(T)? optionLabel;
  final ValueChanged<T> onChanged;

  final Widget? trigger;
  final WidgetBuilder? sheetBuilder;

  /// Strings an option can be found by. Non-null adds a search field to the
  /// sheet, the app's search box; [searchEmptyText] replaces the list when
  /// nothing matches.
  final List<String> Function(T)? searchTerms;
  final String? searchEmptyText;
  static InputDecoration decoration(BuildContext context, String label) =>
      InputDecoration(
        labelText: label,
        // Let the InkWell fill the box so its highlight follows the border.
        contentPadding: EdgeInsets.zero,
      ).applyDefaults(Theme.of(context).inputDecorationTheme);

  /// The trigger's text: the picked option's name, symbol or code.
  static TextStyle labelStyle(BuildContext context) => Theme.of(context)
      .textTheme
      .bodyMedium!
      .copyWith(fontWeight: FontWeight.w600, color: context.appInk);

  /// [label]'s width in [labelStyle] at the current text scale.
  static double labelWidth(BuildContext context, String label) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: labelStyle(context)),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  /// The width a field needs to show a trigger [content] wide whole: the
  /// trigger's insets, its arrow and the box balancing it, and the
  /// decorator's content padding and outline gap.
  static double requiredWidth(BuildContext context, double content) {
    final theme = Theme.of(context);
    final decoration = _PickerField.decoration(context, '');
    final border = decoration.enabledBorder ?? decoration.border;
    // Material 3's decorator reserves the outline's gapPadding on BOTH
    // sides, in addition to its content padding and the trigger's insets.
    final inputGap = theme.useMaterial3 && border is OutlineInputBorder
        ? border.gapPadding
        : 0.0;
    final insets = decoration.contentPadding!
        .resolve(Directionality.of(context))
        .horizontal;
    return content + 2 * 24 + 2 * AppSpacing.sm + insets + 2 * inputGap;
  }

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: decoration(context, label),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          onTap: () async {
            final selected = await showAppPickerSheet<T>(
              context: context,
              builder:
                  sheetBuilder ??
                  (context) => _PickerSheet<T>(
                    title: sheetTitle,
                    value: value,
                    options: options,
                    optionLabel: optionLabel!,
                    searchTerms: searchTerms,
                    searchEmptyText: searchEmptyText,
                  ),
            );
            if (context.mounted && selected != null && selected != value) {
              onChanged(selected);
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: 10,
            ),
            child: Row(
              children: [
                // Balance the right-side arrow so the label stays visually
                // centered in the box.
                const SizedBox(width: 24),
                Expanded(
                  child: trigger == null
                      ? Text(
                          triggerLabel,
                          style: labelStyle(context),
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        )
                      : Center(child: trigger),
                ),
                Icon(Icons.arrow_drop_down, color: context.appSecondaryText),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Scrollable option chooser for [_PickerField]. Content width matches the
/// model-picker panel (max 520) so all pickers read consistently. With
/// [searchTerms] it gains the model picker's search field, ranking options by
/// their best fuzzy match.
class _PickerSheet<T> extends StatefulWidget {
  const _PickerSheet({
    required this.title,
    required this.value,
    required this.options,
    required this.optionLabel,
    this.searchTerms,
    this.searchEmptyText,
  });

  final String title;
  final T value;
  final List<T> options;
  final String Function(T) optionLabel;
  final List<String> Function(T)? searchTerms;
  final String? searchEmptyText;

  @override
  State<_PickerSheet<T>> createState() => _PickerSheetState<T>();
}

class _PickerSheetState<T> extends State<_PickerSheet<T>> {
  String _query = '';

  List<T> _visible() {
    final terms = widget.searchTerms;
    final q = _query.trim();
    if (terms == null || q.isEmpty) return widget.options;
    final scored = <(int, int, T)>[];
    for (final (i, o) in widget.options.indexed) {
      int? best;
      for (final t in terms(o)) {
        final s = fuzzyScore(q, t);
        if (s != null && (best == null || s > best)) best = s;
      }
      if (best != null) scored.add((best, i, o));
    }
    // Best match first; ties keep the options' A→Z order.
    scored.sort((a, b) {
      final byScore = b.$1.compareTo(a.$1);
      return byScore != 0 ? byScore : a.$2.compareTo(b.$2);
    });
    return [for (final e in scored) e.$3];
  }

  Widget _tile(BuildContext context, T o) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return ListTile(
      selected: o == widget.value,
      trailing: o == widget.value
          ? Icon(AppIcons.statusCheck, color: cs.primary)
          : null,
      // The tick alone marks the choice, as in the agent, model and voice
      // pickers and Call's Language and Level tabs (REG-232, XC-41.13,
      // XC-41.19, XC-45.4): the name keeps the rows' colour, where `selected`
      // alone would draw it in the primary blue. `selected` still tells screen
      // readers.
      title: Text(
        widget.optionLabel(o),
        style: TextStyle(
          color: theme.listTileTheme.titleTextStyle?.color ?? cs.onSurface,
        ),
      ),
      onTap: () => Navigator.of(context).pop(o),
    );
  }

  @override
  Widget build(BuildContext context) {
    // One shape with or without search: a fixed title (and search box) over a
    // list that fills the sheet. Without search the title used to sit inside
    // the list, so it scrolled away with the rows.
    final visible = _visible();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPickerHeader(title: widget.title),
        if (widget.searchTerms != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: SearchBox(onChanged: (v) => setState(() => _query = v)),
          ),
        Expanded(
          child: visible.isEmpty
              ? Center(child: Text(widget.searchEmptyText ?? ''))
              : ListView(
                  // With no Search, the first row 16 px under the title, as
                  // a screen's first content under its top bar (owner,
                  // 2026-11-25, XC-70.1 A); the bare title keeps 8.
                  padding: EdgeInsets.only(
                    top: widget.searchTerms == null ? AppSpacing.sm : 0,
                  ),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  children: [for (final o in visible) _tile(context, o)],
                ),
        ),
      ],
    );
  }
}

class _FxResultCard extends StatelessWidget {
  const _FxResultCard({
    required this.result,
    required this.from,
    required this.to,
    required this.loading,
    required this.onRefresh,
  });
  final FxResult? result;
  final String from;
  final String to;
  final bool loading;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final r = result;
    return Container(
      // Keep a stable minimum across states, but let scaled or wrapped text
      // grow the card instead of clipping the value and source attribution.
      constraints: const BoxConstraints(minHeight: 172),
      decoration: BoxDecoration(
        color: context.appSurfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.appHairline),
      ),
      // Copy and Refresh rate are hidden while the rate loads; the handoff
      // gives the keyboard focus back to the one that had it.
      child: StopFocusHandoff(
        child: Stack(
          children: [
            // Padded content: last known result (dimmed while loading).
            ExcludeSemantics(
              excluding: loading,
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Opacity(
                  opacity: loading ? 0.25 : 1,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    heightFactor: 1,
                    child: r == null
                        ? _placeholder(context)
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Copy's icon starts 46.5 px from the card's inner
                              // end, inside the text's 24 px padding: this line
                              // ends another 24 px earlier, clear of it, so at
                              // large text its "=" takes a line of its own
                              // (TOOLS-38.9).
                              Padding(
                                padding: const EdgeInsets.only(
                                  right: AppSpacing.lg,
                                ),
                                child: Text(
                                  '${regionalFigure(UnitConverter.format(r.amount))} ${r.from} =',
                                  style: TextStyle(
                                    color: context.appSecondaryText,
                                  ),
                                ),
                              ),
                              const SizedBox(height: AppSpacing.xs),
                              // The number stays on one line, drawn smaller only
                              // where it is wider than the card (TOOLS-38.13).
                              WholeWordsText(
                                '${regionalFigure(UnitConverter.format(r.converted))} ${r.to}',
                                style: TextStyle(
                                  fontSize: AppTypography.scaled(context, 2.3),
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: AppSpacing.sm),
                              Text(
                                '1 ${r.from} = ${regionalFigure(UnitConverter.format(r.rate))} ${r.to}',
                                style: TextStyle(
                                  color: context.appSecondaryText,
                                ),
                              ),
                              Text(
                                r.asOf != null
                                    ? AppLocalizations.of(
                                        context,
                                      ).convertAsOf(r.asOf!)
                                    : ' ',
                                style: TextStyle(
                                  fontSize: AppTypography.scaled(context, 0.9),
                                  color: context.appSecondaryText,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ),
            // Loading: flags marquee centered in the card; refresh hidden.
            if (loading)
              Positioned.fill(
                child: Center(
                  child: Semantics(
                    label: AppLocalizations.of(context).commonLoading,
                    child: _FlagsMarquee(from: from, to: to),
                  ),
                ),
              ),
            // Copy, at the card's top end; hidden while loading.
            if (!loading && r != null)
              Positioned(
                right: 15,
                top: 15,
                child: CopyButton(
                  text:
                      '${regionalFigure(UnitConverter.format(r.converted))} ${r.to}',
                ),
              ),
            // Refresh, at the bottom end, hidden while loading: Positioned 15 px
            // in, its padded 48 px target puts the 28 px circle 25 px from the
            // card's border and the icon 29 px.
            if (!loading && r != null)
              Positioned(
                right: 15,
                bottom: 15,
                child: IconButton(
                  onPressed: onRefresh,
                  tooltip: AppLocalizations.of(context).convertRefreshRate,
                  visualDensity: VisualDensity.standard,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  icon: Icon(Icons.refresh, size: 20, color: context.appAccent),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _placeholder(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('1 $from =', style: TextStyle(color: context.appSecondaryText)),
      const SizedBox(height: AppSpacing.xs),
      Text(
        '—',
        // Placeholder for the figure above; it follows the same scale so the
        // card does not change height when a rate arrives.
        style: TextStyle(
          fontSize: AppTypography.scaled(context, 2.3),
          fontWeight: FontWeight.w700,
        ),
      ),
    ],
  );
}

class _FlagsMarquee extends StatefulWidget {
  const _FlagsMarquee({required this.from, required this.to});
  final String from;
  final String to;

  @override
  State<_FlagsMarquee> createState() => _FlagsMarqueeState();
}

class _FlagsMarqueeState extends State<_FlagsMarquee>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        ReducedMotionLoop {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );

  /// While the system asks for less motion the flags stand still at 0, the
  /// second in the middle, its neighbours faded (XC-70.16 A).
  @override
  AnimationController get loop => _c;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A small pool of flags; the window is sized so ~3 are visible at once as
    // they scroll right→left. The pool is DEDUPLICATED (order-preserving) so no
    // flag repeats — otherwise the from/to flags overlapping the fixed set
    // (e.g. GBP→JPY) put two identical flags in the loop, which can end up
    // adjacent as the marquee cycles. We also guard the wrap seam so the last
    // flag differs from the first (the loop joins them).
    final flags = _flagPool();

    const slot = 40.0; // horizontal distance between flags
    const visible = 3; // flags on screen at once
    const width = slot * visible; // 120

    return SizedBox(
      height: 28,
      width: width,
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final total = flags.length * slot;
            return Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                for (var i = 0; i < flags.length; i++)
                  _flagAt(i, slot, total, width, flags[i]),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Keep distinct asset/union identities while deduplicating shared flags.
  List<String> _flagPool() {
    final seen = <String>{};
    return [
      for (final code in [widget.from, widget.to, 'GBP', 'JPY', 'EUR', 'CNY'])
        if (seen.add(CurrencyIdentity.identityKey(code))) code,
    ];
  }

  Widget _flagAt(int i, double slot, double total, double width, String flag) {
    // All flags scroll left together and wrap around, so a steady ~3 are on
    // screen. Position = base slot minus the shared scroll offset, wrapped.
    final scroll = _c.value * total;
    var x = (i * slot - scroll) % total;
    if (x < 0) x += total;
    // Map [0,total) so flags travel from just off the right edge to off-left.
    x -= slot; // let one sit just off the left before wrapping
    // Fade near both edges of the visible window.
    final centerDist = ((x + slot / 2) - width / 2).abs() / (width / 2);
    final opacity = (1 - centerDist).clamp(0.0, 1.0);
    return Positioned(
      left: x,
      top: 2,
      child: Opacity(
        opacity: opacity,
        child: CurrencyIdentity(flag, size: AppTypography.fixedDisplay(20)),
      ),
    );
  }
}

// ---- Units (offline) -------------------------------------------------------

class _UnitsTab extends ConsumerStatefulWidget {
  const _UnitsTab();
  @override
  ConsumerState<_UnitsTab> createState() => _UnitsTabState();
}

class _UnitsTabState extends ConsumerState<_UnitsTab> {
  final _amount = TextEditingController(text: '1');
  UnitCategory _category = UnitCategory.length;
  late Unit _from = UnitConverter.unitsFor(_category).first;
  late Unit _to = UnitConverter.unitsFor(_category)[2];
  bool _seeded = false;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  /// Applies persisted unit prefs the first time they've loaded.
  void _seed(ConvertPrefs p) {
    if (_seeded || !p.loaded || !mounted) return;
    _seeded = true;
    final cat = UnitCategory.values.firstWhere(
      (c) => c.name == p.unitCategory,
      orElse: () => UnitCategory.length,
    );
    final list = UnitConverter.unitsFor(cat);
    Unit byId(String id, Unit fallback) =>
        list.firstWhere((u) => u.id == id, orElse: () => fallback);
    setState(() {
      _category = cat;
      _from = p.unitFrom.isEmpty ? list.first : byId(p.unitFrom, list.first);
      _to = p.unitTo.isEmpty
          ? (list.length > 2 ? list[2] : list.last)
          : byId(p.unitTo, list.last);
      _amount.text = p.unitAmount;
    });
  }

  void _persist() => ref
      .read(convertPrefsProvider.notifier)
      .update(
        (p) => p.copyWith(
          unitCategory: _category.name,
          unitFrom: _from.id,
          unitTo: _to.id,
          unitAmount: _amount.text.trim(),
        ),
      );

  void _setCategory(UnitCategory c) {
    setState(() {
      _category = c;
      final list = UnitConverter.unitsFor(c);
      _from = list.first;
      _to = list.length > 1 ? list[1] : list.first;
    });
    _persist();
  }

  @override
  Widget build(BuildContext context) {
    // Seed from persisted prefs once they've loaded (deferred out of build so
    // the setState/local mutation doesn't run during the build phase).
    ref.listen(convertPrefsProvider, (_, p) => _seed(p));
    final prefs = ref.read(convertPrefsProvider);
    if (!_seeded && prefs.loaded) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _seed(prefs));
    }

    final amt = parseRegionalAmount(_amount.text);
    final result = amt == null
        ? null
        : UnitConverter.convert(amt, _category, _from, _to);
    final units = UnitConverter.unitsFor(_category);
    final l10n = AppLocalizations.of(context);
    final figureStyle = TextStyle(
      fontSize: AppTypography.scaled(context, 2.3),
      fontWeight: FontWeight.w700,
    );

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        _PickerField<UnitCategory>(
          label: l10n.convertCategory,
          sheetTitle: l10n.convertCategory,
          value: _category,
          triggerLabel: _category.labelLocal(l10n),
          options: UnitCategory.values,
          optionLabel: (c) => c.labelLocal(l10n),
          onChanged: _setCategory,
        ),
        const SizedBox(height: AppSpacing.md),
        TextField(
          controller: _amount,
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.w600, color: context.appInk),
          keyboardType: const TextInputType.numberWithOptions(
            decimal: true,
            signed: true,
          ),
          inputFormatters: [
            RegionalAmountFormatter(signed: true),
            LengthLimitingTextInputFormatter(15),
          ],
          decoration: InputDecoration(labelText: l10n.convertAmount),
          onChanged: (_) {
            setState(() {});
            _persist();
          },
          contextMenuBuilder: appTextContextMenu,
        ),
        const SizedBox(height: AppSpacing.md),
        _FromSwapTo(
          fieldWidth: math.max(
            _UnitField.requiredWidth(context, _from),
            _UnitField.requiredWidth(context, _to),
          ),
          from: _UnitField(
            label: l10n.convertFrom,
            value: _from,
            units: units,
            onChanged: (u) {
              setState(() => _from = u);
              _persist();
            },
          ),
          swap: IconButton(
            onPressed: () {
              setState(() {
                final tmp = _from;
                _from = _to;
                _to = tmp;
              });
              _persist();
            },
            icon: const RotatedBox(
              quarterTurns: 1,
              child: Icon(Icons.swap_calls),
            ),
            tooltip: l10n.convertSwap,
          ),
          to: _UnitField(
            label: l10n.convertTo,
            value: _to,
            units: units,
            onChanged: (u) {
              setState(() => _to = u);
              _persist();
            },
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        // Laid out as the currency card (_FxResultCard): Copy 15 px from the
        // card's edge, and with no amount the first line and a dash at the
        // figure's size, so the card keeps its height while typing (owner,
        // 2026-11-12, TOOLS-39.2, TOOLS-39.3).
        Container(
          decoration: BoxDecoration(
            color: context.appSurfaceSecondary,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: context.appHairline),
          ),
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Ends where the currency card's first line does, before
                    // Copy's icon (TOOLS-38.9).
                    Padding(
                      padding: const EdgeInsets.only(right: AppSpacing.lg),
                      child: Text(
                        result == null
                            ? '${_from.symbol} ='
                            : '${regionalFigure(UnitConverter.format(amt!))} ${_from.symbol} =',
                        style: TextStyle(color: context.appSecondaryText),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    // As the currency card's figure (TOOLS-38.13).
                    if (result == null)
                      Text('—', style: figureStyle)
                    else
                      WholeWordsText(
                        '${regionalFigure(UnitConverter.format(result))} ${_to.symbol}',
                        style: figureStyle,
                      ),
                  ],
                ),
              ),
              if (result != null)
                Positioned(
                  top: 15,
                  right: 15,
                  child: CopyButton(
                    text:
                        '${regionalFigure(UnitConverter.format(result))} ${_to.symbol}',
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _UnitField extends StatelessWidget {
  const _UnitField({
    required this.label,
    required this.value,
    required this.units,
    required this.onChanged,
  });
  final String label;
  final Unit value;
  final List<Unit> units;
  final ValueChanged<Unit> onChanged;

  /// The width a field needs to show [unit]'s symbol whole.
  static double requiredWidth(BuildContext context, Unit unit) =>
      _PickerField.requiredWidth(
        context,
        _PickerField.labelWidth(context, unit.symbol),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return _PickerField<String>(
      label: label,
      sheetTitle: l10n.convertUnit,
      value: value.id,
      triggerLabel: value.symbol,
      options: [for (final u in units) u.id],
      optionLabel: (id) {
        final u = units.firstWhere((x) => x.id == id);
        return l10n.convertUnitChoice(u.nameLocal(l10n), u.symbol);
      },
      onChanged: (id) {
        for (final u in units) {
          if (u.id == id) {
            onChanged(u);
            break;
          }
        }
      },
    );
  }
}
