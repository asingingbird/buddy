import 'package:buddy/ui/widgets/guarded_back_swipe.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// REG-263 line 38: turning [GuardedBackSwipe] on or off keeps its page (its
/// scroll position, its fields), on every platform.
class _Host extends StatefulWidget {
  const _Host();

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  var on = false;
  var swipes = 0;

  void turn(bool value) => setState(() => on = value);

  @override
  Widget build(BuildContext context) => GuardedBackSwipe(
    enabled: on,
    onSwipe: () => swipes++,
    child: Scaffold(
      body: ListView(
        children: [
          for (var i = 0; i < 60; i++)
            SizedBox(height: 40, child: Text('row $i')),
        ],
      ),
    ),
  );
}

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('turning on and off keeps the page ($platform)', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: const _Host(),
        ),
      );
      await tester.drag(find.byType(ListView), const Offset(0, -52));
      await tester.pumpAndSettle();
      double offset() => tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position
          .pixels;
      final before = offset();
      expect(before, greaterThan(0));
      final host = tester.state<_HostState>(find.byType(_Host));
      host.turn(true);
      await tester.pumpAndSettle();
      expect(offset(), before);
      host.turn(false);
      await tester.pumpAndSettle();
      expect(offset(), before);
    });
  }

  testWidgets('the edge swipe asks only while on, and only on iOS', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: const _Host(),
      ),
    );
    final host = tester.state<_HostState>(find.byType(_Host));
    await tester.dragFrom(const Offset(4, 300), const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(host.swipes, 0);
    host.turn(true);
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(4, 300), const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(host.swipes, 1);
    // Not from the middle of the page.
    await tester.dragFrom(const Offset(150, 300), const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(host.swipes, 1);
  });

  // Android's Back asks through the page's PopScope, and desktop pages have
  // no swipe: there the guard adds nothing, on or off.
  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    testWidgets('the edge swipe asks nothing on ${platform.name}, even while '
        'on', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: const _Host(),
        ),
      );
      final host = tester.state<_HostState>(find.byType(_Host));
      host.turn(true);
      await tester.pumpAndSettle();
      await tester.dragFrom(const Offset(4, 300), const Offset(200, 0));
      await tester.pumpAndSettle();
      expect(host.swipes, 0);
    });
  }
}
