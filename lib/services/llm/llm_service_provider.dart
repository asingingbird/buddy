import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/attachments/attachment_store_provider.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/secure/secure_key_store_provider.dart';
import '../../domain/llm/llm_enums.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/app_localizations_en.dart';
import '../../l10n/app_localizations_zh.dart';
import '../notification/report.dart';
import '../search/search_service_provider.dart';
import '../settings/ui_language_provider.dart';
import '../web/web_fetcher.dart';
import 'anthropic/anthropic_adapter.dart';
import 'api_client.dart';
import 'google/google_genai_adapter.dart';
import 'llm_service.dart';
import 'openai/openai_adapter.dart';
import 'tools/web_fetch_tool.dart';

/// API keys are diagnostic identities, never user-facing setting names. The
/// warning comes with the toast's short text.
NoticeText modelOverrideWarning(
  AppLocalizations l10n,
  String modelName,
  String parameter,
) {
  final parts = parameter.split(':');
  final effort = parts.length == 2
      ? ReasoningEffort.values
            .where((effort) => effort.name == parts.last)
            .firstOrNull
      : null;
  final label = switch (parts.first) {
    'temperature' => l10n.modelOverrideTemperature,
    'reasoning' when effort != null => l10n.modelOverrideThinkingLevel(
      reasoningEffortLabel(l10n, effort),
    ),
    'reasoning' => l10n.modelOverrideReasoningEffort,
    _ => l10n.modelOverrideParameter,
  };
  return (
    message: l10n.modelLearnedOverride(modelName, label),
    summary: l10n.modelLearnedOverrideShort(modelName, label),
  );
}

final llmServiceProvider = Provider<LlmService>((ref) {
  final adapters = <ProviderKind, APIClient>{
    ProviderKind.openai: OpenAiAdapter(),
    ProviderKind.openAiCompatible: OpenAiAdapter(
      kind: ProviderKind.openAiCompatible,
    ),
    ProviderKind.anthropic: AnthropicAdapter(),
    ProviderKind.googleGenAI: GoogleGenAiAdapter(),
  };
  return LlmService(
    adapters: adapters,
    providers: ref.watch(providerRepoProvider),
    keys: ref.watch(secureKeyStoreProvider),
    attachments: ref.watch(attachmentStoreProvider),
    search: ref.watch(searchServiceProvider),
    webFetch: WebFetchTool(ref.watch(webFetcherProvider)),
    onLearnedOverride: (modelRef, parameter) async {
      final repo = ref.read(providerRepoProvider);
      final slash = modelRef.indexOf('/');
      final models = slash < 0
          ? null
          : await repo.modelsFor(modelRef.substring(0, slash));
      if (!ref.mounted) return;
      final model = models
          ?.where((model) => model.id == modelRef.substring(slash + 1))
          .firstOrNull;
      final language = ref.read(uiLanguageProvider);
      final isChinese =
          language == UiLanguage.zh ||
          (language == UiLanguage.system &&
              PlatformDispatcher.instance.locale.languageCode == 'zh');
      final l10n = isChinese ? AppLocalizationsZh() : AppLocalizationsEn();
      final warning = modelOverrideWarning(
        l10n,
        model?.displayName ?? l10n.modelOverrideModel,
        parameter,
      );
      Report.warn(
        ref,
        'llm',
        warning.message,
        summary: warning.summary,
        dedupeKey: 'llm.learned.$modelRef.$parameter',
      );
    },
  );
});
