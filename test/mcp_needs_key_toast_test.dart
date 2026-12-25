import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_gallery.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// XC-72.3 A (owner, 2026-11-28): a locked MCP server's pop-up (GitHub
/// before its token is added, tapped in a chat's MCP servers sheet or among
/// an agent's servers) says where the key is added, Settings → MCP servers,
/// that path never broken across lines, and has only ✕, as every pop-up but
/// an Undo's: no Add key. No English word stands alone on a line above the
/// path: at 320 px “Add it in” goes down together (XC723-320 C, owner,
/// 2026-11-29). Drawn in the fonts a phone draws with.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  late AppDatabase db;
  late ProviderContainer container;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  for (final (width, lang) in const [
    (390.0, 'en'),
    (320.0, 'en'),
    (390.0, 'zh'),
    (320.0, 'zh'),
  ]) {
    testWidgets('$width px ($lang): the pop-up says where the key is added, '
        'the path whole, with only ✕', (tester) async {
      final locale = Locale(lang);
      final l = lookupAppLocalizations(locale);
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appLocalizationsProvider.overrideWithValue(l),
        ],
      );
      final github = mcpWithBuiltIns(
        const [],
      ).firstWhere((server) => server.id == 'github');
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Scaffold(
              appBar: AppBar(title: const Text('Chat')),
              body: Center(
                child: Consumer(
                  builder: (context, ref, _) => TextButton(
                    onPressed: () => mcpNeedsKeyNotice(context, ref, github),
                    child: const Text('GitHub'),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            locale: locale,
            theme: AppTheme.light(),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (_, child) =>
                NotificationToastScope(router: router, child: child!),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('GitHub'));
      await tester.pumpAndSettle();
      final message = l.mcpServerNeedsKeyNotice('GitHub');
      expect(
        message,
        lang == 'en'
            ? 'GitHub needs a key before it can be turned on. '
                  'Add it in Settings → MCP servers.'
            : 'GitHub 需要密钥才能开启。请在“设置 → MCP 服务器”中添加。',
      );
      final card = find
          .ancestor(of: find.text(message), matching: find.byType(Material))
          .first;
      // Only ✕: no Add key, no Undo, no other button on the card.
      expect(
        find.descendant(of: card, matching: findTooltip(l.actionDismiss)),
        findsOneWidget,
      );
      expect(find.text(l.mcpSettingsAddKey), findsNothing);
      expect(find.text(l.actionUndo), findsNothing);
      expect(
        find.descendant(
          of: card,
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        ),
        findsOneWidget,
        reason: '✕ alone',
      );

      final path = '${l.settingsTitle} → ${l.mcpSettingsTitle}';
      final paragraph = tester.renderObject<RenderParagraph>(
        find
            .descendant(of: find.text(message), matching: find.byType(RichText))
            .first,
      );
      expect(_pathSplits(paragraph, path), isFalse, reason: '“$path” whole');
      // No English word alone on a line: at 320 px “in” goes down with its
      // clause, “Add it in” over the path, still four lines (owner,
      // 2026-11-29, XC723-320 C).
      final lines = _lines(paragraph);
      if (lang == 'en') {
        for (final line in lines.skip(1)) {
          expect(
            RegExp(r'^[A-Za-z]+[,.;:]?$').hasMatch(line),
            isFalse,
            reason: '$lines',
          );
        }
      }
      if (width == 320 && lang == 'en') {
        expect(lines, hasLength(4));
        expect(lines.sublist(2), ['Add it in', 'Settings → MCP servers.']);
      }
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
    });
  }
}

/// [paragraph]'s lines as drawn, read as written: joiners dropped, no-break
/// spaces read as spaces.
List<String> _lines(RenderParagraph paragraph) {
  final drawn = paragraph.text.toPlainText(includeSemanticsLabels: false);
  final painter = TextPainter(
    text: paragraph.text,
    textDirection: paragraph.textDirection,
    textScaler: paragraph.textScaler,
    locale: paragraph.locale,
    textWidthBasis: paragraph.textWidthBasis,
    textHeightBehavior: paragraph.textHeightBehavior,
  )..layout(maxWidth: paragraph.constraints.maxWidth);
  final lines = <String>[];
  for (var start = 0; start < drawn.length;) {
    final line = painter.getLineBoundary(TextPosition(offset: start));
    final end = line.end > start ? line.end : start + 1;
    lines.add(
      drawn
          .substring(start, end)
          .replaceAll(RegExp('[\u200b\u2060]'), '')
          .replaceAll('\u00a0', ' ')
          .trim(),
    );
    start = end;
  }
  painter.dispose();
  return [
    for (final line in lines)
      if (line.isNotEmpty) line,
  ];
}

/// Whether [path]'s first and last characters are on different lines in
/// [paragraph], whatever joiners its drawn text has.
bool _pathSplits(RenderParagraph paragraph, String path) {
  final drawn = paragraph.text.toPlainText(includeSemanticsLabels: false);
  final at = <int>[];
  final plain = StringBuffer();
  for (var i = 0; i < drawn.length; i++) {
    final c = drawn[i];
    if (c == '⁠' || c == '​') continue;
    plain.write(c == ' ' ? ' ' : c);
    at.add(i);
  }
  final start = plain.toString().indexOf(path);
  expect(start, isNonNegative, reason: '$path in “$drawn”');
  double line(int offset) =>
      paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dy;
  return line(at[start]) != line(at[start + path.length - 1]);
}
