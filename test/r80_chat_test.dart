import 'dart:io';

import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test(
    'DOC-V03: follow comments scope Retry and Continue to the last item',
    () {
      final source = File(
        'lib/ui/widgets/following_list_view.dart',
      ).readAsStringSync();
      expect(
        'Send, or Retry/Continue of the last item'.allMatches(source),
        hasLength(2),
      );
      expect(source, isNot(contains('Entering ANOTHER PROMPT / retry')));
    },
  );
  testWidgets('REG-285: a field fallback is never reclaimed by Send or mic', (
    tester,
  ) async {
    final field = FocusNode();
    final control = FocusNode();
    final text = TextEditingController();
    final enabled = ValueNotifier(true);
    addTearDown(() {
      field.dispose();
      control.dispose();
      text.dispose();
      enabled.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(focusNode: field, controller: text),
              ValueListenableBuilder<bool>(
                valueListenable: enabled,
                builder: (_, on, _) => StopFocusHandoff(
                  child: TextButton(
                    focusNode: control,
                    onPressed: on ? () {} : null,
                    child: const Text('Send'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    field.requestFocus();
    await tester.pump();
    control.requestFocus();
    await tester.pump();
    enabled.value = false;
    await tester.pump();
    field.requestFocus();
    await tester.pump();
    enabled.value = true;
    await tester.pump();
    await tester.pump();
    expect(field.hasPrimaryFocus, isTrue);
    await tester.enterText(find.byType(TextField), 'Next message');
    await tester.pump();
    expect(field.hasPrimaryFocus, isTrue);
  });
}
