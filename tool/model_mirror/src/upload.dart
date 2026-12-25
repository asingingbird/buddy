import 'dart:convert';
import 'dart:io';

import 'modelscope_cli.dart';
import 'prepare.dart';
import 'sources.dart';

/// Uploads the staged tree to one or more ModelScope sites.
///
/// Tokens are read from the environment by the caller and handed to the CLI
/// through the child process environment only. They are never logged, never
/// placed in argv, and never written to the receipt.
class Uploader {
  const Uploader({
    required this.sources,
    required this.cli,
    required this.staging,
  });

  final MirrorSources sources;
  final MsCli cli;
  final Directory staging;

  static const tokenEnvVar = 'MODELSCOPE_API_TOKEN';
  static const endpointEnvVar = 'MODELSCOPE_ENDPOINT';

  /// The site the pinned CLI (modelscope 1.35.4) talks to. It ignores
  /// [endpointEnvVar]: without a domain it looks for the repo on the CN site
  /// first, and since both sites hold `buddy-models`, an AI upload went to
  /// modelscope.cn (2026-11-21).
  static const domainEnvVar = 'MODELSCOPE_DOMAIN';

  /// Environment variable holding the token for [siteKey].
  static String tokenVarFor(String siteKey) =>
      'MODELSCOPE_${siteKey.toUpperCase()}_API_KEY';

  /// Publishes [manifest] to each site in [siteKeys].
  ///
  /// With [dryRun] the repository is neither created nor written to; the
  /// planned invocations are returned so they can be reviewed first.
  Future<List<String>> upload({
    required StagedManifest manifest,
    required List<String> siteKeys,
    required Map<String, String> tokens,
    bool dryRun = false,
    void Function(String message)? log,
  }) async {
    final planned = <String>[];
    for (final key in siteKeys) {
      final site = sources.site(key);
      final token = tokens[key];
      if (token == null || token.isEmpty) {
        throw StateError('missing ${tokenVarFor(key)} for site $key');
      }
      final env = {
        endpointEnvVar: site.endpoint,
        domainEnvVar: Uri.parse(site.endpoint).host,
        tokenEnvVar: token,
      };
      final repoId = site.repoId(sources.repo);

      // `create` spells its flag `--repo_type` (unlike `upload`) and always
      // succeeds for a repository that already exists (modelscope 1.35.4
      // calls `create_repo(exist_ok=True)`), so it has no `--exist-ok`.
      final create = [
        'create',
        repoId,
        '--repo_type',
        'model',
        '--visibility',
        'public',
      ];
      planned.add('$key: ${create.join(' ')}');
      log?.call('$key: ensuring $repoId exists');
      if (!dryRun) await cli.run(create, env: env);

      final dirs = _uploadDirs(manifest);
      for (var i = 0; i < dirs.length; i++) {
        final dir = dirs[i];
        final push = [
          'upload',
          repoId,
          '${staging.path}/$dir',
          dir,
          '--repo-type',
          'model',
        ];
        planned.add('$key: ${push.join(' ')}');
        log?.call(
          '$key: [${i + 1}/${dirs.length}] $dir '
          '(${_humanBytes(_bytesUnder(manifest, dir))})',
        );
        if (!dryRun) {
          _clearResumeCache(Directory('${staging.path}/$dir'));
          await cli.run(push, env: env);
        }
      }
    }
    return planned;
  }

  /// The CLI keeps a resume cache in each uploaded folder, keyed only by repo
  /// id. Both sites use the same id, so a cache written while uploading to
  /// one site would make the other skip every file as already committed.
  static void _clearResumeCache(Directory dir) {
    final cache = File('${dir.path}/.ms_upload_cache');
    if (cache.existsSync()) cache.deleteSync();
  }

