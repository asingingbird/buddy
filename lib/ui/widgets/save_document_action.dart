import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/log.dart';
import '../../data/repos/settings_repo.dart';
import 'mobile_share_staging.dart';
import 'save_location.dart';

/// Where a saved document ended up, so callers can word their own message.
enum SaveDocumentOutcome {
  /// Written to a location the user chose (desktop).
  saved,

  /// Handed to the system share sheet (mobile), where the user picks Files,
  /// AirDrop, Mail and so on.
  shared,

  /// The user backed out of the save dialog or the share sheet.
  cancelled,

  /// Writing failed; [saveDocument] has already logged why.
  failed,
}

/// The result of [saveDocument]: where it went, and the path when there is one.
class SaveDocumentResult {
  const SaveDocumentResult(this.outcome, {this.path});
  final SaveDocumentOutcome outcome;

  /// The file the user chose, when the platform has such a concept.
  final String? path;
}

/// Writes [text] out as a file the user can keep.
///
/// Desktop asks where to put it. **Mobile shares it instead**, because
/// `file_selector` implements `getSaveLocation` only on desktop — on iOS and
/// Android the call reaches the platform interface's default and throws
/// `getSavePath() has not been implemented`, which is what a phone export used
/// to do. There is also no user-visible filesystem to save into on iOS; the
/// share sheet is how a file actually leaves the app, into Files, AirDrop or
/// Mail.
///
/// The same split the image save already makes — see `saveImageBytes`, which
/// sends pictures to the photo album on mobile for the same reason.
///
/// With [settings] the dialog opens in the folder the last save went to
/// ([chooseSaveLocation]).
Future<SaveDocumentResult> saveDocument({
  String? text,
  Uint8List? bytes,
  required String suggestedName,
  required String mimeType,
  List<XTypeGroup> acceptedTypeGroups = const [],
  String? shareSubject,
  SettingsRepo? settings,
}) async {
  assert(
    (text == null) != (bytes == null),
    'saveDocument takes exactly one of text or bytes',
  );
  // Binary documents (the backup container) must not go through a String:
  // encoding them as UTF-8 would corrupt any byte that is not valid text.
  final data = bytes ?? utf8.encode(text!);
  final isMobile =
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;
  try {
    if (isMobile) {
      // Staged in the temp directory: the share sheet needs a real file, and
      // the copy the user keeps is made by whichever target they pick.
      final path = await stageForShare(suggestedName, data);
      final result = await SharePlus.instance.share(
        ShareParams(
          files: [XFile(path, mimeType: mimeType)],
          subject: shareSubject,
        ),
      );
      return SaveDocumentResult(
        result.status == ShareResultStatus.dismissed
            ? SaveDocumentOutcome.cancelled
            : SaveDocumentOutcome.shared,
      );
    }

    final location = await chooseSaveLocation(
      settings: settings,
      suggestedName: suggestedName,
      acceptedTypeGroups: acceptedTypeGroups,
    );
    if (location == null) {
      return const SaveDocumentResult(SaveDocumentOutcome.cancelled);
    }
    await XFile.fromData(data, mimeType: mimeType).saveTo(location.path);
    return SaveDocumentResult(SaveDocumentOutcome.saved, path: location.path);
  } catch (e) {
    AppLog.error('save', 'failed to save "$suggestedName"', e);
    return const SaveDocumentResult(SaveDocumentOutcome.failed);
  }
}
