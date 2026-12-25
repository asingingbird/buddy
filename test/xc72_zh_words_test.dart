import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/ui/activity_names.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

/// The twenty-third review's wording lines the owner answered on
/// 2026-11-28 that name one thing one way in the catalog and the guides:
/// XC-72 line 8 (the top bar), line 10 (Lookup's model) and line 11 (the
/// OCR tool, OCR in Chinese too).
void main() {
  /// The Chinese catalog's messages, by key.
  Map<String, String> zhCatalog() {
    final raw =
        jsonDecode(File('lib/l10n/app_zh.arb').readAsStringSync())
            as Map<String, dynamic>;
    return {
      for (final e in raw.entries)
        if (!e.key.startsWith('@') && e.value is String)
          e.key: e.value as String,
    };
  }

  /// Every Chinese guide page, by path.
  Map<String, String> zhGuides() => {
    for (final f in Directory('website/content/zh').listSync(recursive: true))
      if (f is File && f.path.endsWith('.md')) f.path: f.readAsStringSync(),
  };

  group('XC-72.8 A: the top bar is 顶部栏 in Chinese, never 顶栏', () {
    test('Call at Free talk names its bar one way', () {
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(zh.callLevelFree, '像在聊天中一样畅谈任何话题，顶部栏提供聊天的各项选项。不教学，没有提示，也不做检查。');
      expect(zh.callModelsFreeTalk, '自由对话使用顶部栏中的模型和选项，不做任何检查。这里的模型用于教学难度。');
      expect(zh.toolErrorNoModel, '请先在顶部栏选择一个模型。');
      expect(zh.callErrorEmptyReplyFreeTalk, '模型没有返回任何回复。请在顶部栏换一个模型。');
    });

    test('no zh message, zh guide or DESIGN.md says 顶栏', () {
      expect([
        for (final e in zhCatalog().entries)
          if (e.value.contains('顶栏')) e.key,
      ], isEmpty);
      final guides = zhGuides();
      expect([
        for (final e in guides.entries)
          if (e.value.contains('顶栏')) e.key,
      ], isEmpty);
      expect(File('DESIGN.md').readAsStringSync(), isNot(contains('顶栏')));
      // The three guides that said 顶栏 now say 顶部栏.
      for (final page in [
        'tools/call.md',
        'settings/mcp-servers.md',
        'settings/web-search.md',
      ]) {
        expect(
          guides['website/content/zh/$page'],
          contains('顶部栏'),
          reason: page,
        );
      }
    });

    // XC-73 line 8 (twenty-fourth review): two guides still had other names
    // for the top bar, 应用栏 three times in Settings' pop-up paragraph and
    // 顶部工具栏 in Translate's keyboard fold (the app bar folds there); both
    // say 顶部栏 now, and the same English sentences say "top bar", as the
    // other guides do, where they said "app bar" and "the toolbar".
    test('no zh message or guide says 应用栏 or 顶部工具栏', () {
      final guides = zhGuides();
      for (final old in ['应用栏', '顶部工具栏']) {
        expect(
          [
            for (final e in zhCatalog().entries)
              if (e.value.contains(old)) e.key,
          ],
          isEmpty,
          reason: old,
        );
        expect(
          [
            for (final e in guides.entries)
              if (e.value.contains(old)) e.key,
          ],
          isEmpty,
          reason: old,
        );
        expect(File('DESIGN.md').readAsStringSync(), isNot(contains(old)));
      }
      final settings = guides['website/content/zh/settings/index.md']!;
      expect(settings, contains('弹出消息显示在完整顶部栏下方'));
      expect(settings, contains('顶部栏与键盘之间放不下'));
      expect(settings, contains('消息会上移并盖住顶部栏'));
      expect(
        guides['website/content/zh/tools/translate.md'],
        contains('仍看不到正在输入的文字时，顶部栏也会收起'),
      );
      String en(String page) =>
          File('website/content/en/$page').readAsStringSync();
      expect(en('settings/index.md'), contains('below the complete top bar,'));
      expect(
        en('tools/translate.md'),
        contains('the language bar folds, and the top bar too'),
      );
      expect([
        for (final f in Directory(
          'website/content/en',
        ).listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.md') &&
              f.readAsStringSync().toLowerCase().contains('app bar'))
            f.path,
      ], isEmpty);
    });
  });

  // The owner's note on XC-72.11 (2026-11-28): "use OCR, even for
  // chinese". The tool was 识别 on its tab, its page and its guide, and OCR
  // in a Settings note and three guide pages; now Chinese names it OCR
  // wherever English does, and 识别 stays only as the verb (识别文字, 视觉识别).
  group('XC-72.11 note: the OCR tool is OCR in Chinese too', () {
    final zh = lookupAppLocalizations(const Locale('zh'));
    final en = lookupAppLocalizations(const Locale('en'));

    test('its tab, its Tools tile and its busy name say OCR', () {
      expect(zh.navOcr, 'OCR');
      expect(navLabelOf(zh, navDestinationOf('ocr')!), 'OCR');
      expect(activityNames(zh, [Activity.ocr]), 'OCR');
      expect(
        zh.quitBusyBody(activityNames(zh, [Activity.translate, Activity.ocr])),
        '正在运行：翻译、OCR。退出会中断未完成的任务。',
      );
      expect(zh.ocrModelPpOcrV6Notes, contains('可在 OCR 中选择视觉模型'));
    });

    test('every zh message whose English names OCR names it OCR', () {
      final ocr = RegExp(r'(?<![-A-Za-z])OCR(?![-A-Za-z])');
      final enCatalog =
          jsonDecode(File('lib/l10n/app_en.arb').readAsStringSync())
              as Map<String, dynamic>;
      final zhMessages = zhCatalog();
      final named = [
        for (final e in enCatalog.entries)
          if (!e.key.startsWith('@') &&
              e.value is String &&
              ocr.hasMatch(e.value as String))
            e.key,
      ];
      expect(named, contains('navOcr'));
      expect([
        for (final key in named)
          if (!ocr.hasMatch(zhMessages[key]!)) key,
      ], isEmpty);
    });

    test('a spoken Add or Remove name spaces OCR from the Chinese', () {
      expect(zh.navigationAddTool(zh.navOcr), '将 OCR 添加到导航栏');
      expect(zh.navigationRemoveTool(zh.navOcr), '从导航栏移除 OCR');
      expect(zh.navigationRemoveTool(zh.navDraw), '从导航栏移除 画图');
      expect(en.navigationAddTool(en.navOcr), 'Add OCR to navigation');
    });

    test('the zh guides and their nav name the tool OCR', () {
      final guides = zhGuides();
      String page(String path) => guides['website/content/zh/$path']!;
      // The tool's own page, its menu entry and its section.
      expect(page('tools/ocr.md'), startsWith('# OCR\n'));
      expect(page('tools/ocr.md'), contains('OCR 可以从照片、截图或扫描页面中提取文字'));
      expect(
        File('website/mkdocs.yml').readAsStringSync(),
        contains('            OCR: OCR\n'),
      );
      expect(page('index.md'), contains('- **OCR** —— 从照片或截图中提取文字'));
      expect(page('index.md'), contains('语音输入、朗读和 OCR 还可以使用'));
      expect(page('on-device.md'), contains('用于语音和 OCR 的本地模型'));
      expect(page('on-device.md'), contains('### OCR { #ocr }'));
      expect(
        page('on-device.md'),
        contains('用于在 [OCR](tools/ocr.md) 和图片翻译中读取图片里的文字'),
      );
      expect(page('on-device.md'), contains('OCR 界面的下载提醒'));
      expect(
        page('on-device.md'),
        contains('- **OCR**：点击 [OCR](tools/ocr.md) 顶部的模型名称'),
      );
      expect(page('getting-started.md'), contains('翻译、OCR、写作或词典中的**朗读**'));
      expect(page('getting-started.md'), contains('为 OCR、翻译或画图参考图选择图片'));
      expect(page('getting-started.md'), contains('OCR 工具中正在识别的图片'));
      expect(page('settings/backup.md'), contains('OCR 工具中正在识别的图片'));
      expect(page('providers.md'), contains('在聊天中添加图片，用于 OCR |'));
      expect(page('providers.md'), contains('写作、OCR、工坊'));
      // Already OCR: the privacy, providers and backup pages.
      expect(page('privacy.md'), contains('对话摘要、OCR 和画图中的'));
      expect(page('providers.md'), contains('OCR 工具的视觉识别'));
      expect(page('settings/backup.md'), contains('翻译和 OCR 各保留的 50 张图片'));
      // Nowhere is the tool 识别 any more; 识别 stays a verb.
      for (final old in [
        '# 识别',
        '**识别**',
        '[识别](',
        '识别工具',
        '识别界面',
        '翻译、识别',
        '、识别、',
        '为识别',
        '用于识别 |',
        '和文字识别还',
        '语音和文字识别的',
      ]) {
        expect(
          [
            for (final e in guides.entries)
              if (e.value.contains(old)) e.key,
          ],
          isEmpty,
          reason: old,
        );
      }
      expect(page('tools/ocr.md'), contains('**识别的文字**'));
    });

    // ZH-SHIBIE-LEFT (owner, 2026-11-29, B): the two places left saying
    // 识别 for the act, where the English says OCR, say OCR too; the
    // on-device errors keep 本地文字识别, as their English says "text
    // recognition".
    test('ZH-SHIBIE-LEFT B: OCR where the English says OCR', () {
      final quitEn = File(
        'website/content/en/getting-started.md',
      ).readAsStringSync();
      final quitZh = zhGuides()['website/content/zh/getting-started.md']!;
      expect(quitEn, contains('(OCR in a Translate image card too)'));
      expect(quitZh, contains('正在处理的写作或翻译（包括翻译图片卡片中的 OCR）'));
      expect(quitZh, isNot(contains('翻译图片卡片中的识别')));

      /// The camera's permission text in an iOS strings file.
      String camera(String lproj) =>
          RegExp(r'"NSCameraUsageDescription" = "([^"]*)";').firstMatch(
            File('ios/Runner/$lproj/InfoPlist.strings').readAsStringSync(),
          )![1]!;
      expect(
        camera('en.lproj'),
        'Buddy uses the camera for chat and drawing attachments, OCR and '
        'image translation.',
      );
      expect(camera('zh-Hans.lproj'), 'Buddy 使用相机拍摄聊天和画图附件、进行 OCR 及翻译图片。');

      // Their English says text recognition, not OCR: 本地文字识别 stays.
      for (final (said, english) in [
        (zh.ocrErrorOcrUnavailable, en.ocrErrorOcrUnavailable),
        (zh.translateErrorOcrUnavailable, en.translateErrorOcrUnavailable),
        (
          zh.ocrErrorUnsupportedOs('15.5', '14.0'),
          en.ocrErrorUnsupportedOs('15.5', '14.0'),
        ),
        (
          zh.ocrErrorUnsupportedOsUseVision('15.5', '14.0'),
          en.ocrErrorUnsupportedOsUseVision('15.5', '14.0'),
        ),
      ]) {
        expect(said, startsWith('本地文字识别需要'));
        expect(english, startsWith('On-device text recognition'));
      }
    });

    for (final (name, size) in const [
      ('390', Size(390, 844)),
      ('1280', Size(1280, 800)),
    ]) {
      testWidgets('$name px: the zh bar or rail and the Tools page say OCR', (
        tester,
      ) async {
        FlutterSecureStorage.setMockInitialValues({});
        final db = (await tester.runAsync(returningUserDatabase))!;
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        await tester.runAsync(() async {
          final nav = container.read(navConfigProvider.notifier);
          await nav.load();
          // Room on a phone's bar: OCR takes Draw's place.
          await nav.hide('draw');
          await nav.show('ocr');
        });
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: l10nRouterHost(
              container.read(routerProvider),
              locale: const Locale('zh'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final ocr = tester.widget<NavRailButton>(
          find.byWidgetPredicate(
            (w) => w is NavRailButton && w.item.id == 'ocr',
          ),
        );
        expect(ocr.item.label, 'OCR');
        expect(find.text('识别'), findsNothing);

        container.read(routerProvider).go('/tools');
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ToolTile),
            matching: find.text('OCR'),
          ),
          findsOneWidget,
        );
        expect(find.text('识别'), findsNothing);

        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          container.dispose();
          await db.close();
        });
      });
    }
  });

  group('XC-72.10 A: Lookup\'s model is the Lookup model, 词典模型', () {
    test('the picker title names the tool, in en and zh', () {
      expect(
        lookupAppLocalizations(const Locale('en')).dictionaryModelTitle,
        'Lookup model',
      );
      expect(
        lookupAppLocalizations(const Locale('zh')).dictionaryModelTitle,
        '词典模型',
      );
    });

    test('the zh guides call it 词典模型, never 查词模型', () {
      final guides = zhGuides();
      expect([
        for (final e in guides.entries)
          if (e.value.contains('查词模型')) e.key,
      ], isEmpty);
      final lookup = guides['website/content/zh/tools/lookup.md']!;
      expect('词典模型'.allMatches(lookup).length, 4);
      // The privacy page's DOC-W08 A text, as it was.
      expect(
        guides['website/content/zh/privacy.md'],
        contains('| 查询单词 | 有道词典、Free Dictionary API 及你配置的词典模型；'),
      );
    });
  });
}
