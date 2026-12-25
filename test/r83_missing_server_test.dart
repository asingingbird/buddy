import 'dart:async';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_history_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/config/config_service_provider.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:buddy/ui/widgets/scroll_column.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// The owner's answer to REG-276 line 2 (2026-11-18): in an agent's editor,
/// a server the agent names that isn't set up on this device shows the name
/// Buddy kept when its delete was committed (after the Undo window), greyed,
/// with "Not added" under it; its switch greyed but showing the agent's
/// saved On or Off, Edit greyed, and Remove still working, in an enabled
/// row's colour. A server Buddy kept no name for still reads "MCP server ·
/// 4e5f"; two kept names alike read apart by the end of their ids; a server
/// set up again shows its own title; a restart keeps the names. History and
/// the Workshop's Changes name a deleted server the same way in their
/// settings diffs; a proposal's own row for it leaves with it (owner,
/// 2026-11-18, REG-276.23 A).
///
/// Each runs through the real Settings › MCP servers Delete, its Undo toast
/// and the real agent editor, on a database file a restart reopens.
const _notAdded = {'en': 'Not added', 'zh': '未添加'};
const _sizes = [Size(390, 844), Size(360, 800)];

/// `mcp:<id>` ids as Settings makes them; the last 4 characters read apart.
const _notionId = 'mcp-0a1b2c3d4e5f';
const _twinId = 'mcp-9f8e7d6c5b4a';
const _githubId = 'mcp-111122223333';
const _strangerId = 'mcp-77aa88bb99cc';

/// Set up on device B only: a Replace restore of A's backup removes it.
const _linearId = 'mcp-aaaa11112222';

/// A name device B kept when it deleted a server before.
const _jiraKey = '${_keptPrefix}mcp-ccccddddeeee';
const _passphrase = 'Tr0ubad0ur&3';
const _keptPrefix = 'mcp.deletedServerName.';

String _notionName(String lang) => lang == 'en' ? 'Notion' : '笔记服务器';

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

/// Settings whose writes of a kept name wait for [names]: a commit held
/// between deleting the server and keeping its name.
class _GatedSettings extends SettingsRepo {
  _GatedSettings(super.db);

  final names = Completer<void>();

  @override
  Future<void> setString(String key, String value) async {
    if (key.startsWith(_keptPrefix)) await names.future;
    return super.setString(key, value);
  }
}

/// MCP servers whose restore fails once it has removed one: as the database
/// refusing a later write in the restore's transaction.
class _FailingMcpRepo extends McpServerRepo {
  _FailingMcpRepo(super.db);

  var _removed = false;

  @override
  Future<void> delete(String id) async {
    await super.delete(id);
    _removed = true;
  }

  @override
  Future<void> switchOff(Set<String> ids) {
    if (_removed) throw StateError('the restore fails part-way');
    return super.switchOff(ids);
  }
}

/// Settings whose kept names of deleted servers come only once [names]
/// completes.
class _SlowSettings extends SettingsRepo {
  _SlowSettings(super.db);

  final names = Completer<void>();

  @override
  Future<Map<String, String>> entriesWithPrefix(String prefix) async {
    if (prefix == _keptPrefix) await names.future;
    return super.entriesWithPrefix(prefix);
  }
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// One device: its database file, which a restart opens again, and its
/// key store.
class _Device {
  _Device(this.file);

  final File file;
  final keys = _Keys();
  late AppDatabase db;
  late ProviderContainer c;

  void open({
    SettingsRepo Function(AppDatabase db)? settings,
    McpServerRepo Function(AppDatabase db)? mcp,
  }) {
    db = AppDatabase(NativeDatabase(file));
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        if (settings != null)
          settingsRepoProvider.overrideWithValue(settings(db)),
        if (mcp != null) mcpServerRepoProvider.overrideWithValue(mcp(db)),
      ],
    );
  }

  Future<void> close() async {
    c.dispose();
    await db.close();
  }
}

McpServerConfig _server(String id, String title, {int day = 1}) =>
    McpServerConfig(
      id: id,
      title: title,
      url: 'https://$id.invalid/mcp',
      createdAt: DateTime(2026, 11, day),
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
}

