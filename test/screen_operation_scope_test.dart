import 'dart:async';

import 'package:buddy/ui/widgets/screen_operation_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'local speech picker preserves capture but hidden branch still ends it',
    (tester) async {
      var leaves = 0;
      final navigator = GlobalKey<NavigatorState>();
      var visible = true;
      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return TickerMode(
                enabled: visible,
                child: ScreenOperationScope(
                  cancelOnCover: false,
                  onLeave: () => leaves++,
                  child: const SizedBox(),
                ),
              );
            },
          ),
        ),
      );
      unawaited(
        showModalBottomSheet<void>(
          context: navigator.currentState!.context,
          builder: (_) => const Text('language picker'),
        ),
      );
      await tester.pumpAndSettle();
      expect(leaves, 0);
      rebuild(() => visible = false);
      await tester.pump();
      expect(leaves, 1);
    },
  );

  testWidgets('hidden speech scope ends session once and resets on return', (
    tester,
  ) async {
    var leaves = 0;
    Widget host(bool visible) => MaterialApp(
      home: TickerMode(
        enabled: visible,
        child: ScreenOperationScope(
          onLeave: () => leaves++,
          child: const SizedBox(),
        ),
      ),
    );
    await tester.pumpWidget(host(true));
    expect(leaves, 0);
    await tester.pumpWidget(host(false));
    expect(leaves, 1);
    await tester.pump();
    expect(leaves, 1);
    await tester.pumpWidget(host(true));
    await tester.pumpWidget(host(false));
    expect(leaves, 2);
    await tester.pumpWidget(const SizedBox());
    expect(leaves, 2);
  });

  testWidgets('disposing an active speech scope ends its session', (
    tester,
  ) async {
    var leaves = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ScreenOperationScope(
          onLeave: () => leaves++,
          child: const SizedBox(),
        ),
      ),
    );
    await tester.pumpWidget(const SizedBox());
    expect(leaves, 1);
  });

  testWidgets('covering a speech route ends capture', (tester) async {
    var leaves = 0;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: ScreenOperationScope(
          onLeave: () => leaves++,
          child: const SizedBox(),
        ),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('covered')),
      ),
    );
    await tester.pumpAndSettle();
    expect(leaves, 1);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(leaves, 1);
    await tester.pumpWidget(const SizedBox());
    expect(leaves, 2);
  });
}