  /// The directories to upload, deepest-common first, in stable order.
  static List<String> _uploadDirs(StagedManifest manifest) {
    final dirs = <String>{};
    for (final file in manifest.files) {
      final slash = file.repoPath.lastIndexOf('/');
      dirs.add(slash < 0 ? '.' : file.repoPath.substring(0, slash));
    }
    final sorted = dirs.toList()..sort();
    return sorted;
  }

  /// How much this directory holds, so the wait has a known size.
  static int _bytesUnder(StagedManifest manifest, String dir) {
    var total = 0;
    for (final file in manifest.files) {
      if (file.repoPath.startsWith('$dir/')) total += file.bytes;
    }
    return total;
  }

  /// A size a person can read at a glance.
  static String _humanBytes(int bytes) {
    const units = ['B', 'KB', 'MB', 'GB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final digits = value >= 100 || unit == 0 ? 0 : 1;
    return '${value.toStringAsFixed(digits)} ${units[unit]}';
  }
}

/// A record of what was published, written after a successful upload so the
/// runtime manifest can be generated from real remote state.
class UploadReceipt {
  const UploadReceipt({
    required this.repo,
    required this.sites,
    required this.files,
    required this.uploadedAt,
  });

  final String repo;
  final List<String> sites;
  final List<StagedFile> files;
  final DateTime uploadedAt;

  Map<String, Object?> toJson() => {
    'schemaVersion': 1,
    'repo': repo,
    'sites': sites,
    'uploadedAt': uploadedAt.toUtc().toIso8601String(),
    'files': [for (final f in files) f.toJson()],
  };

  Future<File> write(String path) => _writeJson(path, toJson());

  /// The receipt at [path] as JSON, read before a targeted upload so a
  /// missing or malformed one stops it before anything is sent.
  static Map<String, dynamic> read(String path) {
    final file = File(path);
    if (!file.existsSync()) throw StateError('no upload receipt: $path');
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic> ||
        decoded['files'] is! List ||
        decoded['targetedUploadAddenda'] is! List?) {
      throw StateError('malformed upload receipt: $path');
    }
    return decoded;
  }
}

/// One targeted upload (`upload --only`), recorded as an entry of the
/// receipt's `targetedUploadAddenda`. Only part of the mirror was published,
/// so the receipt's `files` (the last full upload) and the earlier entries
/// stay as they are.
class TargetedUploadAddendum {
  const TargetedUploadAddendum({
    required this.artifacts,
    required this.sites,
    required this.files,
    required this.uploadedAt,
  });

  /// The artifact ids that were uploaded.
  final List<String> artifacts;
  final List<String> sites;
  final List<StagedFile> files;
  final DateTime uploadedAt;

  Map<String, Object?> toJson() => {
    'date': uploadedAt.toIso8601String().substring(0, 10),
    'sites': sites,
    'note':
        'Uploaded only ${artifacts.join(', ')} with model_mirror.dart upload '
        '--only. The CLI returned for every folder; verify-remote with the '
        'same --only checks what the sites hold.',
    'files': [for (final f in files) f.toJson()],
  };

  /// [receipt] with this entry added after its existing addenda, and the
  /// rest of it as it was.
  Map<String, Object?> addTo(Map<String, dynamic> receipt) {
    final addenda = [
      ...(receipt['targetedUploadAddenda'] as List<dynamic>? ?? const []),
      toJson(),
    ];
    return {
      for (final entry in receipt.entries)
        if (entry.key != 'targetedUploadAddenda' && entry.key != 'files')
          entry.key: entry.value,
      'targetedUploadAddenda': addenda,
      'files': receipt['files'],
    };
  }

  /// Writes [receipt], read from [path] before the upload, back to [path]
  /// with this entry added.
  Future<File> write(String path, Map<String, dynamic> receipt) =>
      _writeJson(path, addTo(receipt));
}

Future<File> _writeJson(String path, Object json) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  const encoder = JsonEncoder.withIndent('  ');
  await file.writeAsString('${encoder.convert(json)}\n');
  return file;
}
