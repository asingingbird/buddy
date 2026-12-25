part of 'config_service.dart';

Future<Uint8List> _encodeBackupData(Map<String, dynamic> data) =>
    Isolate.run(() => utf8.encode(jsonEncode(data)));

class _BackupRecordsLayout {
  const _BackupRecordsLayout(this.records, this.header);
  final List<BackupRecord> records;
  final Map<String, dynamic> header;
}

Future<_BackupRecordsLayout> _backupRecords(Map<String, dynamic> data) =>
    Isolate.run(() {
      const recordLists = {
        'messages',
        'drawings',
        'callTurns',
        'providers',
        'models',
        'tags',
        'savedWords',
        'agents',
        'skills',
        'mcpServers',
      };
      Object? empty(Object? value, String? key) {
        if (value is List && recordLists.contains(key)) return <Object?>[];
        if (value is Map && (key == 'settings' || key == 'engines')) {
          return <String, dynamic>{};
        }
        if (value is Map) {
          return {
            for (final entry in value.entries)
              entry.key as String: empty(entry.value, entry.key as String),
            if (key == 'websearch') 'partial': true,
          };
        }
        if (value is List) return [for (final item in value) empty(item, null)];
        return value;
      }

      final header = empty(data, null) as Map<String, dynamic>;
      final records = <BackupRecord>[];
      var pending = '';
      void emit(
        Object? value,
        String encoded,
        List<Object> path, {
        Object? jsonValue,
        int memberPrefix = 0,
      }) {
        final files = <String, Map<String, dynamic>>{};
        _collectBackupFiles(value, files);
        final prefix = utf8.encode(pending);
        final bytes = utf8.encode(encoded);
        final joined = Uint8List(prefix.length + bytes.length)
          ..setRange(0, prefix.length, prefix)
          ..setRange(prefix.length, prefix.length + bytes.length, bytes);
        records.add(
          BackupRecord(
            joined,
            files: files.keys.toList(),
            jsonPath: path,
            jsonValue: jsonValue ?? value,
            jsonLength: bytes.length + memberPrefix,
          ),
        );
        pending = '';
      }

      void visit(Object? value, String? key, List<Object> path) {
        if (value is List && recordLists.contains(key)) {
          pending += '[';
          for (var i = 0; i < value.length; i++) {
            if (i > 0) pending += ',';
            emit(value[i], jsonEncode(value[i]), path);
          }
          pending += ']';
        } else if (value is Map) {
          pending += '{';
          var first = true;
          for (final entry in value.entries) {
            if (!first) pending += ',';
            first = false;
            final name = '${jsonEncode(entry.key)}:';
            pending += name;
            if (key == 'settings' || key == 'engines') {
              emit(
                entry.value,
                jsonEncode(entry.value),
                path,
                jsonValue: {entry.key as String: entry.value},
                memberPrefix: utf8.encode(name).length,
              );
              final record = records.removeLast();
              final ids = key == 'settings'
                  ? AttachmentReferences.idsInSettings({
                      entry.key as String: entry.value,
                    })
                  : const <String>{};
              records.add(
                BackupRecord(
                  record.bytes,
                  files: {...record.files, ...ids}.toList(),
                  jsonPath: record.jsonPath,
                  jsonValue: record.jsonValue,
                  jsonLength: record.jsonLength,
                ),
              );
            } else {
              visit(entry.value, entry.key as String, [
                ...path,
                entry.key as String,
              ]);
            }
          }
          pending += '}';
        } else if (value is List) {
          pending += '[';
          for (var i = 0; i < value.length; i++) {
            if (i > 0) pending += ',';
            visit(value[i], null, [...path, i]);
          }
          pending += ']';
        } else {
          pending += jsonEncode(value);
        }
      }

      visit(data, null, const []);
      if (records.isEmpty) {
        records.add(
          BackupRecord(utf8.encode(pending), jsonPath: const [], jsonLength: 0),
        );
      } else if (pending.isNotEmpty) {
        final last = records.removeLast();
        records.add(
          BackupRecord(
            [...last.bytes, ...utf8.encode(pending)],
            files: last.files,
            jsonPath: last.jsonPath,
            jsonValue: last.jsonValue,
            jsonLength: last.jsonLength,
          ),
        );
      }
      return _BackupRecordsLayout(records, header);
    });

