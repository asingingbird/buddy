// Makes a made-up Buddy library for device checks that need a big one: a data
// folder (DC-160/161, Linux) or a big .bbk backup (DC-050, an iPhone import
// and export). Same seed, same library. Never touches Buddy's real data.
//
// Usage, from the repository root:
//   dart run tool/dev/make_library.dart library <empty-folder> --size-mib N [--seed S] [--chats N]
//   dart run tool/dev/make_library.dart backup <new-file.bbk> --size-mib N [--seed S] [--chats N]
//
// `backup` takes the passphrase from BUDDY_LIBRARY_PASSPHRASE, or asks for it
// without echo. Runs tool/dev/make_library_run.dart under `flutter test`,
// which writes through Buddy's own code. See tool/dev/README.md.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'make_library_safety.dart';

// Read by tool/dev/make_library_run.dart, which keeps its own copy.
const _modeVar = 'BUDDY_LIBRARY_MODE';
const _pathVar = 'BUDDY_LIBRARY_PATH';
const _sizeVar = 'BUDDY_LIBRARY_SIZE_MIB';
const _seedVar = 'BUDDY_LIBRARY_SEED';
const _chatsVar = 'BUDDY_LIBRARY_CHATS';
const _passphraseVar = 'BUDDY_LIBRARY_PASSPHRASE';
const _reportVar = 'BUDDY_LIBRARY_REPORT';

const _usage = '''
Usage: dart run tool/dev/make_library.dart <mode> <path> --size-mib N [--seed S] [--chats N]

  library <folder>   write a library into <folder>/io.github.asingingbird.buddy; the folder
                     must be empty or missing. To use it, quit Buddy (while it
                     runs, a new launch only brings it forward, on its own
                     library), then start it with XDG_DATA_HOME=<folder> and
                     XDG_CACHE_HOME=<another empty folder>.
  backup <file.bbk>  write a backup of such a library; the file must not exist.
                     The passphrase is read from BUDDY_LIBRARY_PASSPHRASE or
                     asked for.

  --size-mib N       the size of the data folder, or of the library the backup
                     is made from (about N MiB; needs about that much free
                     disk, twice for a backup)
  --seed S           the same seed gives the same library (default 1)
  --chats N          how many chats (default: one per 8 MiB, at least 2). A
                     backup cuts each chat into chunks of at most 256 MiB, so
                     a chunk-splitting check wants few, big chats: 2.

Refuses Buddy's real data folders and any path inside them. Do not set
XDG_DATA_HOME when running it.''';

Future<void> main(List<String> args) async {
  exitCode = await _run(args, Platform.environment);
}

/// The command line's meaning, or the message to refuse it with.
({String mode, String path, int size, int seed, int? chats})? parseArgs(
  List<String> args,
  void Function(String) fail,
) {
  String? mode;
  String? path;
  int? size;
  var seed = 1;
  int? chats;
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a == '--size-mib' && i + 1 < args.length) {
      size = int.tryParse(args[++i]);
    } else if (a == '--seed' && i + 1 < args.length) {
      final value = int.tryParse(args[++i]);
      if (value == null) {
        fail('--seed takes a whole number.');
        return null;
      }
      seed = value;
    } else if (a == '--chats' && i + 1 < args.length) {
      chats = int.tryParse(args[++i]);
      if (chats == null || chats < 1) {
        fail('--chats takes a whole number of at least 1.');
        return null;
      }
    } else if (a.startsWith('-')) {
      fail('Unknown option $a.');
      return null;
    } else if (mode == null) {
      mode = a;
    } else if (path == null) {
      path = a;
    } else {
      fail('Too many arguments.');
      return null;
    }
  }
  if (mode != 'library' && mode != 'backup') {
    fail('The mode is library or backup.');
    return null;
  }
  if (path == null) {
    fail('Give the ${mode == 'library' ? 'folder' : 'backup file'}.');
    return null;
  }
  if (size == null || size < 1) {
    fail('--size-mib N is needed, a whole number of at least 1.');
    return null;
  }
  return (mode: mode!, path: path, size: size, seed: seed, chats: chats);
}

Future<int> _run(List<String> args, Map<String, String> env) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(_usage);
    return 0;
  }
  var failed = false;
  final parsed = parseArgs(args, (message) {
    failed = true;
    stderr
      ..writeln(message)
      ..writeln(_usage);
  });
  if (failed || parsed == null) return 64;
  final home = homeFolder(env);
  if (home == null) {
    stderr.writeln('No HOME in the environment.');
    return 64;
  }
  final refusal = parsed.mode == 'library'
      ? refuseDataFolder(parsed.path, home: home, env: env)
      : refuseBackupFile(parsed.path, home: home, env: env);
  if (refusal != null) {
    stderr.writeln(refusal);
    return 2;
  }
  String? passphrase;
  if (parsed.mode == 'backup') {
    passphrase = env[_passphraseVar];
    if (passphrase == null || passphrase.isEmpty) {
      passphrase = await _askPassphrase();
    }
    if (passphrase == null || passphrase.isEmpty) {
      stderr.writeln('No passphrase given.');
      return 64;
    }
  }

  final root = File.fromUri(Platform.script).parent.parent.parent;
  final temp = Directory.systemTemp.createTempSync('buddy-library-report-');
  try {
    final report = File('${temp.path}${Platform.pathSeparator}report.txt');
    stdout.writeln('Writing the library; this takes a while for a big one...');
    final result = await Process.run(
      'flutter',
      ['test', '--no-pub', 'tool/dev/make_library_run.dart'],
      workingDirectory: root.path,
      environment: {
        _modeVar: parsed.mode,
        _pathVar: File(parsed.path).absolute.path,
        _sizeVar: '${parsed.size}',
        _seedVar: '${parsed.seed}',
        _chatsVar: '${parsed.chats ?? ''}',
        _passphraseVar: ?passphrase,
        _reportVar: report.path,
      },
      runInShell: true,
    );
    if (!report.existsSync()) {
      stderr
        ..writeln('The report was not written. flutter test said:')
        ..write(result.stdout)
        ..write(result.stderr);
      return 1;
    }
    final text = report.readAsStringSync();
    stdout.write(text);
    return text.startsWith('ERROR:') ? 1 : 0;
  } finally {
    // The report folder this run made.
    temp.deleteSync(recursive: true);
  }
}

/// Reads the passphrase from the terminal without echoing it, or the first
/// line of piped input.
Future<String?> _askPassphrase() async {
  final terminal = stdin.hasTerminal;
  final echo = terminal ? stdin.echoMode : null;
  StreamSubscription<ProcessSignal>? interrupted;
  if (terminal) {
    if (!Platform.isWindows) {
      interrupted = ProcessSignal.sigint.watch().listen((_) {
        stdin.echoMode = echo!;
        stdout.writeln();
        exit(130);
      });
    }
    stdout.write('Backup passphrase (not shown): ');
    stdin.echoMode = false;
  }
  try {
    return await stdin
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first;
  } on StateError {
    return null;
  } finally {
    if (terminal) {
      stdin.echoMode = echo!;
      stdout.writeln();
    }
    await interrupted?.cancel();
  }
}
