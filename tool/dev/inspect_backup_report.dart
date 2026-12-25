// Writes a report of what a Buddy backup (.bbk) holds, read with Buddy's own
// BDY3 reader. Not a test: `dart run tool/dev/inspect_backup.dart <file>`
// starts it under `flutter test` (the reader needs the Flutter engine) and
// passes the file, passphrase and report path in the environment. See
// tool/dev/README.md.
//
// Only the settings and providers parts of the file are decrypted, into a
// private temporary folder that is deleted afterwards. The report never holds
// a key value, the passphrase, a message or a chat title: only IDs, names,
// addresses, counts and yes/no answers.
library;

import 'dart:convert';
import 'dart:io';

import 'package:buddy/domain/entities/provider.dart' show kLocalProviderId;
import 'package:buddy/services/config/backup_container.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_secrets.dart';
import 'package:buddy/services/config/secret_setting_keys.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:flutter_test/flutter_test.dart';

// Set by tool/dev/inspect_backup.dart, which keeps its own copy of the names.
const _fileVar = 'BUDDY_INSPECT_FILE';
const _passphraseVar = 'BUDDY_INSPECT_PASSPHRASE';
const _reportVar = 'BUDDY_INSPECT_REPORT';

/// Buddy's own routing marker in a provider's extra headers. Its value is
/// shown; any other header could carry a credential, so only its name is.
const _routingHeaders = {'x-voice-vendor'};

/// Header fields this version of Buddy writes. Anything else is listed, so a
/// report on a file from another version shows what it added.
const _knownHeaderFields = {
  'exportVersion',
  'app',
  'created',
  'sections',
  'entries',
  'secretCount',
  'format',
  'chunkCount',
  'bodyLength',
  'index',
};

/// Settings whose names say they point at a provider or model.
final _referenceSetting = RegExp('modelref|providerid', caseSensitive: false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('inspect backup', () async {
    final env = Platform.environment;
    final path = env[_fileVar];
    final passphrase = env[_passphraseVar];
    final reportPath = env[_reportVar];
    if (path == null || passphrase == null || reportPath == null) {
      fail('Start this with: dart run tool/dev/inspect_backup.dart <file.bbk>');
    }
    final report = File(reportPath);
    final support = await Directory.systemTemp.createTemp('buddy-inspect-');
    try {
      final file = File(path);
      final staged = await BackupV3.stage(
        file,
        passphrase,
        support,
        scopes: const {'settings', 'providers'},
        useNativeCrypto: false,
      );
      try {
        await report.writeAsString(await _report(file, staged));
      } finally {
        await staged.dispose();
      }
    } on WrongPassphrase {
      await report.writeAsString('ERROR: wrong passphrase.\n');
    } on BackupFormatException catch (error) {
      await report.writeAsString('ERROR: $error\n');
    } on BackupCorruptException catch (error) {
      await report.writeAsString('ERROR: $error\n');
    } finally {
      await support.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 30)));
}

