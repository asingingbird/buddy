import 'package:material_ui/material_ui.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/content_palette.dart';
import '../../ui/tokens.dart';
import '../../ui/weather_icons.dart';
import '../../ui/widgets/sources_section.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/whole_words_text.dart';
import 'weather_aqi_sheet.dart';
import 'weather_labels.dart';
import 'weather_report.dart';
import 'weather_settings.dart';

/// A rich, presentation-only weather report panel. Driven entirely by the
/// passed-in [report]; every section renders only when its data is present.
class WeatherPanel extends StatelessWidget {
  const WeatherPanel({
    super.key,
    required this.report,
    required this.onRefresh,
    required this.onToggleUnit,
    this.onOpenAqiSettings,
    this.hasWaqiToken,
    this.refreshing = false,
    this.airQualityLoading,
  });

  final WeatherReport report;
  final VoidCallback onRefresh;
  final VoidCallback onToggleUnit;
  final VoidCallback? onOpenAqiSettings;
  final bool? hasWaqiToken;
  final bool refreshing;

  /// The air-quality source whose reading the AQI tile waits for, after a
  /// switch of source ([WeatherState.airQualityLoading]).
  final AirQualitySource? airQualityLoading;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final wide = MediaQuery.sizeOf(context).width > 600;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _HeroCard(
          report: report,
          onRefresh: onRefresh,
          refreshing: refreshing,
          onToggleUnit: onToggleUnit,
        ),
        const SizedBox(height: AppSpacing.md),
        _DetailGrid(
          current: report.current ?? const CurrentWeather(),
          unit: report.unit,
          airQuality: report.airQuality,
          sun: report.sun,
          report: report,
          onOpenAqiSettings: onOpenAqiSettings,
          hasWaqiToken: hasWaqiToken,
          airQualityLoading: airQualityLoading,
        ),
        if (report.hourly.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          _SectionCard(
            title: l10n.weatherHourly,
            child: _HourlyStrip(hourly: report.hourly),
          ),
        ],
        if (report.daily.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          _SectionCard(
            title: l10n.weatherDailyForecast,
            child: Column(
              children: [
                // "Today" is the LOCATION's date when the report carries its wall
                // clock — a forecast for Tokyo read from London is a day ahead, and
                // the device's date would label its first row "Tomorrow".
                for (final (i, d) in report.daily.indexed)
                  _DayRow(
                    day: d,
                    today: report.localTimeAt ?? DateTime.now(),
                    last: i == report.daily.length - 1,
                  ),
              ],
            ),
          ),
        ],
        if (report.hourly.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          // The legend is read as one stop, the sources as another.
          Semantics(
            container: true,
            child: _WeatherLegend(hourly: report.hourly, daily: report.daily),
          ),
        ],
        if (report.sources.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          Semantics(
            container: true,
            child: SourcesSection(
              sources: [
                for (final source in report.sources)
                  source.attribution(
                    observedAt:
                        source.contribution ==
                            SourceContribution.stationAirQuality
                        ? report.airQuality?.observedAt
                        : null,
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
      ],
    );

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: wide ? 600 : double.infinity),
            child: content,
          ),
        ),
      ],
    );
  }
}

// ---- Condition → icon + gradient -------------------------------------------

IconData weatherIcon(WeatherCondition c) {
  switch (c) {
    case WeatherCondition.clearDay:
      return WeatherGlyphs.daySunny;
    case WeatherCondition.clearNight:
      return WeatherGlyphs.nightClear;
    case WeatherCondition.partlyCloudyDay:
      return WeatherGlyphs.dayCloudyHigh;
    case WeatherCondition.partlyCloudyNight:
      return WeatherGlyphs.nightAltCloudy;
    case WeatherCondition.cloudy:
      return WeatherGlyphs.cloudy;
    case WeatherCondition.fog:
      return WeatherGlyphs.fog;
    case WeatherCondition.wind:
      return WeatherGlyphs.strongWind;
    case WeatherCondition.drizzle:
      return WeatherGlyphs.sprinkle;
    case WeatherCondition.rain:
      return WeatherGlyphs.rain;
    case WeatherCondition.thunderstorm:
      return WeatherGlyphs.thunderstorm;
    case WeatherCondition.snow:
      return WeatherGlyphs.snow;
    case WeatherCondition.sleet:
      return WeatherGlyphs.sleet;
    case WeatherCondition.hail:
      return WeatherGlyphs.hail;
    case WeatherCondition.unknown:
      return WeatherGlyphs.na;
  }
}

