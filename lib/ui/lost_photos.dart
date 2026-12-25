import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart' show XFile;

import '../core/log.dart';
import '../data/repos/settings_repo.dart';
import '../l10n/app_localizations.dart';
import '../services/notification/notification_service.dart';
import 'file_picking.dart' show deletePhotoCopies;

/// The screens whose camera and photo pickers can lose a photo when Android
/// ends Buddy while the picker is in front (PLAT-41).
enum LostPhotoTool { chat, workshop, draw, ocr, translate }

/// Where a photo the camera or a photo picker hands back goes: a chat's
/// message box, a Workshop session's, a Draw session's references (or a lost
/// reference's place on one of its cards), OCR or Translate.
///
/// On Android, Buddy notes it before it opens the camera or a photo picker
/// ([pickingPhotosFor]): when Android ends Buddy while the picker is in
/// front, image_picker keeps the photo for its next launch and records no
/// caller, and Buddy reopens at Chat, so only this note says where it was
/// going (owner, 2026-11-30, PLAT-41 A).
@immutable
class LostPhotoPlace {
  const LostPhotoPlace(
    this.tool, {
    this.session,
    this.empty = false,
    this.incognito = false,
    this.inTab = true,
    this.target,
    this.attachedChat,
    this.attachedOutside,
    this.attachedLabel,
    this.unsavedEdits = false,
    this.card,
    this.slot,
  });

  final LostPhotoTool tool;

  /// The chat's, Workshop's or Draw session's id; a Workshop session not
  /// saved yet has none.
  final String? session;

  /// A chat with no message yet, or a Draw canvas with no picture: a new
  /// one takes the photo if the session was never saved.
  final bool empty;

  /// An Incognito chat, which is gone once Android ends Buddy.
  final bool incognito;

  /// The Workshop tool's own tab, not a Workshop over an editor (Edit with
  /// AI).
  final bool inTab;

  /// A new Workshop session's target, as `kind:id` (`agent:a1`).
  final String? target;

  /// A new Workshop session's attached chat, what its replies took in from
  /// outside it (`ChatEvidenceOutside.name`), and its label.
  final String? attachedChat;
  final String? attachedOutside;
  final String? attachedLabel;

  /// A new Workshop session started on an editor's unsaved values, which
  /// are gone once Android ends Buddy.
  final bool unsavedEdits;

  /// Draw: the card, and the lost reference's place on it, the photo fills.
  final String? card;
  final int? slot;

  Map<String, Object?> toJson() => {
    'tool': tool.name,
    'session': ?session,
    if (empty) 'empty': true,
    if (incognito) 'incognito': true,
    if (!inTab) 'inTab': false,
    'target': ?target,
    'attachedChat': ?attachedChat,
    'attachedOutside': ?attachedOutside,
    'attachedLabel': ?attachedLabel,
    if (unsavedEdits) 'unsavedEdits': true,
    'card': ?card,
    'slot': ?slot,
  };

  /// The place [json] names, or null for anything else.
  static LostPhotoPlace? fromJson(Object? json) {
    if (json is! Map) return null;
    final tool = LostPhotoTool.values.asNameMap()[json['tool']];
    if (tool == null) return null;
    String? text(String key) =>
        json[key] is String ? json[key] as String : null;
    return LostPhotoPlace(
      tool,
      session: text('session'),
      empty: json['empty'] == true,
      incognito: json['incognito'] == true,
      inTab: json['inTab'] != false,
      target: text('target'),
      attachedChat: text('attachedChat'),
      attachedOutside: text('attachedOutside'),
      attachedLabel: text('attachedLabel'),
      unsavedEdits: json['unsavedEdits'] == true,
      card: text('card'),
      slot: json['slot'] is int ? json['slot'] as int : null,
    );
  }
}

/// The setting that holds the place of the photo a camera or photo picker
/// is open for, on Android, while it is open.
@visibleForTesting
const lostPhotoPlaceKey = 'photos.pickingFor';

