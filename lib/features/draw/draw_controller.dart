import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../core/text_cut.dart';
import '../../data/attachments/attachment_store.dart';
import '../../data/attachments/attachment_store_provider.dart';
import '../../data/attachments/image_dimensions.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/settings_repo.dart';
import '../../domain/entities/drawing.dart';
import '../../domain/image/image.dart';
import '../../domain/llm/llm.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_composer.dart';
import '../../services/agents/agent_registry.dart';
import '../../services/image/image_provider_error.dart';
import '../../services/image/image_service.dart';
import '../../services/image/image_service_provider.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../services/llm/llm_service_provider.dart';
import '../../services/llm/session_title.dart';
import '../../services/llm/stream_background.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/settings/title_model_provider.dart';
import '../../ui/widgets/error_presenter.dart';
import '../agents/agents_controller.dart';
import '../providers/providers_controller.dart';
import 'draw_history_controller.dart';
import 'draw_skills.dart';

/// Why an image attempt has no picture to show.
///
/// A typed union distinguishes user interruption from a backend failure.
/// [drawFailureLabel] localizes app reasons and typed provider failures.
sealed class DrawFailure {
  const DrawFailure();
}

/// The user stopped the generation before any candidate arrived. Carries no
/// text: the card resolves its label from the catalog.
class DrawInterrupted extends DrawFailure {
  const DrawInterrupted();
}

/// Retains the typed cause until the card resolves its localized label.
class DrawBackendFailure extends DrawFailure {
  const DrawBackendFailure(this.error);
  final Object error;
}

/// The text to SHOW for [failure], or null when the attempt did not fail.
String? drawFailureLabel(AppLocalizations l10n, DrawFailure? failure) =>
    switch (failure) {
      null => null,
      DrawInterrupted() => l10n.drawErrorInterrupted,
      DrawBackendFailure(:final error) => switch (error is LlmError
          ? error.message
          : error) {
        'draw:safety' => l10n.drawSafetyBlocked,
        'draw:no-image' => l10n.drawNoImageProduced,
        'draw:unsupported-format' => l10n.drawUnsupportedFormat,
        'draw:references-unsupported' => l10n.drawReferenceUnsupported,
        'draw:output-unreadable' => l10n.drawOutputUnreadable,
        'draw:recitation' => l10n.drawRecitationBlocked,
        'draw:provider-blocked' => l10n.drawProviderBlocked,
        final String text when text.startsWith('draw:text:') =>
          l10n.drawModelReturnedText(text.substring(10)),
        'No image in response' => l10n.drawNoImageProduced,
        'provider not found' || 'model not found' => l10n.drawModelUnavailable,
        'no API key configured' => l10n.drawMissingApiKey,
        'no image backend for this provider' => l10n.drawBackendUnavailable,
        'draw:image-save' || 'Failed to save image' => l10n.drawImageSaveFailed,
        // Draw is a tool: a prompt too long for the model gets the tools'
        // advice, not Chat's (owner, 2026-11-19, FAMILY-ADVICE A).
        _ =>
          error is LlmError && error.providerCode == 'model_not_found'
              ? l10n.drawModelUnavailable
              : error is LlmError
              ? switch (imageRefusalKind(error)) {
                  ImageRefusalKind.moderation => l10n.drawSafetyBlocked,
                  ImageRefusalKind.access => l10n.drawAccessDenied,
                  ImageRefusalKind.size => l10n.drawInvalidSize,
                  null => describeError(
                    l10n,
                    error,
                    context: ErrorContext.tool,
                  ),
                }
              : describeError(l10n, error, context: ErrorContext.tool),
      },
    };

/// One produced candidate shown as a card in the results grid.
class DrawCandidate {
  const DrawCandidate({
    required this.fileId,
    required this.mime,
    required this.index,
    this.text = '',
  });
  final String fileId;
  final String mime;
  final int index;
  final String text;
}

/// A group of candidates produced by a single generate/edit (one "attempt").
/// Retrying folds the new attempt into this same card as a switchable version
/// (mirrors Chat's retry-as-versions): [versions] holds each full attempt
/// snapshot and [selectedVersion] is the one the card renders + the pager
/// position. Empty [versions] = a single-attempt (legacy) card.
class DrawAttempt {
  const DrawAttempt({
    required this.id,
    required this.request,
    this.candidates = const [],
    this.generating = false,
    this.failure,
    this.versions = const [],
    this.selectedVersion = 0,
    this.hidden = false,
  });

  final String id;

  /// The selected version's request, used by the card's actions and retry.
  final ImageRequest request;
  final List<DrawCandidate> candidates;
  final bool generating;

  /// Why this attempt has no picture, or null when it has one (or is still
  /// generating). A VARIANT rather than a message: the card renders it through
  /// [drawFailureLabel], which localizes the primary explanation. Optional
  /// provider prose belongs only in the collapsed plain-text Details panel.
  final DrawFailure? failure;

  /// Retry history for this card: each entry is a full attempt snapshot
  /// (its own candidates/request/failure/generating). Empty for a single-attempt
  /// card. When non-empty, the top-level fields MIRROR
  /// versions[selectedVersion] so existing read sites need no change.
  final List<DrawAttempt> versions;

  /// Index into [versions] currently shown (also the pager position).
  final int selectedVersion;

  /// The user hid this card's pictures on this device (Report → Hide), with
  /// every version of them; Draw shows a line with Show in their place.
  final bool hidden;

  /// True when this card has more than one retry version.
  bool get hasVersions => versions.length > 1;

  /// [failure] is nullable, so it needs [clearFailure] to distinguish "leave it
  /// alone" from "clear it" — omitting it used to DROP the failure, which is
  /// why a failed generation showed nothing: `_setAttemptError` recorded the
  /// message, then `_finishAttempt`'s `copyWith(generating: false)` erased it a
  /// moment later, taking the error text and the Retry button with it.
  DrawAttempt copyWith({
    ImageRequest? request,
    List<DrawCandidate>? candidates,
    bool? generating,
    DrawFailure? failure,
    bool clearFailure = false,
    List<DrawAttempt>? versions,
    int? selectedVersion,
    bool? hidden,
  }) => DrawAttempt(
    id: id,
    request: request ?? this.request,
    candidates: candidates ?? this.candidates,
    generating: generating ?? this.generating,
    failure: clearFailure ? null : (failure ?? this.failure),
    versions: versions ?? this.versions,
    selectedVersion: selectedVersion ?? this.selectedVersion,
    hidden: hidden ?? this.hidden,
  );
}

/// What a picture on a hidden card contains: its size in bytes and its
/// [contentHash], the digest saveReference matches a stored picture by.
typedef PictureDigest = ({int size, String hash});

/// Every picture on [card], every version's.
Iterable<String> _pictureIds(DrawAttempt card) => [
  for (final version in card.versions.isEmpty ? [card] : card.versions)
    for (final candidate in version.candidates) candidate.fileId,
];

/// Every reference image on [card], every version's.
Iterable<ReferenceImage> _referencesOf(DrawAttempt card) => [
  for (final version in card.versions.isEmpty ? [card] : card.versions)
    ...version.request.references,
];

/// Each reference's [contentHash], worked out once.
final _referenceHashes = Expando<String>('reference hash');

String _referenceHash(Uint8List bytes) =>
    _referenceHashes[bytes] ??= contentHash(bytes);

/// Composer (draft) state the user edits before generating.
class DrawDraft {
  const DrawDraft({
    this.modelRef,
    this.prompt = '',
    this.references = const [],
    this.aspectRatio,
    this.imageSize,
    this.size,
    this.quality = ImageQuality.auto,
    this.n = 1,
    this.mask,
    this.maskReferenceIndex = 0,
  });

  final String? modelRef;
  final String prompt;
  final List<ReferenceImage> references;
  final String? aspectRatio;
  final String? imageSize;
  final String? size;
  final ImageQuality quality;
  final int n;
  final Uint8List? mask;
  final int maskReferenceIndex;

  DrawDraft copyWith({
    String? modelRef,
    String? prompt,
    List<ReferenceImage>? references,
    String? aspectRatio,
    String? imageSize,
    String? size,
    ImageQuality? quality,
    int? n,
    bool clearMask = false,
    Uint8List? mask,
    int? maskReferenceIndex,
    bool clearModel = false,
    bool clearOptions = false,
  }) => DrawDraft(
    modelRef: clearModel ? null : (modelRef ?? this.modelRef),
    prompt: prompt ?? this.prompt,
    references: references ?? this.references,
    aspectRatio: clearOptions ? aspectRatio : (aspectRatio ?? this.aspectRatio),
    imageSize: clearOptions ? imageSize : (imageSize ?? this.imageSize),
    size: clearOptions ? size : (size ?? this.size),
    quality: quality ?? this.quality,
    n: n ?? this.n,
    mask: clearMask ? null : (mask ?? this.mask),
    maskReferenceIndex: maskReferenceIndex ?? this.maskReferenceIndex,
  );
}

class DrawState {
  const DrawState({
    this.draft = const DrawDraft(),
    this.attempts = const [],
    this.capabilities,
    this.capabilitiesLoading = false,
    this.generating = false,
    this.modelUnavailable = false,
    this.pictureDigests = const {},
  });

  final DrawDraft draft;

  /// Newest-last attempts (each a group of candidate cards).
  final List<DrawAttempt> attempts;

  /// Capabilities of the currently-selected model (drives the size/aspect UI).
  final ImageCapabilities? capabilities;

  /// The selected model's [capabilities] are still being read.
  final bool capabilitiesLoading;
  final bool modelUnavailable;

  final bool generating;

  /// What the pictures on hidden cards contain, by attachment id, for those a
  /// reference on the canvas or in the prompt box could be a copy of; see
  /// [isHiddenCopy].
  final Map<String, PictureDigest> pictureDigests;

  /// [reference] is a copy of a picture on a card the user hid (Report →
  /// Hide). Use as reference adds the picture's own bytes, and saveReference
  /// stores them as the same file, so a copy is told by its content. Draw
  /// covers it in later prompts and in the prompt box, and Share leaves it
  /// out; Retry and Generate still send it, since a reference is the user's
  /// own input and an edit without it would be a plain generation.
  bool isHiddenCopy(ReferenceImage reference) {
    if (pictureDigests.isEmpty) return false;
    final bytes = reference.bytes;
    for (final card in attempts) {
      if (!card.hidden) continue;
      for (final id in _pictureIds(card)) {
        final picture = pictureDigests[id];
        if (picture != null &&
            picture.size == bytes.length &&
            picture.hash == _referenceHash(bytes)) {
          return true;
        }
      }
    }
    return false;
  }

