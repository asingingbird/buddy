import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart' show ReasoningEffort;
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/side_app.dart';

const _eightRatios = [
  '1:1',
  '2:3',
  '3:2',
  '3:4',
  '4:3',
  '9:16',
  '16:9',
  '21:9',
];
const _elevenRatios = [
  '1:1',
  '1:4',
  '1:8',
  '2:3',
  '3:2',
  '3:4',
  '4:1',
  '4:3',
  '8:1',
  '9:16',
  '16:9',
];

class _Ratios extends DrawController {
  _Ratios(this.ratios);
  final List<String> ratios;
  @override
  DrawState build() => DrawState(
    draft: const DrawDraft(modelRef: 'p/m', aspectRatio: '1:1'),
    capabilities: ImageCapabilities(aspectRatios: ratios),
  );
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  testWidgets(
    'APP-26.2 owns scrollbar padding without moving the list; XC-65 bounds an upward list',
    (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<Rect> open(FakeViewPadding padding) async {
        tester.view.padding = padding;
        tester.view.viewPadding = padding;
        await tester.pumpWidget(
          l10nHost(
            Scaffold(
              body: Builder(
                builder: (context) => MediaQuery.removePadding(
                  context: context,
                  removeLeft: true,
                  removeRight: true,
                  removeTop: true,
                  removeBottom: true,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: SizedBox(
                      width: 304,
                      child: Column(
                        children: [
                          const SizedBox(height: 300),
                          PanelDropdown<int>(
                            value: 0,
                            options: const [0, 1, 2, 3, 4, 5, 6],
                            label: (v) => '$v',
                            onSelected: (_) {},
                            width: 304,
                            groupId: 'padding',
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byType(PanelDropdown<int>));
        await tester.pumpAndSettle();
        final list = find.byKey(const ValueKey('panel-dropdown-list'));
        final scrollbar = find.descendant(
          of: list,
          matching: find.byType(Scrollbar),
        );
        expect(
          MediaQuery.paddingOf(tester.element(scrollbar)),
          EdgeInsets.zero,
        );
        final rect = tester.getRect(list);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        return rect;
      }

      await tester.pumpWidget(l10nHost(const SizedBox()));
      final unpadded = await open(const FakeViewPadding());
      final right = await open(const FakeViewPadding(right: 48));
      final left = await open(const FakeViewPadding(left: 48));
      expect(right, unpadded);
      expect(left, unpadded);
      final topBar = await open(const FakeViewPadding(top: 24));
      expect(topBar.top, 32);
      expect(topBar.bottom, unpadded.bottom);
    },
  );
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final size in const [Size(360, 740), Size(390, 844)]) {
      for (final ratios in [_eightRatios, _elevenRatios]) {
        testWidgets(
          'XC-65 Draw ${ratios.length} ratios clear bottom bar $size $locale',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
            tester.view.viewPadding = const FakeViewPadding(
              top: 24,
              bottom: 48,
            );
            addTearDown(tester.view.reset);
            final db = AppDatabase(NativeDatabase.memory());
            final container = ProviderContainer(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                drawControllerProvider.overrideWith(() => _Ratios(ratios)),
                chatControllerProvider.overrideWith(_EmptyChat.new),
              ],
            );
            addTearDown(() async {
              container.dispose();
              await db.close();
            });
            await tester.pumpWidget(
              l10nProviderHost(container, const DrawScreen(), locale: locale),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.byIcon(AppIcons.modelSettings));
            await tester.pumpAndSettle();
            final picker = find.byType(PanelDropdown<String>);
            await tester.tap(picker);
            await tester.pumpAndSettle();
            final list = find.byKey(const ValueKey('panel-dropdown-list'));
            final bounds = tester.getRect(list);
            expect(bounds.top, greaterThanOrEqualTo(32));
            expect(bounds.bottom, lessThanOrEqualTo(size.height - 48 - 8));
            expect(bounds.width, 304);
            final scroll = find.descendant(
              of: list,
              matching: find.byType(Scrollable),
            );
            final position = tester.state<ScrollableState>(scroll).position;
            position.jumpTo(position.maxScrollExtent);
            await tester.pumpAndSettle();
            final options = tester
                .widget<PanelDropdown<String>>(picker)
                .options;
            expect(options, containsAll(ratios));
            expect(
              options.length,
              ratios.length + 1,
            ); // Auto plus provider ratios.
            final last = find.byKey(
              ValueKey('panel-dropdown-option-${options.length - 1}'),
            );
            final row = tester.getRect(last);
            expect(row.height, 48);
            expect(row.top, greaterThanOrEqualTo(bounds.top));
            expect(row.bottom, lessThanOrEqualTo(size.height - 48 - 8));
            expect(last.hitTestable(), findsOneWidget);
            expect(
              tester.getRect(find.text(options.last)).bottom,
              lessThanOrEqualTo(size.height - 48 - 8),
            );
            await tester.tap(last);
            await tester.pumpAndSettle();
            expect(
              container.read(drawControllerProvider).draft.aspectRatio,
              options.last,
            );
            expect(list, findsNothing);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    for (final right in [false, true]) {
      testWidgets(
        'APP-26.2 XC-65 Chat scrollbar owns padding and effort clears top bar $locale right=$right',
        (tester) async {
          final c = await pumpApp(
            tester,
            size: const Size(844, 390),
            padding: FakeViewPadding(
              top: 24,
              left: right ? 0 : 48,
              right: right ? 48 : 0,
            ),
            locale: locale,
            seed: (c) => c
                .read(providerRepoProvider)
                .upsertModel(
                  const ent.Model(
                    id: 'm1',
                    providerId: 'p1',
                    apiName: 'gpt-test',
                    displayName: 'GPT Test',
                    caps: ent.ModelCapabilities(acceptsReasoningEffort: true),
                    tagIds: [],
                  ),
                ),
          );
          await go(tester, c, '/chat');
          tester.widget<CapabilityBar>(find.byType(CapabilityBar)).onTap!();
          await settle(tester);
          final picker = find.byType(PanelDropdown<ReasoningEffort?>);
          await tester.tap(picker);
          await settle(tester);
          final list = find.byKey(const ValueKey('panel-dropdown-list'));
          final bounds = tester.getRect(list);
          expect(bounds.top, greaterThanOrEqualTo(32));
          expect(bounds.bottom, lessThanOrEqualTo(382));
          expect(bounds.width, 304);
          final scrollbar = find.descendant(
            of: list,
            matching: find.byType(Scrollbar),
          );
          expect(
            MediaQuery.paddingOf(tester.element(scrollbar)),
            EdgeInsets.zero,
          );
          // Keyboard selection still reveals a whole active row in the shorter
          // list, then chooses it without selecting anything behind the list.
          final options = tester
              .widget<PanelDropdown<ReasoningEffort?>>(picker)
              .options;
          for (var i = 1; i < options.length; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
            await tester.pumpAndSettle();
          }
          final last = find.byKey(
            ValueKey('panel-dropdown-option-${options.length - 1}'),
          );
          final row = tester.getRect(last);
          expect(row.top, greaterThanOrEqualTo(bounds.top));
          expect(row.bottom, lessThanOrEqualTo(bounds.bottom));
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(list, findsNothing);
          expect(
            tester.widget<PanelDropdown<ReasoningEffort?>>(picker).value,
            options.last,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    // Named by their bars: a FakeViewPadding prints as "Instance of
    // 'FakeViewPadding'", which would give three of them one name (IMP-55).
    for (final fixture in const [
      (
        Size(844, 390),
        FakeViewPadding(top: 24, right: 48),
        780.0,
        16.0,
        'right bar',
      ),
      (
        Size(844, 390),
        FakeViewPadding(top: 24, left: 48),
        828.0,
        16.0,
        'left bar',
      ),
      (Size(844, 390), FakeViewPadding(), 828.0, 16.0, 'no bar'),
      (
        Size(390, 844),
        FakeViewPadding(top: 24, bottom: 48),
        374.0,
        16.0,
        'portrait',
      ),
    ]) {
      testWidgets(
        'SET-43.7 Settings retains side inset $locale ${fixture.$1} ${fixture.$5}',
        (tester) async {
          final c = await pumpApp(
            tester,
            size: fixture.$1,
            padding: fixture.$2,
            locale: locale,
            seed: (c) => c
                .read(settingsRepoProvider)
                .setString(
                  'notifications.unread',
                  jsonEncode([
                    AppNotification(
                      id: 1,
                      message: 'Synthetic warning',
                      level: NotificationLevel.warning,
                      at: DateTime(2026, 11, 18, 9),
                    ).toJson(),
                  ]),
                ),
          );
          await go(tester, c, '/settings');
          final screen = find.byType(SettingsScreen);
          final tiles = find.descendant(
            of: screen,
            matching: find.byType(ListTile),
          );
          final chevrons = find.descendant(
            of: screen,
            matching: find.byIcon(AppIcons.chevron),
          );
          for (final element in chevrons.evaluate()) {
            expect(
              tester
                  .getRect(
                    find.byElementPredicate((e) => identical(e, element)),
                  )
                  .right,
              closeTo(fixture.$3, .01),
            );
          }
          expect(chevrons.evaluate().length, greaterThan(2));
          final count = find.text(
            lookupAppLocalizations(locale).settingsNotificationsCount(1),
          );
          expect(count, findsOneWidget);
          expect(tester.getRect(count).right, lessThan(fixture.$3 - 24));
          final icon = find.descendant(
            of: tiles.first,
            matching: find.byIcon(AppIcons.settingsGeneral),
          );
          expect(
            tester.getRect(icon).left,
            closeTo(tester.getRect(screen).left + fixture.$4, .01),
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  test('SET-43.6 owner-confirmed exactly-16 boundary is documented', () {
    expect(File('DESIGN.md').readAsStringSync(), contains('SET-43.6 B'));
    expect(
      File('website/content/en/providers.md').readAsStringSync(),
      contains('exactly 16'),
    );
    expect(
      File('website/content/zh/providers.md').readAsStringSync(),
      contains('恰好 16'),
    );
  });
}