/// Runs [pick], a call that opens the camera or a photo picker, noting first
/// on Android where its photos go ([place], read only there), so the next
/// launch can put them there if Android ends Buddy while the picker is in
/// front. The note goes once [pick] returns or throws. A note that can't be
/// made or written doesn't stop the pick. Every other platform just picks.
Future<T> pickingPhotosFor<T>(
  SettingsRepo settings,
  LostPhotoPlace Function() place,
  Future<T> Function() pick,
) async {
  if (defaultTargetPlatform != TargetPlatform.android) return pick();
  try {
    await settings.setString(lostPhotoPlaceKey, jsonEncode(place().toJson()));
  } on Object catch (error, stack) {
    AppLog.error('photos', 'Could not note where a photo goes', error, stack);
  }
  try {
    return await pick();
  } finally {
    try {
      await settings.remove(lostPhotoPlaceKey);
    } on Object catch (error, stack) {
      AppLog.error('photos', 'Could not clear a photo\'s place', error, stack);
    }
  }
}

/// The place noted before Android ended Buddy, or null, and the note
/// cleared: read once, at the launch after.
Future<LostPhotoPlace?> takeLostPhotoPlace(SettingsRepo settings) async {
  String? noted;
  try {
    noted = await settings.getString(lostPhotoPlaceKey);
    if (noted != null) await settings.remove(lostPhotoPlaceKey);
  } on Object catch (error, stack) {
    AppLog.error('photos', 'Could not read a photo\'s place', error, stack);
    return null;
  }
  if (noted == null) return null;
  try {
    return LostPhotoPlace.fromJson(jsonDecode(noted));
  } on FormatException {
    return null;
  }
}

/// Photos Android's camera or photo picker handed back after Android ended
/// Buddy, waiting for their [place]'s screen.
@immutable
class LostPhotos {
  const LostPhotos(this.place, this.files);
  final LostPhotoPlace place;
  final List<XFile> files;
}

/// The photos waiting for their screen: the launch's recovery
/// (lib/app/lost_photo_recovery.dart) hands them over, and the screen of
/// their place takes them, once.
class LostPhotosController extends Notifier<LostPhotos?> {
  @override
  LostPhotos? build() => null;

  void deliver(LostPhotos photos) => state = photos;

  /// The photos waiting for [tool], now taken; null when none are.
  LostPhotos? take(LostPhotoTool tool) {
    final photos = state;
    if (photos == null || photos.place.tool != tool) return null;
    state = null;
    return photos;
  }
}

final lostPhotosProvider = NotifierProvider<LostPhotosController, LostPhotos?>(
  LostPhotosController.new,
);

/// Hands [use] the photos lost on their way to [tool], once, when they are
/// waiting (now or later), after the frame and after [ready]: the screen
/// adds them as a pick would, or says the place is gone
/// ([reportLostPhotosNotAdded]). Their copies are deleted after [use], as a
/// pick's are. Call it from a screen's `initState`; the subscription ends
/// with the screen.
void listenForLostPhotos(
  WidgetRef ref, {
  required LostPhotoTool tool,
  required bool Function() mounted,
  required Future<void> Function(LostPhotos photos) use,
  Future<void> Function()? ready,
}) {
  ref.listenManual(lostPhotosProvider, (_, next) {
    if (next == null || next.place.tool != tool) return;
    SchedulerBinding.instance.addPostFrameCallback((_) async {
      if (ready != null) await ready();
      if (!mounted()) return;
      final photos = ref.read(lostPhotosProvider.notifier).take(tool);
      if (photos == null) return;
      try {
        await use(photos);
      } on Object catch (error, stack) {
        AppLog.error('photos', 'Could not add a lost photo', error, stack);
      } finally {
        await deletePhotoCopies(photos.files);
      }
    });
    SchedulerBinding.instance.scheduleFrame();
  }, fireImmediately: true);
}

/// Says, once, that photos taken while Android closed Buddy couldn't be
/// added: their place is gone (an Incognito chat, a Workshop on an editor's
/// unsaved values, a Draw card no longer there), or nothing said where they
/// were going. Kept in Notifications, as the photo may exist nowhere else.
void reportLostPhotosNotAdded(
  NotificationService notices,
  AppLocalizations l10n,
) {
  final message = l10n.lostPhotoNotAdded;
  AppLog.warn('photos', message);
  notices.push(message, level: NotificationLevel.warning);
}
