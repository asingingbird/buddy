import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/agents/skill_markdown.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/l10n_host.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationCachePath() async => root;
}

void main() {
  const share = MethodChannel('dev.fluttercommunity.plus/share');
  for (final skill in [false, true]) {
    for (final grapheme in [
      '👩‍🏫',
      'e${'\u0301' * 8}',
      'e${'\u0301' * 150}',
    ]) {
      testWidgets(
        'mobile ${skill ? 'skill' : 'agent'} export bounds whole graphemes '
        '(${utf8.encode(grapheme).length} bytes)',
        (tester) async {
          final name = grapheme * 24;
          final db = AppDatabase(NativeDatabase.memory());
          final c = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          late Directory temp;
          final oldPaths = PathProviderPlatform.instance;
          addTearDown(() async {
            debugDefaultTargetPlatformOverride = null;
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(share, null);
            await deleteBuddyTempDir();
            PathProviderPlatform.instance = oldPaths;
            c.dispose();
            await db.close();
            await temp.delete(recursive: true);
          });
          await tester.runAsync(() async {
            temp = await Directory.systemTemp.createTemp('agent-long-export-');
            PathProviderPlatform.instance = _Paths(temp.path);
            await c.read(providersControllerProvider.future);
            await c.read(agentRegistryProvider.future);
          });
          final deliveries = <String>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(share, (call) async {
                expect(call.method, 'share');
                final arguments = call.arguments as Map;
                final path = (arguments['paths'] as List).single as String;
                expect(await File(path).exists(), isTrue);
                deliveries.add(path);
                return 'test-target';
              });
          late Future<void> exporting;
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              Consumer(
                builder: (context, ref, _) => Scaffold(
                  body: TextButton(
                    onPressed: () {
                      exporting = skill
                          ? shareSkill(
                              context,
                              ref,
                              Skill(
                                id: 's',
                                name: name,
                                instructions: 'Teach.',
                              ),
                              // Markdown, as the row's question would.
                              format: SkillShareFormat.markdown,
                            )
                          : shareAgent(
                              context,
                              ref,
                              Agent(
                                id: 'a',
                                name: name,
                                surface: AgentSurface.chat,
                              ),
                            );
                    },
                    child: const Text('Export'),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            debugDefaultTargetPlatformOverride = TargetPlatform.android;
            await tester.tap(find.text('Export'));
            await exporting;
            debugDefaultTargetPlatformOverride = null;
            expect(deliveries, hasLength(1));
            final file = File(deliveries.single);
            final basename = p.basename(file.path);
            expect(utf8.encode(basename).length, lessThanOrEqualTo(255));
            expect(basename.length, lessThanOrEqualTo(255));
            final stem = p.basenameWithoutExtension(file.path);
            if (utf8.encode(grapheme).length > 244) {
              expect(stem, 'agent');
            } else {
              expect(stem.characters.every((c) => c == grapheme), isTrue);
            }
            final text = await file.readAsString();
            expect(
              skill
                  ? SkillMarkdown.parse(text).name
                  : AgentSchema.parseAgent(AgentSchema.decode(text)).nameText,
              name,
            );
          });
        },
      );
    }
  }
}
