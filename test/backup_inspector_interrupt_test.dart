import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Ctrl+C at the inspector prompt restores terminal echo', () async {
    final result = await Process.run('python3', [
      '-c',
      r'''
import json, os, pty, select, signal, tempfile, termios, time
with tempfile.TemporaryDirectory(prefix='inspector-interrupt-') as root:
    fixture = os.path.join(root, 'fixture.bbk')
    with open(fixture, 'wb') as f:
        f.write(b'fixture')
    pid, terminal = pty.fork()
    if pid == 0:
        os.execvp('dart', ['dart', 'run', 'tool/dev/inspect_backup.dart', fixture])
    try:
        output = b''
        deadline = time.monotonic() + 20
        while b'Backup passphrase (not shown):' not in output and time.monotonic() < deadline:
            if select.select([terminal], [], [], .05)[0]:
                output += os.read(terminal, 8192)
        assert b'Backup passphrase (not shown):' in output, output
        deadline = time.monotonic() + 5
        while termios.tcgetattr(terminal)[3] & termios.ECHO and time.monotonic() < deadline:
            time.sleep(.01)
        hidden = not bool(termios.tcgetattr(terminal)[3] & termios.ECHO)
        os.write(terminal, b'\x03')
        deadline = time.monotonic() + 5
        status = None
        while time.monotonic() < deadline:
            ended, value = os.waitpid(pid, os.WNOHANG)
            if ended:
                status = value
                break
            time.sleep(.01)
        assert status is not None, 'inspector did not exit after Ctrl+C'
        restored = bool(termios.tcgetattr(terminal)[3] & termios.ECHO)
        print(json.dumps({'hidden': hidden, 'restored': restored, 'exit': os.waitstatus_to_exitcode(status)}))
    finally:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        os.close(terminal)
''',
    ], workingDirectory: Directory.current.path);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final state = jsonDecode(result.stdout as String) as Map<String, dynamic>;
    expect(state['hidden'], isTrue);
    expect(state['restored'], isTrue);
    expect(state['exit'], 130);
  }, skip: Platform.isWindows ? 'POSIX terminal regression' : false);
}
