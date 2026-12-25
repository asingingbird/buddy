import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  const channel = MethodChannel('plugins.flutter.io/file_selector');
  for (final ambiguous in [false, true]) {
    testWidgets(
      'AGT-18 ${ambiguous ? 'ambiguous pin requires provider/model picker' : 'single matching pin imports directly'}',
      (tester) async {
        late AppDatabase db;
        late ProviderContainer c;
        late Directory temp;
        await tester.runAsync(() async {
          db = AppDatabase(NativeDatabase.memory());
          c = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          temp = await Directory.systemTemp.createTemp('agent-pin-');
          final repo = c.read(providerRepoProvider);
          for (final id in [
            'one',
            if (ambiguous) 'two',
            'wrong-kind',
            'wrong-name',
          ]) {
            await repo.upsertProvider(
              ent.Provider(
                id: id,
                name: 'Provider $id',
                kind: id == 'wrong-kind'
                    ? ProviderKind.anthropic
                    : ProviderKind.openAiCompatible,
                baseUrl: 'https://$id.example.com',
                keyRef: id,
              ),
            );
            await repo.upsertModel(
              ent.Model(
                id: 'model-$id',
                providerId: id,
                apiName: id == 'wrong-name' ? 'different' : 'shared-api',
                displayName: 'Model $id',
              ),
            );
          }
          await c.read(providersControllerProvider.future);
          await c.read(agentRegistryProvider.future);
          await File('${temp.path}/agent.bs').writeAsString('''{
          "format":"buddy.agent/1",
          "agent":{"identity":{"name":"Imported agent"},
          "instructions":"Helpful instructions",
          "model":{"name":"shared-api","kind":"openAiCompatible"}}
        }''');
        });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              channel,
              (_) async => ['${temp.path}/agent.bs'],
            );
        // PLAT-23: on Android the runner picks the file and hands Dart a copy.
        const runner = MethodChannel('incoming_file');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(runner, (call) async {
              if (call.method != 'pickFiles') return null;
              final path = '${temp.path}/agent.bs';
              return [
                {
                  'name': 'agent.bs',
                  'path': path,
                  'size': File(path).lengthSync(),
                },
              ];
            });
        addTearDown(() async {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(runner, null);
          await pumpEventQueue();
          c.dispose();
          await db.close();
          await temp.delete(recursive: true);
        });
        tester.view.physicalSize = const Size(1200, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            Consumer(
              builder: (context, ref, _) => Scaffold(
                body: TextButton(
                  onPressed: () => importAgentOrSkill(context, ref),
                  child: const Text('Open import'),
                ),
              ),
            ),
          ),
        );
        final importButton = find.widgetWithText(FilledButton, 'Import');
        await tester.tap(find.text('Open import'));
        // File selection and database reads need real time under suite load.
        for (
          var attempt = 0;
          attempt < 1200 && importButton.evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(
          importButton,
          findsOneWidget,
          reason: 'Agent import dialog did not become ready',
        );
        await tester.pumpAndSettle();
        if (ambiguous) {
          expect(tester.widget<FilledButton>(importButton).onPressed, isNull);
          expect(find.text('Any model'), findsNothing);
          expect(find.text('Not chosen'), findsOneWidget);
          await tester.tap(
            find.widgetWithText(ListTile, 'Choose a model for this agent'),
          );
          await tester.pumpAndSettle();
          expect(find.byType(ModelPickerSheet), findsOneWidget);
          // Each row names its provider, on the name's line or below it, so
          // the two models sharing one API name are told apart.
          Finder inSheet(String text) => find.descendant(
            of: find.byType(ModelPickerSheet),
            matching: find.textContaining(text, findRichText: true),
          );
          for (final text in [
            'Model one',
            'Model two',
            'Provider one',
            'Provider two',
          ]) {
            expect(inSheet(text), findsOneWidget, reason: text);
          }
          await tester.enterText(
            find.descendant(
              of: find.byType(ModelPickerSheet),
              matching: find.byType(TextField),
            ),
            'shared-api',
          );
          await tester.pumpAndSettle();
          // Search still matches the API name, which rows do not show.
          expect(inSheet('Model one'), findsOneWidget);
          expect(inSheet('Model two'), findsOneWidget);
          expect(find.textContaining('wrong-kind'), findsNothing);
          expect(find.textContaining('wrong-name'), findsNothing);
          await tester.tap(inSheet('Model two'));
          await tester.pumpAndSettle();
          expect(find.byType(ModelPickerSheet), findsNothing);
          expect(find.text('Model two · Provider two'), findsOneWidget);
        } else {
          expect(find.byType(ModelPickerSheet), findsNothing);
        }
        expect(tester.widget<FilledButton>(importButton).onPressed, isNotNull);
        await tester.runAsync(() async {
          await tester.tap(importButton);
          await pumpEventQueue();
        });
        await tester.pumpAndSettle();
        final agents = await tester.runAsync(
          () => c.read(agentRepoProvider).all(),
        );
        expect(agents, hasLength(1));
        expect(
          agents!.single.modelRef,
          ambiguous ? 'two/model-two' : 'one/model-one',
        );
      },
    );
  }
}
