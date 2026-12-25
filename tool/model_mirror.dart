// Buddy model mirror tool.
//
// Publishes byte-identical copies of every local model Buddy downloads to the
// two independent ModelScope sites, so a model stays installable when one site
// (or the original upstream) is slow or gone.
//
//   dart run tool/model_mirror.dart prepare
//   dart run tool/model_mirror.dart upload --dry-run
//   dart run tool/model_mirror.dart upload
//
// Adding or updating a model means editing tool/model_mirror/sources.json and
// running the same three commands again, each with `--only <artifact id>` to
// stage and publish just that artifact; a model a script converts is prepared
// with `--from <folder>`, the script's output. Tokens come from the environment:
//
//   MODELSCOPE_CN_API_KEY   for modelscope.cn
//   MODELSCOPE_AI_API_KEY   for www.modelscope.ai
//
// They are handed to the CLI through its environment only — never logged,
// never in argv, never written to the receipt.
import 'dart:io';

import 'model_mirror/src/fetcher.dart';
import 'model_mirror/src/generate_runtime.dart';
import 'model_mirror/src/modelscope_cli.dart';
import 'model_mirror/src/prepare.dart';
import 'model_mirror/src/remote_verify.dart';
import 'model_mirror/src/revision_lookup.dart';
import 'model_mirror/src/sources.dart';
import 'model_mirror/src/staged_manifest.dart';
import 'model_mirror/src/upload.dart';

const _stagingDir = 'tool/model_mirror/staging';
const _receiptPath = 'tool/model_mirror/upload-receipt.json';

Future<void> main(List<String> args) async {
  exitCode = await _run(args);
}

Future<int> _run(List<String> args) async {
  if (args.isEmpty) {
    _usage();
    return 64;
  }
  final command = args.first;
  final flags = args.skip(1).toList();

  try {
    return switch (command) {
      'prepare' => await _prepare(flags),
      'upload' => await _upload(flags),
      'verify-remote' => await _verifyRemote(flags),
      'generate-runtime' => await _generateRuntime(flags),
      'help' || '--help' || '-h' => _usage(),
      _ => _unknown(command),
    };
  } on Object catch (error) {
    stderr.writeln('model_mirror: $error');
    return 1;
  }
}

Future<int> _prepare(List<String> flags) async {
  final sources = MirrorSources.load();
  final staging = Directory(_stagingDir);
  final manifest = await prepareAll(
    sources: sources,
    staging: staging,
    fetcher: HttpFetcher(),
    only: _onlyFrom(flags),
    convertedFrom: _fromFolder(flags),
    log: stdout.writeln,
  );
  final file = await manifest.write(staging);
  stdout.writeln('staged ${manifest.files.length} files -> ${file.path}');
  return 0;
}

Future<int> _upload(List<String> flags) async {
  final sources = MirrorSources.load();
  final staging = Directory(_stagingDir);
  final manifestFile = File('${staging.path}/manifest.json');
  if (!manifestFile.existsSync()) {
    stderr.writeln('run "prepare" first: no ${manifestFile.path}');
    return 1;
  }

  final dryRun = flags.contains('--dry-run');
  final siteKeys = _sitesFrom(flags, sources);
  final tokens = <String, String>{};
  for (final key in siteKeys) {
    final value = Platform.environment[Uploader.tokenVarFor(key)];
    if (value == null || value.isEmpty) {
      if (!dryRun) {
        stderr.writeln('missing ${Uploader.tokenVarFor(key)}');
        return 1;
      }
      tokens[key] = 'dry-run';
    } else {
      tokens[key] = value;
    }
  }

  // `prepare` already hashed every byte and recorded it; re-hashing 13 GB
  // here would stall the command before it sent anything.
  final only = _onlyFrom(flags);
  final manifest = selectStaged(
    manifest: readStagedManifest(staging),
    sources: sources,
    ids: only,
  );
  // A targeted upload adds to the receipt, so it is read before anything is
  // sent: a missing or malformed one stops the upload, not its record.
  final recorded = only.isEmpty || dryRun
      ? null
      : UploadReceipt.read(_receiptPath);
  stdout.writeln('publishing ${manifest.files.length} staged files');

  final uploader = Uploader(
    sources: sources,
    cli: UvxMsCli(),
    staging: staging,
  );
  final planned = await uploader.upload(
    manifest: manifest,
    siteKeys: siteKeys,
    tokens: tokens,
    dryRun: dryRun,
    log: stdout.writeln,
  );

  if (dryRun) {
    // The planned CLI argv, which never holds a token.
    for (final command in planned) {
      stdout.writeln('  $command');
    }
    stdout.writeln('planned ${planned.length} commands (nothing sent)');
    return 0;
  }

  if (recorded != null) {
    final file = await TargetedUploadAddendum(
      artifacts: manifest.only,
      sites: siteKeys,
      files: manifest.files,
      uploadedAt: DateTime.now(),
    ).write(_receiptPath, recorded);
    stdout.writeln(
      'uploaded ${manifest.only.join(', ')} to ${siteKeys.join(', ')} '
      '-> ${file.path} (targetedUploadAddenda)',
    );
    return 0;
  }

  // Everything just published, so it replaces the whole receipt, including
  // any targetedUploadAddenda recorded since the last full upload.
  final receipt = UploadReceipt(
    repo: sources.repo,
    sites: siteKeys,
    files: manifest.files,
    uploadedAt: DateTime.now(),
  );
  final file = await receipt.write(_receiptPath);
  stdout.writeln('uploaded to ${siteKeys.join(', ')} -> ${file.path}');
  return 0;
}

