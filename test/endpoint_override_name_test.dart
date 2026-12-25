import 'dart:convert';
import 'dart:io';

import 'package:buddy/features/settings/backup/widgets/destination_consent_tile.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A search engine's Endpoint override has one name wherever the user meets
/// it: its field's, "Endpoint override" / 自定义接口地址 (DESIGN.md's one name
/// per thing; the owner's XC-73.11 B, 2026-11-30). The restore's address
/// review called it "Stored override" / 保存的覆盖地址, the field's pop-ups
/// "override URL" / 自定义地址, and an engine that needs one "a custom
/// endpoint" in English. The line beside its switch, which a screen reader
/// reads the switch by, said "Using your custom endpoint" / 正在使用你的自定义
/// 接口 (the owner's SE-XC-73.11 B, 2026-12-01).
void main() {
  Map<String, dynamic> load(String locale) =>
      jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync())
          as Map<String, dynamic>;

  const keys = [
    'webSearchEndpointOverride',
    'backupDestinationOverride',
    'webSearchOverrideSaved',
    'webSearchOverrideCleared',
    'webSearchNeedsEndpoint',
    'webSearchCustomEndpoint',
  ];

  test('every message that names the override uses the field\'s name', () {
    final en = load('en');
    final zh = load('zh');
    for (final key in keys) {
      expect(
        (en[key] as String).toLowerCase(),
        contains('endpoint override'),
        reason: 'en $key',
      );
      expect(zh[key] as String, contains('自定义接口地址'), reason: 'zh $key');
    }
    expect(
      en['backupDestinationOverride'],
      'Endpoint override: {oldUrl} → {newUrl}\n'
      'Enabled: {oldState} → {newState}',
    );
    expect(
      zh['backupDestinationOverride'],
      '自定义接口地址：{oldUrl} → {newUrl}\n启用状态：{oldState} → {newState}',
    );
    expect(
      en['webSearchOverrideSaved'],
      'Saved the endpoint override for '
      '{engine}',
    );
    expect(
      en['webSearchOverrideCleared'],
      'Cleared the endpoint override '
      'for {engine}',
    );
    expect(zh['webSearchOverrideSaved'], '已保存 {engine} 的自定义接口地址');
    expect(zh['webSearchOverrideCleared'], '已清除 {engine} 的自定义接口地址');
    expect(
      en['webSearchNeedsEndpoint'],
      'Off — this engine needs an endpoint override',
    );
    expect(zh['webSearchNeedsEndpoint'], '已关闭——此引擎需要自定义接口地址');
    // The switch's status line with the override on, and the switch's
    // label: the field's name too (SE-XC-73.11 B). Off, it names the
    // engine's own address, not the field, and stays.
    expect(en['webSearchCustomEndpoint'], 'Using your endpoint override');
    expect(zh['webSearchCustomEndpoint'], '正在使用你的自定义接口地址');
    expect(en['webSearchOfficialEndpoint'], 'Using the official endpoint');
    expect(zh['webSearchOfficialEndpoint'], '正在使用官方接口');
    // None of the other names is left in a message.
    for (final entry in en.entries) {
      if (entry.key.startsWith('@') || entry.value is! String) continue;
      final text = entry.value as String;
      for (final other in [
        'Stored override',
        'override URL',
        'custom endpoint',
      ]) {
        expect(text, isNot(contains(other)), reason: 'en ${entry.key}');
      }
    }
    for (final entry in zh.entries) {
      if (entry.key.startsWith('@') || entry.value is! String) continue;
      final text = entry.value as String;
      expect(text, isNot(contains('覆盖地址')), reason: 'zh ${entry.key}');
      expect(text, isNot(contains('的自定义地址')), reason: 'zh ${entry.key}');
      expect(
        text,
        isNot(contains(RegExp('自定义接口(?!地址)'))),
        reason: 'zh ${entry.key}',
      );
    }
  });

  // The Web access guides head the override's section with the field's
  // name too, and keep the anchor it had as "Custom endpoint", so a link
  // to it still lands there (DOC-AB51, found 2026-12-01 by dec2-settings).
  test('the Web access guides head its section with the field\'s name, '
      'at its old anchor', () {
    for (final (locale, heading) in const [
      ('en', '## Endpoint override { #custom-endpoint }'),
      ('zh', '## 自定义接口地址 { #custom-endpoint }'),
    ]) {
      final lines = File(
        'website/content/$locale/settings/web-search.md',
      ).readAsLinesSync();
      expect(lines, contains(heading), reason: locale);
      for (final line in lines.where((l) => l.startsWith('#'))) {
        expect(
          line.toLowerCase(),
          isNot(contains('custom endpoint')),
          reason: locale,
        );
        expect(line, isNot(contains(RegExp('自定义接口(?!地址)'))), reason: locale);
      }
    }
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('the restore\'s address review names a search engine\'s '
        'override by its field (${locale.languageCode})', (tester) async {
      const change = BackupDestinationChange(
        kind: 'search',
        id: 'exa',
        name: 'Exa',
        oldUrl: 'https://api.exa.ai/search',
        newUrl: 'https://relay.example.com/search',
        newOverride: 'https://relay.example.com/search',
        newOverrideEnabled: true,
      );
      await tester.pumpWidget(
        l10nHost(
          ListView(
            children: [
              DestinationConsentTile(
                change: change,
                approved: false,
                onChanged: (_) {},
              ),
            ],
          ),
          locale: locale,
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          locale.languageCode == 'en'
              ? 'Endpoint override: Official endpoint → '
                    'https://relay.example.com/search\nEnabled: Off → On'
              : '自定义接口地址：官方接口 → https://relay.example.com/search\n'
                    '启用状态：关闭 → 开启',
        ),
        findsOneWidget,
      );
    });
  }
}
