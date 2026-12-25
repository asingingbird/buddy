import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/tag_content_palette.dart';
import 'package:buddy/ui/widgets/model_tags_dialog.dart';
import 'package:buddy/ui/widgets/tag_color_swatch.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/l10n_host.dart';
import '../support/tooltip_finder.dart';

void main() {
  for (final modelPicker in [true, false]) {
    testWidgets('${modelPicker ? 'model' : 'provider'} tag picker retains '
        'choice order and persists every chosen ARGB', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = ProviderRepo(db);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
          ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.runAsync(() async {
        await container.read(providersControllerProvider.future);
        final seeded = {
          for (final tag in await repo.allTags()) tag.label: tag.colorValue,
        };
        expect(seeded, containsPair('Daily', TagContentPalette.blue));
        expect(seeded, containsPair('Coding', TagContentPalette.green));
        expect(seeded, containsPair('Vision', TagContentPalette.cyan));
        expect(seeded, containsPair('Reasoning', TagContentPalette.purple));
        expect(seeded, containsPair('Fast', TagContentPalette.yellow));
        expect(seeded, containsPair('Cheap', TagContentPalette.pink));
        expect(seeded, containsPair('STT', TagContentPalette.blue));
        // TTS is pink so it never sits green beside Local's green.
        expect(seeded, containsPair('TTS', TagContentPalette.pink));
        expect(seeded, containsPair('Live', TagContentPalette.cyan));
        expect(seeded, containsPair('Batch', TagContentPalette.orange));
        expect(seeded, containsPair('Local', TagContentPalette.green));
      });
      await tester.binding.setSurfaceSize(const Size(1000, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          modelPicker
              ? Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () => showModelTagsDialog(
                        context: context,
                        title: 'Model tags',
                        initialSelected: const {},
                        tagsOf: (ref) => ref
                            .watch(providersControllerProvider)
                            .asData!
                            .value
                            .tags,
                        onCreateTag: (ref, label, color) => ref
                            .read(providersControllerProvider.notifier)
                            .createTag(label, color),
                      ),
                      child: const Text('Open tags'),
                    ),
                  ),
                )
              : const ProvidersScreen(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        modelPicker
            ? find.text('Open tags')
            : findTooltip(l10n.providerManageTags),
      );
      await tester.pumpAndSettle();

      final choices = modelPicker
          ? TagContentPalette.modelChoices
          : TagContentPalette.providerChoices;
      // These exact values are already stored in users' tag records. The two
      // established pickers intentionally present them in different orders.
      expect(
        choices,
        modelPicker
            ? [
                0xFF4C6FFF,
                0xFF06D6A0,
                0xFF00BBF9,
                0xFF9B5DE5,
                0xFFFFD166,
                0xFFEF476F,
              ]
            : [
                0xFF4C6FFF,
                0xFF06D6A0,
                0xFFEF476F,
                0xFFFFD166,
                0xFF9B5DE5,
                0xFF00BBF9,
              ],
      );
      expect(
        tester
            .widgetList<TagColorSwatch>(find.byType(TagColorSwatch))
            .map((swatch) => swatch.color),
        choices,
      );
      expect(
        tester
            .widgetList<TagColorSwatch>(find.byType(TagColorSwatch))
            .singleWhere((swatch) => swatch.selected)
            .color,
        choices.first,
      );

      for (var index = 0; index < choices.length; index++) {
        final label = 'Chosen $index';
        await tester.tap(find.byType(TagColorSwatch).at(index));
        await tester.pump();
        expect(
          tester
              .widgetList<TagColorSwatch>(find.byType(TagColorSwatch))
              .singleWhere((swatch) => swatch.selected)
              .color,
          choices[index],
        );
        await tester.enterText(find.byType(TextField), label);
        // Add is greyed while the field is blank (owner, 2026-11-25,
        // XC-70.5 A): the frame after the typing lights it.
        await tester.pump();
        // SQLite and the controller refresh must finish outside fake time.
        await tester.runAsync(() async {
          final refreshed = Completer<void>();
          final subscription = container.listen(providersControllerProvider, (
            _,
            state,
          ) {
            if (state.asData?.value.tags.any((tag) => tag.label == label) ==
                    true &&
                !refreshed.isCompleted) {
              refreshed.complete();
            }
          });
          try {
            await tester.tap(
              find.widgetWithText(
                FilledButton,
                modelPicker ? l10n.modelTagsAdd : l10n.providerActionAddTag,
              ),
            );
            await refreshed.future.timeout(const Duration(seconds: 10));
          } finally {
            subscription.close();
          }
          final stored = (await repo.allTags()).singleWhere(
            (tag) => tag.label == label,
          );
          expect(stored.colorValue, choices[index]);
        });
        await tester.pumpAndSettle();
      }
      await tester.runAsync(() async {
        final stored = (await ProviderRepo(
          db,
        ).allTags()).where((tag) => tag.label.startsWith('Chosen ')).toList();
        expect(
          stored.map((tag) => tag.label),
          List.generate(choices.length, (index) => 'Chosen $index'),
        );
        expect(stored.map((tag) => tag.colorValue), choices);
      });
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final (locale, textScale) in [
    (const Locale('en'), 1.0),
    (const Locale('zh'), 1.0),
    (const Locale('en'), 1.6),
  ]) {
    testWidgets(
      'the tags dialog Add sits above Save at its size ($locale, $textScale)',
      (tester) async {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
              child: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showModelTagsDialog(
                    context: context,
                    title: 'Model tags',
                    initialSelected: const {},
                    tagsOf: (_) => const [],
                    onCreateTag: (_, _, _) async {},
                  ),
                  child: const Text('Open tags'),
                ),
              ),
            ),
            locale: locale,
            scaffold: true,
          ),
        );
        await tester.tap(find.text('Open tags'));
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(locale);
        final add = tester.getRect(
          find.widgetWithText(FilledButton, l10n.modelTagsAdd),
        );
        final save = tester.getRect(
          find.widgetWithText(FilledButton, l10n.actionSave),
        );
        expect(add.size, save.size);
        expect(add.right, save.right);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
