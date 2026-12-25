import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/search_box.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

class _Call extends CallController {
  @override
  CallState build() => const CallState(
    turns: [
      CallTurn(id: 'a1', role: Role.assistant, text: 'Where did you go?'),
      CallTurn(id: 'u1', role: Role.user, text: 'To the coast.'),
    ],
  );
}

/// XC-73.1 A (owner, 2026-11-30): Search's hint read "Search this
/// conversat…" in Call on phones under about 401 px, and in Chat, Draw and
/// the Workshop on a 320 px phone; it was made to wrap between words. Since
/// the owner's 2026-12-01 request ("in the search boxes,maybe we should all
/// use the same text "search" instead of "search the conversation"") the
/// hint is "Search" / "搜索", whole on one line, in the app's search box,
/// 36 px (owner, 2026-12-01, BD-SEARCH-HEIGHT C), which keeps the wrap for a
/// longer hint; the step arrows stay centred on it.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  ThemeData theme() => AppTheme.light(font: const AppFont(family: 'Roboto'));

  Future<void> pumpCall(WidgetTester tester, double width, String lang) async {
    tester.view.physicalSize = Size(width, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          callProvider.overrideWith(_Call.new),
        ],
        child: MaterialApp(
          locale: Locale(lang),
          theme: theme(),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const CallScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(
      findTooltip(lookupAppLocalizations(Locale(lang)).commonSearch),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(db.close);
    });
  }

  /// Chat's, Draw's and the Workshop's Search: the list's own, full width.
  Future<void> pumpList(WidgetTester tester, double width, String lang) async {
    tester.view.physicalSize = Size(width, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = FollowingListController();
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(lang),
        theme: theme(),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: FollowingListView<String>(
            controller: controller,
            items: const ['How long does a ferry take?', 'About an hour.'],
            idOf: (m) => m,
            searchCountOf: (m, query) => plainSearchCount(m, query),
            itemBuilder: (context, m, flash) => Text(m),
          ),
        ),
      ),
    );
    controller.toggleSearch();
    await tester.pumpAndSettle();
  }

  /// The hint's paragraph, its lines (each a run of the hint) and whether
  /// it was cut.
  ({List<String> lines, bool cut}) hintOf(WidgetTester tester, String hint) {
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: find.byType(FindBar), matching: find.text(hint)),
    );
    // A new line wherever a letter's box drops below the one before it.
    final lines = <String>[];
    double? top;
    for (var i = 0; i < hint.length; i++) {
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: i, extentOffset: i + 1),
      );
      if (boxes.isEmpty) break;
      if (top == null || boxes.first.top > top + 1) {
        lines.add('');
        top = boxes.first.top;
      }
      lines.last += hint[i];
    }
    return (lines: lines, cut: paragraph.didExceedMaxLines);
  }

  /// That every line of [lines] starts a word.
  void expectWholeWords(List<String> lines, String hint) {
    expect(lines.join(), hint);
    var at = 0;
    for (final line in lines) {
      expect(
        at == 0 || hint[at - 1] == ' ',
        isTrue,
        reason: 'a line starts inside a word: $lines',
      );
      at += line.length;
    }
  }

  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  for (final (where, pump, widths) in [
    ('Call', pumpCall, const [320.0, 360.0, 390.0, 412.0]),
    ('Chat', pumpList, const [320.0, 390.0]),
  ]) {
    for (final width in widths) {
      for (final l10n in [en, zh]) {
        testWidgets('$where at ${width.round()} px (${l10n.localeName}): '
            '"${l10n.commonSearch}", whole on one line, in the 36 px box', (
          tester,
        ) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          try {
            await pump(tester, width, l10n.localeName);
            final hint = l10n.commonSearch;
            final (:lines, :cut) = hintOf(tester, hint);
            expect(cut, isFalse, reason: '$lines');
            expect(lines, [hint]);
            expectWholeWords(lines, hint);
            final field = find.descendant(
              of: find.byType(FindBar),
              matching: find.byType(InputDecorator),
            );
            expect(tester.getRect(field).height, SearchBox.height);
            expect(tester.takeException(), isNull);
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        });
      }
    }
  }

  testWidgets('Call at 320 px: the arrows stay centred on the field, which '
      'keeps its height once typing starts; a longer hint would still wrap '
      'between words (the shared box keeps two lines for it)', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await pumpCall(tester, 320, 'en');
      final field = find.descendant(
        of: find.byType(FindBar),
        matching: find.byType(TextField),
      );
      final empty = tester.getRect(field);
      Rect arrow() => tester.getRect(
        find.ancestor(
          of: find.byIcon(AppIcons.expandMore),
          matching: find.byType(IconButton),
        ),
      );
      expect(arrow().center.dy, moreOrLessEquals(empty.center.dy));
      await tester.enterText(field, 'coast');
      await tester.pumpAndSettle();
      expect(tester.getRect(field).height, empty.height);
      expect(arrow().center.dy, moreOrLessEquals(empty.center.dy));
      final decoration = tester.widget<TextField>(field).decoration!;
      expect(decoration.hintMaxLines, 2);
      expect(decoration.maintainHintSize, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
