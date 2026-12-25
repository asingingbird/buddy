import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_history_screen.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_file_picker.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_layout.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/scroll_column.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestSpeech;
import 'support/backup_ui_fixture.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

/// The twelfth-review decision page's bottom cards, built with the owner's
/// recommended options (owner, 2026-11-13):
///
/// - AGT-40.2 + REG-250.5 + DATA-48 A: the pages that open over the app (the
///   agent and skill editors, agent and skill History, Backup & restore and
///   its flows, Settings › General, Voice & speech, Providers & models, Web
///   search, Notifications and About) add the navigation bar to their list's
///   end padding, so the last row ends 16 px above it (General,
///   Notifications and Web search keep their 32 px end space: 48 px); a
///   computer, a page above its own bar of buttons and a keyboard over the
///   bar add nothing; Restore scrolls to its end when "Opening the file…"
///   shows under its error card, so the line shows 48 px above the bar.
/// - REG-249.14 A: a pick started from the file card's Change file… shows its
///   line in the file card, also beside the error card; one from the error
///   card's Choose another file… keeps it under that card's buttons.
///
/// Android's bars as view padding (24 dp status bar, 48 dp three-button
/// bar), the fonts a phone draws with (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  _pages();
  _addsNothing();
  _restore();
}

const _en = Locale('en');
const _zh = Locale('zh');
const _phone = Size(360, 640);
const _bar = 48.0;
const _bars = FakeViewPadding(top: 24, bottom: _bar);

AppLocalizations _l10n(WidgetTester tester, Type screen) =>
    AppLocalizations.of(tester.element(find.byType(screen)));

/// The end of [page]'s list (its [ScrollColumn], else its first [ListView])
/// once scrolled there: the bottom of its last row and of the one before it,
/// the list's foot, and whether it scrolls at all.
Future<({double last, double before, double foot, bool scrolls})> _listEnd(
  WidgetTester tester,
  Finder page,
) async {
  double bottom(RenderBox box) =>
      box.localToGlobal(Offset(0, box.size.height)).dy;
  final column = find.descendant(of: page, matching: find.byType(ScrollColumn));
  if (column.evaluate().isNotEmpty) {
    final scrollable = find
        .descendant(of: column.first, matching: find.byType(Scrollable))
        .first;
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    final rows = tester.renderObject<RenderFlex>(
      find.descendant(of: column.first, matching: find.byType(Column)).first,
    );
    final last = rows.lastChild!;
    return (
      last: bottom(last),
      before: bottom(rows.childBefore(last) ?? last),
      foot: tester.getRect(scrollable).bottom,
      scrolls: position.maxScrollExtent > 0,
    );
  }
  final list = find.descendant(of: page, matching: find.byType(ListView)).first;
  final scrollable = find
      .descendant(of: list, matching: find.byType(Scrollable))
      .first;
  final position = tester.state<ScrollableState>(scrollable).position;
  final sliverWidget = find
      .descendant(
        of: list,
        matching: find.byWidgetPredicate(
          (w) => w is SliverMultiBoxAdaptorWidget,
        ),
      )
      .first;
  final sliver = tester.renderObject<RenderSliverMultiBoxAdaptor>(sliverWidget);
  final count = tester
      .widget<SliverMultiBoxAdaptorWidget>(sliverWidget)
      .delegate
      .estimatedChildCount!;
  // A lazy list's extent is an estimate until its last row is laid out.
  for (var i = 0; i < 40; i++) {
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    final last = sliver.lastChild;
    if (last != null &&
        sliver.indexOf(last) == count - 1 &&
        (position.pixels - position.maxScrollExtent).abs() < 0.01) {
      break;
    }
  }
  final last = sliver.lastChild!;
  expect(sliver.indexOf(last), count - 1);
  return (
    last: bottom(last),
    before: bottom(sliver.childBefore(last) ?? last),
    foot: tester.getRect(scrollable).bottom,
    scrolls: position.maxScrollExtent > 0,
  );
}

