import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/repos/repos_provider.dart';
import '../../l10n/app_localizations.dart';
import 'call_voices.dart';

/// Persisted "providerId/modelId" for the Call REPLY model (what buddy speaks).
/// Null = follow the app's current chat model. See
/// [callGrammarModelRefProvider] for the grammar-check counterpart.
class CallReplyModelRefNotifier extends Notifier<String?> {
  static const _key = 'call.replyModelRef';
  Future<void> ready = Future.value();
  int _version = 0;

  @override
  String? build() {
    final version = _version;
    ready = Future.microtask(() async {
      final v = await ref.read(settingsRepoProvider).getString(_key);
      if (!ref.mounted || version != _version) return;
      if (v == null || v.isEmpty) return;
      state = v;
    });
    return null;
  }

  Future<void> set(String? value) async {
    _version++;
    state = value;
    final repo = ref.read(settingsRepoProvider);
    if (value == null || value.isEmpty) {
      await repo.remove(_key);
    } else {
      await repo.setString(_key, value);
    }
  }
}

final callReplyModelRefProvider =
    NotifierProvider<CallReplyModelRefNotifier, String?>(
      CallReplyModelRefNotifier.new,
    );

/// Persisted "providerId/modelId" for the Call GRAMMAR-CHECK model. Null =
/// follow the app's current chat model. A fast, accurate model is
/// recommended here (short structured output).
class CallGrammarModelRefNotifier extends Notifier<String?> {
  static const _key = 'call.grammarModelRef';
  Future<void> ready = Future.value();
  int _version = 0;

  @override
  String? build() {
    final version = _version;
    ready = Future.microtask(() async {
      final v = await ref.read(settingsRepoProvider).getString(_key);
      if (!ref.mounted || version != _version) return;
      if (v == null || v.isEmpty) return;
      state = v;
    });
    return null;
  }

  Future<void> set(String? value) async {
    _version++;
    state = value;
    final repo = ref.read(settingsRepoProvider);
    if (value == null || value.isEmpty) {
      await repo.remove(_key);
    } else {
      await repo.setString(_key, value);
    }
  }
}

final callGrammarModelRefProvider =
    NotifierProvider<CallGrammarModelRefNotifier, String?>(
      CallGrammarModelRefNotifier.new,
    );

/// Persisted "providerId/modelId" for the Call PRONUNCIATION model — the one
/// that listens to the learner's recording and says which word came out wrong.
///
/// Null = off, and off is the default: this sends AUDIO to a provider, so it is
/// opt-in rather than something a user discovers having already happened.
///
/// Unlike the reply and grammar models, only a model that can HEAR is eligible
/// (`ModelCapabilities.audioIn`, set by the provider auto-detect probe). Most
/// chat models cannot, so the picker filters on it.
class CallPronModelRefNotifier extends Notifier<String?> {
  static const _key = 'call.pronModelRef';
  Future<void> ready = Future.value();
  int _version = 0;

  @override
  String? build() {
    final version = _version;
    ready = Future.microtask(() async {
      final v = await ref.read(settingsRepoProvider).getString(_key);
      if (!ref.mounted || version != _version) return;
      if (v != null && v.isNotEmpty) state = v;
    });
    return null;
  }

  Future<void> set(String? value) async {
    _version++;
    state = value;
    final repo = ref.read(settingsRepoProvider);
    if (value == null || value.isEmpty) {
      await repo.remove(_key);
    } else {
      await repo.setString(_key, value);
    }
  }
}

final callPronModelRefProvider =
    NotifierProvider<CallPronModelRefNotifier, String?>(
      CallPronModelRefNotifier.new,
    );

/// Shapes tutor reply difficulty and pronunciation assessment expectations.
/// Beginners prioritize intelligibility; advanced learners work on precision.
///
/// [free] is no tutor at all: Free talk, a plain spoken conversation about
/// anything, with web search, as Chat is with the voice (owner, 2026-11-24).
/// It has no level directive, no corrections, pronunciation checks, tips or
/// suggested topics, and the provider's own reasoning and temperature; the
/// whole call is its context. [isTutor] is the one test for all of that.
enum CallLevel {
  beginner,
  intermediate,
  advanced,
  free;

