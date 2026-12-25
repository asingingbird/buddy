import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

final _en = lookupAppLocalizations(const Locale('en'));

/// APP-19 line 6 (Android 15 emulator): with the Model settings dropdown
/// open (Chat's sliders button, Draw's, the Workshop's options bar), Back
/// went past it: Buddy left from Chat's tab, and Draw's tab went to Chat. A
/// `MenuAnchor` adds no route, so nothing took the Back. Now, as CHK-13
/// step 2 says for pickers, menus and dialogs, Back closes the open dropdown
/// and nothing else; a list open inside it (a [PanelDropdown]) closes first.
void main() {
  // The fonts a phone draws with (support/real_fonts.dart), so a 411 px
  // phone's bar and toolbar fit as on a phone.
  setUpAll(loadRealFonts);

  late List<String> exits;
  late ProviderContainer container;

  /// The app on a 411×914 Android phone with a chat model that takes
  /// reasoning effort and an image model, counting the times Back asks the
  /// system to leave Buddy.
  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.reset);
    exits = [];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.pop') exits.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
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
        apiName: 'o4-mini',
        displayName: 'Thinker',
        // Tools, so the Workshop takes it and shows its options bar.
        caps: ent.ModelCapabilities(acceptsReasoningEffort: true, tools: true),
        tagIds: [],
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm2',
        providerId: 'p1',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image',
        caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
        tagIds: [],
      ),
    );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
  }

  /// The dropdown's first section label, which shows only while it is open.
  final dropdown = find.text(_en.agentsTitle.toUpperCase());

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<void> openModelSettings(WidgetTester tester) async {
    await tester.tap(findTooltip(_en.chatModelSettings).hitTestable());
    await tester.pumpAndSettle();
    expect(dropdown, findsOneWidget);
  }

  testWidgets('Chat: Back closes the Model settings dropdown and Buddy stays; '
      'Back again leaves', (tester) async {
    await pumpApp(tester);
    await openModelSettings(tester);

    await back(tester);
    expect(dropdown, findsNothing);
    expect(exits, isEmpty, reason: 'Back only closed the dropdown');
    expect(find.byType(ChatScreen), findsOneWidget);

    await back(tester);
    expect(exits, hasLength(1), reason: 'at Chat\'s root Back leaves Buddy');
  });

  testWidgets('Chat: a list open in the dropdown closes first, then the '
      'dropdown', (tester) async {
    await pumpApp(tester);
    await openModelSettings(tester);
    final effort = find.byWidgetPredicate((w) => w is PanelDropdown);
    expect(effort, findsOneWidget);
    await tester.tap(effort);
    await tester.pumpAndSettle();
    // The open list shows the effort levels in its own overlay.
    final levels = find.text(_en.levelHigh);
    expect(levels, findsWidgets);

    await back(tester);
    expect(levels, findsNothing);
    expect(dropdown, findsOneWidget, reason: 'the dropdown stays open');

    await back(tester);
    expect(dropdown, findsNothing);
    expect(exits, isEmpty);
  });

  testWidgets('Draw: Back closes the Model settings dropdown and Draw stays', (
    tester,
  ) async {
    await pumpApp(tester);
    container.read(routerProvider).go('/draw');
    await tester.pumpAndSettle();
    expect(find.byType(DrawScreen), findsOneWidget);
    await openModelSettings(tester);

    await back(tester);
    expect(dropdown, findsNothing);
    expect(container.read(routerProvider).state.uri.path, '/draw');
    expect(find.byType(DrawScreen), findsOneWidget);
    expect(exits, isEmpty);

    await back(tester);
    expect(
      container.read(routerProvider).state.uri.path,
      '/',
      reason: 'Back at Draw\'s root goes to Chat, as before',
    );
  });

  testWidgets('Workshop: Back closes the options dropdown and the Workshop '
      'stays', (tester) async {
    await pumpApp(tester);
    final navigator = Navigator.of(tester.element(find.byType(ChatScreen)));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const WorkshopScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(WorkshopOptionsBar));
    await tester.pumpAndSettle();
    expect(dropdown, findsOneWidget);

    await back(tester);
    expect(dropdown, findsNothing);
    expect(find.byType(WorkshopScreen), findsOneWidget);
    expect(exits, isEmpty);
  });
}
