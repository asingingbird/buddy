/// A persisted Draw result. Bytes live in the attachment store; this carries
/// the originating request (so "retry" can rebuild the [ImageRequest]) and an
/// optional [parentId] linking an edit to its source for version chains.
class Drawing {
  const Drawing({
    required this.id,
    required this.prompt,
    required this.modelRef,
    required this.attachmentId,
    required this.createdAt,
    this.sessionId = '',
    this.sessionTitle = '',
    this.size = '',
    this.request = const {},
    this.parentId,
  });

  final String id;

  /// Groups drawings into a Draw session (like chat sessions).
  final String sessionId;

  /// The session's written title, empty until one is generated. Carried on
  /// every row of the session, because Draw has no session header table.
  final String sessionTitle;
  final String prompt;
  final String modelRef;
  final String attachmentId;
  final int createdAt;
  final String size;

  /// JSON request params (aspect/imageSize/quality/n, reference attachment ids)
  /// used to reconstruct an [ImageRequest] for retry/redo, plus what the image
  /// carries besides: the model's reply text and the [hidden] flag.
  final Map<String, dynamic> request;

  /// Source drawing id when this is an edit result (version-chain lineage).
  final String? parentId;

  /// The [request] key of the [hidden] flag.
  static const hiddenKey = 'hidden';

  /// The user hid this image on this device (Report → Hide). Kept in
  /// [request], which backups carry whole, so it needs no column of its own.
  bool get hidden => request[hiddenKey] == true;

  /// The [request] key of the places, in the edit's order, of its reference
  /// pictures with no stored file to name: one Draw could not store (owner,
  /// 2026-11-25, DRAW-41.1 A), or one a backup didn't bring back (owner,
  /// 2026-11-27, DRAW-42 A). Not attachment ids: the stored ones are in
  /// `referenceIds`.
  static const unstoredReferencesKey = 'unstoredReferences';

  /// The [request] key set when the edit's mask has no stored file to name,
  /// as [unstoredReferencesKey] is for a reference picture.
  static const maskUnstoredKey = 'maskUnstored';

  /// [request]'s reference pictures in the edit's order: each a stored
  /// picture's id (`referenceIds`), or null in a place
  /// [unstoredReferencesKey] lists. A reopened edit shows a null place as a
  /// missing picture, and its Retry refuses (DRAW-39 C).
  static List<String?> referencePlaces(Map<String, dynamic> request) {
    final ids = request['referenceIds'];
    final unstored = request[unstoredReferencesKey];
    final places = <String?>[if (ids is List) ...ids.whereType<String>()];
    final never = {
      if (unstored is List)
        for (final place in unstored.whereType<num>())
          if (place >= 0) place.toInt(),
    }.toList()..sort();
    for (final place in never) {
      places.insert(place < places.length ? place : places.length, null);
    }
    return places;
  }

  /// [request] with each reference picture whose id [keep] refuses turned
  /// into a place with no stored picture, the edit's order kept, and with
  /// [withMask] its mask too: a backup that doesn't carry a picture keeps its
  /// place, so the restored edit shows it missing and Retry refuses rather
  /// than send a plain, billed generation (owner, 2026-11-27, DRAW-42 A).
  /// [request] itself when nothing changes.
  static Map<String, dynamic> withPicturesUnstored(
    Map<String, dynamic> request,
    bool Function(String id) keep, {
    bool withMask = false,
  }) {
    final places = referencePlaces(request);
    final kept = <String>[];
    final unstored = <int>[];
    for (final (place, id) in places.indexed) {
      if (id != null && keep(id)) {
        kept.add(id);
      } else {
        unstored.add(place);
      }
    }
    final mask =
        withMask &&
        (request['maskId'] is String || request[maskUnstoredKey] == true);
    if (kept.length == places.nonNulls.length && !mask) return request;
    return {
      for (final entry in request.entries)
        if (entry.key != 'referenceIds' &&
            entry.key != unstoredReferencesKey &&
            !(mask && entry.key == 'maskId'))
          entry.key: entry.value,
      if (kept.isNotEmpty) 'referenceIds': kept,
      if (unstored.isNotEmpty) unstoredReferencesKey: unstored,
      if (mask) maskUnstoredKey: true,
    };
  }

  /// The generation this image belongs to: its id is
  /// `$attemptId.$candidateIndex`.
  String get attemptId {
    final dot = id.indexOf('.');
    return dot < 0 ? id : id.substring(0, dot);
  }

  /// The Draw card this image shows on: a retry's images carry the root
  /// card's id as their [parentId]; a root keys on its own generation. Hide
  /// works per card, on every image of it.
  String get cardId => parentId ?? attemptId;
}
