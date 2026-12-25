import 'package:buddy/core/log.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Records whether the logger asked where the app's support folder is, and
/// never gives one: a release build must not look for a place to log.
class _NoSupportFolder extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  var asked = false;
  @override
  Future<String?> getApplicationSupportPath() async {
    asked = true;
    throw StateError('a release build must not look for a log folder');
  }
}

/// Buddy release should suppress ordinary [AppLog] output entirely — not just
/// skip the file, but never call [debugPrint] and never build the message
/// string in the first place. [debugPrint] itself still prints in a release
/// binary (Flutter does not compile it out), so a call site that always
/// formats and hands over its argument would put whatever it interpolated —
/// a transcript, a raw provider error, a file path — into the OS-visible
/// console of every user's device.
///
/// [kDebugMode] is a compile-time constant, so `flutter test` (a debug/VM
/// compile) cannot observe real release behaviour directly. [AppLog]
/// exposes [AppLog.debugSimulateRelease] for exactly this — the same pattern
/// `PlatformCapabilities.debugRunAs` already uses to let a test pretend to be
/// a build it isn't actually compiled as.
void main() {
  late DebugPrintCallback originalDebugPrint;
  late List<String> printed;

  setUp(() {
    originalDebugPrint = debugPrint;
    printed = <String>[];
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) printed.add(message);
    };
    AppLog.debugSimulateRelease = true;
  });

  tearDown(() {
    debugPrint = originalDebugPrint;
    AppLog.debugResetReleaseSimulation();
  });

  group('in a simulated release build', () {
    test('log() never reaches debugPrint', () {
      AppLog.log('draw', 'generation started');
      expect(printed, isEmpty);
    });

    test('warn() never reaches debugPrint', () {
      AppLog.warn('stt', 'falling back to cloud');
      expect(printed, isEmpty);
    });

    test(
      'error() never reaches debugPrint, even with an error and a stack',
      () {
        AppLog.error(
          'llm',
          'chat failed',
          StateError('boom'),
          StackTrace.current,
        );
        expect(printed, isEmpty);
      },
    );

    test('logLazy() never evaluates its closure', () {
      var evaluated = false;
      AppLog.logLazy('call', () {
        evaluated = true;
        return 'expensive to build';
      });
      expect(
        evaluated,
        isFalse,
        reason:
            'a release build must not pay to '
            'build a message nobody will read',
      );
      expect(printed, isEmpty);
    });

    test('warnLazy() never evaluates its closure', () {
      var evaluated = false;
      AppLog.warnLazy('call', () {
        evaluated = true;
        return 'expensive to build';
      });
      expect(evaluated, isFalse);
      expect(printed, isEmpty);
    });

    test('errorLazy() never evaluates its closure', () {
      var evaluated = false;
      AppLog.errorLazy('call', () {
        evaluated = true;
        return 'expensive to build';
      });
      expect(evaluated, isFalse);
      expect(printed, isEmpty);
    });

    test(
      'a closure that would throw if evaluated proves the closure never runs',
      () {
        // The strongest possible proof that release skips evaluation
        // entirely: a closure that raises on read is never even reached.
        expect(
          () => AppLog.logLazy('call', () => throw StateError('must not run')),
          returnsNormally,
        );
      },
    );

    test(
      'init opens no log file and file logging is reported as disabled',
      () async {
        // A release build never opens the log file at all: init returns before
        // it asks where the app's support folder is, so no logs/ folder is
        // made. Init runs once per isolate, and no other test here calls it.
        final previous = PathProviderPlatform.instance;
        final paths = _NoSupportFolder();
        PathProviderPlatform.instance = paths;
        addTearDown(() => PathProviderPlatform.instance = previous);
        await AppLog.init();
        expect(paths.asked, isFalse);
        expect(AppLog.enabled, isFalse);
        expect(AppLog.filePath, isNull);
        expect(printed, isEmpty);
      },
    );
  });

  group('outside the simulation, ordinary debug logging still works', () {
    test('log() still reaches debugPrint when not simulating release', () {
      AppLog.debugResetReleaseSimulation();
      AppLog.log('draw', 'generation started');
      expect(printed, isNotEmpty);
      expect(printed.single, contains('generation started'));
    });

    test('logLazy() evaluates its closure once logging is really active', () {
      AppLog.debugResetReleaseSimulation();
      var evaluated = false;
      AppLog.logLazy('call', () {
        evaluated = true;
        return 'built lazily';
      });
      expect(evaluated, isTrue);
      expect(printed.single, contains('built lazily'));
    });
  });
}
