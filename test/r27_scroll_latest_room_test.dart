import 'dart:math' as math;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

// AGT-38.18 A (owner, 2026-11-12, recommended option): a short conversation
// keeps two lines clear of the floating button and its 16 px bottom margin.
void main() {
  setUpAll(loadRealFonts);

  ThemeData theme([double size = 14]) {
    final t = AppTheme.light(themeSize: size);
    return t.copyWith(
      textTheme: t.textTheme.apply(
        fontFamily: 'Roboto',
        fontFamilyFallback: const ['Noto Sans CJK SC'],
      ),
    );
  }

  final arrow = find.byType(ScrollToBottomButton);
  final list = find.byWidgetPredicate((w) => w is FollowingListView);
  final viewport = find.descendant(of: list, matching: find.byType(Viewport));
  ScrollPosition position(WidgetTester tester) => tester
      .state<ScrollableState>(
        find.ancestor(of: viewport, matching: find.byType(Scrollable)).first,
      )
      .position;

  Rect currentMatch(WidgetTester tester) {
    for (final object in tester.allRenderObjects) {
      final text = switch (object) {
        RenderParagraph(:final text) => text,
        RenderEditable(:final text) => text,
        _ => null,
      };
      if (text == null) continue;
      var offset = 0;
      TextSelection? match;
      void walk(InlineSpan span) {
        if (match != null || span is! TextSpan) return;
        if (span is CurrentMatchSpan) {
          match = TextSelection(
            baseOffset: offset,
            extentOffset: offset + span.toPlainText().length,
          );
          return;
        }
        offset += span.text?.length ?? 0;
        span.children?.forEach(walk);
      }

      walk(text);
      if (match == null) continue;
      final boxes = object is RenderParagraph
          ? object.getBoxesForSelection(match!)
          : (object as RenderEditable).getBoxesForSelection(match!);
      return boxes
          .map((b) => b.toRect())
          .reduce((a, b) => a.expandToInclude(b))
          .shift((object as RenderBox).localToGlobal(Offset.zero));
    }
    throw StateError('No painted current match');
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final zh = locale.languageCode == 'zh';
    final l10n = lookupAppLocalizations(locale);
    for (final (size, keyboard) in const [
      (Size(914, 411), 261.0),
      (Size(900, 400), 250.0),
    ]) {
      testWidgets('${locale.languageCode} ${size.width.toInt()}×'
          '${size.height.toInt()} AGT-38.18 Workshop Search keeps its line '
          'clear; closing the keyboard restores Scroll to latest', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() => markWorkshopIntroSeen(db));
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.runAsync(() async {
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
          for (final (i, role, text) in [
            (
              1,
              Role.user,
              zh ? '让船的问题简短一些。' : 'Keep the boat questions short.',
            ),
            (
              2,
              Role.assistant,
              zh
                  ? '完成了：每个船的问题都保持简短，并且紧扣主题。'
                  : 'Done: each boat question stays short and on the topic.',
            ),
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
        await tester.tap(findTooltip(l10n.commonSearch));
        await tester.pumpAndSettle();
        tester.view.padding = const FakeViewPadding(top: 24);
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        final field = find.descendant(
          of: find.byType(FindBar),
          matching: find.byType(TextField),
        );
        await tester.enterText(field, zh ? '船' : 'boat');
        await tester.pumpAndSettle();
        final strip = tester.getRect(viewport);
        // 74 px before Search moved to 8 px under the top bar (the layer
        // rule), 70 with the 48 px bar, 82 with the 36 px box
        // (BD-SEARCH-HEIGHT C).
        expect(strip.height, closeTo(82, 0.5));
        expect(strip.bottom, lessThanOrEqualTo(size.height - keyboard));
        expect(position(tester).extentAfter, greaterThan(24));
        // This is the regression: the old button covers the reply line.
        expect(arrow, findsNothing);
        final mark = currentMatch(tester);
        expect(mark.top, greaterThanOrEqualTo(strip.top));
        expect(mark.bottom, lessThanOrEqualTo(strip.bottom));
        tester.view.resetViewInsets();
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        await tester.pumpAndSettle();
        expect(find.byType(FindBar), findsOneWidget);
        expect(position(tester).extentAfter, greaterThan(24));
        expect(arrow, findsOneWidget);
        // 16 px above the list's visible bottom: the 24 dp gesture bar where
        // the page scrolls as one, the composer where the list leaves it
        // room below (914×411 since the 36 px search box, BD-SEARCH-HEIGHT
        // C).
        final visible = math.min(
          tester.getRect(viewport).bottom,
          size.height - 24,
        );
        expect(
          tester.getRect(arrow).bottom,
          closeTo(visible - 16, 0.1),
          reason: "the button keeps 16 px above the list's visible bottom",
        );
        expect(tester.takeException(), isNull);

        // Hiding the button does not remove the ordinary route to the end.
        tester.view.padding = const FakeViewPadding(top: 24);
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        expect(arrow, findsNothing);
        await tester.dragFrom(
          tester.getRect(viewport).center,
          const Offset(0, -500),
        );
        await tester.pumpAndSettle();
        expect(position(tester).extentAfter, lessThan(1));
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      });
    }
  }

  testWidgets('AGT-38.18 normal-height list shows the button; the room follows '
      'the list text size and OS scaler, not a fixed 96 px', (tester) async {
    final controller = FollowingListController();
    final items = List.generate(20, (i) => 'Message $i');
    Future<void> pump(double height, double font, double scale) async {
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  height: height,
                  child: FollowingListView<String>(
                    controller: controller,
                    items: items,
                    idOf: (s) => s,
                    itemBuilder: (_, text, _) =>
                        SizedBox(height: 80, child: Text(text)),
                  ),
                ),
              ),
            ),
          ),
          theme: theme(font),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pump(300, 14, 1);
    await tester.drag(viewport, const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(position(tester).extentAfter, greaterThan(24));
    expect(arrow, findsOneWidget);
    await pump(110, 14, 1);
    expect(arrow, findsOneWidget, reason: '110 px fits at default text');
    await pump(110, 20, 2);
    expect(arrow, findsNothing, reason: 'two larger lines no longer fit');
    await tester.drag(viewport, const Offset(0, 20));
    await tester.pumpAndSettle();
    expect(arrow, findsNothing, reason: 'drag updates use the same room rule');
    await pump(110, 14, 1);
    expect(arrow, findsOneWidget, reason: 'the text became small enough again');
  });

  // XC-70 line 15: the arrow carried its name as a label and as a tooltip on
  // one node, which iOS joins, so VoiceOver would say it twice.
  testWidgets('the arrow is named once, by its label, and keeps its tooltip', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    for (final (label, name) in [
      (null, 'Scroll to latest message'),
      ('Scroll to bottom', 'Scroll to bottom'),
    ]) {
      await tester.pumpWidget(
        l10nHost(
          Center(
            child: ScrollToBottomButton(label: label, onPressed: () {}),
          ),
        ),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel(name)),
        isSemantics(label: name, tooltip: '', isButton: true),
        reason: name,
      );
      expect(findTooltip(name), findsOneWidget, reason: name);
    }
    semantics.dispose();
  });
}
