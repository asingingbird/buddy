import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/speech/models/speech_model_catalog.dart';
import '../../services/speech/models/unused_speech_models.dart';
import 'widgets/local_model_widgets.dart' show ModelCatalogLoadFailed;
import 'widgets/unused_model_cards.dart';

class UnusedSpeechModelsSection extends ConsumerWidget {
  const UnusedSpeechModelsSection({
    super.key,
    this.retired = SpeechModelCatalog.retired,
    this.followsCard = false,
  });

  final Map<String, String> retired;
  final bool followsCard;

  String _status(AppLocalizations l10n, String id) {
    final replacement = retired[id];
    return replacement == null
        ? l10n.speechUnusedModelStatus
        : l10n.speechUnusedModelReplacedBy(
            SpeechModelCatalog.byId(replacement)?.displayName ?? replacement,
          );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final unused = ref.watch(unusedSpeechModelsProvider);
    final failed = ModelCatalogLoadFailed(
      onRetry: () => ref.invalidate(unusedSpeechModelsProvider),
    );
    return unused.when(
      // A retry after a failure keeps the failure shown (SET-36.3).
      loading: () => unused.hasError ? failed : const SizedBox.shrink(),
      error: (error, stack) => failed,
      data: (models) => UnusedModelCards(
        followsCard: followsCard,
        entries: [
          for (final model in models)
            UnusedModelEntry(
              removalKey: 'unused-speech:${model.directory.path}',
              name: model.name,
              status: _status(l10n, model.id),
              sizeBytes: model.sizeBytes,
              delete: (owner) async {
                await const UnusedSpeechModelStorage().delete(model);
                owner.invalidate(unusedSpeechModelsProvider);
              },
            ),
        ],
      ),
    );
  }
}
