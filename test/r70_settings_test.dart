import 'dart:convert';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/linked_text.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:buddy/ui/widgets/settings_paths.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

// The fourteenth review's Settings cards (owner, 2026-11-15): Notifications
// second in Settings (REG-263.21 B), the web-search key notices and tooltips
// naming what the page can do (SET-39.1 B), and the font reset naming where
// to pick another font, its Settings path wrapping whole (REG-263.22 B).

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

/// Android's 24 dp status and gesture bars (the window is at 1×).
const _bars = FakeViewPadding(top: 24, bottom: 24);

/// [notices] saved in the store, as a restart finds them.
Future<void> Function(ProviderContainer) _seed(List<AppNotification> notices) =>
    (c) => c
        .read(settingsRepoProvider)
        .setString(
          'notifications.unread',
          jsonEncode([for (final n in notices) n.toJson()]),
        );

AppNotification _notice(int id, String message, {NotificationAction? action}) =>
    AppNotification(
      id: id,
      message: message,
      level: NotificationLevel.warning,
      at: DateTime(2026, 11, 15, 9).add(Duration(minutes: id)),
      action: action,
    );

/// [text] as a paragraph draws it, without the joiners a Settings path is
/// drawn with.
String _shown(String text) =>
    text.replaceAll(RegExp('[\u2060\u200b]'), '').replaceAll('\u00a0', ' ');

/// The paragraph that draws [message].
RenderParagraph _paragraph(WidgetTester tester, String message) =>
    tester.renderObject<RenderParagraph>(
      find.byWidgetPredicate(
        (w) =>
            w is RichText &&
            _shown(w.text.toPlainText(includeSemanticsLabels: false)) ==
                message,
      ),
    );

/// The lines (by their start offsets) [phrase]'s characters are drawn on in
/// [paragraph], whichever joiners it is drawn with; laid out again with the
/// paragraph's own settings, as a [RenderParagraph] gives no line boundary.
Set<int> _linesOf(RenderParagraph paragraph, String phrase) {
  final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
  // Map the phrase's characters to the drawn text's offsets.
  final offsets = <int>[];
  final at = _shown(text).indexOf(phrase);
  expect(at, greaterThanOrEqualTo(0), reason: '$phrase in $text');
  var drawn = 0;
  var plain = 0;
  while (offsets.length < phrase.length) {
    if (text[drawn] != '\u2060' && text[drawn] != '\u200b') {
      if (plain >= at) offsets.add(drawn);
      plain++;
    }
    drawn++;
  }
  final painter = TextPainter(
    text: paragraph.text,
    textDirection: paragraph.textDirection,
    textScaler: paragraph.textScaler,
    locale: paragraph.locale,
    strutStyle: paragraph.strutStyle,
  )..layout(maxWidth: paragraph.constraints.maxWidth);
  final lines = {
    for (final i in offsets)
      painter.getLineBoundary(TextPosition(offset: i)).start,
  };
  painter.dispose();
  return lines;
}

/// [paragraph]'s lines as written (without the joiners), laid out again
/// with its own settings.
List<String> _lineTexts(RenderParagraph paragraph) {
  final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
  final painter = TextPainter(
    text: paragraph.text,
    textDirection: paragraph.textDirection,
    textScaler: paragraph.textScaler,
    locale: paragraph.locale,
    strutStyle: paragraph.strutStyle,
  )..layout(maxWidth: paragraph.constraints.maxWidth);
  // Each character under the line it starts on.
  final lines = <int, StringBuffer>{};
  for (var i = 0; i < text.length; i++) {
    final start = painter.getLineBoundary(TextPosition(offset: i)).start;
    (lines[start] ??= StringBuffer()).write(text[i]);
  }
  painter.dispose();
  return [for (final line in lines.values) _shown('$line')];
}

