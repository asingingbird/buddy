// Text listed or run before Translate's startup restore has read its
// history and languages (TR-37), and the one blank card a delete leaves
// (TR-41 line 3).
import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Llm implements LlmService {
  final prompts = <String>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    prompts.add((request.messages.first.parts.first as TextPart).text);
    // Slower than the restore, so the run ends after it.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    yield const TextDelta('Hola mundo');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _Llm llm;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    llm = _Llm();
    // Saved by an earlier launch: two text cards, the languages and the
    // model.
    final seed = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    final repo = seed.read(settingsRepoProvider);
    await repo.setString(
      'translate.history',
      jsonEncode([
        {'id': '1000', 'src': 'Old one', 'tgt': 'Viejo uno', 'order': 1000},
        {'id': '2000', 'src': 'Old two', 'tgt': 'Viejo dos', 'order': 2000},
      ]),
    );
    await repo.setString('translate.source', 'ja');
    await repo.setString('translate.target', 'zh');
    await repo.setString('translate.modelRef', 'p/m');
    seed.dispose();
  });

  tearDown(() => db.close());

  ProviderContainer launch() {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  Future<List<Object?>> savedSources(ProviderContainer container) async {
    final saved = await container
        .read(settingsRepoProvider)
        .getString('translate.history');
    return [for (final e in jsonDecode(saved!) as List) (e as Map)['src']];
  }

  test(
    'text typed and run before the history is read stays after the saved '
    'cards, and the saved history is kept on screen and on disk (TR-37)',
    () async {
      final container = launch();
      final ctl = container.read(translateControllerProvider.notifier);
      // Typed into the blank card and run before the restore has read
      // anything.
      ctl.setSourceText('initial', 'Hello world');
      unawaited(ctl.translate('initial'));
      await Future<void>.delayed(const Duration(milliseconds: 600));

      final entries = container.read(translateControllerProvider).entries;
      expect(
        [for (final e in entries) e.source],
        ['Old one', 'Old two', 'Hello world', ''],
      );
      final added = entries.firstWhere((e) => e.id == 'initial');
      expect(added.phase, TranslatePhase.done);
      expect(added.translation, 'Hola mundo');
      expect(entries.where(isBlankCard), hasLength(1));
      expect(await savedSources(container), [
        'Old one',
        'Old two',
        'Hello world',
      ]);
    },
  );

  test('a run started once the history is read, before the target '
      "language's own setting has loaded, uses the saved languages", () async {
    final container = launch();
    final ctl = container.read(translateControllerProvider.notifier);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final blank = container
        .read(translateControllerProvider)
        .entries
        .firstWhere(isBlankCard)
        .id;
    ctl.setSourceText(blank, 'Hello world');
    unawaited(ctl.translate(blank));
    await Future<void>.delayed(const Duration(milliseconds: 600));

    expect(llm.prompts, hasLength(1));
    expect(llm.prompts.single, contains('The source text is in Japanese.'));
    expect(llm.prompts.single, contains('Translate it into Chinese.'));
  });

  test('deleting a card adds a blank card only when the list has none, '
      'wherever the blank card is listed (TR-41 line 3)', () async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        translateControllerProvider.overrideWith(_Seeded.new),
      ],
    );
    addTearDown(container.dispose);
    final ctl = container.read(translateControllerProvider.notifier) as _Seeded;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    ctl.seed(const [
      TranslationEntry(id: 'a', source: 'One', order: 1),
      TranslationEntry(id: 'blank'),
      TranslationEntry(id: 'b', source: 'Two', order: 2),
      TranslationEntry(id: 'c', source: 'Three', order: 3),
    ]);
    ctl.deleteEntry('a');
    final entries = container.read(translateControllerProvider).entries;
    expect([for (final e in entries) e.id], ['blank', 'b', 'c']);

    ctl.seed(const [
      TranslationEntry(id: 'd', source: 'Four', order: 4),
      TranslationEntry(id: 'e', source: 'Five', order: 5),
    ]);
    ctl.deleteEntry('d');
    final after = container.read(translateControllerProvider).entries;
    expect(after.map((e) => e.id).first, 'e');
    expect(after.where(isBlankCard), hasLength(1));
  });

  // TR-44 line 11: the blank card is told by its trimmed text, so one
  // holding only spaces is still the one blank card.
  for (final typed in const [' ', '\n', '  \t']) {
    test('a blank card holding only ${jsonEncode(typed)} stays the one blank '
        'card after a delete', () async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          translateControllerProvider.overrideWith(_Seeded.new),
        ],
      );
      addTearDown(container.dispose);
      final ctl =
          container.read(translateControllerProvider.notifier) as _Seeded;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      ctl.seed(const [
        TranslationEntry(id: 'a', source: 'One', translation: 'Uno', order: 1),
        TranslationEntry(id: 'b', source: 'Two', translation: 'Dos', order: 2),
        TranslationEntry(id: 'blank'),
      ]);
      ctl.setSourceText('blank', typed);
      ctl.deleteEntry('a');
      final entries = container.read(translateControllerProvider).entries;
      expect([for (final e in entries) e.id], ['b', 'blank']);
      expect(entries.where(isBlankCard), hasLength(1));
    });
  }
}

/// The controller with a way to set its cards as a test needs them.
class _Seeded extends TranslateController {
  void seed(List<TranslationEntry> entries) =>
      state = state.copyWith(entries: entries);
}
