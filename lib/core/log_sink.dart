import 'log_sink_io.dart' as impl;

/// A file-log sink [AppLog] writes lines to: [LogSinkIo] in `log_sink_io.dart`
/// opens `<appSupport>/logs/buddy.log` for append.
abstract class LogSink {
  /// Opens the log file for append, or returns null on a filesystem error.
  /// Never throws.
  static Future<LogSink?> open(String appSupportPath) =>
      impl.openLogSink(appSupportPath);

  /// The OS name, used in the session-start banner line.
  String get operatingSystem;

  /// The opened file's path, for the "logging to ..." banner.
  String get path;

  void writeln(String line);

  Future<void> flush();
}
