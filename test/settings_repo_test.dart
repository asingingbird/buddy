import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late SettingsRepo repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = SettingsRepo(db);
  });
  tearDown(() => db.close());

  test('string/bool/double/int round-trip', () async {
    await repo.setString('s', 'hello');
    await repo.setBool('b', true);
    await repo.setDouble('d', 0.7);
    await repo.setInt('n', 4);

    expect(await repo.getString('s'), 'hello');
    expect(await repo.getBool('b'), isTrue);
    expect(await repo.getDouble('d'), 0.7);
    expect(await repo.getInt('n'), 4);
  });

  test('missing keys return null', () async {
    expect(await repo.getString('nope'), isNull);
    expect(await repo.getBool('nope'), isNull);
    expect(await repo.getDouble('nope'), isNull);
    expect(await repo.getInt('nope'), isNull);
  });

  test('remove deletes a key (back to unset/default)', () async {
    await repo.setDouble('chat.temperature', 1.5);
    expect(await repo.getDouble('chat.temperature'), 1.5);
    await repo.remove('chat.temperature');
    expect(await repo.getDouble('chat.temperature'), isNull);
  });

  test('setString overwrites (insertOnConflictUpdate)', () async {
    await repo.setString('k', 'a');
    await repo.setString('k', 'b');
    expect(await repo.getString('k'), 'b');
  });

  test('persists across a new repo on the same db (survives restart)', () async {
    await repo.setBool('chat.keepContext', false);
    // A fresh repo over the same underlying db == an app restart reading state.
    final repo2 = SettingsRepo(db);
    expect(await repo2.getBool('chat.keepContext'), isFalse);
  });
}
