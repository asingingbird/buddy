import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'log_sink.dart';

/// A lightweight file logger for local debugging. In debug builds, desktop and
/// phones alike, it appends timestamped lines to
/// `<appSupport>/logs/buddy.log` (rotated —
/// see [LogSinkIo]) and also mirrors to the console via [debugPrint]. In
/// release/profile builds, ordinary logging is a no-op:
/// [_write] returns before formatting a timestamp, before calling
/// [debugPrint], and before touching the file sink. That matters for more
/// than performance — [debugPrint] itself still prints in a release build
/// (it is not compiled out), so a shipped binary that called it unconditionally
/// would put whatever a caller interpolated (a transcript, a raw provider
/// error, a file path) into the OS-visible console/log of every user's
/// device. Gating on [kDebugMode] removes that leak at the source rather than
/// asking every call site to self-censor.
///
/// Support requests contain no diagnostic timeline or developer messages.
///
/// Usage:
///   await AppLog.init();          // in main(), before runApp
///   AppLog.log('draw', 'message');
///   AppLog.warn('draw', 'degraded');
///   AppLog.error('draw', 'failed', error, stackTrace);
///
/// For a call site where BUILDING the message is not free — joining a
/// collection, dumping a raw buffer, formatting a per-chunk stream event —
/// use [logLazy] / [warnLazy] / [errorLazy] instead: the closure runs only
/// when logging is actually active, so a release build pays nothing for an
/// argument it was always going to discard.
class AppLog {
  AppLog._();

  static LogSink? _sink;
  static bool _initialized = false;

  /// Forces [AppLog] to behave as though this were a release build — every
  /// ordinary log call becomes a no-op, INCLUDING never invoking a `…Lazy`
  /// closure — without needing an actual release compile.
  ///
  /// [kDebugMode] is a compile-time constant, so a normal `flutter test` run
  /// cannot observe release behaviour any other way. Always paired with
  /// [debugResetReleaseSimulation] via `addTearDown`.
  @visibleForTesting
  static bool debugSimulateRelease = false;

  /// Drops [debugSimulateRelease], restoring normal debug-mode logging.
  @visibleForTesting
  static void debugResetReleaseSimulation() => debugSimulateRelease = false;

  /// Whether ordinary logging is active right now: a real debug build, and
  /// not currently pretending to be release for a test.
  static bool get _loggingActive => kDebugMode && !debugSimulateRelease;

  /// Whether ordinary logging is on: a debug build, not one a test is
  /// simulating as release. Settings → About lists the debug log only then.
  static bool get active => _loggingActive;

  /// Whether file logging is active (debug + a writable filesystem).
  static bool get enabled => _sink != null;

  /// The active log file path, or null when file logging is off.
  static String? get filePath => debugFilePath ?? _sink?.path;

  /// Stands in for [filePath] in a test, which opens no log file; null
  /// restores the real one.
  @visibleForTesting
  static String? debugFilePath;

  /// Opens the log file for append. Safe to call once from main(); a no-op in
  /// release or if already initialized. Never throws — logging must not take
  /// down the app.
  static Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    if (!_loggingActive) return;
    try {
      final base = await getApplicationSupportDirectory();
      final sink = await LogSink.open(base.path);
      if (sink == null) return; // filesystem unavailable — console-only
      _sink = sink;
      sink.writeln(
        '\n=== session start ${DateTime.now().toIso8601String()} '
        '(${sink.operatingSystem}) ===',
      );
      // Surface where logs go so it's discoverable during debugging.
      debugPrint('[buddy] logging to ${sink.path}');
    } catch (e) {
      // Filesystem unavailable — degrade to console-only.
      _sink = null;
      debugPrint('[buddy] file logging disabled: $e');
    }
  }

  static void log(String tag, String message) => _write(tag, message);

  /// A problem worth recording that isn't a failure. Renders in the file/console
  /// exactly as the `WARN …` lines already did, so the log format is unchanged.
  static void warn(String tag, String message) => _write(tag, 'WARN $message');

  static void error(
    String tag,
    String message, [
    Object? error,
    StackTrace? stack,
  ]) {
    if (!_loggingActive) return;
    final buf = StringBuffer(message);
    if (error != null) buf.write(' | error: $error');
    _write(tag, 'ERROR $buf');
    if (stack != null) {
      try {
        _sink?.writeln(stack.toString());
      } catch (_) {
        // ignore
      }
    }
  }

  /// [log], but [message] is built only if logging is active.
  ///
  /// Use this at a call site where formatting the argument does real work —
  /// `list.map(...).join(...)`, dumping a raw stream buffer, encoding a
  /// per-chunk debug summary — so a release build (or a test simulating one)
  /// never pays for a string nobody will read.
  static void logLazy(String tag, String Function() message) {
    if (!_loggingActive) return;
    _write(tag, message());
  }

  /// [warn], but [message] is built only if logging is active.
  static void warnLazy(String tag, String Function() message) {
    if (!_loggingActive) return;
    _write(tag, 'WARN ${message()}');
  }

  /// [error], but [message] is built only if logging is active.
  static void errorLazy(
    String tag,
    String Function() message, [
    Object? error,
    StackTrace? stack,
  ]) {
    if (!_loggingActive) return;
    AppLog.error(tag, message(), error, stack);
  }

  /// The one place ordinary developer logs are emitted.
  ///
  /// A no-op in release (or a test simulating release, via
  /// [debugSimulateRelease]): returning before formatting the timestamp line
  /// or calling [debugPrint] is what makes [log]/[warn]/[error] cost nothing
  /// in the build that ships, not merely "cheap".
  static void _write(String tag, String message) {
    if (!_loggingActive) return;
    final line = '${DateTime.now().toIso8601String()} [$tag] $message';
    debugPrint('[buddy] $line');
    try {
      _sink?.writeln(line);
    } catch (_) {
      // ignore write failures
    }
  }

  /// Flushes buffered lines to disk (best-effort).
  static Future<void> flush() async {
    try {
      await _sink?.flush();
    } catch (_) {
      // ignore
    }
  }
}