bool _hasDifferentBackupDetails(
  StoredMessage local,
  Map<String, dynamic> incoming,
) {
  final details = <String, dynamic>{
    'reasoning': local.reasoning,
    'searches': [for (final entry in local.searches) entry.toJson()],
    'citations': [
      for (final entry in local.citations.entries)
        {'n': entry.key, ...entry.value.toJson()},
    ],
    'versions': local.versions?.map((version) => version.toJson()).toList(),
    'selectedVersion': local.selectedVersion,
  };
  for (final entry in details.entries) {
    final value = incoming[entry.key];
    if (value == null ||
        (value is String && value.isEmpty) ||
        (value is List && value.isEmpty)) {
      continue;
    }
    if (entry.key == 'versions') {
      if (jsonEncode(_withoutProposals(value)) !=
          jsonEncode(_withoutProposals(entry.value))) {
        return true;
      }
      continue;
    }
    if (jsonEncode(value) != jsonEncode(entry.value)) return true;
  }
  return false;
}

/// A retried Workshop reply's [versions] without their proposals: Workshop
/// state (applied, dismissed, a skill ref moved to this device's own skill
/// on restore), like a Hide or the parts' copy, never a different
/// conversation (REG-280).
Object? _withoutProposals(Object? versions) => versions is List
    ? [
        for (final v in versions)
          v is Map
              ? {
                  for (final e in v.entries)
                    if (e.key != 'proposals' && e.key != 'mcpProposals')
                      e.key: e.value,
                }
              : v,
      ]
    : versions;

/// Adds each file [value] names to [files]: the attachments
/// [AttachmentReferences] knows, and the call recordings a backup carries.
void _collectBackupFiles(
  Object? value,
  Map<String, Map<String, dynamic>> files,
) => AttachmentReferences.collect(
  value,
  (id) => files[id] = {},
  alsoIdFields: const {'audioAttachment'},
);

/// [value] as a Text only entry carries it: every attachment id left out.
/// A Draw edit's reference pictures and mask keep their places, recorded as
/// unstored, so the restored edit shows them missing and its Retry refuses
/// (owner, 2026-11-27, DRAW-42 A).
Map<String, dynamic> _withoutBackupFiles(Map<String, dynamic> value) {
  final drawings = value['drawings'];
  if (drawings is List) {
    value = {
      ...value,
      'drawings': [
        for (final drawing in drawings)
          if (drawing case {'request': final Map<Object?, Object?> request})
            {
              ...drawing,
              'request': Drawing.withPicturesUnstored(
                Map<String, dynamic>.from(request),
                (_) => false,
                withMask: true,
              ),
            }
          else
            drawing,
      ],
    };
  }
  Object? strip(Object? value) {
    if (value is List) {
      return [
        for (final item in value)
          if (item is! Map || !const {'image', 'file'}.contains(item['t']))
            strip(item),
      ];
    }
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          if (entry.key != 'audioAttachment' &&
              !AttachmentReferences.idFields.contains(entry.key) &&
              !AttachmentReferences.idListFields.contains(entry.key))
            entry.key as String: strip(entry.value),
      };
    }
    return value;
  }

  return strip(value) as Map<String, dynamic>;
}

/// [value] with each attachment it names moved to the id this restore gave
/// its file; one the backup has no file for is left out.
Object? _remapBackupReferences(Object? value, Map<String, String> ids) =>
    AttachmentReferences.remap(value, (id) => ids[id]);
