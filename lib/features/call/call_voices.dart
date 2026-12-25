import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/text/flag_text.dart';
import '../../ui/widgets/whole_words_text.dart';

/// The voice's speaking region — the stable identity the pickers group and label
/// by. `code`/`flag` are the rendered form; the ENUM is what code branches on,
/// so a display string can be reworded without changing behavior. On-device
/// voices are American English only.
enum CallVoiceRegion {
  us(code: 'US', flag: '🇺🇸');

  const CallVoiceRegion({required this.code, required this.flag});

  /// Two-letter region code shown beside the flag. An identifier, not copy.
  final String code;

  /// Regional indicator pair. Needs [buildFlagAwareSpans] to render on Linux.
  final String flag;
}

/// The voice's presented gender. Kokoro ships these two; the label and head
/// icon are derived, never stored.
enum CallVoiceGender { female, male }

/// Published Kokoro overall grade, ordered best to worst.
enum CallVoiceGrade { a, aMinus, bMinus, cPlus, c, cMinus, ungraded }

/// Why a voice carries a marker beside its name. A TYPED variant rather than a
/// string tag, so [CallVoice.noteLabel] resolves it through the catalog.
enum CallVoiceNote {
  /// The pick this app recommends. Rendered as localized copy.
  recommended,
}

/// A selectable TTS voice, shared by the Voice & Speech settings picker and the
/// in-call voice tab so both render identically.
///
/// On-device read-aloud is Kokoro v1.0 (`kokoro-multi-lang-v1_0`) with
/// American English pronunciation, exposing its American voices graded A/B/C+.
/// [sid] is the integer speaker id passed to sherpa.
class CallVoice {
  const CallVoice({
    required this.sid,
    required this.name,
    required this.gender,
    required this.region,
    required this.grade,
    this.note,
  });

  final int sid;

  /// The voice's own name as the vendor ships it (`Bella`). An identity, not
  /// copy — [nameLabel] decides what is actually shown.
  final String name;

  final CallVoiceGender gender;
  final CallVoiceRegion region;
  final CallVoiceGrade grade;

  /// Recommendation marker; null when the voice carries none. The picker
  /// renders it through [noteLabel].
  final CallVoiceNote? note;

  /// Regional indicator pair for [region] — kept as a getter so call sites that
  /// only need the flag do not have to reach through the enum.
  String get flag => region.flag;

  /// Head icon by gender (Material `face_3` = feminine, `face_6` = masculine).
  /// Rendered as the list tile's leading widget.
  IconData get icon =>
      gender == CallVoiceGender.female ? Icons.face_3 : Icons.face_6;

  /// Full gender word for the picker ("Female"/"Male").
  String genderLabel(AppLocalizations l10n) => switch (gender) {
    CallVoiceGender.female => l10n.callVoiceGenderFemale,
    CallVoiceGender.male => l10n.callVoiceGenderMale,
  };

  /// The rendered form of [note], or null when the voice carries no marker.
  ///
  /// Resolved BY VALUE and localized. The match is exhaustive, so a new marker
  /// cannot silently fall back to English.
  String? noteLabel(AppLocalizations l10n) => switch (note) {
    null => null,
    CallVoiceNote.recommended => l10n.callVoiceNoteBest,
  };

  /// The display name: the vendor-given voice name.
  String nameLabel(AppLocalizations l10n) => name;

  /// Compact one-line label for the selected-speaker subtitle (NOT the picker
  /// rows, which use [row] for column alignment). e.g. "Bella · Female · 🇺🇸 US".
  /// Needs [compactSpans] to render the flag on Linux.
  String compactLabel(AppLocalizations l10n) {
    final tag = noteLabel(l10n);
    return '${nameLabel(l10n)} · ${genderLabel(l10n)} · '
        '${region.flag} ${region.code}${tag == null ? '' : ' · $tag'}';
  }

  /// [compactLabel] as flag-aware inline spans so the flag renders on Linux.
  List<InlineSpan> compactSpans(AppLocalizations l10n, TextStyle base) =>
      buildFlagAwareSpans(compactLabel(l10n), base);

