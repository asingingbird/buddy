import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/buddy_path_provider_linux.dart';

/// Secure the parent before opening any plaintext history or other user files.
Future<Directory> privateDataDirectory() async {
  installBuddyLinuxPathProvider();
  if (Platform.isIOS) {
    // Native creation sets the backup exclusion before any user data is opened.
    // Retry preparation if launch-time exclusion failed; never silently bypass it.
    await const MethodChannel(
      'buddy_private_storage',
    ).invokeMethod<void>('prepareDataDirectories');
  }
  final directory = await getApplicationSupportDirectory();
  await makeDataDirectoryPrivate(directory);
  return directory;
}

Future<void> makeDataDirectoryPrivate(Directory directory) async {
  await directory.create(recursive: true);
  if (!Platform.isLinux) return;
  final result = await Process.run('chmod', ['700', directory.path]);
  if (result.exitCode != 0) {
    throw FileSystemException(
      'Cannot make Buddy data folder private',
      directory.path,
    );
  }
}
