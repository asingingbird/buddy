// The owner's eleventh-review cards on shared dialogs, buttons and search,
// built with their recommended options (owner, 2026-11-12): XC-52.1 (Weather's
// Add a city, Web search's Add key, the speaker form and Draw's Retry are form
// dialogs, as wide as Rename), XC-52.2 (the buttons on a row of Agents,
// Skills, Web search's keys and Weather's countries name the row) and
// REG-249.9 (Search shows 0/0 only where "No matches" doesn't fit beside what
// was typed). The fonts a phone draws with (support/real_fonts.dart), so
// sizes are real.

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/rename_dialog.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

final _en = lookupAppLocalizations(const Locale('en'));

/// Android's status bar and gesture bar.
const _bars = FakeViewPadding(top: 24, bottom: 24);

/// Draw with one finished drawing; a retry is recorded, nothing is drawn.
class _Draw extends DrawController {
  _Draw(this._state);
  final DrawState _state;
  final retried = <String>[];

  @override
  DrawState build() => _state;

  @override
  Future<void> regenerate(
    DrawAttempt attempt, {
    String extraInstruction = '',
  }) async => retried.add(extraInstruction);

  // Retry's check before its dialog (DRAW-RETRY-OWNMODEL B) reads the
  // models; this card can always be retried.
  @override
  Future<bool> retryRefused(DrawAttempt attempt) async => false;
}

