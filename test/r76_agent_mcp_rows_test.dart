import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/mcp/mcp_server_status.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/scroll_column.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
}

Finder _row(String title) => find.widgetWithText(ListTile, title);
AppSwitch _switch(WidgetTester tester, String title) =>
    tester.widget<AppSwitch>(
      find.descendant(of: _row(title), matching: find.byType(AppSwitch)),
    );

Future<void> _shot(WidgetTester tester, GlobalKey key, String name) async {
  if (!const bool.fromEnvironment('R76_SHOTS')) return;
  final boundary =
      key.currentContext!.findRenderObject() as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('/tmp/r76/AgentRows76/shots/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(data!.buffer.asUint8List());
    image.dispose();
  });
}

/// REG-276.13: the editor mirrors Chat's status priority and switch rules,
/// without replacing the agent's saved choice with a temporary unavailable
/// state. All observations exercise the real editor and repository stream.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  for (final lang in ['en', 'zh']) {
    for (final size in [const Size(390, 844), const Size(1280, 1000)]) {
      testWidgets(
        'REG-276.13 $lang ${size.width.toInt()}: statuses and choices',
        (tester) async {
          final db = AppDatabase(NativeDatabase.memory());
          final keys = _Keys();
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              secureKeyStoreProvider.overrideWithValue(keys),
            ],
          );
          addTearDown(() async {
            c.dispose();
            await db.close();
          });
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final l10n = lookupAppLocalizations(Locale(lang));
          final names = lang == 'en'
              ? [
                  'Notes',
                  'Archive',
                  'Personal server',
                  'Secure server',
                  'Offline',
                ]
              : ['笔记', '存档', '个人服务器', '安全服务器', '离线'];
          final configs = [
            for (var i = 0; i < names.length; i++)
              McpServerConfig(
                id: 'mcp-$i',
                title: names[i],
                url: i == 2 ? '' : 'https://server$i.invalid/mcp',
                // Both missing address and key: address takes priority.
                authKind: i == 2 || i == 3
                    ? McpAuthKind.bearer
                    : McpAuthKind.none,
                status: i == 3 || i == 4
                    ? const McpServerStatus(error: 'network')
                    : McpServerStatus.unchecked,
                createdAt: DateTime(2026, 11, 1, i),
              ),
          ];
          final agent = (await tester.runAsync(() async {
            for (final config in configs) {
              await c.read(mcpServerRepoProvider).upsert(config);
            }
            await c.read(providersControllerProvider.future);
            await c.read(agentRegistryProvider.future);
            final saved = await c
                .read(agentLoaderProvider)
                .saveAgent(
                  Agent(
                    id: 'row-agent',
                    name: lang == 'en' ? 'Research assistant' : '研究助手',
                    surface: AgentSurface.chat,
                    settings: const AgentSettings(
                      tools: {
                        'mcp:mcp-0': true,
                        'mcp:mcp-1': false,
                        'mcp:mcp-2': true,
                        'mcp:mcp-3': true,
                        'mcp:mcp-4': true,
                      },
                    ),
                  ),
                );
            await c.read(agentsProvider.future);
            return saved;
          }))!;
          final router = GoRouter(
            initialLocation: '/editor',
            routes: [
              GoRoute(
                path: '/',
                builder: (_, _) => const SizedBox(),
                routes: [
                  GoRoute(
                    path: 'editor',
                    builder: (_, _) => AgentEditorScreen(agent: agent),
                  ),
                ],
              ),
              GoRoute(
                path: '/settings/mcp/server/:id',
                builder: (_, s) =>
                    Scaffold(body: Text('Edit ${s.pathParameters['id']}')),
              ),
            ],
          );
          addTearDown(router.dispose);
          final capture = GlobalKey();
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: c,
              child: RepaintBoundary(
                key: capture,
                child: MaterialApp.router(
                  theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
                  routerConfig: router,
                  locale: Locale(lang),
                  localizationsDelegates: appLocalizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                ),
              ),
            ),
          );
          await _settle(tester);
          await tester.scrollUntilVisible(
            _row(names.last),
            300,
            scrollable: find
                .descendant(
                  of: find.byType(ScrollColumn).first,
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await _settle(tester);

          // Ordinary on/off choices are still editable and name the choice.
          for (final i in [0, 1]) {
            final toggle = _switch(tester, names[i]);
            expect(toggle.value, i == 0);
            expect(toggle.onChanged, isNotNull);
            expect(
              find.descendant(
                of: _row(names[i]),
                matching: find.text(
                  i == 0 ? l10n.agentMcpServerOn : l10n.agentMcpServerOff,
                ),
              ),
              findsOneWidget,
            );
          }

          final missing = _switch(tester, names[2]);
          expect(tester.widget<ListTile>(_row(names[2])).enabled, isFalse);
          expect(missing.value, isFalse);
          expect(missing.onChanged, isNull);
          expect(find.text(l10n.mcpSettingsStatusNeedsAddress), findsOneWidget);
          // Disabled display must not disable the way to repair or remove it.
          for (final tooltip in [
            l10n.agentEditMcpServer,
            l10n.agentRemoveSkill,
          ]) {
            Finder button(String row) => find.descendant(
              of: _row(row),
              matching: find.byWidgetPredicate(
                (widget) => widget is IconButton && widget.tooltip == tooltip,
              ),
            );
            expect(
              tester.widget<IconButton>(button(names[2])).onPressed,
              isNotNull,
            );
            // Drawn as on an ordinary row, not in the tile's disabled grey.
            Color? painted(String row) => tester
                .widget<RichText>(
                  find.descendant(
                    of: button(row),
                    matching: find.byType(RichText),
                  ),
                )
                .text
                .style
                ?.color;
            expect(painted(names[2]), isNotNull);
            expect(painted(names[2]), painted(names[0]));
          }
          // A missing key takes precedence over Error and locks the switch
          // off, keeping the agent's choice, as in Chat's sheet (owner,
          // 2026-11-21).
          expect(find.text(l10n.mcpSettingsStatusNeedsKey), findsOneWidget);
          expect(_switch(tester, names[3]).value, isFalse);
          expect(_switch(tester, names[3]).onChanged, isNull);
          expect(find.text(l10n.mcpSettingsStatusError), findsOneWidget);
          expect(_switch(tester, names[4]).onChanged, isNotNull);
          await _shot(tester, capture, '${lang}_${size.width.toInt()}_needs');

          // A tap on its row says it needs a key and where it is added, on a
          // pop-up with only ✕ (owner, 2026-11-28, XC-72.3 A), and changes
          // nothing; the agent's On comes back once the key is supplied.
          await tester.tap(find.text(names[3]));
          await tester.pump();
          final toast = c
              .read(notificationServiceProvider.notifier)
              .pendingToast;
          expect(toast?.notice.message, l10n.mcpServerNeedsKeyNotice(names[3]));
          expect(
            toast?.notice.message,
            contains('${l10n.settingsTitle} → ${l10n.mcpSettingsTitle}'),
          );
          expect(toast?.action, isNull);
          expect(_switch(tester, names[3]).value, isFalse);
          expect(find.text(l10n.mcpSettingsStatusNeedsKey), findsOneWidget);

          await tester.runAsync(() async {
            await keys.write(configs[2].keyRef, 'address-key');
            await keys.write(configs[3].keyRef, 'server-key');
            await db.transaction(() async {
              await c
                  .read(mcpServerRepoProvider)
                  .upsert(
                    configs[2].copyWith(url: 'https://personal.invalid/mcp'),
                  );
              await c
                  .read(mcpServerRepoProvider)
                  .recordStatus(configs[3].id, McpServerStatus.unchecked);
            });
          });
          c.invalidate(mcpSecretSavedProvider(configs[2].keyRef));
          c.invalidate(mcpSecretSavedProvider(configs[3].keyRef));
          await _settle(tester);
          expect(tester.widget<ListTile>(_row(names[2])).enabled, isTrue);
          expect(_switch(tester, names[2]).value, isTrue);
          expect(_switch(tester, names[2]).onChanged, isNotNull);
          expect(_switch(tester, names[3]).value, isTrue);
          expect(_switch(tester, names[3]).onChanged, isNotNull);
          expect(find.text(l10n.mcpSettingsStatusNeedsAddress), findsNothing);
          expect(find.text(l10n.mcpSettingsStatusNeedsKey), findsNothing);
          expect(
            find.descendant(
              of: _row(names[2]),
              matching: find.text(l10n.agentMcpServerOn),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: _row(names[3]),
              matching: find.text(l10n.agentMcpServerOn),
            ),
            findsOneWidget,
          );
          await _shot(
            tester,
            capture,
            '${lang}_${size.width.toInt()}_restored',
          );

          await tester.tap(find.text(l10n.actionSave).first);
          await _settle(tester);
          expect(c.read(agentLibraryProvider).agent(agent.id)!.settings.tools, {
            'mcp:mcp-0': true,
            'mcp:mcp-1': false,
            'mcp:mcp-2': true,
            'mcp:mcp-3': true,
            'mcp:mcp-4': true,
          });
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }
}
