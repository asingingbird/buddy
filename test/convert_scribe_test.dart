import 'package:buddy/features/convert/unit_convert.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UnitConverter (offline, no model)', () {
    Unit u(UnitCategory c, String id) => UnitConverter.unitById(c, id)!;

    test('length m -> cm', () {
      final r = UnitConverter.convert(
        1,
        UnitCategory.length,
        u(UnitCategory.length, 'm'),
        u(UnitCategory.length, 'cm'),
      );
      expect(r, 100);
    });

    test('mass kg -> g', () {
      final r = UnitConverter.convert(
        2,
        UnitCategory.mass,
        u(UnitCategory.mass, 'kg'),
        u(UnitCategory.mass, 'g'),
      );
      expect(r, 2000);
    });

    test('data MB -> KB (decimal)', () {
      final r = UnitConverter.convert(
        1,
        UnitCategory.data,
        u(UnitCategory.data, 'mb'),
        u(UnitCategory.data, 'kb'),
      );
      expect(r, 1000);
    });

    test('length mi -> km', () {
      final r = UnitConverter.convert(
        1,
        UnitCategory.length,
        u(UnitCategory.length, 'mi'),
        u(UnitCategory.length, 'km'),
      );
      expect(r, closeTo(1.609344, 1e-6));
    });

    test('temperature C -> F and F -> C and C -> K', () {
      expect(
        UnitConverter.convert(
          100,
          UnitCategory.temperature,
          u(UnitCategory.temperature, 'c'),
          u(UnitCategory.temperature, 'f'),
        ),
        212,
      );
      expect(
        UnitConverter.convert(
          32,
          UnitCategory.temperature,
          u(UnitCategory.temperature, 'f'),
          u(UnitCategory.temperature, 'c'),
        ),
        0,
      );
      expect(
        UnitConverter.convert(
          0,
          UnitCategory.temperature,
          u(UnitCategory.temperature, 'c'),
          u(UnitCategory.temperature, 'k'),
        ),
        closeTo(273.15, 1e-9),
      );
    });

    test('format trims trailing zeros', () {
      expect(UnitConverter.format(100.0), '100');
      expect(UnitConverter.format(1.609344), '1.6093');
      expect(UnitConverter.format(0.5), '0.5');
    });
  });

  group('ScribeController.parseSummary', () {
    test('parses fenced JSON summary', () {
      const raw = '''
```json
{"title":"X","tldr":"A short summary.","key_points":["a","b"],"action_items":[],"sources":[{"title":"src","url":"https://e.com"}]}
```''';
      final r = ScribeController.parseSummary(raw);
      expect(r, isNotNull);
      expect(r!.title, 'X');
      expect(r.tldr, 'A short summary.');
      expect(r.keyPoints, ['a', 'b']);
      expect(r.actionItems, isEmpty);
      expect(r.sources.single.url, 'https://e.com');
      expect(r.isEmpty, false);
    });

    test('empty when no usable content', () {
      final r = ScribeController.parseSummary('{"title":"only title"}');
      expect(r!.isEmpty, true);
    });

    test('returns null on no JSON', () {
      expect(ScribeController.parseSummary('no json'), isNull);
    });
  });
}