/// Pumps, letting the database run, until [done] holds.
Future<void> _until(WidgetTester tester, Future<bool> Function() done) async {
  for (var i = 0; i < 60; i++) {
    if (await tester.runAsync(done) ?? false) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The settings that keep deleted servers' names, as stored.
Future<Map<String, String>> _kept(WidgetTester tester, _Device d) async =>
    (await tester.runAsync(
      () => d.c.read(settingsRepoProvider).entriesWithPrefix(_keptPrefix),
    ))!;

/// Saves [servers] and an agent naming [tools]; the agent as saved.
Future<Agent> _setUp(
  WidgetTester tester,
  _Device d,
  String lang, {
  List<McpServerConfig> servers = const [],
  required Map<String, bool> tools,
  bool temperature = false,
}) async => (await tester.runAsync(() async {
  for (final s in servers) {
    await d.c.read(mcpServerRepoProvider).upsert(s);
  }
  await d.c.read(providersControllerProvider.future);
  await d.c.read(agentRegistryProvider.future);
  final saved = await d.c
      .read(agentLoaderProvider)
      .saveAgent(
        Agent(
          id: 'row-agent',
          name: lang == 'en' ? 'Research assistant' : '研究助手',
          surface: AgentSurface.chat,
          settings: AgentSettings(
            tools: tools,
            temperatureSet: temperature,
            temperature: temperature ? 0.5 : null,
          ),
        ),
      );
  await d.c.read(agentsProvider.future);
  return saved;
}))!;

/// The app on [d] at [location]: Settings › MCP servers, the agent
/// editor on [agent], its History, and the Workshop's Changes on
/// [proposal], with the app's toasts (the Undo of a delete).
Future<GoRouter> _pumpApp(
  WidgetTester tester,
  _Device d,
  String lang,
  Size size, {
  required Agent agent,
  String location = McpServersScreen.route,
  ProposalPart? proposal,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: McpServersScreen.route,
        builder: (_, _) => const McpServersScreen(),
      ),
      GoRoute(
        path: '/settings/mcp/server/:id',
        builder: (_, s) =>
            Scaffold(body: Text('server page ${s.pathParameters['id']}')),
      ),
      // Under a page of its own, which Save pops back to.
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(body: Text('home')),
        routes: [
          GoRoute(
            path: 'editor',
            builder: (_, _) => AgentEditorScreen(agent: agent),
          ),
        ],
      ),
      GoRoute(
        path: '/history',
        builder: (_, _) => AgentHistoryScreen.agent(agent: agent),
      ),
      GoRoute(
        path: '/changes',
        builder: (_, _) => Scaffold(
          body: ChangesPane(
            proposal: proposal,
            onApply: (_) async {},
            onDiscard: () {},
            onOpenInEditor: (_) {},
          ),
        ),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: d.c,
      child: RepaintBoundary(
        key: _app,
        child: MaterialApp.router(
          theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          routerConfig: router,
          locale: Locale(lang),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) =>
              NotificationToastScope(router: router, child: child!),
        ),
      ),
    ),
  );
  await _settle(tester);
  return router;
}

/// Deletes server [id] ([title]) as the user does in Settings › MCP
/// servers: Delete, then Delete in the question; then either Undo on the
/// toast, or the toast's eight seconds pass and the delete is committed.
Future<void> _delete(
  WidgetTester tester,
  _Device d,
  GoRouter router,
  AppLocalizations l10n,
  String id,
  String title, {
  bool undo = false,
}) async {
  router.go(McpServersScreen.route);
  await _settle(tester);
  // Oldest first: of two alike, the first is the older.
  // The row's ⋮, then its Delete (owner, 2026-11-19, MENU-1 A).
  await tester.tap(findTooltip(l10n.moreActionsNamed(title)).first);
  await tester.pumpAndSettle();
  await tester.tap(find.text(l10n.actionDelete));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, l10n.mcpSettingsDelete));
  await _settle(tester);
  expect(d.c.read(pendingMcpRemovalsProvider), contains(id));
  if (undo) {
    await tester.tap(find.text(d.c.read(appLocalizationsProvider).actionUndo));
    await _settle(tester);
  } else {
    await tester.pump(const Duration(seconds: 9));
    await _settle(tester);
  }
  await _until(
    tester,
    () async =>
        !d.c.read(pendingMcpRemovalsProvider).contains(id) &&
        (undo || await d.c.read(mcpServerRepoProvider).byId(id) == null),
  );
  expect(d.c.read(pendingMcpRemovalsProvider), isNot(contains(id)));
  final left = await tester.runAsync(
    () => d.c.read(mcpServerRepoProvider).byId(id),
  );
  expect(left, undo ? isNotNull : isNull, reason: 'undo=$undo');
}

