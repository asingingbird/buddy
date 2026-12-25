import 'dart:collection';

import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Every GestureRecognizer made while the test runs, by the first frame
/// outside package:flutter on its creation stack.
class _Recognizers {
  final made = LinkedHashMap<Object, String>.identity();
  final disposed = HashSet<Object>.identity();

  void call(ObjectEvent event) {
    if (event is ObjectCreated) {
      if (event.className != 'GestureRecognizer') return;
      final frames = StackTrace.current.toString().split('\n');
      final site = frames
          .where(
            (f) =>
                f.contains('package:') &&
                !f.contains('package:flutter/') &&
                !f.contains('package:flutter_test/') &&
                !f.contains('r80_chat_links_test.dart'),
          )
          .take(1)
          .map((f) => f.replaceFirst(RegExp(r'^#\d+\s+'), '').trim())
          .join();
      made[event.object] = '${event.object.runtimeType} @ $site';
    } else if (event is ObjectDisposed) {
      disposed.add(event.object);
    }
  }

  Map<String, int> undisposed() {
    final out = <String, int>{};
    for (final e in made.entries) {
      if (disposed.contains(e.key)) continue;
      out[e.value] = (out[e.value] ?? 0) + 1;
    }
    return out;
  }
}

void main() {
  final out = StringBuffer();
  tearDownAll(() {
    debugPrint(out.toString());
  });

  // A reply with 20 links, then 50 streamed rebuilds of it (each a little
  // longer, as a reply grows), then the page goes.
  for (final rebuilds in [0, 50]) {
    testWidgets('AppMarkdown with 20 links, $rebuilds streamed rebuilds', (
      tester,
    ) async {
      final rec = _Recognizers();
      FlutterMemoryAllocations.instance.addListener(rec.call);
      addTearDown(
        () => FlutterMemoryAllocations.instance.removeListener(rec.call),
      );
      final base = StringBuffer();
      for (var i = 0; i < 10; i++) {
        base.writeln(
          'Paragraph $i: see [the docs $i](https://example.com/$i) and '
          '[**bold source** $i](https://example.org/$i) for more.\n',
        );
      }
      var text = base.toString();
      Widget page(String data) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AppMarkdown(data: data, fontSize: 16),
          ),
        ),
      );
      await tester.pumpWidget(page(text));
      await tester.pump();
      final afterFirst = rec.made.length;
      expect(afterFirst, greaterThanOrEqualTo(20));
      for (var i = 0; i < rebuilds; i++) {
        text = '$text word$i';
        await tester.pumpWidget(page(text));
      }
      await tester.pump();
      final made = rec.made.length;
      expect(made, afterFirst);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      final left = rec.undisposed();
      expect(left, isEmpty);
      out.writeln(
        'rebuilds=$rebuilds: recognizers made on first build=$afterFirst, '
        'made in all=$made, undisposed after the page went: '
        '${left.values.fold<int>(0, (a, b) => a + b)}',
      );
      for (final e in left.entries) {
        out.writeln('  ${e.value}x ${e.key}');
      }
    });
  }
}
