import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/agent_repo.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../l10n/app_localizations.dart';
import '../providers/providers_controller.dart';

/// The configured model a `providerId/modelId` ref names, or null.
final modelForRefProvider = Provider.family<ent.Model?, String?>((
  ref,
  modelRef,
) {
  if (modelRef == null || modelRef.isEmpty) return null;
  final data = ref.watch(providersControllerProvider).asData?.value;
  if (data == null) return null;
  final slash = modelRef.indexOf('/');
  if (slash <= 0) return null;
  final providerId = modelRef.substring(0, slash);
  final modelId = modelRef.substring(slash + 1);
  return data.models
      .where((m) => m.providerId == providerId && m.id == modelId)
      .firstOrNull;
});

/// The human name for a `providerId/modelId` ref, or null when no configured
/// model answers to it.
///
/// A ref is built from two OPAQUE ids, so showing one raw puts a string like
/// `1743...204/gpt-4o` in front of the user. Every surface that displays a
/// stored ref resolves it through here.
///
/// Null rather than a fallback string: callers differ on what an unresolvable
/// ref should read as ("Any model" where none is required, "Select model"
/// where one is), and only they know which.
final modelDisplayNameProvider = Provider.family<String?, String?>((
  ref,
  modelRef,
) {
  if (modelRef == null || modelRef.isEmpty) return null;
  final data = ref.watch(providersControllerProvider).asData?.value;
  if (data == null) return null;
  final slash = modelRef.indexOf('/');
  if (slash <= 0) return null;
  final providerId = modelRef.substring(0, slash);
  final modelId = modelRef.substring(slash + 1);
  return data.models
      .where((m) => m.providerId == providerId && m.id == modelId)
      .firstOrNull
      ?.displayName;
});

/// A provider's name as the model picker shows it beside a model: the
/// on-device provider's in the app language (On-device / 本地), any other as
/// the user named it.
String modelProviderName(
  AppLocalizations l10n,
  ProvidersState data,
  String providerId,
) => providerId == ent.kLocalProviderId
    ? l10n.settingsVoiceOnDevice
    : data.providers.where((p) => p.id == providerId).firstOrNull?.name ??
          providerId;

/// How an agent's saved model pin reads, given [modelName], its resolved
/// display name. No pin is "Any model"; an empty pin is a Draw agent's Model
/// default; a ref no configured model answers to is a removed model. History
/// names every pin this way, and the Agents list and agent picker a Draw
/// agent's; their Chat rows read "Any model" for a ref that doesn't resolve.
String agentModelPinLabel(
  AppLocalizations l10n,
  AgentSurface surface,
  String? modelRef,
  String? modelName,
) => switch (modelRef) {
  null => l10n.agentModelAny,
  '' =>
    surface == AgentSurface.draw
        ? l10n.agentSettingModelDefault
        : l10n.agentModelAny,
  _ => modelName ?? l10n.removedModel,
};
