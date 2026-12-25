import 'dart:io' show FileSystemException;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import '../../l10n/app_localizations.dart';
import '../../services/models/model_install_failure.dart';
import '../../services/notification/notification_service.dart';
import '../app_icons.dart';
import 'save_location.dart';
import 'top_bar.dart';

/// Saves [bytes] where the platform expects images to go, and reports the
/// outcome in the top toast; failures also enter notification history.
///
/// Mobile writes to the Photos/Gallery album (`gal`); desktop asks for a
/// location (`file_selector`). Both paths existed already — copied between the
/// draw lightbox and the translate result card — so the copy that grew a fix
/// left the other behind. One implementation now serves every viewer.
///
/// Returns true when something was written; false when the user dismissed the
/// save dialog or it failed (the toast already explained why).
Future<bool> saveImageBytes(
  BuildContext context, {
  required Uint8List bytes,
  required String suggestedName,
  String mimeType = 'image/png',
}) async {
  final l10n = AppLocalizations.of(context);
  final notifications = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(notificationServiceProvider.notifier);
  final isMobile =
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;
  try {
    if (isMobile) {
      if (!await Gal.hasPermission()) await Gal.requestPermission();
      await Gal.putImageBytes(bytes, name: suggestedName);
      AppLog.log('gallery', l10n.drawSavedToPhotos);
      notifications.flash(l10n.drawSavedToPhotos);
      return true;
    }
    final location = await chooseSaveLocation(
      settings: settingsIn(context),
      suggestedName: '$suggestedName${_extensionFor(mimeType)}',
    );
    if (location == null) return false; // the user backed out
    await XFile.fromData(bytes, mimeType: mimeType).saveTo(location.path);
    AppLog.log('gallery', l10n.drawSavedToDevice);
    notifications.flash(l10n.drawSavedToDevice);
    return true;
  } catch (e, stack) {
    // A full phone or disk says so; any other failure keeps the
    // permissions sentence (owner, 2026-11-30, DRAW-50.2 A).
    final full = switch (e) {
      GalException(:final type) => type == GalExceptionType.notEnoughSpace,
      FileSystemException() =>
        storageFailureKind(e) == ModelStorageFailureKind.full,
      _ => false,
    };
    final message = full ? l10n.errorStorageFull : l10n.imageSaveFailed;
    AppLog.error('gallery', message, e, stack);
    notifications.push(message, level: NotificationLevel.error);
    return false;
  }
}

/// The file extension for [mimeType], defaulting to `.png`.
///
/// Only the save dialog needs this — `gal` derives its own from the bytes. A
/// wrong extension here would have the OS open the file with the wrong app.
String _extensionFor(String mimeType) => switch (mimeType) {
  'image/jpeg' || 'image/jpg' => '.jpg',
  'image/webp' => '.webp',
  'image/gif' => '.gif',
  'image/heic' => '.heic',
  _ => '.png',
};

/// The toolbar button that runs [saveImageBytes].
///
/// Every full-screen viewer shows one, wherever it was opened from: an image
/// worth opening is an image worth keeping, and until now only the draw
/// lightbox offered it.
class SaveImageButton extends StatelessWidget {
  const SaveImageButton({
    super.key,
    required this.bytes,
    required this.suggestedName,
    this.mimeType = 'image/png',
    this.stamped = false,
  });

  /// The image to write. Null while it is still loading, which disables the
  /// button rather than hiding it — a control that appears late is easy to miss.
  final Uint8List? bytes;
  final String suggestedName;
  final String mimeType;

  /// Whether [suggestedName], the same for every save of its kind, is
  /// offered with the save's date and time ([stampedFileName]).
  final bool stamped;

  @override
  Widget build(BuildContext context) {
    final data = bytes;
    return TopBarIconButton(
      icon: const Icon(AppIcons.download),
      tooltip: AppLocalizations.of(context).drawSaveToDevice,
      color: Theme.of(context).colorScheme.onSurface,
      onPressed: data == null
          ? null
          : () => saveImageBytes(
              context,
              bytes: data,
              suggestedName: stamped
                  ? stampedFileName(suggestedName)
                  : suggestedName,
              mimeType: mimeType,
            ),
    );
  }
}
