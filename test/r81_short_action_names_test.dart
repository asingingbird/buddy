import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/semantics_stops.dart';

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final screen in ['Draw', 'Workshop', 'Scribe']) {
      testWidgets('DOC-V11 $screen action tooltip names remain short $locale', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        await markWorkshopIntroSeen(db);
        if (screen == 'Workshop') {
          final providers = ProviderRepo(db);
          await providers.upsertProvider(
            const ent.Provider(
              id: 'p',
              name: 'P',
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://example.test',
              keyRef: 'key',
            ),
          );
          await providers.upsertModel(
            const ent.Model(
              id: 'm',
              providerId: 'p',
              apiName: 'model',
              displayName: 'Model',
              caps: ent.ModelCapabilities(tools: true),
            ),
          );
          final sessions = SessionRepo(db);
          await sessions.upsertSession(
            const SessionRow(
              id: 'workshop',
              title: 'Fixture',
              createdAt: 1,
              updatedAt: 2,
              kind: SessionKind.workshop,
            ),
          );
          for (final role in [Role.user, Role.assistant]) {
            await sessions.insertMessage(
              StoredMessage(
                id: role.name,
                sessionId: 'workshop',
                message: Message(
                  role: role,
                  parts: [TextPart('${role.name} context')],
                ),
                createdAt: role == Role.user ? 1 : 2,
              ),
            );
          }
        }
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            drawControllerProvider.overrideWith(_Draw.new),
            scribeControllerProvider.overrideWith(_Scribe.new),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        if (screen == 'Workshop') {
          await tester.runAsync(
            () => c.read(providersControllerProvider.future),
          );
        }
        tester.view.physicalSize = const Size(1280, 1800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          l10nProviderHost(c, switch (screen) {
            'Draw' => const DrawScreen(),
            'Workshop' => const WorkshopScreen(sessionId: 'workshop'),
            _ => const ScribeScreen(),
          }, locale: locale),
        );
        await tester.pumpAndSettle();
        if (screen == 'Workshop') {
          final scoped = ProviderScope.containerOf(
            tester.element(
              find.byWidgetPredicate(
                (w) => w.runtimeType.toString() == '_WorkshopRoute',
              ),
            ),
          );
          await tester.runAsync(
            () => scoped
                .read(workshopControllerProvider.notifier)
                .open('workshop'),
          );
          expect(
            scoped.read(workshopControllerProvider).messages,
            hasLength(2),
          );
          await tester.pumpAndSettle();
        }
        final rows = find.byType(MessageActions);
        expect(rows, findsWidgets);
        final tooltips = tester.widgetList<Tooltip>(
          find.descendant(of: rows, matching: find.byType(Tooltip)),
        );
        expect(tooltips, isNotEmpty);
        final labels = semanticsStops(tester).expand((n) {
          final data = n.getSemanticsData();
          return [data.tooltip, ...data.label.split('\n')];
        }).toList();
        for (final tooltip in tooltips) {
          final name = tooltip.message;
          if (name == null) continue;
          expect(labels, contains(name), reason: '$screen $name');
          expect(name, isNot(contains('context')));
        }
        handle.dispose();
      });
    }
  }
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    attempts: [
      DrawAttempt(
        id: 'result',
        request: ImageRequest(modelRef: 'p/m', prompt: 'Prompt context'),
        failure: DrawInterrupted(),
      ),
    ],
  );
}

class _Scribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'result',
        input: 'Source context',
        output: 'Result context',
        phase: ScribePhase.done,
      ),
    ],
  );
}