/// A condition's glyph drawn with its ink centred in a [size] box.
///
/// The Weather Icons font sets its glyphs on a line 1.45 em tall and most of
/// them are wider than an em, so a plain [Icon] draws rain, storm and snow
/// below its box's centre and lets wide glyphs spill out on the right
/// (TOOLS-37). The icon centres each glyph's ink box and scales the glyph down
/// when it is wider or taller than the box, which stays [size] square.
class WeatherConditionIcon extends StatelessWidget {
  const WeatherConditionIcon({
    super.key,
    required this.condition,
    this.size = 24.0,
    this.color,
  });

  final WeatherCondition condition;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _GlyphInkPainter(
          icon: weatherIcon(condition),
          color: color ?? iconTheme.color!,
        ),
      ),
    );
  }
}

/// The ink box (xMin, yMin, xMax, yMax) of each glyph [weatherIcon] draws, in
/// font units with y up from the baseline, read from
/// assets/fonts/weathericons.ttf (2048 units per em).
const _glyphInk = <int, (int, int, int, int)>{
  0xf00d: (0, -363, 2267, 1904), // daySunny
  0xf02e: (0, 29, 1510, 1543), // nightClear
  0xf07d: (0, -289, 2358, 1755), // dayCloudyHigh
  0xf086: (0, 0, 2317, 1759), // nightAltCloudy
  0xf013: (0, -1, 2370, 1553), // cloudy
  0xf014: (0, -333, 2641, 1541), // fog
  0xf050: (0, 18, 2539, 1375), // strongWind
  0xf01c: (0, -240, 2210, 1536), // sprinkle
  0xf019: (0, -602, 2211, 1537), // rain
  0xf01e: (0, -642, 2214, 1538), // thunderstorm
  0xf01b: (0, -595, 2211, 1537), // snow
  0xf0b5: (0, -658, 2222, 1539), // sleet
  0xf015: (0, -622, 2210, 1537), // hail
  0xf07b: (1, 370, 1738, 1114), // na
};
const _glyphUnitsPerEm = 2048.0;

class _GlyphInkPainter extends CustomPainter {
  const _GlyphInkPainter({required this.icon, required this.color});

  final IconData icon;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final (xMin, yMin, xMax, yMax) = _glyphInk[icon.codePoint]!;
    // The box is one em at the box's size; a glyph whose ink is wider or
    // taller than an em is drawn smaller so its ink fits.
    final fit = [
      1.0,
      _glyphUnitsPerEm / (xMax - xMin),
      _glyphUnitsPerEm / (yMax - yMin),
    ].reduce((a, b) => a < b ? a : b);
    final fontSize = size.shortestSide * fit;
    final painter = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          inherit: false,
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          fontSize: fontSize,
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final unit = fontSize / _glyphUnitsPerEm;
    final baseline = painter.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    final inkCentre = Offset(
      (xMin + xMax) / 2 * unit,
      baseline - (yMin + yMax) / 2 * unit,
    );
    painter.paint(canvas, size.center(Offset.zero) - inkCentre);
    painter.dispose();
  }

  @override
  bool shouldRepaint(_GlyphInkPainter oldDelegate) =>
      oldDelegate.icon != icon || oldDelegate.color != color;
}

/// Selects the named scene; the palette owns both gradient and readable ink.
WeatherScenePalette _heroPalette(WeatherCondition c) => switch (c) {
  WeatherCondition.clearDay => WeatherScenePalette.clearDay,
  WeatherCondition.clearNight => WeatherScenePalette.clearNight,
  WeatherCondition.partlyCloudyDay => WeatherScenePalette.partlyCloudyDay,
  WeatherCondition.partlyCloudyNight => WeatherScenePalette.partlyCloudyNight,
  WeatherCondition.cloudy => WeatherScenePalette.cloudy,
  WeatherCondition.fog => WeatherScenePalette.fog,
  WeatherCondition.wind => WeatherScenePalette.wind,
  WeatherCondition.drizzle => WeatherScenePalette.drizzle,
  WeatherCondition.rain => WeatherScenePalette.rain,
  WeatherCondition.thunderstorm => WeatherScenePalette.thunderstorm,
  WeatherCondition.snow => WeatherScenePalette.snow,
  WeatherCondition.sleet => WeatherScenePalette.sleet,
  WeatherCondition.hail => WeatherScenePalette.hail,
  WeatherCondition.unknown => WeatherScenePalette.unknown,
};