  /// The draft holds more reference images than the selected model takes
  /// (configured models take none or four). They stay in the draft, so
  /// switching back to an editing model restores the edit.
  bool get referencesUnsupported {
    final max = capabilities?.maxReferences;
    return max != null && draft.references.length > max;
  }

  /// The draft holds a painted mask the selected model can't take. It stays
  /// in the draft as references do, so switching back to a model that takes
  /// one restores the masked edit (owner, 2026-11-25, DRAW-41.2 A).
  bool get maskUnsupported =>
      draft.mask != null && capabilities?.supportsMask == false;

  /// Generate waits while the draft's references or mask don't fit the
  /// model, or while the model's limits are still loading.
  bool get referencesBlockGenerate =>
      (draft.references.isNotEmpty &&
          (capabilitiesLoading || referencesUnsupported)) ||
      maskUnsupported;

  /// No room for another reference image: the model's limit, or four while
  /// its capabilities are unresolved.
  bool get referencesFull =>
      draft.references.length >= (capabilities?.maxReferences ?? 4);

  DrawState copyWith({
    DrawDraft? draft,
    List<DrawAttempt>? attempts,
    ImageCapabilities? capabilities,
    bool clearCapabilities = false,
    bool? capabilitiesLoading,
    bool? generating,
    bool? modelUnavailable,
    Map<String, PictureDigest>? pictureDigests,
  }) => DrawState(
    draft: draft ?? this.draft,
    attempts: attempts ?? this.attempts,
    capabilities: clearCapabilities
        ? null
        : (capabilities ?? this.capabilities),
    capabilitiesLoading: capabilitiesLoading ?? this.capabilitiesLoading,
    generating: generating ?? this.generating,
    modelUnavailable: modelUnavailable ?? this.modelUnavailable,
    pictureDigests: pictureDigests ?? this.pictureDigests,
  );
}

/// One card of a saved Draw session: its [id] (the root generation's), and
/// its generations, oldest first (the root is version 1), each as its
/// drawings in candidate order.
typedef DrawSessionCard = ({String id, List<List<Drawing>> versions});

/// [drawings] of one saved Draw session as the cards Draw lays it out in,
/// oldest card first: grouped by generation (a drawing's id is
/// `$attemptId.$candidateIndex`), then a retry's generations folded into the
/// card they retried (their [Drawing.cardId]). History's Open and the
/// Workshop's attached Draw session read a session the same way.
List<DrawSessionCard> drawSessionCards(List<Drawing> drawings) {
  final byAttempt = <String, List<Drawing>>{};
  for (final d in drawings) {
    byAttempt.putIfAbsent(d.attemptId, () => []).add(d);
  }
  final byCard = <String, List<List<Drawing>>>{};
  for (final ds in byAttempt.values) {
    ds.sort((a, b) => a.id.compareTo(b.id));
    byCard.putIfAbsent(ds.first.cardId, () => []).add(ds);
  }
  final cards = [
    for (final e in byCard.entries)
      (
        id: e.key,
        versions: e.value
          ..sort((a, b) => a.first.attemptId.compareTo(b.first.attemptId)),
      ),
  ];
  // Oldest card first (canvas chronological order), by the time its id
  // starts with.
  cards.sort((a, b) {
    final first = int.tryParse(a.id.split('-').first);
    final second = int.tryParse(b.id.split('-').first);
    if (first != null && second != null && first != second) {
      return first.compareTo(second);
    }
    return a.id.compareTo(b.id);
  });
  return cards;
}

/// Reduces [ImageServiceEvent]s into [DrawState], mirroring how ChatController
/// reduces LlmStreamEvents. Owns the composer draft, the attempt history, and
/// the generation lifecycle. Persists every produced candidate as a [Drawing].
class DrawController extends Notifier<DrawState> {
  ImageService get _images => ref.read(imageServiceProvider);
  SettingsRepo get _settings => ref.read(settingsRepoProvider);

  static const _generationKey = 'generation';
  static const _titleKey = 'title';
  static const _openKey = 'open';
  final _operations = KeyedOperationOwner<Object, LlmCancelToken>(
    cancel: (token) => token.cancel(),
  );

  /// The key of drawing [sessionId]'s generation: one per drawing, so
  /// opening another drawing or New canvas leaves it running, as a Chat
  /// reply runs on in its own chat (owner, 2026-11-30, DRAW-47 A).
  static Object _generation(String sessionId) => (_generationKey, sessionId);

  /// Deleting drawing [sessionId] stops its generation and its title at
  /// once, even during Undo; navigation stops neither. A picture that
  /// arrives after is not kept.
  void cancelSessionWork(String sessionId) {
    _operations.cancel((_titleKey, sessionId));
    _operations.cancel(_generation(sessionId));
    _kept.remove(sessionId);
    _failedAway.remove(sessionId);
    _reportBackground();
  }

  /// The cards of each drawing off the canvas whose generation still runs,
  /// as the canvas left them and kept up to date as its pictures arrive;
  /// opening the drawing shows them, still generating with Stop, or
  /// finished. Once nothing runs there they go, unless the run failed in a
  /// drawing History lists: opening it then shows the failure, with Retry.
  final _kept = <String, List<DrawAttempt>>{};

  /// The prompt and failure of each drawing's run that failed off the
  /// canvas, or that the phone's background time stopped there ([_stopAll]),
  /// until the run settles ([_settleKept]).
  final _failedAway = <String, ({String prompt, DrawFailure failure})>{};

  /// The drawing History is opening, while its pictures are read.
  String? _opening;

  /// The cards of drawing [sessionId]: the canvas's when it is open, else
  /// those kept for it.
  List<DrawAttempt> _cardsOf(String sessionId) =>
      sessionId == _sessionId ? state.attempts : _kept[sessionId] ?? const [];

  /// Applies [edit] to the cards of drawing [sessionId], on the canvas or
  /// kept for it.
  void _editCards(
    String sessionId,
    List<DrawAttempt> Function(List<DrawAttempt>) edit,
  ) {
    if (sessionId == _sessionId) {
      state = state.copyWith(attempts: edit(state.attempts));
    } else if (_kept[sessionId] case final kept?) {
      _kept[sessionId] = edit(kept);
    }
  }

  /// The keys of the generations in flight, in every drawing.
  Iterable<Object> get _generationKeys => _operations.keys.where(
    (key) => key is (String, String) && key.$1 == _generationKey,
  );

  /// Tells the background coordinator how many generations run now (one
  /// Stop has stopped no longer counts).
  void _reportBackground() {
    if (!ref.mounted) return;
    final running = _generationKeys
        .where((key) => _operations.handle(key) != null)
        .length;
    if (running == _reportedRuns) return;
    _reportedRuns = running;
    unawaited(_updateBackground(running));
  }

  Future<void> _updateBackground(int running) async {
    try {
      await ref
          .read(streamBackgroundCoordinatorProvider)
          .updateActiveStreams(StreamSource.draw, running);
    } catch (error) {
      if (!ref.mounted) return;
      final notice = describeErrorNotice(
        ref.read(appLocalizationsProvider),
        error,
        context: ErrorContext.tool,
      );
      Report.error(
        ref,
        'draw',
        notice.message,
        summary: notice.summary,
        error: error,
      );
    }
  }

  /// The phone's background time ran out: every generation, in every
  /// drawing, stops as Stop leaves it (DRAW-48 A). A picture it stops off
  /// the canvas is said as a failure there is, when its run settles
  /// (owner, 2026-12-01, BD2-DRAW-47 C).
  void _stopAll() {
    if (!ref.mounted) return;
    for (final key in [..._generationKeys]) {
      _operations.cancelActive(key);
    }
    state = state.copyWith(
      generating: false,
      attempts: [for (final attempt in state.attempts) _stopAttempt(attempt)],
    );
    for (final entry in [..._kept.entries]) {
      final stopped = [for (final card in entry.value) _stopAttempt(card)];
      _kept[entry.key] = stopped;
      for (final (i, card) in stopped.indexed) {
        if (entry.value[i].generating && card.failure is DrawInterrupted) {
          _failedAway[entry.key] = (
            prompt: card.request.prompt,
            failure: const DrawInterrupted(),
          );
        }
      }
    }
    _reportBackground();
  }

  /// The canvas is being left: its cards are kept for its drawing while
  /// its generation still runs there.
  void _keepRunningCards() {
    if (_operations.keys.contains(_generation(_sessionId))) {
      _kept[_sessionId] = state.attempts;
    }
  }

  /// A run in drawing [sessionId] ended off the canvas: its kept cards go
  /// once nothing runs there, unless one of them failed in a drawing
  /// History lists (one with a picture). A drawing History doesn't list (a
  /// new canvas with no picture yet) has nothing to reopen, so a picture
  /// that failed there meanwhile raises one notice naming its prompt and
  /// why, and nothing is kept (owner, 2026-12-01, BD-DRAW-47 C); so does
  /// one the phone's background time stopped there, "Interrupted" (owner,
  /// 2026-12-01, BD2-DRAW-47 C), unless a picture arrived after all.
  void _settleKept(String sessionId) {
    final kept = _kept[sessionId];
    // A drawing being opened takes its kept cards: what was read of it may
    // be from before the run's last picture.
    if (kept == null ||
        sessionId == _sessionId ||
        sessionId == _opening ||
        _operations.keys.contains(_generation(sessionId))) {
      return;
    }
    final failed = kept.any((a) => a.failure != null);
    final listed = kept.any((a) => _pictureIds(a).isNotEmpty);
    final away = _failedAway.remove(sessionId);
    if (failed && listed) return;
    _kept.remove(sessionId);
    // A picture billed before the time ran out may still arrive: it clears
    // its card's Interrupted, and its drawing has it.
    if (away != null && failed) {
      final l10n = ref.read(appLocalizationsProvider);
      Report.error(
        ref,
        'draw',
        l10n.drawFailedElsewhere(
          _quotedPrompt(away.prompt),
          drawFailureLabel(l10n, away.failure)!,
        ),
      );
    }
  }

  /// [prompt] as a notice quotes it: on one line, and at most 60
  /// characters, a longer one's first 59 and "…", as Share titles a page by
  /// its first prompt.
  static String _quotedPrompt(String prompt) {
    final line = prompt.trim().replaceAll(RegExp(r'\s+'), ' ');
    return line.length > 60 ? '${prefixKeepingPairs(line, 59).trim()}…' : line;
  }

