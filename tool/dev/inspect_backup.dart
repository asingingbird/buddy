// Reports what a Buddy backup (.bbk) holds: providers, which of them have an
// API key in the file, web search keys, settings that point at a model, and
// consistency checks. Never prints a key value or the passphrase.
//
// Usage, from the repository root:
//   dart run tool/dev/inspect_backup.dart <file.bbk> [--out report.txt]
//
// Asks for the passphrase without echoing it, then runs
// tool/dev/inspect_backup_report.dart under `flutter test`, which opens the
// file with Buddy's own reader. See tool/dev/README.md.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Read by tool/dev/inspect_backup_report.dart, which keeps its own copy.
const _fileVar = 'BUDDY_INSPECT_FILE';
const _passphraseVar = 'BUDDY_INSPECT_PASSPHRASE';
const _reportVar = 'BUDDY_INSPECT_REPORT';

const _usage =
    'Usage: dart run tool/dev/inspect_backup.dart <file.bbk> '
    '[--out report.txt]';

Future<void> main(List<String> args) async {
  exitCode = await _run(args);
}

Future<int> _run(List<String> args) async {
  String? path;
  String? out;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--out' && i + 1 < args.length) {
      out = args[++i];
    } else if (args[i].startsWith('-') || path != null) {
      stderr.writeln(_usage);
      return 64;
    } else {
      path = args[i];
    }
  }
  if (path == null) {
    stderr.writeln(_usage);
    return 64;
  }
  final backup = File(path).absolute;
  if (!backup.existsSync()) {
    stderr.writeln('No such file: ${backup.path}');
    return 66;
  }
  final passphrase = await _askPassphrase();
  if (passphrase == null || passphrase.isEmpty) {
    stderr.writeln('No passphrase given.');
    return 64;
  }

  final root = File.fromUri(Platform.script).parent.parent.parent;
  final temp = Directory.systemTemp.createTempSync('buddy-inspect-');
  try {
    final report = File('${temp.path}${Platform.pathSeparator}report.txt');
    stdout.writeln(
      'Reading the backup; checking the passphrase takes a while...',
    );
    final result = await Process.run(
      'flutter',
      ['test', '--no-pub', 'tool/dev/inspect_backup_report.dart'],
      workingDirectory: root.path,
      environment: {
        _fileVar: backup.path,
        _passphraseVar: passphrase,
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
    stdout
      ..writeln()
      ..write(text);
    if (out != null) {
      File(out).writeAsStringSync(text);
      stdout.writeln('\nSaved to $out');
    }
    return text.startsWith('ERROR:') ? 1 : 0;
  } finally {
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
    // Listening before echo goes off: a Ctrl+C the moment echo is off finds
    // the handler, rather than ending the tool with echo still off (IMP-15).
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
