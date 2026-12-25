import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_history_card.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/kokoro_languages.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';
import 'support/tooltip_finder.dart';

/// OCR finished with [text] extracted.
class _Recognized extends OcrToolController {
  _Recognized(this.text);
  final String text;

  @override
  OcrToolState build() => ocrToolStateOf(
    imageBytes: Uint8List.fromList(
      image.encodePng(image.Image(width: 40, height: 40)),
    ),
    phase: OcrPhase.done,
    blocks: [
      [text],
    ],
  );
}

/// Answers availability the way a Kokoro-only install does: English is
/// available on device, every other language needs a cloud voice.
class _KokoroOnly implements SpeechService {
  final checkedLanguages = <String>[];
  final spoken = <String>[];

  /// A reading that goes on until it is stopped, when set.
  StreamController<TtsEvent>? speaking;

  @override
  String detectReadAloudLanguage(String text) =>
      detectReadAloudTextLanguage(text);

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async {
    checkedLanguages.add(language);
    return hasOnDeviceReadAloud(language)
        ? const SpeechAvailability.available('on-device')
        : const SpeechAvailability.unavailable(SpeechRemedy.useCloudVoice);
  }

  @override
  Stream<TtsEvent> speak(
    String text, {
    String? localeId,
    String? instruct,
    bool updateChatFallback = false,
  }) {
    spoken.add(text);
    return speaking?.stream ?? const Stream.empty();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late _KokoroOnly speech;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    speech = _KokoroOnly();
  });
  tearDown(() => db.close());

  Future<ProviderContainer> pumpOcr(WidgetTester tester, String text) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(speech),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
        ocrToolControllerProvider.overrideWith(() => _Recognized(text)),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('Read speaks the extracted English text', (tester) async {
    const text =
        'Meeting notes: ship the release on Friday and update the docs.';
    await pumpOcr(tester, text);

    // In the card's bar, above its picture.
    await tester.ensureVisible(findTooltip('Read'));
    await tester.pump();
    await tester.tap(findTooltip('Read'));
    await tester.pumpAndSettle();

    expect(speech.checkedLanguages, ['en']);
    expect(speech.spoken, [text]);
  });

  testWidgets('Read on Chinese text warns, on every tap, that Kokoro reads '
      'English only', (tester) async {
    const message =
        'Kokoro, the on-device voice, reads English only. For Chinese, '
        'choose a cloud read-aloud model in Settings → Voice & speech.';
    final container = await pumpOcr(tester, '会议记录：周五发布新版本并更新文档。');
    // Over two lines in the toast: it says the short text, the centre keeps
    // the whole one; the toast has no button to the setting (owner,
    // 2026-11-13, TOAST-2 A).
    final toast = find.text(
      "Kokoro can't read Chinese. Choose a cloud read-aloud model.",
    );

    // In the card's bar, above its picture.
    await tester.ensureVisible(findTooltip('Read'));
    await tester.pump();
    await tester.tap(findTooltip('Read'));
    await tester.pumpAndSettle();
    expect(toast, findsOneWidget);
    expect(find.text('Voice & speech'), findsNothing);
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(toast, findsNothing);

    // A second tap warns again rather than staying silent.
    // In the card's bar, above its picture.
    await tester.ensureVisible(findTooltip('Read'));
    await tester.pump();
    await tester.tap(findTooltip('Read'));
    await tester.pumpAndSettle();
    expect(toast, findsOneWidget);

    expect(speech.checkedLanguages, ['zh', 'zh']);
    expect(speech.spoken, isEmpty);
    // The notification centre keeps one copy, with the same way out.
    final notice = container.read(notificationServiceProvider).single;
    expect(notice.message, message);
    expect(notice.action, NotificationAction.voiceSettings);
    expect(notice.action!.location, '/settings/voice');
    expect(findTooltip('Read'), findsOneWidget);
  });

  testWidgets("a read card's bar: every action a circle icon button, Read's "
      'Stop the circle Stop, and Copy all confirming with a green check '
      '(XC-69.4 A)', (tester) async {
    final copied = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    speech.speaking = StreamController<TtsEvent>();
    // Closed without waiting on a reader the test may have left.
    addTearDown(() => unawaited(speech.speaking!.close()));
    await pumpOcr(tester, 'Meeting notes: ship on Friday.');
    final card = find.byType(OcrHistoryCard);
    Finder action(String tooltip) => find.descendant(
      of: card,
      matching: find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == tooltip,
      ),
    );
    expect(
      find.descendant(of: card, matching: find.byType(MessageActionButton)),
      findsNothing,
      reason: 'no message chip, with its rounded-square highlight',
    );
    for (final tooltip in [
      'Detected text',
      'Read',
      'Copy all',
      'Save',
      'Run again',
    ]) {
      expect(action(tooltip), findsOneWidget, reason: tooltip);
    }
    expect(tester.widget<IconButton>(action('Read')).iconSize, 20);

    await tester.ensureVisible(action('Copy all'));
    await tester.tap(action('Copy all'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(copied, ['Meeting notes: ship on Friday.']);
    expect(action('Copied'), findsOneWidget);
    final check = tester.widget<Icon>(
      find.descendant(
        of: action('Copied'),
        matching: find.byIcon(AppIcons.statusCheck),
      ),
    );
    expect(check.color, AppColors.systemGreen);
    await tester.pump(const Duration(seconds: 2));
    expect(action('Copy all'), findsOneWidget);

    await tester.tap(action('Read'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      find.descendant(of: card, matching: find.byType(CircleStopButton)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.byType(MessageActionStop)),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox());
  });
}