  /// Generations and titles, registered so no backup starts mid-write.
  final _activity = ActivityOwner(Activity.draw);

  @visibleForTesting
  bool get hasPendingOperations => _operations.isActive;

  /// The current Draw session id — all generations in this canvas share it, so
  /// history can group them into one session (like chat). A fresh id starts on
  /// build and on [newCanvas].
  String _sessionId = AttachmentStore.freshId();

  /// The id of the Draw session currently open on the canvas.
  String get currentSessionId => _sessionId;

  /// Changes even while a History load is pending, so Undo cannot steal it.
  int _navigationEpoch = 0;
  int get navigationEpoch => _navigationEpoch;

  bool canRestoreDeletedSession(
    String replacementId,
    int epoch,
    DrawDraft draft,
  ) =>
      ref.mounted &&
      currentSessionId == replacementId &&
      _navigationEpoch == epoch &&
      state.attempts.isEmpty &&
      !state.generating &&
      identical(state.draft, draft);

  // Persisted, global config-bar preferences (remembered across sessions).
  static const _kAspect = 'draw.aspectRatio';
  static const _kImageSize = 'draw.imageSize';
  static const _kSize = 'draw.size';
  static const _kQuality = 'draw.quality';
  static const _kN = 'draw.n';

  // Loaded persisted prefs, applied in _loadCapabilities when valid for the
  // selected model.
  String? _prefAspect;
  String? _prefImageSize;
  String? _prefSize;
  ImageQuality? _prefQuality;
  int _agentSettingsEpoch = 0;

  String _freshId() => AttachmentStore.freshId();

  /// The launch's model pick ([_loadPrefs]) is over, so an image model
  /// added since is Draw's to pick ([_pickAddedModel]).
  bool _launchModelPicked = false;

  /// How many generations the background coordinator was last told run.
  int _reportedRuns = 0;

  @override
  DrawState build() {
    ref.onDispose(_operations.cancelAll);
    ref.onDispose(_activity.releaseAll);
    // On a phone, a running generation keeps Buddy running in the
    // background, counted with Chat's and the Workshop's replies; when the
    // OS's time runs out each stops as Stop leaves it, a picture that has
    // arrived kept, with Retry (owner, 2026-11-30, DRAW-48 A).
    final background = ref.read(streamBackgroundCoordinatorProvider);
    final expired = background.expired.listen((_) => _stopAll());
    ref.onDispose(() {
      unawaited(expired.cancel());
      if (_reportedRuns > 0) {
        unawaited(
          background
              .updateActiveStreams(StreamSource.draw, 0)
              .catchError((Object _) {}),
        );
      }
    });
    // While Draw has no model, an image model added since (Providers &
    // models) is picked by itself, as Chat's model row picks a chat model
    // (owner, 2026-11-30, DRAW-49 A). Heard while Draw is out of view too
    // (Providers & models opened over it): not paused with Draw's
    // listeners.
    final models = ref.container.listen(
      providersControllerProvider,
      // After the change is out: the listener is told before the
      // provider's future has the new models.
      (_, _) => scheduleMicrotask(() => unawaited(_pickAddedModel())),
    );
    ref.onDispose(models.close);
    unawaited(_loadPrefs());
    return const DrawState();
  }

  /// Picks an image model while Draw has none, after the
  /// launch's own pick: the active agent's when it names one there, else
  /// the most recently used, else the first ([restoreModel]). A model the
  /// user chose is never replaced.
  Future<void> _pickAddedModel() async {
    if (!_launchModelPicked || !ref.mounted || state.draft.modelRef != null) {
      return;
    }
    final data = ref.read(providersControllerProvider).value;
    if (data == null || !data.models.any((m) => m.caps.imageGen)) return;
    final agentEpoch = _agentSettingsEpoch;
    final agent = _activeAgent;
    final pin = agent?.modelRef;
    await restoreModel(
      data.models.any(
            (m) => m.caps.imageGen && '${m.providerId}/${m.id}' == pin,
          )
          ? pin
          : null,
    );
    // The agent's settings take the model's sizes and qualities, as at
    // launch.
    if (ref.mounted &&
        agent != null &&
        agentEpoch == _agentSettingsEpoch &&
        state.draft.modelRef != null) {
      await applyAgentSettings(agent, applyModel: false);
    }
  }

  /// Loads global draw preferences (count applies immediately; aspect/size/
  /// quality are applied per-model in [_loadCapabilities] when valid).
  ///
  /// Nothing awaits it, and the provider scope can be replaced while it reads
  /// (Delete all data, a restore), closing the database: the repository is
  /// read once up front, the load stops at the first await that finishes
  /// after disposal, and a failure is logged.
  Future<void> _loadPrefs() async {
    final agentEpoch = _agentSettingsEpoch;
    final settings = _settings;
    try {
      _prefAspect = await settings.getString(_kAspect);
      if (!ref.mounted) return;
      _prefImageSize = await settings.getString(_kImageSize);
      if (!ref.mounted) return;
      _prefSize = await settings.getString(_kSize);
      if (!ref.mounted) return;
      final q = await settings.getString(_kQuality);
      if (!ref.mounted) return;
      _prefQuality = q == null
          ? null
          : ImageQuality.values.where((e) => e.name == q).firstOrNull;
      final n = await settings.getInt(_kN);
      if (!ref.mounted) return;
      if (n != null &&
          n != state.draft.n &&
          agentEpoch == _agentSettingsEpoch) {
        state = state.copyWith(draft: state.draft.copyWith(n: n));
      }
      final saved = await settings.getString('draw.modelRef');
      if (!ref.mounted) return;
      await ref.read(drawAgentIdProvider.notifier).ready;
      if (!ref.mounted) return;
      // The saved skills choice loads with the rest, so it is in place by
      // the first request.
      ref.read(drawSkillsProvider);
      final data = await ref.read(providersControllerProvider.future);
      if (!ref.mounted || state.draft.modelRef != null) return;
      bool valid(String? modelRef) => data.models.any(
        (m) => m.caps.imageGen && '${m.providerId}/${m.id}' == modelRef,
      );
      final agent = agentById(
        ref.read(agentsProvider).asData?.value ?? [],
        ref.read(drawAgentIdProvider),
      );
      // Restoring the agent keeps its instructions, not a stale model override.
      await restoreModel(
        valid(saved)
            ? saved
            : valid(agent?.modelRef)
            ? agent!.modelRef
            : saved,
      );
      if (ref.mounted && agent != null && agentEpoch == _agentSettingsEpoch) {
        await applyAgentSettings(agent, applyModel: false);
      }
    } catch (error, stack) {
      AppLog.error('draw', 'preferences load failed', error, stack);
    } finally {
      _launchModelPicked = true;
    }
    // An image model added while the launch read its preferences.
    await _pickAddedModel();
  }

