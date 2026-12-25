import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _en = AppLocalizationsEn();

/// The real controller, starting from [seed].
class _Seeded extends ScribeController {
  _Seeded(this.seed);
  final ScribeState seed;
  @override
  ScribeState build() {
    super.build();
    return seed;
  }
}

class _Model extends ScribeModelNotifier {
  @override
  String? build() => 'p/m';
}

/// A model whose words the test sends; it answers once they end.
class _StreamLlm implements LlmService {
  final words = StreamController<String>();
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await for (final w in words.stream) {
      yield TextDelta(w);
    }
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _typed = 'Notes from the meeting on Monday.';

/// Found by its text ("meeting").
const _byText = ScribeEntry(
  id: 'a',
  title: 'Trip',
  titleEdited: true,
  input: _typed,
);

/// Found by its result alone ("Meeting minutes …"), a Format note.
const _byResult = ScribeEntry(
  id: 'c',
  title: 'Team letter',
  titleEdited: true,
  input: 'Draft for the team.',
  output: 'Meeting minutes: we meet at ten.',
  mode: ScribeMode.format,
  phase: ScribePhase.done,
);

const _other = ScribeEntry(
  id: 'b',
  title: 'Hotel email',
  titleEdited: true,
  input: 'Draft email to the hotel.',
);

/// With Search open, the owner's TOOLS-51.2 A (2026-11-28): a note stays
/// listed while the focus is anywhere in it (its fields and its buttons) and
/// while it runs, with its Stop; Search filters it again when the focus
/// leaves it or the run ends, as Translate's and the OCR tool's cards do
/// (TR-44.6 A, TR-44.9 A, TR-47.6 A, TR-47.7 A). A note edited so that it
/// no longer matched left the list, its field and the focus with it, and
/// the next keys typed into Search; a Format note found by its result alone
/// left, with its Stop, at its run's first words.
void main() {
  late ProviderContainer container;
  late _StreamLlm llm;

  Future<void> frames(WidgetTester tester, [int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pump(WidgetTester tester, List<ScribeEntry> entries) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    llm = _StreamLlm();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        scribeControllerProvider.overrideWith(
          () => _Seeded(ScribeState(entries: entries)),
        ),
        scribeModelProvider.overrideWith(_Model.new),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(l10nProviderHost(container, const ScribeScreen()));
    await frames(tester, 5);
  }

  final searchField = find.descendant(
    of: find.byType(HistorySearchField),
    matching: find.byType(EditableText),
  );

  Future<void> searchFor(WidgetTester tester, String query) async {
    await tester.tap(find.byType(HistorySearchToggle));
    await frames(tester);
    await tester.enterText(searchField, query);
    await frames(tester);
  }

  Finder note(String id) => find.byKey(ValueKey(id));
  Finder inNote(String id, Finder what) =>
      find.descendant(of: note(id), matching: what);
  Finder noMatches() => find.text(_en.historyNoMatches);
  Finder field(String text) => find.byWidgetPredicate(
    (w) => w is EditableText && w.controller.text == text,
  );

  bool focusInNote(String id) {
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus == null) return false;
    final elements = note(id).evaluate();
    if (elements.isEmpty) return false;
    final element = elements.single;
    var found = focus == element;
    focus.visitAncestorElements((a) {
      if (a == element) found = true;
      return !found;
    });
    return found;
  }

  bool focusInSearch() {
    final focus = FocusManager.instance.primaryFocus?.context;
    return focus != null &&
        focus.findAncestorWidgetOfExactType<HistorySearchField>() != null;
  }

  /// Search "meeting", then the found note [_byText] edited so that it no
  /// longer matches.
  Future<void> editFound(WidgetTester tester, List<ScribeEntry> entries) async {
    await pump(tester, entries);
    await searchFor(tester, 'meeting');
    expect(note('a'), findsOneWidget);
    expect(note('b'), findsNothing);
    await tester.tap(field(_typed));
    await frames(tester);
    await tester.enterText(field(_typed), 'Notes from Monday: lunch at noon.');
    await frames(tester);
  }

  group('a found note edited so that it no longer matches', () {
    for (final platform in const [
      TargetPlatform.android,
      TargetPlatform.linux,
    ]) {
      testWidgets('stays listed, its field keeping the focus, so typing goes '
          'on in it, ${platform.name}', (tester) async {
        await editFound(tester, const [_byText, _other]);
        expect(note('a'), findsOneWidget);
        expect(field('Notes from Monday: lunch at noon.'), findsOneWidget);
        expect(focusInNote('a'), isTrue);
        expect(focusInSearch(), isFalse);
        expect(noMatches(), findsNothing);
        // The next keys go into the note, not into Search.
        tester.testTextInput.enterText('Notes from Monday: lunch at one.');
        await frames(tester);
        expect(
          container.read(scribeControllerProvider).entries.first.input,
          'Notes from Monday: lunch at one.',
        );
        expect(
          tester.widget<EditableText>(searchField).controller.text,
          'meeting',
        );
        expect(note('a'), findsOneWidget);
      }, variant: TargetPlatformVariant.only(platform));
    }

    testWidgets('stays listed while Tab takes the focus to its own buttons', (
      tester,
    ) async {
      await editFound(tester, const [_byText, _other]);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await frames(tester);
      expect(note('a'), findsOneWidget);
      expect(focusInNote('a'), isTrue);
      expect(noMatches(), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('is filtered again once the focus has left it', (tester) async {
      await editFound(tester, const [_byText, _other]);
      // Tab through the note's own controls until the focus leaves it.
      var tabs = 0;
      while (focusInNote('a') && tabs < 40) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await frames(tester, 2);
        tabs++;
      }
      await frames(tester);
      expect(tabs, greaterThan(1));
      expect(note('a'), findsNothing);
      expect(noMatches(), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('is filtered again once Search takes the focus', (
      tester,
    ) async {
      await editFound(tester, const [_byText, _other]);
      await tester.tap(searchField);
      await frames(tester);
      expect(focusInSearch(), isTrue);
      expect(note('a'), findsNothing);
      expect(noMatches(), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a click on its own Rename lands, though the click takes the '
        'focus from its field first', (tester) async {
      await editFound(tester, const [_byText, _other]);
      // A mouse click held for a few frames, as a hand's is: the press
      // takes the focus from the field before it ends.
      final click = await tester.startGesture(
        tester.getCenter(findTooltip(_en.historyRenameNamed('Trip'))),
        kind: PointerDeviceKind.mouse,
      );
      await frames(tester, 4);
      expect(focusInNote('a'), isFalse);
      expect(note('a'), findsOneWidget);
      await click.up();
      await frames(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  group('a Format note found by its result alone, run again', () {
    testWidgets('stays listed with its Stop while the run streams', (
      tester,
    ) async {
      await pump(tester, const [_byResult, _other]);
      await searchFor(tester, 'meeting');
      expect(note('c'), findsOneWidget);
      unawaited(container.read(scribeControllerProvider.notifier).run('c'));
      await frames(tester);
      llm.words.add('Dear team,');
      await frames(tester);
      final entry = container.read(scribeControllerProvider).entries.first;
      expect(entry.phase, ScribePhase.working);
      expect(entry.output, 'Dear team,');
      expect(note('c'), findsOneWidget);
      expect(inNote('c', find.text(_en.actionStop)), findsOneWidget);
      expect(noMatches(), findsNothing);
      await llm.words.close();
      await frames(tester);
    });

    testWidgets('leaves when the run ends if its new result does not match', (
      tester,
    ) async {
      await pump(tester, const [_byResult, _other]);
      await searchFor(tester, 'meeting');
      unawaited(container.read(scribeControllerProvider.notifier).run('c'));
      await frames(tester);
      llm.words.add('Dear team, we meet at ten.');
      await llm.words.close();
      await frames(tester);
      expect(
        container.read(scribeControllerProvider).entries.first.phase,
        ScribePhase.done,
      );
      expect(note('c'), findsNothing);
      expect(noMatches(), findsOneWidget);
    });

    testWidgets('stays when the run ends if its new result matches', (
      tester,
    ) async {
      await pump(tester, const [_byResult, _other]);
      await searchFor(tester, 'meeting');
      unawaited(container.read(scribeControllerProvider.notifier).run('c'));
      await frames(tester);
      llm.words.add('Meeting at ten.');
      await llm.words.close();
      await frames(tester);
      expect(note('c'), findsOneWidget);
      expect(noMatches(), findsNothing);
    });
  });

  testWidgets('a run above ending and leaving keeps the note being edited '
      'below it, and its focus', (tester) async {
    await pump(tester, const [_byResult, _byText, _other]);
    await searchFor(tester, 'meeting');
    unawaited(container.read(scribeControllerProvider.notifier).run('c'));
    await frames(tester);
    await tester.tap(field(_typed));
    await frames(tester);
    await tester.enterText(field(_typed), 'Notes from Monday: lunch at noon.');
    await frames(tester);
    expect(focusInNote('a'), isTrue);
    // The run above ends with a result that doesn't match: it leaves.
    llm.words.add('Dear team,');
    await llm.words.close();
    await frames(tester);
    expect(note('c'), findsNothing);
    expect(note('a'), findsOneWidget);
    expect(focusInNote('a'), isTrue);
  });

  test('DESIGN.md and both Scribe guides say so', () {
    String read(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      read('DESIGN.md'),
      contains(
        "Scribe's Search shows the notes whose title, text or shown result "
        'holds what is typed, and, whatever its text, the note the focus is '
        'in',
      ),
    );
    expect(read('DESIGN.md'), contains('TOOLS-51.2 A'));
    expect(
      read('website/content/en/tools/scribe.md'),
      contains(
        'A note you are typing in stays listed even when it no longer '
        'matches, also while you Tab to its own buttons; Search filters it '
        'again once you leave the note. A note being run stays listed too, '
        'with its **Stop**',
      ),
    );
    expect(
      read('website/content/zh/tools/scribe.md'),
      contains(
        '正在输入的笔记即使不再匹配也会留在列表中，用 Tab 键移到它自己的按钮上时也一样；'
        '离开这条笔记后，搜索再重新筛选。正在运行的笔记也会连同它的**停止**留在列表中',
      ),
    );
  });
}
