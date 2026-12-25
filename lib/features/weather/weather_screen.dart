import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reorderable_grid/reorderable_grid.dart';

import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../../services/weather/recent_city_retention.dart';
import '../../services/weather/weather_openmeteo.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/control_hit_target.dart';
import '../../ui/widgets/field_row_under_bar.dart';
import '../../ui/widgets/form_dialog.dart';
import '../../ui/widgets/pill_list_editor.dart';
import '../../ui/widgets/primary_action_button.dart';
import '../../ui/widgets/reaching_target.dart';
import '../../ui/widgets/recently_card.dart';
import '../../ui/widgets/reduced_motion.dart';
import '../../ui/widgets/reorderable_grid_items.dart';
import '../../ui/widgets/scroll_when_short.dart';
import '../../ui/widgets/search_box.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/whole_words_text.dart';
import '../tools/tool_hub_return.dart';
import 'tool_error_view.dart';
import 'weather_aqi_sheet.dart';
import 'weather_controller.dart';
import 'weather_labels.dart';
import 'weather_location.dart';
import 'weather_panel.dart';
import 'weather_settings.dart';

/// The Weather report tool: type a city or use a quick-pick to get an
/// Open-Meteo report. Device location is never read.
class WeatherScreen extends ConsumerStatefulWidget {
  const WeatherScreen({super.key});

  @override
  ConsumerState<WeatherScreen> createState() => _WeatherScreenState();
}

class _WeatherScreenState extends ConsumerState<WeatherScreen> {
  final _cityCtrl = TextEditingController();
  late final WeatherController _controller;

  /// Retry's target over a kept report, whose drawn button the line's layer
  /// holds ([_NoticeOverReport]).
  final _retryTarget = GlobalKey();

  @override
  void initState() {
    super.initState();
    _controller = ref.read(weatherControllerProvider.notifier);
    // When the field is cleared/emptied, return to the cities grid (idle).
    _cityCtrl.addListener(_onCityChanged);
    // Eagerly load the persisted WAQI token as soon as the tool opens so it's
    // resident in the session before any fetch — a cold-start report then uses
    // station-based AQI instead of falling back to Open-Meteo.
    ref.read(waqiTokenProvider.notifier).ready;
    // Restore the last-viewed city into the field (does not auto-fetch).
    Future.microtask(() async {
      final last = await ref.read(weatherLocationServiceProvider).lastCity();
      if (last != null && mounted && _cityCtrl.text.isEmpty) {
        _cityCtrl.text = last;
      }
    });
  }

  void _onCityChanged() {
    if (_cityCtrl.text.trim().isEmpty &&
        ref.read(weatherControllerProvider).phase != WeatherPhase.idle) {
      // Field emptied → drop the report/error and show the cities grid.
      ref.read(weatherControllerProvider.notifier).clear();
    }
  }

