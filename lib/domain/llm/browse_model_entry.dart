import 'llm_enums.dart';
import 'readable_model_name.dart';

/// One browsable model row: the vendor's api id plus an optional human label
/// and a short badge (e.g. `STT` / `TTS`).
///
/// Callers that already know a model's kind pass it through as a [badge] rather
/// than letting the UI guess from the id — guessing is only ever a fallback.
class BrowseModelEntry {
  BrowseModelEntry({
    required this.apiName,
    String? displayName,
    this.badge,
    this.kind,
    this.primary = true,
    this.tagIds = const [],
  }) : displayName = (displayName != null && displayName.isNotEmpty)
           ? displayName
           : apiName;

  /// The id to store as `Model.apiName`.
  final String apiName;

  /// Human label for the row; equals [apiName] when the vendor offers no
  /// friendlier name.
  final String displayName;

  /// The display name to save: the vendor's label, or a readable name made
  /// from [apiName] when the vendor offers none.
  String get nameToSave =>
      displayName == apiName ? readableModelName(apiName) : displayName;

  /// Optional short tag rendered beside the row (e.g. the model kind).
  final String? badge;

  /// The kind of model (e.g. STT or TTS). Used to group entries into tabs.
  final ModelKind? kind;

  /// Whether this entry belongs in the DEFAULT (filtered) view.
  ///
  /// The cloud-speech browse marks models its heuristic didn't recognise as
  /// speech with false: they're hidden until the user flips "Show all", so a
  /// wrong guess never makes a model unreachable. The LLM browse leaves this
  /// true for everything.
  final bool primary;
  final List<String> tagIds;
}
