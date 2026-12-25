import 'dart:convert';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_images.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/settings_picker_row.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';

/// Round 73 (fifteenth-review fix round, 2026-11-16): REG-267 line 11,
/// REG-260 R6, UNC-328, UNC-330 and UNC-331.
void main() {
  group('REG-267 line 11: the approval card read in parts', () {
    Future<void> pumpCard(
      WidgetTester tester,
      ThirdPartyTool tool,
      Locale locale,
    ) async {
      final pending = PendingToolApproval(
        ToolApprovalRequest.thirdParty(tool, const {'q': 'riverpod'}),
      );
      await tester.pumpWidget(
        l10nHost(
          ListView(
            children: [
              const Text('The reply so far.'),
              McpApprovalCard(pending: pending, fontSize: 16),
            ],
          ),
          locale: locale,
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      // The waiting spinner never settles.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('the title is a heading of its own, the waiting line a '
          'live region of its own, read in order (${locale.languageCode})', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        final l10n = lookupAppLocalizations(locale);
        await pumpCard(
          tester,
          _Tool(approval: ToolApprovalPolicy.askWhenRisky, destructive: true),
          locale,
        );
        final stops = semanticsStops(tester);
        final data = [for (final n in stops) n.getSemanticsData()];
        final headers = [
          for (final d in data)
            if (d.flagsCollection.isHeader) d.label,
        ];
        expect(headers, [
          l10n.mcpApprovalTitle('Context7', 'Query Documentation'),
        ]);
        final live = [
          for (final d in data)
            if (d.flagsCollection.isLiveRegion) d.label,
        ];
        expect(live, [l10n.mcpApprovalWaiting]);
        // Word joiners are drawn between Chinese words; compare without.
        String plain(String s) => s.replaceAll('\u2060', '');
        final order = [
          for (final text in [
            'The reply so far.',
            l10n.mcpApprovalTitle('Context7', 'Query Documentation'),
            l10n.mcpApprovalMayChange,
            'riverpod',
            l10n.mcpApprovalOutsideNote,
            l10n.mcpApprovalWaiting,
            l10n.mcpApprovalAllowOnce,
          ])
            data.indexWhere((d) => plain(d.label).contains(plain(text))),
        ];
        expect(order, everyElement(greaterThanOrEqualTo(0)));
        expect([...order]..sort(), order);
        expect(order.toSet(), hasLength(order.length));
        handle.dispose();
      });
    }
  });

  group('REG-260 R6: a JPEG cannot hide its frame header from the cap', () {
    // A frame header (SOF0) of [w] × [h], three components.
    List<int> sof(int w, int h) => [
      0xFF, 0xC0, 0x00, 0x11, 0x08, //
      h >> 8, h & 0xFF, w >> 8, w & 0xFF,
      0x03, 0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01,
    ];

    /// SOI, [lead], the real 65000 × 65000 frame header, then an APP15
    /// segment (which a decoder skips) holding a fake 16 × 16 one at
    /// [fakeAt], where a walker that reads the lead as a marker with a
    /// length would land.
    Uint8List shape(List<int> lead, int fakeAt) {
      final head = [0xFF, 0xD8, ...lead, ...sof(65000, 65000)];
      const appLength = 0xFFFF;
      final bytes = Uint8List(head.length + 2 + appLength)
        ..setAll(0, head)
        ..setAll(head.length, [0xFF, 0xEF, 0xFF, 0xFF])
        ..setAll(fakeAt, sof(16, 16));
      expect(fakeAt, greaterThan(head.length + 4));
      expect(fakeAt + 19, lessThan(bytes.length));
      return bytes;
    }

    test('a 0xFF fill byte before the frame header', () {
      // FF D8 | FF FF C0 00 …: one fill byte. Read as a marker FF with
      // length C0 00, the walk would jump to 2 + 2 + 0xC000.
      final bytes = shape([0xFF], 2 + 2 + 0xC000);
      final size = imageDimensions(bytes);
      expect(size?.width, 65000);
      expect(size?.height, 65000);
      expect(mcpImageFits(bytes), isFalse);
    });

    test('several fill bytes', () {
      // Read as a marker FF with length FF FF, the walk would jump to
      // 2 + 2 + 0xFFFF.
      final bytes = shape([0xFF, 0xFF, 0xFF], 2 + 2 + 0xFFFF);
      expect(imageDimensions(bytes)?.width, 65000);
      expect(mcpImageFits(bytes), isFalse);
    });

    test('FF00 between segments is data, not a marker', () {
      // FF D8 | FF 00 | FF C0 …: read as marker 00 with length FF C0, the
      // walk would jump to 2 + 2 + 0xFFC0.
      final bytes = shape([0xFF, 0x00], 2 + 2 + 0xFFC0);
      final size = imageDimensions(bytes);
      expect(size?.width, 65000);
      expect(size?.height, 65000);
      expect(mcpImageFits(bytes), isFalse);
    });

    test('a real JPEG still reads, and one under the cap fits', () {
      final small = img.Image(width: 137, height: 61);
      final bytes = Uint8List.fromList(img.encodeJpg(small));
      expect(imageDimensions(bytes)?.width, 137);
      expect(imageDimensions(bytes)?.height, 61);
      expect(mcpImageFits(bytes), isTrue);
    });
  });

  group('UNC-331: a header claiming a side past the cap', () {
    Uint8List pngHeader(int w, int h) {
      final b = Uint8List(33)
        ..setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        ..setAll(8, [0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]);
      ByteData.sublistView(b)
        ..setUint32(16, w)
        ..setUint32(20, h);
      return b;
    }

    test('4294967295 × 4294967295 does not wrap past the cap', () {
      expect(mcpImageFits(pngHeader(0xFFFFFFFF, 0xFFFFFFFF)), isFalse);
    });

    test('a zero side is not a picture to keep', () {
      expect(mcpImageFits(pngHeader(0, 100)), isFalse);
    });

    test('a step from the loop leaves such an image out as too large', () {
      final data = base64Encode(pngHeader(0xFFFFFFFF, 0xFFFFFFFF));
      final step = mcpStepOf(
        ToolRan(
          'Context7__shot',
          query: '',
          ok: true,
          engineId: '',
          detail: '',
          serverId: 'ctx',
          toolTitle: 'Shot',
          images: [ToolImage(data: data, mime: 'image/png')],
        ),
        const {'ctx': 'Context7'},
      );
      expect(step?.images, isEmpty);
      expect(step?.imagesLeftOut, 1);
    });

    test('the cap itself still fits', () {
      expect(mcpImageFits(pngHeader(4096, 4096)), isTrue);
      expect(mcpImageFits(pngHeader(4097, 4096)), isFalse);
    });
  });

  group('UNC-330: a saved step keeps at most four images', () {
    test('a hand-made backup with 50 images restores four, the rest '
        'counted as left out', () {
      final step = ToolStep.fromJson({
        's': 'ctx',
        'sn': 'Context7',
        'tn': 'Shot',
        'ok': true,
        'img': [
          for (var i = 0; i < 50; i++) {'d': 'AAAA', 'm': 'image/png'},
        ],
        'imgOut': 1,
      })!;
      expect(step.images, hasLength(ToolStep.maxImages));
      expect(step.imagesLeftOut, 1 + 50 - ToolStep.maxImages);
    });

    test('a saved step with four or fewer is as it was', () {
      final step = ToolStep.fromJson({
        'tn': 'Shot',
        'ok': true,
        'img': [
          for (var i = 0; i < 3; i++) {'d': 'AAAA', 'm': 'image/png'},
        ],
      })!;
      expect(step.images, hasLength(3));
      expect(step.imagesLeftOut, 0);
      expect(ToolStep.fromJson(step.toJson())!.toJson(), step.toJson());
    });
  });

  group('UNC-328: a failed MCP settings write says so', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final tool = McpToolInfo(
      name: 'query-docs',
      title: 'Query Documentation',
      inputSchema: {'type': 'object'},
    );

    DebugPrintCallback? saved;

    Future<ProviderContainer> pumpPage(
      WidgetTester tester,
      String location,
      List<String> logs,
    ) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = _FailingRepo(db);
      await tester.runAsync(
        () => repo.upsert(
          McpServerConfig(
            id: 's1',
            title: 'Context7',
            url: 'https://s1.invalid/mcp',
            toolPolicy: {tool.name: tool.policy(on: true)},
            createdAt: DateTime(2026),
          ),
        ),
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          mcpServerRepoProvider.overrideWithValue(repo),
          secureKeyStoreProvider.overrideWithValue(_Keys()),
        ],
      );
      addTearDown(container.dispose);
      final router = GoRouter(
        initialLocation: location,
        routes: [
          GoRoute(
            path: McpServersScreen.route,
            builder: (_, _) => const McpServersScreen(),
          ),
          GoRoute(
            path: '${McpServersScreen.route}/server/:id',
            builder: (_, s) =>
                McpServerDetailScreen(serverId: s.pathParameters['id']!),
          ),
        ],
      );
      addTearDown(router.dispose);
      // Logs are read through debugPrint; put back before the test ends.
      saved = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await _settle(tester);
      return container;
    }

    Finder switchLabelled(String label) =>
        find.byWidgetPredicate((w) => w is AppSwitch && w.label == label);

    Future<void> expectNotice(
      WidgetTester tester,
      ProviderContainer c,
      List<String> logs,
    ) async {
      debugPrint = saved!;
      expect(tester.takeException(), isNull);
      expect(
        c.read(notificationServiceProvider).map((n) => n.message),
        contains(en.settingSaveFailed),
      );
      expect(logs.where((l) => l.contains('setting not saved')), isNotEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 31));
    }

    testWidgets("a tool's switch", (tester) async {
      final logs = <String>[];
      final c = await pumpPage(
        tester,
        '${McpServersScreen.route}/server/s1',
        logs,
      );
      final toolSwitch = switchLabelled(
        en.mcpSettingsToolOn('Query Documentation'),
      );
      await tester.ensureVisible(toolSwitch);
      await tester.tap(toolSwitch);
      await _settle(tester);
      expect(tester.widget<AppSwitch>(toolSwitch).value, isTrue);
      await expectNotice(tester, c, logs);
    });

    testWidgets("a tool's Approval", (tester) async {
      final logs = <String>[];
      final c = await pumpPage(
        tester,
        '${McpServersScreen.route}/server/s1',
        logs,
      );
      final picker = find.byType(SettingsPickerRow<ToolApprovalPolicy>);
      final pill = find.descendant(
        of: picker,
        matching: find.text(en.mcpSettingsApprovalAlwaysAsk),
      );
      await tester.ensureVisible(pill);
      await tester.tap(pill);
      await _settle(tester);
      await tester.tap(find.text(en.mcpSettingsApprovalAlwaysAllow).last);
      await _settle(tester);
      expect(
        tester.widget<SettingsPickerRow<ToolApprovalPolicy>>(picker).value,
        ToolApprovalPolicy.alwaysAsk,
      );
      await expectNotice(tester, c, logs);
    });
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