/// What breaks the rules for Settings paths in [paragraph], which draws
/// [message]: an English word split across lines; a line starting with ” 。
/// or ending with “ where each path fits a line with its quotes and stop;
/// a path split though it fits a line (a Chinese path alone, an English one
/// with its stop, which breaks at a space rather than leave a lone “.”).
List<String> _pathProblems(
  RenderParagraph paragraph,
  String message,
  String tag,
) {
  final problems = <String>[];
  double width(String text) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: paragraph.text.style?.copyWith(fontWeight: FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
      textScaler: paragraph.textScaler,
    )..layout();
    final w = painter.width;
    painter.dispose();
    return w;
  }

  // 4 px of margin for the quotes' and arrow's fallback fonts.
  final line = paragraph.constraints.maxWidth - 4;
  var unitsFit = true;
  for (final path in settingsPathRanges(message)) {
    final phrase = path.textInside(message);
    // The path with the quote that opens it and the closing quotes and
    // punctuation after it.
    var start = path.start;
    var end = path.end;
    if (start > 0 && '“‘（('.contains(message[start - 1])) start--;
    while (end < message.length && '”’）)。，、；：！？.,;:!?'.contains(message[end])) {
      end++;
    }
    final unit = message.substring(start, end);
    if (width(unit) > line) unitsFit = false;
    final latin = !RegExp('[\u4e00-\u9fff]').hasMatch(phrase);
    if (width(latin ? unit : phrase) <= line &&
        _linesOf(paragraph, phrase).length > 1) {
      problems.add('$tag “$phrase” fits but is split');
    }
  }
  final lines = _lineTexts(paragraph);
  for (var j = 0; j < lines.length; j++) {
    final text = lines[j].trim();
    // Where a line can't hold a path with its quotes, a quote or stop beside
    // it may stand at a line's edge; nothing else may.
    if (unitsFit && text.startsWith(RegExp('[”’。，、.,]'))) {
      problems.add('$tag line $j starts “$text”');
    }
    if (unitsFit && (text.endsWith('“') || text.endsWith('‘'))) {
      problems.add('$tag line $j ends “$text”');
    }
    // A word wider than the line itself (“automatically” in a 320 px pop-up
    // at ×2) has to split; nothing narrower may.
    final tail = RegExp(r'[A-Za-z]+$').firstMatch(lines[j > 0 ? j - 1 : 0]);
    final head = RegExp(r'^[A-Za-z]+').firstMatch(lines[j]);
    if (j > 0 &&
        tail != null &&
        head != null &&
        width('${tail[0]}${head[0]}') <= line) {
      problems.add('$tag splits “${lines[j - 1]}|${lines[j]}”');
    }
  }
  return problems;
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  group('REG-263.21 B: Notifications is second, under General', () {
    final three = _seed([
      for (var i = 0; i < 3; i++) _notice(i, 'Saved notice $i.'),
    ]);
    for (final size in const [Size(390, 844), Size(360, 780), Size(320, 640)]) {
      for (final (locale, count) in [
        (const Locale('en'), '3 alerts'),
        (const Locale('zh'), '3 条提醒'),
      ]) {
        testWidgets('${size.width.toInt()} × ${size.height.toInt()} '
            '(${locale.languageCode}): its count is on screen, above the '
            'bar, without scrolling', (tester) async {
          final c = await pumpApp(
            tester,
            size: size,
            padding: _bars,
            locale: locale,
            seed: three,
          );
          await go(tester, c, '/settings');
          // The rows: each keeps 72 px, a shorter tile centred in it (owner,
          // 2026-11-27, SET-51.17 A), so General's wrapped tile ends inside
          // its row.
          final row = find.ancestor(
            of: find.byIcon(AppIcons.settingsNotifications),
            matching: find.byType(FilledMinRow),
          );
          final general = find.ancestor(
            of: find.byIcon(AppIcons.settingsGeneral),
            matching: find.byType(FilledMinRow),
          );
          // Right under General.
          expect(tester.getRect(row).top, tester.getRect(general).bottom);
          final shown = tester.getRect(
            find.descendant(of: row, matching: find.text(count)),
          );
          final list = tester.getRect(
            find.descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(ListView),
            ),
          );
          final bar = tester.getRect(
            find.byWidgetPredicate(
              (w) => w is NavRailButton && w.item.id == 'settings',
            ),
          );
          expect(shown.top, greaterThanOrEqualTo(list.top));
          expect(shown.bottom, lessThanOrEqualTo(list.bottom));
          expect(shown.bottom, lessThan(bar.top));
        });
      }
    }
  });

  group('SET-39.1 B: the key notices and tooltips name what the page does', () {
    test('the rejected key: remove it and add a working one', () {
      expect(
        _en.webSearchKeyInvalidNotice('Perplexity'),
        'Perplexity: a key is invalid or expired and was disabled. Remove it '
        'and add a working key in Settings → Web access.',
      );
      expect(
        _zh.webSearchKeyInvalidNotice('Perplexity'),
        'Perplexity：某个密钥无效或已过期并被停用。请在“设置 → 联网访问”中删除它，'
        '并添加一个可用的密钥。',
      );
      expect(
        _en.webSearchKeyInvalidTooltip(_en.webSearchInvalidKey),
        'Invalid key — disabled. Replacing the key fixes it; a re-check will '
        'not.',
      );
      expect(
        _zh.webSearchKeyInvalidTooltip(_zh.webSearchInvalidKey),
        '无效的密钥——已停用。换用新的密钥即可恢复，重新检查无效。',
      );
      expect(
        _en.webSearchInvalidBanner,
        'A key is invalid or expired and is disabled. Remove it and add a '
        'working key below.',
      );
      expect(_zh.webSearchInvalidBanner, '有密钥无效或已过期并被停用，请在下方删除它，并添加一个可用的密钥。');
    });

    test('the key at its limit: re-check it', () {
      expect(
        _en.webSearchKeyLimitNotice('Perplexity'),
        'Perplexity: a key hit its usage limit and was disabled. Re-check it '
        'in Settings → Web access to retry.',
      );
      expect(
        _zh.webSearchKeyLimitNotice('Perplexity'),
        'Perplexity：某个密钥已达使用上限并被停用。请在“设置 → 联网访问”中重新检查以重试。',
      );
    });
  });

  group('REG-263.22 B: the font reset names where to pick another font', () {
    for (final (l10n, message, phrase, page) in [
      (
        _en,
        _en.fontResetEnglish('AR PL UKai CN'),
        'Settings → General',
        'General',
      ),
      (_zh, _zh.fontResetChinese('Noto Serif'), '设置 → 通用', '通用'),
    ]) {
      final lang = l10n.localeName;
      for (final size in const [Size(320, 640), Size(390, 844)]) {
        testWidgets('${size.width.toInt()} px ($lang): in Notifications the '
            'path is the link, on one line, read as written', (tester) async {
          final semantics = tester.ensureSemantics();
          final c = await pumpApp(
            tester,
            size: size,
            padding: _bars,
            locale: Locale(lang),
            seed: _seed([
              _notice(1, message, action: NotificationAction.generalSettings),
            ]),
          );
          await go(tester, c, '/settings/notifications');
          expect(find.byType(NotificationsScreen), findsOneWidget);
          final paragraph = _paragraph(tester, message);
          expect(_linesOf(paragraph, phrase), hasLength(1));
          // Only the path is the link.
          final linked = <String>[];
          paragraph.text.visitChildren((span) {
            if (span is TextSpan && span.recognizer != null) {
              linked.add(_shown(span.text!));
            }
            return true;
          });
          expect(linked, [phrase]);
          // Heard as written: the link's label names the path and its page,
          // and no label carries the joiners.
          final labels = <String>[];
          void visit(SemanticsNode node) {
            labels.add(node.label);
            node.visitChildren((child) {
              visit(child);
              return true;
            });
          }

          visit(tester.getSemantics(find.byType(NotificationsScreen)));
          expect(
            labels,
            contains(l10n.notificationsLinkSemantics(phrase, page)),
          );
          expect(
            labels.where((l) => l.contains(RegExp('[\u2060\u200b]'))),
            isEmpty,
          );
          semantics.dispose();
        });
      }
    }

    // The centre's own width, where the joined path once left “ at a line's
    // end (the coordinator's check, 2026-11-15).
    for (final size in const [Size(320, 640), Size(360, 780), Size(390, 844)]) {
      testWidgets('${size.width.toInt()} px (zh): “设置 → 服务商与模型” keeps its '
          'quotes on its line', (tester) async {
        final message = _zh.keyStoreReenterKey;
        final c = await pumpApp(
          tester,
          size: size,
          padding: _bars,
          locale: const Locale('zh'),
          seed: _seed([_notice(1, message)]),
        );
        await go(tester, c, '/settings/notifications');
        final paragraph = _paragraph(tester, message);
        expect(_linesOf(paragraph, '“设置 → 服务商与模型”'), hasLength(1));
      });
    }

    // Every notice naming a Settings path, in the centre and in its pop-up
    // (its short text where it shows one), at OS text ×1 and ×2: no English
    // word split across lines, no line starting with ” or 。 or ending with
    // “ where the path fits with them, and every path whole wherever it fits
    // a line (the check of REG-263.22 B, and the owner's answer: every path,
    // pop-ups included).
    for (final scale in const [1.0, 2.0]) {
      for (final size in const [
        Size(320, 640),
        Size(360, 780),
        Size(390, 844),
      ]) {
        for (final l in [_en, _zh]) {
          final lang = l.localeName;
          testWidgets('${size.width.toInt()} px, OS text ×$scale ($lang): '
              'paths whole where they fit, no word split, no stranded quote '
              'or stop, in the centre and the pop-up', (tester) async {
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final zh = l.settingsVoiceLanguageZh;
            final font = 'Noto Sans Devanagari';
            // Each notice: its message, its short text, its destination.
            final notices = <(String, String?, NotificationAction?)>[
              (
                l.webSearchKeyInvalidNotice('Perplexity'),
                l.webSearchKeyInvalidNoticeShort('Perplexity'),
                null,
              ),
              (
                l.webSearchKeyLimitNotice('Perplexity'),
                l.webSearchKeyLimitNoticeShort('Perplexity'),
                null,
              ),
              if (lang == 'zh')
                (
                  l.fontResetChinese(font),
                  l.fontResetChineseShort(font),
                  NotificationAction.generalSettings,
                )
              else
                (
                  l.fontResetEnglish(font),
                  l.fontResetEnglishShort(font),
                  NotificationAction.generalSettings,
                ),
              (l.keyStoreReenterKey, null, null),
              (l.keyStoreHardwareChanged, null, null),
              (l.keyStoreKeyringLocked, null, null),
              (
                l.drawTitleModelWarning,
                null,
                NotificationAction.generalSettings,
              ),
              (
                l.voiceReadAloudEnglishOnly(zh),
                l.voiceReadAloudEnglishOnlyShort(zh),
                NotificationAction.voiceSettings,
              ),
              (
                l.speechRemedyAddCloudKey(l.speechCapabilityReadAloud),
                null,
                null,
              ),
            ];
            final c = await pumpApp(
              tester,
              size: size,
              padding: _bars,
              locale: Locale(lang),
              seed: _seed([
                for (final (i, (m, _, a)) in notices.indexed)
                  _notice(i, m, action: a),
              ]),
            );
            await go(tester, c, '/settings/notifications');
            final problems = <String>[];
            for (final (i, (message, _, _)) in notices.indexed) {
              final row = find.byWidgetPredicate(
                (w) =>
                    w is RichText &&
                    _shown(w.text.toPlainText(includeSemanticsLabels: false)) ==
                        message,
              );
              await tester.scrollUntilVisible(
                row,
                200,
                scrollable: find.byType(Scrollable).last,
              );
              problems.addAll(
                _pathProblems(
                  _paragraph(tester, message),
                  message,
                  'centre #$i',
                ),
              );
            }
            // The pop-ups, one at a time, over Settings.
            await go(tester, c, '/settings');
            final service = c.read(notificationServiceProvider.notifier);
            for (final (i, (message, summary, action)) in notices.indexed) {
              service.push(
                message,
                summary: summary,
                level: NotificationLevel.warning,
                action: action,
              );
              await settle(tester);
              final shown = find.byWidgetPredicate(
                (w) =>
                    w is RichText &&
                    [message, summary].contains(
                      _shown(w.text.toPlainText(includeSemanticsLabels: false)),
                    ),
              );
              expect(shown, findsOneWidget, reason: 'pop-up #$i');
              final paragraph = tester.renderObject<RenderParagraph>(shown);
              problems.addAll(
                _pathProblems(
                  paragraph,
                  _shown(
                    paragraph.text.toPlainText(includeSemanticsLabels: false),
                  ),
                  'pop-up #$i',
                ),
              );
              service.hideToast();
              await settle(tester);
            }
            expect(problems, isEmpty);
          });
        }
      }
    }

    // Every width a toast or the centre may give the message: the path moves
    // to the next line whole, never breaking after its arrow or between two
    // Chinese letters, and keeps the quote that opens it and the quote or
    // punctuation after it on its line (DESIGN.md §7). Also other notices'
    // Settings paths.
    for (final (lang, message, phrase) in [
      (
        'en',
        _en.fontResetEnglish('Noto Sans Devanagari'),
        'Settings → General',
      ),
      ('zh', _zh.fontResetChinese('Noto Sans Devanagari'), '设置 → 通用'),
      ('zh', _zh.fontResetChinese('Noto Serif'), '设置 → 通用'),
      ('zh', _zh.webSearchKeyInvalidNotice('Perplexity'), '设置 → 联网访问'),
      ('zh', _zh.keyStoreReenterKey, '设置 → 服务商与模型'),
      ('en', _en.keyStoreReenterKey, 'Settings → Providers & models'),
      (
        'en',
        _en.webSearchKeyLimitNotice('Perplexity'),
        'Settings → Web access',
      ),
    ]) {
      testWidgets('($lang) at every width from 160 to 400 px, “$phrase” '
          'shares one line with its quotes and punctuation', (tester) async {
        final start = message.indexOf(phrase);
        final end = start + phrase.length;
        // The phrase with the opening quote before it and the closing quote
        // or punctuation after it.
        final unit = message.substring(
          start > 0 && '“‘"\'(（'.contains(message[start - 1])
              ? start - 1
              : start,
          end < message.length && '”’"\')）。，、.,'.contains(message[end])
              ? end + 1
              : end,
        );
        final breaks = <double>[];
        for (var width = 160.0; width <= 400; width += 2) {
          await tester.pumpWidget(
            MaterialApp(
              locale: Locale(lang),
              theme: AppTheme.light(),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: width,
                    child: LinkedText(
                      message,
                      link: TextRange(start: start, end: end),
                      onLinkTap: () {},
                      style: const TextStyle(fontSize: 14),
                      linkStyle: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ),
            ),
          );
          final paragraph = _paragraph(tester, message);
          // A unit (nearly) as wide as the line can't share one: 32 px of
          // slack, for the Chinese letter on each side that the quotes keep
          // with them (no line starts with an opening quote's neighbour or
          // after a closing one) and the quotes' and arrow's fallbacks.
          final alone = TextPainter(
            text: TextSpan(
              text: unit,
              style: paragraph.text.style?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          final fits = alone.width <= width - 32;
          alone.dispose();
          if (fits && _linesOf(paragraph, unit).length > 1) breaks.add(width);
        }
        expect(breaks, isEmpty);
      });
    }
  });
}