void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  void window(
    WidgetTester tester,
    Size size, {
    double scale = 1,
    FakeViewPadding insets = FakeViewPadding.zero,
  }) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = insets;
    tester.view.viewPadding = insets;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// The open dialog's surface: its Material, inside the dialog's margins.
  Rect dialogRect(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byType(AlertDialog).last,
          matching: find.byType(Material),
        )
        .first,
  );

  /// Rename's rect in a [size] window: the form dialog the others match.
  Future<Rect> renameRect(WidgetTester tester, Size size) async {
    window(tester, size);
    await tester.pumpWidget(
      l10nHost(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showRenameDialog(context, current: 'Notes'),
            child: const Text('open'),
          ),
        ),
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final rect = dialogRect(tester);
    await tester.tap(find.text(_en.actionCancel));
    await tester.pumpAndSettle();
    return rect;
  }

  /// The whole app in its shell at [location], on [db].
  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    required Size size,
    required String location,
    Locale locale = const Locale('en'),
  }) async {
    window(tester, size, insets: _bars);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go(location);
    await tester.pumpAndSettle();
    return container;
  }

  /// Web search's settings with two Tavily keys, their list open.
  Future<ProviderContainer> pumpWebSearch(
    WidgetTester tester, {
    required Size size,
    Locale locale = const Locale('en'),
  }) async {
    final container = await pumpApp(
      tester,
      size: size,
      location: '/settings/search',
      locale: locale,
    );
    await tester.runAsync(
      () => container.read(searchConfigRepoProvider).setKeys('tavily', [
        'tvly-first-secret-0001',
        'tvly-second-secret-0002',
      ]),
    );
    // Opened again so the screen loads the keys.
    container.read(routerProvider).go('/settings/general');
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/settings/search');
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(locale);
    final tavily = find.byKey(const ValueKey('engine-tavily'));
    await tester.ensureVisible(
      find.descendant(of: tavily, matching: find.text(l10n.webSearchApiKeys)),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: tavily, matching: find.text(l10n.webSearchApiKeys)),
    );
    await tester.pumpAndSettle();
    return container;
  }

  /// Draw with one finished drawing, and its controller.
  Future<_Draw> pumpDraw(WidgetTester tester, {required Size size}) async {
    window(tester, size);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final draw = _Draw(
      const DrawState(
        attempts: [
          DrawAttempt(
            id: 'att-1',
            request: ImageRequest(
              modelRef: 'openai/dall-e-3',
              prompt: 'A lighthouse at dusk',
            ),
            candidates: [
              DrawCandidate(fileId: 'file-1', mime: 'image/png', index: 0),
            ],
          ),
        ],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(() => draw),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(container, const DrawScreen(), theme: AppTheme.light()),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    return draw;
  }

  /// A speech model's speakers, hosted alone (in the app they sit in the
  /// model's dialog), with the speakers it reports.
  Future<List<List<Speaker>>> pumpSpeakers(
    WidgetTester tester, {
    required Size size,
  }) async {
    window(tester, size);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    final reported = <List<Speaker>>[];
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        SingleChildScrollView(
          child: SpeakersBlock(
            modelId: 'voices',
            initialSpeakers: const [
              Speaker(
                name: 'Alice',
                voiceId: 'a',
                gender: SpeakerGender.unspecified,
                description: '',
              ),
            ],
            onChanged: (speakers, _) => reported.add(speakers),
          ),
        ),
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    return reported;
  }

  group('XC-52.1: the four dialogs with a field are form dialogs', () {
    for (final (name, size, width) in const [
      ('390 px phone', Size(390, 844), 310.0),
      ('1280 px window', Size(1280, 800), 468.0),
    ]) {
      testWidgets('$name: Rename is $width px wide', (tester) async {
        final rename = await renameRect(tester, size);
        expect(rename.width, width);
        expect(rename.center.dx, size.width / 2);
      });

      testWidgets("$name: Weather's Add a city is as wide as Rename, and "
          'Cancel adds nothing', (tester) async {
        final rename = await renameRect(tester, size);
        final container = await pumpApp(
          tester,
          size: size,
          location: '/tools/weather',
        );
        final before = container.read(savedCitiesProvider);
        await tester.ensureVisible(find.text(_en.weatherAddCity));
        await tester.pumpAndSettle();
        await tester.tap(find.text(_en.weatherAddCity));
        await tester.pumpAndSettle();
        expect(find.text(_en.weatherAddACity), findsOneWidget);
        final dialog = dialogRect(tester);
        expect(dialog.width, rename.width);
        expect(dialog.left, rename.left);
        await tester.enterText(find.byType(TextField).last, 'Lyon');
        await tester.tap(find.text(_en.actionCancel));
        await tester.pumpAndSettle();
        expect(find.text(_en.weatherAddACity), findsNothing);
        expect(container.read(savedCitiesProvider), before);
        expect(tester.takeException(), isNull);
      });

      testWidgets("$name: Web search's Add key is as wide as Rename, and "
          'Cancel adds no key', (tester) async {
        final rename = await renameRect(tester, size);
        final container = await pumpWebSearch(tester, size: size);
        final tavily = find.byKey(const ValueKey('engine-tavily'));
        final add = find.descendant(
          of: tavily,
          matching: find.text(_en.webSearchAddKey),
        );
        await tester.ensureVisible(add);
        await tester.pumpAndSettle();
        await tester.tap(add);
        await tester.pumpAndSettle();
        expect(find.text(_en.webSearchAddEngineKey('Tavily')), findsOneWidget);
        final dialog = dialogRect(tester);
        expect(dialog.width, rename.width);
        expect(dialog.left, rename.left);
        await tester.enterText(
          find.widgetWithText(TextField, _en.webSearchApiKey),
          'tvly-third',
        );
        await tester.tap(find.text(_en.actionCancel));
        await tester.pumpAndSettle();
        expect(find.text(_en.webSearchAddEngineKey('Tavily')), findsNothing);
        expect(
          await tester.runAsync(
            () => container.read(searchConfigRepoProvider).keysFor('tavily'),
          ),
          ['tvly-first-secret-0001', 'tvly-second-secret-0002'],
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets('$name: the speaker form is as wide as Rename, and Cancel '
          'adds no speaker', (tester) async {
        final rename = await renameRect(tester, size);
        final reported = await pumpSpeakers(tester, size: size);
        await tester.tap(find.widgetWithText(ActionChip, _en.actionAdd));
        await tester.pumpAndSettle();
        expect(find.text(_en.settingsVoiceAddSpeaker), findsOneWidget);
        final dialog = dialogRect(tester);
        expect(dialog.width, rename.width);
        expect(dialog.left, rename.left);
        final form = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await tester.enterText(form.at(0), 'Bob');
        await tester.enterText(form.at(1), 'b');
        await tester.tap(find.text(_en.actionCancel));
        await tester.pumpAndSettle();
        expect(find.text(_en.settingsVoiceAddSpeaker), findsNothing);
        expect(reported.every((speakers) => speakers.length == 1), isTrue);
        expect(find.text('Bob'), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets("$name: Draw's Retry is as wide as Rename, and Cancel "
          'retries nothing', (tester) async {
        final rename = await renameRect(tester, size);
        final draw = await pumpDraw(tester, size: size);
        await tester.tap(findTooltip(_en.actionRetry).first);
        await tester.pumpAndSettle();
        expect(find.text(_en.drawEditHint), findsOneWidget);
        final dialog = dialogRect(tester);
        expect(dialog.width, rename.width);
        expect(dialog.left, rename.left);
        await tester.tap(find.text(_en.actionCancel));
        await tester.pumpAndSettle();
        expect(find.text(_en.drawEditHint), findsNothing);
        expect(draw.retried, isEmpty);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('each form still submits: a city, a key, a speaker and a '
        'retry', (tester) async {
      const size = Size(390, 844);
      final weather = await pumpApp(
        tester,
        size: size,
        location: '/tools/weather',
      );
      await tester.ensureVisible(find.text(_en.weatherAddCity));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_en.weatherAddCity));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, _en.weatherCity),
        'Lyon',
      );
      // Add turns on once a city is typed (XC-70.5 A).
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, _en.actionAdd));
      await tester.pumpAndSettle();
      expect(
        weather.read(savedCitiesProvider).map((c) => c.city),
        contains('Lyon'),
      );

      final search = await pumpWebSearch(tester, size: size);
      final add = find.descendant(
        of: find.byKey(const ValueKey('engine-tavily')),
        matching: find.text(_en.webSearchAddKey),
      );
      await tester.ensureVisible(add);
      await tester.pumpAndSettle();
      await tester.tap(add);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, _en.webSearchApiKey),
        'tvly-third',
      );
      // Add turns on once a key is typed (SET-47 line 7).
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, _en.actionAdd));
      await tester.pumpAndSettle();
      expect(
        await tester.runAsync(
          () => search.read(searchConfigRepoProvider).keysFor('tavily'),
        ),
        ['tvly-first-secret-0001', 'tvly-second-secret-0002', 'tvly-third'],
      );

      final reported = await pumpSpeakers(tester, size: size);
      await tester.tap(find.widgetWithText(ActionChip, _en.actionAdd));
      await tester.pumpAndSettle();
      final form = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(form.at(0), 'Bob');
      await tester.enterText(form.at(1), 'b');
      // Save turns on once a name and a voice ID are typed (XC-70.5 A).
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, _en.actionSave));
      await tester.pumpAndSettle();
      expect(reported.last.map((s) => s.name), ['Alice', 'Bob']);

      final draw = await pumpDraw(tester, size: size);
      await tester.tap(findTooltip(_en.actionRetry).first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'warmer light');
      await tester.tap(find.widgetWithText(FilledButton, _en.actionRetry));
      await tester.pumpAndSettle();
      expect(draw.retried, ['warmer light']);
      expect(tester.takeException(), isNull);
    });
  });

  group('XC-52.2: a button on one of several rows names its row', () {
    /// Agents with two agents and a skill, on [tab].
    Future<void> pumpAgents(
      WidgetTester tester, {
      required int tab,
      required Locale locale,
    }) async {
      window(tester, const Size(390, 844), insets: _bars);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      await tester.runAsync(() async {
        await c.read(agentRegistryProvider.future);
        final loader = c.read(agentLoaderProvider);
        await loader.saveSkill(
          const Skill(id: 's1', name: 'Cite sources', instructions: 'Cite.'),
        );
        await loader.saveSkill(
          const Skill(id: 's2', name: 'Plain words', instructions: 'Plain.'),
        );
        for (final (id, name) in const [
          ('a1', 'Travel planner'),
          ('a2', 'Painter'),
        ]) {
          await loader.saveAgent(
            Agent(id: id, name: name, surface: AgentSurface.chat),
          );
        }
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          // Settings › Agents or Settings › Skills (owner, 2026-11-14).
          tab == 0 ? const AgentsScreen() : const SkillsScreen(),
          locale: locale,
          theme: AppTheme.light(),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// The row's list tile holding [name].
    Finder row(String name) =>
        find.ancestor(of: find.text(name), matching: find.byType(ListTile));

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      final tag = locale.languageCode;

      // Duplicate, Share and Delete are in the row's ⋮, which names the
      // agent (owner, 2026-11-19, MENU-1 A; named buttons from request 33
      // until then).
      testWidgets("$tag: Agents' ⋮ names the agent", (tester) async {
        await pumpAgents(tester, tab: 0, locale: locale);
        for (final name in const ['Travel planner', 'Painter']) {
          final tip = l10n.moreActionsNamed(name);
          expect(
            find.descendant(of: row(name), matching: findTooltip(tip)),
            findsOneWidget,
            reason: tip,
          );
          expect(
            find.descendant(of: row(name), matching: find.byType(IconButton)),
            findsOneWidget,
            reason: 'one button on the row',
          );
        }
        expect(findTooltip(l10n.agentDelete), findsNothing);
        expect(findTooltip(l10n.actionDelete), findsNothing);
      });

      testWidgets("$tag: Skills' ⋮ names the skill", (tester) async {
        await pumpAgents(tester, tab: 1, locale: locale);
        for (final name in const ['Cite sources', 'Plain words']) {
          final tip = l10n.moreActionsNamed(name);
          expect(
            find.descendant(of: row(name), matching: findTooltip(tip)),
            findsOneWidget,
            reason: tip,
          );
          expect(
            find.descendant(of: row(name), matching: find.byType(IconButton)),
            findsOneWidget,
            reason: 'one button on the row',
          );
        }
        expect(findTooltip(l10n.actionShare), findsNothing);
        expect(findTooltip(l10n.skillDelete), findsNothing);
      });

      testWidgets("$tag: Web search's Re-check and Remove name the key by "
          'its number', (tester) async {
        await pumpWebSearch(tester, size: const Size(390, 844), locale: locale);
        for (final n in const [1, 2]) {
          for (final tip in [
            l10n.webSearchRecheckKeyNumbered(n),
            l10n.webSearchRemoveKeyNumbered(n),
          ]) {
            expect(findTooltip(tip), findsOneWidget, reason: tip);
          }
        }
        // Key 2's buttons are on the row whose badge reads 2.
        final row2 = find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('tavily-key-1-'),
        );
        expect(
          find.descendant(of: row2, matching: find.text('2')),
          findsOneWidget,
        );
        for (final tip in [
          l10n.webSearchRecheckKeyNumbered(2),
          l10n.webSearchRemoveKeyNumbered(2),
        ]) {
          expect(
            find.descendant(of: row2, matching: findTooltip(tip)),
            findsOneWidget,
            reason: tip,
          );
        }
      });

      testWidgets("$tag: Weather's Edit names the country", (tester) async {
        await pumpApp(
          tester,
          size: const Size(390, 844),
          location: '/tools/weather',
          locale: locale,
        );
        final france = find.ancestor(
          of: find.text('France'),
          matching: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_CountryCard',
          ),
        );
        expect(
          find.descendant(
            of: france,
            matching: findTooltip(l10n.weatherEditCitiesIn('France')),
          ),
          findsOneWidget,
        );
      });
    }

    test('the Chinese names space a verb from the name it acts on', () {
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(zh.moreActionsNamed('Painter'), 'Painter 的更多操作');
      expect(zh.deleteNamed('Painter'), '删除 Painter');
      expect(zh.webSearchRecheckKeyNumbered(2), '重新检查密钥 2（会消耗一次请求）');
      expect(zh.webSearchRemoveKeyNumbered(2), '移除密钥 2');
      expect(zh.weatherEditCitiesIn('France'), '编辑 France 的城市');
    });
  });

  group('REG-249.9: 0/0 only where "No matches" does not fit beside the '
      'query', () {
    /// Chat's search bar (16 px before it, 8 after) with [query] typed into
    /// it and nothing found; returns its controller.
    Future<TextEditingController> pumpBar(
      WidgetTester tester, {
      required double width,
      double scale = 1,
      Locale locale = const Locale('en'),
      String query = '',
    }) async {
      window(tester, Size(width, 700), scale: scale);
      final controller = TextEditingController(text: query);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        l10nHost(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 40, 8, 0),
            child: Align(
              alignment: Alignment.topCenter,
              child: StatefulBuilder(
                builder: (context, setState) => FindBar(
                  controller: controller,
                  total: 0,
                  current: 0,
                  onChanged: (_) => setState(() {}),
                  onStep: (_) {},
                  onClose: () {},
                ),
              ),
            ),
          ),
          locale: locale,
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      return controller;
    }

    /// How far the field's text is scrolled: 0 while all of it shows.
    double scrolled(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(EditableText),
            matching: find.byType(Scrollable),
          ),
        )
        .position
        .pixels;

    String shown() => find.text('0/0').evaluate().isNotEmpty
        ? '0/0'
        : find.text(_en.searchNoMatches).evaluate().isNotEmpty
        ? 'words'
        : 'none';

    for (final (width, short, long) in const [
      (320.0, 'words', '0/0'),
      (360.0, 'words', '0/0'),
      (390.0, 'words', 'words'),
    ]) {
      testWidgets('${width.toInt()} px ×1: "zebra" shows $short, "zebra '
          'crossing" $long, the query whole', (tester) async {
        await pumpBar(tester, width: width, query: 'zebra');
        expect(shown(), short);
        expect(scrolled(tester), 0);
        await pumpBar(tester, width: width, query: 'zebra crossing');
        expect(shown(), long);
        expect(scrolled(tester), 0, reason: 'the typed text shows whole');
      });

      testWidgets('${width.toInt()} px ×1: typing on, the words give way '
          'once, just before they would push the query out of view', (
        tester,
      ) async {
        final controller = await pumpBar(tester, width: width);
        const query = 'zebra crossing at the corner of the square';
        var swapped = false;
        for (var i = 1; i <= query.length; i++) {
          await tester.enterText(find.byType(TextField), query.substring(0, i));
          await tester.pumpAndSettle();
          final now = shown();
          if (swapped) {
            expect(
              now,
              '0/0',
              reason: 'once swapped it stays: "${controller.text}"',
            );
          } else if (now == '0/0') {
            swapped = true;
            // The room the text and the count share, measured: from where
            // the text starts to where the count ends; widths in the style
            // the field draws its text with. The words beside
            // this text, and the caret's 3 px after it, would not fit in
            // it; beside the text one letter shorter they did.
            final room =
                tester.getRect(find.text('0/0')).right -
                tester.getRect(find.byType(EditableText)).left;
            final style = tester
                .widget<EditableText>(find.byType(EditableText))
                .style;
            double width(String text) {
              final painter = TextPainter(
                text: TextSpan(text: text, style: style),
                textDirection: TextDirection.ltr,
              )..layout();
              final w = painter.width;
              painter.dispose();
              return w;
            }

            final words = width(_en.searchNoMatches);
            expect(
              width(query.substring(0, i)) + words + 3,
              greaterThan(room),
              reason: 'at "${controller.text}"',
            );
            expect(
              width(query.substring(0, i - 1)) + words + 3,
              lessThanOrEqualTo(room),
              reason: 'one letter before "${controller.text}"',
            );
          } else {
            expect(now, 'words');
            expect(
              scrolled(tester),
              0,
              reason: 'beside the words, "${controller.text}" shows whole',
            );
          }
        }
        expect(swapped, width < 400, reason: 'a long query swaps at last');
      });
    }

    testWidgets('zh 320 px ×1: 无匹配 beside a short query', (tester) async {
      await pumpBar(
        tester,
        width: 320,
        locale: const Locale('zh'),
        query: 'zebra',
      );
      expect(find.text('无匹配'), findsOneWidget);
      expect(scrolled(tester), 0);
    });

    for (final width in const [320.0, 360.0]) {
      testWidgets('${width.toInt()} px at OS text ×2: still 0/0, as the '
          'owner chose', (tester) async {
        await pumpBar(tester, width: width, scale: 2, query: 'zebra');
        expect(shown(), '0/0');
        expect(scrolled(tester), 0);
      });
    }
  });
}
