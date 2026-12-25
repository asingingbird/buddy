import 'dart:convert';

import '../../l10n/app_localizations.dart';

/// Gender label for a cloud TTS speaker, used only for display/ranking — the
/// vendor decides the actual voice.
enum SpeakerGender { unspecified, female, male, neutral }

/// The label to SHOW for a [SpeakerGender].
///
/// The speaker pills used to render `'${g.name[0].toUpperCase()}${g.name
/// .substring(1)}'` in their tooltip — a Title-cased copy of the Dart
/// identifier, which is also the value persisted in `model.<id>.speakers` and
/// the one the voice ranking matches on. So a Chinese dialog labelled its voices
/// "Female" / "Male" while the gender dropdown one tap away read 女 / 男. Keyed
/// on the enum and exhaustive, so a new gender fails to compile rather than
/// leaking its identifier; the stored value never moves.
String speakerGenderLabel(AppLocalizations l10n, SpeakerGender gender) =>
    switch (gender) {
      SpeakerGender.unspecified => l10n.settingsVoiceGenderUnspecified,
      SpeakerGender.female => l10n.settingsVoiceGenderFemale,
      SpeakerGender.male => l10n.settingsVoiceGenderMale,
      SpeakerGender.neutral => l10n.settingsVoiceGenderNeutral,
    };

/// A named cloud TTS voice configured for a model.
///
/// [voiceId] is what's sent to the API (OpenAI's `alloy`, an ElevenLabs
/// `voice_id`); [name] is the short label shown in the picker, with [gender] and
/// [description] as secondary detail. Deepgram has no Speakers at all — there the
/// voice IS the model id.
///
/// Lives in the domain layer (not the settings screen) because the picker is
/// shared: Voice & Speech settings and the in-call voice tab both render these.
class Speaker {
  const Speaker({
    required this.name,
    required this.voiceId,
    required this.gender,
    required this.description,
    this.pinned = false,
  });

  final String name;
  final String voiceId;
  final SpeakerGender gender;
  final String description;

  /// Kept at the front of the model's speakers (owner, 2026-11-20).
  final bool pinned;

  /// This speaker, [pinned] or not.
  Speaker pinnedAs(bool pinned) => Speaker(
    name: name,
    voiceId: voiceId,
    gender: gender,
    description: description,
    pinned: pinned,
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    'voiceId': voiceId,
    'gender': gender.name,
    'description': description,
    if (pinned) 'pinned': true,
  };

  factory Speaker.fromJson(Map<String, dynamic> json) => Speaker(
    name: json['name'] as String? ?? '',
    voiceId: json['voiceId'] as String? ?? '',
    gender: SpeakerGender.values.firstWhere(
      (e) => e.name == json['gender'],
      orElse: () => SpeakerGender.unspecified,
    ),
    description: json['description'] as String? ?? '',
    pinned: json['pinned'] == true,
  );

  /// Parses the JSON list persisted under `model.<id>.speakers`. Returns an
  /// empty list for null/empty/corrupt input — a bad pref must never crash the
  /// picker, it just means "no voices imported yet".
  static List<Speaker> parseList(String? jsonStr) {
    if (jsonStr == null || jsonStr.isEmpty) return [];
    try {
      final list = jsonDecode(jsonStr) as List<dynamic>;
      return list
          .map((e) => Speaker.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Secondary line for a picker row: "女 • Calm narrator". Empty when neither
  /// is set.
  ///
  /// Takes the catalog because the gender half is copy — it used to be
  /// `gender.name`, which put the wire value on a Chinese picker row. The
  /// description is the vendor's own sentence and passes through as written.
  String detail(AppLocalizations l10n) => [
    if (gender != SpeakerGender.unspecified) speakerGenderLabel(l10n, gender),
    if (description.isNotEmpty) description,
  ].join(' • ');
}
