import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';

/// The owner's XC-68.2 A (2026-11-18): Call's reply and the Workshop say a
/// too-long session is to be started anew (their own New session), and
/// Call's grammar check, which reads one turn's text, gives the tools'
/// sentence. Chat keeps its own.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The owner's words for a session (XC-68.2 A).
  String session(String locale) => locale == 'zh'
      ? '当前模型放不下这么长的会话。请新建一个会话，或换用能处理更长会话的模型。'
      : 'This session is too long for the current model. Start a new '
            'session, or choose a model that handles longer sessions.';

  const tooLong = LlmError(
    LlmErrorKind.contextLengthExceeded,
    "This model's maximum context length is 8192 tokens.",
  );

  for (final locale in ['en', 'zh']) {
    final l10n = lookupAppLocalizations(Locale(locale));

    group('Call ($locale)', () {
      test('a reply the provider refuses as too long says to start a new '
          'session', () async {
        final h = CallHarness(l10n: l10n);
        addTearDown(h.dispose);
        final reply = StreamController<LlmStreamEvent>();
        addTearDown(reply.close);
        h.llm.heldReply = reply.stream;
        await h.ctl.start();
        await pumpEventQueue();
        h.speech.events.add(const SttFinal('Tell me about your weekend'));
        await pumpEventQueue();
        reply.add(const StreamError(tooLong));
        await pumpEventQueue();
        expect(h.state.error, l10n.callErrorReplyFailed(session(locale)));
        expect(h.state.error, isNot(contains(l10n.chatErrorContextTooLong)));
      });

      test('so does one whose request fails outright', () async {
        final h = CallHarness(l10n: l10n);
        addTearDown(h.dispose);
        h.llm.replyException = tooLong;
        await h.ctl.start();
        await pumpEventQueue();
        h.speech.events.add(const SttFinal('Tell me about your weekend'));
        await pumpEventQueue();
        expect(h.state.error, l10n.callErrorReplyFailed(session(locale)));
      });

      testWidgets('the grammar check gives the tools\' sentence', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: MaterialApp(
              locale: Locale(locale),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: CallBubble(
                    turn: CallTurn(
                      id: 'u',
                      role: Role.user,
                      text: 'I goed to the village yesterday.',
                      grammarFailed: true,
                      grammarError: storeError(tooLong),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Finder tooltip(String text) => find.byWidgetPredicate(
          (widget) => widget is Tooltip && widget.message == text,
        );
        expect(tooltip(l10n.toolErrorContextLength), findsOneWidget);
        expect(tooltip(l10n.chatErrorContextTooLong), findsNothing);
        expect(tooltip(session(locale)), findsNothing);
      });
    });

    test('the Workshop says to start a new session ($locale)', () {
      expect(presentWorkshopError(l10n, storeError(tooLong)), session(locale));
      // Its other errors are unchanged.
      expect(
        presentWorkshopError(
          l10n,
          storeError(const LlmError(LlmErrorKind.network, 'down')),
        ),
        l10n.errorNetwork,
      );
      expect(
        presentWorkshopError(l10n, 'chat.finish:length'),
        l10n.chatReplyLimit,
      );
    });

    test('Chat and the tools keep their own sentences ($locale)', () {
      expect(
        describeError(l10n, tooLong, context: ErrorContext.chat),
        l10n.chatErrorContextTooLong,
      );
      expect(
        presentStoredError(
          l10n,
          storeError(tooLong),
          context: ErrorContext.chat,
        ),
        l10n.chatErrorContextTooLong,
      );
      expect(
        describeError(l10n, tooLong, context: ErrorContext.tool),
        l10n.toolErrorContextLength,
      );
    });
  }
}
