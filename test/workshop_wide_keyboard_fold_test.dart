import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:buddy/ui/widgets/top_bar.dart' show TopBarBackButton;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The Workshop's wide, side-by-side layout on a phone 900 dp or wider on
/// its side (owner, 2026-11-11, AGT-36 B): while an on-screen keyboard is up
/// for the message box or Search in a window too short for the header,
/// three lines of the conversation and the box, the model button folds, by
/// Chat's rule (the options bar stays in the toolbar and Working on over the
/// box, as in Chat; owner, 2026-11-16), and the toolbar too where that still
/// isn't enough; while Search has the keyboard its own Close stays and the
/// box folds. All return when the keyboard closes, and
/// Changes stays beside the conversation. A 1280×800 tablet with a 370 dp
/// keyboard and a hardware keyboard fold nothing.
///
/// Before, the wide layout never folded: at 914×411 (a Pixel 7 on its side,
/// 24 dp status bar, a 261 dp Gboard over the 24 dp gesture bar, so the
/// keyboard's top at 150 dp) the box's field was laid out at 168-189 dp and
/// Search's at 227-275 dp, under the keyboard. Drawn in the fonts a phone
/// draws with, Roboto and Noto Sans CJK SC (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  const statusBar = 24.0;
  const gestureBar = 24.0;

  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    final repo = c.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'm1',
        displayName: 'Cloud Model',
        caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
      ),
    );
  });

  tearDown(() async {
    c.dispose();
    await db.close();
  });

  ThemeData theme() {
    final t = l10nTheme();
    return t.copyWith(
      textTheme: t.textTheme.apply(
        fontFamily: 'Roboto',
        fontFamilyFallback: const ['Noto Sans CJK SC'],
      ),
    );
  }

  /// A phone's window: the status bar at the top and the gesture bar at the
  /// foot, which an on-screen keyboard covers.
  Future<void> pump(WidgetTester tester, Size size, Locale locale) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(
      top: statusBar,
      bottom: gestureBar,
    );
    tester.view.viewPadding = const FakeViewPadding(
      top: statusBar,
      bottom: gestureBar,
    );
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final sessions = c.read(sessionRepoProvider);
      await sessions.upsertSession(
        const SessionRow(
          id: 'w1',
          kind: SessionKind.workshop,
          title: 'Coach',
          defaultModelRef: 'p1/m1',
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      for (final (i, role, text) in const [
        (1, Role.user, 'Keep the boat questions short.'),
        (2, Role.assistant, 'Done: each boat question stays short.'),
      ]) {
        await sessions.insertMessage(
          StoredMessage(
            id: 'w1_$i',
            sessionId: 'w1',
            createdAt: i,
            message: Message(role: role, parts: [TextPart(text)]),
          ),
        );
      }
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
        theme: theme(),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Opens an on-screen keyboard [height] tall from the window's foot, over
  /// the gesture bar, as Android reports it.
  Future<void> openKeyboard(WidgetTester tester, double height) async {
    tester.view.padding = const FakeViewPadding(top: statusBar);
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    await tester.pumpAndSettle();
  }

  Future<void> closeKeyboard(WidgetTester tester) async {
    tester.view.resetViewInsets();
    tester.view.padding = const FakeViewPadding(
      top: statusBar,
      bottom: gestureBar,
    );
    await tester.pumpAndSettle();
  }

  final appBar = find
      .descendant(
        of: find.byType(WorkshopScreen),
        matching: find.byType(AppBar),
      )
      .first;
  final box = find.descendant(
    of: find.byType(ChatInputBar),
    matching: find.byType(TextField),
  );
  final findBar = find.byType(FindBar);
  final findField = find.descendant(
    of: findBar,
    matching: find.byType(TextField),
  );
  // The header's folding row: the model button, as Chat's.
  final headerRows = find.text('Cloud Model');
  final back = find.byType(TopBarBackButton);

  /// [field]'s text line, as drawn: below the app bar and above the
  /// keyboard's top.
  void lineShows(WidgetTester tester, Finder field, double keyboardTop) {
    final line = tester.getRect(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );
    expect(
      line.top,
      greaterThanOrEqualTo(tester.getRect(appBar).bottom - 0.01),
      reason: 'the line is not under the header',
    );
    expect(
      line.bottom,
      lessThanOrEqualTo(keyboardTop + 0.01),
      reason: 'the line is not under the keyboard',
    );
  }

  /// Changes is still beside the conversation, on the right.
  void changesBeside(WidgetTester tester, Size size) {
    final changes = tester.getRect(find.byType(ChangesPane));
    expect(changes.left, greaterThan(size.width / 2));
    expect(changes.right, moreOrLessEquals(size.width, epsilon: 0.5));
    expect(changes.left, greaterThanOrEqualTo(tester.getRect(box).right));
  }

  /// Whether the message box is shown, not folded away (it stays built,
  /// offstage, while folded); it may be scrolled below the page.
  bool boxShown(WidgetTester tester) => tester
      .widget<Visibility>(
        find
            .ancestor(
              of: find.byType(ChatInputBar, skipOffstage: false),
              matching: find.byType(Visibility, skipOffstage: false),
            )
            .first,
      )
      .visible;

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    for (final (size, keyboard) in const [
      (Size(914, 411), 261.0),
      (Size(900, 400), 250.0),
    ]) {
      final window = '${size.width.toInt()}×${size.height.toInt()}';
      final top = size.height - keyboard;

      group('${locale.languageCode} $window', () {
        testWidgets('AGT-36 with the keyboard up for the box the header rows '
            'fold and the box and its typed line show above the keyboard; '
            'all return when it closes', (tester) async {
          await pump(tester, size, locale);
          expect(headerRows, findsOneWidget);
          final header = tester.getRect(appBar).bottom;

          await tester.tap(box);
          await tester.pumpAndSettle();
          await openKeyboard(tester, keyboard);
          await tester.enterText(box, 'Shorter?');
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(headerRows, findsNothing, reason: 'the header rows folded');
          expect(back, findsOneWidget, reason: 'the toolbar is enough');
          lineShows(tester, box, top);
          expect(tester.getRect(box).bottom, lessThanOrEqualTo(top + 0.01));
          expect(tester.widget<TextField>(box).focusNode!.hasFocus, isTrue);
          changesBeside(tester, size);

          await closeKeyboard(tester);
          expect(headerRows, findsOneWidget);
          expect(tester.getRect(appBar).bottom, header);
          expect(find.text('Shorter?'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });

        testWidgets('AGT-36 with the keyboard up for Search the toolbar folds '
            'too and the box folds; the field, its arrows and Close show '
            'above the keyboard; Search stays open when it closes', (
          tester,
        ) async {
          await pump(tester, size, locale);
          await tester.tap(findTooltip(l10n.commonSearch));
          await tester.pumpAndSettle();
          await openKeyboard(tester, keyboard);
          await tester.enterText(findField, 'boat');
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final line = tester.getRect(
            find.descendant(of: findField, matching: find.byType(EditableText)),
          );
          expect(line.top, greaterThanOrEqualTo(statusBar - 0.01));
          expect(line.bottom, lessThanOrEqualTo(top + 0.01));
          expect(back, findsNothing, reason: 'the toolbar folded');
          expect(headerRows, findsNothing);
          for (final tooltip in [
            l10n.searchNextMatch,
            l10n.searchPreviousMatch,
            l10n.actionClose,
          ]) {
            final button = find.descendant(
              of: findBar,
              matching: findTooltip(tooltip),
            );
            expect(button.hitTestable(), findsOneWidget);
            expect(
              tester.getRect(button).bottom,
              lessThanOrEqualTo(top + 0.01),
            );
          }
          expect(boxShown(tester), isFalse, reason: 'the box folded');
          expect(find.byType(ChangesPane), findsOneWidget);

          await closeKeyboard(tester);
          expect(back, findsOneWidget);
          expect(headerRows, findsOneWidget);
          expect(findBar, findsOneWidget, reason: 'Search stays open');
          expect(boxShown(tester), isTrue, reason: 'the box returned');
        });
      });
    }

    testWidgets('${locale.languageCode} AGT-36 a 1280×800 tablet with a 370 '
        'dp keyboard folds nothing, for the box or Search', (tester) async {
      const size = Size(1280, 800);
      await pump(tester, size, locale);
      final header = tester.getRect(appBar).bottom;
      await tester.tap(box);
      await tester.pumpAndSettle();
      await openKeyboard(tester, 370);
      await tester.enterText(box, 'Shorter?');
      await tester.pumpAndSettle();
      expect(headerRows, findsOneWidget);
      expect(tester.getRect(appBar).bottom, header);
      lineShows(tester, box, 800 - 370);

      await tester.tap(findTooltip(l10n.commonSearch));
      await tester.pumpAndSettle();
      await tester.tap(findField);
      await tester.pumpAndSettle();
      expect(headerRows, findsOneWidget);
      expect(back, findsOneWidget);
      expect(tester.getRect(appBar).bottom, header);
      expect(tester.takeException(), isNull);
    });

    testWidgets('${locale.languageCode} AGT-36 914×411 with a hardware '
        'keyboard (no inset) folds nothing', (tester) async {
      await pump(tester, const Size(914, 411), locale);
      final header = tester.getRect(appBar).bottom;
      await tester.tap(box);
      await tester.pumpAndSettle();
      await tester.enterText(box, 'Shorter?');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(box).focusNode!.hasFocus, isTrue);
      expect(headerRows, findsOneWidget);
      expect(back, findsOneWidget);
      expect(tester.getRect(appBar).bottom, header);
      expect(tester.takeException(), isNull);
    });
  }
}
