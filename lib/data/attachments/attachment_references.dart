import 'dart:convert';

/// How a [ReferenceColumn] holds its references.
enum ReferenceForm {
  /// A JSON document; [AttachmentReferences.collect] finds the ids in it.
  json,

  /// One attachment id.
  id,

  /// One attachment named as [AttachmentReferences.filePrefix] and its id (an
  /// avatar), or something else.
  prefixed,
}

/// A database column that holds references to stored attachments.
class ReferenceColumn {
  const ReferenceColumn(this.table, this.column, this.form);

  final String table;
  final String column;
  final ReferenceForm form;
}

/// Every place Buddy keeps a reference to a stored attachment (a picture, a
/// file, an avatar), in one list. The launch recount counts these places
/// (`AttachmentStore.recountReferences`), a backup carries the files they
/// name, and a restore points them at the files it brings. A place missing
/// here holds pictures the recount takes for unused: it sets them aside,
/// and a later build that knows the place brings them back, but only for 30
/// days. Adding a place is one edit here; a setting that holds attachment
/// ids but is not listed fails its write in debug builds and tests
/// ([isListedSetting]).
abstract final class AttachmentReferences {
  /// JSON fields whose value is one attachment id: a chat part's `fileId`, a
  /// drawing's `attachmentId` and `maskId`, a tool history entry's `att`.
  static const idFields = {'fileId', 'attachmentId', 'maskId', 'att'};

  /// JSON fields whose value is a list of attachment ids (Draw's
  /// `referenceIds`).
  static const idListFields = {'referenceIds'};

  /// JSON fields whose value names an attachment as [filePrefix] and its id:
  /// an agent's or a skill's avatar.
  static const prefixedFields = {'avatar'};
  static const filePrefix = 'file:';

  /// The settings whose value is a JSON list of entries holding attachment
  /// ids, kept oldest first, with how many entries each keeps (the oldest go
  /// first): Translate's image cards and the OCR tool's cards.
  static const settingHistories = <String, int>{
    'translate.imageHistory': 50,
    'ocr.history': 50,
  };

  /// The database columns that hold references.
  static const columns = <ReferenceColumn>[
    ReferenceColumn('messages', 'parts', ReferenceForm.json),
    ReferenceColumn('messages', 'versions', ReferenceForm.json),
    ReferenceColumn('drawings', 'request', ReferenceForm.json),
    ReferenceColumn('drawings', 'attachment_id', ReferenceForm.id),
    ReferenceColumn('agent_revisions', 'snapshot', ReferenceForm.json),
    ReferenceColumn('agents', 'avatar', ReferenceForm.prefixed),
    ReferenceColumn('skills', 'avatar', ReferenceForm.prefixed),
  ];

  /// Calls [add] with each attachment id [json] (decoded JSON) names, once
  /// per occurrence. [alsoIdFields] are further one-id fields a caller
  /// collects with them (a backup's call recordings).
  static void collect(
    Object? json,
    void Function(String id) add, {
    Set<String> alsoIdFields = const {},
  }) {
    if (json is List) {
      for (final item in json) {
        collect(item, add, alsoIdFields: alsoIdFields);
      }
    } else if (json is Map) {
      for (final MapEntry(:key, :value) in json.entries) {
        if (idFields.contains(key) || alsoIdFields.contains(key)) {
          if (value is String && value.isNotEmpty) add(value);
        } else if (idListFields.contains(key)) {
          if (value is List) {
            for (final id in value) {
              if (id is String && id.isNotEmpty) add(id);
            }
          }
        } else if (prefixedFields.contains(key) &&
            value is String &&
            value.startsWith(filePrefix)) {
          if (value.length > filePrefix.length) {
            add(value.substring(filePrefix.length));
          }
        } else {
          collect(value, add, alsoIdFields: alsoIdFields);
        }
      }
    }
  }

  /// The attachment ids [json] (decoded JSON) names, once per occurrence.
  static List<String> idsIn(Object? json) {
    final ids = <String>[];
    collect(json, ids.add);
    return ids;
  }

  /// The attachment ids the listed settings in [settings] (key to stored
  /// JSON text) name. An unreadable value names none.
  static Set<String> idsInSettings(Map<String, Object?> settings) => {
    for (final key in settingHistories.keys)
      if (settings[key] case final String raw when raw.isNotEmpty)
        ...idsIn(_decode(raw)),
  };

  /// [json] with each attachment id replaced by what [to] gives for it; an
  /// id [to] has nothing for becomes an empty field, or leaves its list.
  static Object? remap(Object? json, String? Function(String id) to) {
    if (json is List) return [for (final item in json) remap(item, to)];
    if (json is! Map) return json;
    Object? field(String key, Object? value) {
      if (idFields.contains(key)) {
        return value is String && value.isNotEmpty ? to(value) ?? '' : value;
      }
      if (idListFields.contains(key)) {
        if (value is! List) return value;
        return [
          for (final id in value)
            if (id is String && id.isNotEmpty) ?to(id),
        ];
      }
      if (prefixedFields.contains(key) &&
          value is String &&
          value.startsWith(filePrefix)) {
        final id = to(value.substring(filePrefix.length));
        return id == null ? '' : '$filePrefix$id';
      }
      return remap(value, to);
    }

    return <String, dynamic>{
      for (final MapEntry(:key, :value) in json.entries)
        key as String: field(key, value),
    };
  }

  /// Whether stored JSON text [raw] may name an attachment: a quick test
  /// before decoding it. False means it names none.
  static bool mayReference(String raw) =>
      raw.contains(filePrefix) ||
      [...idFields, ...idListFields].any((field) => raw.contains('"$field"'));

  /// [mayReference] as an SQL condition on [column].
  static String sqlMayReference(String column) => [
    "$column LIKE '%$filePrefix%'",
    for (final field in [...idFields, ...idListFields])
      '$column LIKE \'%"$field"%\'',
  ].join(' OR ');

  /// Whether setting [key] may hold [value]: true unless the value names an
  /// attachment and [key] is not one of [settingHistories]. Checked on every
  /// settings write in debug builds and tests, so a new place that keeps
  /// pictures in settings is listed here before it ships.
  static bool isListedSetting(String key, String value) {
    if (settingHistories.containsKey(key) || !mayReference(value)) return true;
    return idsIn(_decode(value)).isEmpty;
  }

  static Object? _decode(String raw) {
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }
}
