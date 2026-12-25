import 'package:buddy/features/convert/regional_amount.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('TOOLS-41 de_DE copy round trips and does not group', (
    tester,
  ) async {
    tester.binding.platformDispatcher.localeTestValue = const Locale(
      'de',
      'DE',
    );
    addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);
    expect(regionalFigure('2.414'), '2,414');
    expect(parseRegionalAmount(regionalFigure('2.414')), 2.414);
    expect(regionalFigure('10000.2'), '10000,2');
    tester.binding.platformDispatcher.localeTestValue = const Locale(
      'en',
      'US',
    );
    expect(regionalFigure('2.414'), '2.414');
  });
}
