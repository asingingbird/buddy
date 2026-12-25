import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

final _en = lookupAppLocalizations(const Locale('en'));

/// Owner, 2026-11-15 (after ChkUi70's ⋮ finding): the options dropdowns of
/// Chat, Draw and the Workshop (opened from the options bar or, on a narrow
/// screen, its folded button) take the keyboard as the ⋮ menus do. Enter
/// opens one with focus on its first control, ↓ and ↑ move within it, Esc
/// closes it with focus back on the button that opened it; a tap opens it
/// with no control focused. Before, focus stayed on the button, ↓ left for
/// the controls beside it and Esc put focus on one of those.
void main() {
  setUpAll(loadRealFonts);

  late ProviderContainer container;

  /// The app at [size], with a chat model that takes reasoning effort and
  /// tools (so the Workshop takes it) and an image model.
  Future<void> pumpApp(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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

  /// The dropdown's first section label, shown only while it is open.
  final dropdown = find.text(_en.agentsTitle.toUpperCase());

  /// The focus scope the dropdown's controls are in.
  FocusScopeNode menuScope(WidgetTester tester) =>
      FocusScope.of(tester.element(dropdown));

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await tester.pumpAndSettle();
  }

  for (final surface in ['Chat', 'Draw', 'Workshop']) {
    for (final size in const [Size(1280, 800), Size(390, 844)]) {
      final run = '$surface ${size.width.toInt()}';

      /// The app on [surface]; returns the options button's focus.
      Future<FocusNode> open(WidgetTester tester) async {
        await pumpApp(tester, size);
        final Finder screen;
        switch (surface) {
          case 'Draw':
            container.read(routerProvider).go('/draw');
            await tester.pumpAndSettle();
            screen = find.byType(DrawScreen);
          case 'Workshop':
            Navigator.of(tester.element(find.byType(ChatScreen))).push(
              MaterialPageRoute<void>(builder: (_) => const WorkshopScreen()),
            );
            await tester.pumpAndSettle();
            screen = find.byType(WorkshopScreen);
          default:
            screen = find.byType(ChatScreen);
        }
        final button = find.descendant(
          of: screen,
          matching: find.byWidgetPredicate(
            (w) => w is CapabilityBar || w is FoldedCapabilityButton,
          ),
        );
        expect(button, findsOneWidget);
        return Focus.of(
          tester.element(
            find.descendant(of: button, matching: find.byType(Icon)).first,
          ),
        );
      }

      testWidgets('$run: Enter opens on the first control, the arrows and '
          'Tab stay in the menu, Esc gives focus back to the button', (
        tester,
      ) async {
        final button = await open(tester);
        button.requestFocus();
        await tester.pumpAndSettle();
        await key(tester, LogicalKeyboardKey.enter);
        expect(dropdown, findsOneWidget);
        final scope = menuScope(tester);
        final order = ReadingOrderTraversalPolicy()
            .sortDescendants(scope.traversalDescendants, scope)
            .toList();
        expect(order.length, greaterThan(1));
        FocusNode? focused() => FocusManager.instance.primaryFocus;
        expect(focused(), order[0]);

        // Tab and Shift+Tab step through the controls in order.
        await key(tester, LogicalKeyboardKey.tab);
        expect(focused(), order[1]);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
        await key(tester, LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
        await tester.pumpAndSettle();
        expect(focused(), order[0]);

        // ↓ and ↑ do too, where the control doesn't take them itself (an
        // options dropdown opens its list with them), and never leave.
        bool takesArrows(FocusNode node) {
          var inDropdown = false;
          node.context!.visitAncestorElements((e) {
            inDropdown = e.widget is PanelDropdown;
            return !inDropdown;
          });
          return inDropdown;
        }

        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(scope.hasFocus, isTrue, reason: '↓ stays in the menu');
        if (!takesArrows(order[0])) {
          expect(focused(), order[1]);
          if (!takesArrows(order[1])) {
            await key(tester, LogicalKeyboardKey.arrowUp);
            expect(focused(), order[0]);
          }
        }
        await key(tester, LogicalKeyboardKey.arrowUp);
        expect(scope.hasFocus, isTrue, reason: '↑ stays in the menu');

        // Esc closes an open list first, then the menu.
        for (var i = 0; i < 2 && dropdown.evaluate().isNotEmpty; i++) {
          await key(tester, LogicalKeyboardKey.escape);
        }
        expect(dropdown, findsNothing);
        expect(button.hasPrimaryFocus, isTrue);
      });

      testWidgets('$run: a tap opens it with no control focused', (
        tester,
      ) async {
        final button = await open(tester);
        await tester.tap(
          find.byWidgetPredicate((w) => w is Focus && w.focusNode == button),
        );
        await tester.pumpAndSettle();
        expect(dropdown, findsOneWidget);
        expect(menuScope(tester).hasFocus, isFalse);
        expect(button.hasFocus, isFalse, reason: 'no focus mark on it');
      });

      testWidgets('$run: a mouse click opens and closes it with no focus '
          'mark on the button (ChkUi70 recheck); the menu itself has the '
          'keys meanwhile (REG-267 line 4)', (tester) async {
        final button = await open(tester);
        final before = FocusManager.instance.primaryFocus;
        final bar = find.byWidgetPredicate(
          (w) => w is Focus && w.focusNode == button,
        );
        // One mouse for the whole test: clicks are its presses.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        Future<void> click(Finder f) async {
          final at = tester.getCenter(f);
          await mouse.moveTo(at);
          await tester.pump();
          await mouse.down(at);
          await mouse.up();
        }

        await click(bar);
        await tester.pumpAndSettle();
        expect(dropdown, findsOneWidget);
        expect(button.hasFocus, isFalse, reason: 'no focus mark on it');
        expect(menuScope(tester).hasPrimaryFocus, isTrue);
        expect(before, isNot(menuScope(tester)));
        // The mouse over the menu's first control, then a click on the bar
        // again closes it.
        await mouse.moveTo(tester.getCenter(dropdown));
        await tester.pumpAndSettle();
        await click(bar);
        await tester.pumpAndSettle();
        expect(dropdown, findsNothing);
        expect(button.hasFocus, isFalse, reason: 'no focus mark on it');
      });
    }
  }
}
