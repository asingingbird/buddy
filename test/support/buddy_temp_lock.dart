import 'dart:io';

// A separate process is required: POSIX advisory locks are process-owned.
Future<void> main(List<String> arguments) async {
  final lock = await File(arguments.single).open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.exclusive);
    stdout.writeln('ready');
    await stdin.first;
  } finally {
    await lock.close();
  }
}
