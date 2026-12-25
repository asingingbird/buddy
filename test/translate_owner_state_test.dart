import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase database;
  late ProviderContainer container;
  setUp(() async {
    database = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
      ],
    );
    await container
        .read(settingsRepoProvider)
        .setString(
          'translate.history',
          jsonEncode([
            {'id': 'saved', 'src': 'Hello', 'tgt': 'Bonjour'},
          ]),
        );
    container.read(translateControllerProvider);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  });
  tearDown(() async {
    container.dispose();
    await database.close();
  });

  test(
    'REG-121.4 rendered whole-image errors and status are not persisted',
    () {
      const entry = ImageEntry(
        id: 'failed',
        phase: TranslatePhase.error,
        error: 'No translation model configured.',
        resultText: 'No text found.',
      );
      expect(entry.toJson().containsKey('error'), isFalse);
      // Not written at all (compact history, review 2026-11-23).
      expect(entry.toJson().containsKey('txt'), isFalse);
      final restored = ImageEntry.fromJson({
        'id': 'legacy',
        'boxes': <Object?>[],
        'error': 'Old English error',
        'txt': 'Old English status',
      });
      expect(restored.error, isNull);
      expect(restored.resultText, isEmpty);
    },
  );

  testWidgets(
    'REG-121.4 restored card does not show obsolete English messages in Chinese',
    (tester) async {
      final ctl = container.read(translateControllerProvider.notifier);
      ctl.state = ctl.state.copyWith(
        imageEntries: [
          ImageEntry.fromJson({
            'id': 'legacy',
            // A picture: the list shows a picture card only with one
            // (TR-54 line 7). Gone from the store, its panes say so.
            'att': 'gone',
            'boxes': <Object?>[],
            'error': 'No translation model configured.',
            'txt': 'No text found.',
          }),
        ],
      );
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const TranslateScreen(),
          locale: const Locale('zh'),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey(('translate.card', 'legacy'))),
        findsOneWidget,
      );
      expect(find.text('No translation model configured.'), findsNothing);
      expect(find.text('No text found.'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('edited source and existing translation survive serialization', () {
    final controller = container.read(translateControllerProvider.notifier);
    controller.setSourceText('saved', 'Goodbye');
    final entry = container.read(translateControllerProvider).entries.first;
    final restored = TranslationEntry.fromJson(entry.toJson());
    expect(restored.source, 'Goodbye');
    expect(restored.translation, 'Bonjour');
    controller.setSourceText('saved', 'Hello');
    expect(
      container.read(translateControllerProvider).entries.first.source,
      'Hello',
    );
  });

  test(
    'source clear retains the translated card and persisted result',
    () async {
      container.read(translateControllerProvider.notifier).clearEntry('saved');
      final entry = container.read(translateControllerProvider).entries.first;
      expect(entry.id, 'saved');
      expect(entry.source, isEmpty);
      expect(entry.translation, 'Bonjour');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final saved = parseTranslationHistoryJson(
        (await container
            .read(settingsRepoProvider)
            .getString('translate.history'))!,
      );
      expect(saved.single.translation, 'Bonjour');
    },
  );

  test(
    'swapping Auto persists an empty target instead of the old target',
    () async {
      final controller = container.read(translateControllerProvider.notifier);
      controller.setTarget(TranslateLang.zh);
      controller.swapLanguages();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        container.read(translateControllerProvider).source,
        TranslateLang.zh,
      );
      expect(
        await container
            .read(settingsRepoProvider)
            .getString('translate.target'),
        'empty',
      );
      expect(
        await container
            .read(settingsRepoProvider)
            .getString('translate.source'),
        'zh',
      );
      await controller.translate('saved');
      expect(
        container.read(translateControllerProvider).entries.first.translation,
        'Bonjour',
      );
      expect(
        container.read(translateControllerProvider).entries.first.error,
        isNull,
      );
      container.dispose();
      container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(database)],
      );
      container.read(translateControllerProvider);
      container.read(translateTargetProvider);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        container.read(translateControllerProvider).source,
        TranslateLang.zh,
      );
      expect(container.read(translateTargetProvider), TranslateLang.empty);
    },
  );

  test('restart prunes image history to the newest fifty cards', () async {
    await container
        .read(settingsRepoProvider)
        .setString(
          'translate.imageHistory',
          jsonEncode([
            for (var index = 0; index < 52; index++)
              ImageEntry(
                id: 'image-$index',
                attachmentId: 'missing-$index',
              ).toJson(),
          ]),
        );
    container.dispose();
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(database)],
    );
    container.read(translateControllerProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final saved = container
        .read(translateControllerProvider)
        .imageEntries
        .where((entry) => entry.attachmentId != null)
        .toList();
    expect(saved.length, 50);
    expect(saved.first.id, 'image-2');
    expect(saved.last.id, 'image-51');
    final history = parseImageHistoryJson(
      (await container
          .read(settingsRepoProvider)
          .getString('translate.imageHistory'))!,
    );
    expect(history.length, 50);
  });
}
