import 'dart:convert';
import 'dart:ui' as ui;

import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/services/weather/weather_waqi.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/control_hit_target.dart';
import 'package:buddy/ui/widgets/sources_section.dart';
import 'package:dio/dio.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'support/l10n_host.dart';

class _Launcher extends UrlLauncherPlatform {
  final opened = <String>[];
  final modes = <PreferredLaunchMode>[];
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    modes.add(options.mode);
    return true;
  }
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.body);
  final Object Function(RequestOptions) body;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode(body(options)),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
  @override
  void close({bool force = false}) {}
}

class _FooterTapTargetGuideline extends MinimumTapTargetGuideline {
  const _FooterTapTargetGuideline()
    : super(
        size: const Size(48, 48),
        link: 'DESIGN.md: footer inline exception',
      );

  @override
  bool shouldSkipNode(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.flagsCollection.isLink &&
        data.identifier == 'sources-footer-link') {
      return true;
    }
    if (data.flagsCollection.isLink &&
        !data.flagsCollection.isHidden &&
        (data.hasAction(ui.SemanticsAction.tap) ||
            data.hasAction(ui.SemanticsAction.longPress))) {
      return false;
    }
    return super.shouldSkipNode(node);
  }
}

void main() {
  testWidgets('weather footer uses normal-height runs and attached licences', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        const Center(
          child: SizedBox(
            width: 358,
            child: SourcesSection(
              sources: [
                SourceAttribution(
                  title: 'Open-Meteo',
                  url: 'https://open-meteo.com',
                  contribution: SourceContribution.forecast,
                  licence: 'CC BY 4.0',
                  licenceUrl: 'https://creativecommons.org/licenses/by/4.0/',
                ),
                SourceAttribution(
                  title: 'Photon (OpenStreetMap)',
                  url: 'https://photon.komoot.io',
                  contribution: SourceContribution.placeSearch,
                  licence: '© OpenStreetMap contributors · ODbL',
                  licenceUrl: 'https://www.openstreetmap.org/copyright',
                ),
                SourceAttribution(
                  title: 'WAQI',
                  url: 'https://aqicn.org',
                  contribution: SourceContribution.stationAirQuality,
                  licence: 'WAQI terms',
                  licenceUrl: 'https://aqicn.org/data-platform/tos/',
                ),
              ],
            ),
          ),
        ),
        scaffold: true,
        theme: l10nTheme(),
      ),
    );
    // Ahem is wider than production fonts; pin normal 24px runs, not how
    // many runs its fake glyph widths require. Renders cover real wrapping.
    final runs = find
        .byType(ControlHitTarget)
        .evaluate()
        .map((target) => tester.getRect(find.byWidget(target.widget)).center.dy)
        .toSet()
        .length;
    expect(tester.getSize(find.byType(Wrap)).height, runs * 24);
    final wrap = tester.widget<Wrap>(find.byType(Wrap));
    expect(wrap.spacing, 8);
    expect(wrap.runSpacing, 0);
    expect(
      tester.getRect(find.text('Open-Meteo')).center.dy,
      tester.getRect(find.text('(CC BY 4.0)')).center.dy,
    );
    expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
    expect(find.text('WAQI'), findsOneWidget);
    expect(find.byType(Tooltip), findsNothing);
    expect(find.textContaining('Photon'), findsNothing);
    expect(find.textContaining('WAQI terms'), findsNothing);
    for (final target in find.byType(ControlHitTarget).evaluate()) {
      expect(tester.getSize(find.byWidget(target.widget)).height, 24);
    }
  });
  testWidgets('48px guideline exception does not exempt unrelated links', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      l10nHost(
        Center(
          child: Semantics(
            link: true,
            child: GestureDetector(
              onTap: () {},
              child: const SizedBox(
                width: 100,
                height: 24,
                child: Text('Unrelated link'),
              ),
            ),
          ),
        ),
        scaffold: true,
      ),
    );
    final evaluation = await const _FooterTapTargetGuideline().evaluate(tester);
    expect(evaluation.passed, isFalse);
    semantics.dispose();
  });
  for (final brightness in Brightness.values) {
    test('source link and heading contrast on $brightness canvas', () {
      final canvas = AppColors.canvas(brightness).computeLuminance();
      for (final color in [
        AppColors.accent(brightness),
        AppColors.secondaryText(brightness),
      ]) {
        final ink = color.computeLuminance();
        final ratio = ink > canvas
            ? (ink + .05) / (canvas + .05)
            : (canvas + .05) / (ink + .05);
        expect(ratio, greaterThanOrEqualTo(4.5));
      }
    });
  }
  testWidgets(
    'deduplicates providers and hides metadata with keyboard external links',
    (tester) async {
      final previous = UrlLauncherPlatform.instance;
      final launcher = _Launcher();
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = previous);
      const spot = SourceAttribution(
        title: 'Provider',
        url: 'https://example.org',
        contribution: SourceContribution.spotRate,
        date: '2026-10-29',
      );
      await tester.pumpWidget(
        l10nHost(
          const SourcesSection(
            sources: [
              spot,
              spot,
              SourceAttribution(
                title: 'Provider',
                url: 'https://example.org',
                contribution: SourceContribution.rateHistory,
                date: '2026-10-01',
                endDate: '2026-10-28',
              ),
              SourceAttribution(
                title: 'Unsafe',
                url: 'http://example.net',
                contribution: SourceContribution.citation,
              ),
            ],
          ),
          scaffold: true,
          theme: l10nTheme(),
        ),
      );
      final row = find.byType(InkWell);
      expect(row, findsOneWidget);
      expect(find.byType(Icon), findsNothing);
      expect(find.textContaining('2026-10-29'), findsNothing);
      expect(find.textContaining('2026-10-01'), findsNothing);
      expect(find.text('Unsafe'), findsNothing);
      expect(
        tester.getSize(find.byType(ControlHitTarget)).height,
        greaterThanOrEqualTo(24),
      );
      final semantics = tester.ensureSemantics();
      expect(tester.getSemantics(row).flagsCollection.isLink, isTrue);
      expect(
        tester.getSemantics(row).getSemanticsData().identifier,
        'sources-footer-link',
      );
      await expectLater(
        tester,
        meetsGuideline(const _FooterTapTargetGuideline()),
      );
      await tester.tapAt(tester.getBottomRight(row) - const Offset(8, 8));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focusDecoration =
          tester
                  .widget<DecoratedBox>(
                    find
                        .ancestor(of: row, matching: find.byType(DecoratedBox))
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      expect(
        (focusDecoration.border! as Border).top.color,
        Theme.of(tester.element(row)).colorScheme.primary,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(launcher.opened, ['https://example.org', 'https://example.org']);
      expect(
        launcher.modes.every(
          (mode) => mode == PreferredLaunchMode.externalApplication,
        ),
        isTrue,
      );
      semantics.dispose();
    },
  );

  // XC-45.5: the link's focus border follows the keyboard-highlight mode, as
  // the message chips' fill and ImageViewerButton's outline do: a touch hides
  // it while the link keeps focus, and the next key brings it back.
  testWidgets('XC-45.5 the link\'s focus border shows only after a key', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        const SourcesSection(
          sources: [
            SourceAttribution(
              title: 'Provider',
              url: 'https://example.org',
              contribution: SourceContribution.citation,
            ),
          ],
        ),
        scaffold: true,
        theme: l10nTheme(),
      ),
    );
    final link = find.byType(InkWell);
    Color border() =>
        ((tester
                            .widget<DecoratedBox>(
                              find
                                  .ancestor(
                                    of: link,
                                    matching: find.byType(DecoratedBox),
                                  )
                                  .first,
                            )
                            .decoration
                        as BoxDecoration)
                    .border!
                as Border)
            .top
            .color;
    final primary = Theme.of(tester.element(link)).colorScheme.primary;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(border(), primary, reason: 'after Tab');
    // A touch away from the link: it keeps focus, the mark goes.
    await tester.tapAt(const Offset(4, 500));
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.context, isNotNull);
    expect(border(), Colors.transparent, reason: 'after a touch');
    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(border(), primary, reason: 'after a key');
  });

  testWidgets(
    'distinct licence link opens licence and unknown licence is absent',
    (tester) async {
      final previous = UrlLauncherPlatform.instance;
      final launcher = _Launcher();
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = previous);
      await tester.pumpWidget(
        l10nHost(
          const SourcesSection(
            sources: [
              SourceAttribution(
                title: 'Known',
                url: 'https://example.org',
                contribution: SourceContribution.dictionary,
                licence: 'CC BY 4.0',
                licenceUrl: 'https://creativecommons.org/licenses/by/4.0/',
              ),
              SourceAttribution(
                title: 'Unknown',
                url: 'https://example.net',
                contribution: SourceContribution.citation,
              ),
            ],
          ),
          scaffold: true,
        ),
      );
      final licence = find
          .ancestor(
            of: find.text('(CC BY 4.0)'),
            matching: find.byType(ControlHitTarget),
          )
          .first;
      expect(tester.getSize(licence).height, greaterThanOrEqualTo(24));
      final licencePaint = find
          .ancestor(
            of: find.text('(CC BY 4.0)'),
            matching: find.byType(InkWell),
          )
          .first;
      expect(tester.getSize(licencePaint).height, lessThan(24));
      final licenceHit = tester.getRect(licence);
      await tester.tapAt(Offset(licenceHit.center.dx, licenceHit.top + 1));
      await tester.pump();
      expect(
        launcher.opened.single,
        'https://creativecommons.org/licenses/by/4.0/',
      );
      expect(find.text('(CC BY 4.0)'), findsOneWidget);
    },
  );

  test('Collins provenance is conditional and survives entry persistence', () {
    final entry = YoudaoDictionaryService.parseEnZh({
      'collins_primary': {
        'gramcat': [
          {
            'senses': [
              {'definition': 'a greeting'},
            ],
          },
        ],
      },
    }, 'hello');
    expect(entry.entries.single.sources.single.title, contains('Collins'));
    final restored = YoudaoEntry.fromJson(
      jsonDecode(jsonEncode(entry.toJson())) as Map<String, dynamic>,
    );
    expect(
      restored.entries.single.sources.single.url,
      'https://www.collinsdictionary.com',
    );
    expect(
      restored
          .copyWith(enrichment: const WordEnrichment())
          .withoutEnrichment()
          .entries
          .single
          .sources
          .single
          .url,
      'https://www.collinsdictionary.com',
    );
    expect(
      YoudaoDictionaryService.parseEnZh(
        {},
        'hello',
      ).sources.any((s) => s.title.contains('Collins')),
      isFalse,
    );
  });

  test(
    'Free Dictionary keeps entry-specific URLs and licences through cache wire format',
    () async {
      final dio = Dio()
        ..httpClientAdapter = _Adapter(
          (request) => request.uri.host == 'dict.youdao.com'
              ? <String, Object>{}
              : [
                  {
                    'license': {
                      'name': 'CC BY-SA 3.0',
                      'url': 'https://creativecommons.org/licenses/by-sa/3.0/',
                    },
                    'sourceUrls': ['https://en.wiktionary.org/wiki/hello'],
                    'meanings': [
                      {
                        'partOfSpeech': 'noun',
                        'definitions': [
                          {'definition': 'a greeting'},
                        ],
                      },
                    ],
                  },
                ],
        );
      final entry = (await YoudaoDictionaryService(dio).lookup('hello'))!;
      final restored = YoudaoEntry.fromJson(
        jsonDecode(jsonEncode(entry.toJson())) as Map<String, dynamic>,
      );
      final sources = restored.entries.single.sources;
      expect(sources.any((s) => s.title == 'Free Dictionary API'), isTrue);
      expect(sources.any((s) => s.title.contains('Collins')), isFalse);
      expect(sources.last.url, 'https://en.wiktionary.org/wiki/hello');
      expect(sources.last.licence, 'CC BY-SA 3.0');
      expect(
        sources.last.licenceUrl,
        'https://creativecommons.org/licenses/by-sa/3.0/',
      );
      expect(sources.last.date, isNull);
    },
  );

  test(
    'Weather preserves forecast validity and station observation rather than request time',
    () async {
      final dio = Dio()
        ..httpClientAdapter = _Adapter(
          (request) => request.uri.host == 'api.waqi.info'
              ? {
                  'status': 'ok',
                  'data': {
                    'aqi': 42,
                    'time': {'s': '2026-10-29 15:00:00'},
                  },
                }
              : request.uri.host.contains('air-quality')
              ? {
                  'current': {'us_aqi': 30, 'time': '2026-10-29T14:00'},
                }
              : {
                  'current': {'temperature_2m': 20, 'time': '2026-10-29T14:15'},
                  'daily': {
                    'time': ['2026-10-29', '2026-10-30'],
                    'temperature_2m_max': [20, 21],
                    'temperature_2m_min': [10, 11],
                  },
                },
        );
      final report = (await OpenMeteoClient(dio).fetchReports(
        const GeoCity(name: 'Place', lat: 1, lon: 2, source: GeoSource.photon),
      ))!.metric!;
      expect(report.sources.first.date, '2026-10-29');
      expect(report.sources.first.endDate, '2026-10-30');
      expect(report.sources.first.licence, 'CC BY 4.0');
      expect(report.sources.last.contribution, SourceContribution.placeSearch);
      final aq = await WaqiClient(dio, 'token').fetch(1, 2);
      expect(aq!.observedAt, '2026-10-29 15:00:00');
      final stationReport = report.withAirQuality(
        aq,
        source: WaqiClient.source,
      );
      expect(
        stationReport.sources.any(
          (s) => s.contribution == SourceContribution.modeledAirQuality,
        ),
        isFalse,
      );
      expect(
        stationReport.sources.last.attribution(observedAt: aq.observedAt).date,
        aq.observedAt,
      );
    },
  );

  testWidgets('Weather source section is last after forecast legend', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        WeatherPanel(
          report: const WeatherReport(
            city: 'Place',
            hourly: [
              HourlyEntry(time: '12:00', condition: WeatherCondition.clearDay),
            ],
            sources: [
              WeatherSource(title: 'Open-Meteo', url: 'https://open-meteo.com'),
            ],
          ),
          onRefresh: () {},
          onToggleUnit: () {},
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    final sections = tester
        .widget<Column>(
          find
              .ancestor(
                of: find.byType(SourcesSection),
                matching: find.byType(Column),
              )
              .first,
        )
        .children;
    // The section sits in a semantics container of its own, so a screen
    // reader reads it apart from the forecast above it.
    expect(
      sections[sections.length - 2],
      isA<Semantics>().having((s) => s.child, 'child', isA<SourcesSection>()),
    );
  });
}