/// Every write a Settings control makes fails, as on a full disk.
class _FailingRepo extends McpServerRepo {
  _FailingRepo(super.db);

  @override
  Future<void> setToolPolicy(
    String id,
    String toolName,
    McpToolPolicy policy,
  ) async => throw StateError('disk full');
}

class _Keys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<bool> has(String keyRef) async => false;
  @override
  Future<void> delete(String keyRef) async {}
}

class _Tool implements ThirdPartyTool {
  _Tool({
    this.approval = ToolApprovalPolicy.alwaysAsk,
    this.destructive = false,
  });

  final bool destructive;

  @override
  final ToolApprovalPolicy approval;
  @override
  String get name => 'Context7__query-docs';
  @override
  String get serverId => 'ctx';
  @override
  String get serverTitle => 'Context7';
  @override
  String get toolTitle => 'Query Documentation';
  @override
  String get mcpName => 'query-docs';
  @override
  bool get readOnly => false;
  @override
  bool get fromGallery => true;
  @override
  bool get destructiveHint => destructive;
  @override
  ToolNetwork get network => ToolNetwork.thirdParty;
  @override
  ToolSpec spec(ToolContext ctx) =>
      ToolSpec(name: name, description: '', parameters: const {});
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async =>
      const ToolResult('');
}
