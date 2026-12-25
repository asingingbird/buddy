import 'dart:io';

import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/domain/speech/speech_model_copy.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/weather/weather_labels.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';

/// The display fields a CATALOG or DOMAIN value carries, and the resolver each
/// one must be rendered through.
///
/// These are the leaks a source scanner deliberately cannot chase — not because
/// data flow is unchaseable in general, but because of the shape these
/// particular fields have. `lib/` is full of const data whose
/// `summary`/`description`/`notes` are canonical English by design — logs quote
/// them, the backend resolver matches them, exports carry them — so a scanner
/// broad enough to flag one would flag hundreds of legitimate payload fields and
/// force an allowlist. The same holds for a value that arrives from a BACKEND
/// already formatted in English (a weather condition sentence, an AQI category,
/// a 12-hour clock): there is no English literal in the widget to find, because
/// the words were composed one layer down in the mapper.
///
/// What CAN be pinned exhaustively is the opposite direction: for every catalog
/// entry and every enum value the UI shows, assert its resolver returns real
/// Chinese in a Chinese catalog and never the stored English. A new model or a
/// new enum variant therefore fails HERE (its resolver has no arm for it) rather
/// than shipping English to a Chinese screen. Where the value is not an enum but
/// a formatted string — the weather panel — the guard is a rendered-tree
/// assertion instead, in `weather_panel_l10n_test.dart`.
///
/// Each group names the rendering site it guards, so a failure says which screen
/// regressed.
void main() {
  /// The catalog for [locale], so a resolver can be asserted without pumping a
  /// screen around it.
  Future<AppLocalizations> l10nFor(String locale) =>
      AppLocalizations.delegate.load(Locale(locale));

  late AppLocalizations en;
  late AppLocalizations zh;

  setUpAll(() async {
    en = await l10nFor('en');
    zh = await l10nFor('zh');
  });

  /// Whether [text] contains a Han character — the cheapest proof a zh lookup
  /// resolved rather than falling through to the English template.
  bool isChinese(String text) => RegExp(r'[\u4e00-\u9fff]').hasMatch(text);

  group('speech models — the details sheet (voice_models_screen)', () {
    test('every catalog model has a resolver arm, in both locales', () {
      // The gap this closes: the sheet used to print `model.summary` and friends
      // straight from the catalog, so a Chinese sheet read "Fast multilingual
      // dictation…". A model added without a copy key falls back to that English
      // — which is exactly what this fails on.
      for (final model in SpeechModelCatalog.all) {
        final copy = speechModelCopy(zh, model);
        expect(
          copy.summary,
          isNot(model.summary),
          reason: '${model.id}: summary still the catalog English',
        );
        expect(isChinese(copy.summary), isTrue, reason: model.id);
        expect(copy.notes, isNotNull, reason: '${model.id}: notes missing');
        expect(
          copy.notes,
          isNot(model.notes),
          reason: '${model.id}: notes still the catalog English',
        );
        expect(isChinese(copy.notes!), isTrue, reason: model.id);
        // Bullet lists keep their length — a resolver that dropped an entry
        // would quietly hide a limitation the user needs.
        expect(
          copy.strengths.length,
          model.strengths.length,
          reason: '${model.id}: strengths count changed',
        );
        expect(
          copy.limitations.length,
          model.limitations.length,
          reason: '${model.id}: limitations count changed',
        );
        // The words name the languages a reader knows, not the catalog's
        // routing list: Qwen3 ASR's eight, 22 more and its dialects
        // (owner, 2026-11-20, MODEL-2 A).
        expect(copy.languages, isNotEmpty, reason: '${model.id}: no languages');
        for (final bullet in [...copy.strengths, ...copy.limitations]) {
          expect(isChinese(bullet), isTrue, reason: '${model.id}: "$bullet"');
        }
        for (final language in copy.languages) {
          expect(isChinese(language), isTrue, reason: '${model.id}: $language');
        }
      }
    });

    test('the English resolver still says what the catalog says', () {
      // The translations must not silently redescribe a model: the English arm
      // is the catalog's own sentence, so the two cannot drift.
      for (final model in SpeechModelCatalog.all) {
        final copy = speechModelCopy(en, model);
        expect(copy.summary, model.summary, reason: model.id);
        expect(copy.notes, model.notes, reason: model.id);
        expect(copy.strengths, model.strengths, reason: model.id);
        expect(copy.limitations, model.limitations, reason: model.id);
      }
    });

    test('a representative zh model detail reads entirely in Chinese', () {
      // SenseVoice is the default dictation model — the sheet a first-time user
      // opens. Every line of it, spelled out, so a partial regression (e.g. only
      // the summary resolved) cannot pass.
      final model = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;
      final copy = speechModelCopy(zh, model);
      expect(copy.summary, '5 种语言的快速听写，自动识别所说语言');
      expect(copy.notes, contains('推荐'));
      expect(copy.strengths, hasLength(3));
      expect(copy.strengths.first, contains('5'));
      expect(copy.limitations, hasLength(2));
      // Chinese, not Mandarin (owner, 2026-11-20, MODEL-2 A).
      expect(copy.languages, [
        zh.settingsVoiceLanguageZh,
        zh.settingsVoiceLanguageYue,
        zh.settingsVoiceLanguageEn,
        zh.settingsVoiceLanguageJa,
        zh.settingsVoiceLanguageKo,
      ]);
      // Not one English word from the catalog survived into the rendered sheet.
      for (final english in [
        model.summary,
        model.notes!,
        ...model.strengths,
        ...model.limitations,
        ...model.languages,
      ]) {
        expect([
          copy.summary,
          copy.notes!,
          ...copy.strengths,
          ...copy.limitations,
          ...copy.languages,
        ], isNot(contains(english)));
      }
      // The model's IDENTITY is untouched: displayName names the build, and the
      // id is what the download row and the backend resolver key on.
      expect(model.displayName, 'SenseVoice');
      expect(model.id, 'sherpa-sensevoice-int8');
    });

    test('the catalog itself still holds the canonical English', () {
      // The backend resolver matches `languages` and the log quotes `summary`,
      // so translating the catalog in place would break language routing.
      final sense = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;
      expect(sense.languages, contains('Mandarin'));
      expect(sense.summary, startsWith('Fast dictation in 5 languages'));
    });
  });

  group('STT locales — the dictation pickers (voice settings, mic button)', () {
    test('every offered locale id resolves to a translated label', () {
      // The leak: `SttLocale` carried an English `name` and both pickers printed
      // it, so a Chinese UI listed "English / Cantonese / Japanese".
      const offered = ['', 'en', 'zh', 'yue', 'ja', 'ko'];
      for (final id in offered) {
        final label = sttLocaleLabel(zh, id);
        expect(isChinese(label), isTrue, reason: 'locale "$id" → "$label"');
        expect(label, isNot(id), reason: 'locale "$id" fell back to its id');
      }
      // Each one is its OWN language: a resolver that collapsed two would still
      // pass the check above.
      final labels = [for (final id in offered) sttLocaleLabel(zh, id)];
      expect(labels.toSet().length, labels.length, reason: '$labels');
      // English reads as English.
      expect(sttLocaleLabel(en, 'yue'), 'Cantonese');
      // An id with no catalog name shows the id rather than the wrong language.
      expect(sttLocaleLabel(zh, 'fr'), 'fr');
    });
  });

  group('enum values shown as text', () {
    test('reasoning effort — chat capability bar and its picker agree', () {
      // The leak: the bar printed `effort.name` (the wire value) plus a literal
      // 'auto', so it read "medium"/"auto" beside a picker showing 中/自动.
      for (final effort in [...ReasoningEffort.values, null]) {
        final label = reasoningEffortLabel(zh, effort);
        expect(isChinese(label), isTrue, reason: '$effort → "$label"');
        expect(label, isNot(effort?.name), reason: '$effort');
      }
      expect(reasoningEffortLabel(en, null), 'Auto');
      expect(reasoningEffortLabel(en, ReasoningEffort.medium), 'Med');
      expect(reasoningEffortLabel(en, ReasoningEffort.xhigh), 'XHigh');
      expect(reasoningEffortLabel(zh, ReasoningEffort.xhigh), '超高');
      expect(ReasoningEffort.values.map((e) => reasoningEffortLabel(en, e)), [
        'Min',
        'Low',
        'Med',
        'High',
        'XHigh',
        'Max',
      ]);
      expect(ReasoningEffort.values.map((e) => reasoningEffortLabel(zh, e)), [
        '最小',
        '低',
        '中',
        '高',
        '超高',
        '最大',
      ]);
      expect(
        reasoningEffortLabel(zh, ReasoningEffort.xhigh),
        isNot(reasoningEffortLabel(zh, ReasoningEffort.max)),
      );
      // The wire/storage value is untouched.
      expect(ReasoningEffort.medium.name, 'medium');
      expect(ReasoningEffort.values.map((e) => e.name), [
        'minimal',
        'low',
        'medium',
        'high',
        'xhigh',
        'max',
      ]);
    });

    test('effort surfaces use the shared label, not wire identifiers', () {
      for (final path in [
        // Chat's options bar, shared with Call's Free talk.
        'lib/features/chat/chat_options_bar.dart',
        'lib/features/agents/workshop/workshop_options_bar.dart',
        'lib/features/agents/agent_editor_screen.dart',
        'lib/features/providers/providers_screen.dart',
        'lib/services/llm/llm_service_provider.dart',
      ]) {
        final source = File(path).readAsStringSync();
        expect(source, contains('reasoningEffortLabel('), reason: path);
        expect(source, isNot(contains('Text(effort.name)')), reason: path);
        expect(source, isNot(contains('Text(level.name)')), reason: path);
        expect(source, isNot(contains('CapText(effort.name)')), reason: path);
        expect(source, isNot(contains('known == null ? name')), reason: path);
      }
    });

    test('image quality — the Draw picker', () {
      for (final quality in ImageQuality.values) {
        final label = imageQualityLabel(zh, quality);
        expect(isChinese(label), isTrue, reason: '$quality → "$label"');
        expect(label, isNot(quality.name), reason: '$quality');
      }
      final labels = [
        for (final q in ImageQuality.values) imageQualityLabel(zh, q),
      ];
      expect(labels.toSet().length, labels.length, reason: '$labels');
      // `q.name` remains what a drawing persists and what the backend receives.
      expect(ImageQuality.high.name, 'high');
    });

    test('call voice regions and genders — the shared voice picker', () {
      // Region CODES are identifiers ('US'/'ZH'), so only the words are copy.
      expect(zh.callVoiceGenderFemale, isNot('Female'));
      expect(isChinese(zh.callVoiceGenderFemale), isTrue);
      expect(isChinese(zh.callVoiceGenderMale), isTrue);
    });

    test('speaker gender — the cloud speaker pills and the voice picker', () {
      // The leak: both speaker-pill tooltips built their label from
      // `'${g.name[0].toUpperCase()}${g.name.substring(1)}'` — a Title-cased
      // copy of the Dart identifier — so a Chinese model dialog described its
      // imported voices as "Female"/"Male" while the gender dropdown one tap
      // away read 女/男. Every variant is asserted, INCLUDING neutral and
      // unspecified, which the old expression rendered too.
      for (final gender in SpeakerGender.values) {
        final label = speakerGenderLabel(zh, gender);
        expect(isChinese(label), isTrue, reason: '$gender → "$label"');
        expect(label, isNot(gender.name), reason: '$gender');
        // The Title-cased identifier the pills used to print.
        final titled =
            '${gender.name[0].toUpperCase()}${gender.name.substring(1)}';
        expect(label, isNot(titled), reason: '$gender');
      }
      // Each gender is its OWN word: a resolver that collapsed two would still
      // pass the check above.
      final labels = [
        for (final g in SpeakerGender.values) speakerGenderLabel(zh, g),
      ];
      expect(labels.toSet().length, labels.length, reason: '$labels');
      // Spelled out, so a re-keying to the wrong catalog entry fails here.
      expect(speakerGenderLabel(zh, SpeakerGender.female), '女');
      expect(speakerGenderLabel(zh, SpeakerGender.male), '男');
      expect(speakerGenderLabel(zh, SpeakerGender.neutral), '中性');
      expect(speakerGenderLabel(zh, SpeakerGender.unspecified), '未指定');
      expect(speakerGenderLabel(en, SpeakerGender.female), 'Female');
      expect(speakerGenderLabel(en, SpeakerGender.neutral), 'Neutral');
      expect(speakerGenderLabel(en, SpeakerGender.unspecified), 'Unspecified');
      // The picker's secondary line resolves the gender and passes the vendor's
      // own description through untouched.
      const rachel = Speaker(
        name: 'Rachel',
        voiceId: 'v-rachel',
        gender: SpeakerGender.female,
        description: 'Calm narrator',
      );
      expect(rachel.detail(zh), '女 • Calm narrator');
      expect(rachel.detail(en), 'Female • Calm narrator');
      // `unspecified` is not a word to show — the line is the description alone.
      expect(
        const Speaker(
          name: 'Alloy',
          voiceId: 'alloy',
          gender: SpeakerGender.unspecified,
          description: 'Neutral timbre',
        ).detail(zh),
        'Neutral timbre',
      );
      // The wire/storage value is untouched: `gender.name` is what
      // `model.<id>.speakers` persists and what `Speaker.fromJson` matches.
      expect(SpeakerGender.female.name, 'female');
      expect(
        Speaker.fromJson(const {
          'name': 'Rachel',
          'voiceId': 'v-rachel',
          'gender': 'female',
          'description': '',
        }).gender,
        SpeakerGender.female,
      );
      expect(rachel.toJson()['gender'], 'female');
    });

    test('call level — the level tab on the call screen', () {
      // The leak: `CallLevel` carried a `label` getter returning
      // 'Beginner'/'Intermediate'/'Advanced' and the level tab rendered it, so a
      // Chinese screen listed three English headings above three Chinese
      // descriptions.
      for (final level in CallLevel.values) {
        final title = callLevelTitle(zh, level);
        expect(isChinese(title), isTrue, reason: '$level → "$title"');
        expect(title, isNot(level.name), reason: '$level');
      }
      final titles = [for (final l in CallLevel.values) callLevelTitle(zh, l)];
      expect(titles.toSet().length, titles.length, reason: '$titles');
      expect(callLevelTitle(zh, CallLevel.beginner), '初级');
      expect(callLevelTitle(zh, CallLevel.intermediate), '中级');
      expect(callLevelTitle(zh, CallLevel.advanced), '高级');
      expect(callLevelTitle(en, CallLevel.beginner), 'Beginner');
      expect(callLevelTitle(en, CallLevel.intermediate), 'Intermediate');
      expect(callLevelTitle(en, CallLevel.advanced), 'Advanced');
      // IDENTITY is untouched, in both directions that matter:
      //  * `name` is what `call.level` persists and what the notifier restores.
      //  * `promptDirective` is what the MODEL is instructed with, and it must
      //    stay English however the UI is localized — a translated directive
      //    would change how the model speaks.
      expect(CallLevel.intermediate.name, 'intermediate');
      expect(
        CallLevel.values.where((e) => e.name == 'advanced').single,
        CallLevel.advanced,
      );
      for (final level in CallLevel.values) {
        expect(
          isChinese(level.promptDirective),
          isFalse,
          reason: '$level: the system prompt must stay English',
        );
      }
      expect(CallLevel.beginner.promptDirective, contains('BEGINNER'));
    });

    test('provider kind — the providers list and its add/edit dialog', () {
      // The leak: the collapsed provider row and the Kind picker both printed
      // `kind.label`, so a Chinese providers screen read "OpenAI-Compatible" and
      // "On-Device". Those two are DESCRIPTIONS, not names — unlike the three
      // vendors, which must survive translation intact.
      const vendors = {
        ProviderKind.openai: 'OpenAI',
        ProviderKind.anthropic: 'Anthropic',
        ProviderKind.googleGenAI: 'Google GenAI',
      };
      vendors.forEach((kind, name) {
        expect(
          providerKindLabel(zh, kind),
          name,
          reason: 'a vendor name is not copy — translating it names nobody',
        );
        expect(providerKindLabel(en, kind), name);
      });
      // The two descriptive kinds read naturally in Chinese, and the vendor's
      // own spelling survives inside the compatible one.
      expect(providerKindLabel(zh, ProviderKind.openAiCompatible), 'OpenAI 兼容');
      expect(
        providerKindLabel(en, ProviderKind.openAiCompatible),
        'OpenAI-compatible',
      );
      // No kind renders its identifier, and no two collapse together.
      final labels = [
        for (final k in ProviderKind.values) providerKindLabel(zh, k),
      ];
      expect(labels.toSet().length, labels.length, reason: '$labels');
      for (final kind in ProviderKind.values) {
        expect(providerKindLabel(zh, kind), isNot(kind.name), reason: '$kind');
      }
      // `.label` stays the CANONICAL English: config export writes it and log
      // lines quote it, so it must read the same whatever the UI language is.
      expect(ProviderKind.openAiCompatible.label, 'OpenAI-Compatible');
      // And `name` is still the stored value the config service resolves.
      expect(ProviderKind.openAiCompatible.name, 'openAiCompatible');
    });

    test('seeded tags — Local/Live/Batch — resolve by stable id, not label', () {
      // The leak: three app-owned seed tags (id `seed_local`, `vseed_live`,
      // `vseed_batch`) carry an English `label` set once at seed time and every
      // chip/chip-dialog rendered that field verbatim, so a Chinese providers
      // screen (and the voice-model tag pickers) showed "Local"/"Live"/"Batch"
      // beside otherwise-translated chrome.
      const local = ent.Tag(id: ent.kLocalTagId, label: 'Local', colorValue: 1);
      const live = ent.Tag(id: ent.kLiveTagId, label: 'Live', colorValue: 2);
      const batch = ent.Tag(id: ent.kBatchTagId, label: 'Batch', colorValue: 3);
      for (final t in [local, live, batch]) {
        final shown = ent.tagLabel(zh, t);
        expect(isChinese(shown), isTrue, reason: '${t.id} → "$shown"');
        expect(shown, isNot(t.label), reason: t.id);
      }
      expect(ent.tagLabel(zh, local), '本地');
      expect(ent.tagLabel(zh, live), '实时');
      expect(ent.tagLabel(zh, batch), '批处理');
      // English reads as the seeded label itself — translating would be a
      // no-op there, but the resolver still has to route through the catalog
      // rather than short-circuit on the id.
      expect(ent.tagLabel(en, local), 'Local');
      expect(ent.tagLabel(en, live), 'Live');
      expect(ent.tagLabel(en, batch), 'Batch');
      // A USER-CREATED tag — any id outside the three seeded ones — is DATA,
      // not copy: the resolver must return it completely unchanged in both
      // locales, or a user's own tag name would be silently replaced.
      const custom = ent.Tag(
        id: '1700000000000000',
        label: 'MyFavorites',
        colorValue: 4,
      );
      expect(ent.tagLabel(zh, custom), 'MyFavorites');
      expect(ent.tagLabel(en, custom), 'MyFavorites');
      // The STORED id/label are untouched by resolving through the catalog —
      // this is a render-edge lookup, not a migration.
      expect(local.id, 'seed_local');
      expect(local.label, 'Local');
      expect(live.id, 'vseed_live');
      expect(batch.id, 'vseed_batch');
    });
  });

  group('draw failures — the picture card', () {
    test('an interruption and an untyped backend refusal are localized', () {
      // Provider diagnostics belong in the log, not in the localized card.
      expect(drawFailureLabel(zh, const DrawInterrupted()), '已中断');
      expect(drawFailureLabel(en, const DrawInterrupted()), 'Interrupted');
      const refusal = 'content_policy_violation: prompt rejected';
      expect(
        drawFailureLabel(zh, const DrawBackendFailure(refusal)),
        zh.errorGeneral,
      );
      expect(
        drawFailureLabel(en, const DrawBackendFailure(refusal)),
        en.errorGeneral,
      );
      // No failure renders nothing at all.
      expect(drawFailureLabel(zh, null), isNull);
    });
  });

  group('image option sentinel', () {
    test("'Auto' renders localized while staying the stored value", () {
      expect(displayImageOption(zh, kAutoImageOption), isNot(kAutoImageOption));
      expect(isChinese(displayImageOption(zh, kAutoImageOption)), isTrue);
      // A concrete value is a measurement, not copy.
      expect(displayImageOption(zh, '16:9'), '16:9');
      expect(displayImageOption(zh, '1024x1024'), '1024x1024');
      expect(kAutoImageOption, 'Auto');
    });
  });

  group('weather — the panel (hero, AQI chip, forecast rows)', () {
    // The condition and the AQI band are the two weather values that ARE enums,
    // so they belong in this file's exhaustive-resolver shape. The day headings
    // and the clocks are formatted from instants rather than resolved from an
    // enum, so they are pinned on the rendered tree in
    // `weather_panel_l10n_test.dart` instead — where the assertion can also
    // prove the English shape is gone from the panel.
    test('every condition has a resolver arm, in both locales', () {
      for (final condition in WeatherCondition.values) {
        final label = weatherConditionLabel(zh, condition);
        expect(isChinese(label), isTrue, reason: '$condition → "$label"');
        expect(label, isNot(condition.name), reason: '$condition');
      }
      // No two conditions collapse to one word — a resolver keyed to the wrong
      // catalog entry would still pass the check above.
      final labels = [
        for (final c in WeatherCondition.values) weatherConditionLabel(zh, c),
      ];
      expect(labels.toSet().length, labels.length, reason: '$labels');
      // Spelled out, both directions.
      expect(weatherConditionLabel(zh, WeatherCondition.partlyCloudyDay), '多云');
      expect(
        weatherConditionLabel(en, WeatherCondition.partlyCloudyDay),
        'Partly cloudy',
      );
    });

    test('every AQI band on both published scales has a resolver arm', () {
      for (final band in UsAqiBand.values) {
        final label = usAqiBandLabel(zh, band);
        expect(isChinese(label), isTrue, reason: '$band → "$label"');
        expect(label, isNot(band.name), reason: '$band');
      }
      for (final band in EuAqiBand.values) {
        final label = euAqiBandLabel(zh, band);
        expect(isChinese(label), isTrue, reason: '$band → "$label"');
        expect(label, isNot(band.name), reason: '$band');
      }
      // The number is a MEASUREMENT and the vendor's `category` is the canonical
      // English the cache keeps; the band is derived from the number at render
      // time, which is what makes the Chinese chip Chinese.
      const waqi = AirQuality(
        aqi: 175,
        category: 'Unhealthy',
        scale: AqiScale.us,
      );
      expect(aqiBandLabel(zh, waqi), '中度污染');
      expect(aqiBandLabel(en, waqi), 'Unhealthy');
      expect(waqi.category, 'Unhealthy');
      expect(waqi.aqi, 175);
    });
  });
}
