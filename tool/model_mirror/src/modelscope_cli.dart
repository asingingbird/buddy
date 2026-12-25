import 'dart:io';

/// One recorded invocation of the ModelScope CLI.
class MsCall {
  const MsCall({required this.argv, required this.env});

  final List<String> argv;
  final Map<String, String> env;
}

/// Runs the ModelScope CLI. Injectable so upload logic is testable without a
/// network, an account, or a real token.
abstract class MsCli {
  Future<void> run(List<String> argv, {required Map<String, String> env});
}

/// Runs the published CLI through `uvx`, so nothing is installed into the
/// developer's global Python environment.
///
/// The site token is passed ONLY through the child process environment — never
/// as an argument, which would expose it in `ps` output.
class UvxMsCli implements MsCli {
  const UvxMsCli({this.executable = 'uvx'});

  final String executable;

  @override
  Future<void> run(
    List<String> argv, {
    required Map<String, String> env,
  }) async {
    // Inherit this process's stdio rather than capturing it: the CLI draws a
    // progress bar per file, and a multi-GB upload that prints nothing for
    // twenty minutes is indistinguishable from one that has hung.
    final process = await Process.start(
      executable,
      ['--from', 'modelscope==1.35.4', 'modelscope', ...argv],
      environment: {...Platform.environment, ...env},
      mode: ProcessStartMode.inheritStdio,
    );
    final exitCode = await process.exitCode;
    if (exitCode != 0) {
      throw StateError('modelscope ${argv.first} failed ($exitCode)');
    }
  }
}

/// Records invocations instead of running them.
class RecordingMsCli implements MsCli {
  final List<MsCall> calls = [];

  @override
  Future<void> run(
    List<String> argv, {
    required Map<String, String> env,
  }) async {
    calls.add(MsCall(argv: List.unmodifiable(argv), env: Map.of(env)));
  }
}
