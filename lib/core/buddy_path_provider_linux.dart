import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider_linux/path_provider_linux.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:xdg_directories/xdg_directories.dart' as xdg;

/// Replace the plugin's executable-name fallback before any app file access.
/// Test/platform overrides are deliberately left alone.
void installBuddyLinuxPathProvider() {
  if (Platform.isLinux &&
      PathProviderPlatform.instance is PathProviderLinux &&
      PathProviderPlatform.instance is! BuddyPathProviderLinux) {
    PathProviderPlatform.instance = BuddyPathProviderLinux();
  }
}

class BuddyPathProviderLinux extends PathProviderLinux {
  static const applicationId = 'io.github.asingingbird.buddy';

  @override
  Future<String?> getApplicationSupportPath() => _createIn(xdg.dataHome);

  @override
  Future<String?> getApplicationCachePath() => _createIn(xdg.cacheHome);

  Future<String> _createIn(Directory home) async {
    // Do not even inspect the legacy `buddy` directory: its existence conveys
    // no ownership. All storage and cleanup share this canonical namespace.
    final directory = Directory(p.join(home.path, applicationId));
    await directory.create(recursive: true);
    return directory.path;
  }
}
