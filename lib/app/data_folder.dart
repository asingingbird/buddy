import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/log.dart';

/// The Windows runner's `buddy/windows_package` channel
/// (windows/runner/flutter_window.cpp): `familyName` answers the package
/// family name Buddy runs as when it runs as its MSIX package, the Microsoft
/// Store build, and null when it runs unpackaged.
const windowsPackageChannel = MethodChannel('buddy/windows_package');

/// The environment [userDataFolder] reads `APPDATA` and `LOCALAPPDATA` from;
/// a test sets its own.
@visibleForTesting
Map<String, String> Function() dataFolderEnvironment = () =>
    Platform.environment;

/// Whether the folder at a path exists; a test answers for Windows paths.
@visibleForTesting
Future<bool> Function(String path) dataFolderExists = (path) =>
    Directory(path).exists();

/// Buddy's data folder where a file manager finds its files: the start-up
/// recovery screen shows it, and its Open data folder opens it.
///
/// That is the app-support folder, except in the Microsoft Store package on
/// Windows. Windows keeps the files a packaged app creates under `%APPDATA%`
/// in the package's private copy,
/// `%LOCALAPPDATA%\Packages\<package family>\LocalCache\Roaming\…`, which
/// Buddy's own process sees at the normal path but Explorer doesn't, so the
/// normal path looks empty there (Microsoft's "Flexible virtualization").
/// When the runner says Buddy runs packaged and that copy exists, it is the
/// folder shown and opened; nothing moves, and an unpackaged build, or one
/// whose copy isn't there (Windows 10 1809, which doesn't virtualize),
/// keeps the app-support folder (owner, 2026-11-30, PLAT-44.2 A).
Future<String> userDataFolder() async {
  final support = (await getApplicationSupportDirectory()).path;
  if (defaultTargetPlatform != TargetPlatform.windows) return support;
  String? family;
  try {
    family = await windowsPackageChannel.invokeMethod<String>('familyName');
  } on MissingPluginException {
    // A runner without the channel answers as an unpackaged build.
  } on PlatformException catch (error, stack) {
    AppLog.error('database', 'Could not read the package name', error, stack);
  }
  final environment = dataFolderEnvironment();
  final copy = packagedCopyOf(
    support,
    family: family,
    appData: environment['APPDATA'],
    localAppData: environment['LOCALAPPDATA'],
  );
  if (copy == null) return support;
  return await dataFolderExists(copy) ? copy : support;
}

/// The package [family]'s private copy of [support], a folder under
/// [appData] (`%APPDATA%`): the same folder under
/// `<localAppData>\Packages\<family>\LocalCache\Roaming`. Null when Buddy
/// runs unpackaged (no [family]), a folder isn't known, or [support] isn't
/// under [appData].
@visibleForTesting
String? packagedCopyOf(
  String support, {
  required String? family,
  required String? appData,
  required String? localAppData,
}) {
  if (family == null ||
      family.isEmpty ||
      appData == null ||
      appData.isEmpty ||
      localAppData == null ||
      localAppData.isEmpty) {
    return null;
  }
  final windows = p.windows;
  if (!windows.isWithin(appData, support)) return null;
  return windows.join(
    localAppData,
    'Packages',
    family,
    'LocalCache',
    'Roaming',
    windows.relative(support, from: appData),
  );
}
