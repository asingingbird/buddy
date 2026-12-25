import 'dart:io';

import 'package:buddy/data/secure/linux_hardware_id.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'USB and bridge adapters do not change the built-in fingerprint',
    () async {
      final root = await Directory.systemTemp.createTemp('data11-net');
      addTearDown(() => root.delete(recursive: true));
      final net = Directory('${root.path}/net')..createSync();
      final pci = Directory('${root.path}/devices/pci0000:00/0000:00:01.0')
        ..createSync(recursive: true);
      final builtin = Directory('${net.path}/wlp0')..createSync();
      Link('${builtin.path}/device').createSync(pci.path);
      File('${builtin.path}/address').writeAsStringSync('aa:bb:cc:dd:ee:ff');
      final hardware = LinuxHardwareId(
        sources: HardwareSources(networkDirectory: net.path),
      );
      final baseline = await hardware.fingerprintDigest();
      final usb = Directory('${pci.path}/usb1/1-1')
        ..createSync(recursive: true);
      for (final name in ['enp0usb', 'enx1234', 'usb0', 'lxdbr0', 'wg0']) {
        final adapter = Directory('${net.path}/$name')..createSync();
        Link('${adapter.path}/device').createSync(usb.path);
        File('${adapter.path}/address').writeAsStringSync('11:22:33:44:55:66');
      }

      final docked = await hardware.fingerprintDigest();

      expect(docked, baseline);
    },
  );
}