  /// Whether this level is a tutor's: false for [free] alone.
  bool get isTutor => this != CallLevel.free;

  /// A directive appended to the system prompt to shape reply difficulty.
  /// Empty for [free], whose replies follow `CallController.freeTalkPrompt`
  /// and no tutor prompt.
  String get promptDirective => switch (this) {
    CallLevel.beginner =>
      'The learner is a BEGINNER. Use very simple, short sentences and only '
          'common everyday words. Speak slowly and clearly, one idea at a '
          'time. Avoid idioms, slang, and complex grammar.',
    CallLevel.intermediate =>
      'The learner is INTERMEDIATE. Use natural but clear language with '
          'common vocabulary. Keep sentences a moderate length; a little '
          'idiom is fine if the meaning is clear from context.',
    CallLevel.advanced =>
      'The learner is ADVANCED. Speak naturally at a normal pace with rich '
          'vocabulary, idioms, and varied sentence structure, as you would '
          'with a native speaker.',
    CallLevel.free => '',
  };
}

/// The title to SHOW for a [CallLevel] — the level tab's row heading, above the
/// description the same row already localizes.
///
/// The enum used to carry a `label` getter returning 'Beginner' /
/// 'Intermediate' / 'Advanced', and the level tab rendered it, so a Chinese
/// screen listed three English headings over three Chinese descriptions. Keyed on
/// the enum and exhaustive; the level's IDENTITY is untouched — [CallLevel.name]
/// is still what `call.level` persists and [CallLevel.promptDirective] is still
/// the English the model is instructed with.
String callLevelTitle(AppLocalizations l10n, CallLevel level) =>
    switch (level) {
      CallLevel.beginner => l10n.callLevelBeginnerTitle,
      CallLevel.intermediate => l10n.callLevelIntermediateTitle,
      CallLevel.advanced => l10n.callLevelAdvancedTitle,
      CallLevel.free => l10n.callLevelFreeTitle,
    };

/// The description under [level]'s row on the Level tab.
String callLevelDescription(AppLocalizations l10n, CallLevel level) =>
    switch (level) {
      CallLevel.beginner => l10n.callLevelBeginner,
      CallLevel.intermediate => l10n.callLevelIntermediate,
      CallLevel.advanced => l10n.callLevelNative,
      CallLevel.free => l10n.callLevelFree,
    };

/// Persisted learner level for replies and pronunciation. Default: intermediate.
///
/// Also remembers the last tutor level ([tutorLevel]), which a tutor call
/// reopened from History at Free talk goes back to ([matchSession]).
class CallLevelNotifier extends Notifier<CallLevel> {
  static const _key = 'call.level';
  static const _tutorKey = 'call.tutorLevel';
  Future<void> ready = Future.value();
  int _version = 0;

  /// The tutor level last chosen: the level itself while it is a tutor's.
  CallLevel get tutorLevel => state.isTutor ? state : _tutorLevel;
  CallLevel _tutorLevel = CallLevel.intermediate;

  @override
  CallLevel build() {
    final version = _version;
    ready = Future.microtask(() async {
      final settings = ref.read(settingsRepoProvider);
      final v = await settings.getString(_key);
      final tutor = await settings.getString(_tutorKey);
      if (!ref.mounted || version != _version) return;
      final saved = CallLevel.values.where((e) => e.name == tutor).firstOrNull;
      final match = CallLevel.values.where((e) => e.name == v).firstOrNull;
      // A level saved before Free talk came has no tutor key of its own: it
      // is the last tutor level (REG-312 line 4).
      final lastTutor = saved != null && saved.isTutor ? saved : match;
      if (lastTutor != null && lastTutor.isTutor) _tutorLevel = lastTutor;
      if (match != null) state = match;
    });
    return CallLevel.intermediate;
  }

  Future<void> set(CallLevel value) async {
    _version++;
    state = value;
    final settings = ref.read(settingsRepoProvider);
    await settings.setString(_key, value.name);
    if (value.isTutor) {
      _tutorLevel = value;
      await settings.setString(_tutorKey, value.name);
    }
  }

