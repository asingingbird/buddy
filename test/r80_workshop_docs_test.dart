import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'DOC-V17 comments describe pending removal, preserved edits and translated text',
    () {
      final removal = File(
        'lib/features/settings/mcp/mcp_servers_screen.dart',
      ).readAsStringSync();
      expect(removal, contains('True once hidden with Undo offered'));
      expect(removal, isNot(contains('True once it is gone')));
      final undo = File(
        'lib/features/agents/workshop/workshop_controller.dart',
      ).readAsStringSync();
      // Buddy's own revert, with its Leave choice, went with the owner's
      // UNDO-AI A2 (2026-11-20): Undo now asks the helper.
      expect(undo, isNot(contains('With [leaveChanged], items')));
      expect(undo, contains('[undoByModel] asks the helper'));
      final toolbar = File(
        'lib/features/translate/translate_image_toolbar.dart',
      ).readAsStringSync();
      expect(toolbar, contains('export and the translated text once a'));
      expect(toolbar, isNot(contains('export and the extracted text once a')));
    },
  );
}
