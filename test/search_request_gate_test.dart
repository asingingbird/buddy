import 'dart:async';

import 'package:buddy/services/search/search_request_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'engine request gate admits two and releases waiting queries after failures',
    () async {
      final gate = SearchRequestGate();
      final release = Completer<void>();
      var active = 0;
      var maximum = 0;
      final runs = [
        for (var index = 0; index < 10; index++)
          gate.run(() async {
            active++;
            if (active > maximum) maximum = active;
            await release.future;
            active--;
            return index;
          }),
      ];
      await Future<void>.delayed(Duration.zero);
      expect(active, 2);
      release.complete();
      expect(await Future.wait(runs), List.generate(10, (index) => index));
      expect(maximum, 2);
      await expectLater(
        gate.run(() async => throw StateError('failed')),
        throwsStateError,
      );
      expect(await gate.run(() async => 'available'), 'available');
    },
  );
}
