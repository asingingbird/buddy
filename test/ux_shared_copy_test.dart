import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/content_palette.dart';
import 'package:buddy/ui/relative_time.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final locale in ['en', 'zh']) {
    testWidgets('XC18 $locale counts render singular and plural copy', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) {
              final l = AppLocalizations.of(context);
              return Scaffold(
                body: Column(
                  children: [
                    for (final count in [0, 1, 2]) ...[
                      Text(l.modelCount(count)),
                      Text(l.providerTestConnectedModels(count)),
                      Text(l.aboutDeleteAllPartial(count)),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (locale == 'en') {
        expect(find.text('1 model'), findsOneWidget);
        expect(find.text('2 models'), findsOneWidget);
        expect(find.text('Connected · 1 model'), findsOneWidget);
        expect(find.textContaining('1 item could'), findsOneWidget);
        expect(find.textContaining('2 items could'), findsOneWidget);
      } else {
        expect(find.text('1 个模型'), findsOneWidget);
      }
    });

    testWidgets(
      'XC23.08 $locale relative timestamps preserve seven-day dates',
      (tester) async {
        final now = DateTime(2026, 11, 1, 12);
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(locale),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) {
                final l = AppLocalizations.of(context);
                return Scaffold(
                  body: Column(
                    children: [
                      for (final age in [
                        const Duration(seconds: 30),
                        const Duration(minutes: 3),
                        const Duration(hours: 2),
                        const Duration(days: 6),
                        const Duration(days: 7),
                        const Duration(days: 40),
                      ])
                        Text(
                          formatRelativeTime(l, now.subtract(age), now: now),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('2026-10-25'), findsOneWidget);
        expect(find.text('2026-09-22'), findsOneWidget);
        expect(find.text(locale == 'en' ? '6d ago' : '6天前'), findsOneWidget);
      },
    );
  }

  for (final dark in [false, true]) {
    testWidgets(
      'XC23.03 code header and inline use shared palette dark=$dark',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(
              body: AppMarkdown(
                data: '`inline`\n\n```dart\nfinal x = 1;\n```',
                fontSize: 14,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final header = tester.widget<Container>(
          find.byKey(const ValueKey('code-block-header')),
        );
        expect(
          (header.decoration as BoxDecoration).color,
          CodeHighlightPalette.headerSurface(dark: dark),
        );
        final label = tester
            .widgetList<Text>(
              find.descendant(
                of: find.byKey(const ValueKey('code-block-header')),
                matching: find.byType(Text),
              ),
            )
            .first;
        expect(label.style!.color, CodeHighlightPalette.headerInk(dark: dark));
        final inline = tester
            .widgetList<Text>(find.byType(Text))
            .singleWhere((w) => w.textSpan?.toPlainText() == 'inline');
        expect(inline.style!.color, CodeHighlightPalette.inlineInk(dark: dark));
      },
    );
  }

  test('XC17 catalog punctuation follows the conventions', () {
    final en =
        jsonDecode(File('lib/l10n/app_en.arb').readAsStringSync())
            as Map<String, dynamic>;
    final zh =
        jsonDecode(File('lib/l10n/app_zh.arb').readAsStringSync())
            as Map<String, dynamic>;
    for (final key in [
      'modelDisplayNameRequired',
      'modelMaxTokensOpt',
      'modelCapVision',
      'modelCapDocs',
      'modelBrowseEmpty',
      'modelBrowseSttEmpty',
      'modelBrowseTtsEmpty',
      'settingsVoiceStt',
      'settingsVoiceTts',
      'chatAutoReadOn',
      'chatNoProviderBody',
    ]) {
      final value = zh[key] as String;
      // Check prose only: literal API expressions keep their technical syntax.
      expect(value, isNot(contains('(')), reason: key);
      expect(value, isNot(contains(' — ')), reason: key);
      expect(value, isNot(contains('「')), reason: key);
    }
    for (final catalog in [en, zh]) {
      for (final key in ['importChooseEach', 'settingsVoiceBrowseVoices']) {
        expect(catalog[key], isNot(contains('…')));
      }
      for (final entry in catalog.entries) {
        if (entry.key.startsWith('@') || entry.value is! String) continue;
        // Unspaced everywhere (owner, 2026-11-06): `Loading…`, `加载中…`.
        expect(
          entry.value as String,
          isNot(matches(RegExp(r'\s…'))),
          reason: entry.key,
        );
      }
    }
    // The native macOS menus follow the same rule in both languages.
    for (final menu in [
      'macos/Runner/Base.lproj/MainMenu.xib',
      'macos/Runner/zh-Hans.lproj/MainMenu.strings',
    ]) {
      final text = File(menu).readAsStringSync();
      expect(text, contains('…'), reason: menu);
      expect(text, isNot(matches(RegExp(r'\s…'))), reason: menu);
    }
    // A stand-in for a name or value is unspaced too ("Report to…",
    // "向…举报"). No screen builds one from a message with a placeholder and
    // a literal ellipsis, which the catalog check above can't see: such a
    // stand-in is a catalog message of its own.
    final placeholders = RegExp(r'\{\w+[,}]');
    final builders = [
      for (final entry in en.entries)
        if (!entry.key.startsWith('@') &&
            entry.value is String &&
            placeholders.hasMatch(entry.value as String))
          entry.key,
    ];
    final standIn = RegExp('\\.(?:${builders.join('|')})\\([^()]*[\'"]…[\'"]');
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      expect(
        file.readAsStringSync(),
        isNot(matches(standIn)),
        reason: file.path,
      );
    }
    // The guides quote labels and stand-ins the same way.
    for (final file in Directory('website/content').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.md')) continue;
      expect(
        file.readAsStringSync(),
        isNot(matches(RegExp(r'\s…'))),
        reason: file.path,
      );
    }
  });

  test('XC17 Chinese Settings paths and quotes are uniform', () {
    final catalog =
        jsonDecode(File('lib/l10n/app_zh.arb').readAsStringSync())
            as Map<String, dynamic>;
    for (final entry in catalog.entries) {
      if (entry.key.startsWith('@') || entry.value is! String) continue;
      final value = entry.value as String;
      for (final match in RegExp(r'设置 →').allMatches(value)) {
        expect(
          match.start > 0 && value[match.start - 1] == '“',
          isTrue,
          reason: entry.key,
        );
      }
    }
    final l = lookupAppLocalizations(const Locale('zh'));
    expect(l.dictionaryStatusLookingUp('word'), '正在查询“word”…');
    expect(l.modelBrowseEmpty, contains('请使用“添加模型”手动添加。'));
  });

  test('REG17 consumer copy uses the decided search and passphrase terms', () {
    final l = lookupAppLocalizations(const Locale('zh'));
    expect(l.chatWebToggle, '联网访问');
    expect(l.chatWebUnsupported, '联网访问（当前模型无法使用工具）');
    expect(l.workshopToolWebSearch, '联网搜索');
    expect(l.skillLegacyToolsNotImported, contains('“联网访问”'));
    expect(
      File('website/content/zh/settings/backup.md').readAsStringSync(),
      isNot(contains('口令')),
    );
  });

  test('XC15 Chinese copy uses one term per concept', () {
    final zh =
        jsonDecode(File('lib/l10n/app_zh.arb').readAsStringSync())
            as Map<String, dynamic>;
    final texts = <String, String>{
      for (final entry in zh.entries)
        if (!entry.key.startsWith('@') && entry.value is String)
          entry.key: entry.value as String,
      for (final file in Directory(
        'website/content/zh',
      ).listSync(recursive: true).whereType<File>())
        file.path: file.readAsStringSync(),
      'website/mkdocs.yml': File('website/mkdocs.yml').readAsStringSync(),
    };
    for (final MapEntry(:key, :value) in texts.entries) {
      // On-device is 本地 and a voice is 声音 (owner, 2026-11-06).
      for (final dropped in ['设备端', '端侧', '音色']) {
        expect(value, isNot(contains(dropped)), reason: key);
      }
      // The sampling temperature is 随机度; only Convert's unit stays 温度.
      if (key != 'convertCategoryTemperature' && !key.endsWith('convert.md')) {
        expect(value, isNot(contains('温度')), reason: key);
      }
      // The other concepts follow their established term: a provider is 服务商
      // (服务商与模型), the dictionary 词典 (the Lookup tab), Incognito 临时对话
      // (the toggle), reasoning effort 思考强度 (Chat's option), Base URL
      // 基础 URL (the field), Forms 形态 (the Lookup card), the model picker
      // 模型选择器, an image model 图像模型 (Draw's 选择图像模型) and its
      // capabilities 图片生成 and 图片编辑 (the model's checkboxes).
      for (final dropped in [
        '提供商',
        '服务方',
        '字典',
        '隐身模式',
        '思考能力',
        '基础地址',
        '词形',
        '模型选取器',
        '图片模型',
        '图像生成',
        '图像编辑',
      ]) {
        expect(value, isNot(contains(dropped)), reason: key);
      }
      // A list filter is 筛选 (筛选模型…); the providers' safety filter stays 过滤.
      expect(value.replaceAll('安全过滤', ''), isNot(contains('过滤')), reason: key);
      // An OCR model is OCR 模型, as the Providers & models section says
      // (owner, 2026-11-07); speech recognition's 语音识别模型 is another
      // concept. (PP-OCRv6's 检测与识别模型 went with its summary, 64433cff.)
      expect(
        value.replaceAll('语音识别模型', ''),
        isNot(contains('识别模型')),
        reason: key,
      );
      // A new-session button is 新建会话, like 新建智能体 and 新建技能 (owner,
      // 2026-11-07). 新会话 stays the untitled Workshop session's name and a
      // noun in guide prose, so the guides may not quote it as a button.
      if (key != 'workshopNewSessionTitle') {
        final guide = key.contains('/');
        expect(value, isNot(contains(guide ? '**新会话**' : '新会话')), reason: key);
      }
    }
    final l = lookupAppLocalizations(const Locale('zh'));
    expect(l.settingsVoiceBrowseVoices, '浏览声音');
    expect(l.settingsVoiceId, '声音 ID');
    expect(l.workshopNewSession, l.callNewSession);
    expect(l.workshopNewSessionTitle, '新会话');
  });

  test('DOC-I23 English copy uses American spelling', () {
    // The app catalog is American, and so are the English guides, the site's
    // navigation, the Flatpak store text (owner, 2026-11-09) and the legal
    // pages, which the site includes from the repository root.
    final en =
        jsonDecode(File('lib/l10n/app_en.arb').readAsStringSync())
            as Map<String, dynamic>;
    final texts = <String, String>{
      for (final entry in en.entries)
        if (!entry.key.startsWith('@') && entry.value is String)
          entry.key: entry.value as String,
      for (final file in Directory(
        'website/content/en',
      ).listSync(recursive: true).whereType<File>())
        file.path: file.readAsStringSync(),
      'website/mkdocs.yml': File('website/mkdocs.yml').readAsStringSync(),
      'metainfo': File(
        'linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
      ).readAsStringSync(),
      for (final legal in ['PRIVACY.md', 'TERMS.md', 'LICENSE'])
        legal: File(legal).readAsStringSync(),
    };
    // Convert's "Tonne" is the unit's name in American English too.
    final british = RegExp(
      r'\b(?:(?:behaviour|cancell(?:ed|ing)|centr(?:e|es|ed|ing)\b|colour|'
      r'favour|grey|honour|labell|licenc|minimis|neighbour|practis|recognis|'
      r'catalogue|dialogue|defence|judgement)\w*|'
      r'(?:organis|summaris|prioritis|customis|optimis|finalis|initialis|'
      r'normalis|realis|authoris|synchronis|maximis|utilis)(?:e|ed|es|er|ers|ing|ation|ations)\b|'
      r'analys(?:e|ed|es|er|ers|ing)\b|(?:travell|modell)(?:ed|ing|er|ers)\b|'
      r'(?:kilo|centi|milli)?(?:metre|litre)s?\b|programmes?\b|whilst\b|'
      r'wilful\w*|skilful\w*|fulfil(?:s|ment)?\b|enrol(?:s|ment)?\b|'
      r'instalments?\b|'
      // Any other -ise verb (IMP-56), but for the words American English
      // spells with -ise too.
      r'(?!\w*(?:advertis|advis|bruis|chastis|circumcis|compris|compromis|'
      r'concis|cruis|demis|despis|devis|disguis|enterpris|excis|exercis|'
      r'expertis|franchis|improvis|incis|merchandis|paradis|pois|precis|'
      r'premis|promis|rais|repris|revis|sunris|supervis|surmis|surpris|'
      r'televis|tortois|treatis|turquois|upris|wis)(?:e|ed|es|ing|ations?)\b)'
      r'\w{3,}is(?:e|ed|es|ing|ations?)\b)',
      caseSensitive: false,
    );
    for (final word in const [
      'wilful',
      'wilfully',
      'skilful',
      'fulfil',
      'fulfils',
      'fulfilment',
      'enrol',
      'enrols',
      'enrolment',
      'instalment',
      'authorise',
      'synchronise',
      'maximise',
      'utilise',
      'apologise',
      'emphasised',
      'criticising',
      'categorises',
      'standardisation',
      'baptise',
    ]) {
      expect(british.hasMatch(word), isTrue, reason: 'guard must reject $word');
    }
    for (final word in const [
      'advertising',
      'advised',
      'exercise',
      'compromised',
      'otherwise',
      'praise',
      'promise',
      'revised',
      'sunrise',
      'surprising',
      'improvisation',
      'fulfill',
      'fulfillment',
      'enrollment',
      'installment',
      'analysis',
      'revision',
    ]) {
      expect(british.hasMatch(word), isFalse, reason: 'guard must keep $word');
    }
    final found = {
      for (final MapEntry(:key, :value) in texts.entries)
        if (british.hasMatch(value))
          key: [for (final match in british.allMatches(value)) match[0]],
    };
    expect(found, isEmpty);
  });

  test('DOC-T18 Chinese guides use 点击 and 接口 consistently', () {
    // The app's term for a tap or click (wording-1; da21b182).
    final found = [
      for (final file in Directory(
        'website/content/zh',
      ).listSync(recursive: true).whereType<File>())
        if (RegExp(r'点按|轻点|端点').hasMatch(file.readAsStringSync())) file.path,
    ];
    expect(found, isEmpty);
  });
}
