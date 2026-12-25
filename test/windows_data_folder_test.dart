import 'dart:io';

import 'package:buddy/app/data_folder.dart';
import 'package:buddy/app/database_gate.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

// PLAT-44 line 2 (owner, 2026-11-30, PLAT-44.2 A): in the Microsoft Store
// package, the only Windows build, Windows keeps the files Buddy creates
// under %APPDATA% in the package's private copy, which Explorer doesn't
// show at the normal path. The start-up recovery screen said the
// pre-upgrade copies were "in the data folder below" and showed and opened
// the normal path, which looks empty there. It now shows and opens the
// package's copy, found through the runner; nothing moves, and an
// unpackaged build keeps the normal path.

const _roaming = r'C:\Users\you\AppData\Roaming';
const _local = r'C:\Users\you\AppData\Local';
const _support = '$_roaming\\asingingbird\\Buddy';
const _family = 'asingingbird.Buddy_k7c2x9m4q8r1t';
const _copy =
    '$_local\\Packages\\$_family\\LocalCache\\Roaming\\asingingbird\\Buddy';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.support);
  final String support;
  @override
  Future<String?> getApplicationSupportPath() async => support;
}

void main() {
  late List<MethodCall> calls;

  /// The runner answering `familyName` with [family]; [handler] false
  /// leaves the channel unanswered, as a runner without it.
  void runner(String? family, {bool handler = true}) {
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          windowsPackageChannel,
          handler
              ? (call) async {
                  calls.add(call);
                  return call.method == 'familyName' ? family : null;
                }
              : null,
        );
  }

  setUp(() {
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(_support);
    final environment = dataFolderEnvironment;
    dataFolderEnvironment = () => {'APPDATA': _roaming, 'LOCALAPPDATA': _local};
    final exists = dataFolderExists;
    dataFolderExists = (path) async => path == _copy;
    runner(_family);
    addTearDown(() {
      PathProviderPlatform.instance = paths;
      dataFolderEnvironment = environment;
      dataFolderExists = exists;
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(windowsPackageChannel, null);
    });
  });

  group('the package\'s copy of a folder under %APPDATA%', () {
    test('is the same folder under LocalCache\\Roaming of the package', () {
      expect(
        packagedCopyOf(
          _support,
          family: _family,
          appData: _roaming,
          localAppData: _local,
        ),
        _copy,
      );
      // Windows paths are the same whatever their case, and a trailing
      // separator changes nothing.
      expect(
        packagedCopyOf(
          r'c:\users\you\appdata\roaming\asingingbird\Buddy',
          family: _family,
          appData: '$_roaming\\',
          localAppData: _local,
        ),
        '$_local\\Packages\\$_family\\LocalCache\\Roaming\\asingingbird\\Buddy',
      );
    });

    test('is none unpackaged, without the folders, or for a folder outside '
        '%APPDATA%', () {
      for (final (family, appData, local) in [
        (null, _roaming, _local),
        ('', _roaming, _local),
        (_family, null, _local),
        (_family, '', _local),
        (_family, _roaming, null),
        (_family, _roaming, ''),
      ]) {
        expect(
          packagedCopyOf(
            _support,
            family: family,
            appData: appData,
            localAppData: local,
          ),
          isNull,
          reason: '$family $appData $local',
        );
      }
      for (final support in [
        r'D:\Buddy\data',
        r'C:\Users\you\AppData\RoamingElse\asingingbird\Buddy',
        _roaming,
      ]) {
        expect(
          packagedCopyOf(
            support,
            family: _family,
            appData: _roaming,
            localAppData: _local,
          ),
          isNull,
          reason: support,
        );
      }
    });
  });

  group('userDataFolder', () {
    test('in the Store package on Windows, the package\'s copy', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(await userDataFolder(), _copy);
      expect(calls.map((c) => c.method), ['familyName']);
    });

    test('on Windows, the app-support folder when Buddy runs unpackaged, the '
        'runner has no channel, or the copy isn\'t there', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      runner(null);
      expect(await userDataFolder(), _support);
      runner(null, handler: false);
      expect(await userDataFolder(), _support);
      runner(_family);
      // Windows 10 1809 doesn't virtualize, nor a folder made before the
      // package was installed: the files are where they always were.
      dataFolderExists = (path) async => false;
      expect(await userDataFolder(), _support);
    });

    test('on every other platform, the app-support folder, without asking '
        'the runner', () async {
      for (final platform in TargetPlatform.values) {
        if (platform == TargetPlatform.windows) continue;
        debugDefaultTargetPlatformOverride = platform;
        expect(await userDataFolder(), _support, reason: '$platform');
      }
      expect(calls, isEmpty);
    });
  });

  testWidgets('the recovery screen shows and opens the Store package\'s '
      'copy of the data folder', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    String? opened;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, (
      call,
    ) async {
      opened = (call.arguments as Map<Object?, Object?>)['url'] as String?;
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        launcher,
        null,
      ),
    );
    final db = AppDatabase(
      NativeDatabase.memory(setup: (_) => throw StateError('unreadable')),
    );
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: const DatabaseGate(child: MaterialApp(home: Text('normal UI'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('database-recovery')), findsOneWidget);
    expect(find.textContaining('in the data folder below'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is SelectableText && widget.data == _copy,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is SelectableText && widget.data == _support,
      ),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('database-open-folder')));
    await tester.pumpAndSettle();
    expect(opened, '${Uri.directory(_copy)}');
    debugDefaultTargetPlatformOverride = null;
  });

  // The runner can't be built here; what it answers is read in its source.
  test('the Windows runner answers familyName with the package family name, '
      'and null unpackaged', () {
    final window = File('windows/runner/flutter_window.cpp').readAsStringSync();
    expect(window, contains('#include <appmodel.h>'));
    expect(window, contains('"buddy/windows_package"'));
    expect(window, contains('call.method_name() != "familyName"'));
    final family = window.substring(
      window.indexOf('std::wstring PackageFamilyName() {'),
      window.indexOf('}  // namespace'),
    );
    expect(
      family,
      contains('GetCurrentPackageFamilyName(&length, nullptr) !='),
    );
    expect(family, contains('ERROR_INSUFFICIENT_BUFFER'));
    expect(
      family,
      contains('GetCurrentPackageFamilyName(&length, name.data()) != '),
    );
    // The answer: the name, or null when it is empty (unpackaged).
    expect(
      window,
      contains('if (family.empty()) {\n          result->Success();'),
    );
    expect(
      window,
      contains('flutter::EncodableValue(Utf8FromUtf16(family.c_str()))'),
    );
    expect(window, contains('package_channel_ = nullptr;'));
    expect(
      File('windows/runner/flutter_window.h').readAsStringSync(),
      contains('package_channel_;'),
    );
    expect(windowsPackageChannel.name, 'buddy/windows_package');
    // Only the recovery screen's folder reads it.
    final gate = File('lib/app/database_gate.dart').readAsStringSync();
    expect(gate, contains('(ref) => userDataFolder()'));
    expect(gate, isNot(contains('getApplicationSupportDirectory')));
  });

  test('RELEASE.md §5.4 has the Windows check of the recovery screen\'s '
      'folder', () {
    final runbook = File(
      'docs/RELEASE.md',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    final windows = runbook.substring(
      runbook.indexOf('### 5.4 Windows'),
      runbook.indexOf('### 5.5 Linux'),
    );
    expect(
      windows,
      contains(
        'The start-up recovery screen already shows and opens that folder, '
        r'`%LOCALAPPDATA%\Packages\<package family>\LocalCache\Roaming\asingingbird\Buddy`, '
        'when it exists (owner, 2026-11-30, PLAT-44.2 A): check that its '
        'Open data folder shows `buddy.ba` in Explorer.',
      ),
    );
  });
}
