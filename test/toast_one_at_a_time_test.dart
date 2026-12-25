import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/kokoro_languages.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/fade_toast.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';
import 't2_chat_widgets_test.dart' show EditableChat;

/// A Kokoro-only install: English reads on device, other languages need a
/// cloud voice.
class _KokoroOnly implements SpeechService {
  @override
  String detectReadAloudLanguage(String text) =>
      detectReadAloudTextLanguage(text);

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      hasOnDeviceReadAloud(language)
      ? const SpeechAvailability.available('on-device')
      : const SpeechAvailability.unavailable(SpeechRemedy.useCloudVoice);

  @override
  Future<void> warmUp() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Every toast carries one Dismiss button, so this counts toasts on screen.
final _toasts = findTooltip('Dismiss');

/// Owner, 2026-11-06 (REG-195): only one toast is ever on screen. A new one,
/// even the same message again, dismisses the current one and pops up fresh;
/// the notification centre keeps its history as before.
void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(EditableChat.new),
        speechServiceProvider.overrideWithValue(_KokoroOnly()),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  NotificationService notices() =>
      container.read(notificationServiceProvider.notifier);

  Future<void> pumpChat(WidgetTester tester) async {
    await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
    await tester.pumpAndSettle();
    (container.read(chatControllerProvider.notifier) as EditableChat)
        .show(const [
          ChatMessage(id: 'u', role: Role.user, text: '还有别的吗？'),
          ChatMessage(id: 'a', role: Role.assistant, text: '也可以去博物馆看展览。'),
        ]);
    await tester.pumpAndSettle();
    expect(_toasts, findsNothing);
  }

  /// Raised straight into the page's own overlay: a second toast host.
  Future<ToastDismissReason> showInPage(WidgetTester tester, String message) {
    final page = tester.element(find.byType(ChatScreen));
    return showFadeToast(
      Overlay.of(page),
      message: message,
      level: NotificationLevel.info,
    );
  }

  testWidgets('Read tapped again while its warning shows pops one fresh '
      'warning', (tester) async {
    const message =
        'Kokoro, the on-device voice, reads English only. For Chinese, '
        'choose a cloud read-aloud model in Settings → Voice & speech.';
    // Longer than two lines in the toast: it says the short text, and the
    // centre keeps the whole one (owner, 2026-11-13).
    const toast = "Kokoro can't read Chinese. Choose a cloud read-aloud model.";
    await pumpChat(tester);
    final read = find.widgetWithIcon(MessageActionButton, AppIcons.readAloud);

    await tester.tap(read);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text(toast), findsOneWidget);

    await tester.tap(read);
    await tester.pump();
    await tester.pump();
    expect(_toasts, findsOneWidget);
    expect(find.text(toast), findsOneWidget);

    // Fresh: still up after the first one's eight seconds would have ended.
    await tester.pump(const Duration(seconds: 7));
    expect(find.text(toast), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(_toasts, findsNothing);
    // The centre keeps its one copy of this warning, as before.
    expect(container.read(notificationServiceProvider).single.message, message);
  });

  testWidgets('a newer toast replaces the current one; history keeps both', (
    tester,
  ) async {
    await pumpChat(tester);
    notices().push('Key rejected', level: NotificationLevel.error);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    notices().push('Search limit reached', level: NotificationLevel.warning);
    await tester.pump();
    await tester.pump();
    expect(_toasts, findsOneWidget);
    expect(find.text('Search limit reached'), findsOneWidget);
    expect(find.text('Key rejected'), findsNothing);

    // The same text again is a new toast, not a second one beside it.
    await tester.pump(const Duration(milliseconds: 100));
    notices().push('Search limit reached', level: NotificationLevel.warning);
    await tester.pump();
    await tester.pump();
    expect(_toasts, findsOneWidget);
    expect(container.read(notificationServiceProvider).map((n) => n.message), [
      'Search limit reached',
      'Search limit reached',
      'Key rejected',
    ]);
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
  });

  testWidgets('a toast from another overlay replaces the app toast instead of '
      'stacking', (tester) async {
    await pumpChat(tester);
    final reasons = <String, ToastDismissReason>{};

    unawaited(
      notices().flash('Saved').closed.then((r) => reasons['Saved'] = r),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    unawaited(showInPage(tester, 'Copied').then((r) => reasons['Copied'] = r));
    await tester.pump();
    await tester.pump();
    expect(_toasts, findsOneWidget);
    expect(find.text('Copied'), findsOneWidget);
    expect(reasons['Saved'], ToastDismissReason.replaced);

    await tester.pump(const Duration(milliseconds: 100));
    notices().flash('Item deleted');
    await tester.pump();
    await tester.pump();
    expect(_toasts, findsOneWidget);
    expect(find.text('Item deleted'), findsOneWidget);
    expect(reasons['Copied'], ToastDismissReason.replaced);
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
  });

  testWidgets('a toast whose overlay goes away closes and frees the slot', (
    tester,
  ) async {
    await pumpChat(tester);
    ToastDismissReason? reason;
    unawaited(showInPage(tester, 'Copied').then((r) => reason = r));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_toasts, findsOneWidget);

    // An app restart replaces the whole tree, overlays included.
    await tester.pumpWidget(const SizedBox());
    expect(reason, ToastDismissReason.replaced);
    await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
    await tester.pumpAndSettle();
    notices().flash('Item deleted');
    await tester.pump();
    await tester.pump();
    expect(_toasts, findsOneWidget);
    expect(find.text('Item deleted'), findsOneWidget);
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
  });
}
