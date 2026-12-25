import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/kokoro_languages.dart';
import 'package:buddy/services/speech/tts_pipeline.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// The fifteenth-review fix round's speech and test-suite fixes.
void main() {
  // REG-263 line 28 read a lower-case mi after a number as the unit, but a
  // sign written in title case or capitals kept Mi and MI as the Spanish and
  // Italian word, and two of them refused the English sign (REG-267 line 15).
  test('English mile signs in title case and capitals are English; Spanish '
      'and Italian with a capital Mi stay foreign', () {
    expect([
      for (final text in [
        'BIKE PATH\nDOWNTOWN 6 MI\nRIVERSIDE PARK 2 MI',
        'Bike Path\nDowntown 6 Mi\nRiverside Park 2 Mi',
        'Next Exit 3 Mi\nGas Food Lodging\nRest Area 12 Mi',
        'NEXT EXIT 3 MI\nGAS FOOD LODGING\nREST AREA 12 MI',
        'Riverwalk\nMuseum District 1 Mi\nStadium 3 Mi',
        'RIVERWALK\nMUSEUM DISTRICT 1 MI\nSTADIUM 3 MI',
      ])
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
    expect(
      detectReadAloudTextLanguage(
        'MI CASA ESTÁ MUY CERCA DE LA PLAYA Y DEL PUERTO.',
      ),
      'es',
    );
    expect([
      for (final text in [
        'Mi Pueblo Panadería\nPan Dulce\nTamales\nCafé',
        'MI PUEBLO PANADERÍA\nPAN DULCE\nTAMALES\nCAFÉ',
        'Desde 1985\nMi Pueblo Panadería\nPan Dulce',
        'EN 2019 MI FAMILIA SE MUDÓ A MADRID CON SU PERRO.',
        'En 2019 Mi Familia Se Mudó A Madrid Con Su Perro.',
        'NEL 2019 MI SONO TRASFERITO A MILANO PER LAVORO.',
      ])
        if (detectReadAloudTextLanguage(text) == 'en') text,
    ], isEmpty);
  });

  // A throw from the segment source in a top-up nobody awaited left the loop
  // waiting for a segment that never came (UNC-336): the run never ended.
  group('a segment source that throws ends the run with its error', () {
    for (final topUpWhileAwaiting in [false, true]) {
      test('topUpWhileAwaiting: $topUpWhileAwaiting', () async {
        var calls = 0;
        final consumed = <String>[];
        final run = runBoundedPrefetch<String, String>(
          prefetchAhead: 2,
          topUpWhileAwaiting: topUpWhileAwaiting,
          next: () async {
            calls++;
            if (calls == 1) return 'one';
            throw StateError('source failed');
          },
          submit: (segment) async => segment,
          consume: (result) async => consumed.add(result),
          isCancelled: () => false,
        );
        await expectLater(
          run.timeout(const Duration(seconds: 5)),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'source '
                  'failed',
            ),
          ),
        );
        // What was already submitted still played.
        expect(consumed, ['one']);
      });
    }

    test('when it throws before the first segment', () async {
      await expectLater(
        runBoundedPrefetch<String, String>(
          prefetchAhead: 2,
          next: () async => throw StateError('source failed'),
          submit: (segment) async => segment,
          consume: (_) async {},
          isCancelled: () => false,
        ).timeout(const Duration(seconds: 5)),
        throwsA(isA<StateError>()),
      );
    });

    // The run is already waiting for the next segment when the source
    // throws, so the throw has to wake it.
    test('when it throws while the run waits for it', () async {
      var calls = 0;
      final consumed = <String>[];
      await expectLater(
        runBoundedPrefetch<String, String>(
          prefetchAhead: 1,
          next: () async {
            calls++;
            if (calls == 1) return 'one';
            await Future<void>.delayed(const Duration(milliseconds: 20));
            throw StateError('source failed');
          },
          submit: (segment) async => segment,
          consume: (result) async => consumed.add(result),
          isCancelled: () => false,
        ).timeout(const Duration(seconds: 5)),
        throwsA(isA<StateError>()),
      );
      expect(consumed, ['one']);
    });
  });

  // The limits a8215d13 made settable are overridden wherever a test reaches
  // them, so only these pin the values the app runs with (IMP-25).
  group('production limits keep their defaults', () {
    late ProviderContainer container;
    setUp(() => container = ProviderContainer());
    tearDown(() => container.dispose());

    test("Call's tips may take 35 seconds", () {
      expect(
        container.read(callHintTimeoutProvider),
        const Duration(seconds: 35),
      );
    });

    test('a repeated notice stays suppressed for 5 seconds', () {
      expect(
        container.read(notificationDedupeWindowProvider),
        const Duration(seconds: 5),
      );
    });

    test('Back up derives its key with 600,000 rounds', () {
      expect(container.read(backupExportIterationsProvider), 600000);
      expect(backupDefaultIterations, 600000);
    });
  });
}
