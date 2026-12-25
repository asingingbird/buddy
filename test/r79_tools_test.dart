import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

String source(String file) => File('lib/$file').readAsStringSync();
Map<String, dynamic> catalog(String language) =>
    jsonDecode(source('l10n/app_$language.arb')) as Map<String, dynamic>;

void main() {
  test('TOOLS-41 all result and copy figures use regional output', () {
    final screen = source('features/convert/convert_screen.dart');
    expect(
      RegExp(r'regionalFigure\(UnitConverter.format').allMatches(screen).length,
      7,
    );
    expect(
      source('features/convert/rate_sparkline.dart'),
      contains('final formatter = regionNumberFormat()'),
    );
  });
  test('TOOLS-42.4 both loading surfaces exclude stale figures', () {
    final screen = source('features/convert/convert_screen.dart');
    expect(screen, contains('excluding: loading'));
    expect(RegExp(r'label: .*commonLoading').allMatches(screen).length, 2);
  });
  test('TOOLS-42.8-12 exact owner wording in both catalogs', () {
    final en = catalog('en'), zh = catalog('zh');
    expect(zh['weatherLoadingCity'], '正在获取 {city} 的天气…');
    expect(zh['convertCurrencyRowSpoken'], '{code} · {name}，{region}');
    expect(en['convertCurrencyRowSpoken'], '{code} · {name}, {region}');
    expect(
      en['dictionaryDailySentenceFailed'],
      'Couldn’t get a sentence just now. Tap New sentence to try again.',
    );
    expect(zh['dictionaryDailySentenceFailed'], '现在无法获取句子，点击“换一句”重试。');
    expect(en['convertRefreshRate'], 'Refresh exchange rate');
    expect(en['weatherTokenHint'], 'Paste your token');
    expect(
      source('features/convert/currency_picker.dart'),
      contains('l10n.convertCurrencyRowSpoken(code, name, region)'),
    );
  });
  test('TOOLS-42.13 report column and retry inset', () {
    final weather = source('features/weather/weather_screen.dart');
    expect(weather, contains('state.report != null,'));
    expect(
      weather,
      contains('maxWidth: capped ? 600 + 2 * AppSpacing.md : double.infinity'),
    );
    expect(
      weather,
      contains(
        'padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md)',
      ),
    );
    expect(weather, contains('_inReportColumn('));
  });
  test('TOOLS-42.14 last forecast row loses bottom padding', () {
    final panel = source('features/weather/weather_panel.dart');
    expect(panel, contains('last: i == report.daily.length - 1'));
    expect(panel, contains('bottom: last ? 0 : AppSpacing.xs + 2'));
  });
  test('TOOLS-42.15 only finished visible answer loses bottom inset', () {
    expect(
      source('features/dictionary/dictionary_screen.dart'),
      contains(
        'markdown.isNotEmpty && !pending && !hidden ? 0 : AppSpacing.md',
      ),
    );
  });
  test('XC-61.10 both note actions name the folded title', () {
    final scribe = source('features/scribe/scribe_screen.dart');
    expect(scribe, contains('historyRenameNamed(_foldedTitle)'));
    expect(scribe, contains('historyDeleteNamed(_foldedTitle)'));
  });
  test('XC-61.3 each library row group clears side system bars', () {
    expect(
      source('features/agents/agents_screen.dart'),
      contains('SliverSafeArea('),
    );
    expect(source('features/agents/skills_screen.dart'), contains('SafeArea('));
    expect(
      source('features/settings/mcp/mcp_servers_screen.dart'),
      contains('child: _ServerRow(config: server)'),
    );
  });
  test('XC-61.6 status labels force a common line box', () {
    expect(
      source('ui/widgets/capability_bar.dart'),
      contains('forceStrutHeight: true'),
    );
  });
}
