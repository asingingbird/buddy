import 'package:buddy/services/speech/kokoro_languages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('read-aloud routing ignores a voice-picker language for real text', () {
    expect(
      detectReadAloudTextLanguage(
        'Bonjour tout le monde, je suis heureuse de vous voir.',
        fallback: 'zh',
      ),
      'fr',
    );
  });
}