  @override
  void dispose() {
    // The fetch belongs to the controller and keeps running: leaving a
    // Weather page pushed over the Tools hub shows its report on return.
    _cityCtrl.removeListener(_onCityChanged);
    _cityCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetch(String city, {CityChip? chip}) async {
    final trimmed = city.trim();
    if (trimmed.isEmpty) return;
    _cityCtrl.text = trimmed;
    FocusScope.of(context).unfocus();
    unawaited(_saveCity(trimmed));
    await _controller.fetch(trimmed, chip: chip);
  }

  /// Picks a specific candidate from the ambiguity picker or a cached recent.
  Future<void> _pickCandidate(GeoCity place) async {
    _cityCtrl.text = place.name;
    FocusScope.of(context).unfocus();
    unawaited(_saveCity(place.name));
    final chip = ref.read(weatherControllerProvider).resolvingChip;
    if (chip != null) unawaited(_remember(chip, place));
    await _controller.fetchAt(place);
  }

  Future<void> _saveCity(String city) async {
    try {
      await ref.read(weatherLocationServiceProvider).saveCity(city);
    } catch (error, stack) {
      if (mounted) {
        final notice = describeErrorNotice(
          AppLocalizations.of(context),
          error,
          context: ErrorContext.tool,
        );
        Report.errorFrom(
          ref,
          'weather',
          notice.message,
          summary: notice.summary,
          error: error,
          stack: stack,
        );
      }
    }
  }

  Future<void> _remember(CityChip chip, GeoCity place) async {
    try {
      await ref.read(savedCitiesProvider.notifier).remember(chip, place);
    } catch (error, stack) {
      if (mounted) {
        final notice = describeErrorNotice(
          AppLocalizations.of(context),
          error,
          context: ErrorContext.tool,
        );
        Report.errorFrom(
          ref,
          'weather',
          notice.message,
          summary: notice.summary,
          error: error,
          stack: stack,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(weatherControllerProvider);

    final back = toolBackLeading(context);
    return Scaffold(
      // Title toolbar (matches Convert). The back button appears only on a
      // Weather page pushed over the Tools hub.
      appBar: AppBar(
        centerTitle: true,
        leading: back,
        leadingWidth: back != null ? topBarLeadingWidth(1) : null,
        title: Text(l10n.weatherTitle),
      ),
      body: SafeArea(
        bottom: false,
        // Get weather's 48 px target reaches into the gaps above and below
        // its row ([ReachingTarget]).
        child: ReachScope(
          child: LayoutBuilder(
            builder: (context, page) => Column(
              children: [
                // 8 px under the top bar; where an on-screen keyboard leaves
                // the page shorter than the city row, as on a phone on its
                // side, the row keeps its height, as Lookup's does: the
                // field whole if the room left can, its caret's line if not,
                // instead of overflowing; with room for it nothing moves.
                FieldRowUnderBar(
                  maxHeight: page.maxHeight,
                  child: _inReportColumn(
                    state.report != null,
                    _LocationBar(
                      controller: _cityCtrl,
                      onSubmit: _fetch,
                      // A line over the report shares the gap with Retry.
                      lineUnder: state.report != null && _notice(state) != null,
                    ),
                  ),
                ),
                Expanded(child: _body(state)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Keep the field's element and FocusNode when a report comes or goes.
  Widget _inReportColumn(bool capped, Widget child) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: capped ? 600 + 2 * AppSpacing.md : double.infinity,
      ),
      child: child,
    ),
  );

  /// The line over a kept report: a failed request's message, or else the
  /// chosen unit's report not having arrived: the report shows in the other
  /// unit, and Retry asks for both again. The two unit sets are the owner's
  /// (2026-11-26, Weather °F B); the line, its words and the unit button
  /// naming the unit shown are the owner's too (2026-11-27, TOOLS-50.2 A).
  String? _notice(WeatherState state) {
    final report = state.report;
    if (report == null) return null;
    return state.error ??
        switch (state.missingUnit) {
          final missing? =>
            AppLocalizations.of(context).weatherErrorUnitMissing(
              weatherUnitSymbol(missing),
              weatherUnitSymbol(report.unit),
            ),
          null => null,
        };
  }

  Widget _body(WeatherState state) {
    if (state.report case final report?) {
      final notice = _notice(state);
      return CustomMultiChildLayout(
        delegate: _NoticeOverReport(Directionality.of(context), _retryTarget),
        // The report first: Retry, laid over the gaps around its message,
        // is drawn and hit last.
        children: [
          LayoutId(
            id: _NoticeSlot.report,
            child: WeatherPanel(
              report: report,
              refreshing: state.phase == WeatherPhase.working,
              onRefresh: () =>
                  ref.read(weatherControllerProvider.notifier).refresh(),
              onToggleUnit: () =>
                  ref.read(weatherControllerProvider.notifier).toggleUnit(),
              onOpenAqiSettings: () => AqiSettingsSheet.show(context),
              hasWaqiToken: ref.watch(waqiTokenProvider).trim().isNotEmpty,
              airQualityLoading: state.airQualityLoading,
            ),
          ),
          if (notice case final error?) ...[
            LayoutId(id: _NoticeSlot.message, child: Text(error)),
            // The button as drawn, in its 48 px target, read as one button
            // that size, as a padded button is.
            LayoutId(
              id: _NoticeSlot.retry,
              child: MergeSemantics(
                child: ControlHitTarget(
                  key: _retryTarget,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () =>
                        ref.read(weatherControllerProvider.notifier).retry(),
                    child: Text(AppLocalizations.of(context).actionRetry),
                  ),
                ),
              ),
            ),
          ],
        ],
      );
    }
    switch (state.phase) {
      case WeatherPhase.idle:
        return _CityPicker(
          onPick: (chip) => _fetch(chip.city, chip: chip),
          onPickCity: _pickCandidate,
        );
      case WeatherPhase.working:
        return _WorkingView(city: state.city ?? '');
      case WeatherPhase.choosing:
        return _CandidatePicker(
          candidates: state.candidates,
          onPick: _pickCandidate,
        );
      case WeatherPhase.error:
        return ToolErrorView(
          message:
              state.error ?? AppLocalizations.of(context).weatherErrorGeneric,
          onRetry: state.city == null
              ? null
              : () => ref.read(weatherControllerProvider.notifier).retry(),
        );
      case WeatherPhase.done:
        return const SizedBox.shrink();
    }
  }
}

/// How far below the city row its buttons' targets reach over a line with
/// Retry ([_LocationBar.lineUnder]): half the 8 px gap.
const _shareOfTheGap = AppSpacing.sm / 2;

/// The clear ×'s drawn size in the city field.
const _clearSize = 24.0;

/// A target [drawn] px tall, centred in the [row]'s height, reaching no
/// further below the row than [_shareOfTheGap].
EdgeInsets _reachOverLine(double row, double drawn) => EdgeInsets.fromLTRB(
  double.infinity,
  double.infinity,
  double.infinity,
  (row - drawn) / 2 + _shareOfTheGap,
);

class _LocationBar extends StatelessWidget {
  const _LocationBar({
    required this.controller,
    required this.onSubmit,
    this.lineUnder = false,
  });
  final TextEditingController controller;
  final ValueChanged<String> onSubmit;

  /// Whether a line with Retry stands 8 px under the row (a refresh's error
  /// or a missing unit over a kept report): Get weather's target and the
  /// clear ×'s then reach only half that gap, 4 px, and Retry's, centred on
  /// its button 40 px tall or more, at most the other half, so none covers
  /// another.
  final bool lineUnder;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      // Nothing under the field: what comes below (Recently used, the
      // cities, a report) starts 16 px under it (the layer rule, DESIGN.md
      // §4); [FieldRowUnderBar] puts it 8 px under the top bar.
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // City input fills the remaining space; its natural height sets
            // the height of the whole row (the button stretches to it).
            // The app's search box, its hint the city it asks for.
            Expanded(
              child: SearchBox(
                controller: controller,
                textInputAction: TextInputAction.search,
                onSubmitted: onSubmit,
                hintText: l10n.weatherEnterCity,
                // Clear button — appears only when the field has text.
                // Clearing it returns to the cities grid (via the controller
                // listener in the screen state).
                suffixIcon: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (context, value, _) {
                    if (value.text.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(right: 10),
                      // Drawn 24 px in the 36 px box, its 48 px target, centred
                      // on it, reaching past the box (BD-SEARCH-HEIGHT C),
                      // as Get weather's does, over a line with Retry 4 px.
                      child: ReachingTarget(
                        maxReach: lineUnder
                            ? _reachOverLine(
                                SearchBox.heightOf(context),
                                _clearSize,
                              )
                            : null,
                        child: IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          tooltip: l10n.actionClear,
                          visualDensity: VisualDensity.standard,
                          style: IconButton.styleFrom(
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: _clearSize,
                            height: _clearSize,
                          ),
                          onPressed: controller.clear,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(width: 12),
            // Round get-weather button (greyed until a city is entered): a
            // circle the field's height (36 px at the default text size,
            // owner, 2026-12-01, BD-SEARCH-HEIGHT C), its 48 px target,
            // centred on it, reaching past the row into the gaps around it
            // (DESIGN.md §2: a 48 px hit target is not a 48 px painted
            // control), as Retry's does under it.
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) {
                final enabled = value.text.trim().isNotEmpty;
                return AspectRatio(
                  aspectRatio: 1,
                  child: ReachingTarget(
                    // The circle is the row's height.
                    maxReach: lineUnder ? _reachOverLine(0, 0) : null,
                    child: PrimaryActionButton(
                      sizedByRow: true,
                      onPressed: enabled
                          ? () => onSubmit(controller.text)
                          : null,
                      tooltip: l10n.weatherGetWeather,
                      icon: AppIcons.getWeather,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// The city picker under the search field: Recently used, then the saved
/// cities as country cards, in one scroll view.
class _CityPicker extends ConsumerWidget {
  const _CityPicker({required this.onPick, required this.onPickCity});
  final ValueChanged<CityChip> onPick;
  final ValueChanged<GeoCity> onPickCity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final cities = ref.watch(savedCitiesProvider);
    final order = ref.watch(savedCitiesProvider.notifier).countryOrder;
    final grouped = groupCitiesByCountry(cities, order: order);
    final recent = ref.watch(recentCitiesProvider);
    final countries = grouped.keys.toList();

    // One scroll view of Recently used, the heading and the grid (TOOLS-35):
    // in a short window or at the largest text the saved cities scroll into
    // view instead of being pushed off the page.
    return CustomScrollView(
      slivers: [
        if (recent.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.md,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: _RecentCard(recent: recent, onPick: onPickCity),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.xs,
          ),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                // Expanded, and no Spacer: the heading takes the free space and
                // the buttons stay against the right edge, where they were. A
                // Flexible beside a Spacer splits that space between them,
                // which pulled the buttons inward.
                //
                // It must give somewhere, though: the heading and the "Add
                // city" button both follow the font setting, and at the top of
                // the range their natural widths exceed a phone. The heading is
                // the part that yields, so it ellipsizes rather than
                // overflowing.
                Expanded(
                  child: Text(
                    l10n.weatherCities,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTypography.scaled(context, 1.0),
                      fontWeight: FontWeight.w600,
                      color: context.appSecondaryText,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => _showAddCity(context, ref),
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(l10n.weatherAddCity),
                ),
              ],
            ),
          ),
        ),
        // Country cards in a reflowing, drag-reorderable grid (like phone
        // home-screen icons). 300px is the TARGET width used only to pick the
        // column count; the cards then STRETCH to fill the row width so there
        // are no large empty side gaps when the leftover space can't fit
        // another column.
        SliverLayoutBuilder(
          builder: (context, constraints) {
            const minCardWidth = 300.0;
            const gap = AppSpacing.md;
            const hPad = AppSpacing.md;
            // The cards line up with the heading on both sides on every
            // platform (TOOLS-38.3, UNC-223): the page is one scroll view, so
            // a desktop's scrollbar is drawn at the window's edge, in the
            // page's margin, not over the cards.
            // The width the cards divide up between them. The column count is
            // its floor-division by the minimum, so each stretched card stays
            // at least [minCardWidth] wide once two fit.
            final avail = constraints.crossAxisExtent - hPad * 2;
            final columns = ((avail + gap) / (minCardWidth + gap))
                .floor()
                .clamp(1, 99);
            final cardWidth = (avail - gap * (columns - 1)) / columns;
            // City names and country titles wrap between words (TOOLS-38.11,
            // XC-45.12): every card is as tall as the most lines any of its
            // pills or titles needs, so the cards still line up row by row.
            final pillLines = [
              1,
              for (final c in cities)
                WholeWordsText.lineCount(
                  context,
                  c.city,
                  style: _cityPillTextStyle(context),
                  width: _cityPillTextWidth,
                ),
            ].reduce(math.max);
            final titleLines = [
              1,
              for (final country in countries)
                WholeWordsText.lineCount(
                  context,
                  country,
                  style: _countryTitleStyle(context),
                  width: cardWidth - _countryTitleChrome,
                ),
            ].reduce(math.max);
            // Derived from the pill/header text rather than a fixed 132px:
            // the pill label follows the user's theme font size, so a
            // constant height clipped the card's second row once that size
            // grew.
            final cardHeight = countryCardHeight(
              context,
              pillLines: pillLines,
              titleLines: titleLines,
            );
            void reorder(int oldIndex, int newIndex) {
              final next = List.of(countries);
              final moved = next.removeAt(oldIndex);
              next.insert(newIndex, moved);
              ref.read(savedCitiesProvider.notifier).setCountryOrder(next);
            }

            return SliverPadding(
              padding: const EdgeInsets.fromLTRB(hPad, 0, hPad, AppSpacing.lg),
              // SliverReorderableGrid, not ReorderableGridView: the view
              // merges each item into one semantics node, which left a card's
              // city chips and buttons a single stop that only edited. The
              // drag starts and move actions it added are the item builder's
              // and the card title's here.
              sliver: SliverReorderableGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: gap,
                  crossAxisSpacing: gap,
                  // Fixed card height (independent of column count/width).
                  mainAxisExtent: cardHeight,
                ),
                itemCount: countries.length,
                // A slight scale marks the lifted card without adding a
                // one-off shadow or changing its rounded outline.
                proxyDecorator: (child, index, animation) => ScaleTransition(
                  scale: animation.drive(
                    Tween(
                      begin: 1.0,
                      end: 1.03,
                    ).chain(CurveTween(curve: Curves.easeInOut)),
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    child: child,
                  ),
                ),
                onReorder: reorder,
                itemBuilder: (context, i) {
                  final card = _CountryCard(
                    index: i,
                    country: countries[i],
                    cities: grouped[countries[i]]!,
                    pillLines: pillLines,
                    moveActions: reorderableGridMoveActions(
                      context,
                      index: i,
                      count: countries.length,
                      onReorder: reorder,
                    ),
                    onPick: onPick,
                    onPickCity: onPickCity,
                    onEdit: () => _showEditCountry(context, countries[i]),
                    onDelete: () => ref
                        .read(savedCitiesProvider.notifier)
                        .removeCountry(countries[i]),
                  );
                  return reorderableGridItem(
                    context,
                    key: ValueKey('country_${countries[i]}'),
                    index: i,
                    child: card,
                  );
                },
              ),
            );
          },
        ),
      ],
    );
  }

  Future<void> _showAddCity(
    BuildContext context,
    WidgetRef ref, {
    String? country,
  }) async {
    final result = await _askAddCity(context, country: country);
    if (result != null) {
      await ref
          .read(savedCitiesProvider.notifier)
          .add(result.city, result.country);
    }
  }

  Future<void> _showEditCountry(BuildContext context, String country) async {
    await showPillListEditorSheet(
      context,
      title: AppLocalizations.of(context).weatherEditCountry(country),
      builder: (_) => _EditCountrySheet(country: country),
    );
  }
}

/// Height reserved by a city pill's invisible interaction target, for a name
/// of [lines] lines.
double cityPillRowHeight(BuildContext context, {int lines = 1}) =>
    _cityPillPaintHeight(context, lines: lines).clamp(48.0, 72.0 * lines);

// Text grows the painted pill; accessibility only grows the space around it.
// A city pill is drawn as the Recently cards' pills are.
double _cityPillPaintHeight(BuildContext context, {int lines = 1}) =>
    RecentlyPill.paintHeight(context, lines: lines);

/// A city pill's name, as the pill's [Material] draws it.
TextStyle _cityPillTextStyle(BuildContext context) =>
    RecentlyPill.labelStyle(context);

/// The room a city pill's name has: the 138 px pill less its insets and
/// outline.
const _cityPillTextWidth = 138.0 - AppSpacing.sm * 2 - 2;

/// A country card's title.
TextStyle _countryTitleStyle(BuildContext context) => TextStyle(
  fontWeight: FontWeight.w600,
  fontSize: AppTypography.scaled(context, 1.1),
);

/// What a country card's header takes beside its title: the outline, the
/// title's insets, the edit and remove buttons' 48 px targets and the drag
/// handle.
const _countryTitleChrome =
    2 + AppSpacing.md + AppSpacing.xs + 48 * 2 + (18 + AppSpacing.xs * 2);

/// Height of a country card: its header plus [rows] pill rows and the gaps
/// between them, plus bottom padding so the last row never sits flush. A
/// title of [titleLines] lines and names of [pillLines] lines make it taller.
double countryCardHeight(
  BuildContext context, {
  int rows = 2,
  int pillLines = 1,
  int titleLines = 1,
}) {
  final row = cityPillRowHeight(context, lines: pillLines);
  // Measured from the size the header actually renders at. It was a literal
  // 14, which matched only while the header was itself fixed: once the header
  // followed the font setting, the reserved height stopped growing with it and
  // the card overflowed.
  final header =
      MediaQuery.textScalerOf(
            context,
          ).scale(AppTypography.scaled(context, 1.1)) *
          1.4 *
          titleLines +
      32;
  return header +
      rows * row +
      (rows - 1) * AppSpacing.sm +
      AppSpacing.sm +
      AppSpacing.md;
}

/// A rounded card for a country: header (name, edit, delete, drag handle) + a
/// 2-column grid of small city pills. Shows up to 4 (2x2) at once and scrolls
/// inside the card only when there are more than 4.
class _CountryCard extends ConsumerWidget {
  const _CountryCard({
    required this.index,
    required this.country,
    required this.cities,
    required this.pillLines,
    required this.moveActions,
    required this.onPick,
    required this.onPickCity,
    required this.onEdit,
    required this.onDelete,
  });
  final int index;
  final String country;
  final List<CityChip> cities;

  /// The lines the longest saved name takes: every pill of every card is
  /// that tall, so the cards line up.
  final int pillLines;

  /// The grid's move actions, offered on the card's title.
  final Map<CustomSemanticsAction, VoidCallback> moveActions;
  final ValueChanged<CityChip> onPick;
  final ValueChanged<GeoCity> onPickCity;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    // Pills are a FIXED WIDTH: a wider card only adds symmetric side space,
    // never resizes pills. Width is sized so exactly 2 pills fit a
    // minimum-width (300px) card: inner width 300 - 16 (pill-area L/R padding) =
    // 284; two pills + one 8px gap => (284 - 8) / 2 = 138.
    const pillWidth = 138.0;
    // HEIGHT, unlike width, must follow the text: the pill label inherits
    // `bodyMedium`, which is the user's theme font size, so a hard-coded row
    // height clipped the pills (and the card's second row) once that size grew.
    final rowHeight = cityPillRowHeight(context, lines: pillLines);
    final rows = (cities.length / 2).ceil();
    final visibleRows = (rows > 2 ? 2 : rows).clamp(1, 2);
    final gridHeight =
        visibleRows * rowHeight + (visibleRows - 1) * AppSpacing.sm;

    return Container(
      decoration: BoxDecoration(
        color: context.appSurfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.appHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top bar: country name + edit + delete + drag handle.
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              2,
              AppSpacing.xs,
              0,
            ),
            child: Row(
              children: [
                Expanded(
                  // The title is the card's own stop, a heading that carries
                  // the moves; the chips and buttons below are stops of
                  // their own.
                  child: Semantics(
                    container: true,
                    header: true,
                    customSemanticsActions: moveActions,
                    // Wraps between words rather than being cut (TOOLS-38.11);
                    // the card is as tall as the most lines a title needs.
                    child: WholeWordsText(
                      country,
                      style: _countryTitleStyle(context),
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.standard,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 32,
                    height: 32,
                  ),
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  tooltip: l10n.weatherEditCitiesIn(country),
                  onPressed: onEdit,
                ),
                IconButton(
                  visualDensity: VisualDensity.standard,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 32,
                    height: 32,
                  ),
                  icon: const Icon(Icons.delete_outline, size: 16),
                  tooltip: l10n.weatherRemoveCard,
                  onPressed: onDelete,
                ),
                ReorderableGridDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.all(AppSpacing.xs),
                    child: Icon(Icons.drag_indicator, size: 18),
                  ),
                ),
              ],
            ),
          ),
          // Divider-like spacing, then the pills centered in the remaining
          // space between the top bar and the bottom of the card.
          const SizedBox(height: AppSpacing.sm),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm,
                  0,
                  AppSpacing.sm,
                  AppSpacing.sm,
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // Fixed-size pills laid out as an aligned GRID (columns line
                    // up row to row), and the whole grid is centered. We cap the
                    // Wrap's width to a whole number of pill-columns so a partial
                    // last row still aligns under the columns above instead of
                    // re-centering on its own; the leftover card width becomes
                    // symmetric side space around the centered block.
                    const step = pillWidth + AppSpacing.sm;
                    final fit = ((constraints.maxWidth + AppSpacing.sm) / step)
                        .floor()
                        .clamp(1, 99);
                    final columns = fit > cities.length
                        ? cities.length.clamp(1, fit)
                        : fit;
                    final blockWidth =
                        columns * pillWidth + (columns - 1) * AppSpacing.sm;
                    return SizedBox(
                      height: gridHeight,
                      child: SingleChildScrollView(
                        physics: cities.length > columns * 2
                            ? const ClampingScrollPhysics()
                            : const NeverScrollableScrollPhysics(),
                        child: Center(
                          child: SizedBox(
                            width: blockWidth,
                            child: Wrap(
                              spacing: AppSpacing.sm,
                              runSpacing: AppSpacing.sm,
                              children: [
                                for (final c in cities)
                                  SizedBox(
                                    width: pillWidth,
                                    height: rowHeight,
                                    child: _CityChipButton(
                                      city: c.city,
                                      pinned: c.pinned,
                                      lines: pillLines,
                                      onPick: (name) {
                                        final chip = ref
                                            .read(savedCitiesProvider)
                                            .where(
                                              (chip) =>
                                                  chip.city == name &&
                                                  chip.country == country,
                                            )
                                            .firstOrNull;
                                        final place =
                                            chip?.place ??
                                            defaultCities
                                                .where(
                                                  (chip) =>
                                                      chip.city == name &&
                                                      chip.country == country,
                                                )
                                                .firstOrNull
                                                ?.place;
                                        if (place != null) {
                                          onPickCity(place);
                                        } else {
                                          onPick(c);
                                        }
                                      },
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CityChipButton extends StatelessWidget {
  const _CityChipButton({
    required this.city,
    required this.onPick,
    required this.lines,
    this.pinned = false,
  });
  final String city;
  final ValueChanged<String> onPick;

  /// Marked with the small pin in its corner (PILL-1 B).
  final bool pinned;

  /// The lines the pill makes room for (the card's longest name).
  final int lines;

  @override
  Widget build(BuildContext context) {
    // Its own stop, read as a button with the city's name, and as Pinned
    // when it is.
    return Center(
      child: Semantics(
        container: true,
        button: true,
        value: pinned ? AppLocalizations.of(context).pillListPinned : null,
        child: ControlHitTarget(
          child: SizedBox(
            width: double.infinity,
            height: _cityPillPaintHeight(context, lines: lines),
            child: Material(
              color: context.appSurface,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => onPick(city),
                borderRadius: BorderRadius.circular(AppRadius.sm),
                child: CustomPaint(
                  foregroundPainter: pinned
                      ? PinMarkPainter(
                          color: context.appAccent,
                          textDirection: Directionality.of(context),
                        )
                      : null,
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      border: Border.all(color: context.appHairline),
                    ),
                    // Wraps between words; only a word wider than the pill
                    // is drawn smaller (TOOLS-38.11, XC-45.12).
                    child: WholeWordsText(
                      city,
                      textAlign: TextAlign.center,
                      style: _cityPillTextStyle(context),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The "Recently used" card — chips of recent places (with cached coords, so
/// tapping goes straight to the forecast with no re-search). Its pencil
/// opens them in the shared pill editor, where a place is reordered, pinned
/// and removed (owner, 2026-11-20); the chips themselves are plain.
class _RecentCard extends ConsumerWidget {
  const _RecentCard({required this.recent, required this.onPick});
  final List<GeoCity> recent;
  final ValueChanged<GeoCity> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return RecentlyCard(
      title: l10n.weatherRecentlyUsed,
      editTooltip: l10n.weatherEditRecent,
      onEdit: () => _editRecent(context),
      // Each pill is drawn in the middle of ControlHitTarget's 48 px.
      pillSlack: RecentlyPill.rowSlack(context),
      children: [
        for (final c in recent)
          _RecentChip(
            city: c,
            pinned: ref.read(recentCitiesProvider.notifier).isPinned(c),
            onPick: () => onPick(c),
          ),
      ],
    );
  }
}

/// Recently used in the shared pill editor: reorder, pin, remove.
Future<void> _editRecent(BuildContext context) => showPillListEditorSheet(
  context,
  title: AppLocalizations.of(context).weatherEditRecent,
  builder: (_) => Consumer(
    builder: (context, ref, _) {
      final places = ref.watch(recentCitiesProvider);
      final recents = ref.read(recentCitiesProvider.notifier);
      GeoCity? place(Object id) =>
          places.where((c) => recentCityIdentity(c) == id).firstOrNull;
      return PillListEditor(
        items: [
          for (final c in places)
            PillListItem(
              id: recentCityIdentity(c),
              label: c.name,
              pinned: recents.isPinned(c),
              // Two places of one name are told apart by where they are.
              tooltip: c.label == c.name ? null : c.label,
            ),
        ],
        closeWhenEmpty: true,
        onReorder: (order) => recents.reorder(order.cast<String>()),
        onPinnedChanged: (id, _) {
          final c = place(id);
          if (c != null) recents.togglePin(c);
        },
        onRemove: (id) {
          final c = place(id);
          if (c != null) recents.remove(c);
        },
      );
    },
  ),
);

/// A recent place: the Recently cards' pill ([RecentlyPill]), which shows
/// its forecast; Lookup's recent words are drawn by the same pill.
class _RecentChip extends StatelessWidget {
  const _RecentChip({
    required this.city,
    required this.pinned,
    required this.onPick,
  });
  final GeoCity city;
  final bool pinned;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) =>
      RecentlyPill(label: city.name, pinned: pinned, onTap: onPick);
}

class _AddCityResult {
  const _AddCityResult(this.city, this.country);
  final String city;
  final String country;
}

/// Opens [_AddCityDialog]. Cancel and the barrier close with no result, so
/// anything but a city is a cancel.
Future<_AddCityResult?> _askAddCity(
  BuildContext context, {
  String? country,
}) async {
  final result = await showDialog<Object?>(
    context: context,
    builder: (_) => _AddCityDialog(fixedCountry: country),
  );
  return result is _AddCityResult ? result : null;
}

/// Add-city dialog that OWNS its controllers (disposed in its own State) —
/// avoids the "_dependents.isEmpty" assertion from disposing controllers while
/// the dialog's fields are still unmounting.
class _AddCityDialog extends StatefulWidget {
  const _AddCityDialog({this.fixedCountry});
  final String? fixedCountry;

  @override
  State<_AddCityDialog> createState() => _AddCityDialogState();
}

class _AddCityDialogState extends State<_AddCityDialog> {
  late final _city = TextEditingController();
  late final _country = TextEditingController(text: widget.fixedCountry ?? '');

  @override
  void dispose() {
    _city.dispose();
    _country.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return FormDialog(
      title: l10n.weatherAddACity,
      submitLabel: l10n.actionAdd,
      cancelLabel: l10n.actionCancel,
      // Greyed out until a city is typed, and Enter in a blank field does
      // nothing (owner, 2026-11-25, XC-70.5 A): both closed the dialog with
      // nothing added.
      submitEnabled: _hasCity,
      onSubmit: _submit,
      children: [
        TextField(
          controller: _city,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: l10n.weatherCity),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
          contextMenuBuilder: appTextContextMenu,
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: _country,
          readOnly: widget.fixedCountry != null,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: l10n.weatherCountryOptional),
          contextMenuBuilder: appTextContextMenu,
        ),
      ],
    );
  }

  bool get _hasCity => _city.text.trim().isNotEmpty;

  void _submit() {
    if (!_hasCity) return;
    Navigator.pop(
      context,
      _AddCityResult(_city.text.trim(), _country.text.trim()),
    );
  }
}

/// Edit sheet for one country card: its cities in the shared pill editor,
/// reordered, pinned and removed there (owner, 2026-11-20), and a new one
/// added to this country.
class _EditCountrySheet extends ConsumerWidget {
  const _EditCountrySheet({required this.country});
  final String country;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    // Re-read live so removals/reorders update the sheet.
    final live = ref
        .watch(savedCitiesProvider)
        .where((c) => c.country == country)
        .toList();
    final cities = ref.read(savedCitiesProvider.notifier);
    CityChip? chip(Object name) =>
        live.where((c) => c.city == name).firstOrNull;
    return PillListEditor(
      items: [
        for (final c in live)
          PillListItem(id: c.city, label: c.city, pinned: c.pinned),
      ],
      // The card goes with its last city.
      closeWhenEmpty: true,
      onReorder: (order) =>
          cities.reorderCitiesInCountry(country, order.cast<String>()),
      onPinnedChanged: (name, _) {
        final c = chip(name);
        if (c != null) cities.togglePin(c);
      },
      onRemove: (name) {
        final c = chip(name);
        if (c != null) cities.remove(c);
      },
      footer: FilledButton.tonalIcon(
        onPressed: () async {
          final result = await _askAddCity(context, country: country);
          if (result != null) {
            await cities.add(result.city, result.country);
          }
        },
        icon: const Icon(AppIcons.add, size: 18),
        label: Text(l10n.weatherAddCityToCountry(country)),
      ),
    );
  }
}

/// Disambiguation picker: shown when a typed name matches multiple distinct
/// places (e.g. Paris FR vs Paris TX). Tapping a row fetches that exact place.
class _CandidatePicker extends StatelessWidget {
  const _CandidatePicker({required this.candidates, required this.onPick});
  final List<GeoCity> candidates;
  final ValueChanged<GeoCity> onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        Text(
          l10n.weatherMultipleMatches,
          style: TextStyle(
            fontSize: AppTypography.scaled(context, 1.0),
            fontWeight: FontWeight.w600,
            color: context.appSecondaryText,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        for (final c in candidates)
          Card(
            margin: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: ListTile(
              leading: const Icon(Icons.location_on_outlined),
              title: Text(c.name),
              // County included: without it two candidates in the same state
              // read identically and can't be told apart.
              subtitle: Text(
                [
                  if (c.county != null &&
                      c.county!.isNotEmpty &&
                      c.county != c.name)
                    c.county,
                  if (c.admin1 != null && c.admin1!.isNotEmpty) c.admin1,
                  if (c.country != null && c.country!.isNotEmpty) c.country,
                ].join(', '),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => onPick(c),
            ),
          ),
      ],
    );
  }
}

enum _NoticeSlot { report, message, retry }

/// A line over a kept report (a refresh's error, or the chosen unit's
/// forecast missing) with Retry, then the report. The message and Retry's
/// button as drawn are one layer: a box as tall as the taller of the two,
/// each centred in it, 8 px under the city field and Get weather, and the
/// report 16 px under the box (the report's own top padding), as far as
/// under the field without the line (owner, 2026-11-27, WX-RETRY note:
/// "the error text and the retry button is considered as one layer ...
/// the whole layer keep a 8px gap with city box and get weather button,
/// not just the text"; TOOLS-50.4 A's text-only box superseded). Retry's
/// 48 px target, centred on its button, reaches past the box into the
/// gaps, as a chip's does. Across, the line keeps the report's centred
/// 600 px column, Retry's target ending at its 16 px inner edge and the
/// message 8 px before it (owner, 2026-11-17, TOOLS-42.13 a).
class _NoticeOverReport extends MultiChildLayoutDelegate {
  _NoticeOverReport(this.textDirection, this.retryTarget);

  final TextDirection textDirection;

  /// Retry's [ControlHitTarget], for the height of the button drawn in it.
  final GlobalKey retryTarget;

  @override
  void performLayout(Size size) {
    var top = 0.0;
    if (hasChild(_NoticeSlot.message)) {
      final column = math.min(size.width, 600 + 2 * AppSpacing.md);
      final start = (size.width - column) / 2 + AppSpacing.md;
      final end = (size.width + column) / 2 - AppSpacing.md;
      final retry = layoutChild(
        _NoticeSlot.retry,
        BoxConstraints(maxWidth: end - start),
      );
      final message = layoutChild(
        _NoticeSlot.message,
        BoxConstraints(
          maxWidth: math.max(0.0, end - start - retry.width - AppSpacing.sm),
        ),
      );
      // Laid out just now, with the target round it.
      final target = retryTarget.currentContext?.findRenderObject();
      final button =
          (target == null ? null : ControlHitTarget.drawnHeightUnder(target)) ??
          retry.height;
      const layerTop = AppSpacing.sm;
      final layer = math.max(message.height, button);
      final middle = layerTop + layer / 2;
      final rtl = textDirection == TextDirection.rtl;
      positionChild(
        _NoticeSlot.message,
        Offset(rtl ? end - message.width : start, middle - message.height / 2),
      );
      positionChild(
        _NoticeSlot.retry,
        Offset(rtl ? start : end - retry.width, middle - retry.height / 2),
      );
      top = layerTop + layer;
    }
    layoutChild(
      _NoticeSlot.report,
      BoxConstraints.tight(Size(size.width, math.max(0.0, size.height - top))),
    );
    positionChild(_NoticeSlot.report, Offset(0, top));
  }

  @override
  bool shouldRelayout(_NoticeOverReport oldDelegate) =>
      oldDelegate.textDirection != textDirection ||
      oldDelegate.retryTarget != retryTarget;
}

class _WorkingView extends StatefulWidget {
  const _WorkingView({required this.city});
  final String city;

  @override
  State<_WorkingView> createState() => _WorkingViewState();
}

/// A loop of weather icons that fade and grow in turn while loading; with
/// Remove animations or Reduce Motion on, the sun stands still at full
/// strength and size (owner, 2026-11-27, TOOLS-49 A, by XC-70.16 A's rule).
class _WorkingViewState extends State<_WorkingView>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        ReducedMotionLoop {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..addListener(_nextIconOnWrap);

  @override
  AnimationController get loop => _c;

  static const _icons = <IconData>[
    Icons.wb_sunny,
    Icons.wb_cloudy,
    Icons.cloud,
    Icons.grain,
    Icons.water_drop,
    Icons.thunderstorm,
    Icons.ac_unit,
  ];
  int _i = 0;
  double _last = 0;

  /// The loop repeats, so it never completes: the next icon comes when its
  /// value starts again from 0. The icon is read as each frame is built.
  void _nextIconOnWrap() {
    if (_c.value < _last) _i = (_i + 1) % _icons.length;
    _last = _c.value;
  }

  /// Standing still shows the sun, and the loop starts again from it.
  @override
  void syncLoop() {
    super.syncLoop();
    if (loopStill) _i = 0;
  }

  /// Fade+scale in for the first half, out for the second half of each
  /// cycle. Made once: each CurvedAnimation keeps a listener on [_c] until
  /// it is disposed, and build runs every cycle.
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _c,
    curve: Curves.easeInOut,
  );

  @override
  void dispose() {
    _curve.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = _curve;
    return ScrollWhenShort(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 72,
            width: 72,
            child: AnimatedBuilder(
              animation: curve,
              builder: (context, _) {
                final v = curve.value; // 0..1
                // ease in (0->1) then out (1->0); full while standing still
                final t = loopStill
                    ? 1.0
                    : v < 0.5
                    ? (v / 0.5)
                    : (1 - (v - 0.5) / 0.5);
                return Opacity(
                  opacity: 0.25 + 0.75 * t,
                  child: Transform.scale(
                    scale: 0.8 + 0.2 * t,
                    child: Icon(_icons[_i], size: 64, color: context.appAccent),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          // Centred lines once it wraps (owner, 2026-11-11, XC-49).
          Text(
            AppLocalizations.of(context).weatherLoadingCity(widget.city),
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
