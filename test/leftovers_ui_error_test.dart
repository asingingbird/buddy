import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _BrokenHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async =>
      throw StateError('private history details');
}

class _DeleteHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => [
    const DrawSessionEntry(
      sessionId: 'failed-delete',
      title: 'Drawing',
      imageCount: 1,
      updatedAt: 1,
      thumbnailId: '',
    ),
  ];
  @override
  Future<void> deleteSession(String sessionId) async =>
      throw StateError('private delete details');
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4),
  );
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [
      TranslationEntry(
        id: 'initial',
        source: 'hello',
        translation: '你好',
        phase: TranslatePhase.done,
      ),
    ],
  );
}

class _Speech extends Fake implements SpeechService {
  final events = StreamController<TtsEvent>();
  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('test');
  @override
  Stream<TtsEvent> speak(
    String text, {
    String? localeId,
    String? instruct,
    bool updateChatFallback = false,
  }) => events.stream;
  @override
  Future<void> stopSpeaking() async {}
}

class _Picker extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => throw PlatformException(
    code: 'camera_failed',
    message: 'private native details',
  );
}

class _BrokenCalls extends CallRepo {
  _BrokenCalls(super.db);
  @override
  Future<List<CallSessionInfo>> listSessions() async =>
      throw StateError('private call DB details');
}

void main() {
  final zh = lookupAppLocalizations(const Locale('zh'));

  testWidgets('Draw History load uses localized text without raw exception', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawHistoryProvider.overrideWith(_BrokenHistory.new),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const DrawHistoryDrawer(),
        locale: const Locale('zh'),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(zh.errorGeneral), findsOneWidget);
    expect(find.textContaining('private history'), findsNothing);
  });

  testWidgets('Draw History delete failure hides raw details', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(_Draw.new),
        drawHistoryProvider.overrideWith(_DeleteHistory.new),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const DrawHistoryDrawer(),
        locale: const Locale('zh'),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(zh.historyDeleteNamed('Drawing')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text(zh.removalHistoryFailed), findsOneWidget);
    expect(find.textContaining('private delete'), findsNothing);
    expect(find.text('Drawing'), findsOneWidget);
  });

  testWidgets('Annotation decode reports localized UI and notification text', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        AnnotationEditor(imageBytes: Uint8List.fromList([1, 2, 3])),
        locale: const Locale('zh'),
      ),
    );
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AnnotationEditor),
        matching: find.text(zh.errorGeneral),
      ),
      findsOneWidget,
    );
    expect(find.text(zh.errorGeneral), findsNWidgets(2));
    expect(c.read(notificationServiceProvider).first.message, zh.errorGeneral);
    expect(find.textContaining('Exception'), findsNothing);
  });

  testWidgets('Translate Read hides raw TTS event details in Chinese', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final speech = _Speech();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        translateControllerProvider.overrideWith(_Translate.new),
        chatControllerProvider.overrideWith(_Chat.new),
        speechServiceProvider.overrideWithValue(speech),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await speech.events.close();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(c, const TranslateScreen(), locale: const Locale('zh')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.readAloud).last);
    await tester.pump();
    speech.events.add(const TtsError('DioException: private TTS details'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text(zh.errorGeneral), findsOneWidget);
    expect(find.textContaining('DioException'), findsNothing);
  });

  testWidgets('Call History load displays localized fallback in Chinese', (
    tester,
  ) async {
    final h = CallHarness(callRepoFactory: _BrokenCalls.new);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(pumpEventQueue);
      h.container.dispose();
      await tester.pump();
      await tester.runAsync(() async {
        await h.speech.events.close();
        await h.db.close();
      });
    });
    await tester.runAsync(() async {
      await h.save('call');
      await h.ctl.loadSession('call');
    });
    await tester.pumpWidget(
      l10nProviderHost(
        h.container,
        const CallScreen(),
        locale: const Locale('zh'),
        scaffold: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byIcon(Icons.menu));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
    expect(find.text(zh.errorGeneral), findsOneWidget);
    expect(find.textContaining('private call DB'), findsNothing);
  });
  testWidgets('Draw camera failure is localized in notification history', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _Picker();
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(_Draw.new),
        chatControllerProvider.overrideWith(_Chat.new),
      ],
    );
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      ImagePickerPlatform.instance = previous;
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(c, const DrawScreen(), locale: const Locale('zh')),
    );
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(zh.drawAddReference));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(zh.chatAttachCamera));
    await tester.pumpAndSettle();
    expect(c.read(notificationServiceProvider).first.message, zh.errorGeneral);
    debugDefaultTargetPlatformOverride = null;
  });
}
