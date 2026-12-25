import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/privacy_notice.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/app/shell.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' hide CallTurn, Agent;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/features/tools/tools_hub_screen.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _testPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

class _TestPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _HiddenChatNav extends NavConfigNotifier {
  @override
  NavConfig build() => const NavConfig(visible: ['settings'], hidden: ['chat']);
}

/// A tool page has its back button when pushed over the Tools hub: push
/// [page] over the host's placeholder home the same way.
Future<void> _pushToolPage(WidgetTester tester, Widget page) async {
  unawaited(
    tester
        .state<NavigatorState>(find.byType(Navigator).last)
        .push(MaterialPageRoute<void>(builder: (_) => page)),
  );
  await tester.pumpAndSettle();
}

class _TestChat extends ChatController {
  @override
  String get currentSessionId => 'test_chat';
  @override
  ChatState build() => const ChatState(modelRef: 'p1/m1', webEnabled: true);
  void seedEffort(ReasoningEffort effort) =>
      state = state.copyWith(reasoningEffort: effort);
  void clearModel() => state = const ChatState();
}

class _TestVoice extends VoiceStatusController {
  @override
  VoiceStatus build() => const VoiceStatus(autoRead: true);
}

class _TestStore extends AttachmentStore {
  _TestStore(super.db);
  @override
  Future<Uint8List?> bytesOf(String id) async => _testPng;
}

class _TestDraw extends DrawController {
  @override
  DrawState build() => DrawState(
    draft: DrawDraft(
      modelRef: 'p1/m1',
      aspectRatio: kAutoImageOption,
      imageSize: kAutoImageOption,
    ),
    capabilities: const ImageCapabilities(
      aspectRatios: ['1:1', '16:9'],
      imageSizes: ['1K', '2K', '4K'],
      qualities: ImageQuality.values,
    ),
    attempts: [
      DrawAttempt(
        id: 'attempt1',
        request: const ImageRequest(modelRef: 'p1/m1', prompt: 'test drawing'),
        candidates: const [
          DrawCandidate(fileId: 'file1', mime: 'image/png', index: 0),
        ],
      ),
    ],
  );
  void clearModel() => state = DrawState(draft: const DrawDraft());
}

class _TestDrawHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => const [];
}

class _TestCall extends CallController {
  @override
  CallState build() => const CallState(
    language: 'en',
    phase: CallPhase.idle,
    turns: [CallTurn(id: 't1', role: Role.user, text: 'Hello')],
  );
}

void assertTopBarLayout(
  WidgetTester tester, {
  required double screenWidth,
  bool hasActions = true,
}) {
  final appBarFinder = find.byType(AppBar);
  expect(appBarFinder, findsOneWidget);

  final buttonsFinder = find.descendant(
    of: appBarFinder,
    matching: find.byType(IconButton),
  );
  expect(buttonsFinder, findsWidgets);

  final buttons = tester.widgetList<IconButton>(buttonsFinder).toList();
  for (var i = 0; i < buttons.length; i++) {
    final b = buttonsFinder.at(i);
    final size = tester.getSize(b);
    expect(size.width, 48.0, reason: 'button $i hit width must be 48');
    expect(size.height, 48.0, reason: 'button $i hit height must be 48');
  }
  if (find.byType(ResponsiveTopBarLayout).evaluate().isNotEmpty) {
    final rects = [
      for (var i = 0; i < buttons.length; i++)
        tester.getRect(buttonsFinder.at(i)),
    ]..sort((a, b) => a.left.compareTo(b.left));
    expect(rects.first.left, kTopBarOuterInset);
    expect(rects.last.right, screenWidth - kTopBarOuterInset);
    for (var i = 1; i < rects.length; i++) {
      expect(
        rects[i].left - rects[i - 1].right,
        greaterThanOrEqualTo(kTopBarItemGap),
      );
    }
    return;
  }

  // Leading cluster
  final leadingClusterFinder = find.descendant(
    of: appBarFinder,
    matching: find.byWidgetPredicate((w) => w is TopBarCluster && w.isLeading),
  );
  expect(leadingClusterFinder, findsOneWidget);

  final leadingButtons = find.descendant(
    of: leadingClusterFinder,
    matching: find.byType(IconButton),
  );
  final leadingCount = leadingButtons.evaluate().length;
  expect(leadingCount, greaterThanOrEqualTo(1));
  final firstRect = tester.getRect(leadingButtons.at(0));
  expect(firstRect.left, 8.0, reason: "first leading button's left edge == 8");

  for (var i = 0; i < leadingCount - 1; i++) {
    final r1 = tester.getRect(leadingButtons.at(i));
    final r2 = tester.getRect(leadingButtons.at(i + 1));
    final gap = r2.left - r1.right;
    expect(
      gap,
      4.0,
      reason: 'gap between adjacent leading buttons $i and ${i + 1} == 4',
    );
  }

  // Actions cluster
  if (hasActions) {
    final actionClusterFinder = find.descendant(
      of: appBarFinder,
      matching: find.byWidgetPredicate(
        (w) => w is TopBarCluster && !w.isLeading,
      ),
    );
    expect(actionClusterFinder, findsOneWidget);

    final actionButtons = find.descendant(
      of: actionClusterFinder,
      matching: find.byType(IconButton),
    );
    final actionCount = actionButtons.evaluate().length;
    expect(actionCount, greaterThanOrEqualTo(1));
    final lastRect = tester.getRect(actionButtons.at(actionCount - 1));
    expect(
      lastRect.right,
      screenWidth - 8.0,
      reason: "last action's right edge == screen width - 8",
    );

    for (var i = 0; i < actionCount - 1; i++) {
      final r1 = tester.getRect(actionButtons.at(i));
      final r2 = tester.getRect(actionButtons.at(i + 1));
      final gap = r2.left - r1.right;
      expect(
        gap,
        4.0,
        reason: 'gap between adjacent action buttons $i and ${i + 1} == 4',
      );
    }
  }
}