  Future<void> restoreModel(String? preferred) async {
    final previous = state.draft.modelRef;
    final data = await ref.read(providersControllerProvider.future);
    if (!ref.mounted || state.draft.modelRef != previous) return;
    final models = data.models.where((m) => m.caps.imageGen).toList()
      ..sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));
    final unavailable =
        preferred != null &&
        !models.any((m) => '${m.providerId}/${m.id}' == preferred);
    final chosen =
        models
            .where((m) => '${m.providerId}/${m.id}' == preferred)
            .firstOrNull ??
        models
            .where((m) => '${m.providerId}/${m.id}' == state.draft.modelRef)
            .firstOrNull ??
        models.firstOrNull;
    if (chosen == null) {
      state = state.copyWith(
        draft: state.draft.copyWith(clearModel: true),
        clearCapabilities: true,
        capabilitiesLoading: false,
        modelUnavailable: unavailable,
      );
      return;
    }
    final modelRef = '${chosen.providerId}/${chosen.id}';
    await setModel(modelRef);
    if (!ref.mounted || state.draft.modelRef != modelRef) return;
    state = state.copyWith(modelUnavailable: unavailable);
  }

  Future<void> setModel(String modelRef) =>
      _selectModel(modelRef, remember: true);

  Future<void> _selectModel(String modelRef, {required bool remember}) {
    state = state.copyWith(
      draft: state.draft.copyWith(modelRef: modelRef),
      modelUnavailable: false,
      clearCapabilities: true,
      capabilitiesLoading: true,
    );
    if (remember) unawaited(_settings.setString('draw.modelRef', modelRef));
    return _capabilityLoad = _loadCapabilities(modelRef);
  }

  /// The capability lookup the latest model choice started.
  Future<void>? _capabilityLoad;

  /// An agent is a local preset, never a write to remembered canvas defaults.
  /// Startup calls this without its pin after restoring the canvas model.
  Future<void> applyAgentSettings(Agent agent, {bool applyModel = true}) async {
    if (agent.surface != AgentSurface.draw) return;
    final epoch = ++_agentSettingsEpoch;
    if (applyModel &&
        (agent.modelRef != null || state.draft.modelRef == null)) {
      final data = await ref.read(providersControllerProvider.future);
      if (!ref.mounted || epoch != _agentSettingsEpoch) return;
      final models = data.models.where((m) => m.caps.imageGen).toList()
        ..sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));
      final pin = agent.modelRef ?? '';
      final model = pin.isEmpty
          ? models.firstOrNull
          : models.where((m) => '${m.providerId}/${m.id}' == pin).firstOrNull;
      if (model != null) {
        await _selectModel('${model.providerId}/${model.id}', remember: false);
      }
    }
    if (!ref.mounted || epoch != _agentSettingsEpoch) return;
    final modelRef = state.draft.modelRef;
    if (modelRef != null && state.capabilities == null) {
      await _loadCapabilities(modelRef);
    }
    if (!ref.mounted ||
        epoch != _agentSettingsEpoch ||
        state.draft.modelRef != modelRef) {
      return;
    }
    final caps = state.capabilities;
    final values = agent.settings.draw;
    final d = state.draft;
    String? option(String key, String? current, List<String> supported) {
      if (!values.containsKey(key)) return current;
      final value = values[key];
      if (value == null) return kAutoImageOption;
      return value is String && supported.contains(value) ? value : current;
    }

    final rawQuality = values['quality'];
    final quality = rawQuality is String
        ? ImageQuality.values.where((q) => q.name == rawQuality).firstOrNull
        : null;
    final rawCount = values['n'];
    state = state.copyWith(
      draft: d.copyWith(
        clearOptions: true,
        size: option('size', d.size, caps?.sizes ?? const []),
        aspectRatio: option(
          'aspectRatio',
          d.aspectRatio,
          caps?.sizes.isNotEmpty == true
              ? const []
              : caps?.aspectRatios ?? const [],
        ),
        imageSize: option(
          'imageSize',
          d.imageSize,
          caps?.sizes.isNotEmpty == true
              ? const []
              : caps?.imageSizes ?? const [],
        ),
        quality: !values.containsKey('quality')
            ? d.quality
            : rawQuality == null
            ? ImageQuality.auto
            : quality != null && (caps?.qualities.contains(quality) ?? false)
            ? quality
            : d.quality,
        n: !values.containsKey('n')
            ? d.n
            : rawCount == null
            ? 1
            : rawCount is int && rawCount >= 1 && rawCount <= 4
            ? rawCount
            : d.n,
      ),
    );
  }

  Future<void> _loadCapabilities(String modelRef) async {
    final caps = await _images.capabilitiesFor(modelRef);
    if (!ref.mounted || state.draft.modelRef != modelRef) return;
    if (caps == null) {
      state = state.copyWith(
        clearCapabilities: true,
        capabilitiesLoading: false,
      );
      return;
    }
    // Apply the saved preference when valid for this model, else fall back to a
    // sensible default; keep an already-set draft value if present.
    final d = state.draft;
    String? pick(
      String? current,
      String? pref,
      List<String> valid,
      String fallback,
    ) {
      if (current != null &&
          (valid.contains(current) ||
              (current == kAutoImageOption && valid.isNotEmpty))) {
        return current;
      }
      if (pref != null && valid.contains(pref)) return pref;
      if (valid.isEmpty) return null;
      // The Auto sentinel is always a valid choice (it maps to "omit"), even
      // though it isn't one of the model's concrete values.
      if (fallback == kAutoImageOption) return fallback;
      return valid.contains(fallback) ? fallback : valid.first;
    }

    final quality =
        caps.qualities.contains(d.quality) && d.quality != ImageQuality.auto
        ? d.quality
        : (_prefQuality != null && caps.qualities.contains(_prefQuality)
              ? _prefQuality!
              : ImageQuality.auto);

    state = state.copyWith(
      capabilities: caps,
      capabilitiesLoading: false,
      draft: d.copyWith(
        clearOptions: true,
        aspectRatio: caps.usesAspectRatio
            ? pick(
                d.aspectRatio,
                _prefAspect,
                caps.aspectRatios,
                kAutoImageOption,
              )
            : null,
        imageSize: caps.imageSizes.isNotEmpty
            ? pick(
                d.imageSize,
                _prefImageSize,
                caps.imageSizes,
                kAutoImageOption,
              )
            : null,
        size: caps.sizes.isNotEmpty
            ? pick(
                d.size,
                _prefSize,
                caps.sizes,
                // The model's own 'auto' token if it has one (OpenAI),
                // otherwise the Auto sentinel (which maps to "omit").
                autoFirstImageOptions(caps.sizes).first,
              )
            : null,
        quality: quality,
      ),
    );
  }

  void setPrompt(String prompt) =>
      state = state.copyWith(draft: state.draft.copyWith(prompt: prompt));
  void setAspectRatio(String? v) {
    state = state.copyWith(draft: state.draft.copyWith(aspectRatio: v));
    _prefAspect = v;
    if (v != null) _settings.setString(_kAspect, v);
  }

  void setImageSize(String? v) {
    state = state.copyWith(draft: state.draft.copyWith(imageSize: v));
    _prefImageSize = v;
    if (v != null) _settings.setString(_kImageSize, v);
  }

  void setSize(String? v) {
    state = state.copyWith(draft: state.draft.copyWith(size: v));
    _prefSize = v;
    if (v != null) _settings.setString(_kSize, v);
  }

  void setQuality(ImageQuality q) {
    state = state.copyWith(draft: state.draft.copyWith(quality: q));
    _prefQuality = q;
    _settings.setString(_kQuality, q.name);
  }

  void setN(int n) {
    state = state.copyWith(draft: state.draft.copyWith(n: n));
    _settings.setInt(_kN, n);
  }

  bool addReference(ReferenceImage ref) {
    if (state.referencesFull) return false;
    final refs = [...state.draft.references];
    refs.add(ref);
    state = state.copyWith(draft: state.draft.copyWith(references: refs));
    // It may be a copy of a picture hidden here, saved and attached again.
    unawaited(_coverHiddenCopies());
    return true;
  }

  void removeReference(int index) {
    final refs = [...state.draft.references]..removeAt(index);
    state = state.copyWith(
      draft: state.draft.copyWith(
        references: refs,
        clearMask: index == state.draft.maskReferenceIndex,
        maskReferenceIndex: index < state.draft.maskReferenceIndex
            ? state.draft.maskReferenceIndex - 1
            : state.draft.maskReferenceIndex,
      ),
    );
  }

  /// Replaces reference [index] (e.g. with an annotated copy), keeping the
  /// pre-annotation pixels in [ReferenceImage.originalBytes] so it can be
  /// re-edited.
  void replaceReference(int index, ReferenceImage ref) {
    if (index < 0 || index >= state.draft.references.length) return;
    final refs = [...state.draft.references];
    refs[index] = ref;
    state = state.copyWith(
      draft: state.draft.copyWith(
        references: refs,
        clearMask: index == state.draft.maskReferenceIndex,
      ),
    );
  }

  /// Sets (or clears) the OpenAI inpainting mask for the next generation.
  void setMask(Uint8List? mask, {int referenceIndex = 0}) =>
      state = state.copyWith(
        draft: mask == null
            ? state.draft.copyWith(clearMask: true)
            : state.draft.copyWith(
                mask: mask,
                maskReferenceIndex: referenceIndex,
              ),
      );

  /// Puts [image] in place [place] of card [cardId]'s edit, a reference
  /// whose file is gone ([ImageRequest.missingReferences]), so Retry sends
  /// the edit with it, the same prompt, other references and mask (owner,
  /// 2026-11-27, DRAW-REREF A). Kept on the card until Retry, whose version
  /// stores it. False when that place isn't lost (anymore), or when it is
  /// the masked place and [image] isn't the size the mask was painted on,
  /// which a passing warning says (owner, 2026-11-28, DRAW-45.5 A).
  bool refillReference(String cardId, int place, ReferenceImage image) {
    final card = state.attempts.where((a) => a.id == cardId).firstOrNull;
    final request = card?.request;
    if (card == null ||
        request == null ||
        !request.missingReferences.contains(place)) {
      return false;
    }
    // A mask is painted on the edit's first picture, at its size as Buddy
    // shows it (turned by its EXIF orientation), and goes first with it
    // ([_buildRequest]); OpenAI's edit needs the two the same size. A
    // picture of another size there (another copy, say a phone's smaller
    // one) would send a mask that doesn't fit, so it isn't taken.
    final mask = request.mask;
    if (place == 0 && mask != null) {
      final painted = imageDimensions(mask);
      final given = imageDimensions(image.bytes);
      if (painted != null &&
          given != null &&
          (painted.width != given.width || painted.height != given.height)) {
        Report.info(
          'draw',
          ref.read(appLocalizationsProvider).drawAddAgainMaskSize,
          ref: ref,
          warning: true,
        );
        return false;
      }
    }
    // The references there are in place order, without the lost places.
    final index =
        place - request.missingReferences.where((p) => p < place).length;
    _updateCardRequest(
      card,
      request.copyWith(
        references: [...request.references]..insert(index, image),
        missingReferences: [
          for (final p in request.missingReferences)
            if (p != place) p,
        ],
      ),
    );
    return true;
  }

  /// Replaces [card]'s request with [request], in its selected version too.
  void _updateCardRequest(DrawAttempt card, ImageRequest request) {
    final versions = [...card.versions];
    if (card.selectedVersion < versions.length) {
      versions[card.selectedVersion] = versions[card.selectedVersion].copyWith(
        request: request,
      );
    }
    state = state.copyWith(
      attempts: [
        for (final a in state.attempts)
          a.id == card.id
              ? card.copyWith(request: request, versions: versions)
              : a,
      ],
    );
  }

  /// Append a prompt to the composer input box (the prompt card's "Insert"
  /// action). Appends rather than overwriting so existing draft text is kept;
  /// the user can then tweak it and generate a new attempt.
  void insertPrompt(String text) {
    final cur = state.draft.prompt;
    final next = cur.trim().isEmpty
        ? text
        : (cur.endsWith('\n') ? '$cur$text' : '$cur\n$text');
    setPrompt(next);
  }

  /// The Draw agent steering the canvas, or null when none is selected or the
  /// selected one no longer exists.
  Agent? get _activeAgent {
    final agents = ref.read(agentsProvider).asData?.value ?? const <Agent>[];
    final agent = agentById(agents, ref.read(drawAgentIdProvider));
    return agent?.surface == AgentSurface.draw ? agent : null;
  }

  ImageRequest? _buildRequest() {
    final d = state.draft;
    final modelRef = d.modelRef;
    if (modelRef == null || d.prompt.trim().isEmpty) return null;
    // References the model can't take (or can't be checked yet) never leave:
    // the composer explains, and the draft keeps them for an editing model.
    if (state.referencesBlockGenerate) return null;
    final agent = _activeAgent;
    // The agent's instructions, then the skills on in Draw: the agent's in
    // its order, then the user's own (design §4.2). With no agent, the
    // user's skills alone.
    final skills = ref
        .read(drawSkillsProvider)
        .ordered(
          ref.read(agentLibraryProvider).skills,
          agent?.skillIds ?? const [],
        );
    final prefix = AgentComposer.compose(agent?.instruction ?? '', skills);
    final caps = state.capabilities;
    String? supported(String? value, List<String> options) =>
        value != kAutoImageOption && options.contains(value) ? value : null;
    return ImageRequest(
      modelRef: modelRef,
      prompt: d.prompt.trim(),
      agentInstruction: prefix,
      references: d.mask != null && d.maskReferenceIndex < d.references.length
          ? [
              d.references[d.maskReferenceIndex],
              for (var i = 0; i < d.references.length; i++)
                if (i != d.maskReferenceIndex) d.references[i],
            ]
          : d.references,
      // The "Auto" sentinel means "omit" — send null so no imageConfig/size is
      // included and the model uses its default / follows the reference.
      aspectRatio: caps?.sizes.isNotEmpty == true
          ? null
          : supported(d.aspectRatio, caps?.aspectRatios ?? const []),
      imageSize: caps?.sizes.isNotEmpty == true
          ? null
          : supported(d.imageSize, caps?.imageSizes ?? const []),
      size: supported(d.size, caps?.sizes ?? const []),
      quality: caps?.qualities.contains(d.quality) == true
          ? d.quality
          : ImageQuality.auto,
      n: d.n >= 1 && d.n <= 4 ? d.n : 1,
      mask: caps?.supportsMask == true ? d.mask : null,
    );
  }

  /// [request] with only the options [caps] list, as [_buildRequest] keeps
  /// only those: a size, shape or resolution its model doesn't offer is left
  /// out, and a quality it doesn't offer is Auto.
  static ImageRequest _listedOptions(
    ImageRequest request,
    ImageCapabilities caps,
  ) {
    String? listed(String? value, List<String> options) =>
        options.contains(value) ? value : null;
    return ImageRequest(
      modelRef: request.modelRef,
      prompt: request.prompt,
      agentInstruction: request.agentInstruction,
      endpoint: request.endpoint,
      paramStyle: request.paramStyle,
      size: listed(request.size, caps.sizes),
      aspectRatio: listed(request.aspectRatio, caps.aspectRatios),
      imageSize: listed(request.imageSize, caps.imageSizes),
      n: request.n,
      quality: caps.qualities.contains(request.quality)
          ? request.quality
          : ImageQuality.auto,
      references: request.references,
      mask: request.mask,
      raw: request.raw,
    );
  }

  /// Why Retry won't send [request] to a model with [caps], or null when it
  /// can: an edit sent without its reference images would be a plain,
  /// billed generation, so a model that takes fewer than the card has
  /// refuses as the prompt box does (DRAW-27.2); sent without its mask, the
  /// whole picture would be edited, a billed generation (DRAW-41 line 4;
  /// Generate waits for a kept mask the same way, line 2). The references
  /// first, as the prompt box's note puts them. The same for a deleted
  /// model's replacement and for the card's own model whose settings
  /// changed since (owner, 2026-11-28, DRAW-45.4 A).
  String? _editRefusal(ImageRequest request, ImageCapabilities caps) {
    final l10n = ref.read(appLocalizationsProvider);
    return request.references.length > caps.maxReferences
        ? l10n.drawRetryReferenceUnsupported
        : request.mask != null && !caps.supportsMask
        ? l10n.drawRetryMaskUnsupported
        : null;
  }

  /// Whether a picture [attempt]'s edit was given is gone, saying what:
  /// sent without it, the edit would be a plain, billed generation, another
  /// picture under the lost one's mask, or the whole picture edited. Refused
  /// as a model that can't take the references is (DRAW-27.2 B): nothing is
  /// sent (DRAW-39 C). Its pop-up keeps only ✕, as every saved notice's does
  /// (owner, 2026-11-27, REREF-TOAST B): a lost picture goes back from its
  /// missing tile. With the mask gone too, one sentence names both and gives
  /// the mask's steps, which rebuild the whole edit (owner, 2026-11-28,
  /// DRAW-45.1 B). Named before anything a model can't take.
  bool _refusesLost(DrawAttempt attempt) {
    if (!attempt.request.lostPictures) return false;
    final l10n = ref.read(appLocalizationsProvider);
    final lost = attempt.request.missingReferences.length;
    Report.error(ref, 'draw', switch ((lost, attempt.request.maskMissing)) {
      (> 0, true) => l10n.drawRetryReferenceAndMaskMissing(lost),
      (> 0, false) => l10n.drawRetryReferenceMissing(lost),
      _ => l10n.drawRetryMaskMissing,
    });
    return true;
  }

  /// Waits for the prompt box's model's sizes and qualities while it is
  /// still looking them up, as [generate] does.
  Future<void> _capabilitiesSettled() async {
    while (state.capabilitiesLoading) {
      final load = _capabilityLoad;
      if (load == null) return;
      try {
        await load;
      } catch (_) {
        // The model choice that started the lookup reports its failure.
      }
      if (!ref.mounted || identical(load, _capabilityLoad)) return;
    }
  }

  /// What Retry on [attempt] sends now, or null when it sends nothing,
  /// having said why (or when [stale] says the Retry is no longer wanted).
  ///
  /// The card's own model, with only the options it still lists. When that
  /// model was deleted, or its settings changed since the edit (Providers &
  /// models) so that it no longer takes the edit's pictures or mask, the
  /// prompt box's model is used, with the prompt box's options, so the
  /// refusal's advice works as written: choose a model that takes them, then
  /// retry (owner, 2026-11-29, DRAW-RETRY-OWNMODEL B). Before, the card's
  /// own model was used while it existed, and choosing another changed
  /// nothing. It stays selected when it refuses too.
  Future<ImageRequest?> _retryRequest(
    DrawAttempt attempt,
    bool Function() stale,
  ) async {
    final base = attempt.request;
    final data = await ref.read(providersControllerProvider.future);
    if (stale()) return null;
    final model = data.models
        .where(
          (m) => '${m.providerId}/${m.id}' == base.modelRef && m.caps.imageGen,
        )
        .firstOrNull;
    final String? chosen;
    final ImageCapabilities? caps;
    if (model != null) {
      // Read from the model's saved settings, with no second key lookup
      // before generate's.
      final own = ImageService.capabilitiesFromConfig(
        model.caps,
        model.apiName,
      );
      final refusal = _editRefusal(base, own);
      // Options its model no longer lists are left out, as the prompt box
      // leaves them out: a card made when xAI's models were offered
      // Gemini's shapes keeps no 5:4 xAI doesn't make (DRAW-38 A).
      if (refusal == null) return _listedOptions(base, own);
      await _capabilitiesSettled();
      if (stale()) return null;
      chosen = state.draft.modelRef;
      caps = state.capabilities;
      // The prompt box on the card's own model, or on none that can be
      // read: the own model's refusal.
      if (chosen == null || chosen == base.modelRef || caps == null) {
        Report.error(ref, 'draw', refusal);
        return null;
      }
    } else {
      await restoreModel(base.modelRef);
      if (stale()) return null;
      if (!state.attempts.any((a) => a.id == attempt.id)) return null;
      chosen = state.draft.modelRef;
      caps = state.capabilities;
      if (chosen == null || caps == null) {
        Report.error(
          ref,
          'draw',
          ref.read(appLocalizationsProvider).drawModelUnavailable,
        );
        return null;
      }
    }
    final refusal = _editRefusal(base, caps);
    if (refusal != null) {
      Report.error(ref, 'draw', refusal);
      return null;
    }
    final draft = state.draft;
    return ImageRequest(
      modelRef: chosen,
      prompt: base.prompt,
      agentInstruction: base.agentInstruction,
      size: draft.size == kAutoImageOption ? null : draft.size,
      aspectRatio: draft.aspectRatio == kAutoImageOption
          ? null
          : draft.aspectRatio,
      imageSize: draft.imageSize == kAutoImageOption ? null : draft.imageSize,
      quality: draft.quality,
      n: base.n,
      references: base.references,
      mask: base.mask,
    );
  }

  /// Whether Retry on [attempt] sends nothing now, having said why. Draw's
  /// screen asks before Retry's dialog opens, so a refusal comes first and
  /// nothing typed there is lost with it: a lost picture or mask (owner,
  /// 2026-11-28, DRAW-45.3 A), then a model that can't take the edit,
  /// the card's own or the prompt box's (owner, 2026-11-29,
  /// DRAW-RETRY-OWNMODEL B). [regenerate] asks again before it sends.
  Future<bool> retryRefused(DrawAttempt attempt) async {
    if (state.generating) return true;
    final current = state.attempts.where((a) => a.id == attempt.id);
    if (current.isEmpty) return true;
    if (_refusesLost(current.first)) return true;
    final sessionId = _sessionId;
    final epoch = _navigationEpoch;
    return await _retryRequest(
          current.first,
          () =>
              !ref.mounted ||
              _sessionId != sessionId ||
              epoch != _navigationEpoch,
        ) ==
        null;
  }

  /// Generates from the current composer draft, appending a new attempt.
  ///
  /// A model just chosen may still be looking up its sizes and qualities;
  /// the request waits for them, as one built now would send none of the
  /// draft's options (DRAW-33 line 3). With references attached Generate is
  /// off until they arrive ([DrawState.referencesBlockGenerate], DRAW-25).
  Future<void> generate() async {
    final epoch = _navigationEpoch;
    while (state.capabilitiesLoading &&
        !state.referencesBlockGenerate &&
        !state.generating) {
      final load = _capabilityLoad;
      if (load == null) break;
      try {
        await load;
      } catch (_) {
        // The model choice that started the lookup reports its failure.
      }
      // Opening or starting a session cancels a generation it didn't start.
      if (!ref.mounted || epoch != _navigationEpoch) return;
      if (identical(load, _capabilityLoad)) break;
    }
    final req = _buildRequest();
    if (req == null || state.generating) return;
    await _runGenerate(req, sessionId: _sessionId);
  }

  /// Retry a prior attempt as a switchable VERSION of the same card (mirrors
  /// Chat's retry-as-versions) — no composer round-trip. Reuses the attempt's
  /// request (prompt + refs + size/quality/n); when [extraInstruction] is given
  /// it is prepended to the prompt (the "retry with a tweak" flow). Seeds the
  /// version list from the current content on the first retry, appends a fresh
  /// (generating) version, selects it, and generates into that slot.
  Future<void> regenerate(
    DrawAttempt attempt, {
    String extraInstruction = '',
  }) async {
    if (state.generating) return;
    // The card as it is now: a picture added again since it was drawn goes.
    final current = state.attempts.where((a) => a.id == attempt.id);
    if (current.isEmpty) return;
    attempt = current.first;
    if (_refusesLost(attempt)) return;
    final sessionId = _sessionId;
    final key = _generation(sessionId);
    final op = _operations.begin(key);
    final cancel = LlmCancelToken();
    _operations.attach(key, op, cancel);
    _reportBackground();
    state = state.copyWith(generating: true);
    try {
      // A refusal sends nothing and makes no failed version. Leaving the
      // drawing before the request is sent sends nothing either.
      final base = await _retryRequest(
        attempt,
        () =>
            !ref.mounted ||
            op.isStale ||
            cancel.isCancelled ||
            _sessionId != sessionId,
      );
      if (base == null) return;
      final idx = state.attempts.indexWhere((a) => a.id == attempt.id);
      if (idx < 0 || op.isStale || cancel.isCancelled) return;
      final prompt = extraInstruction.trim().isEmpty
          ? base.prompt
          : '${extraInstruction.trim()}\n\n${base.prompt}';
      final req = base.copyWith(prompt: prompt);

      var card = state.attempts[idx];
      // Seed the version list from the current content on first retry, so the
      // existing card becomes version 1 rather than being lost.
      final seeded = card.versions.isEmpty
          ? [
              DrawAttempt(
                id: card.id,
                request: card.request,
                candidates: card.candidates,
                failure: card.failure,
              ),
            ]
          : [...card.versions];
      // A fresh version gets its own id (used as the drawing-id prefix + parent
      // chain key on persist), and starts generating/empty.
      final versionId = _freshId();
      seeded.add(DrawAttempt(id: versionId, request: req, generating: true));
      card = card.copyWith(
        request: req,
        versions: seeded,
        selectedVersion: seeded.length - 1,
        candidates: const [],
        generating: true,
        clearFailure: true, // a retry starts clean; the old message is stale
      );
      final attempts = [...state.attempts];
      attempts[idx] = card;
      state = state.copyWith(attempts: attempts, generating: true);
      await _runGenerate(
        req,
        sessionId: sessionId,
        cardId: card.id,
        versionId: versionId,
        ticket: op,
        cancellation: cancel,
      );
    } catch (error, stack) {
      if (!ref.mounted || op.isStale || cancel.isCancelled) return;
      final notice = describeErrorNotice(
        ref.read(appLocalizationsProvider),
        error,
        context: ErrorContext.tool,
      );
      Report.error(
        ref,
        'draw',
        notice.message,
        summary: notice.summary,
        error: error,
        stack: stack,
      );
    } finally {
      if (ref.mounted && op.isCurrent && sessionId == _sessionId) {
        state = state.copyWith(generating: false);
      }
      _operations.release(key, op);
      if (ref.mounted) {
        _settleKept(sessionId);
        _reportBackground();
      }
    }
  }

  /// Switches which retry version of [attemptId] is shown, mirroring that
  /// version's request/candidates/error to the card's top-level fields.
  void selectDrawVersion(String attemptId, int index) {
    state = state.copyWith(
      attempts: [
        for (final a in state.attempts)
          if (a.id == attemptId &&
              index >= 0 &&
              index < a.versions.length &&
              index != a.selectedVersion)
            _withSelectedDrawVersion(a, index)
          else
            a,
      ],
    );
  }

  /// Hides the card [cardId] on this device (Report → Hide), with every retry
  /// version of its pictures, or shows it again. Only what Draw shows changes:
  /// the pictures stay stored.
  Future<void> setHidden(String cardId, bool hidden) async {
    final sessionId = _sessionId;
    state = state.copyWith(
      attempts: [
        for (final a in state.attempts)
          a.id == cardId ? a.copyWith(hidden: hidden) : a,
      ],
    );
    final drawings = ref.read(drawingsRepoProvider);
    await drawings.setHidden([
      for (final d in await drawings.forSession(sessionId))
        if (d.cardId == cardId) d.id,
    ], hidden);
    // History's thumbnail skips hidden pictures.
    if (ref.mounted) ref.invalidate(drawHistoryProvider);
    if (hidden && ref.mounted) await _coverHiddenCopies();
  }

  /// Covers the copies of hidden pictures on the canvas and in the prompt box
  /// once what those pictures contain is read.
  Future<void> _coverHiddenCopies() async {
    final read = await _readHiddenPictures(state.attempts, state.draft);
    if (!ref.mounted || read.isEmpty) return;
    state = state.copyWith(pictureDigests: {...state.pictureDigests, ...read});
  }

  /// Reads what the pictures on the hidden cards of [attempts] contain, for
  /// each one a reference there or in [draft] could be a copy of (one of the
  /// same size, as saveReference narrows its search), and works out those
  /// references' digests too, both off the UI isolate. Returns only the
  /// pictures [DrawState.pictureDigests] doesn't have yet.
  Future<Map<String, PictureDigest>> _readHiddenPictures(
    List<DrawAttempt> attempts,
    DrawDraft draft,
  ) async {
    final hidden = [
      for (final card in attempts)
        if (card.hidden) ..._pictureIds(card),
    ];
    final references = [
      for (final card in attempts) ..._referencesOf(card),
      ...draft.references,
    ];
    if (hidden.isEmpty || references.isEmpty) return const {};
    final sizes = {for (final r in references) r.bytes.length};
    final known = state.pictureDigests;
    final store = ref.read(attachmentStoreProvider);
    final read = <String, PictureDigest>{};
    for (final id in hidden) {
      if (known.containsKey(id) || read.containsKey(id)) continue;
      try {
        final size = (await store.metadata(id))?.bytes;
        if (size == null || !sizes.contains(size)) continue;
        final bytes = await store.bytesOf(id);
        if (bytes == null) continue;
        read[id] = (
          size: bytes.length,
          hash: await compute(contentHash, bytes),
        );
      } catch (e) {
        AppLog.error('draw', 'failed to read a hidden picture', e);
      }
    }
    final hiddenSizes = {
      for (final id in hidden) ?(read[id] ?? known[id])?.size,
    };
    for (final r in references) {
      if (hiddenSizes.contains(r.bytes.length) &&
          _referenceHashes[r.bytes] == null) {
        _referenceHashes[r.bytes] = await compute(contentHash, r.bytes);
      }
    }
    return read;
  }

  DrawAttempt _withSelectedDrawVersion(DrawAttempt a, int index) {
    final v = a.versions[index];
    return a.copyWith(
      request: v.request,
      selectedVersion: index,
      candidates: v.candidates,
      generating: v.generating,
      // Mirrors the version EXACTLY, so switching to one that succeeded must
      // drop the previous version's error rather than inherit it.
      failure: v.failure,
      clearFailure: v.failure == null,
    );
  }

  Future<void> _runGenerate(
    ImageRequest req, {
    required String sessionId,
    String? cardId,
    String? versionId,
    OperationTicket? ticket,
    LlmCancelToken? cancellation,
  }) => _activity.run(
    () => _generate(
      req,
      sessionId: sessionId,
      cardId: cardId,
      versionId: versionId,
      ticket: ticket,
      cancellation: cancellation,
    ),
  );

  /// Core generation loop: stream candidates into an attempt, persist each as a
  /// [Drawing]. Shared by [generate] and [regenerate]. When [cardId]/[versionId]
  /// are set, writes fold into that card's selected version (retry); otherwise a
  /// brand-new attempt is appended (fresh generate).
  ///
  /// The run belongs to drawing [sessionId], open on the canvas when it
  /// starts: opening another drawing or New canvas leaves it running, its
  /// pictures saved to that drawing and its cards kept for it ([_kept]);
  /// only Stop, deleting the drawing or disposal end it (owner,
  /// 2026-11-30, DRAW-47 A).
  Future<void> _generate(
    ImageRequest req, {
    required String sessionId,
    String? cardId,
    String? versionId,
    OperationTicket? ticket,
    LlmCancelToken? cancellation,
  }) async {
    // Whether this run targets an existing card's selected version (retry) or a
    // fresh standalone attempt. On retry the card + version slot were already
    // set up by regenerate(); here we just stream into them.
    final bool isRetry = cardId != null && versionId != null;
    final String attemptId = versionId ?? _freshId();
    final key = _generation(sessionId);
    final op = ticket ?? _operations.begin(key);
    final cancel = cancellation ?? LlmCancelToken();
    _operations.attach(key, op, cancel);
    _reportBackground();

    if (!isRetry && _cardsOf(sessionId).isEmpty) {
      unawaited(_warnMissingTitleModel(sessionId));
    }
    if (!isRetry) {
      final attempt = DrawAttempt(
        id: attemptId,
        request: req,
        generating: true,
      );
      _editCards(sessionId, (cards) => [...cards, attempt]);
      if (sessionId == _sessionId) {
        state = state.copyWith(generating: true);
      }
    }

    final drawings = ref.read(drawingsRepoProvider);
    final store = ref.read(attachmentStoreProvider);
    final images = _images;
    // Store the reference images ONCE per run and remember their ids, so the
    // prompt still shows what it was given after a restart. They were dropped
    // entirely before: a request carries raw bytes, only the text was written,
    // and a reloaded card came back with the prompt but no attached image.
    //
    // Done here rather than inside the per-image loop so N candidates share one
    // copy of each reference instead of writing it N times. The initial lease
    // protects inputs during generation; each saved row takes its own lease.
    final (refIds, unstored) = await _persistReferences(req.references, store);
    final mask = req.mask;
    final (maskIds, maskUnstored) = mask == null
        ? (const <String>[], const <int>[])
        : await _persistReferences([
            ReferenceImage(bytes: mask, mime: 'image/png'),
          ], store);
    final maskId = maskIds.firstOrNull;
    final requestIds = [...refIds, ...maskIds];
    var persistedOutput = false;
    // Link a retry's drawings to the original card via parentId so a session
    // reload can regroup the version chain into one card. The chain key is the
    // card's id (== the first version's id). Fresh generations are roots.
    final String? parentId = isRetry ? cardId : null;

    try {
      if (cancel.isCancelled || op.isStale) return;
      unawaited(
        ref
            .read(providersControllerProvider.notifier)
            .markModelUsed(req.modelRef),
      );
      await for (final ev in images.generate(req, cancel: cancel)) {
        switch (ev) {
          case ImageSaved(:final image):
            // Stop cancels transport, not a billed image already produced for
            // this operation, nor does leaving its drawing: the picture is
            // saved to the drawing it was made for. Only deleting that
            // drawing, a newer run there or disposal discards it.
            if (op.isStale || !ref.mounted) {
              // ImageService already wrote this candidate's bytes + a
              // refCount-0 attachments row before this event reached us — the
              // drawing went while the request was in flight. Release this
              // unowned candidate now rather than waiting for startup cleanup.
              await store.decRef(image.fileId);
              continue;
            }
            final cand = DrawCandidate(
              fileId: image.fileId,
              mime: image.mime,
              index: image.index,
              text: image.text,
            );
            _appendCandidate(sessionId, cardId, attemptId, cand);
            // Persist as a Drawing for the gallery / retry.
            await drawings.transaction(() async {
              await store.incRef(image.fileId);
              for (final id in requestIds) {
                await store.incRef(id);
              }
              await drawings.insert(
                Drawing(
                  id: '$attemptId.${image.index}',
                  sessionId: sessionId,
                  prompt: req.prompt,
                  modelRef: req.modelRef,
                  attachmentId: image.fileId,
                  createdAt: DateTime.now().millisecondsSinceEpoch,
                  size:
                      req.size ??
                      '${req.aspectRatio ?? ''} ${req.imageSize ?? ''}'.trim(),
                  request: {
                    ..._serializeRequest(
                      req,
                      refIds,
                      maskId,
                      unstored: unstored,
                      maskUnstored: maskUnstored.isNotEmpty,
                    ),
                    'responseText': image.text,
                  },
                  parentId: parentId,
                ),
              );
            });
            if (op.isStale || !ref.mounted) {
              final cleanup = await drawings.transaction(() async {
                // A simultaneous History delete may already have released
                // this row's leases. Release only a row we still own.
                if (await drawings.getById('$attemptId.${image.index}') ==
                    null) {
                  return null;
                }
                await drawings.delete('$attemptId.${image.index}');
                return store.releaseReferencesInTransaction([
                  image.fileId,
                  ...requestIds,
                ]);
              });
              await cleanup?.call();
              continue;
            }
            // A drawing off the canvas appears in History with its first
            // picture.
            if (!persistedOutput && sessionId != _sessionId) {
              ref.invalidate(drawHistoryProvider);
            }
            persistedOutput = true;
          case ImageServiceError(:final error):
            if (cancel.isCancelled ||
                op.isStale ||
                !ref.mounted ||
                error.kind == LlmErrorKind.cancelled) {
              continue;
            }
            AppLog.error('draw', 'image generation failed', error);
            _setAttemptError(sessionId, cardId, attemptId, error);
          case ImageServiceProgress():
            break;
          case ImageServiceDone():
            break;
        }
      }
    } catch (e) {
      // The service converts backend failures into ImageServiceError events, so
      // reaching here means the stream THREW — and the old bare `catch (_)`
      // swallowed it, leaving a card with no picture, no message and (because
      // the footer keys off `failure`) no Retry. A silent dead end.
      //
      // A user-initiated cancel is the one expected throw: it already renders
      // as DrawInterrupted, and only when nothing arrived.
      if (!cancel.isCancelled && ref.mounted && op.isCurrent) {
        AppLog.error('draw', 'generate stream failed', e);
        _setAttemptError(sessionId, cardId, attemptId, e);
      }
    } finally {
      for (final id in requestIds) {
        await store.decRef(id);
      }
      if (ref.mounted && op.isCurrent) {
        _finishAttempt(sessionId, cardId, attemptId);
        if (sessionId == _sessionId) {
          state = state.copyWith(generating: false);
        }
        ref.invalidate(drawHistoryProvider);
        if (persistedOutput) unawaited(_maybeGenerateTitle(sessionId));
      }
      _operations.release(key, op);
      if (ref.mounted) {
        _settleKept(sessionId);
        _reportBackground();
      }
    }
  }

  /// Whether this session already has a written title.
  String? _titledSessionId;
  final _titleAttemptedSessionIds = <String>{};

  Future<void> _warnMissingTitleModel(String sessionId) async {
    final settings = _settings;
    final notifications = ref.read(notificationServiceProvider.notifier);
    final l10n = ref.read(appLocalizationsProvider);
    if (await sessionTitleModel(
              settings,
              providers: ref.read(providerRepoProvider),
            ) !=
            null ||
        !ref.mounted ||
        sessionId != _sessionId) {
      return;
    }
    notifications.push(
      l10n.drawTitleModelWarning,
      level: NotificationLevel.warning,
      dedupeKey: 'draw.titleModel.$sessionId',
      action: NotificationAction.generalSettings,
    );
  }

  /// Names the session with the configured Title model, never an image model.
  ///
  /// History fell back to the session's FIRST prompt, which is what was asked
  /// for rather than what the session became: a dozen edits later the row
  /// still reads "a cat", and two sessions that began the same way are
  /// indistinguishable in the one place a name has to tell them apart.
  /// It starts by itself after a generation, so it waits for a running backup.
  Future<void> _maybeGenerateTitle(String sessionId) =>
      _activity.run(() => _generateTitle(sessionId), automatic: true);

  /// Names drawing [sessionId] from its own stored prompts, whichever
  /// drawing the canvas shows meanwhile: a generation that ends off the
  /// canvas names its own drawing (DRAW-47 A).
  Future<void> _generateTitle(String sessionId) async {
    if (_titledSessionId == sessionId ||
        _titleAttemptedSessionIds.contains(sessionId)) {
      return;
    }
    final key = (_titleKey, sessionId);
    final op = _operations.begin(key);
    final cancel = LlmCancelToken();
    _operations.attach(key, op, cancel);
    try {
      final repo = ref.read(drawingsRepoProvider);
      final settings = _settings;
      final persistedTitle = await repo.sessionTitle(sessionId);
      if (op.isStale || !ref.mounted) return;
      if (persistedTitle.isNotEmpty) {
        _titledSessionId = sessionId;
        return;
      }
      if (op.isStale || !ref.mounted) return;
      final persisted = await repo.forSession(sessionId);
      if (op.isStale || !ref.mounted || persisted.isEmpty) return;
      final titleModel = await sessionTitleModel(
        settings,
        providers: ref.read(providerRepoProvider),
      );
      if (titleModel == null || op.isStale || !ref.mounted) return;

      // The learner's own prompts, and nothing else. The model replies with
      // images, so there is no model text to draw on — and a title is written
      // for a person to read, so feeding a previous title back in would only
      // teach the next one to echo it.
      final prompts = persisted.reversed
          .map((drawing) => drawing.prompt.trim())
          .where((p) => p.isNotEmpty)
          .toSet()
          .take(6)
          .toList()
          .reversed
          .toList();
      if (prompts.isEmpty) return;

      if (!_titleAttemptedSessionIds.add(sessionId)) return;
      _titledSessionId = sessionId;
      final title = await generateSessionTitle(
        llm: ref.read(llmServiceProvider),
        modelRef: titleModel,
        userText: prompts.join('\n'),
        assistantText: '',
        instruction: 'this image-generation session',
        logTag: 'draw',
        cancel: cancel,
      );
      if (op.isStale || !ref.mounted || title == null) return;
      // Preserve a manual rename and never recreate rows deleted during the call.
      if (await repo.setSessionTitleIfUntitled(sessionId, title) &&
          ref.mounted) {
        ref.invalidate(drawHistoryProvider);
      }
    } catch (error, stack) {
      if (op.isCurrent && ref.mounted) {
        AppLog.error('draw', 'session title failed', error, stack);
      }
    } finally {
      _operations.release(key, op);
    }
  }

  /// Interrupts an in-flight generation (mirrors chat's stop). Any attempt that
  /// was still generating with no image yet is tagged "Interrupted" so its Retry
  /// button shows (the swallowed cancel would otherwise leave a blank card). For
  /// a versioned card the interruption is written into the selected version too.
  void stop() {
    _operations.cancelActive(_generation(_sessionId));
    if (!ref.mounted) return;
    state = state.copyWith(
      generating: false,
      attempts: [for (final attempt in state.attempts) _stopAttempt(attempt)],
    );
    _reportBackground();
  }

  DrawAttempt _stopAttempt(DrawAttempt attempt) {
    if (attempt.versions.isNotEmpty) {
      return _mirrorSelected(
        attempt.copyWith(
          versions: [
            for (final version in attempt.versions) _stopAttempt(version),
          ],
        ),
      );
    }
    if (!attempt.generating) return attempt;
    return attempt.candidates.isEmpty && attempt.failure == null
        ? attempt.copyWith(generating: false, failure: const DrawInterrupted())
        : attempt.copyWith(generating: false);
  }

  /// Starts a brand-new empty Draw session (fresh canvas + new session id).
  /// History is untouched (it lives in the DB). Keeps the selected model.
  /// A generation running in the drawing left runs on there (DRAW-47 A);
  /// a History load still pending is dropped.
  void newCanvas() {
    _navigationEpoch++;
    _operations.cancel(_openKey);
    _opening = null;
    _keepRunningCards();
    _sessionId = _freshId();
    state = state.copyWith(
      attempts: [],
      generating: false,
      draft: state.draft.copyWith(clearMask: true),
    );
  }

  /// Opens a past Draw session from history: loads its drawings, groups them
  /// back into attempts (by attemptId prefix), then folds retry chains (linked
  /// by [Drawing.parentId]) into ONE card with switchable versions — mirroring
  /// Chat's retry-as-versions. Makes that session active so further generations
  /// append to it. Selection defaults to the newest version.
  ///
  /// A generation running in the drawing left runs on there, and one
  /// running in the drawing opened shows on its card, with Stop, from the
  /// cards kept for it (DRAW-47 A).
  Future<void> openSession(String sessionId) async {
    _navigationEpoch++;
    if (sessionId == _sessionId) return;
    final op = _operations.begin(_openKey);
    _opening = sessionId;
    try {
      state = state.copyWith(draft: state.draft.copyWith(clearMask: true));
      final drawings = await ref
          .read(drawingsRepoProvider)
          .forSession(sessionId);
      if (op.isStale) return;
      // A stored picture is read once for the whole open: iterating on the
      // same photos gives every generation the same reference (and mask) ids,
      // and a separate copy per generation would multiply the memory held and
      // decode each prompt thumbnail again (DRAW-32).
      final references = <String, Future<ReferenceImage?>>{};
      final masks = <String, Future<Uint8List?>>{};
      // One attempt snapshot per generation, folded into its card: a retry's
      // generations become that card's versions, oldest first.
      Future<DrawAttempt> generation(List<Drawing> ds) async {
        final first = ds.first;
        final req = first.request;
        final (loaded, lost) = await _loadReferences(
          Drawing.referencePlaces(req),
          references,
        );
        final maskId = req['maskId'];
        final mask = maskId is String
            ? await masks.putIfAbsent(
                maskId,
                () => ref.read(attachmentStoreProvider).bytesOf(maskId),
              )
            : null;
        return DrawAttempt(
          id: first.attemptId,
          request: ImageRequest(
            modelRef: first.modelRef,
            prompt: first.prompt,
            agentInstruction: req['agentInstruction'] as String? ?? '',
            aspectRatio: req['aspectRatio'] as String?,
            imageSize: req['imageSize'] as String?,
            size: req['size'] as String?,
            quality:
                ImageQuality.values.asNameMap()[req['quality']] ??
                ImageQuality.auto,
            n: (req['n'] as num?)?.toInt() ?? ds.length,
            // Reloaded from the store, so the card shows the image the prompt
            // was given. Rows written before these were recorded simply have
            // none, and render as they did before. A lost one keeps its
            // place, and Retry refuses (DRAW-39).
            references: loaded,
            missingReferences: lost,
            mask: mask,
            maskMissing:
                (maskId is String && mask == null) ||
                req[Drawing.maskUnstoredKey] == true,
          ),
          candidates: [
            for (var i = 0; i < ds.length; i++)
              DrawCandidate(
                fileId: ds[i].attachmentId,
                mime:
                    (await ref
                            .read(attachmentStoreProvider)
                            .metadata(ds[i].attachmentId))
                        ?.mime ??
                    'image/png',
                index: i,
                text: ds[i].request['responseText'] as String? ?? '',
              ),
          ],
          hidden: ds.any((d) => d.hidden),
        );
      }

      final attempts = <DrawAttempt>[];
      for (final card in drawSessionCards(drawings)) {
        final versions = [for (final ds in card.versions) await generation(ds)];
        if (versions.length == 1) {
          // Single-attempt (legacy) card — no versions, no pager.
          final only = versions.single;
          attempts.add(
            DrawAttempt(
              id: card.id,
              request: only.request,
              candidates: only.candidates,
              hidden: only.hidden,
            ),
          );
          continue;
        }
        final selected = versions.length - 1; // default to newest
        final base = versions[selected];
        // The card's id is the chain key (== the root version's id), so a further
        // retry keeps folding into the same chain.
        attempts.add(
          DrawAttempt(
            id: card.id,
            request: base.request,
            candidates: base.candidates,
            failure: base.failure,
            versions: versions,
            selectedVersion: selected,
            hidden: versions.any((v) => v.hidden),
          ),
        );
      }
      if (op.isStale) return;
      // A copy of a hidden picture is covered from the first frame.
      final digests = await _readHiddenPictures(attempts, state.draft);
      if (op.isStale) return;
      _keepRunningCards();
      final cards = _kept.remove(sessionId) ?? attempts;
      _failedAway.remove(sessionId);
      _sessionId = sessionId;
      _titledSessionId = drawings.any((d) => d.sessionTitle.isNotEmpty)
          ? sessionId
          : null;
      state = state.copyWith(
        attempts: cards,
        generating: _operations.handle(_generation(sessionId)) != null,
        pictureDigests: {...state.pictureDigests, ...digests},
      );
      // Restore the model this session last used (newest attempt) so continuing
      // the conversation uses its model, not whatever was previously selected.
      final lastModel = cards.isNotEmpty ? cards.last.request.modelRef : null;
      if (lastModel != null && lastModel.isNotEmpty) {
        await restoreModel(lastModel);
      }
    } finally {
      if (op.isCurrent) _opening = null;
      _operations.release(_openKey, op);
      // Opened, or given up for another: the cards kept for a run that
      // ended meanwhile settle now.
      if (ref.mounted) _settleKept(sessionId);
    }
  }

  void _appendCandidate(
    String sessionId,
    String? cardId,
    String attemptId,
    DrawCandidate cand,
  ) {
    if (cardId != null) {
      _updateCardVersion(
        sessionId,
        cardId,
        attemptId,
        (v) => v.copyWith(
          candidates: [...v.candidates, cand],
          clearFailure: v.failure is DrawInterrupted,
        ),
      );
      return;
    }
    _editCards(
      sessionId,
      (cards) => [
        for (final a in cards)
          if (a.id == attemptId)
            a.copyWith(
              candidates: [...a.candidates, cand],
              clearFailure: a.failure is DrawInterrupted,
            )
          else
            a,
      ],
    );
  }

  void _setAttemptError(
    String sessionId,
    String? cardId,
    String attemptId,
    Object error,
  ) {
    final failure = DrawBackendFailure(error);
    // Off the canvas: said when the run settles, if its drawing has no
    // picture to reopen it by.
    if (sessionId != _sessionId) {
      final card = _cardsOf(
        sessionId,
      ).where((a) => a.id == (cardId ?? attemptId)).firstOrNull;
      if (card != null) {
        _failedAway[sessionId] = (
          prompt: card.request.prompt,
          failure: failure,
        );
      }
    }
    if (cardId != null) {
      _updateCardVersion(
        sessionId,
        cardId,
        attemptId,
        (v) => v.copyWith(failure: failure),
      );
      return;
    }
    _editCards(
      sessionId,
      (cards) => [
        for (final a in cards)
          if (a.id == attemptId) a.copyWith(failure: failure) else a,
      ],
    );
  }

  void _finishAttempt(String sessionId, String? cardId, String attemptId) {
    if (cardId != null) {
      _updateCardVersion(
        sessionId,
        cardId,
        attemptId,
        (v) => v.copyWith(generating: false),
      );
      return;
    }
    _editCards(
      sessionId,
      (cards) => [
        for (final a in cards)
          if (a.id == attemptId) a.copyWith(generating: false) else a,
      ],
    );
  }

  /// Applies [update] to the version identified by [versionId] within the card
  /// [cardId], then mirrors that version's content to the card's top-level
  /// fields (so the UI, which reads the card, reflects the live generation).
  void _updateCardVersion(
    String sessionId,
    String cardId,
    String versionId,
    DrawAttempt Function(DrawAttempt) update,
  ) {
    _editCards(
      sessionId,
      (cards) => [
        for (final a in cards)
          if (a.id == cardId)
            _mirrorSelected(
              a.copyWith(
                versions: [
                  for (final v in a.versions)
                    if (v.id == versionId) update(v) else v,
                ],
              ),
            )
          else
            a,
      ],
    );
  }

  /// Mirrors the selected version's candidates/generating/error onto the card's
  /// top-level fields so read sites need no version awareness.
  DrawAttempt _mirrorSelected(DrawAttempt a) {
    if (a.versions.isEmpty) return a;
    final i = a.selectedVersion;
    if (i < 0 || i >= a.versions.length) return a;
    final v = a.versions[i];
    return a.copyWith(
      request: v.request,
      candidates: v.candidates,
      generating: v.generating,
      failure: v.failure,
      clearFailure: v.failure == null, // mirror exactly; see above
    );
  }

  /// Reads back the reference images recorded by [_persistReferences], and
  /// the places, in their order, of those whose file is gone or can't be
  /// read: the card shows a missing picture there, and Retry refuses rather
  /// than send the edit without it (owner, 2026-11-24, DRAW-39 C). So do
  /// the null [places], of those that could not be stored when the edit was
  /// generated (owner, 2026-11-25, DRAW-41.1 A) or that a backup didn't
  /// bring back (owner, 2026-11-27, DRAW-42 A). [loaded] holds each id's
  /// read for the whole open, so generations that share a stored picture
  /// share one copy of its bytes.
  Future<(List<ReferenceImage>, List<int>)> _loadReferences(
    List<String?> places,
    Map<String, Future<ReferenceImage?>> loaded,
  ) async {
    if (places.isEmpty) {
      return (const <ReferenceImage>[], const <int>[]);
    }
    final store = ref.read(attachmentStoreProvider);
    Future<ReferenceImage?> read(String id) async {
      try {
        final bytes = await store.bytesOf(id);
        if (bytes == null) return null;
        final mime = (await store.metadata(id))?.mime ?? 'image/png';
        return ReferenceImage(bytes: bytes, mime: mime);
      } catch (e) {
        AppLog.error('draw', 'failed to load a reference image', e);
        return null;
      }
    }

    final images = <ReferenceImage>[];
    final missing = <int>[];
    for (final id in places) {
      final image = id == null
          ? null
          : await loaded.putIfAbsent(id, () => read(id));
      if (image == null) {
        missing.add(images.length + missing.length);
      } else {
        images.add(image);
      }
    }
    return (images, missing);
  }

  /// Writes each reference image to the attachment store, returning the ids
  /// of those stored and the places, in [refs], of those that could not be.
  ///
  /// saveReference atomically takes the generation's temporary lease; each
  /// persisted drawing takes its own leases before its insert commits.
  Future<(List<String>, List<int>)> _persistReferences(
    List<ReferenceImage> refs,
    AttachmentStore store,
  ) async {
    if (refs.isEmpty) return (const <String>[], const <int>[]);
    final ids = <String>[];
    final unstored = <int>[];
    for (final (place, r) in refs.indexed) {
      try {
        final id = await store.saveReference(bytes: r.bytes, mime: r.mime);
        ids.add(id);
      } catch (e) {
        // A reference that can't be stored shouldn't fail the generation the
        // user actually asked for. Its place is recorded instead, so the
        // reopened card shows it missing and Retry refuses rather than send
        // the edit without it (owner, 2026-11-25, DRAW-41.1 A).
        AppLog.error('draw', 'failed to persist a reference image', e);
        unstored.add(place);
      }
    }
    return (ids, unstored);
  }

  Map<String, dynamic> _serializeRequest(
    ImageRequest r,
    List<String> refIds,
    String? maskId, {
    List<int> unstored = const [],
    bool maskUnstored = false,
  }) => {
    'prompt': r.prompt,
    'agentInstruction': r.agentInstruction,
    'aspectRatio': r.aspectRatio,
    'imageSize': r.imageSize,
    'size': r.size,
    'quality': r.quality.name,
    'n': r.n,
    // Attachment ids, not bytes: the row stays small and the pixels live
    // once in the store, shared with every candidate of this generation.
    if (refIds.isNotEmpty) 'referenceIds': refIds,
    // The places of those that could not be stored, and whether the mask
    // could not be: not attachment ids, so a backup keeps them as they are
    // and the launch recount skips them (DRAW-41.1 A).
    if (unstored.isNotEmpty) Drawing.unstoredReferencesKey: unstored,
    'maskId': ?maskId,
    if (maskUnstored) Drawing.maskUnstoredKey: true,
  };
}

/// The Draw controller provider — drives the Draw surface state.
final drawControllerProvider = NotifierProvider<DrawController, DrawState>(
  DrawController.new,
);
