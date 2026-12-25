import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

class _Store implements SecureKeyStore {
  @override
  Future<String?> read(String ref) async => null;
  @override
  Future<void> write(String ref, String secret) async {}
  @override
  Future<void> delete(String ref) async {}
  @override
  Future<bool> has(String ref) async => false;
}

/// The model tags in the shared pill editor (owner, 2026-11-20, PILL-4 B):
/// Manage tags shows them plain, a pinned one marked in its corner, with a
/// pencil that opens "Edit tags" over the dialog, where a tag is reordered,
/// pinned and deleted. Pinned tags come first wherever tags are listed.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  ProviderContainer containerFor(AppDatabase db) {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Store()),
        speechCatalogProvider.overrideWith((ref) async => const []),
        ocrCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  List<String> labels(ProviderContainer c) => [
    for (final t in c.read(providersControllerProvider).value!.tags)
      if (!ent.isAppOwnedTag(t.id)) t.label,
  ];
  String idOf(ProviderContainer c, String label) => c
      .read(providersControllerProvider)
      .value!
      .tags
      .firstWhere((t) => t.label == label)
      .id;

  group('the controller', () {
    late AppDatabase db;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      c = containerFor(db);
      c.read(notificationServiceProvider);
      await c.read(providersControllerProvider.future);
    });
    tearDown(() => db.close());

    test('pinning puts a tag first, after the pinned, everywhere tags are '
        'listed; a reorder is kept; both survive a restart', () async {
      // The starter tags, in their order.
      expect(labels(c), [
        'Daily',
        'Coding',
        'Vision',
        'Reasoning',
        'Fast',
        'Cheap',
      ]);
      final ctl = c.read(providersControllerProvider.notifier);
      await ctl.toggleTagPin(idOf(c, 'Fast'));
      await ctl.toggleTagPin(idOf(c, 'Coding'));
      expect(labels(c).take(2), ['Fast', 'Coding']);
      expect(c.read(providersControllerProvider).value!.pinnedTagIds, {
        idOf(c, 'Fast'),
        idOf(c, 'Coding'),
      });
      final order = [
        for (final t in c.read(providersControllerProvider).value!.tags) t.id,
      ];
      // Swap the two pinned and the last two others.
      final swapped = [
        order[1],
        order[0],
        ...order.sublist(2, order.length - 2),
        order.last,
        order[order.length - 2],
      ];
      await ctl.reorderTags(swapped);
      final shown = [
        for (final t in c.read(providersControllerProvider).value!.tags) t.id,
      ];
      expect(shown, swapped);

      final restarted = containerFor(db);
      await restarted.read(providersControllerProvider.future);
      expect([
        for (final t in restarted.read(providersControllerProvider).value!.tags)
          t.id,
      ], swapped);
      expect(restarted.read(providersControllerProvider).value!.pinnedTagIds, {
        idOf(c, 'Fast'),
        idOf(c, 'Coding'),
      });
    });

    test(
      'a pin stored apart from the order (a restore) still comes first',
      () async {
        await c
            .read(settingsRepoProvider)
            .setString('providers.pinnedTags', '["${idOf(c, 'Cheap')}"]');
        final restarted = containerFor(db);
        await restarted.read(providersControllerProvider.future);
        expect(labels(restarted).first, 'Cheap');
        expect(
          restarted.read(providersControllerProvider).value!.pinnedTagIds,
          {idOf(c, 'Cheap')},
        );
      },
    );

    test('unpinning puts the tag first among the others, with Unpinned; '
        'Undo pins it again in its place', () async {
      final ctl = c.read(providersControllerProvider.notifier);
      await ctl.toggleTagPin(idOf(c, 'Cheap'));
      await ctl.toggleTagPin(idOf(c, 'Vision'));
      expect(labels(c).take(3), ['Cheap', 'Vision', 'Daily']);
      await ctl.toggleTagPin(idOf(c, 'Cheap'));
      expect(labels(c).take(3), ['Vision', 'Cheap', 'Daily']);
      await pumpEventQueue();
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      expect(toast.notice.message, 'Unpinned');
      toast.action!.onPressed();
      toast.complete(ToastDismissReason.action);
      for (var i = 0; i < 5; i++) {
        await pumpEventQueue();
      }
      expect(labels(c).take(3), ['Cheap', 'Vision', 'Daily']);
      expect(
        c.read(providersControllerProvider).value!.pinnedTagIds,
        contains(idOf(c, 'Cheap')),
      );
    });

    // SET-47 line 1: a tag whose delete can still be undone isn't shown, so
    // a pin or a reorder made in its Undo window must keep its pin and its
    // place, or Undo brings it back unpinned with a sort order tied with
    // another tag's.
    for (final second in ['pin another', 'reorder']) {
      test(
        'a pinned tag deleted, then "$second" in its Undo window: Undo '
        'brings it back pinned, in its place, with its own sort order',
        () async {
          final ctl = c.read(providersControllerProvider.notifier);
          final daily = idOf(c, 'Daily');
          await ctl.toggleTagPin(daily);
          await ctl.deleteTag(daily);
          await pumpEventQueue();
          expect(labels(c), isNot(contains('Daily')));
          final shown = labels(c);
          if (second == 'pin another') {
            await ctl.toggleTagPin(idOf(c, 'Coding'));
          } else {
            // The editor reports the order it shows, without Daily.
            await ctl.reorderTags([for (final l in shown.reversed) idOf(c, l)]);
          }
          final toast = c
              .read(notificationServiceProvider.notifier)
              .pendingToast!;
          toast.action!.onPressed();
          toast.complete(ToastDismissReason.action);
          for (var i = 0; i < 5; i++) {
            await pumpEventQueue();
          }
          expect(
            c.read(providersControllerProvider).value!.pinnedTagIds,
            contains(daily),
          );
          expect(
            labels(c),
            second == 'pin another'
                ? ['Daily', 'Coding', 'Vision', 'Reasoning', 'Fast', 'Cheap']
                : ['Daily', 'Cheap', 'Fast', 'Reasoning', 'Vision', 'Coding'],
          );
          final orders = [
            for (final t in await c.read(providerRepoProvider).allTags())
              if (!t.id.startsWith(ent.kVoiceTagIdPrefix)) t.sortOrder,
          ];
          expect(orders.toSet(), hasLength(orders.length));
          // The pin and the place survive a restart.
          final restarted = containerFor(db);
          await restarted.read(providersControllerProvider.future);
          expect(
            restarted.read(providersControllerProvider).value!.pinnedTagIds,
            contains(daily),
          );
          expect(labels(restarted), labels(c));
        },
      );
    }
  });

  group('Manage tags', () {
    Future<(ProviderContainer, AppLocalizations)> pumpDialog(
      WidgetTester tester, {
      String lang = 'en',
    }) async {
      tester.view.physicalSize = const Size(800, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = containerFor(db);
      await tester.pumpWidget(
        l10nProviderHost(c, const ProvidersScreen(), locale: Locale(lang)),
      );
      await tester.pumpAndSettle();
      final l10n = lookupAppLocalizations(Locale(lang));
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();
      return (c, l10n);
    }

    // Each tag Buddy's own pill, its name whole (SET-47 line 5).
    Finder chip(String label) => find.widgetWithText(TagPill, label);

    testWidgets('the tags are plain, a pinned one marked and read as Pinned; '
        'the pencil opens "Edit tags" over the dialog, as tall as the model '
        'picker', (tester) async {
      final semantics = tester.ensureSemantics();
      final (c, l10n) = await pumpDialog(tester);
      expect(findTooltip(l10n.deleteNamed('Daily')), findsNothing);
      await tester.tap(findTooltip('Edit tags'));
      await tester.pumpAndSettle();
      expect(find.text('Edit tags'), findsOneWidget);
      expect(find.text('Manage tags'), findsOneWidget, reason: 'under it');
      expect(
        tester.getRect(find.byType(AppPickerSheet)).height,
        closeTo(900 * AppPickerSheet.standardHeightFraction, 1),
      );
      final editor = tester.widget<PillListEditor>(find.byType(PillListEditor));
      expect(editor.deletes, isTrue);
      // Each row carries its tag's colour; the app's Local tag has no ×.
      expect(editor.items.every((i) => i.leading != null), isTrue);
      expect(
        editor.items.firstWhere((i) => i.id == ent.kLocalTagId).removable,
        isFalse,
      );
      expect(findTooltip(l10n.deleteNamed(l10n.tagLabelLocal)), findsNothing);

      await tester.tap(findTooltip('Pin Reasoning'));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(PillListEditor))).pop();
      await tester.pumpAndSettle();
      expect(labels(c).first, 'Reasoning');
      PinMarkBorder outline(String label) =>
          tester
                  .widget<Material>(
                    find
                        .descendant(
                          of: chip(label),
                          matching: find.byType(Material),
                        )
                        .first,
                  )
                  .shape!
              as PinMarkBorder;
      expect(outline('Reasoning').pinned, isTrue);
      expect(outline('Daily').pinned, isFalse);
      SemanticsData spoken(String label) =>
          tester.getSemantics(chip(label)).getSemanticsData();
      expect(spoken('Reasoning').value, 'Pinned');
      expect(spoken('Daily').value, isEmpty);
      semantics.dispose();
    });

    testWidgets('deleting a tag in the sheet asks first, then deletes it '
        'with Undo', (tester) async {
      final (c, l10n) = await pumpDialog(tester);
      await tester.tap(findTooltip('Edit tags'));
      await tester.pumpAndSettle();
      await tester.tap(findTooltip('Delete Fast'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.confirmDestructiveTag), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, l10n.actionDelete));
      await tester.pumpAndSettle();
      expect(labels(c), isNot(contains('Fast')));
      expect(findTooltip('Delete Fast'), findsNothing);
      expect(find.text(l10n.historyItemDeleted), findsOneWidget);
    });

    testWidgets('zh: the pencil and the sheet in Chinese', (tester) async {
      final (_, l10n) = await pumpDialog(tester, lang: 'zh');
      await tester.tap(findTooltip('编辑标签'));
      await tester.pumpAndSettle();
      expect(find.text('编辑标签'), findsOneWidget);
      expect(find.text(l10n.pillListEditHint), findsOneWidget);
      // The starter tag in Chinese (SET-47 line 9).
      expect(findTooltip('删除 日常'), findsOneWidget);
    });
  });
}