void main() {
  const testWidth = 1200.0;
  const testHeight = 800.0;
  const testSize = Size(testWidth, testHeight);

  late AppDatabase db;
  late ProviderRepo repo;
  late ProviderContainer container;
  late Directory tempDir;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('top-bar-test');
    PathProviderPlatform.instance = _TestPaths(tempDir.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        chatControllerProvider.overrideWith(() => _TestChat()),
        voiceStatusProvider.overrideWith(() => _TestVoice()),
        attachmentStoreProvider.overrideWithValue(_TestStore(db)),
        drawControllerProvider.overrideWith(() => _TestDraw()),
        drawHistoryProvider.overrideWith(() => _TestDrawHistory()),
        callProvider.overrideWith(() => _TestCall()),
        speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
      ],
    );

    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'Provider 1',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://api.test.com',
        keyRef: 'k1',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'm1',
        displayName: 'Model 1',
        caps: ent.ModelCapabilities(tools: false, acceptsTemperature: true),
      ),
    );
    await container.read(providersControllerProvider.future);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> setWindowSize(WidgetTester tester) async {
    tester.view.physicalSize = testSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  testWidgets(
    'REG-121.2 unsupported stored effort displays and selects coerced tier',
    (tester) async {
      await repo.upsertModel(
        ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gpt-6',
          displayName: 'GPT-6',
          caps: ent.ModelCapabilities.infer('gpt-6'),
        ),
      );
      container.invalidate(providersControllerProvider);
      await container.read(providersControllerProvider.future);
      (container.read(chatControllerProvider.notifier) as _TestChat).seedEffort(
        ReasoningEffort.minimal,
      );
      await setWindowSize(tester);
      await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
      await tester.pump();
      expect(find.text('Min'), findsNothing);
      expect(find.text('Low'), findsOneWidget);
      await tester.tap(find.text('Low'));
      await tester.pumpAndSettle();
      final picker = tester.widget<PanelDropdown<ReasoningEffort?>>(
        find.byType(PanelDropdown<ReasoningEffort?>),
      );
      expect(picker.value, ReasoningEffort.low);
      expect(find.byType(SegmentedButton<ReasoningEffort?>), findsNothing);
      expect(
        container.read(chatControllerProvider).reasoningEffort,
        ReasoningEffort.minimal,
        reason: 'stored preference remains available for other models',
      );
      final dropdown = find.byType(PanelDropdown<ReasoningEffort?>);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('High'));
      await tester.pumpAndSettle();
      expect(
        container.read(chatControllerProvider).reasoningEffort,
        ReasoningEffort.high,
      );
      expect(dropdown, findsOneWidget);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('panel-dropdown-option-0')));
      await tester.pumpAndSettle();
      expect(container.read(chatControllerProvider).reasoningEffort, isNull);
      expect(dropdown, findsOneWidget);
    },
  );
  // Adaptive Claude, and legacy Claude through a compatible gateway (LLM-22.1).
  for (final apiName in ['claude-opus-5-5', 'anthropic/claude-sonnet-4.5']) {
    testWidgets(
      'REG-125 $apiName saved XHigh displays High and is not offered',
      (tester) async {
        await repo.upsertModel(
          ent.Model(
            id: 'm1',
            providerId: 'p1',
            apiName: apiName,
            displayName: 'Claude',
            caps: ent.ModelCapabilities.infer(apiName),
          ),
        );
        container.invalidate(providersControllerProvider);
        await container.read(providersControllerProvider.future);
        (container.read(chatControllerProvider.notifier) as _TestChat)
            .seedEffort(ReasoningEffort.xhigh);
        await setWindowSize(tester);
        await tester.pumpWidget(
          l10nProviderHost(container, const ChatScreen()),
        );
        await tester.pump();
        expect(find.text('XHigh'), findsNothing);
        expect(find.text('High'), findsOneWidget);
        await tester.tap(find.text('High'));
        await tester.pumpAndSettle();
        final dropdown = find.byType(PanelDropdown<ReasoningEffort?>);
        expect(
          tester.widget<PanelDropdown<ReasoningEffort?>>(dropdown).value,
          ReasoningEffort.high,
        );
        await tester.tap(dropdown);
        await tester.pumpAndSettle();
        expect(find.text('XHigh'), findsNothing);
        expect(find.text('Max'), findsOneWidget);
        expect(
          container.read(chatControllerProvider).reasoningEffort,
          ReasoningEffort.xhigh,
          reason: 'do not overwrite a preference used by other models',
        );
      },
    );
  }
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('Chat dropdown rows grow with wrapped labels at 320px: '
          '$locale/$scale', (tester) async {
        tester.view.physicalSize = const Size(320, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: const ChatScreen(),
              ),
            ),
            locale: locale,
            theme: l10nTheme(),
          ),
        );
        await tester.pumpAndSettle();
        tester
            .widget<FoldedCapabilityButton>(find.byType(FoldedCapabilityButton))
            .onPressed!();
        await tester.pumpAndSettle();
        final label = locale.languageCode == 'zh' ? '联网访问' : 'Web access';
        expect(find.text(label), findsOneWidget);
        final switches = find.byType(AppSwitch);
        expect(switches, findsNWidgets(3));
        for (final element in switches.evaluate()) {
          final control = find.byWidget(element.widget);
          expect(tester.getSize(control).height, 48);
          final row = find
              .ancestor(of: control, matching: find.byType(Row))
              .first;
          final padding = find
              .ancestor(of: row, matching: find.byType(Padding))
              .first;
          expect(tester.widget<Padding>(padding).padding.vertical, 0);
          // A row is the 48 px switch target, taller only by its own
          // wrapped label: no padding of its own. (The test font is far wider
          // than the app's, so labels wrap here that fit on one line in use.)
          final rowLabel = find
              .descendant(
                of: row,
                matching: find.text((element.widget as AppSwitch).label),
              )
              .first;
          expect(
            tester.getSize(padding).height,
            math.max(48.0, tester.getSize(rowLabel).height),
          );
        }
        final effort = find.byType(PanelDropdown<ReasoningEffort?>);
        expect(effort, findsOneWidget);
        expect(tester.getSize(effort).height, greaterThanOrEqualTo(48));
        expect(find.byType(SegmentedButton<ReasoningEffort?>), findsNothing);
        expect(
          tester
              .widget<AppSwitch>(
                find.byWidgetPredicate(
                  (w) => w is AppSwitch && w.label == label,
                ),
              )
              .label,
          label,
        );
        final labelRect = tester.getRect(find.text(label));
        // English at Text size ×2 wraps Web search, and its row grows with it
        // (checked above); Chinese 联网搜索 stays on one line at both sizes.
        if (locale.languageCode == 'en' && scale == 2.0) {
          expect(labelRect.height, greaterThan(48));
        }
        expect(labelRect.left, greaterThanOrEqualTo(0));
        expect(labelRect.right, lessThanOrEqualTo(320));
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final scale in [1.0, 2.0]) {
      for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
        testWidgets(
          'XC-30.13 Chat measured gap regimes $locale/$scale/$direction',
          (tester) async {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = const Size(390, 1100);
            addTearDown(tester.view.reset);
            Future<void> pump(double width) async {
              tester.view.physicalSize = Size(width, 1100);
              await tester.pumpWidget(
                l10nProviderHost(
                  container,
                  Builder(
                    builder: (context) => MediaQuery(
                      data: MediaQuery.of(
                        context,
                      ).copyWith(textScaler: TextScaler.linear(scale)),
                      child: Directionality(
                        textDirection: direction,
                        child: const ChatScreen(),
                      ),
                    ),
                  ),
                  locale: locale,
                  theme: l10nTheme(themeSize: 14),
                ),
              );
              await tester.pumpAndSettle();
            }

            await pump(390);
            final l10n = AppLocalizations.of(
              tester.element(find.byType(ChatScreen)),
            );
            Rect rect(String tooltip) => tester.getRect(
              find
                  .ancestor(
                    of: findTooltip(tooltip),
                    matching: find.byType(IconButton),
                  )
                  .first,
            );
            final labels = [
              l10n.chatHistory,
              l10n.chatNewChat,
              l10n.chatIncognito,
              l10n.chatAutoReadOn,
              l10n.commonSearch,
              l10n.chatOutline,
            ];
            final measuredButtons = labels.fold(
              0.0,
              (sum, label) => sum + rect(label).width,
            );
            final centerFinder = find.byWidgetPredicate(
              (w) => w is LayoutId && w.id == 'center',
            );
            final centerWidth = tester.getSize(centerFinder).width;
            final normalWidth =
                measuredButtons +
                centerWidth +
                2 * kTopBarOuterInset +
                labels.length * kTopBarItemGap;
            final minimumWidth =
                measuredButtons +
                centerWidth +
                2 * kTopBarOuterInset +
                labels.length * kTopBarMinimumGap;
            for (final width in [
              normalWidth + 10,
              (normalWidth + minimumWidth) / 2,
              320.0,
            ]) {
              await pump(width);
              final moved = width < minimumWidth;
              final history = rect(l10n.chatHistory);
              final outline = rect(l10n.chatOutline);
              final incognito = rect(l10n.chatIncognito);
              final read = rect(l10n.chatAutoReadOn);
              final model = tester.getRect(find.byType(ScrollableModelBar));
              expect(model.center.dx, closeTo(width / 2, 0.01));
              if (moved) {
                expect(incognito.center.dx, history.center.dx);
                expect(read.center.dx, outline.center.dx);
                expect(incognito.center.dy, model.center.dy);
                expect(read.center.dy, model.center.dy);
                expect(
                  incognito.top - history.bottom,
                  greaterThanOrEqualTo(kTopBarMinimumGap),
                );
              } else {
                expect(incognito.top, history.top);
                expect(read.top, history.top);
                final pair = [history, rect(l10n.chatNewChat)]
                  ..sort((a, b) => a.left.compareTo(b.left));
                final gap = pair.last.left - pair.first.right;
                expect(gap, greaterThanOrEqualTo(kTopBarMinimumGap));
                expect(
                  gap,
                  width >= normalWidth
                      ? kTopBarItemGap
                      : lessThan(kTopBarItemGap),
                );
              }
              final rects = [
                for (final label in labels) rect(label),
                tester.getRect(find.byType(FoldedCapabilityButton)),
                model,
              ];
              for (var i = 0; i < rects.length; i++) {
                expect(rects[i].left, greaterThanOrEqualTo(0));
                expect(rects[i].right, lessThanOrEqualTo(width));
                for (var j = i + 1; j < rects.length; j++) {
                  expect(
                    rects[i].overlaps(rects[j]),
                    isFalse,
                    reason: '$i/$j at $width',
                  );
                  if (rects[i].top == rects[j].top) {
                    final gap = rects[i].left < rects[j].left
                        ? rects[j].left - rects[i].right
                        : rects[i].left - rects[j].right;
                    expect(
                      gap,
                      greaterThanOrEqualTo(kTopBarMinimumGap - 0.001),
                    );
                  }
                }
              }
              for (final label in labels) {
                expect(rect(label).width, closeTo(48, 0.001));
                expect(rect(label).height, closeTo(48, 0.001));
              }
              expect(tester.takeException(), isNull);
            }
          },
        );
      }
    }
  }

  testWidgets(
    'XC-30.13 Draw tightens measured gaps without inventing actions',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const DrawScreen(),
          theme: l10nTheme(themeSize: 14),
        ),
      );
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(tester.element(find.byType(DrawScreen)));
      final labels = [
        l10n.chatHistory,
        l10n.drawNewCanvas,
        l10n.commonSearch,
        l10n.chatOutline,
      ];
      Rect rect(String label) => tester.getRect(
        find
            .ancestor(of: findTooltip(label), matching: find.byType(IconButton))
            .first,
      );
      final centerFinder = find.byWidgetPredicate(
        (w) => w is LayoutId && w.id == 'center',
      );
      final requiredWidth =
          labels.fold(0.0, (sum, label) => sum + rect(label).width) +
          tester.getSize(centerFinder).width +
          2 * kTopBarOuterInset;
      for (final gap in [
        kTopBarItemGap,
        (kTopBarMinimumGap + kTopBarItemGap) / 2,
      ]) {
        tester.view.physicalSize = Size(
          requiredWidth + labels.length * gap,
          800,
        );
        await tester.pumpAndSettle();
        final history = rect(l10n.chatHistory);
        final next = rect(l10n.drawNewCanvas);
        expect(next.left - history.right, closeTo(gap, 0.001));
        final rects = [
          for (final label in labels) rect(label),
          tester.getRect(centerFinder),
        ];
        for (var i = 0; i < rects.length; i++) {
          for (var j = i + 1; j < rects.length; j++) {
            expect(rects[i].overlaps(rects[j]), isFalse);
          }
        }
        expect(findTooltip(l10n.chatIncognito), findsNothing);
        expect(findTooltip(l10n.chatAutoReadOn), findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'XC-30.13 Chat Back participates in fit and preserves History column',
    (tester) async {
      final nested = ProviderContainer(
        parent: container,
        overrides: [navConfigProvider.overrideWith(_HiddenChatNav.new)],
      );
      addTearDown(nested.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          nested,
          const SizedBox.shrink(),
          theme: l10nTheme(themeSize: 14),
        ),
      );
      await _pushToolPage(tester, const ChatScreen());
      final l10n = AppLocalizations.of(tester.element(find.byType(ChatScreen)));
      expect(findTooltip(l10n.toolsBackToHub), findsOneWidget);
      expect(
        tester.getCenter(findTooltip(l10n.chatIncognito)).dx,
        tester.getCenter(findTooltip(l10n.chatHistory)).dx,
      );
      expect(
        tester.getCenter(findTooltip(l10n.chatAutoReadOn)).dx,
        tester.getCenter(findTooltip(l10n.chatOutline)).dx,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('REG-169 oversized config stays inside primary action gaps', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(524, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget target(String id) =>
        SizedBox(key: ValueKey(id), width: 48, height: 48);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              height: 110,
              child: ResponsiveTopBarLayout(
                leading: [target('back'), target('history'), target('new')],
                trailing: [target('search'), target('outline')],
                secondaryLeading: target('incognito'),
                secondaryTrailing: target('read'),
                historyIndex: 1,
                modelTop: 55,
                modelHeight: 48,
                model: const SizedBox(width: 70, height: 48),
                center: const FittedBox(
                  child: SizedBox(
                    key: ValueKey('oversized-config'),
                    width: 280,
                    height: 48,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final config = tester.getRect(
      find.byKey(const ValueKey('oversized-config')),
    );
    expect(config.width, lessThan(280));
    final leading = tester.getRect(find.byKey(const ValueKey('new')));
    final trailing = tester.getRect(find.byKey(const ValueKey('search')));
    expect(
      config.left - leading.right,
      greaterThanOrEqualTo(kTopBarMinimumGap),
    );
    expect(
      trailing.left - config.right,
      greaterThanOrEqualTo(kTopBarMinimumGap),
    );
    expect(
      tester.getCenter(find.byKey(const ValueKey('incognito'))).dx,
      tester.getCenter(find.byKey(const ValueKey('history'))).dx,
    );
    expect(
      tester.getCenter(find.byKey(const ValueKey('read'))).dx,
      tester.getCenter(find.byKey(const ValueKey('outline'))).dx,
    );
  });

  for (final width in [600.0, 601.0, 610.0, 620.0]) {
    testWidgets('REG-169 hidden Chat fits the real shell at $width px', (
      tester,
    ) async {
      await container
          .read(settingsRepoProvider)
          .setBool(kPrivacyNoticeSeenKey, true);
      final nested = ProviderContainer(
        parent: container,
        overrides: [navConfigProvider.overrideWith(_HiddenChatNav.new)],
      );
      addTearDown(nested.dispose);
      final router = nested.read(routerProvider);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: nested,
          child: l10nRouterHost(router, theme: l10nTheme(themeSize: 14)),
        ),
      );
      await tester.pumpAndSettle();
      router.go('/tools');
      await tester.pumpAndSettle();
      expect(find.byType(AppShell), findsOneWidget);
      final tile = find.byWidgetPredicate(
        (w) => w is ToolTile && w.dest.id == 'chat',
      );
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byType(ToolsHubScreen), findsNothing);
      expect(router.state.uri.path, '/tools/chat');
      if (width > kShellCompactBreakpoint) {
        expect(find.byType(NavRailButton), findsWidgets);
      }
      final panel = tester.getRect(find.byType(ChatScreen));
      if (width > kShellCompactBreakpoint) expect(panel.width, lessThan(width));
      final l10n = AppLocalizations.of(tester.element(find.byType(ChatScreen)));
      expect(findTooltip(l10n.toolsBackToHub), findsOneWidget);
      final config = panel.width < 600
          ? find.byType(FoldedCapabilityButton)
          : find.byType(CapabilityBar);
      expect(config, findsOneWidget);
      final actions = find.descendant(
        of: find.byType(ResponsiveTopBarLayout),
        matching: find.byElementPredicate(
          (element) =>
              element.widget is IconButton &&
              element.findAncestorWidgetOfExactType<FoldedCapabilityButton>() ==
                  null,
        ),
      );
      final rects = [
        for (var i = 0; i < actions.evaluate().length; i++)
          tester.getRect(actions.at(i)),
        tester.getRect(config),
        tester.getRect(find.byType(ScrollableModelBar)),
      ];
      for (var i = 0; i < rects.length; i++) {
        expect(rects[i].left, greaterThanOrEqualTo(panel.left));
        expect(rects[i].right, lessThanOrEqualTo(panel.right));
        for (var j = i + 1; j < rects.length; j++) {
          final a = rects[i];
          final b = rects[j];
          final horizontal = math.max(a.left - b.right, b.left - a.right);
          final vertical = math.max(a.top - b.bottom, b.top - a.bottom);
          expect(
            math.max(horizontal, vertical),
            greaterThanOrEqualTo(kTopBarMinimumGap - 0.001),
            reason: 'targets $i/$j must retain at least the minimum gap',
          );
        }
      }
      // When they move, the optional actions retain their designated columns.
      final incognito = tester.getRect(findTooltip(l10n.chatIncognito));
      final history = tester.getRect(findTooltip(l10n.chatHistory));
      if (incognito.top > history.top) {
        expect(incognito.center.dx, history.center.dx);
        expect(
          tester.getCenter(findTooltip(l10n.chatAutoReadOn)).dx,
          tester.getCenter(findTooltip(l10n.chatOutline)).dx,
        );
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final scale in [1.0, 2.0]) {
      for (final tool in ['chat', 'draw']) {
        testWidgets(
          'XC-30.13 $tool keyboard setup scroll and navigation $locale/$scale',
          (tester) async {
            await repo.deleteModel('m1');
            container.invalidate(providersControllerProvider);
            await container.read(providersControllerProvider.future);
            if (tool == 'chat') {
              (container.read(chatControllerProvider.notifier) as _TestChat)
                  .clearModel();
            } else {
              (container.read(drawControllerProvider.notifier) as _TestDraw)
                  .clearModel();
            }
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = const Size(320, 640);
            tester.view.viewInsets = const FakeViewPadding(bottom: 300);
            addTearDown(tester.view.reset);
            final router = GoRouter(
              routes: [
                GoRoute(
                  path: '/',
                  builder: (_, _) => Builder(
                    builder: (context) => MediaQuery(
                      data: MediaQuery.of(
                        context,
                      ).copyWith(textScaler: TextScaler.linear(scale)),
                      child: tool == 'chat'
                          ? const ChatScreen()
                          : const DrawScreen(),
                    ),
                  ),
                ),
                GoRoute(
                  path: '/settings/providers',
                  builder: (_, _) =>
                      const Scaffold(body: Text('Providers destination')),
                ),
              ],
            );
            addTearDown(router.dispose);
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: l10nRouterHost(
                  router,
                  locale: locale,
                  theme: l10nTheme(themeSize: 14),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final l10n = AppLocalizations.of(
              tester.element(find.byType(Scaffold).first),
            );
            final button = find
                .ancestor(
                  of: find.text(l10n.providerTitle),
                  matching: find.byWidgetPredicate(
                    (w) => w is ButtonStyleButton,
                  ),
                )
                .first;
            // The setup's own scroll, or the page it makes with Chat's message
            // box when three lines of conversation do not fit (CHAT-31.4),
            // which opens at the box, at its foot.
            final scroll = find
                .ancestor(of: button, matching: find.byType(Scrollable))
                .first;
            final viewport = tester.getRect(scroll);
            final position = tester.state<ScrollableState>(scroll).position;
            expect(position.maxScrollExtent, greaterThan(0));
            expect(viewport.bottom, lessThanOrEqualTo(340));
            expect(
              find.text(
                tool == 'chat'
                    ? l10n.chatNoProviderBody
                    : l10n.drawNoModelInstructions,
              ),
              findsOneWidget,
            );
            await tester.drag(
              scroll,
              Offset(
                0,
                position.axisDirection == AxisDirection.up ? 2000 : -2000,
              ),
            );
            await tester.pumpAndSettle();
            expect(position.pixels, greaterThan(0));
            await Scrollable.ensureVisible(
              tester.element(button),
              alignment: 1,
            );
            await tester.pumpAndSettle();
            final action = tester.getRect(button);
            if (action.height <= viewport.height) {
              expect(action.top, greaterThanOrEqualTo(viewport.top - 0.001));
            }
            expect(action.bottom, lessThanOrEqualTo(viewport.bottom + 0.001));
            expect(action.overlaps(viewport), isTrue);
            expect(tester.takeException(), isNull);
            await tester.tapAt(action.intersect(viewport).center);
            await tester.pumpAndSettle();
            expect(find.text('Providers destination'), findsOneWidget);
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
    }
  }

  for (final width in [1200.0, 390.0]) {
    for (final scale in [1.0, 2.0, 3.0]) {
      for (final tool in ['chat', 'draw']) {
        testWidgets('$tool painted header gap and action y $width/$scale', (
          tester,
        ) async {
          tester.view.physicalSize = Size(width, 1100);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(scale)),
                  child: tool == 'chat'
                      ? const ChatScreen()
                      : const DrawScreen(),
                ),
              ),
              theme: l10nTheme(themeSize: 14),
            ),
          );
          await tester.pumpAndSettle();
          final config = find.byWidgetPredicate(
            (w) => w is CapabilityBar || w is FoldedCapabilityButton,
          );
          final configInk = find
              .descendant(of: config, matching: find.byType(InkWell))
              .first;
          final model = find.byType(ScrollableModelBar);
          final modelInk = find
              .descendant(of: model, matching: find.byType(InkWell))
              .first;
          // The folded button paints the compact icon-button highlight inside
          // its unchanged slot, so its painted edge sits that much further in.
          final folded = find
              .byType(FoldedCapabilityButton)
              .evaluate()
              .isNotEmpty;
          final inset = folded ? (40 - kIconButtonHighlight) / 2 : 0;
          expect(
            tester.getRect(modelInk).top - tester.getRect(configInk).bottom,
            greaterThanOrEqualTo(6 + inset),
          );
          expect(
            tester
                .getSize(
                  find.descendant(of: model, matching: find.byType(TextButton)),
                )
                .height,
            greaterThanOrEqualTo(48),
          );
          final buttons = find.descendant(
            of: find.byType(TopBarIconButton),
            matching: find.byType(IconButton),
          );
          for (final element in buttons.evaluate()) {
            expect(tester.getRect(find.byWidget(element.widget)).top, 4);
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final width in [600.0, 900.0, 1200.0]) {
    testWidgets(
      'XC-36.14 largest text keeps Chat config icons at 18 px $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(
          () => container
              .read(uiTextSizeProvider.notifier)
              .set(UiTextSizeNotifier.maxSize),
        );
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(2)),
                child: const ChatScreen(),
              ),
            ),
            theme: l10nTheme(themeSize: UiTextSizeNotifier.maxSize),
          ),
        );
        await tester.pumpAndSettle();
        final config = find.byType(CapabilityBar);
        final icons = find.descendant(of: config, matching: find.byType(Icon));
        expect(icons, findsWidgets);
        // Painted size, after any scaling between the header and the icon.
        for (var i = 0; i < icons.evaluate().length; i++) {
          expect(tester.getRect(icons.at(i)).size, const Size.square(18));
        }
        // The primary actions keep the 56 px row (Incognito and Read may move
        // to the model line); the config grows the header below that row, and
        // the model bar moves down to keep its painted gap.
        final l10n = AppLocalizations.of(tester.element(config));
        for (final tooltip in [
          l10n.chatHistory,
          l10n.chatNewChat,
          l10n.chatOutline,
        ]) {
          final button = find.ancestor(
            of: findTooltip(tooltip),
            matching: find.byType(IconButton),
          );
          expect(tester.getRect(button).top, 4);
        }
        final configInk = find
            .descendant(of: config, matching: find.byType(InkWell))
            .first;
        final modelInk = find
            .descendant(
              of: find.byType(ScrollableModelBar),
              matching: find.byType(InkWell),
            )
            .first;
        expect(
          tester.getRect(modelInk).top - tester.getRect(configInk).bottom,
          greaterThanOrEqualTo(6),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('ChatScreen top bar has 8px inset, 4px gap, 48px targets', (
    tester,
  ) async {
    await setWindowSize(tester);
    await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
    await tester.pump();

    assertTopBarLayout(tester, screenWidth: testWidth, hasActions: true);
  });

  testWidgets('DrawScreen top bar has 8px inset, 4px gap, 48px targets', (
    tester,
  ) async {
    await setWindowSize(tester);
    await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
    await tester.pump();

    assertTopBarLayout(tester, screenWidth: testWidth, hasActions: true);
    await tester.tap(find.byType(CapabilityBar).first);
    await tester.pumpAndSettle();
    final segments = find.byType(SegmentedButton<int>);
    final segmentHeight = tester.getSize(segments).height;
    expect(segmentHeight, greaterThanOrEqualTo(48));
    for (final button
        in find
            .descendant(of: segments, matching: find.byType(TextButton))
            .evaluate()) {
      expect(
        tester.getSize(find.byWidget(button.widget)).height,
        segmentHeight,
        reason: 'Draw segment fill targets must match the outlined control',
      );
    }
  });

  testWidgets('CallScreen top bar has 8px inset, 4px gap, 48px targets', (
    tester,
  ) async {
    await setWindowSize(tester);
    await tester.pumpWidget(l10nProviderHost(container, const CallScreen()));
    await tester.pump();

    assertTopBarLayout(tester, screenWidth: testWidth, hasActions: true);
  });

  testWidgets('GeneralSettingsScreen top bar has 8px inset and 48px targets', (
    tester,
  ) async {
    await setWindowSize(tester);
    await tester.pumpWidget(
      l10nProviderHost(container, const GeneralSettingsScreen()),
    );
    await tester.pump();

    assertTopBarLayout(tester, screenWidth: testWidth, hasActions: false);
  });

  testWidgets(
    'WeatherScreen opened from hub has 8px inset and a 48px back target',
    (tester) async {
      await setWindowSize(tester);
      await tester.pumpWidget(
        l10nProviderHost(container, const SizedBox.shrink()),
      );
      await _pushToolPage(tester, const WeatherScreen());

      assertTopBarLayout(tester, screenWidth: testWidth, hasActions: false);
    },
  );

  testWidgets('ProvidersScreen top bar has 8px inset, 4px gap, 48px targets', (
    tester,
  ) async {
    await setWindowSize(tester);
    await tester.pumpWidget(
      l10nProviderHost(container, const ProvidersScreen()),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.byType(CircularProgressIndicator),
      findsNothing,
      reason: 'an idle Providers screen must not retain loading work',
    );

    assertTopBarLayout(tester, screenWidth: testWidth, hasActions: true);
  });

  testWidgets('WorkshopScreen top bar has 8px inset, 4px gap, 48px targets', (
    tester,
  ) async {
    await setWindowSize(tester);
    final agentLoader = container.read(agentLoaderProvider);
    await agentLoader.saveAgent(
      const Agent(
        id: 'agent1',
        name: 'Test Agent',
        surface: AgentSurface.chat,
        modelRef: 'p1/m1',
      ),
    );
    await container.read(agentRegistryProvider.notifier).refresh();

    await tester.pumpWidget(
      l10nProviderHost(container, WorkshopScreen.forAgent(targetId: 'agent1')),
    );
    await tester.pump();

    assertTopBarLayout(tester, screenWidth: testWidth, hasActions: true);
  });
}
