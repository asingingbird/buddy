import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/secure/file_secure_key_store.dart';
import 'package:buddy/data/secure/linux_hardware_id.dart';
import 'package:flutter_test/flutter_test.dart';

/// A fixed-hardware [LinuxHardwareId] so FK/fpr are stable across a test unless
/// we deliberately vary a source.
LinuxHardwareId _hw({String machineId = 'm-1', String cpu = 'cpu-1'}) =>
    LinuxHardwareId(
      appSalt: 'test.salt',
      sources: HardwareSources(
        machineId: () async => machineId,
        uid: () => 1000,
        cpuModel: () async => cpu,
        boardId: () async => 'board-1',
        primaryMac: () async => 'aa:bb:cc:dd:ee:ff',
        rootDiskId: () async => 'nvme-1',
      ),
    );

void main() {
  late Directory dir;
  late String path;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('buddy_secure_test');
    path = '${dir.path}/secure_store.enc';
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  FileSecureKeyStore store({
    LinuxHardwareId? hw,
    void Function()? onHardwareChanged,
    void Function()? onKeyMissing,
  }) => FileSecureKeyStore(
    resolvePath: () async => path,
    hardwareId: hw ?? _hw(),
    onHardwareChanged: onHardwareChanged,
    onKeyMissing: onKeyMissing,
  );

  test('write then read round-trips via the in-memory cache', () async {
    final s = store();
    await s.write('openai', 'sk-abc');
    expect(await s.read('openai'), 'sk-abc');
    expect(await s.has('openai'), isTrue);
  });

  test('cold read from a fresh store object decrypts from the file', () async {
    await store().write('openai', 'sk-cold');
    // A brand new store object has an empty cache; it must decrypt from disk.
    final fresh = store();
    expect(await fresh.read('openai'), 'sk-cold');
  });

  test('on-disk format is v10 AES-GCM JSON with no plaintext key', () async {
    await store().write('openai', 'sk-secret-value');
    final raw = await File(path).readAsString();
    final doc = jsonDecode(raw) as Map<String, dynamic>;
    expect(doc['version'], 1);
    expect(doc['fpr'], isA<String>());
    final entry = (doc['entries'] as Map)['openai'] as Map;
    expect(entry['alg'], 'v10');
    expect(entry['ct'], isA<String>());
    expect(entry['nonce'], isA<String>());
    expect(entry['mac'], isA<String>());
    expect(
      raw.contains('sk-secret-value'),
      isFalse,
      reason: 'the API key must never be stored in plaintext',
    );
  });

  test(
    'a different machine (wrong FK) cannot decrypt — returns null',
    () async {
      await store(hw: _hw(machineId: 'm-1')).write('openai', 'sk-abc');
      // Primary tier changed => different FK => MAC verify fails => null (not a
      // crash). Note: this is the hard-failure edge; normal machine-change only
      // flips the secondary tier and stays decryptable.
      final other = store(hw: _hw(machineId: 'm-DIFFERENT'));
      expect(await other.read('openai'), isNull);
    },
  );

  test('delete removes the entry from cache and file', () async {
    final s = store();
    await s.write('openai', 'sk-abc');
    await s.delete('openai');
    expect(await s.has('openai'), isFalse);
    expect(await store().read('openai'), isNull, reason: 'gone from disk too');
  });

  test('write completes without accessing the OS keyring', () async {
    final s = store();
    await expectLater(s.write('openai', 'sk-abc'), completes);
  });

  test('file is created 0600 (owner-only)', () async {
    await store().write('openai', 'sk-abc');
    final mode = File(path).statSync().mode & 0x1FF; // low 9 perm bits
    expect(mode, 0x180, reason: 'rw------- == 0600'); // 0600 == 0x180
  });

  group('hardware-change detection (fpr)', () {
    test('fires onHardwareChanged once when a secondary source changed, and '
        'the entry stays decryptable', () async {
      // Establish a file whose fpr reflects cpu-1.
      await store(hw: _hw(cpu: 'cpu-1')).write('openai', 'sk-keep');

      var changed = 0;
      // New session on "changed hardware": same primary (FK still works) but a
      // different secondary source, so fpr mismatches.
      final s = store(
        hw: _hw(cpu: 'cpu-2'),
        onHardwareChanged: () => changed++,
      );
      final v = await s.read('openai');

      expect(v, 'sk-keep', reason: 'FK is primary-only, so still decryptable');
      expect(changed, 1, reason: 'hardware change notified exactly once');

      // A second read in the same session must not re-notify.
      await s.read('openai');
      expect(changed, 1);
    });

    test('does NOT fire when hardware is unchanged', () async {
      await store(hw: _hw(cpu: 'cpu-1')).write('openai', 'sk-abc');
      var changed = 0;
      final s = store(
        hw: _hw(cpu: 'cpu-1'),
        onHardwareChanged: () => changed++,
      );
      await s.read('openai');
      expect(changed, 0);
    });

    test('a successful write refreshes fpr and clears the signal', () async {
      await store(hw: _hw(cpu: 'cpu-1')).write('openai', 'sk-abc');
      // Re-save on the new hardware.
      await store(hw: _hw(cpu: 'cpu-2')).write('openai', 'sk-abc');
      // Now a fresh load on cpu-2 sees a matching fpr — no notification.
      var changed = 0;
      final s = store(
        hw: _hw(cpu: 'cpu-2'),
        onHardwareChanged: () => changed++,
      );
      await s.read('openai');
      expect(changed, 0, reason: 'fpr was restamped on the last write');
    });
  });

  group('key re-entry prompt (no migration)', () {
    test('fires onKeyMissing once when a requested key is absent', () async {
      var missing = 0;
      final s = store(onKeyMissing: () => missing++);
      expect(await s.read('openai'), isNull);
      expect(missing, 1, reason: 'prompt user to re-enter into local storage');
      // A second miss in the same session must not re-notify.
      expect(await s.read('anthropic'), isNull);
      expect(missing, 1);
    });

    test('does NOT fire once the key has been (re-)entered locally', () async {
      var missing = 0;
      final s = store(onKeyMissing: () => missing++);
      await s.write('openai', 'sk-local');
      expect(await s.read('openai'), 'sk-local');
      expect(missing, 0, reason: 'key is present locally — no prompt');
    });
  });

  test(
    'cold key load removes stale temporary encrypted copies without losing keys',
    () async {
      await store().write('openai', 'sk-kept');
      final copy = File('$path.tmp.crashed');
      await copy.writeAsString(await File(path).readAsString());
      expect(await store().read('openai'), 'sk-kept');
      expect(copy.existsSync(), isFalse);
      expect(dir.listSync().map((entry) => entry.path), [path]);
    },
  );
}