  /// Compact, localized columns; the name and optional note own the remainder.
  /// Measure the same complete label sets for every row so columns stay aligned
  /// without distributing unused space through stretched flex columns.
  Widget row(AppLocalizations l10n, TextStyle base) => Builder(
    builder: (context) {
      final style = (Theme.of(context).textTheme.bodyLarge ?? const TextStyle())
          .merge(base);
      final muted = style.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      );
      final painter = TextPainter(
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      );
      double widest(Iterable<InlineSpan> labels) {
        var width = 0.0;
        for (final label in labels) {
          painter.text = label;
          painter.layout();
          if (painter.width > width) width = painter.width;
        }
        return width.ceilToDouble();
      }

      final genderWidth = widest([
        TextSpan(text: l10n.callVoiceGenderFemale, style: style),
        TextSpan(text: l10n.callVoiceGenderMale, style: style),
      ]);
      final countryWidth = widest([
        for (final region in CallVoiceRegion.values)
          TextSpan(
            children: buildFlagAwareSpans(
              '${region.flag} ${region.code}',
              muted,
            ),
          ),
      ]);
      final separatorWidth = widest([TextSpan(text: ' · ', style: muted)]);
      painter.dispose();
      final tag = noteLabel(l10n);
      return LayoutBuilder(
        builder: (context, constraints) {
          // Compact widths stay unchanged normally. At large accessibility
          // scales, constrain both metadata columns uniformly and let text
          // wrap, preserving alignment and some space for the voice identity.
          final metadataBudget =
              (constraints.maxWidth - separatorWidth * 2) * 0.7;
          final ratio = (metadataBudget / (genderWidth + countryWidth)).clamp(
            0.0,
            1.0,
          );
          return Semantics(
            label:
                '${genderLabel(l10n)} · ${region.flag} ${region.code} · '
                '${nameLabel(l10n)}${tag == null ? '' : ' · $tag'}',
            child: ExcludeSemantics(
              // One baseline for the four: 女's taller Chinese line put it
              // 1.3 px under the rest, and the flag's line 0.8 px above
              // (owner, 2026-11-14).
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  SizedBox(
                    width: genderWidth * ratio,
                    child: Text(genderLabel(l10n), style: style),
                  ),
                  Text(' · ', style: muted),
                  SizedBox(
                    width: countryWidth * ratio,
                    child: Text.rich(
                      TextSpan(
                        children: buildFlagAwareSpans(
                          '${region.flag} ${region.code}',
                          muted,
                        ),
                      ),
                    ),
                  ),
                  Text(' · ', style: muted),
                  // The name and its note are one label by XC-45.12's
                  // rule: they wrap between words, and a word wider than
                  // the column ("Recommended" at Text size 20 and the
                  // system's text at ×2 in a computer window) draws the
                  // whole label at the size it needs, never split (owner,
                  // 2026-11-30, CALL-59.1 A).
                  Expanded(
                    child: WholeWordsRichText(
                      TextSpan(
                        children: [
                          TextSpan(text: nameLabel(l10n), style: style),
                          if (tag != null)
                            TextSpan(text: ' · $tag', style: muted),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

/// The nine highest-grade American English voices, in speaker-id order.
/// Upstream's overall-grade order is A, A-, B-, then C+; [kCallVoicesEn]
/// presents them in that order, ties keeping the speaker-id order.
const List<CallVoice> _enVoicesBySid = [
  CallVoice(
    sid: 1,
    name: 'Aoede',
    gender: CallVoiceGender.female,
    region: CallVoiceRegion.us,
    grade: CallVoiceGrade.cPlus,
  ),
  CallVoice(
    sid: 2,
    name: 'Bella',
    gender: CallVoiceGender.female,
    region: CallVoiceRegion.us,
    grade: CallVoiceGrade.aMinus,
  ),
  CallVoice(
    sid: 3,
    name: 'Heart',
    note: CallVoiceNote.recommended,
    gender: CallVoiceGender.female,
    region: CallVoiceRegion.us,
    grade: CallVoiceGrade.a,
  ),
  CallVoice(
    sid: 5,
    name: 'Kore',
    gender: CallVoiceGender.female,
    region: CallVoiceRegion.us,
    grade: CallVoiceGrade.cPlus,
  ),
  CallVoice(
    sid: 6,
    name: 'Nicole',
    gender: CallVoiceGender.female,
    region: CallVoiceRegion.us,
    grade: CallVoiceGrade.bMinus,
  ),
  CallVoice(
    sid: 9,
    name: 'Sarah',
    gender: CallVoiceGender.female,
    region: CallVoiceRegion.us,
    grade: CallVoiceGrade.cPlus,
  ),
  CallVoice(
    sid: 14,
    name: 'Fenrir',
    gender: CallVoiceGender.male,
    region: CallVoiceRegion.us,
    grade: CallVoiceGrade.cPlus,
  ),
  CallVoice(
    sid: 16,
    name: 'Michael',
    gender: CallVoiceGender.male,
    region: CallVoiceRegion.us,
    grade: CallVoiceGrade.cPlus,
  ),
  CallVoice(
    sid: 18,
    name: 'Puck',
    gender: CallVoiceGender.male,
    region: CallVoiceRegion.us,
    grade: CallVoiceGrade.cPlus,
  ),
];

/// American English voices ordered by published grade, best to worst.
final List<CallVoice> kCallVoicesEn = List<CallVoice>.unmodifiable(
  _enVoicesBySid.toList()..sort(_compareVoiceGrade),
);

/// Call's auto-detect choice: the learner speaks any language and Call
/// follows. Recognizers detect the spoken language, the tutor replies in it,
/// and the cloud voice reads whatever the tutor writes.
const kCallLanguageAuto = 'auto';

/// Call's languages in picker order: [kCallLanguageAuto], then popular
/// practice languages. Kokoro, the on-device voice, reads English only, so with
/// on-device read-aloud the picker offers English alone; a cloud read-aloud
/// model offers them all, without checking which ones the chosen models handle
/// (owner, 2026-11-06: the learner finds out).
const kCallLanguages = [
  kCallLanguageAuto,
  'en',
  'zh',
  'es',
  'fr',
  'de',
  'it',
  'pt',
  'ja',
  'ko',
];

int _compareVoiceGrade(CallVoice a, CallVoice b) {
  final grade = a.grade.index.compareTo(b.grade.index);
  return grade != 0 ? grade : a.sid.compareTo(b.sid);
}

/// The offered on-device voice with sherpa speaker [sid], or null.
CallVoice? callVoiceBySid(int sid) {
  for (final v in kCallVoicesEn) {
    if (v.sid == sid) return v;
  }
  return null;
}

/// Canonical ENGLISH one-line label for [v], e.g. `"Heart (US, female —
/// recommended)"`. Deliberately NOT [CallVoice.nameLabel]/[compactLabel]: those
/// resolve through [AppLocalizations] for the picker UI, while catalog prose
/// (like [SpeechModel.voices]) is canonical, untranslated English by design —
/// it's what the resolver's own log lines quote and what an English details
/// sheet renders verbatim (see `rendered_display_fields_test.dart`). This is
/// the single source that string is derived from, so the catalog's voice list
/// can never drift from the picker's curated set — before this, the catalog
/// carried its own hand-typed copy of the same ten names/grades/regions, which
/// a picker update (a re-graded voice, a swapped recommendation) had no way to
/// keep in sync with.
String callVoiceCatalogLabel(CallVoice v) {
  final gender = v.gender == CallVoiceGender.female ? 'female' : 'male';
  final tag = v.note == CallVoiceNote.recommended ? ' — recommended' : '';
  return '${v.name} (${v.region.code}, $gender$tag)';
}

/// Canonical ENGLISH catalog voice list (see [callVoiceCatalogLabel]). Used
/// only by [SpeechModelCatalog]'s prose, never by a picker — those render
/// [CallVoice] directly through [AppLocalizations].
List<String> callVoiceCatalogLabels() => [
  for (final v in kCallVoicesEn) callVoiceCatalogLabel(v),
];