/// Opens the agent editor and brings its MCP SERVERS section, down to its
/// the servers' Add from library, into view.
Future<void> _openEditor(
  WidgetTester tester,
  GoRouter router,
  AppLocalizations l10n,
) async {
  router.go('/editor');
  await _settle(tester);
  await tester.scrollUntilVisible(
    find.text(l10n.agentAddMcpServer).last,
    300,
    scrollable: find
        .descendant(
          of: find.byType(ScrollColumn).first,
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await _settle(tester);
}

Finder _row(String title) => find.widgetWithText(ListTile, title);

Finder _button(String row, String tooltip) => find.descendant(
  of: _row(row),
  matching: find.byWidgetPredicate(
    (widget) => widget is IconButton && widget.tooltip == tooltip,
  ),
);

AppSwitch _switch(WidgetTester tester, String row) => tester.widget<AppSwitch>(
  find.descendant(of: _row(row), matching: find.byType(AppSwitch)),
);

/// The colour [button]'s icon is painted in.
Color? _painted(WidgetTester tester, Finder button) => tester
    .widget<RichText>(
      find.descendant(of: button, matching: find.byType(RichText)),
    )
    .text
    .style
    ?.color;

/// Around the app [_pumpApp] pumps, to read what is painted.
final _app = GlobalKey();

/// The red, green and blue painted at [at] (logical pixels).
Future<List<int>> _pixel(WidgetTester tester, Offset at) async {
  final boundary =
      _app.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final layer = boundary.debugLayer! as OffsetLayer;
  return (await tester.runAsync(() async {
    final image = await layer.toImage(
      Rect.fromLTWH(at.dx.roundToDouble(), at.dy.roundToDouble(), 1, 1),
    );
    final data = await image.toByteData();
    image.dispose();
    return data!.buffer.asUint8List().sublist(0, 3);
  }))!;
}

/// [row]'s switch track as painted, on the side away from its thumb.
Future<List<int>> _track(WidgetTester tester, String row, {required bool on}) {
  final r = tester.getRect(
    find.descendant(of: _row(row), matching: find.byType(Switch)),
  );
  return _pixel(
    tester,
    Offset(on ? r.left + r.width / 4 : r.right - r.width / 4, r.center.dy),
  );
}

/// How far apart a colour's channels are: 0 for a grey.
int _tint(List<int> rgb) =>
    rgb.reduce((a, b) => a > b ? a : b) - rgb.reduce((a, b) => a < b ? a : b);

/// The owner's row for a server not added on this device, named [name]
/// ([on]: the agent's saved choice), beside [setUp], a server that is: grey,
/// "Not added" under it on one line, the switch showing [on] but locked,
/// Edit greyed and disabled, Remove enabled in an enabled row's colour.
/// Screen readers hear the same.
Future<void> _expectNotAddedRow(
  WidgetTester tester,
  AppLocalizations l10n,
  String lang,
  String name, {
  required bool on,
  required String setUp,
}) async {
  final row = _row(name);
  expect(row, findsOneWidget, reason: name);
  expect(tester.widget<ListTile>(row).enabled, isFalse, reason: name);
  final notAdded = find.descendant(
    of: row,
    matching: find.text(_notAdded[lang]!),
  );
  expect(notAdded, findsOneWidget, reason: name);
  final line = tester.renderObject<RenderParagraph>(
    find.descendant(of: notAdded, matching: find.byType(RichText)),
  );
  expect(line.didExceedMaxLines, isFalse, reason: name);
  expect(
    line
        .getBoxesForSelection(
          TextSelection(
            baseOffset: 0,
            extentOffset: line.text.toPlainText().length,
          ),
        )
        .map((b) => b.top)
        .toSet(),
    hasLength(1),
    reason: '$name: "Not added" on one line',
  );
  expect(
    find.descendant(of: row, matching: find.text(l10n.mcpAgentServerMissing)),
    findsNothing,
  );
  final toggle = _switch(tester, name);
  expect(toggle.value, on, reason: name);
  expect(toggle.onChanged, isNull, reason: name);
  // Greyed as painted, On or Off, where an On switch that works is the
  // accent.
  final accent = await _track(tester, setUp, on: true);
  final track = await _track(tester, name, on: on);
  expect(_tint(accent), greaterThan(80), reason: 'accent $accent');
  expect(_tint(track), lessThan(16), reason: '$name track $track');

  final edit = _button(name, l10n.agentEditMcpServer);
  final remove = _button(name, l10n.agentRemoveSkill);
  expect(tester.widget<IconButton>(edit).onPressed, isNull);
  expect(tester.widget<IconButton>(remove).onPressed, isNotNull);
  final theme = Theme.of(tester.element(row));
  expect(_painted(tester, edit), theme.disabledColor, reason: 'Edit greyed');
  expect(
    _painted(tester, edit),
    isNot(_painted(tester, _button(setUp, l10n.agentEditMcpServer))),
  );
  expect(
    _painted(tester, remove),
    _painted(tester, _button(setUp, l10n.agentRemoveSkill)),
    reason: "Remove in an enabled row's colour",
  );

  final label = l10n.agentUseMcpServer(name);
  expect(
    tester.getSemantics(
      find.descendant(of: row, matching: find.bySemanticsLabel(label)),
    ),
    isSemantics(
      label: label,
      hasToggledState: true,
      isToggled: on,
      hasEnabledState: true,
      isEnabled: false,
    ),
  );
  expect(
    tester.getSemantics(edit),
    isSemantics(
      tooltip: l10n.agentEditMcpServer,
      isButton: true,
      hasEnabledState: true,
      isEnabled: false,
    ),
  );
  expect(
    tester.getSemantics(remove),
    isSemantics(
      tooltip: l10n.agentRemoveSkill,
      isButton: true,
      hasEnabledState: true,
      isEnabled: true,
      hasTapAction: true,
    ),
  );
}

Future<void> _finish(WidgetTester tester, _Device d) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 31));
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await d.close();
  });
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('r82-dec276-'));
  tearDown(() => root.deleteSync(recursive: true));

  _Device device() => _Device(File('${root.path}/buddy.sqlite'))..open();

  for (final lang in ['en', 'zh']) {
    final l10n = lookupAppLocalizations(Locale(lang));
    final notion = _notionName(lang);
    for (final size in _sizes) {
      final at = '$lang ${size.width.toInt()}x${size.height.toInt()}';
      for (final on in [true, false]) {
        testWidgets('REG-276.2 $at: deleted while the agent has it '
            '${on ? 'on' : 'off'}: its name, greyed, Not added, the switch '
            'locked ${on ? 'On' : 'Off'}, Edit greyed, Remove works', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          final d = device();
          final agent = await _setUp(
            tester,
            d,
            lang,
            servers: [
              _server(_githubId, 'GitHub'),
              _server(_notionId, notion, day: 2),
            ],
            tools: {'mcp:$_githubId': true, 'mcp:$_notionId': on},
          );
          final router = await _pumpApp(tester, d, lang, size, agent: agent);
          await _delete(tester, d, router, l10n, _notionId, notion);
          await _openEditor(tester, router, l10n);

          await _expectNotAddedRow(
            tester,
            l10n,
            lang,
            notion,
            on: on,
            setUp: 'GitHub',
          );
          expect(find.text(l10n.mcpAgentServerUnknown('4e5f')), findsNothing);

          // The locked switch and the greyed Edit do nothing.
          await tester.tap(
            find.descendant(of: _row(notion), matching: find.byType(AppSwitch)),
          );
          await tester.tap(_button(notion, l10n.agentEditMcpServer));
          await _settle(tester);
          expect(find.byType(AgentEditorScreen), findsOneWidget);
          expect(_switch(tester, notion).value, on);

          // Remove takes the reference off the agent.
          await tester.tap(_button(notion, l10n.agentRemoveSkill));
          await _settle(tester);
          expect(_row(notion), findsNothing);
          await tester.tap(find.text(l10n.actionSave).first);
          await _settle(tester);
          expect(
            d.c.read(agentLibraryProvider).agent(agent.id)!.settings.tools,
            {'mcp:$_githubId': true},
          );
          expect(tester.takeException(), isNull);
          semantics.dispose();
          await _finish(tester, d);
        });
      }

      testWidgets('REG-276.2 $at: Undo keeps no name; the delete committed '
          'later keeps it', (tester) async {
        final d = device();
        final agent = await _setUp(
          tester,
          d,
          lang,
          servers: [
            _server(_githubId, 'GitHub'),
            _server(_notionId, notion, day: 2),
          ],
          tools: {'mcp:$_githubId': true, 'mcp:$_notionId': true},
        );
        final router = await _pumpApp(tester, d, lang, size, agent: agent);
        await _delete(tester, d, router, l10n, _notionId, notion, undo: true);
        expect(await _kept(tester, d), isEmpty);
        await _openEditor(tester, router, l10n);
        expect(tester.widget<ListTile>(_row(notion)).enabled, isTrue);
        expect(find.text(_notAdded[lang]!), findsNothing);

        await _delete(tester, d, router, l10n, _notionId, notion);
        expect(await _kept(tester, d), {'$_keptPrefix$_notionId': notion});
        await _openEditor(tester, router, l10n);
        await _expectNotAddedRow(
          tester,
          l10n,
          lang,
          notion,
          on: true,
          setUp: 'GitHub',
        );
        await _finish(tester, d);
      });

      testWidgets('REG-276.2 $at: a server Buddy kept no name for reads '
          '"MCP server · 99cc", greyed and Not added', (tester) async {
        final semantics = tester.ensureSemantics();
        final d = device();
        final agent = await _setUp(
          tester,
          d,
          lang,
          servers: [_server(_githubId, 'GitHub')],
          tools: {'mcp:$_githubId': true, 'mcp:$_strangerId': false},
        );
        final router = await _pumpApp(
          tester,
          d,
          lang,
          size,
          agent: agent,
          location: '/editor',
        );
        final fallback = l10n.mcpAgentServerUnknown('99cc');
        expect(fallback, lang == 'en' ? 'MCP server · 99cc' : 'MCP 服务器 · 99cc');
        await _openEditor(tester, router, l10n);
        await _expectNotAddedRow(
          tester,
          l10n,
          lang,
          fallback,
          on: false,
          setUp: 'GitHub',
        );
        semantics.dispose();
        await _finish(tester, d);
      });

      testWidgets('REG-276.2 $at: servers of one name, deleted or set up, '
          'read apart by the end of their ids', (tester) async {
        final d = device();
        final agent = await _setUp(
          tester,
          d,
          lang,
          servers: [
            _server(_githubId, 'GitHub'),
            _server(_notionId, notion, day: 2),
            _server(_twinId, notion, day: 3),
          ],
          tools: {
            'mcp:$_githubId': true,
            'mcp:$_notionId': true,
            'mcp:$_twinId': false,
          },
        );
        final router = await _pumpApp(tester, d, lang, size, agent: agent);
        await _delete(tester, d, router, l10n, _notionId, notion);
        // The other server of that name is still set up: the deleted one
        // already reads apart from it.
        await _openEditor(tester, router, l10n);
        expect(_row('$notion · 4e5f'), findsOneWidget);
        expect(
          tester.widget<ListTile>(_row('$notion · 4e5f')).enabled,
          isFalse,
        );
        expect(tester.widget<ListTile>(_row(notion)).enabled, isTrue);

        await _delete(tester, d, router, l10n, _twinId, notion);
        await _openEditor(tester, router, l10n);
        expect(_row(notion), findsNothing);
        final semantics = tester.ensureSemantics();
        await _expectNotAddedRow(
          tester,
          l10n,
          lang,
          '$notion · 4e5f',
          on: true,
          setUp: 'GitHub',
        );
        await _expectNotAddedRow(
          tester,
          l10n,
          lang,
          '$notion · 5b4a',
          on: false,
          setUp: 'GitHub',
        );
        semantics.dispose();

        // The first set up again (a restore brings it back) and renamed: its
        // kept name no longer stands, so the other reads by its name alone.
        final again = lang == 'en' ? 'Notion (work)' : '工作笔记服务器';
        await tester.runAsync(
          () => d.c
              .read(mcpServerRepoProvider)
              .upsert(_server(_notionId, again, day: 4)),
        );
        await _settle(tester);
        expect(tester.widget<ListTile>(_row(again)).enabled, isTrue);
        expect(find.text('$notion · 5b4a'), findsNothing);
        expect(_row(notion), findsOneWidget);
        expect(tester.widget<ListTile>(_row(notion)).enabled, isFalse);
        await _finish(tester, d);
      });

      testWidgets('REG-276.2 $at: a server set up again with the same id '
          'shows its own title', (tester) async {
        final d = device();
        final agent = await _setUp(
          tester,
          d,
          lang,
          servers: [
            _server(_githubId, 'GitHub'),
            _server(_notionId, notion, day: 2),
          ],
          tools: {'mcp:$_githubId': true, 'mcp:$_notionId': false},
        );
        final router = await _pumpApp(tester, d, lang, size, agent: agent);
        await _delete(tester, d, router, l10n, _notionId, notion);
        await _openEditor(tester, router, l10n);
        expect(_row(notion), findsOneWidget);
        expect(tester.widget<ListTile>(_row(notion)).enabled, isFalse);

        // Back with the same id (a restore brings it back), renamed.
        final again = lang == 'en' ? 'Notion (work)' : '工作笔记服务器';
        await tester.runAsync(
          () => d.c
              .read(mcpServerRepoProvider)
              .upsert(_server(_notionId, again, day: 4)),
        );
        await _settle(tester);
        expect(_row(notion), findsNothing);
        expect(tester.widget<ListTile>(_row(again)).enabled, isTrue);
        expect(
          find.descendant(
            of: _row(again),
            matching: find.text(l10n.agentMcpServerOff),
          ),
          findsOneWidget,
        );
        expect(_switch(tester, again).onChanged, isNotNull);
        expect(
          tester
              .widget<IconButton>(_button(again, l10n.agentEditMcpServer))
              .onPressed,
          isNotNull,
        );
        expect(find.text(_notAdded[lang]!), findsNothing);
        await _finish(tester, d);
      });

      testWidgets('REG-276.2 $at: a restart keeps the name', (tester) async {
        final d = device();
        final agent = await _setUp(
          tester,
          d,
          lang,
          servers: [
            _server(_githubId, 'GitHub'),
            _server(_notionId, notion, day: 2),
          ],
          tools: {'mcp:$_githubId': true, 'mcp:$_notionId': true},
        );
        final router = await _pumpApp(tester, d, lang, size, agent: agent);
        await _delete(tester, d, router, l10n, _notionId, notion);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(d.close);

        // A new start on the same database.
        d.open();
        final restarted = (await tester.runAsync(() async {
          await d.c.read(providersControllerProvider.future);
          await d.c.read(agentRegistryProvider.future);
          await d.c.read(agentsProvider.future);
          return d.c.read(agentLibraryProvider).agent(agent.id);
        }))!;
        final again = await _pumpApp(
          tester,
          d,
          lang,
          size,
          agent: restarted,
          location: '/editor',
        );
        await _openEditor(tester, again, l10n);
        final semantics = tester.ensureSemantics();
        await _expectNotAddedRow(
          tester,
          l10n,
          lang,
          notion,
          on: true,
          setUp: 'GitHub',
        );
        semantics.dispose();
        await _finish(tester, d);
      });
    }

    testWidgets('REG-276.2 $lang: History and the Workshop name a deleted '
        'server by its kept name', (tester) async {
      final d = device();
      final first = await _setUp(
        tester,
        d,
        lang,
        servers: [_server(_notionId, notion, day: 2)],
        tools: {'mcp:$_notionId': false},
        temperature: true,
      );
      // A second save keeps the first as a revision.
      final agent = (await tester.runAsync(
        () => d.c
            .read(agentLoaderProvider)
            .saveAgent(
              Agent(
                id: first.id,
                name: first.name,
                surface: AgentSurface.chat,
                settings: const AgentSettings(
                  tools: {'mcp:$_notionId': false},
                  temperatureSet: true,
                  temperature: 0.7,
                ),
              ),
            ),
      ))!;
      // The Workshop proposes a warmer agent with Notion turned on.
      d.c.listen(workshopControllerProvider, (_, _) {});
      final snapshot = AgentSchema.emitAgent(agent, includeModel: false);
      final proposal = ProposalPart(
        id: 'p',
        summary: 'Warmer',
        baseSnapshot: snapshot,
        document: {
          ...snapshot,
          'agent': {
            ...(snapshot['agent']! as Map).cast<String, Object?>(),
            'settings': {
              'temperature': 0.9,
              'tools': {'mcp:$_notionId': false},
            },
            'mcpServers': {_notionId: true},
          },
        },
      );
      final router = await _pumpApp(
        tester,
        d,
        lang,
        const Size(390, 844),
        agent: agent,
        proposal: proposal,
      );
      await _delete(tester, d, router, l10n, _notionId, notion);
      final line = l10n.agentSettingLine(
        '${l10n.agentTools} · $notion',
        l10n.agentSettingOff,
      );

      router.go('/history');
      await _settle(tester);
      await tester.tap(find.text(l10n.historySourceManual).first);
      await _settle(tester);
      expect(find.textContaining(line), findsWidgets);
      expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);

      router.go('/changes');
      await _settle(tester);
      expect(find.textContaining(line), findsWidgets);
      expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);
      // The proposal's own row for the server leaves with it, and Apply
      // won't turn it on (owner, 2026-11-18, REG-276.23 A): no row, by its
      // kept name or its id.
      await tester.tap(find.text(l10n.workshopSkillsTab(0)));
      await _settle(tester);
      expect(find.text(notion.toUpperCase()), findsNothing);
      expect(find.textContaining(_notionId.toUpperCase()), findsNothing);
      // Let the Workshop controller's first reads finish before the
      // database closes under them.
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await _finish(tester, d);
    });

    testWidgets('REG-276.2 $lang: when a delete commits, the row shows up '
        'already named, never as "MCP server · 4e5f" first', (tester) async {
      final d = _Device(File('${root.path}/gated.sqlite'));
      late _GatedSettings gated;
      d.open(settings: (db) => gated = _GatedSettings(db));
      final agent = await _setUp(
        tester,
        d,
        lang,
        servers: [
          _server(_githubId, 'GitHub'),
          _server(_notionId, notion, day: 2),
        ],
        tools: {'mcp:$_githubId': true, 'mcp:$_notionId': true},
      );
      final router = await _pumpApp(
        tester,
        d,
        lang,
        const Size(390, 844),
        agent: agent,
      );
      // Delete, then back to the agent while the Undo is offered.
      router.go(McpServersScreen.route);
      await _settle(tester);
      await tester.tap(findTooltip(l10n.moreActionsNamed(notion)).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.actionDelete));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.mcpSettingsDelete),
      );
      await _settle(tester);
      await _openEditor(tester, router, l10n);
      expect(_row(notion), findsNothing);
      // The window passes: the server is gone, its name not yet kept.
      await tester.pump(const Duration(seconds: 9));
      await _until(
        tester,
        () async =>
            await d.c.read(mcpServerRepoProvider).byId(_notionId) == null,
      );
      await _settle(tester);
      expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);
      expect(_row(notion), findsNothing);
      gated.names.complete();
      await _until(
        tester,
        () async => !d.c.read(pendingMcpRemovalsProvider).contains(_notionId),
      );
      await _settle(tester);
      expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);
      final semantics = tester.ensureSemantics();
      await _expectNotAddedRow(
        tester,
        l10n,
        lang,
        notion,
        on: true,
        setUp: 'GitHub',
      );
      semantics.dispose();
      await _finish(tester, d);
    });

    testWidgets('REG-276.2 $lang: History leaves the servers out until a '
        "deleted one's kept name has loaded", (tester) async {
      final d = _Device(File('${root.path}/slow-history.sqlite'));
      late _SlowSettings slow;
      d.open(settings: (db) => slow = _SlowSettings(db));
      // Notion was deleted here before (its name kept); the agent names it.
      await tester.runAsync(
        () => d.c
            .read(settingsRepoProvider)
            .setString('$_keptPrefix$_notionId', notion),
      );
      const tools = {'mcp:$_githubId': true, 'mcp:$_notionId': true};
      final first = await _setUp(
        tester,
        d,
        lang,
        servers: [_server(_githubId, 'GitHub')],
        tools: tools,
        temperature: true,
      );
      // A second save keeps the first as a revision.
      final agent = (await tester.runAsync(
        () => d.c
            .read(agentLoaderProvider)
            .saveAgent(
              Agent(
                id: first.id,
                name: first.name,
                surface: AgentSurface.chat,
                settings: const AgentSettings(
                  tools: tools,
                  temperatureSet: true,
                  temperature: 0.7,
                ),
              ),
            ),
      ))!;
      await _pumpApp(
        tester,
        d,
        lang,
        const Size(390, 844),
        agent: agent,
        location: '/history',
      );
      await tester.tap(find.text(l10n.historySourceManual).first);
      await _settle(tester);
      // The temperature's change shows; the servers wait for the names.
      expect(find.textContaining(l10n.chatTemperature), findsWidgets);
      expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);
      expect(find.textContaining('${l10n.agentTools} · '), findsNothing);
      slow.names.complete();
      await _settle(tester);
      expect(
        find.textContaining(
          l10n.agentSettingLine(
            '${l10n.agentTools} · $notion',
            l10n.agentSettingOn,
          ),
        ),
        findsWidgets,
      );
      expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);
      await _finish(tester, d);
    });
  }

  /// Device A's backup: GitHub set up, Notion deleted there (its name
  /// kept), with or without its [settings] section (A's kept names and
  /// agents).
  Future<File> backupOfA(WidgetTester tester, {required bool settings}) async {
    final a = _Device(File('${root.path}/a-$settings.sqlite'))..open();
    final file = File('${root.path}/a-$settings.bbk');
    await tester.runAsync(() async {
      await a.c
          .read(mcpServerRepoProvider)
          .upsert(_server(_githubId, 'GitHub'));
      await a.c
          .read(settingsRepoProvider)
          .setString('$_keptPrefix$_notionId', 'Notion');
      final plan = await a.c
          .read(configServiceProvider)
          .prepareBackup(BackupSelection(settings: settings));
      await BackupV3.write(
        file,
        passphrase: _passphrase,
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        iterations: 100000,
      );
      await a.close();
    });
    return file;
  }

  /// Device B: Linear set up and an agent that turns it and GitHub on, and a
  /// name B kept for a server it deleted before.
  Future<(_Device, Agent)> deviceB(
    WidgetTester tester, {
    McpServerRepo Function(AppDatabase db)? mcp,
  }) async {
    final b = _Device(File('${root.path}/b.sqlite'))..open(mcp: mcp);
    final agent = await _setUp(
      tester,
      b,
      'en',
      servers: [_server(_linearId, 'Linear', day: 3)],
      tools: {'mcp:$_githubId': true, 'mcp:$_linearId': true},
    );
    await tester.runAsync(
      () => b.c.read(settingsRepoProvider).setString(_jiraKey, 'Jira'),
    );
    return (b, agent);
  }

  /// Restores [file] on [b] in [mode], then starts B again; what the
  /// restore threw, if anything.
  Future<Object?> restoreOn(
    WidgetTester tester,
    _Device b,
    File file,
    ImportMode mode,
  ) async {
    final error = await tester.runAsync(() async {
      final support = Directory('${root.path}/b-support-${mode.name}')
        ..createSync();
      try {
        await b.c
            .read(configServiceProvider)
            .importBackup(
              file,
              _passphrase,
              b.db,
              mode: mode,
              restoreSecrets: false,
              supportDirectory: support,
              resolveDestinations: approveBackupDestinations,
            );
        return null;
      } on Object catch (error) {
        return error;
      } finally {
        await b.close();
      }
    });
    b.open();
    return error;
  }

  Future<List<String>> serversOn(WidgetTester tester, _Device d) async => [
    for (final s in (await tester.runAsync(
      () => d.c.read(mcpServerRepoProvider).all(),
    ))!)
      s.id,
  ];

  group('REG-276.2: restores', () {
    late PathProviderPlatform previous;
    setUp(() {
      previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
    });
    tearDown(() => PathProviderPlatform.instance = previous);

    testWidgets('a Replace restore from a backup without settings keeps the '
        'name of a server it removes, as Delete does', (tester) async {
      final l10n = lookupAppLocalizations(const Locale('en'));
      final file = await backupOfA(tester, settings: false);
      final (b, agent) = await deviceB(tester);
      expect(await restoreOn(tester, b, file, ImportMode.replace), isNull);
      expect(await serversOn(tester, b), [_githubId]);
      expect(await _kept(tester, b), {
        '$_keptPrefix$_linearId': 'Linear',
        _jiraKey: 'Jira',
      });
      // The backup has no agents: B's still names Linear, read by its name.
      final kept = (await tester.runAsync(() async {
        await b.c.read(providersControllerProvider.future);
        await b.c.read(agentRegistryProvider.future);
        await b.c.read(agentsProvider.future);
        return b.c.read(agentLibraryProvider).agent(agent.id);
      }))!;
      expect(kept.settings.tools, agent.settings.tools);
      final router = await _pumpApp(
        tester,
        b,
        'en',
        const Size(390, 844),
        agent: kept,
        location: '/editor',
      );
      await _openEditor(tester, router, l10n);
      expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);
      final semantics = tester.ensureSemantics();
      await _expectNotAddedRow(
        tester,
        l10n,
        'en',
        'Linear',
        on: true,
        setUp: 'GitHub',
      );
      semantics.dispose();
      await _finish(tester, b);
    });

    testWidgets('a Replace restore with settings keeps the file\'s names, '
        'this device\'s, and those of the servers it removes', (tester) async {
      final file = await backupOfA(tester, settings: true);
      final (b, _) = await deviceB(tester);
      expect(await restoreOn(tester, b, file, ImportMode.replace), isNull);
      expect(await serversOn(tester, b), [_githubId]);
      expect(await _kept(tester, b), {
        '$_keptPrefix$_notionId': 'Notion',
        '$_keptPrefix$_linearId': 'Linear',
        _jiraKey: 'Jira',
      });
      await tester.runAsync(b.close);
    });

    testWidgets('a Merge restore removes no server and keeps no new name', (
      tester,
    ) async {
      final file = await backupOfA(tester, settings: false);
      final (b, _) = await deviceB(tester);
      expect(await restoreOn(tester, b, file, ImportMode.merge), isNull);
      expect(
        await serversOn(tester, b),
        unorderedEquals([_githubId, _linearId]),
      );
      expect(await _kept(tester, b), {_jiraKey: 'Jira'});
      await tester.runAsync(b.close);
    });

    testWidgets('a Replace restore that fails part-way removes no server and '
        'keeps no name', (tester) async {
      final file = await backupOfA(tester, settings: false);
      final (b, _) = await deviceB(tester, mcp: _FailingMcpRepo.new);
      expect(
        await restoreOn(tester, b, file, ImportMode.replace),
        isA<StateError>(),
      );
      expect(await serversOn(tester, b), [_linearId]);
      expect(await _kept(tester, b), {_jiraKey: 'Jira'});
      await tester.runAsync(b.close);
    });
  });

  testWidgets('REG-276.2: a missing row waits for the kept names rather '
      'than show "MCP server · 4e5f" first', (tester) async {
    const lang = 'en';
    final l10n = lookupAppLocalizations(const Locale(lang));
    final d = _Device(File('${root.path}/slow.sqlite'));
    late _SlowSettings slow;
    d.open(settings: (db) => slow = _SlowSettings(db));
    // Notion was deleted here before (its name kept); the agent still names
    // it.
    await tester.runAsync(
      () => d.c
          .read(settingsRepoProvider)
          .setString('$_keptPrefix$_notionId', 'Notion'),
    );
    final agent = await _setUp(
      tester,
      d,
      lang,
      servers: [_server(_githubId, 'GitHub')],
      tools: {'mcp:$_githubId': true, 'mcp:$_notionId': true},
    );
    final router = await _pumpApp(
      tester,
      d,
      lang,
      const Size(390, 844),
      agent: agent,
      location: '/editor',
    );
    await _openEditor(tester, router, l10n);
    expect(_row('GitHub'), findsOneWidget);
    expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);
    expect(_row('Notion'), findsNothing);
    expect(find.text(l10n.agentNoMcpServers), findsNothing);

    slow.names.complete();
    await _settle(tester);
    final semantics = tester.ensureSemantics();
    await _expectNotAddedRow(
      tester,
      l10n,
      lang,
      'Notion',
      on: true,
      setUp: 'GitHub',
    );
    semantics.dispose();
    await _finish(tester, d);
  });

  testWidgets('REG-276.2: a backup carries the kept name, and a Merge '
      'restore keeps the ones this device kept too', (tester) async {
    const lang = 'en';
    final l10n = lookupAppLocalizations(const Locale(lang));
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    addTearDown(() => PathProviderPlatform.instance = previous);
    final a = device();
    final agent = await _setUp(
      tester,
      a,
      lang,
      servers: [
        _server(_githubId, 'GitHub'),
        _server(_notionId, 'Notion', day: 2),
      ],
      tools: {'mcp:$_githubId': true, 'mcp:$_notionId': true},
    );
    final router = await _pumpApp(
      tester,
      a,
      lang,
      const Size(390, 844),
      agent: agent,
    );
    await _delete(tester, a, router, l10n, _notionId, 'Notion');
    await tester.pumpWidget(const SizedBox());

    // A's backup, without keys (the names aren't secrets).
    final file = File('${root.path}/a.bbk');
    await tester.runAsync(() async {
      final plan = await a.c
          .read(configServiceProvider)
          .prepareBackup(const BackupSelection(providers: true));
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        iterations: 100000,
      );
      await a.close();
    });

    // B kept a name of its own, then merges A's backup and starts again.
    final b = _Device(File('${root.path}/b.sqlite'))..open();
    const linearKey = '${_keptPrefix}mcp-aaaabbbbcccc';
    await tester.runAsync(() async {
      await b.c.read(settingsRepoProvider).setString(linearKey, 'Linear');
      final support = Directory('${root.path}/b-support')..createSync();
      await b.c
          .read(configServiceProvider)
          .importBackup(
            file,
            'Tr0ubad0ur&3',
            b.db,
            mode: ImportMode.merge,
            restoreSecrets: false,
            supportDirectory: support,
            resolveDestinations: approveBackupDestinations,
          );
      await b.close();
    });
    b.open();
    expect(await _kept(tester, b), {
      '$_keptPrefix$_notionId': 'Notion',
      linearKey: 'Linear',
    });
    final restored = (await tester.runAsync(() async {
      await b.c.read(providersControllerProvider.future);
      await b.c.read(agentRegistryProvider.future);
      await b.c.read(agentsProvider.future);
      return b.c.read(agentLibraryProvider).agent(agent.id);
    }))!;
    final bRouter = await _pumpApp(
      tester,
      b,
      lang,
      const Size(390, 844),
      agent: restored,
      location: '/editor',
    );
    await _openEditor(tester, bRouter, l10n);
    final semantics = tester.ensureSemantics();
    await _expectNotAddedRow(
      tester,
      l10n,
      lang,
      'Notion',
      on: true,
      setUp: 'GitHub',
    );
    semantics.dispose();
    await _finish(tester, b);
  });
}
