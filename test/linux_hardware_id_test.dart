import 'package:buddy/data/secure/linux_hardware_id.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds a [LinuxHardwareId] over fully-faked sources so the fold/rotate math
/// is exercised deterministically without touching real `/sys` or `/proc`.
LinuxHardwareId _hw({
  String? machineId = 'machine-abc',
  int? uid = 1000,
  String? cpu = 'Some CPU X1',
  String? board = 'ACME|Model|Board1',
  String? mac = 'aa:bb:cc:dd:ee:ff',
  String? disk = 'nvme-BRAND_SERIAL1',
  String appSalt = 'test.salt',
}) => LinuxHardwareId(
  appSalt: appSalt,
  sources: HardwareSources(
    machineId: () async => machineId,
    uid: () => uid,
    cpuModel: () async => cpu,
    boardId: () async => board,
    primaryMac: () async => mac,
    rootDiskId: () async => disk,
  ),
);

void main() {
  group('deriveFileKey (FK)', () {
    test('is deterministic and 32 bytes', () async {
      final a = await _hw().deriveFileKey();
      final b = await _hw().deriveFileKey();
      expect(a, hasLength(32));
      expect(a, b, reason: 'same inputs => same key');
    });

    test(
      'depends ONLY on the primary tier (machine-id + uid + salt)',
      () async {
        // Changing any SECONDARY source must NOT change FK — a swapped NIC/disk
        // can never lock a user out of their own file.
        final base = await _hw().deriveFileKey();
        expect(await _hw(cpu: 'DIFFERENT').deriveFileKey(), base);
        expect(await _hw(board: 'DIFFERENT').deriveFileKey(), base);
        expect(await _hw(mac: '11:22:33:44:55:66').deriveFileKey(), base);
        expect(await _hw(disk: 'ata-OTHER').deriveFileKey(), base);
      },
    );

    test('changes when a PRIMARY source changes', () async {
      final base = await _hw().deriveFileKey();
      expect(await _hw(machineId: 'machine-xyz').deriveFileKey(), isNot(base));
      expect(await _hw(uid: 1001).deriveFileKey(), isNot(base));
      expect(await _hw(appSalt: 'other.salt').deriveFileKey(), isNot(base));
    });

    test('tolerates missing primary sources (null machine-id/uid)', () async {
      final k = await _hw(machineId: null, uid: null).deriveFileKey();
      expect(k, hasLength(32));
    });
  });

  group('fingerprintDigest (fpr)', () {
    test('is deterministic', () async {
      expect(await _hw().fingerprintDigest(), await _hw().fingerprintDigest());
    });

    test('changes when ANY secondary source flips', () async {
      final base = await _hw().fingerprintDigest();
      expect(await _hw(cpu: 'DIFFERENT').fingerprintDigest(), isNot(base));
      expect(await _hw(board: 'DIFFERENT').fingerprintDigest(), isNot(base));
      expect(
        await _hw(mac: '11:22:33:44:55:66').fingerprintDigest(),
        isNot(base),
      );
      expect(await _hw(disk: 'ata-OTHER').fingerprintDigest(), isNot(base));
    });

    test('changes when a primary source flips too', () async {
      final base = await _hw().fingerprintDigest();
      expect(
        await _hw(machineId: 'machine-xyz').fingerprintDigest(),
        isNot(base),
      );
    });

    test(
      'is position-sensitive: swapping two source VALUES changes fpr',
      () async {
        // The rotate-XOR fold shifts each digest by its fixed index, so moving
        // the same value to a different source slot yields a different result.
        final a = await _hw(cpu: 'ALPHA', board: 'BETA').fingerprintDigest();
        final b = await _hw(cpu: 'BETA', board: 'ALPHA').fingerprintDigest();
        expect(a, isNot(b), reason: 'order/position must matter, not just set');
      },
    );

    test('tolerates all secondary sources missing', () async {
      final f = await _hw(
        cpu: null,
        board: null,
        mac: null,
        disk: null,
      ).fingerprintDigest();
      expect(f, isNotEmpty);
    });
  });
}