/// SenseVoice's and PP-OCRv6's catalogs empty and nothing downloading, so
/// Providers & models fetches nothing.
List<Override> _offlineModels() {
  OrtSupport.debugOverride(true);
  addTearDown(() => OrtSupport.debugOverride(null));
  return [
    speechCatalogProvider.overrideWith((ref) async => const []),
    ocrCatalogProvider.overrideWith((ref) async => const []),
    ocrInstallReadinessProvider.overrideWith(
      (ref) async => const ModelReadinessState.ready(),
    ),
    unusedSpeechModelsProvider.overrideWith((ref) async => const []),
    modelDownloadCoordinatorProvider.overrideWith(_NoDownloads.new),
  ];
}

class _NoDownloads extends ModelDownloadCoordinator {
  @override
  Map<String, ModelDownloadState> build() => const {};
}

/// The app (real router and shell) in a [size] window with Android's
/// [padding], in [locale], with one chat model.
Future<ProviderContainer> _pumpApp(
  WidgetTester tester, {
  Size size = _phone,
  FakeViewPadding padding = _bars,
  Locale locale = _en,
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = padding;
  tester.view.viewPadding = padding;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.localesTestValue = [locale];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
  final db = await returningUserDatabase();
  addTearDown(db.close);
  final repo = ProviderRepo(db);
  await repo.upsertProvider(
    const ent.Provider(
      id: 'p1',
      name: 'Test',
      kind: ProviderKind.openai,
      baseUrl: 'https://example.test',
      extraHeaders: {},
      keyRef: 'k1',
      enabled: true,
    ),
  );
  await repo.upsertModel(
    const ent.Model(
      id: 'm1',
      providerId: 'p1',
      apiName: 'gpt-test',
      displayName: 'GPT Test',
      caps: ent.ModelCapabilities(vision: true),
      tagIds: [],
    ),
  );
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      providerRepoProvider.overrideWithValue(repo),
      // No recorder or speech engine: Voice & speech reads this one.
      speechServiceProvider.overrideWithValue(TestSpeech(db)),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const BuddyApp()),
  );
  await tester.pumpAndSettle();
  return container;
}

/// Lets the route's transition end, what it loads arrive, and the frame
/// settle.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    if (i >= 4 && find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      break;
    }
  }
  await tester.pumpAndSettle();
}

/// A saved agent with ten earlier versions, and a skill with long
/// instructions and ten earlier versions.
Future<(Agent, Skill)> _seed(WidgetTester tester, ProviderContainer c) async {
  final saved = await tester.runAsync(() async {
    final loader = c.read(agentLoaderProvider);
    var skill = await loader.saveSkill(
      Skill(
        id: 's1',
        name: 'Cite sources',
        description: 'Always cite',
        instructions: List.filled(40, 'Cite every claim.').join('\n'),
      ),
    );
    var agent = await loader.saveAgent(
      const Agent(
        id: 'a1',
        name: 'Researcher',
        surface: AgentSurface.chat,
        avatar: '🔎',
        systemPrompt: 'Research carefully.',
      ),
    );
    for (var i = 1; i <= 10; i++) {
      agent = await loader.saveAgent(
        agent.copyWith(systemPrompt: 'Research carefully, take $i.'),
      );
      skill = await loader.saveSkill(
        skill.copyWith(description: 'Always cite, take $i.'),
      );
    }
    await c.read(agentRegistryProvider.notifier).refresh();
    return (agent, skill);
  });
  return saved!;
}

/// Pushes [page] from Settings › Agents, as its rows and buttons do.
Future<void> _pushFromAgents(
  WidgetTester tester,
  ProviderContainer c,
  Widget page,
) async {
  c.read(routerProvider).go('/settings/agents');
  await _settle(tester);
  unawaited(
    Navigator.of(
      tester.element(find.byType(AgentsScreen)),
    ).push(MaterialPageRoute<void>(builder: (_) => page)),
  );
  await _settle(tester);
}

/// How a page opens, and how far above the bar its last row ends.
typedef _Page = ({
  String name,
  Type type,
  String? route,
  Widget Function(Agent agent, Skill skill)? pushed,
  double end,
  bool endSpace,
});

