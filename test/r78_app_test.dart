import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app_exit_guard.dart';
import 'package:buddy/app/database_gate.dart';
import 'package:buddy/app/privacy_notice.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart' show Agent;
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 't2_chat_widgets_test.dart' show RecordingVoice;

/// Reads work, every write fails as on a completely full disk.
class _FullDiskSettings extends SettingsRepo {
  _FullDiskSettings(super.db);
  final writes = <String>[];

  Never _full(String key) {
    writes.add(key);
    throw SqliteException(
      extendedResultCode: 13,
      message: 'database or disk is full',
    );
  }

  @override
  Future<void> setString(String key, String value) async => _full(key);

  @override
  Future<void> remove(String key) async => _full(key);
}

class _StartupStore extends AttachmentStore {
  _StartupStore(super.db);
  @override
  Future<int> recountReferences() async => 0;
}

void main() {
  group('REG-283: a full disk still opens Buddy', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    Future<(ProviderContainer, _FullDiskSettings)> gate() async {
      final settings = _FullDiskSettings(db);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsRepoProvider.overrideWithValue(settings),
          attachmentStoreProvider.overrideWithValue(_StartupStore(db)),
        ],
      );
      addTearDown(container.dispose);
      await container.read(databaseReadyProvider.future);
      // The notifiers' own scheduled loads run too.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return (container, settings);
    }

    test('a stored bar opens with no write at the gate', () async {
      final saved = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      await saved.read(navConfigProvider.notifier).load();
      await saved.read(navConfigProvider.notifier).show('translate');
      saved.dispose();

      final (container, settings) = await gate();
      expect(container.read(navConfigProvider).visible, contains('translate'));
      expect(settings.writes, isEmpty);
    });

    test(
      'a bar that needs healing still opens when the healing save fails',
      () async {
        await SettingsRepo(db).setString(
          'nav.bar.config',
          '{"visible":["chat","retired-tool","translate","settings"],'
              '"hidden":[]}',
        );
        final (container, settings) = await gate();
        final bar = container.read(navConfigProvider);
        expect(bar.visible, ['chat', 'translate', 'settings']);
        expect(settings.writes, contains('nav.bar.config'));
      },
    );

    test(
      'the retired font key that cannot be removed does not block',
      () async {
        final saved = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        await saved.read(navConfigProvider.notifier).load();
        saved.dispose();
        await SettingsRepo(db).setString('ui.chineseFont', 'Noto Sans SC');

        final (_, settings) = await gate();
        // Tried (the gate's load and the notifier's own), never fatal.
        expect(settings.writes, isNotEmpty);
        expect(settings.writes, everyElement('ui.chineseFont'));
      },
    );
  });

  group('APP-24 line 2: the privacy notice is read only through Continue', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    testWidgets('Android Back closes it unread; it shows again', (
      tester,
    ) async {
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Consumer(
            builder: (context, ref, _) => Center(
              child: TextButton(
                onPressed: () => showPrivacyNoticeIfNeeded(context, ref),
                child: const Text('open'),
              ),
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Before you start'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Before you start'), findsNothing);
      expect(
        await c.read(settingsRepoProvider).getBool(kPrivacyNoticeSeenKey),
        isNull,
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Before you start'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(
        await c.read(settingsRepoProvider).getBool(kPrivacyNoticeSeenKey),
        isTrue,
      );
    });
  });

  group('APP-24 line 4: list screens and the router free what they made', () {
    for (final (name, screen) in <(String, Widget)>[
      ('Chat', const ChatScreen()),
      ('Draw', const DrawScreen()),
      ('the Workshop', const WorkshopScreen()),
    ]) {
      testWidgets('$name leaves no ValueNotifier undisposed', (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            providersControllerProvider.overrideWith(_Providers.new),
            voiceStatusProvider.overrideWith(RecordingVoice.new),
            drawControllerProvider.overrideWith(_Draw.new),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await tester.runAsync(db.close);
        });
        tester.view.physicalSize = const Size(1000, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(() async {
          await container.read(providersControllerProvider.future);
          await container.read(agentRegistryProvider.future);
        });
        // Made once and kept: the exit guard's static notifier and
        // Flutter's own inspector switch.
        expect(AppExitGuard.blockingDataOperation.value, isFalse);
        expect(
          WidgetsBinding.instance.debugShowWidgetInspectorOverrideNotifier,
          isNotNull,
        );
        final live = <Object>{};
        void track(ObjectEvent event) {
          if (event.object is! ValueNotifier) return;
          if (event is ObjectCreated) live.add(event.object);
          if (event is ObjectDisposed) live.remove(event.object);
        }

        FlutterMemoryAllocations.instance.addListener(track);
        addTearDown(
          () => FlutterMemoryAllocations.instance.removeListener(track),
        );
        await tester.pumpWidget(l10nProviderHost(container, screen));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(live, isNotEmpty, reason: 'the screen made its notifiers');
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        expect(live, isEmpty);
      });
    }

    test('the router goes with its provider scope', () {
      final container = ProviderContainer();
      final router = container.read(routerProvider);
      container.dispose();
      expect(
        () => ChangeNotifier.debugAssertNotDisposed(router.routerDelegate),
        throwsFlutterError,
      );
    });
  });

  group('APP-23: an open picker list blocks the page for a screen reader', () {
    final items = [for (var i = 0; i < 4; i++) 'Item $i'];

    Widget pill(String name) => MenuPickerField<String>.pill(
      value: items.first,
      items: items,
      itemLabel: (v) => v,
      onChanged: (_) {},
      width: 200,
      semanticLabel: name,
    );

    List<String> actionable() => [
      for (final node
          in find.semantics.byAction(SemanticsAction.tap).evaluate())
        node.label,
    ];

    testWidgets('with a list open, only its rows can be reached', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  pill('Source language'),
                  const SizedBox(height: 260),
                  pill('Target language'),
                  TextButton(
                    onPressed: () {},
                    child: const Text('Page action'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(actionable(), containsAll(['Page action', 'Target language']));

      await tester.tap(find.text('Item 0').first);
      await tester.pumpAndSettle();
      expect(find.text('Item 3'), findsOneWidget);
      expect(actionable(), unorderedEquals(items));

      // So no second list can open from under the first.
      expect(find.semantics.byLabel('Target language').evaluate(), isEmpty);

      await tester.tap(find.text('Item 2'));
      await tester.pumpAndSettle();
      expect(actionable(), containsAll(['Page action', 'Target language']));
      semantics.dispose();
    });
  });

  group('APP-24 line 1: an open list closes when the window turns', () {
    testWidgets('Translate-like target list, phone turned on its side', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final items = [for (var i = 0; i < 12; i++) 'Language $i'];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.only(top: 80, left: 200),
              child: MenuPickerField<String>.pill(
                value: items.first,
                items: items,
                itemLabel: (v) => v,
                onChanged: (_) {},
                width: 140,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Language 0'));
      await tester.pumpAndSettle();
      expect(find.text('Language 5'), findsOneWidget);

      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(find.text('Language 5'), findsNothing);
      expect(find.text('Language 0'), findsOneWidget);

      // Opened again, it fits the turned window and scrolls to the end.
      await tester.tap(find.text('Language 0'));
      await tester.pumpAndSettle();
      final list = find.byType(ListView);
      expect(tester.getRect(list).bottom, lessThanOrEqualTo(390));
      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)),
      );
      expect(scrollable.position.maxScrollExtent, greaterThan(0));
    });

    testWidgets('an owner whose onClose updates the page still closes it', (
      tester,
    ) async {
      // As Dictation's language list: closing republishes its controls.
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final closes = ValueNotifier(0);
      addTearDown(closes.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ValueListenableBuilder<int>(
              valueListenable: closes,
              builder: (context, n, _) => Column(
                children: [
                  Text('closed $n'),
                  MenuPickerField<String>.custom(
                    value: 'en',
                    items: const ['en', 'zh'],
                    itemLabel: (v) => 'Language $v',
                    onSelected: (_) {},
                    onClose: () => closes.value++,
                    triggerBuilder: (context, open) =>
                        TextButton(onPressed: open, child: const Text('Open')),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Language zh'), findsOneWidget);

      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Language zh'), findsNothing);
      expect(find.text('closed 1'), findsOneWidget);
    });
  });

  group(
    'XC-61 line 11: Agents and Skills never say empty before they know',
    () {
      final l10n = lookupAppLocalizations(const Locale('en'));

      Future<void> pump(
        WidgetTester tester,
        Widget screen,
        List<Override> overrides,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
          // A failed load stays failed, as on a device after its retries.
          retry: (_, _) => null,
        );
        addTearDown(() async {
          container.dispose();
          await tester.runAsync(db.close);
        });
        tester.view.physicalSize = const Size(1000, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(l10nProviderHost(container, screen));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
      }

      for (final (name, screen, empty, override)
          in <
            (
              String,
              Widget,
              String,
              Override Function(Future<Never> Function()),
            )
          >[
            (
              'Agents',
              const AgentsScreen(),
              l10n.agentsEmpty,
              (load) => agentsProvider.overrideWith(() => _Agents(load)),
            ),
            (
              'Skills',
              const SkillsScreen(),
              l10n.skillsEmpty,
              (load) =>
                  agentRegistryProvider.overrideWith(() => _Registry(load)),
            ),
          ]) {
        testWidgets('$name: a library that can\'t be read says so', (
          tester,
        ) async {
          await pump(tester, screen, [
            override(() async => throw const FileSystemException('unreadable')),
          ]);
          expect(find.text(l10n.errorGeneral), findsOneWidget);
          expect(find.text(empty), findsNothing);
        });

        testWidgets('$name: a library still loading shows the spinner', (
          tester,
        ) async {
          final never = Completer<Never>();
          await pump(tester, screen, [override(() => never.future)]);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          expect(find.text(empty), findsNothing);
        });
      }
    },
  );
}

/// A chat model that can call tools, so Chat and the Workshop run on it.
const _chatModel = ent.Model(
  id: 'chat',
  providerId: 'p',
  apiName: 'fake-slow',
  displayName: 'Fake Slow',
  caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
);

final _imageModel = ent.Model(
  id: 'image',
  providerId: 'p',
  apiName: 'gpt-image-1',
  displayName: 'Fake Image',
  caps: ent.ModelCapabilities.infer('gpt-image-1'),
);

/// Draw with nothing generating, as the model-bar tests have it.
class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(draft: DrawDraft());
}

class _Agents extends AgentsNotifier {
  _Agents(this.load);
  final Future<Never> Function() load;
  @override
  Future<List<Agent>> build() => load();
}

class _Registry extends AgentRegistry {
  _Registry(this.load);
  final Future<Never> Function() load;
  @override
  Future<AgentLibrary> build() => load();
}

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async =>
      ProvidersState(models: [_chatModel, _imageModel]);
}
