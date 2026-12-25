import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import 'log_sink.dart';

/// Native implementation of [LogSink]: appends to a real file via a
/// synchronous [RandomAccessFile] handle, and ROTATES it once it grows past
/// [maxBytes].
///
/// [AppLog] appends for as long as the app runs in debug mode, so an
/// unrotated file grows without bound over a long session. Rotation keeps
/// exactly one backup (`buddy.log.1`, overwritten each time this file is
/// rotated), so total disk usage for the pair is bounded at roughly
/// 2 × [maxBytes] no matter how long the app has been logging.
///
/// SYNCHRONOUS ON PURPOSE. [LogSink.writeln] is called fire-and-forget from
/// [AppLog], with no `await` at the call site — an async rotation
/// (flush/close/rename/reopen spread across event-loop turns) would let a
/// [writeln] that happens to land mid-rotation write to a handle that is
/// being closed out from under it. A synchronous rotation closes the old
/// handle and opens the new one within a single call, so there is no window
/// where a concurrent write can observe a half-rotated state.
class LogSinkIo implements LogSink {
  LogSinkIo._(this._file, this._raf, this._bytesWritten);

  /// One file's cap before it rotates. 2 MB comfortably holds a long debug
  /// session (a line is well under 200 bytes, so this is 10k+ lines) while
  /// keeping "attach your log file" a reasonable ask.
  ///
  /// Mutable and [visibleForTesting] so a rotation test can shrink this to a
  /// handful of bytes instead of writing 2 MB to prove the same behaviour.
  @visibleForTesting
  static int maxBytes = 2 * 1024 * 1024;

  final File _file;
  RandomAccessFile _raf;
  int _bytesWritten;

  @override
  String get path => _file.path;

  @override
  String get operatingSystem => Platform.operatingSystem;

  @override
  void writeln(String line) {
    final bytes = utf8.encode('$line\n');
    try {
      _raf.writeFromSync(bytes);
    } catch (_) {
      // Logging must not take the app down; a dropped line is acceptable.
      return;
    }
    _bytesWritten += bytes.length;
    if (_bytesWritten > maxBytes) _rotate();
  }

  @override
  Future<void> flush() async {
    try {
      await _raf.flush();
    } catch (_) {
      // ignore
    }
  }

  /// Closes the current handle, moves the file to `<path>.1` (replacing any
  /// previous backup), and opens a fresh handle for append — all
  /// synchronously, so no other [writeln] call can interleave mid-rotation.
  ///
  /// Best-effort: a failure here is swallowed (worst case the file grows
  /// past the cap once, or a write is lost) rather than propagated, because a
  /// debug convenience log must never be the reason the app crashes.
  void _rotate() {
    try {
      _raf.flushSync();
      _raf.closeSync();
      final backup = File('${_file.path}.1');
      if (backup.existsSync()) backup.deleteSync();
      if (_file.existsSync()) _file.renameSync(backup.path);
      _raf = _file.openSync(mode: FileMode.append);
      _bytesWritten = 0;
    } catch (_) {
      // Try to leave a working handle even if the rotation itself failed
      // partway, so subsequent writes don't throw on every call.
      try {
        _raf = _file.openSync(mode: FileMode.append);
      } catch (_) {
        // ignore — writeln's own try/catch absorbs any resulting failure.
      }
    }
  }
}

/// Opens `<appSupportPath>/logs/buddy.log` for append. Returns null (rather
/// than throwing) if the filesystem is unavailable, so a caller can degrade to
/// console-only logging.
Future<LogSink?> openLogSink(String appSupportPath) async {
  try {
    final dir = Directory(p.join(appSupportPath, 'logs'));
    if (!await dir.exists()) await dir.create(recursive: true);
    final file = File(p.join(dir.path, 'buddy.log'));
    // A file that ALREADY exceeds the cap (e.g. the cap was lowered, or a
    // previous session crashed mid-rotation) carries its real size in, so the
    // very next [writeln] rotates it rather than letting it grow further —
    // [AppLog.init] writes a "session start" banner immediately after
    // opening, so in practice this fires at the start of the new session.
    final existingSize = await file.exists() ? await file.length() : 0;
    final raf = await file.open(mode: FileMode.append);
    return LogSinkIo._(file, raf, existingSize);
  } catch (_) {
    return null;
  }
}
