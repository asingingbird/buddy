// Probe (eighteenth review, callers): round 78's StopFocusHandoff `_waiting`
// change (4ff09b8e, TOOLS-42 line 3) in the Workshop's composer, which is
// Chat's ChatInputBar. Keyboard Send, the reply ends, the user types the next
// message: where is the focus, and what does the next Space do?
import 'dart:async';
import 'dart:io';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

/// The helper's turns wait for [release]; a title answers at once.
class _Llm extends Fake implements LlmService {
  Completer<void> release = Completer<void>();
  final asked = <String>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    if (req.extraTools.isEmpty) {
      yield const TextDelta('A title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    asked.add('turn');
    yield const TextDelta('Working on it');
    await release.future;
    yield const TextDelta(' — done.');
    yield const StreamDone(FinishReason.stop);
  }
}

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

String _describe(FocusNode? node) {
  final ctx = node?.context;
  if (ctx == null) return '$node';
  String? tip;
  var field = ctx.widget is EditableText;
  ctx.visitAncestorElements((e) {
    final w = e.widget;
    if (w is EditableText) field = true;
    if (tip == null && w is Tooltip) tip = w.message;
    if (tip == null && w is IconButton) tip = w.tooltip;
    return tip == null;
  });
  return field ? 'the message box' : (tip ?? ctx.widget.runtimeType.toString());
}

String _focus() => _describe(FocusManager.instance.primaryFocus);

void main() {
  testWidgets(
    'REG-285: Workshop keyboard Send keeps subsequent typing in the composer',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final root = Directory.systemTemp.createTempSync('zz-callers-workshop');
        final previousPathProvider = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _FakePathProvider(root.path);
        late AppDatabase db;
        final llm = _Llm();
        await tester.runAsync(() async {
          db = AppDatabase(NativeDatabase.memory());
          await markWorkshopIntroSeen(db);
          final providers = ProviderRepo(db);
          await providers.upsertProvider(
            const ent.Provider(
              id: 'p1',
              name: 'P',
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://example.com',
              keyRef: 'k',
            ),
          );
          await providers.upsertModel(
            const ent.Model(
              id: 'm1',
              providerId: 'p1',
              apiName: 'm1',
              displayName: 'M1',
              caps: ent.ModelCapabilities(tools: true),
            ),
          );
          await SessionRepo(db).upsertSession(
            const SessionRow(
              id: 'w1',
              title: 'Coach',
              defaultModelRef: 'p1/m1',
              createdAt: 1,
              updatedAt: 1,
              kind: SessionKind.workshop,
            ),
          );
        });
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            llmServiceProvider.overrideWithValue(llm),
          ],
        );
        addTearDown(() async {
          if (!llm.release.isCompleted) {
            llm.release.complete();
          }
          c.dispose();
          await tester.runAsync(db.close);
          await tester.runAsync(() => root.delete(recursive: true));
          PathProviderPlatform.instance = previousPathProvider;
          ActivityRegistry.instance.reset();
          tester.view.reset();
        });
        Future<void> settle() async {
          for (var i = 0; i < 6; i++) {
            await tester.runAsync(pumpEventQueue);
            await tester.pump(const Duration(milliseconds: 50));
          }
        }

        tester.view.physicalSize = const Size(1200, 1000);
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          l10nProviderHost(c, const WorkshopScreen(sessionId: 'w1')),
        );
        await settle();
        await tester.pumpAndSettle();
        final box = find.descendant(
          of: find.byType(ChatInputBar),
          matching: find.byType(EditableText),
        );
        String text() => (tester.widget(box) as EditableText).controller.text;
        await tester.tap(box);
        await tester.pump();
        await tester.enterText(box, 'Make a coach');
        await tester.pump();
        var presses = 0;
        while (_focus() != 'Send' && presses < 15) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          presses++;
        }
        // ignore: avoid_print
        print('W: focus after $presses Tab: ${_focus()}');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await settle();
        // ignore: avoid_print
        print(
          'W: sending, turns=${llm.asked.length} box="${text()}" focus=${_focus()}',
        );
        llm.release.complete();
        await settle();
        await tester.pump(const Duration(milliseconds: 300));
        // ignore: avoid_print
        print('W: reply ended, focus=${_focus()}');
        await tester.tap(box);
        await tester.pump();
        await tester.enterText(box, 'N');
        await tester.pump();
        await tester.pump();
        // ignore: avoid_print
        print('W: after typing "N": focus=${_focus()}');
        expect(_focus(), 'the message box');
        llm.release = Completer<void>();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await settle();
        // ignore: avoid_print
        print(
          'W: after Space: turns=${llm.asked.length} box="${text()}" focus=${_focus()}',
        );
        expect(llm.asked, hasLength(1));
        expect(text(), 'N');
        llm.release.complete();
        await settle();
        await tester.pumpWidget(const SizedBox());
        await settle();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
