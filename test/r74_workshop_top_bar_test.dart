import 'dart:io';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart'
    show WorkshopTarget;
import 'package:buddy/features/agents/workshop/workshop_layout.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Round 74: the owner's requests 24 to 27 (2026-11-16) for the Workshop's
/// top bar: New session at its left as in Chat and Draw (24), a split or
/// unified layout button on a wide screen (25), an introduction the first
/// time it opens (26), and Chat's top bar with no title, the options and
/// model centred, and Working on over the message box (27).

/// No helper turn is asked for here.
class _Llm extends Fake implements LlmService {}

/// Attachments written under a temporary app directory.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

// The settings keys, spelled out: the same as the app's.
const _introSeen = 'workshop.introSeen';
const _unifiedView = 'workshop.unifiedView';

void main() {
  late AppDatabase db;
  late Directory root;
  final containers = <ProviderContainer>[];

  setUp(() async {
    root = Directory.systemTemp.createTempSync('r74-workshop');
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    db = AppDatabase(NativeDatabase.memory());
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
  });

  tearDown(() async {
    for (final c in containers) {
      c.dispose();
    }
    containers.clear();
    await db.close();
    ActivityRegistry.instance.reset();
    root.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  /// The stored value of setting [key].
  Future<bool?> setting(WidgetTester tester, ProviderContainer c, String key) =>
      tester.runAsync<bool?>(() => c.read(settingsRepoProvider).getBool(key));

  /// A new Workshop session in a [size] window: the tool's ([inTab]) or Edit
  /// with AI's page. Unless [introSeen] is false, the introduction was read
  /// on an earlier open.
  Future<ProviderContainer> open(
    WidgetTester tester, {
    Size size = _phone,
    bool inTab = true,
    bool introSeen = true,
    bool settled = true,
    Locale locale = const Locale('en'),
    Widget? screen,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
      ],
    );
    containers.add(c);
    await tester.runAsync(() async {
      if (introSeen) {
        await c.read(settingsRepoProvider).setBool(_introSeen, true);
      }
      // As the app's start does, before anything shows.
      await c.read(workshopUnifiedViewProvider.notifier).load();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        screen ?? WorkshopScreen(inTab: inTab),
        locale: locale,
      ),
    );
    if (settled) {
      await settle(tester);
    } else {
      await tester.pump();
    }
    return c;
  }

  group('24: New session at the left of the top bar', () {
    testWidgets('in the tool, right after History, as in Chat', (tester) async {
      await open(tester);
      final history = tester.getRect(findTooltip('History'));
      final add = tester.getRect(findTooltip('New session'));
      expect(add.left, greaterThanOrEqualTo(history.right));
      expect(add.right, lessThan(_phone.width / 2));
      expect(
        add.right,
        lessThanOrEqualTo(tester.getRect(find.byType(WorkshopOptionsBar)).left),
      );
    });

    testWidgets('on Edit with AI, right after Back', (tester) async {
      await open(tester, inTab: false, size: _desktop);
      final back = tester.getRect(find.byType(TopBarBackButton));
      final add = tester.getRect(findTooltip('New session'));
      expect(add.left, greaterThanOrEqualTo(back.right));
      expect(add.right, lessThan(_desktop.width / 4));
    });

    // The editor's agent, unsaved: New session there starts again on it,
    // not on New agent; the tool's own New session starts with no target.
    testWidgets('on Edit with AI, New session keeps the editor\'s agent', (
      tester,
    ) async {
      await open(
        tester,
        size: _desktop,
        screen: WorkshopScreen.forAgent(
          draft: const Agent(
            id: 'draft',
            name: 'Coach',
            surface: AgentSurface.chat,
          ),
        ),
      );
      expect(find.text('Working on: Coach'), findsOneWidget);
      await tester.tap(findTooltip('New session'));
      await settle(tester);
      expect(find.text('Working on: Coach'), findsOneWidget);
      expect(find.text('Working on: New agent'), findsNothing);
    });

    // From a session on an agent, so the line changes (AGT-59 line 13).
    testWidgets('in the tool, New session starts on New agent', (tester) async {
      await tester.runAsync(
        () => AgentRepo(db).upsert(
          const Agent(id: 'coach', name: 'Coach', surface: AgentSurface.chat),
        ),
      );
      await open(
        tester,
        screen: const WorkshopScreen(
          inTab: true,
          target: WorkshopTarget('agent', 'coach'),
        ),
      );
      expect(find.text('Working on: Coach'), findsOneWidget);
      await tester.tap(findTooltip('New session'));
      await settle(tester);
      expect(find.text('Working on: New agent'), findsOneWidget);
      expect(find.text('Working on: Coach'), findsNothing);
    });
  });

  group('25: split or unified layout on a wide screen', () {
    testWidgets('the button sits before Search, switches and is remembered', (
      tester,
    ) async {
      var c = await open(tester, size: _desktop);
      // Split: no Conversation/Changes tabs; the button offers Unified.
      expect(find.byType(SegmentedButton<bool>), findsNothing);
      final toUnified = findTooltip('Unified view');
      expect(toUnified, findsOneWidget);
      expect(
        tester.getRect(toUnified).right,
        lessThanOrEqualTo(
          tester.getRect(find.byType(FollowingListSearchButton)).left,
        ),
      );

      await tester.tap(toUnified);
      await settle(tester);
      expect(find.byType(SegmentedButton<bool>), findsOneWidget);
      expect(findTooltip('Split view'), findsOneWidget);
      expect(await setting(tester, c, _unifiedView), isTrue);

      // Opened again (a restart: a new Buddy on the same data): one pane
      // with tabs from the first frame, never split first.
      c = await open(tester, size: _desktop, settled: false);
      expect(find.byType(SegmentedButton<bool>), findsOneWidget);
      expect(find.byType(VerticalDivider), findsNothing);
      await settle(tester);
      await tester.tap(findTooltip('Split view'));
      await settle(tester);
      expect(find.byType(SegmentedButton<bool>), findsNothing);
      expect(await setting(tester, c, _unifiedView), isFalse);
    });

    testWidgets('a narrow window has no such button', (tester) async {
      await open(tester);
      expect(findTooltip('Unified view'), findsNothing);
      expect(findTooltip('Split view'), findsNothing);
      expect(find.byType(SegmentedButton<bool>), findsOneWidget);
    });

    testWidgets('900 px splits and offers the button; 899 px does neither', (
      tester,
    ) async {
      await open(tester, size: const Size(900, 800));
      expect(findTooltip('Unified view'), findsOneWidget);
      expect(find.byType(SegmentedButton<bool>), findsNothing);
      await open(tester, size: const Size(899, 800));
      expect(findTooltip('Unified view'), findsNothing);
      expect(find.byType(SegmentedButton<bool>), findsOneWidget);
    });
  });

  // What CALL-36.2 pinned while the Workshop had a title: on a 320 px phone
  // nothing in its top bar overlaps, at large OS text too.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final scale in const [1.3, 2.0]) {
      for (final inTab in const [true, false]) {
        testWidgets('320×640 ${locale.languageCode} ×$scale '
            '${inTab ? 'tool' : 'Edit with AI'}: the top bar\'s buttons do '
            'not overlap', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await open(
            tester,
            size: const Size(320, 640),
            inTab: inTab,
            locale: locale,
          );
          expect(tester.takeException(), isNull);
          final l10n = lookupAppLocalizations(locale);
          final rects = [
            for (final f in [
              inTab
                  ? findTooltip(l10n.chatHistory)
                  : find.byType(TopBarBackButton),
              findTooltip(l10n.workshopNewSession),
              find.byType(FoldedCapabilityButton),
              find.byType(FollowingListSearchButton),
              findTooltip(l10n.chatOutline),
            ])
              tester.getRect(f),
          ];
          for (var i = 0; i < rects.length; i++) {
            for (var j = i + 1; j < rects.length; j++) {
              expect(
                rects[i].overlaps(rects[j]),
                isFalse,
                reason: '${rects[i]} and ${rects[j]}',
              );
            }
          }
        });
      }
    }
  }

  group('26: the introduction the first time the Workshop opens', () {
    testWidgets('shown once, closed by Got it', (tester) async {
      final c = await open(tester, introSeen: false);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('What the Workshop is for'), findsOneWidget);
      expect(find.textContaining('builds and improves'), findsOneWidget);
      expect(find.textContaining('tap Apply'), findsOneWidget);
      expect(find.textContaining('use Chat for those'), findsOneWidget);

      await tester.tap(find.text('Got it'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(await setting(tester, c, _introSeen), isTrue);

      // Opened again on the same data: not shown.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        l10nProviderHost(c, const WorkshopScreen(inTab: true)),
      );
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('also when Edit with AI opens it first, in Chinese', (
      tester,
    ) async {
      tester.view.physicalSize = _phone;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(_Llm()),
        ],
      );
      containers.add(c);
      await tester.pumpWidget(
        l10nProviderHost(c, const WorkshopScreen(), locale: const Locale('zh')),
      );
      await settle(tester);
      expect(find.text('工坊是做什么的'), findsOneWidget);
      expect(find.text('知道了'), findsOneWidget);
    });
  });

  group('27: Chat\'s top bar, Working on over the message box', () {
    for (final size in [_phone, _desktop]) {
      testWidgets('${size.width.toInt()} px: no title, bars centred', (
        tester,
      ) async {
        await open(tester, size: size);
        final bar = find.byType(AppBar);
        expect(
          find.descendant(of: bar, matching: find.text('Workshop')),
          findsNothing,
        );
        final model = find.descendant(
          of: bar,
          matching: find.byType(ScrollableModelBar),
        );
        final options = find.descendant(
          of: bar,
          matching: find.byType(WorkshopOptionsBar),
        );
        expect(model, findsOneWidget);
        expect(options, findsOneWidget);
        expect(tester.getRect(model).center.dx, closeTo(size.width / 2, 1));
        expect(tester.getRect(options).center.dx, closeTo(size.width / 2, 1));
        // The options bar shares the buttons' row; the model is under it.
        final add = tester.getRect(findTooltip('New session'));
        expect(tester.getRect(options).center.dy, closeTo(add.center.dy, 2));
        expect(tester.getRect(model).top, greaterThan(add.bottom));

        final workingOn = find.text('Working on: New agent');
        expect(workingOn, findsOneWidget);
        expect(find.descendant(of: bar, matching: workingOn), findsNothing);
        final box = tester.getRect(find.byType(ChatInputBar));
        final line = tester.getRect(workingOn);
        expect(line.bottom, lessThanOrEqualTo(box.top));
        expect(box.top - line.bottom, lessThan(16));
        expect(line.center.dx, closeTo(box.center.dx, 1));
      });
    }

    testWidgets('Working on still picks what to work on', (tester) async {
      await open(tester);
      expect(find.text('New agent'), findsNothing);
      await tester.tap(find.text('Working on: New agent'));
      await settle(tester);
      expect(find.text('New agent'), findsOneWidget);
    });

    testWidgets('a phone folds the options into one button, as Chat', (
      tester,
    ) async {
      await open(tester);
      expect(
        find.descendant(
          of: find.byType(WorkshopOptionsBar),
          matching: findTooltip('Model settings'),
        ),
        findsOneWidget,
      );
    });
  });
}
