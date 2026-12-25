/// The script a piece of text is written in — the vocabulary the TTS routing and
/// the UI both speak.
///
/// Lives in `domain/` because a [SpeechScript] crosses the boundary: the sherpa
/// backend classifies a segment, a `TtsUnsupportedScript` event carries the
/// value up, and the controller turns it into localized copy. Passing a LABEL
/// instead put an English word ('Chinese') inside a translated sentence, so the
/// enum is the contract and every rendering resolves it through the catalog.
///
/// The classifier itself is `services/speech/tts_script.dart`.
library;

/// The scripts we distinguish for voice routing. [neutral] means the segment
/// has no script-bearing runes (only digits / punctuation / symbols, e.g.
/// `[9]` or `2026`) — safe for ANY voice.
enum SpeechScript { latin, han, hangul, kana, devanagari, other, neutral }
