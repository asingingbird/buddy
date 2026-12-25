// Scribe's startup restore against the saves made before it lands
// (TOOLS-53), and a saved history with an entry this build can't read
// (TOOLS-54 line 2).
import 'dart:async';
import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// The real repository, whose read of Scribe's history answers only once
/// [gate] opens: a database busy with other work at launch.
class _HeldHistoryRead extends SettingsRepo {
  _HeldHistoryRead(super.db);
  final gate = Completer<void>();

  @override
  Future<String?> getString(String key) async {
    final value = await super.getString(key);
    if (key == 'scribe.history') await gate.future;
    return value;
  }
}

const _historyKey = 'scribe.history';

Future<void> _settle() async {
  for (var i = 0; i < 10; i++) {
    await pumpEventQueue();
  }
}

Future<List<Object?>> _stored(AppDatabase db) async => [
  for (final e
      in jsonDecode((await SettingsRepo(db).getString(_historyKey))!) as List)
    e is Map ? e['input'] : e,
];

List<String> _shown(ProviderContainer c) => [
  for (final e in c.read(scribeControllerProvider).entries) e.input,
];

/// What a later launch shows: a fresh container on the same database.
Future<List<String>> _relaunched(AppDatabase db) async {
  final next = ProviderContainer(
    overrides: [appDatabaseProvider.overrideWithValue(db)],
  );
  next.read(scribeControllerProvider);
  await _settle();
  final shown = _shown(next);
  next.dispose();
  return shown;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _HeldHistoryRead repo;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    // Two notes an earlier run saved.
    await SettingsRepo(db).setString(
      _historyKey,
      jsonEncode([
        const ScribeEntry(id: 'old1', input: 'Meeting minutes').toJson(),
        const ScribeEntry(id: 'old2', input: 'Trip plan').toJson(),
      ]),
    );
    repo = _HeldHistoryRead(db);
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(repo),
      ],
    );
  });

  tearDown(() async {
    c.dispose();
    if (!repo.gate.isCompleted) repo.gate.complete();
    await _settle();
    await db.close();
    ActivityRegistry.instance.reset();
  });

  /// Scribe opens with its one new note while the saved notes are read.
  Future<(ScribeController, String)> open() async {
    final ctl = c.read(scribeControllerProvider.notifier);
    await _settle();
    return (ctl, c.read(scribeControllerProvider).entries.single.id);
  }

  test('a note typed before the saved notes are read is saved with them, '
      'not over them', () async {
    final (ctl, blank) = await open();
    ctl.setInput(blank, 'Typed note');
    await _settle();
    expect(await _stored(db), [
      'Meeting minutes',
      'Trip plan',
    ], reason: 'nothing is written before the saved notes are read');

    repo.gate.complete();
    await _settle();
    expect(_shown(c), ['Meeting minutes', 'Trip plan', 'Typed note']);
    expect(await _stored(db), ['Meeting minutes', 'Trip plan', 'Typed note']);
    // Past the typing pause, then quit without another change.
    await Future<void>.delayed(const Duration(milliseconds: 600));
    c.dispose();
    await _settle();
    expect(await _relaunched(db), [
      'Meeting minutes',
      'Trip plan',
      'Typed note',
    ]);
  });

  test('every key of a burst typed before the read lands is kept', () async {
    final (ctl, blank) = await open();
    ctl.setInput(blank, 'T');
    ctl.setInput(blank, 'Ty');
    ctl.setInput(blank, 'Typed');
    // The pause's save comes while the read is still held.
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await _settle();
    expect(await _stored(db), ['Meeting minutes', 'Trip plan']);

    repo.gate.complete();
    await _settle();
    expect(await _stored(db), ['Meeting minutes', 'Trip plan', 'Typed']);
  });

  for (final first in ['mode', 'style', 'fold', 'rename', 'instructions']) {
    test(
      'a $first change before the saved notes are read keeps them',
      () async {
        final (ctl, blank) = await open();
        switch (first) {
          case 'mode':
            ctl.setMode(blank, ScribeMode.rewrite);
          case 'style':
            ctl.setStyle(blank, RewriteStyle.shorten);
          case 'fold':
            ctl.toggleExpand(blank);
          case 'rename':
            ctl.rename(blank, 'Groceries');
          case 'instructions':
            ctl.setInstruction(blank, 'One line');
        }
        await _settle();
        expect(await _stored(db), ['Meeting minutes', 'Trip plan']);

        repo.gate.complete();
        await _settle();
        await Future<void>.delayed(const Duration(milliseconds: 600));
        await _settle();
        final stored = await _stored(db);
        expect(stored.take(2), ['Meeting minutes', 'Trip plan']);
        // A note given a title or instructions is the user's: it stays too.
        final named = first == 'rename' || first == 'instructions';
        expect(
          c.read(scribeControllerProvider).entries,
          hasLength(named ? 3 : 2),
        );
        expect(stored, hasLength(named ? 3 : 2));
      },
    );
  }

  test('a save waiting for the read holds Back up, and a quit writes it '
      'with the saved notes', () async {
    final (ctl, blank) = await open();
    ctl.setMode(blank, ScribeMode.format);
    ctl.setInput(blank, 'Typed note');
    expect(
      ActivityRegistry.instance.beginExclusive(Activity.backup),
      isNull,
      reason: 'a backup now would miss the note',
    );
    expect(ActivityRegistry.instance.pendingSaves, isTrue);

    final quit = ActivityRegistry.instance.flushPending();
    await _settle();
    repo.gate.complete();
    await quit;
    expect(await _stored(db), ['Meeting minutes', 'Trip plan', 'Typed note']);
    expect(ActivityRegistry.instance.blockingBackup, isEmpty);
  });

  test(
    'during a Back up, the note is saved with the others once it ends',
    () async {
      final backup = ActivityRegistry.instance.beginExclusive(Activity.backup)!;
      final (ctl, blank) = await open();
      ctl.setInput(blank, 'Typed note');
      await _settle();
      repo.gate.complete();
      await _settle();
      expect(_shown(c), ['Meeting minutes', 'Trip plan', 'Typed note']);
      expect(await _stored(db), [
        'Meeting minutes',
        'Trip plan',
      ], reason: 'settings writes wait for the backup');

      backup.release();
      await _settle();
      expect(await _stored(db), ['Meeting minutes', 'Trip plan', 'Typed note']);
    },
  );

  test('Scribe closed before the read returns still writes the typed note '
      'with the saved ones', () async {
    final (ctl, blank) = await open();
    ctl.setInput(blank, 'T');
    ctl.setInput(blank, 'Typed note');
    c.dispose();
    await _settle();
    repo.gate.complete();
    await _settle();
    expect(await _stored(db), ['Meeting minutes', 'Trip plan', 'Typed note']);
  });

  test('Scribe closed at once, before its read has started, still writes '
      'the typed note with the saved ones', () async {
    repo.gate.complete();
    final ctl = c.read(scribeControllerProvider.notifier);
    ctl.setInput(c.read(scribeControllerProvider).entries.single.id, 'Typed');
    c.dispose();
    await _settle();
    expect(await _stored(db), ['Meeting minutes', 'Trip plan', 'Typed']);
  });

  test('a busy database: the read and the first save queue behind a long '
      'transaction', () async {
    // No held read here: a real transaction holds the one connection, as
    // the launch recount's does, and drift runs what queued in order.
    repo.gate.complete();
    final hold = Completer<void>();
    final busy = db.transaction(() => hold.future);
    await _settle();
    final (ctl, blank) = await open();
    ctl.setInput(blank, 'Typed note');
    await _settle();
    hold.complete();
    await busy;
    await _settle();
    expect(_shown(c), ['Meeting minutes', 'Trip plan', 'Typed note']);
    expect(await _stored(db), ['Meeting minutes', 'Trip plan', 'Typed note']);
  });

  test('an entry this build cannot read hides none of the others and is '
      'written back as it was (TOOLS-54 line 2)', () async {
    repo.gate.complete();
    await SettingsRepo(db).setString(
      _historyKey,
      jsonEncode([
        const ScribeEntry(id: 'a', input: 'Meeting minutes').toJson(),
        {'id': 'b', 'input': 5, 'title': 'Damaged'},
        const ScribeEntry(id: 'c', input: 'Trip plan').toJson(),
        'not a note',
      ]),
    );
    final ctl = c.read(scribeControllerProvider.notifier);
    await _settle();
    expect(_shown(c), ['Meeting minutes', 'Trip plan']);

    ctl.setInput(c.read(scribeControllerProvider).entries.first.id, 'Typed');
    await _settle();
    final stored =
        jsonDecode((await SettingsRepo(db).getString(_historyKey))!) as List;
    expect(
      [for (final e in stored) e is Map ? e['input'] : e],
      ['Typed', 'Trip plan', 5, 'not a note'],
    );
    expect(stored[2], {'id': 'b', 'input': 5, 'title': 'Damaged'});
  });
}
