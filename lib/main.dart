import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'app/app.dart';
import 'app/app_restart_scope.dart';
import 'app/database_gate.dart';
import 'app/instance_lock.dart';
import 'core/buddy_temp_dir.dart';
import 'core/bundled_licenses.dart';
import 'core/drop_staging.dart';
import 'core/log.dart';
import 'data/db/private_data_directory.dart';
import 'services/config/backup_staging.dart';
import 'services/config/backup_v3.dart';
import 'services/incoming/incoming_file_service.dart';
import 'services/network/network_proxy.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Every HttpClient made from here on (dio's, Image.network's, WebSocket's)
  // takes the route Settings › Network sets, and none connects before the
  // saved proxy is known: BuddyApp's load releases them (owner, 2026-11-26).
  NetworkProxy.instance.hold();
  HttpOverrides.global = BuddyHttpOverrides();
  incomingStartupPaths.addAll(arguments);
  // Retained by preparation's closure, outside every restarted ProviderScope.
  final instanceLock = AppInstanceLock();
  Future<void> prepareDataFiles() async {
    final directory = await privateDataDirectory();
    await instanceLock.acquire(directory);
    await BackupV3.clearInterruptedExports(directory);
    await scavengeBuddyTempCache();
    await AppLog.init();
    await clearImportStaging();
    await clearMobileBackupCopies();
  }

  final preparation = prepareDataFiles();
  var prepared = false;
  try {
    await preparation;
    prepared = true;
  } on Object {
    // The gate shows this failure without opening any user data; Retry
    // re-runs preparation before opening the database.
  }
  var firstPreparation = true;
  registerBundledLicenses();

  // Route uncaught framework errors to the log (in addition to the console).
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    AppLog.error(
      'flutter',
      details.exceptionAsString(),
      details.exception,
      details.stack,
    );
    previousOnError?.call(details);
  };

  runApp(
    AppRestartScope(
      overrides: [
        startupPreparationProvider.overrideWith((ref) {
          if (firstPreparation) {
            firstPreparation = false;
            return preparation;
          }
          return prepareDataFiles();
        }),
      ],
      child: const DatabaseGate(child: BuddyApp()),
    ),
  );
  // A sandboxed Mac stages promised drops in tmp/Drops, which otherwise only
  // Delete all data empties: after the first frame, those older than a day
  // go (UNC-86). Only once this process holds the instance lock, so a second
  // launch that stops at "already running" touches nothing.
  if (Platform.isMacOS && prepared) sweepStagedDropsAfterFirstFrame();
}