  /// The level for a call of this kind: Free talk for a Free talk call, the
  /// last tutor level for a tutor's. Unchanged when it already is one; the
  /// saved level is loaded first, so it is that one which is compared.
  Future<void> matchSession({required bool freeTalk}) async {
    await ready;
    if (!ref.mounted || freeTalk == !state.isTutor) return;
    await set(freeTalk ? CallLevel.free : tutorLevel);
  }
}

final callLevelProvider = NotifierProvider<CallLevelNotifier, CallLevel>(
  CallLevelNotifier.new,
);

/// The language the learner is practising. Default: English.
///
/// PERSISTED, because it was not: the picker changed the running call, but the
/// screen was constructed with a route parameter that defaulted to 'en', so
/// leaving Call and coming back silently reset the language — and the greeting,
/// the topics and the tips all came back in English for someone practising
/// Chinese.
class CallLanguageNotifier extends Notifier<String> {
  static const _key = 'call.language';
  static const _supported = kCallLanguages;
  Future<void> ready = Future.value();
  int _version = 0;

  @override
  String build() {
    final version = _version;
    // Read before the wait: the call reads the language as it is built, and
    // the provider scope can go before the saved one loads (Delete all data,
    // a restore), when this ref can't be read.
    final settings = ref.read(settingsRepoProvider);
    ready = Future.microtask(() async {
      final v = await settings.getString(_key);
      if (!ref.mounted || version != _version) return;
      if (v != null && _supported.contains(v)) state = v;
    });
    return 'en';
  }

  Future<void> set(String value) async {
    if (!_supported.contains(value)) return;
    _version++;
    state = value;
    await ref.read(settingsRepoProvider).setString(_key, value);
  }
}

final callLanguageProvider = NotifierProvider<CallLanguageNotifier, String>(
  CallLanguageNotifier.new,
);

/// The call's language as its title and picker row: the language's own name
/// (the learner picks a language to SPEAK), or Auto-detect in the UI language.
String callLanguageLabel(AppLocalizations l10n, String language) =>
    switch (language) {
      kCallLanguageAuto => l10n.callLanguageAuto,
      'zh' => l10n.callLanguageChinese,
      'es' => l10n.callLanguageEs,
      'fr' => l10n.callLanguageFr,
      'de' => l10n.callLanguageDe,
      'it' => l10n.callLanguageIt,
      'pt' => l10n.callLanguagePt,
      'ja' => l10n.callLanguageJa,
      'ko' => l10n.callLanguageKo,
      _ => l10n.callLanguageEnglish,
    };

/// The language's English name for the model prompts. Auto-detect has no
/// name, so it reads as the language the learner happens to speak.
String callLanguagePromptName(String language) => switch (language) {
  kCallLanguageAuto => 'the language the learner speaks',
  'zh' => 'Mandarin Chinese',
  'es' => 'Spanish',
  'fr' => 'French',
  'de' => 'German',
  'it' => 'Italian',
  'pt' => 'Portuguese',
  'ja' => 'Japanese',
  'ko' => 'Korean',
  _ => 'English',
};

/// Whether to offer reply hints when the learner goes quiet. Default: on.
///
/// On by default because the people most helped by it are the least likely to
/// go looking for a setting — someone stuck for words is not browsing options.
/// Off for anyone who finds them distracting, or who would rather sit with the
/// silence and work it out, which is its own kind of practice.
class CallHintsNotifier extends Notifier<bool> {
  static const _key = 'call.hints';

  /// Done once the saved setting is read; the app's launch waits for it, so
  /// the tutor bar's bulb is lit or dimmed as saved from its first frame.
  Future<void> ready = Future.value();

  @override
  bool build() {
    // The provider scope can be replaced while this reads (Delete all data,
    // a restore), closing the database; a failed read is logged, leaving
    // Tips on.
    final settings = ref.read(settingsRepoProvider);
    ready = Future.microtask(() async {
      try {
        final v = await settings.getBool(_key);
        if (ref.mounted && v != null) state = v;
      } catch (error, stack) {
        AppLog.error('call', 'hints setting load failed', error, stack);
      }
    });
    return true;
  }

  Future<void> set(bool value) async {
    state = value;
    await ref.read(settingsRepoProvider).setBool(_key, value);
  }
}

final callHintsProvider = NotifierProvider<CallHintsNotifier, bool>(
  CallHintsNotifier.new,
);
