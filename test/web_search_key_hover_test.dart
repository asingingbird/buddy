import 'dart:ui' show PointerDeviceKind;

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  const keys = ['first-key', 'second-key'];

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    await container.read(searchConfigRepoProvider).setKeys('tavily', keys);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  testWidgets('an API key row highlights while hovered as a 10 px rounded '
      'rectangle inset 4 px, as its stripe, and lifts as a 16 px rounded '
      'card (owner, 2026-11-15, R5 A)', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, const WebSearchSettingsScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('engine-tavily')),
        matching: find.text('API keys'),
      ),
    );
    await tester.pumpAndSettle();

    Finder row(int k) =>
        find.byKey(ValueKey('tavily-key-$k-${keys[k].hashCode}'));
    BoxDecoration fill(int k) =>
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: row(k),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    Color shown(int k) => fill(k).color ?? Colors.transparent;
    final card = tester.getRect(
      find
          .descendant(
            of: find.byKey(const ValueKey('engine-tavily')),
            matching: find.byType(SettingsCard),
          )
          .first,
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    // The second key keeps its stripe; hovering draws over it.
    for (final k in [0, 1]) {
      final box = tester.getRect(
        find.descendant(of: row(k), matching: find.byType(DecoratedBox)).first,
      );
      expect(box.left - card.left, 4, reason: 'key ${k + 1}');
      expect(card.right - box.right, 4, reason: 'key ${k + 1}');
      // Nothing in the row moved: the handle still starts 16 px in.
      expect(
        tester
                .getRect(
                  find.descendant(
                    of: row(k),
                    matching: find.byType(ReorderableDragStartListener),
                  ),
                )
                .left -
            card.left,
        AppSpacing.md,
        reason: 'key ${k + 1}',
      );
      final rest = shown(k);
      // Over the masked key's text, not a button.
      await mouse.moveTo(
        tester.getCenter(
          find.descendant(of: row(k), matching: find.byType(Expanded)).first,
        ),
      );
      await tester.pump();
      expect(shown(k), isNot(rest), reason: 'key ${k + 1} hovered');
      expect(shown(k).a, greaterThan(rest.a), reason: 'key ${k + 1}');
      expect(
        fill(k).borderRadius,
        BorderRadius.circular(AppRadius.sm),
        reason: 'key ${k + 1}',
      );
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(shown(k), rest, reason: 'key ${k + 1} left');
    }

    // Dragged with a mouse, the pointer stays over the lifted key: the
    // lifted copy is a plain card, with no hover tint inside it.
    final drag = await tester.startGesture(
      tester.getCenter(
        find.descendant(
          of: row(0),
          matching: find.byType(ReorderableDragStartListener),
        ),
      ),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 30));
    await drag.moveBy(const Offset(0, 20));
    await tester.pump(const Duration(milliseconds: 250));
    await drag.moveBy(const Offset(0, 2));
    await tester.pump();
    final lifted = find.ancestor(
      of: row(0),
      matching: find.byWidgetPredicate(
        (w) =>
            w is Material &&
            w.borderRadius == BorderRadius.circular(AppRadius.md),
      ),
    );
    expect(lifted, findsOneWidget);
    final inside =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: lifted,
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect(inside.color, isNull, reason: 'no hover tint on the lifted key');
    await drag.up();
    await tester.pumpAndSettle();
  });
}
