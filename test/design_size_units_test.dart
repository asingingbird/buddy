import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// XC-70 line 19 (twenty-first review): every size Buddy shows is KB, MB or
// GB, counted in 1024s (formatByteSize), so DESIGN.md writes no binary unit
// names except where the size rule says what Backup used to write.
void main() {
  test('DESIGN.md writes no KiB, MiB or GiB outside the size rule', () {
    final lines = File('DESIGN.md').readAsLinesSync();
    final stray = <String>[
      for (var i = 0; i < lines.length; i++)
        if (RegExp(r'\b[KMGT]iB\b').hasMatch(lines[i]) &&
            !lines[i].contains('it wrote KiB, MiB and GiB'))
          '${i + 1}: ${lines[i]}',
    ];
    expect(stray, isEmpty);
  });

  test('the limits keep their values in the new unit', () {
    final text = File(
      'DESIGN.md',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(text, contains('inputs over 3.75 MB (5 MB of base64)'));
    expect(text, contains('past the 20 MB import limit'));
    // 5 MB of base64 is 3.75 MB of bytes, 20 MB the import cap, in 1024s.
    final policy = File(
      'lib/features/chat/chat_attachment_policy.dart',
    ).readAsStringSync();
    expect(policy, contains('5 * 1024 * 1024 * 3 ~/ 4'));
    expect(
      File('lib/features/agents/agent_sharing.dart').readAsStringSync(),
      contains('_maxImportBytes = 20 * 1024 * 1024'),
    );
  });
}