Future<int> _verifyRemote(List<String> flags) async {
  final sources = MirrorSources.load();
  final staging = Directory(_stagingDir);
  if (!File('${staging.path}/manifest.json').existsSync()) {
    stderr.writeln('run "prepare" first: no ${staging.path}/manifest.json');
    return 1;
  }

  final manifest = selectStaged(
    manifest: readStagedManifest(staging),
    sources: sources,
    ids: _onlyFrom(flags),
  );
  final mismatches = await verifyRemote(
    sources: sources,
    manifest: manifest,
    listing: HttpRemoteListing(),
    siteKeys: _sitesFrom(flags, sources),
    log: stdout.writeln,
  );

  var failed = false;
  for (final entry in mismatches.entries) {
    if (entry.value.isEmpty) {
      stdout.writeln('${entry.key}: all ${manifest.files.length} files match');
      continue;
    }
    failed = true;
    stderr.writeln('${entry.key}: ${entry.value.length} mismatched');
    for (final mismatch in entry.value) {
      stderr.writeln('  $mismatch');
    }
  }
  return failed ? 1 : 0;
}

Future<int> _generateRuntime(List<String> flags) async {
  final sources = MirrorSources.load();
  final staged = readStagedFacts(Directory(_stagingDir));

  // Each site is asked for its own commit: they are independent repositories
  // that received separate uploads, so their SHAs differ and one shared value
  // would 404 on at least one of them.
  final revisions = flags.contains('--pin')
      ? await resolveRevisions(
          sources: sources,
          lookup: HttpRevisionLookup(),
          fallback: defaultRevision,
          log: stdout.writeln,
        )
      : <String, String>{};

  final code = generateRuntimeManifest(
    sources: sources,
    staged: staged,
    revisions: revisions,
  );
  final file = File(runtimeManifestPath);
  await file.parent.create(recursive: true);
  await file.writeAsString(code);
  stdout.writeln(
    revisions.isEmpty
        ? 'wrote ${file.path} (tracking $defaultRevision)'
        : 'wrote ${file.path}',
  );
  return 0;
}

List<String> _sitesFrom(List<String> flags, MirrorSources sources) {
  final all = [for (final s in sources.sites) s.key];
  final only = [
    for (final key in all)
      if (flags.contains('--$key-only')) key,
  ];
  return only.isEmpty ? all : only;
}

/// The artifact ids given with `--only <id>`, which may repeat.
List<String> _onlyFrom(List<String> flags) {
  final ids = <String>[];
  for (var i = 0; i < flags.length; i++) {
    if (flags[i] != '--only') continue;
    if (i + 1 == flags.length || flags[i + 1].startsWith('--')) {
      throw const FormatException('--only needs an artifact id');
    }
    ids.add(flags[++i]);
  }
  return ids;
}

/// The folder given with `--from <folder>`, where `prepare` takes converted
/// files from.
String? _fromFolder(List<String> flags) {
  final at = flags.indexOf('--from');
  if (at < 0) return null;
  if (at + 1 == flags.length || flags[at + 1].startsWith('--')) {
    throw const FormatException('--from needs a folder');
  }
  return flags[at + 1];
}

int _unknown(String command) {
  stderr.writeln('model_mirror: unknown command "$command"');
  _usage();
  return 64;
}

int _usage() {
  stdout.writeln('''
Usage: dart run tool/model_mirror.dart <command> [flags]

Commands:
  prepare           Download or copy every artifact, verify it, write manifest.json
  upload            Publish the staged tree to ModelScope (both sites by default)
  verify-remote     Check that each site really holds the staged bytes
  generate-runtime  Write the app's mirror manifest from the staged tree

Flags:
  --only <id>        prepare, upload and verify-remote act on this artifact
                     alone (repeatable); upload then adds to the receipt's
                     targetedUploadAddenda instead of replacing the receipt
  --dry-run          Print what upload would run, without sending anything
  --from <folder>    prepare takes converted files (origin "converted") from
                     the folder their conversion script wrote
  --cn-only          Only act on modelscope.cn
  --ai-only          Only act on www.modelscope.ai
  --pin              Pin generated URLs to each site's current commit, so a
                     later push cannot change the bytes a digest was taken from
''');
  return 0;
}
