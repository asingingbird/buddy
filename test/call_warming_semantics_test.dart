import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';

/// A call whose state the test sets; it starts, resumes and pauses nothing.
class _Call extends CallController {
  _Call(this.initial);
  final CallState initial;
  @override
  CallState build() => initial;
  @override
  Future<void> start({String language = 'en'}) async {}
  @override
  void resume() {}
  @override
  void pause({bool hidden = false}) {}
}

Iterable<SemanticsNode> _all(SemanticsNode node) sync* {
  yield node;
  final children = <SemanticsNode>[];
  node.visitChildren((child) {
    children.add(child);
    return true;
  });
  for (final child in children) {
    yield* _all(child);
  }
}

/// CALL-59.2 A (owner, 2026-11-30): Call's circle keeps its Warming up…
/// label, read when the screen reader focuses it, but is no live region:
/// the microphone already records while it shows (the speech service
/// buffers for the recognizer, echo cancellation off), so a screen reader
/// announcing it by itself would be heard in the learner's first turn.
void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('the warming circle is labelled Warming up but not '
        'announced by itself (${locale.languageCode})', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(IdleCallSpeech()),
          callProvider.overrideWith(
            () => _Call(
              const CallState(phase: CallPhase.listening, warmingUp: true),
            ),
          ),
        ],
      );
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const CallScreen(),
          locale: locale,
          theme: AppTheme.light(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() => pumpEventQueue(times: 30));
      await tester.pump();
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final root = tester
          .binding
          .renderViews
          .first
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!;
      final warming = [
        for (final node in _all(root))
          if (node.getSemanticsData().label.contains(l10n.voiceWarmingUp)) node,
      ];
      expect(
        warming,
        isNotEmpty,
        reason: 'the circle still says Warming up when focused',
      );
      for (final node in warming) {
        expect(
          node.getSemanticsData().flagsCollection.isLiveRegion,
          isFalse,
          reason: 'a live region is spoken at once, into the open microphone',
        );
      }

      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.runAsync(db.close);
      semantics.dispose();
    });
  }
}
