import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import 'error_presenter.dart';

/// Reports a failed image pick, camera capture or image drop the same way on
/// every screen that adds images: Chat, the Workshop, Translate,
/// OCR (XC-45.8) and Draw's references (XC-50.16). A photo library or camera
/// the system refused Buddy says how to allow it; one Screen Time or device
/// management blocks on iOS says what blocks it, with no remedy or settings
/// button, since Buddy's permission setting can't lift the block (owner,
/// 2026-11-26, "Camera blocked wording" B). Both are warnings that aren't
/// saved; any other failure is an error, with [errorContext]'s advice: the
/// screen's own place (owner, 2026-11-19, FAMILY-ADVICE A).
void reportImagePickError(
  BuildContext context,
  WidgetRef ref,
  String tag,
  ErrorContext errorContext,
  Object error, [
  StackTrace? stack,
]) {
  final l10n = AppLocalizations.of(context);
  final refused = error is PlatformException
      ? switch (error.code) {
          'photo_access_denied' ||
          'camera_access_denied' => l10n.translateImagePermissionDenied,
          'camera_access_restricted' => l10n.imagePickCameraRestricted,
          'photo_access_restricted' => l10n.imagePickPhotosRestricted,
          _ => null,
        }
      : null;
  if (refused != null) {
    Report.info(tag, refused, widgetRef: ref, warning: true);
    return;
  }
  final notice = describeErrorNotice(l10n, error, context: errorContext);
  Report.errorFrom(
    ref,
    tag,
    notice.message,
    summary: notice.summary,
    error: error,
    stack: stack,
  );
}
