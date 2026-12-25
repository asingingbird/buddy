import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';

class _Call extends CallController {
  _Call(this.initial);
  final CallState initial;
  bool redo = true;
  @override
  CallState build() => initial;
  @override
  Future<void> start({String language = 'en'}) async {}
  @override
  bool get canRedoLastTurn => redo;
  @override
  void resume() {}
  @override
  void pause({bool hidden = false}) {}
  void set(CallState s) => state = s;
}

/// REG-263 line 13: a Call control (Mute, Redo, End) that turns off while a
/// press on its caption is held must not set state during the build that
/// drops its tap (the gesture's cancel used to call setState then).
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<(AppLocalizations, _Call)> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late _Call call;
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(IdleCallSpeech()),
        callProvider.overrideWith(() {
          call = _Call(
            const CallState(
              phase: CallPhase.paused,
              turns: [CallTurn(id: 'a1', role: Role.assistant, text: 'Hello.')],
            ),
          );
          return call;
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(container, const CallScreen(), theme: AppTheme.dark()),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pump();
    container.read(callProvider);
    return (AppLocalizations.of(tester.element(find.byType(CallScreen))), call);
  }

  for (final which in ['Mute', 'Redo', 'End']) {
    testWidgets('$which turning off under a held caption press throws nothing '
        '(REG-263 line 13)', (tester) async {
      final (l10n, call) = await pump(tester);
      final caption = switch (which) {
        'Mute' => l10n.callMute,
        'Redo' => l10n.actionRedo,
        _ => l10n.callEnd,
      };
      expect(find.text(caption), findsOneWidget);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text(caption)),
      );
      // Past the tap deadline, so Mute's hint Tooltip has let the press go.
      await tester.pump(const Duration(milliseconds: 200));
      switch (which) {
        case 'Mute':
          call.set(
            const CallState(
              phase: CallPhase.idle,
              turns: [CallTurn(id: 'a1', role: Role.assistant, text: 'Hello.')],
            ),
          );
        case 'Redo':
          call.redo = false;
          // Any rebuild of the screen re-reads canRedoLastTurn.
          call.set(call.state.copyWith(muted: true));
        default:
          call.set(const CallState(phase: CallPhase.idle));
      }
      await tester.pump();
      expect(tester.takeException(), isNull);
      await gesture.up();
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }
}
