import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../core/log.dart';
import '../data/repos/settings_repo.dart';
import '../features/agents/workshop/chat_evidence.dart'
    show ChatEvidenceOutside;
import '../features/agents/workshop/workshop_controller.dart'
    show WorkshopTarget;
import '../features/agents/workshop/workshop_tab.dart';
import '../l10n/app_localizations.dart';
import '../services/notification/notification_service.dart';
import '../ui/file_picking.dart' show deletePhotoCopies;
import '../ui/lost_photos.dart';
import 'nav_registry.dart';

/// At launch on Android, the photos Android's camera or a photo picker
/// handed back after Android ended Buddy while it was in front, put back
/// where they were going (owner, 2026-11-30, PLAT-41 A).
///
/// image_picker keeps them for `retrieveLostData` when no call waits for
/// them; the place noted before the picker opened ([pickingPhotosFor]) says
/// where they go, and is cleared either way. With photos and a place, they
/// wait in [photos] for that place's screen, which [open] shows; the
/// screen adds them as a pick would and deletes their copies. With photos
/// and no place known, or one that can't come back (an Incognito chat, a
/// Workshop on an editor's unsaved values), the notice says once that they
/// couldn't be added, and their copies are deleted. Without photos (the
/// picker was closed with none, or failed), nothing is said.
Future<void> recoverLostPhotos({
  required SettingsRepo settings,
  required LostPhotosController photos,
  required NotificationService notices,
  required AppLocalizations l10n,
  required void Function(LostPhotoPlace place) open,
}) async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  LostDataResponse lost;
  try {
    lost = await ImagePicker().retrieveLostData();
  } on MissingPluginException {
    // No image_picker here (a test's engine): no picker could lose a photo.
    return;
  } on Object catch (error, stack) {
    AppLog.error('photos', 'Could not ask for lost photos', error, stack);
    await takeLostPhotoPlace(settings);
    return;
  }
  final place = await takeLostPhotoPlace(settings);
  final files = [
    ...?lost.files ?? (lost.file == null ? null : [lost.file!]),
  ];
  if (lost.isEmpty || files.isEmpty) return;
  AppLog.log('photos', 'Android ended Buddy with ${files.length} photo(s)');
  if (place == null || !lostPhotoPlaceCanReturn(place)) {
    reportLostPhotosNotAdded(notices, l10n);
    await deletePhotoCopies(files);
    return;
  }
  photos.deliver(LostPhotos(place, files));
  open(place);
}

/// Whether [place] can be opened again after Android ended Buddy: an
/// Incognito chat is gone, and so is a Workshop session never saved that
/// was started on an editor's unsaved values or opened over an editor.
/// What depends on the data (a saved chat, Workshop or Draw session, a
/// Draw card) its screen checks as it takes the photos.
@visibleForTesting
bool lostPhotoPlaceCanReturn(LostPhotoPlace place) => switch (place.tool) {
  LostPhotoTool.chat => !place.incognito,
  LostPhotoTool.workshop => lostPhotoWorkshopRequest(place) != null,
  LostPhotoTool.draw || LostPhotoTool.ocr || LostPhotoTool.translate => true,
};

/// What the Workshop tool opens on for photos going to [place]: its saved
/// session, or a new session on what it was started on; null when that
/// can't come back.
WorkshopRequest? lostPhotoWorkshopRequest(LostPhotoPlace place) {
  final session = place.session;
  if (session != null) return WorkshopRequest(sessionId: session);
  if (!place.inTab || place.unsavedEdits) return null;
  return WorkshopRequest(
    target: WorkshopTarget.decode(place.target),
    attachedChat: place.attachedChat,
    attachedOutside:
        ChatEvidenceOutside.values.asNameMap()[place.attachedOutside] ??
        ChatEvidenceOutside.none,
    attachedLabel: place.attachedLabel,
  );
}

/// The nav id of [tool]'s screen.
String lostPhotoToolId(LostPhotoTool tool) => switch (tool) {
  LostPhotoTool.chat => 'chat',
  LostPhotoTool.workshop => 'workshop',
  LostPhotoTool.draw => 'draw',
  LostPhotoTool.ocr => 'ocr',
  LostPhotoTool.translate => 'translate',
};

/// Where [tool]'s screen is: its tab while it is on the bar ([onBar]), as
/// Chat always is, else its page over Tools, as a tool off the bar always
/// opens.
String lostPhotoLocation(LostPhotoTool tool, Iterable<String> onBar) {
  final id = lostPhotoToolId(tool);
  final destination = navDestinationOf(id)!;
  return destination.pinned || !isHubTool(id) || onBar.contains(id)
      ? destination.route
      : hubToolLocation(id);
}

/// Shows [place]'s screen for its waiting photos: the Workshop tool opened
/// on its session first.
void openLostPhotoPlace(
  LostPhotoPlace place, {
  required GoRouter router,
  required WorkshopTab workshop,
  required Iterable<String> onBar,
}) {
  if (place.tool == LostPhotoTool.workshop) {
    final request = lostPhotoWorkshopRequest(place);
    if (request != null) workshop.open(request);
  }
  router.go(lostPhotoLocation(place.tool, onBar));
}