/// AGT-40.2 A: each page, scrolled to its end above a 48 dp three-button
/// bar, ends its last row 16 px above the bar (General, Notifications and
/// Web search: their 32 px end space 16 px above it, their last card 48 px;
/// Providers & models: its 160 px end space above it).
void _pages() {
  final pages = <_Page>[
    (
      name: 'the agent editor',
      type: AgentEditorScreen,
      route: null,
      pushed: (agent, _) => AgentEditorScreen(agent: agent),
      end: 16,
      endSpace: false,
    ),
    (
      name: 'the skill editor',
      type: SkillEditorScreen,
      route: null,
      pushed: (_, skill) => SkillEditorScreen(skill: skill),
      end: 16,
      endSpace: false,
    ),
    (
      name: 'agent History',
      type: AgentHistoryScreen,
      route: null,
      pushed: (agent, _) => AgentHistoryScreen.agent(agent: agent),
      end: 16,
      endSpace: false,
    ),
    (
      name: 'skill History',
      type: AgentHistoryScreen,
      route: null,
      pushed: (_, skill) => AgentHistoryScreen.skill(skill: skill),
      end: 16,
      endSpace: false,
    ),
    (
      name: 'Backup & restore',
      type: BackupSettingsScreen,
      route: '/settings/backup',
      pushed: null,
      end: 16,
      endSpace: false,
    ),
    (
      name: 'General',
      type: GeneralSettingsScreen,
      route: '/settings/general',
      pushed: null,
      end: 16,
      endSpace: true,
    ),
    (
      name: 'Voice & speech',
      type: VoiceSettingsScreen,
      route: '/settings/voice',
      pushed: null,
      end: 16,
      endSpace: false,
    ),
    (
      name: 'Providers & models',
      type: ProvidersScreen,
      route: '/settings/providers',
      pushed: null,
      end: 160,
      endSpace: false,
    ),
    (
      name: 'Web search',
      type: WebSearchSettingsScreen,
      route: '/settings/search',
      pushed: null,
      end: 16,
      endSpace: true,
    ),
    (
      name: 'Notifications',
      type: NotificationsScreen,
      route: '/settings/notifications',
      pushed: null,
      end: 16,
      endSpace: true,
    ),
    (
      name: 'About',
      type: AboutSettingsScreen,
      route: '/settings/about',
      pushed: null,
      end: 16,
      endSpace: false,
    ),
  ];
  for (final page in pages) {
    // The hub is short: a small phone, so that it scrolls.
    final size = page.type == BackupSettingsScreen
        ? const Size(320, 568)
        : _phone;
    final window = '${size.width.toInt()}×${size.height.toInt()}';
    for (final locale in [_en, _zh]) {
      testWidgets('AGT-40.2: ${page.name} ends ${page.endSpace ? 48 : page.end}'
          ' px above a 48 dp navigation bar at $window '
          '(${locale.languageCode})', (tester) async {
        final c = await _pumpApp(
          tester,
          size: size,
          locale: locale,
          overrides: page.type == ProvidersScreen ? _offlineModels() : const [],
        );
        if (page.pushed case final pushed?) {
          final (agent, skill) = await _seed(tester, c);
          await _pushFromAgents(tester, c, pushed(agent, skill));
        } else {
          if (page.type == NotificationsScreen) {
            // Enough notifications for the page to scroll.
            final notices = c.read(notificationServiceProvider.notifier);
            for (var i = 1; i <= 6; i++) {
              notices.push('Backup $i saved to Downloads.');
            }
            notices.hideToast();
          }
          c.read(routerProvider).go(page.route!);
          await _settle(tester);
        }
        final screen = find.byType(page.type);
        expect(screen, findsOneWidget);
        final end = await _listEnd(tester, screen);
        expect(end.scrolls, isTrue);
        // The list reaches the window's foot, under the bar.
        expect(end.foot, size.height);
        final barTop = size.height - _bar;
        // Before: the last row ended 16 px above the window's foot, 32 px
        // under the bar (General, Notifications and Web search: at its top).
        expect(end.last, moreOrLessEquals(barTop - page.end));
        if (page.endSpace) {
          expect(end.before, moreOrLessEquals(barTop - 48));
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}

/// AGT-40.2 A: nothing is added on a computer, with a keyboard over the
/// bar, or above a page's own bar of buttons.
void _addsNothing() {
  testWidgets('AGT-40.2: on a computer the agent editor still ends 16 px '
      'above the window\'s foot', (tester) async {
    final c = await _pumpApp(tester, padding: FakeViewPadding.zero);
    final (agent, _) = await _seed(tester, c);
    await _pushFromAgents(tester, c, AgentEditorScreen(agent: agent));
    final end = await _listEnd(tester, find.byType(AgentEditorScreen));
    expect(end.scrolls, isTrue);
    expect(end.last, moreOrLessEquals(_phone.height - 16));
  });

  testWidgets('AGT-40.2: with a keyboard over the bar the agent editor ends '
      '16 px above the keyboard', (tester) async {
    final c = await _pumpApp(tester);
    final (agent, _) = await _seed(tester, c);
    await _pushFromAgents(tester, c, AgentEditorScreen(agent: agent));
    // As Android reports a keyboard over the bar: the bar stays in the view
    // padding and leaves the padding.
    const keyboard = 280.0;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    await tester.pumpAndSettle();
    final end = await _listEnd(tester, find.byType(AgentEditorScreen));
    expect(end.foot, _phone.height - keyboard);
    expect(end.last, moreOrLessEquals(_phone.height - keyboard - 16));
  });

  backupTestWidgets('DATA-48: Back up ends its list 16 px above its own bar '
      'of buttons, which keeps the navigation bar', (tester) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    tester.view.padding = _bars;
    tester.view.viewPadding = _bars;
    await fixture.pump(
      tester,
      const BackupExportScreen(),
      size: _phone,
      theme: AppTheme.light(),
    );
    final end = await _listEnd(tester, find.byType(BackupExportScreen));
    expect(end.scrolls, isTrue);
    expect(end.foot, lessThan(_phone.height - _bar));
    expect(end.last, moreOrLessEquals(end.foot - 16));
  });
}

/// Android's backup picker, answering only when the test says so.
class _Runner {
  final answers = <Completer<String?>>[];

  void install(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      backupPickerChannel,
      (call) async {
        if (call.method != 'pickBackup') return null;
        final answer = Completer<String?>();
        answers.add(answer);
        return answer.future;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        backupPickerChannel,
        null,
      ),
    );
  }

  Future<void> land(WidgetTester tester, String? path) async {
    await tester.runAsync(() async {
      answers.last.complete(path);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }
}

/// Restore with a missing backup file, its error card showing, on Android
/// with [bars], in a [size] window.
Future<_Runner> _pumpRestore(
  WidgetTester tester, {
  required Size size,
  required Locale locale,
  FakeViewPadding bars = _bars,
}) async {
  final fixture = BackupUiFixture();
  await fixture.init(tester);
  final runner = _Runner()..install(tester);
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  tester.view.padding = bars;
  tester.view.viewPadding = bars;
  await fixture.pump(
    tester,
    BackupRestoreScreen(
      filePath: '${fixture.root.path}/missing-2026-11-11.bbk',
    ),
    size: size,
    locale: locale,
    theme: AppTheme.light(),
  );
  await backupWait(
    tester,
    () => find.byType(BackupDoneView).evaluate().isNotEmpty,
  );
  return runner;
}

Finder get _restoreList => find
    .descendant(
      of: find.byType(BackupRestoreScreen),
      matching: find.byType(Scrollable),
    )
    .first;

void _restore() {
  for (final locale in [_en, _zh]) {
    final lang = locale.languageCode;
    backupTestWidgets('DATA-48: Restore\'s error card ends 16 px above a '
        '48 dp navigation bar at 360×640 ($lang)', (tester) async {
      await _pumpRestore(tester, size: _phone, locale: locale);
      final end = await _listEnd(tester, find.byType(BackupRestoreScreen));
      // Before: 32 px under the bar (en), 13 px with no scroll (zh).
      expect(end.last, moreOrLessEquals(_phone.height - _bar - 16));
      expect(
        tester.getRect(find.byType(BackupDoneView)).bottom,
        moreOrLessEquals(_phone.height - _bar - 16),
      );
    });

    backupTestWidgets('REG-249.14: an error-card pick whose line is already '
        'in view on a phone on its side stays where it is, at 844×390 '
        'with a bar on the right ($lang)', (tester) async {
      const size = Size(844, 390);
      final runner = await _pumpRestore(
        tester,
        size: size,
        locale: locale,
        bars: const FakeViewPadding(top: 24, right: 48),
      );
      final l10n = _l10n(tester, BackupRestoreScreen);
      final another = find.widgetWithText(
        OutlinedButton,
        l10n.backupChooseAnother,
      );
      final again = find.widgetWithText(FilledButton, l10n.backupTryAgain);
      // As in the chosen render: scroll to the error card's buttons, then
      // start its pick. Its new line is already wholly in view.
      await tester.ensureVisible(again);
      await tester.pumpAndSettle();
      final position = tester.state<ScrollableState>(_restoreList).position;
      final before = position.pixels;
      await tester.tap(another);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 300));
      expect(position.pixels, before);
      final rect = tester.getRect(find.byType(BackupBusyLine));
      expect(rect.top, greaterThanOrEqualTo(tester.getRect(_restoreList).top));
      expect(rect.bottom, lessThanOrEqualTo(size.height));
      if (locale == _en) expect(rect.top, moreOrLessEquals(358));
      await runner.land(tester, null);
    });

    for (final size in const [Size(320, 640), _phone]) {
      backupTestWidgets('REG-250.5: Choose another file… on the error card '
          'scrolls Restore to its end, "Opening the file…" 48 px above a '
          '48 dp bar at ${size.width.toInt()}×${size.height.toInt()} '
          '($lang)', (tester) async {
        final runner = await _pumpRestore(tester, size: size, locale: locale);
        final l10n = _l10n(tester, BackupRestoreScreen);
        final another = find.widgetWithText(
          OutlinedButton,
          l10n.backupChooseAnother,
        );
        final again = find.widgetWithText(FilledButton, l10n.backupTryAgain);
        // As the user does: scroll until the buttons clear the bar, then tap.
        final position = tester.state<ScrollableState>(_restoreList).position;
        final barTop = size.height - _bar;
        final below = tester.getRect(again).bottom - barTop;
        if (below > 0) {
          position.jumpTo(
            (position.pixels + below + 1).clamp(0, position.maxScrollExtent),
          );
          await tester.pump();
        }
        expect(tester.getRect(again).bottom, lessThanOrEqualTo(barTop));
        await tester.tap(another);
        await tester.pump();
        // The scroll: 250 ms from the frame after the line shows.
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 16));
        expect(runner.answers, hasLength(1));
        expect(position.pixels, moreOrLessEquals(position.maxScrollExtent));
        final line = find.descendant(
          of: find.byType(BackupDoneView),
          matching: find.byType(BackupBusyLine),
        );
        expect(line, findsOneWidget);
        // Before: 33 px (en) / 15 px (zh) under the bar.
        expect(
          tester.getRect(line).bottom,
          moreOrLessEquals(barTop - 48, epsilon: 1),
        );
        expect(
          tester.getRect(find.text(l10n.backupOpeningFile)).bottom,
          lessThanOrEqualTo(barTop - 48 + 1),
        );
        await runner.land(tester, null);
        expect(find.byType(BackupBusyLine), findsNothing);
      });
    }

    for (final (name, size, bars) in const [
      // 24 dp status bar, 48 dp three-button bar on the right.
      ('on its side', Size(844, 390), FakeViewPadding(top: 24, right: 48)),
      // 24 dp status bar, 48 dp navigation bar at the bottom.
      ('upright', Size(390, 844), _bars),
    ]) {
      backupTestWidgets('REG-249.14: on a phone $name, Change file… at the '
          'top of the page beside the error card shows "Opening the file…" '
          'in the file card, in view ($lang)', (tester) async {
        final runner = await _pumpRestore(
          tester,
          size: size,
          locale: locale,
          bars: bars,
        );
        final l10n = _l10n(tester, BackupRestoreScreen);
        final change = find.widgetWithText(TextButton, l10n.backupChangeFile);
        final another = find.widgetWithText(
          OutlinedButton,
          l10n.backupChooseAnother,
        );
        final again = find.widgetWithText(FilledButton, l10n.backupTryAgain);
        final position = tester.state<ScrollableState>(_restoreList).position;
        expect(position.pixels, 0);
        await tester.tap(change);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(runner.answers, hasLength(1));
        // Nothing scrolls on its own.
        expect(position.pixels, 0);
        final fileCard = find
            .ancestor(of: change, matching: find.byType(SettingsCard))
            .first;
        final line = find.byType(BackupBusyLine);
        // One line on the page, in the file card; none under the error
        // card's buttons (before: there, at y 457 on its side, off screen).
        expect(line, findsOneWidget);
        expect(find.descendant(of: fileCard, matching: line), findsOneWidget);
        expect(
          find.descendant(of: find.byType(BackupDoneView), matching: line),
          findsNothing,
        );
        expect(find.text(l10n.backupOpeningFile), findsOneWidget);
        // In view, beside the greyed Change file….
        final rect = tester.getRect(line);
        final list = tester.getRect(_restoreList);
        expect(rect.top, greaterThanOrEqualTo(list.top));
        expect(rect.bottom, lessThanOrEqualTo(size.height - bars.bottom));
        expect(rect.top, lessThan(tester.getRect(fileCard).bottom));
        // Every button keeps its hold.
        for (final button in [change, another, again]) {
          expect(tester.widget<ButtonStyleButton>(button).onPressed, isNull);
        }
        // The picker answers: the line goes and the buttons come back.
        await runner.land(tester, null);
        expect(line, findsNothing);
        for (final button in [change, another, again]) {
          expect(tester.widget<ButtonStyleButton>(button).onPressed, isNotNull);
        }
      });
    }

    backupTestWidgets('REG-249.14: on a narrow 320×640 phone scrolled to '
        'the end, Change file… scrolls the least that shows its line '
        'wholly in view ($lang)', (tester) async {
      const size = Size(320, 640);
      final runner = await _pumpRestore(tester, size: size, locale: locale);
      final l10n = _l10n(tester, BackupRestoreScreen);
      final change = find.widgetWithText(TextButton, l10n.backupChangeFile);
      final position = tester.state<ScrollableState>(_restoreList).position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      final list = tester.getRect(_restoreList);
      // The tapped button shows under the top bar.
      expect(tester.getRect(change).center.dy, greaterThanOrEqualTo(list.top));
      await tester.tap(change);
      await tester.pump();
      // Where it would come up with no scroll (before: left there, under
      // the top bar in English).
      final before = position.pixels;
      final unscrolled = tester.getRect(find.byType(BackupBusyLine));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 300));
      final line = find.byType(BackupBusyLine);
      expect(line, findsOneWidget);
      final fileCard = find
          .ancestor(of: change, matching: find.byType(SettingsCard))
          .first;
      expect(find.descendant(of: fileCard, matching: line), findsOneWidget);
      final rect = tester.getRect(line);
      // Wholly in view between the top bar and the navigation bar.
      expect(rect.top, greaterThanOrEqualTo(list.top - 0.01));
      if (unscrolled.top < list.top) {
        // The least scroll: its top at the top bar's foot.
        expect(rect.top, moreOrLessEquals(list.top, epsilon: 0.5));
      } else {
        expect(position.pixels, before);
      }
      expect(rect.bottom, lessThanOrEqualTo(size.height - _bar));
      await runner.land(tester, null);
    });
  }
}
