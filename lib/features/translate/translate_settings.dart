import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/repos_provider.dart';
import '../../l10n/app_localizations.dart';

/// Persisted "providerId/modelId" for the Translate model. Null = follow the
/// app's current chat model. Image mode sends locally recognized text, so it
/// does not require vision support.
class TranslateModelRefNotifier extends Notifier<String?> {
  static const _key = 'translate.modelRef';

  @override
  String? build() {
    Future.microtask(() async {
      final v = await ref.read(settingsRepoProvider).getString(_key);
      if (v != null) state = v;
    });
    return null;
  }

  Future<void> set(String? value) async {
    state = value;
    final repo = ref.read(settingsRepoProvider);
    if (value == null || value.isEmpty) {
      await repo.remove(_key);
    } else {
      await repo.setString(_key, value);
    }
  }
}

final translateModelRefProvider =
    NotifierProvider<TranslateModelRefNotifier, String?>(
      TranslateModelRefNotifier.new,
    );

/// Translation languages. `auto` is source-only; an empty destination disables
/// translation until the user chooses a language.
enum TranslateLang {
  empty,
  auto,
  en,
  zh,
  ja,
  ko,
  es,
  fr,
  de;

  /// Human label for the picker.
  String label(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return switch (this) {
      TranslateLang.empty => '',
      TranslateLang.auto => l10n.translateLangAuto,
      TranslateLang.en => l10n.translateLangEn,
      TranslateLang.zh => l10n.translateLangZh,
      TranslateLang.ja => l10n.translateLangJa,
      TranslateLang.ko => l10n.translateLangKo,
      TranslateLang.es => l10n.translateLangEs,
      TranslateLang.fr => l10n.translateLangFr,
      TranslateLang.de => l10n.translateLangDe,
    };
  }

  /// The name used in the model prompt (auto has no prompt name). Always English.
  String? get promptName => switch (this) {
    TranslateLang.empty => null,
    TranslateLang.auto => null,
    TranslateLang.en => 'English',
    TranslateLang.zh => 'Chinese',
    TranslateLang.ja => 'Japanese',
    TranslateLang.ko => 'Korean',
    TranslateLang.es => 'Spanish',
    TranslateLang.fr => 'French',
    TranslateLang.de => 'German',
  };

  /// The locale text in this language is drawn in; none for [auto] and
  /// [empty]. Chinese is simplified, as the app writes it.
  Locale? get locale => switch (this) {
    TranslateLang.empty || TranslateLang.auto => null,
    TranslateLang.zh => const Locale.fromSubtags(
      languageCode: 'zh',
      scriptCode: 'Hans',
    ),
    _ => Locale(name),
  };

  /// Concrete target languages (excludes [auto]).
  static List<TranslateLang> get targets => values
      .where((e) => e != TranslateLang.auto && e != TranslateLang.empty)
      .toList();
}

/// Persisted default TARGET language. Null falls back to English.
class TranslateTargetNotifier extends Notifier<TranslateLang?> {
  static const _key = 'translate.target';

  @override
  TranslateLang? build() {
    Future.microtask(() async {
      final v = await ref.read(settingsRepoProvider).getString(_key);
      final match = TranslateLang.values.where((e) => e.name == v).firstOrNull;
      if (match != null && match != TranslateLang.auto) state = match;
    });
    return null;
  }

  Future<void> set(TranslateLang? value) async {
    state = value;
    final repo = ref.read(settingsRepoProvider);
    if (value == null) {
      await repo.remove(_key);
    } else {
      await repo.setString(_key, value.name);
    }
  }
}

final translateTargetProvider =
    NotifierProvider<TranslateTargetNotifier, TranslateLang?>(
      TranslateTargetNotifier.new,
    );

/// Persisted default SOURCE language (defaults to auto-detect). Restored on
/// startup so the language bar keeps the user's last choice across restarts.
class TranslateSourceNotifier extends Notifier<TranslateLang> {
  static const _key = 'translate.source';

  @override
  TranslateLang build() {
    Future.microtask(() async {
      final v = await ref.read(settingsRepoProvider).getString(_key);
      final match = TranslateLang.values.where((e) => e.name == v).firstOrNull;
      if (match != null) state = match;
    });
    return TranslateLang.auto;
  }

  Future<void> set(TranslateLang value) async {
    state = value;
    await ref.read(settingsRepoProvider).setString(_key, value.name);
  }
}

final translateSourceProvider =
    NotifierProvider<TranslateSourceNotifier, TranslateLang>(
      TranslateSourceNotifier.new,
    );
