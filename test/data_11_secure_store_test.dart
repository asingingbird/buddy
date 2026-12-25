import 'dart:io';

import 'package:buddy/data/secure/file_secure_key_store.dart';
import 'package:buddy/data/secure/linux_hardware_id.dart';
import 'package:flutter_test/flutter_test.dart';

LinuxHardwareId hardware({String cpu = 'cpu'}) => LinuxHardwareId(
  sources: HardwareSources(
    machineId: () async => 'machine',
    uid: () => 1000,
    cpuModel: () async => cpu,
    boardId: () async => 'board',
    primaryMac: () async => 'mac',
    rootDiskId: () async => 'disk',
  ),
);

void main() {
  late Directory dir;
  late String path;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('data11');
    path = '${dir.path}/secure_store.enc';
  });
  tearDown(() async => dir.delete(recursive: true));

  FileSecureKeyStore store({String cpu = 'cpu', void Function()? changed}) =>
      FileSecureKeyStore(
        resolvePath: () async => path,
        hardwareId: hardware(cpu: cpu),
        onHardwareChanged: changed,
      );

  test('non UTF8 key document is quarantined and writes recover', () async {
    await File(path).writeAsBytes([0xff]);
    final keys = store();
    expect(await keys.read('old'), isNull);
    await keys.write('new', 'secret');
    expect(await store().read('new'), 'secret');
    final quarantined = await dir
        .list()
        .where((entry) => entry.path.contains('.corrupt.'))
        .toList();
    expect(quarantined, hasLength(1));
    expect(await File(quarantined.single.path).readAsBytes(), [0xff]);
  });

  test('write merges keys written after this store object loaded', () async {
    final local = store();
    await local.has('other');
    final other = store();
    await other.write('other', 'other-secret');

    await local.write('local', 'local-secret');

    final fresh = store();
    expect(await fresh.read('other'), 'other-secret');
    expect(await fresh.read('local'), 'local-secret');
  });

  test('dismissed hardware warning is restamped for the next launch', () async {
    await store().write('key', 'secret');
    var notices = 0;
    final changed = store(cpu: 'new-cpu', changed: () => notices++);
    expect(await changed.read('key'), 'secret');
    expect(notices, 1);

    await changed.acknowledgeHardwareChange();

    await store(cpu: 'new-cpu', changed: () => notices++).read('key');
    expect(notices, 1);
  });
}