Future<String> _report(File file, StagedBackup staged) async {
  final header = staged.header;
  final sections = <String, Object?>{};
  var settingsFiles = 0;
  for (final entry in staged.entries) {
    if (entry.kind == 'attachment') {
      settingsFiles++;
      continue;
    }
    final data = jsonDecode(await entry.file.readAsString());
    if (data is Map<String, dynamic>) sections.addAll(data);
  }
  final providers = _maps(sections['providers']);
  final models = _maps(sections['models']);
  final settings = _map(sections['settings']);
  final websearch = _map(sections['websearch']);
  final agents = _map(sections['agents']);
  final secrets = staged.secrets;

  final providerNames = {
    for (final p in providers) p['id'] as String: p['name'] as String? ?? '',
  };
  final modelsByProvider = <String, int>{};
  // A model reference is `<provider>/<model>`.
  final modelNames = <(String, String), String>{};
  for (final m in models) {
    final providerId = m['providerId'] as String? ?? '';
    modelsByProvider[providerId] = (modelsByProvider[providerId] ?? 0) + 1;
    modelNames[(
      providerId,
      '${m['id']}',
    )] = (m['displayName'] as String?)?.trim().isNotEmpty == true
        ? m['displayName'] as String
        : m['apiName'] as String? ?? '';
  }
  final providerRefs = {
    for (final id in providerNames.keys)
      id: RegExp('(?:^|[^A-Za-z0-9_.-])${RegExp.escape(id)}/'),
  };
  final warnings = <String>[];
  final checks = <String>[];
  final out = StringBuffer();
  void line([String text = '']) => out.writeln(text);

  // ---- File and header ----------------------------------------------------
  line('Buddy backup report');
  line('===================');
  line('File:       ${_name(file)} (${_bytes(await file.length())})');
  line(
    'Made:       ${header['created'] ?? 'unknown time'} by '
    '${header['app'] ?? 'unknown app'}, data version '
    '${header['exportVersion'] ?? '?'}, file format ${header['format'] ?? '?'}',
  );
  final flags = _map(header['sections']);
  line(
    'Sections:   providers ${_yesNo(flags['providers'])} · settings '
    '${_yesNo(flags['settings'])} · API keys ${_yesNo(flags['secrets'])}',
  );
  final history = _maps(header['entries']);
  final counts = <String, int>{};
  final textOnly = <String, int>{};
  var historyBytes = 0;
  for (final entry in history) {
    final kind = entry['kind'] as String? ?? '?';
    counts[kind] = (counts[kind] ?? 0) + 1;
    if (entry['textOnly'] == true) textOnly[kind] = (textOnly[kind] ?? 0) + 1;
    historyBytes += (entry['bytes'] as num?)?.toInt() ?? 0;
  }
  line(
    'History:    ${_count(counts['chat'], 'chat')}, '
    '${_count(counts['drawing'], 'drawing')}, '
    '${_count(counts['call'], 'call')}'
    '${textOnly.isEmpty ? '' : ' (${textOnly.values.fold(0, (a, b) => a + b)} text only)'}'
    ', ${_bytes(historyBytes)} (counted from the index, not decrypted)',
  );
  for (final kind in counts.keys.where(
    (k) => !const {'chat', 'drawing', 'call'}.contains(k),
  )) {
    line('            ${_count(counts[kind], kind)} of an unknown kind');
  }
  line(
    'Other:      ${_count(providers.length, 'provider')}, '
    '${_count(models.length, 'model')}, '
    '${_count(_maps(sections['tags']).length, 'tag')}, '
    '${_count(_maps(agents['agents']).length, 'agent')}, '
    '${_count(_maps(agents['skills']).length, 'skill')}, '
    '${_count(_list(sections['savedWords']).length, 'saved word')}, '
    '${_count(settings.length, 'setting')}, '
    '${_count(settingsFiles, 'settings image')}',
  );
  line('Encrypted:  ${_count(header['chunkCount'] as int?, 'chunk')}');
  final extra = header.keys.where((k) => !_knownHeaderFields.contains(k));
  for (final key in extra) {
    line('Header:     $key = ${_short(jsonEncode(header[key]))}');
  }
  final declared = header['secretCount'];
  line(
    'Secrets:    ${secrets.length} in the file '
    '(the header says $declared)',
  );
  if (declared != secrets.length) {
    warnings.add(
      'The header promises $declared secrets but the file holds '
      '${secrets.length}.',
    );
  } else {
    checks.add('The secret count in the header matches the file.');
  }

  // ---- Providers ----------------------------------------------------------
  line();
  if (flags['providers'] != true && providers.isEmpty) {
    line('Providers: this backup has no providers section.');
  } else {
    line('Providers (${providers.length})');
  }
  final keyless = <String>[];
  final emptyKey = <String>[];
  for (final p in providers) {
    final id = p['id'] as String;
    final name = p['name'] as String? ?? '';
    final ref = ConfigSecrets.providerKeyRef(id);
    final String key;
    if (id == kLocalProviderId) {
      key = 'not needed (on-device)';
    } else if (!secrets.containsKey(ref)) {
      key = 'NOT IN FILE';
      keyless.add(name);
    } else if (secrets[ref]!.isEmpty) {
      key = 'IN FILE BUT EMPTY';
      emptyKey.add(name);
    } else {
      key = 'yes';
    }
    line('- $name  [id $id]');
    line(
      '    ${p['kind']} · ${p['enabled'] == false ? 'disabled' : 'enabled'}'
      ' · ${_count(modelsByProvider[id], 'model')}'
      '${(p['baseUrl'] as String? ?? '').isEmpty ? '' : ' · ${p['baseUrl']}'}',
    );
    line('    API key in file: $key');
    final headers = _map(p['extraHeaders']);
    if (headers.isNotEmpty) {
      line(
        '    extra headers: ${[for (final h in headers.entries) _routingHeaders.contains(h.key.toLowerCase()) ? '${h.key}: ${h.value}' : '${h.key} (value hidden)'].join(', ')}',
      );
    }
  }
  if (keyless.isNotEmpty) {
    warnings.add(
      '${_count(keyless.length, 'provider')} without an API key in this file: '
      '${keyless.join(', ')}.',
    );
  }
  if (emptyKey.isNotEmpty) {
    warnings.add('Empty API key stored for: ${emptyKey.join(', ')}.');
  }
  final orphanModels = models
      .where((m) => !providerNames.containsKey(m['providerId']))
      .length;
  if (orphanModels > 0) {
    warnings.add(
      '${_count(orphanModels, 'model')} belong to a provider that is not in '
      'this file.',
    );
  } else if (models.isNotEmpty) {
    checks.add('Every model belongs to a provider in the file.');
  }

  // ---- Secrets ------------------------------------------------------------
  line();
  line('Secrets in the file (${secrets.length}), names only');
  final secretSettings = {for (final s in kSecretSettingKeys) s.key: s};
  final searchRef = RegExp(r'^search\.([^.]+)\.(\d+)$');
  for (final ref in secrets.keys.toList()..sort()) {
    final providerId = ConfigSecrets.providerIdFromKeyRef(ref);
    final search = searchRef.firstMatch(ref);
    final String what;
    if (providerId != null) {
      final name = providerNames[providerId];
      what = name == null
          ? 'API key of a provider NOT in this file'
          : 'API key of $name';
      if (name == null) {
        warnings.add('Secret $ref belongs to no provider in this file.');
      }
    } else if (search != null) {
      what =
          'web search key ${int.parse(search.group(2)!) + 1} for '
          '${SearchConfigRepo.engineLabel(search.group(1)!)}';
    } else if (secretSettings[ref] case final setting?) {
      what = 'setting: ${setting.description}';
    } else {
      what = 'unknown to this version of Buddy';
      warnings.add('Secret $ref is not one this version of Buddy uses.');
    }
    final empty = secrets[ref]!.isEmpty ? ' (EMPTY)' : '';
    line('- $ref  $what$empty');
  }

  // ---- Web search ---------------------------------------------------------
  final order = _list(websearch['engineOrder']).cast<String>();
  if (order.isNotEmpty) {
    line();
    line('Web search');
    final engines = _map(websearch['engines']);
    for (final engine in order) {
      final config = _map(engines[engine]);
      final keys = secrets.keys
          .where((ref) => searchRef.firstMatch(ref)?.group(1) == engine)
          .length;
      final url = config['baseUrl'] as String?;
      line(
        '- ${SearchConfigRepo.engineLabel(engine)} ($engine): '
        '${_count(keys, 'key')} in file'
        '${url == null ? '' : ' · address $url'}'
        ' · custom address ${config['overrideOn'] == true ? 'on' : 'off'}',
      );
    }
  }

  // ---- Settings that point at providers -----------------------------------
  final references = <String>[];
  for (final entry in settings.entries) {
    final value = entry.value;
    if (value is! String) continue;
    final reference = _referenceSetting.hasMatch(entry.key);
    // JSON values (image history, layouts) hold IDs of other things.
    if (!reference && (value.startsWith('[') || value.startsWith('{'))) {
      continue;
    }
    // `local` alone is also an engine name (`ocr.engine`), not a reference.
    final named = {
      for (final id in providerNames.keys)
        if (providerRefs[id]!.hasMatch(value) ||
            (value == id && id != kLocalProviderId))
          id,
    };
    if (named.isEmpty && !reference) continue;
    final String target;
    if (named.isNotEmpty) {
      final parts = [
        for (final id in named) 'provider ${providerNames[id]}',
        for (final model in modelNames.entries)
          if (named.contains(model.key.$1) &&
              value.contains('${model.key.$1}/${model.key.$2}'))
            'model ${model.value}',
      ];
      target = parts.join(', ');
    } else if (value.isEmpty) {
      target = 'not set';
    } else {
      target = 'NO PROVIDER IN THIS FILE';
      warnings.add('Setting ${entry.key} names no provider in this file.');
    }
    references.add('- ${entry.key} = ${_short(value)}  -> $target');
  }
  if (references.isNotEmpty) {
    line();
    line('Settings that point at a provider or model');
    references.forEach(line);
  }

  // ---- Checks -------------------------------------------------------------
  final leaked = settings.keys.where(secretSettings.containsKey).toList();
  if (leaked.isNotEmpty) {
    warnings.add(
      'Credential settings stored in plain text: ${leaked.join(', ')}.',
    );
  } else {
    checks.add('No credential setting is stored in plain text.');
  }
  line();
  line('Checks');
  for (final warning in warnings) {
    line('[!]  $warning');
  }
  for (final check in checks) {
    line('[ok] $check');
  }
  return out.toString();
}

List<Map<String, dynamic>> _maps(Object? value) => [
  for (final item in _list(value))
    if (item is Map) item.cast<String, dynamic>(),
];

List<Object?> _list(Object? value) => value is List ? value : const [];

Map<String, dynamic> _map(Object? value) =>
    value is Map ? value.cast<String, dynamic>() : const {};

String _name(File file) => file.uri.pathSegments.last;

String _yesNo(Object? value) => value == true ? 'yes' : 'no';

String _count(int? count, String noun) =>
    '${count ?? 0} $noun${(count ?? 0) == 1 ? '' : 's'}';

String _bytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

String _short(String text) =>
    text.length <= 120 ? text : '${text.substring(0, 117)}...';