String _deg(int? v) => v == null ? '—' : '$v°';

// ---- Hero ------------------------------------------------------------------

class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.report,
    required this.onRefresh,
    required this.onToggleUnit,
    required this.refreshing,
  });
  final WeatherReport report;
  final VoidCallback onRefresh;
  final VoidCallback onToggleUnit;
  final bool refreshing;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cur = report.current;
    final cond = cur?.condition ?? WeatherCondition.unknown;
    // The condition READS from the enum, not from `conditionText`: the vendor's
    // sentence is English whatever the UI language is (Open-Meteo's WMO table),
    // while the enum is the classification the icon and the gradient beside it
    // already come from. `conditionText` stays on the model for the cache/log.
    // A report that never classified shows nothing rather than 'Unknown
    // condition' under a 20° reading.
    final heroCondition = cond == WeatherCondition.unknown
        ? null
        : weatherConditionLabel(l10n, cond);
    final palette = _heroPalette(cond);
    final onHero = palette.foreground;
    final unitLabel = weatherUnitSymbol(report.unit);
    // Today's high/low (first daily entry), if available.
    final today = report.daily.isNotEmpty ? report.daily.first : null;
    // One line box for the feels-like line's texts, so each, centred, sits
    // on one baseline: 体感's taller Chinese line put it 0.5 px under the
    // high and low at OS text ×1, 1.5 px at ×2 (owner, 2026-11-14). The
    // arrows stay centred.
    final line = StrutStyle.fromTextStyle(
      DefaultTextStyle.of(context).style,
      forceStrutHeight: true,
    );

    // One stop for the card (its °F and Refresh buttons stay stops of their
    // own): with no node of its own, its text joined everything else on the
    // page in a single node.
    return Semantics(
      container: true,
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: palette.gradient,
          ),
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // The whole place, country included: it wraps
                      // between words at full size and the card grows
                      // (owner, 2026-11-25, TOOLS-48 line 10 A).
                      WholeWordsText(
                        report.resolvedName ?? report.city,
                        style: TextStyle(
                          color: onHero,
                          fontSize: AppTypography.scaled(context, 1.55),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (report.localTime != null)
                        Text(
                          clockLabel(
                            l10n,
                            report.localTimeAt,
                            report.localTime!,
                          ),
                          style: TextStyle(
                            color: onHero,
                            fontSize: AppTypography.scaled(context, 1.0),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: onToggleUnit,
                  tooltip: l10n.weatherToggleUnits,
                  icon: Text(
                    unitLabel,
                    style: TextStyle(
                      color: onHero,
                      fontSize: AppTypography.scaled(context, 1.15),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                // While refreshing, the spinner's label names the button, so the
                // tooltip stays for hover and long-press only: iOS joins a label
                // and a tooltip, and Android before API 28 appends the tooltip,
                // which would say "Refresh" twice. Refresh is disabled while it
                // runs; the handoff gives it the keyboard focus back after.
                StopFocusHandoff(
                  child: TooltipTheme(
                    data: TooltipTheme.of(
                      context,
                    ).copyWith(excludeFromSemantics: refreshing ? true : null),
                    child: IconButton(
                      onPressed: refreshing ? null : onRefresh,
                      tooltip: l10n.actionRefresh,
                      iconSize: 24,
                      icon: refreshing
                          ? SizedBox.square(
                              dimension: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                strokeAlign: -1,
                                color: onHero,
                                // The name stays Refresh for screen-reader
                                // navigation; the state is its value.
                                semanticsLabel: l10n.actionRefresh,
                                semanticsValue: l10n.commonLoading,
                              ),
                            )
                          : Icon(Icons.refresh, color: onHero),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpacing.md,
              runSpacing: AppSpacing.sm,
              children: [
                WeatherConditionIcon(condition: cond, color: onHero, size: 64),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _deg(cur?.temp),
                      style: TextStyle(
                        color: onHero,
                        fontSize: AppTypography.scaled(context, 4),
                        fontWeight: FontWeight.w300,
                        height: 1.0,
                      ),
                    ),
                    if (heroCondition != null)
                      Text(
                        heroCondition,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: onHero,
                          fontSize: AppTypography.scaled(context, 1.15),
                        ),
                      ),
                  ],
                ),
              ],
            ),
            if (cur?.feelsLike != null || today != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (cur?.feelsLike != null)
                    Text(
                      l10n.weatherFeelsLikeValue(_deg(cur!.feelsLike)),
                      strutStyle: line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: onHero),
                    ),
                  if (cur?.feelsLike != null && today != null)
                    ExcludeSemantics(
                      child: Text(
                        '   ·   ',
                        strutStyle: line,
                        style: TextStyle(color: onHero),
                      ),
                    ),
                  if (today != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Semantics(
                          label: l10n.weatherTempHigh(_deg(today.high)),
                          child: ExcludeSemantics(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.arrow_upward,
                                  size: 14,
                                  color: onHero,
                                ),
                                Text(
                                  _deg(today.high),
                                  strutStyle: line,
                                  style: TextStyle(color: onHero),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Semantics(
                          label: l10n.weatherTempLow(_deg(today.low)),
                          child: ExcludeSemantics(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.arrow_downward,
                                  size: 14,
                                  color: onHero,
                                ),
                                Text(
                                  _deg(today.low),
                                  strutStyle: line,
                                  style: TextStyle(color: onHero),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ---- Detail grid -----------------------------------------------------------

class _DetailGrid extends StatelessWidget {
  const _DetailGrid({
    required this.current,
    required this.unit,
    this.airQuality,
    this.sun,
    this.report,
    this.onOpenAqiSettings,
    this.hasWaqiToken,
    this.airQualityLoading,
  });
  final CurrentWeather current;
  final WeatherUnit unit;
  final AirQuality? airQuality;
  final SunTimes? sun;
  final WeatherReport? report;
  final VoidCallback? onOpenAqiSettings;
  final bool? hasWaqiToken;
  final AirQualitySource? airQualityLoading;

  static String _uvLabel(AppLocalizations l10n, double uv) {
    if (uv < 3) return l10n.severityLow;
    if (uv < 6) return l10n.severityModerate;
    if (uv < 8) return l10n.severityHigh;
    if (uv < 11) return l10n.severityVeryHigh;
    return l10n.severityExtreme;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final speedUnit = unit == WeatherUnit.imperial ? 'mph' : 'km/h';
    final distUnit = unit == WeatherUnit.imperial ? 'mi' : 'km';
    final presUnit = unit == WeatherUnit.imperial ? 'inHg' : 'hPa';
    String speed(double v) =>
        '${v.toStringAsFixed(v >= 10 ? 0 : 1)} $speedUnit';
    // Fog in metres or feet, to the nearest 10; then one decimal under 10
    // km or mi, whole above (coordinator, 2026-11-20).
    String distance(double v) {
      final imperial = unit == WeatherUnit.imperial;
      if (v < (imperial ? 0.095 : 0.995)) {
        return '${(v * (imperial ? 528 : 100)).round() * 10} '
            '${imperial ? 'ft' : 'm'}';
      }
      return '${v.toStringAsFixed(v < 9.95 ? 1 : 0)} $distUnit';
    }

    // Chips are sized in "base units" where 2 units + the inter-chip gap fill
    // the full width — so rows of chips align exactly with the hero card on
    // both edges. Computed from the actual available width via LayoutBuilder.
    // Every chip is one unit wide, two to a row.
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = AppSpacing.sm;
        // Keep back a hundredth of a pixel so float rounding never makes a
        // row's two chips wider than the row (TOOLS-38.4).
        final unitWidth = (constraints.maxWidth - gap) / 2 - 0.01;
        double w(double span) => unitWidth * span + gap * (span - 1);

        final tiles = <Widget>[
          if (current.humidity != null)
            _DetailChip(
              width: w(1),
              icon: Icons.water_drop_outlined,
              label: l10n.weatherHumidity,
              value: '${current.humidity}%',
            ),
          // Pressure beside Humidity, so Wind sits beside UV index: the two
          // with today's maximum under the current reading share a row
          // (owner, 2026-11-20).
          if (current.pressure != null)
            _DetailChip(
              width: w(1),
              icon: Icons.speed,
              label: l10n.weatherPressure,
              value:
                  '${current.pressure!.toStringAsFixed(unit == WeatherUnit.imperial ? 2 : 0)} $presUnit',
            ),
          if (current.uvIndex != null)
            _DetailChip(
              width: w(1),
              icon: Icons.wb_sunny_outlined,
              label: l10n.weatherUvIndex,
              value:
                  '${current.uvIndex!.toStringAsFixed(1)} · ${_uvLabel(l10n, current.uvIndex!)}',
              subtitle: current.maxUvToday == null
                  ? null
                  : l10n.toolsWeatherMaxUv(
                      current.maxUvToday!.toStringAsFixed(1),
                    ),
            ),
          if (current.windSpeed != null)
            _DetailChip(
              width: w(1),
              icon: Icons.air,
              label: l10n.weatherWind,
              value:
                  '${speed(current.windSpeed!)}'
                  '${current.windDir != null ? ' ${current.windDir}' : ''}',
              // Today's strongest gust, as UV index shows today's maximum.
              subtitle: current.maxGustToday == null
                  ? null
                  : l10n.toolsWeatherMaxGust(speed(current.maxGustToday!)),
            ),
          if (current.visibility != null)
            _DetailChip(
              width: w(1),
              icon: Icons.visibility_outlined,
              label: l10n.weatherVisibility,
              value: distance(current.visibility!),
            ),
          // Beside Visibility: both describe the sky (owner, 2026-11-20).
          if (current.cloudCover != null)
            _DetailChip(
              width: w(1),
              icon: AppIcons.weatherCloudCover,
              label: l10n.weatherCloudCover,
              value: '${current.cloudCover}%',
            ),
          if (current.dewPoint != null)
            _DetailChip(
              width: w(1),
              icon: Icons.thermostat,
              label: l10n.weatherDewPoint,
              value: _deg(current.dewPoint),
            ),
          Builder(
            builder: (context) {
              // While a newly chosen source loads, the badge names it.
              final loading = airQualityLoading;
              final isStation = loading == null
                  ? report?.isStationAirQuality ?? false
                  : loading == AirQualitySource.waqi;
              final isRejected =
                  loading == null && (report?.waqiTokenRejected ?? false);
              final hasToken = hasWaqiToken ?? false;

              final String chipLabel;
              final String chipTooltip;
              final Color? dotColor;

              if (isRejected) {
                chipLabel = l10n.weatherAqiSourceModel;
                chipTooltip = l10n.weatherAqiTooltipTokenRejected;
                dotColor = Theme.of(context).colorScheme.error;
              } else if (isStation) {
                chipLabel = l10n.weatherAqiSourceStations;
                chipTooltip = l10n.weatherAqiTooltipStations;
                dotColor = null;
              } else if (!hasToken) {
                chipLabel = l10n.weatherAqiSourceModel;
                chipTooltip = l10n.weatherAqiTooltipModelNoToken;
                dotColor = Theme.of(context).colorScheme.tertiary;
              } else {
                chipLabel = l10n.weatherAqiSourceModel;
                chipTooltip = l10n.weatherAqiTooltipModel;
                dotColor = null;
              }

              void handleTap() {
                if (onOpenAqiSettings != null) {
                  onOpenAqiSettings!();
                } else {
                  AqiSettingsSheet.show(context);
                }
              }

              return _DetailChip(
                width: w(1),
                icon: Icons.eco_outlined,
                label: l10n.weatherAirQuality,
                // The band is DERIVED from the number on its scale, not read
                // off `category` — the vendor sends that in English, and it is
                // what the cached payload has to keep.
                value: airQuality?.aqi == null
                    ? '—'
                    : [
                        '${airQuality!.aqi}',
                        ?aqiBandLabel(l10n, airQuality!),
                      ].join(' · '),
                // Coloured by the same band on the same scale, so the colour
                // agrees with the words: a European 90, "Very poor", takes
                // the fifth band's ink (owner, 2026-11-30, TOOLS-54.5 A). No
                // scale reads as US, as for the words.
                valueColor: airQuality?.aqi == null
                    ? null
                    : AqiReadingPalette.bandInk(
                        aqiBandStep(
                          airQuality!.aqi!,
                          airQuality!.scale ?? AqiScale.us,
                        ),
                        Theme.of(context).brightness,
                      ),
                loading: loading != null,
                trailing: _AqiSourceBadge(
                  label: chipLabel,
                  tooltip: chipTooltip,
                  dotColor: dotColor,
                  onTap: handleTap,
                ),
                onTap: handleTap,
              );
            },
          ),
          if (sun?.sunrise != null)
            _DetailChip(
              width: w(1),
              icon: Icons.wb_twilight,
              label: l10n.weatherSunrise,
              value: clockLabel(l10n, sun!.sunriseAt, sun!.sunrise!),
            ),
          if (sun?.sunset != null)
            _DetailChip(
              width: w(1),
              icon: Icons.nights_stay_outlined,
              label: l10n.weatherSunset,
              value: clockLabel(l10n, sun!.sunsetAt, sun!.sunset!),
            ),
        ];
        if (tiles.isEmpty) return const SizedBox.shrink();
        // Two tiles to a row, the row as tall as its taller tile: a tile with
        // today's maximum under its reading (UV index, Wind) or the source
        // badge (Air quality) is taller, and which tiles pair depends on what
        // a place's report has (owner, 2026-11-20).
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < tiles.length; i += 2) ...[
              if (i > 0) const SizedBox(height: gap),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    tiles[i],
                    if (i + 1 < tiles.length) ...[
                      const SizedBox(width: gap),
                      tiles[i + 1],
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _DetailChip extends StatelessWidget {
  const _DetailChip({
    required this.width,
    required this.icon,
    required this.label,
    required this.value,
    this.valueColor,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.loading = false,
  });
  final double width;
  final IconData icon;
  final String label;
  final String value;
  final Color? valueColor;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// A spinner in place of [value], on the value's line.
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final valueStyle = TextStyle(
      fontSize: AppTypography.scaled(context, 1.15),
      fontWeight: FontWeight.w600,
      color: valueColor,
    );
    // Whole: a reading wider than the tile, such as an air-quality band on
    // a phone ("130 · Unhealthy (sensitive)"), wraps between words and its
    // row grows to it (owner, 2026-11-25, TOOLS-48 line 9 A).
    final valueText = WholeWordsText(value, style: valueStyle);
    final radius = BorderRadius.circular(AppRadius.md);
    final chipContent = Container(
      width: width,
      padding: const EdgeInsets.all(AppSpacing.sm + 2),
      // A tile that opens something paints its fill and outline on its own
      // Material below, so its hover, focus and press show (DESIGN.md §2).
      decoration: onTap != null
          ? null
          : BoxDecoration(
              color: context.appSurfaceSecondary,
              borderRadius: radius,
              border: Border.all(color: context.appHairline),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The tile's full width, so a trailing badge sits at its end and
          // wraps under the icon only when the two don't fit (REG-247.16).
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: [
                Icon(icon, size: 18, color: context.appSecondaryText),
                ?trailing,
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            label,
            style: TextStyle(
              fontSize: AppTypography.scaled(context, 0.85),
              color: context.appSecondaryText,
            ),
          ),
          const SizedBox(height: 2),
          if (loading)
            // On the value's line, which keeps the height it has without a
            // reading. As the hero's Refresh spinner: the tile's name stays
            // its label, the state is its value.
            Stack(
              alignment: AlignmentDirectional.centerStart,
              children: [
                Visibility(
                  visible: false,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: valueText,
                ),
                SizedBox.square(
                  dimension: MediaQuery.textScalerOf(
                    context,
                  ).scale(valueStyle.fontSize!),
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    strokeAlign: -1,
                    semanticsValue: AppLocalizations.of(context).commonLoading,
                  ),
                ),
              ],
            )
          else
            valueText,
          if (subtitle case final text?)
            Text(
              text,
              style: TextStyle(
                fontSize: AppTypography.scaled(context, 0.85),
                color: context.appSecondaryText,
              ),
            ),
        ],
      ),
    );

    // Each chip is a stop of its own, its name before its value; one that
    // opens something reads as a button.
    return Semantics(
      container: true,
      button: onTap != null,
      child: onTap == null
          ? chipContent
          // Air quality: its fill on the Material the InkWell paints on,
          // not on a box over the ink (owner, 2026-11-25, TOOLS-48 line 8
          // A). Its content sits 1 px further out on each side, the
          // outline no longer padding it.
          : Material(
              color: context.appSurfaceSecondary,
              shape: RoundedRectangleBorder(
                borderRadius: radius,
                side: BorderSide(color: context.appHairline),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onTap,
                borderRadius: radius,
                child: chipContent,
              ),
            ),
    );
  }
}

class _AqiSourceBadge extends StatelessWidget {
  const _AqiSourceBadge({
    required this.label,
    required this.tooltip,
    this.dotColor,
    this.onTap,
  });

  final String label;
  final String tooltip;
  final Color? dotColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: context.appSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          side: BorderSide(color: context.appHairline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: const StadiumBorder(),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (dotColor != null) ...[
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: AppTypography.scaled(context, 0.75),
                      fontWeight: FontWeight.w500,
                      color: context.appSecondaryText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---- Section card ----------------------------------------------------------

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.appSurfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.appHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // A heading of its own; each hour or day below is its own stop.
          Semantics(
            container: true,
            header: true,
            child: Text(
              title,
              style: TextStyle(
                fontSize: AppTypography.scaled(context, 1.0),
                fontWeight: FontWeight.w600,
                color: context.appSecondaryText,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          child,
        ],
      ),
    );
  }
}

class _HourlyStrip extends StatelessWidget {
  const _HourlyStrip({required this.hourly});
  final List<HourlyEntry> hourly;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < hourly.length; i++) ...[
            if (i > 0) const SizedBox(width: AppSpacing.sm),
            // One stop per hour, its icons put into words.
            Semantics(
              container: true,
              label: _forecastLabel(
                l10n,
                when: hourLabel(l10n, hourly[i].at, hourly[i].time),
                condition: hourly[i].condition,
                precipProb: hourly[i].precipProb,
                temps: [_deg(hourly[i].temp)],
              ),
              child: ExcludeSemantics(
                child: SizedBox(
                  width: 56,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        hourLabel(
                          AppLocalizations.of(context),
                          hourly[i].at,
                          hourly[i].time,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTypography.scaled(context, 0.9),
                          color: context.appSecondaryText,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      WeatherConditionIcon(
                        condition: hourly[i].condition,
                        size: 22,
                        color: context.appAccent,
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      // Precip row (reserved even at 0/— so rows line up).
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.water_drop,
                            size: 10,
                            color:
                                (hourly[i].precipProb != null &&
                                    hourly[i].precipProb! > 0)
                                ? context.appAccent
                                : context.appSecondaryText.withValues(
                                    alpha: 0.35,
                                  ),
                          ),
                          Flexible(
                            child: Text(
                              hourly[i].precipProb == null
                                  ? ' —'
                                  : ' ${hourly[i].precipProb}%',
                              maxLines: 1,
                              overflow: TextOverflow.clip,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: AppTypography.scaled(context, 0.8),
                                color:
                                    (hourly[i].precipProb != null &&
                                        hourly[i].precipProb! > 0)
                                    ? context.appAccent
                                    : context.appSecondaryText,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        _deg(hourly[i].temp),
                        style: TextStyle(
                          fontSize: AppTypography.scaled(context, 1.15),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// What a screen reader says for an hour or a day of the forecast, one part
/// per line in the order shown: [when], the condition its icon shows, the
/// chance of precipitation when one is shown (in full: the legend's label is
/// abbreviated to fit), then [temps].
String _forecastLabel(
  AppLocalizations l10n, {
  required String when,
  required WeatherCondition condition,
  required int? precipProb,
  required List<String> temps,
}) => [
  when,
  weatherConditionLabel(l10n, condition),
  if (precipProb != null) '${l10n.weatherPrecipChanceSpoken}\n$precipProb%',
  ...temps,
].join('\n');

class _DayRow extends StatelessWidget {
  const _DayRow({required this.day, required this.today, this.last = false});
  final DailyEntry day;
  final bool last;

  /// The date the panel treats as today, so the first two rows can read
  /// "Today"/"Tomorrow". Passed down rather than read from the clock here, so
  /// every row in one build agrees on it.
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    // Both figure columns hold the widest reading ("-88°", "188°") in the
    // high's bolder style at the current text sizes, never less than the old
    // 36 px per OS text step: every reading stays on one line and the columns
    // line up from row to row (TOOLS-38.1).
    const highStyle = TextStyle(fontWeight: FontWeight.w600);
    final figureStyle = DefaultTextStyle.of(context).style.merge(highStyle);
    var figureWidth = 36 * textScaler.scale(1);
    for (final reading in const ['-88°', '188°']) {
      final painter = TextPainter(
        text: TextSpan(text: reading, style: figureStyle),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      if (painter.width > figureWidth) {
        figureWidth = painter.width.ceilToDouble();
      }
      painter.dispose();
    }
    final when = dayLabel(l10n, day.at, day.date, today: today);
    // One line box for the row's texts, so each, centred, sits on one
    // baseline: a Chinese day's taller line put 明天 1.3 px under its
    // figures, the smaller chance of rain 0.5 px above them (owner,
    // 2026-11-14). The icons stay centred.
    final line = StrutStyle.fromTextStyle(figureStyle, forceStrutHeight: true);
    // One stop per day, its icons put into words and its two figures named.
    return Semantics(
      container: true,
      label: _forecastLabel(
        l10n,
        when: when,
        condition: day.condition,
        precipProb: (day.precipProb ?? 0) > 0 ? day.precipProb : null,
        temps: [
          l10n.weatherTempLow(_deg(day.low)),
          l10n.weatherTempHigh(_deg(day.high)),
        ],
      ),
      child: ExcludeSemantics(
        child: Padding(
          padding: EdgeInsets.only(
            top: AppSpacing.xs + 2,
            bottom: last ? 0 : AppSpacing.xs + 2,
          ),
          child: Row(
            children: [
              Expanded(
                flex: 4,
                child: Text(
                  when,
                  strutStyle: line,
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
              ),
              WeatherConditionIcon(
                condition: day.condition,
                size: 20,
                color: context.appAccent,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                flex: 2,
                child: Row(
                  children: [
                    if (day.precipProb != null && day.precipProb! > 0) ...[
                      Icon(
                        Icons.water_drop,
                        size: 11,
                        color: context.appAccent,
                      ),
                      Flexible(
                        child: Text(
                          ' ${day.precipProb}%',
                          strutStyle: line,
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: AppTypography.scaled(context, 0.9),
                            color: context.appSecondaryText,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox(
                width: figureWidth,
                child: Text(
                  _deg(day.low),
                  strutStyle: line,
                  textAlign: TextAlign.right,
                  style: TextStyle(color: context.appSecondaryText),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              SizedBox(
                width: figureWidth,
                child: Text(
                  _deg(day.high),
                  strutStyle: line,
                  textAlign: TextAlign.right,
                  style: highStyle,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Legend for the condition icons actually present in the hourly strip. Keeping
/// it forecast-specific avoids showing a large catalogue of irrelevant icons.
class _WeatherLegend extends StatelessWidget {
  const _WeatherLegend({required this.hourly, required this.daily});

  final List<HourlyEntry> hourly;
  final List<DailyEntry> daily;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // Collect the distinct conditions the user can actually see in the panel —
    // both the hourly strip AND the daily forecast — so every rendered icon has
    // a matching legend entry (a condition that only appears in the daily
    // forecast would otherwise be missing here).
    final conditions = <WeatherCondition>[];
    for (final entry in hourly) {
      if (!conditions.contains(entry.condition)) {
        conditions.add(entry.condition);
      }
    }
    for (final entry in daily) {
      if (!conditions.contains(entry.condition)) {
        conditions.add(entry.condition);
      }
    }

    final items = <_LegendItem>[
      for (final condition in conditions)
        _LegendItem(
          iconWidget: WeatherConditionIcon(
            condition: condition,
            size: 15,
            color: context.appAccent,
          ),
          label: weatherConditionLabel(l10n, condition),
        ),
      _LegendItem(
        iconWidget: Icon(Icons.water_drop, size: 15, color: context.appAccent),
        label: l10n.weatherPrecipChance,
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.weatherLegendTitle,
          style: TextStyle(
            fontSize: AppTypography.scaled(context, 0.85),
            color: context.appSecondaryText,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        LayoutBuilder(
          builder: (context, constraints) {
            // Fixed column count so every item aligns by row AND column; a
            // narrow width drops to two columns. Equal-width cells keep icons
            // and labels vertically aligned across rows.
            final cols = constraints.maxWidth < 360 ? 2 : 3;
            const gap = AppSpacing.sm;
            final cellWidth = (constraints.maxWidth - gap * (cols - 1)) / cols;
            return Wrap(
              spacing: gap,
              runSpacing: AppSpacing.sm,
              children: [
                for (final item in items)
                  SizedBox(width: cellWidth, child: item),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.iconWidget, required this.label});

  final Widget iconWidget;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        iconWidget,
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppTypography.scaled(context, 0.85),
              color: context.appSecondaryText,
            ),
          ),
        ),
      ],
    );
  }
}
