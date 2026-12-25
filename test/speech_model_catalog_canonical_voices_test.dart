import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Kokoro catalog entry's `voices` list must be DERIVED from
/// `call_voices.dart`'s canonical `kCallVoicesEn` — never a second, hand-typed
/// copy of the same names/grades/regions that can silently drift from the
/// picker's actual curated set.
void main() {
  test(
    'the Kokoro catalog entry lists every English CallVoice, in the picker\'s '
    'own grade order',
    () {
      final model = SpeechModelCatalog.byId('sherpa-kokoro-multi-lang-v1_0')!;

      // One catalog line per canonical voice, in the SAME order — a re-grade
      // in call_voices.dart (which re-sorts kCallVoicesEn) must be reflected
      // here without a second edit.
      for (var i = 0; i < kCallVoicesEn.length; i++) {
        expect(
          model.voices[i],
          callVoiceCatalogLabel(kCallVoicesEn[i]),
          reason: 'voice #$i (${kCallVoicesEn[i].name}) out of sync',
        );
      }
    },
  );

  test('the recommended voice carries the "recommended" marker verbatim', () {
    final model = SpeechModelCatalog.byId('sherpa-kokoro-multi-lang-v1_0')!;
    final recommended = kCallVoicesEn.firstWhere(
      (v) => v.note == CallVoiceNote.recommended,
    );
    expect(
      model.voices,
      contains(
        '${recommended.name} (${recommended.region.code}, female — '
        'recommended)',
      ),
    );
  });

  test(
    'the label helper renders name/region/gender/recommendation exactly',
    () {
      const heart = CallVoice(
        sid: 3,
        name: 'Heart',
        note: CallVoiceNote.recommended,
        gender: CallVoiceGender.female,
        region: CallVoiceRegion.us,
        grade: CallVoiceGrade.a,
      );
      expect(callVoiceCatalogLabel(heart), 'Heart (US, female — recommended)');

      const puck = CallVoice(
        sid: 18,
        name: 'Puck',
        gender: CallVoiceGender.male,
        region: CallVoiceRegion.us,
        grade: CallVoiceGrade.cPlus,
      );
      expect(callVoiceCatalogLabel(puck), 'Puck (US, male)');
    },
  );
}
