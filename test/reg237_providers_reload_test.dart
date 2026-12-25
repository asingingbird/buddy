import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/tag_content_palette.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// The list reads [ProvidersController] reloads from.
enum _Read { models, providers, tags }

/// A provider repository whose [failing] read throws, as a locked database
/// does, counting the [failedReads]. With [failAfterDelete] set, that read
/// starts failing the moment a removal's delete has been written.
class _LockingRepo extends ProviderRepo {
  _LockingRepo(super.db);
  _Read? failing;
  _Read? failAfterDelete;
  var failedReads = 0;

  /// Fail with an [Exception], as a SqliteException is, which Riverpod
  /// retries, rather than an [Error], which it never does.
  var asException = false;

  void _read(_Read read) {
    if (failing != read) return;
    failedReads++;
    if (asException) throw const _Locked();
    throw StateError('database is locked');
  }

  void _deleted() {
    if (failAfterDelete case final read?) failing = read;
  }

  @override
  Future<List<ent.Model>> allModels() async {
    _read(_Read.models);
    return super.allModels();
  }

  /// The controller's loads of the lists, each of which starts by asking
  /// whether the default tags are seeded.
  var loads = 0;

  @override
  Future<String?> getMeta(String key) {
    if (key == 'tags_seeded') loads++;
    return super.getMeta(key);
  }

  @override
  Future<List<ent.Provider>> allProviders() async {
    _read(_Read.providers);
    return super.allProviders();
  }

  @override
  Future<List<ent.Tag>> allTags() async {
    _read(_Read.tags);
    return super.allTags();
  }

  @override
  Future<void> deleteModel(String id) async {
    await super.deleteModel(id);
    _deleted();
  }

  @override
  Future<void> deleteProvider(String id) async {
    await super.deleteProvider(id);
    _deleted();
  }

  @override
  Future<void> deleteTag(String id) async {
    await super.deleteTag(id);
    _deleted();
  }
}

class _Locked implements Exception {
  const _Locked();
  @override
  String toString() => 'SqliteException(5): database is locked';
}

// REG-237 line 9: REG-225 covers the reload before a provider, model or tag
// removal's Undo toast. The two after it fail here: Undo's, which must say
// the list couldn't be loaded rather than throw uncaught, and the commit's
// after the delete, which must not make a written removal a failed one.
void main() {
  late AppDatabase db;
  late _LockingRepo repo;
  late ProviderContainer c;
  late AppLocalizations l10n;
  const providerName = 'Locked database';
  const tagName = 'Doomed';
  late Finder removeModel;
  final tagChip = find.widgetWithText(TagPill, tagName);

  Future<void> open(WidgetTester tester, {bool expand = true}) async {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    repo = _LockingRepo(db);
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ocrCatalogProvider.overrideWith((ref) async => const []),
        speechCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await repo.upsertProvider(
      ent.Provider(
        id: 'p',
        name: providerName,
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'chat-model',
        displayName: 'Kept model',
      ),
    );
    await c.read(providersControllerProvider.future);
    await c
        .read(providersControllerProvider.notifier)
        .createTag(tagName, TagContentPalette.providerChoices.first);
    await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
    await tester.pumpAndSettle();
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
    removeModel = findTooltip(l10n.modelActionRemove);
    if (expand) {
      await tester.tap(find.text(providerName));
      await tester.pumpAndSettle();
    }
  }

  // Any later change reloads the list, as adding a tag does.
  Future<void> laterRefresh(WidgetTester tester) async {
    c.read(notificationServiceProvider.notifier).hideToast();
    await c
        .read(providersControllerProvider.notifier)
        .createTag('Later', TagContentPalette.providerChoices.first);
    await tester.pumpAndSettle();
  }

  final items = <String, Future<void> Function(WidgetTester tester)>{
    'a model': (tester) async {
      await tester.tap(removeModel);
      await tester.pumpAndSettle();
    },
    'a provider': (tester) async {
      await tester.tap(find.widgetWithText(TextButton, l10n.providerRemove));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, l10n.providerRemove));
      await tester.pumpAndSettle();
    },
    'a tag': (tester) async {
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();
      // In Manage tags' editor sheet (owner, 2026-11-20, PILL-4 B).
      await tester.tap(findTooltip(l10n.providerEditTags));
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(l10n.deleteNamed(tagName)));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, l10n.actionDelete));
      await tester.pumpAndSettle();
    },
  };

  // What the screen shows of the item, and whether it's still stored.
  Finder shown(String item) => switch (item) {
    'a model' => removeModel,
    'a provider' => find.text(providerName),
    _ => tagChip,
  };
  Future<bool> stored(String item) async => switch (item) {
    'a model' => (await repo.allModels()).any((m) => m.id == 'm'),
    'a provider' => (await repo.allProviders()).any((p) => p.id == 'p'),
    _ => (await repo.allTags()).any((t) => t.label == tagName),
  };
  String failure(String item) => switch (item) {
    'a model' => l10n.modelRemoveFailed,
    'a provider' => l10n.providerRemoveFailed,
    _ => l10n.removalTagFailed,
  };
  String removed(String item) =>
      item == 'a tag' ? l10n.historyItemDeleted : l10n.removalItemRemoved;

  for (final MapEntry(key: item, value: remove) in items.entries) {
    for (final read in _Read.values) {
      testWidgets('Undo of $item whose reload fails at the ${read.name} read '
          'says the list could not be loaded', (tester) async {
        await open(tester, expand: item != 'a tag');
        await remove(tester);
        expect(find.text(removed(item)), findsOneWidget);
        expect(shown(item), findsNothing);
        repo.failing = read;
        await tester.tap(find.text(l10n.actionUndo));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(repo.failedReads, 1, reason: "Undo's reload ran and failed");
        expect(find.text(l10n.modelCatalogLoadFailed), findsOneWidget);
        expect(find.text(failure(item)), findsNothing);
        repo.failing = null;
        expect(await stored(item), isTrue);
        await laterRefresh(tester);
        expect(shown(item), findsOneWidget, reason: 'still stored, so shown');
      });

      testWidgets('a removal of $item whose reload after the delete fails '
          'at the ${read.name} read is not reported as failed', (tester) async {
        await open(tester, expand: item != 'a tag');
        repo.failAfterDelete = read;
        await remove(tester);
        expect(find.text(removed(item)), findsOneWidget);
        // The Undo toast closes, so the removal is written; then the reload
        // fails.
        c.read(notificationServiceProvider.notifier).hideToast();
        await tester.pumpAndSettle();
        expect(repo.failing, read, reason: 'the delete was written');
        expect(repo.failedReads, 1, reason: 'the reload ran and failed');
        expect(tester.takeException(), isNull);
        expect(find.text(failure(item)), findsNothing);
        expect(find.text(l10n.modelCatalogLoadFailed), findsNothing);
        expect(shown(item), findsNothing);
        repo
          ..failAfterDelete = null
          ..failing = null;
        expect(await stored(item), isFalse);
        await laterRefresh(tester);
        expect(shown(item), findsNothing);
      });

      // SET-33 line 15: nothing but another change reloaded the kept-alive
      // lists, so leaving and reopening Providers & models still hid the
      // restored, still stored item. Showing the lists again reloads them.
      testWidgets('after an Undo of $item whose reload fails at the '
          '${read.name} read, reopening the page shows it', (tester) async {
        await open(tester, expand: item != 'a tag');
        await remove(tester);
        repo.failing = read;
        await tester.tap(find.text(l10n.actionUndo));
        await tester.pumpAndSettle();
        expect(shown(item), findsNothing);
        repo.failing = null;
        c.read(notificationServiceProvider.notifier).hideToast();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
        await tester.pumpAndSettle();
        if (item == 'a tag') {
          await tester.tap(findTooltip(l10n.providerManageTags));
        } else {
          await tester.tap(find.text(providerName));
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(shown(item), findsOneWidget, reason: 'still stored, so shown');
        expect(find.text(l10n.modelCatalogLoadFailed), findsNothing);
      });
    }
  }

  // SET-57 line 11: a first load that failed for good (an Error, which
  // Riverpod never retries, or an Exception past its ten retries, about
  // 38 s) stayed failed: reopening Providers & models, or any page with a
  // model picker, said the lists couldn't be loaded until Buddy restarted.
  for (final exception in [false, true]) {
    testWidgets(
      'a first load that failed for good (${exception ? 'an '
                'Exception past the retries' : 'an Error'}) loads again when the '
      'page is reopened',
      (tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        db = AppDatabase(NativeDatabase.memory());
        repo = _LockingRepo(db)
          ..failing = _Read.providers
          ..asException = exception;
        c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            providerRepoProvider.overrideWithValue(repo),
            secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
            ocrCatalogProvider.overrideWith((ref) async => const []),
            speechCatalogProvider.overrideWith((ref) async => const []),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        l10n = await AppLocalizations.delegate.load(const Locale('en'));
        await repo.upsertProvider(
          ent.Provider(
            id: 'p',
            name: providerName,
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.test',
            keyRef: 'k',
          ),
        );
        await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
        await tester.pumpAndSettle();
        if (exception) {
          // Past the retries' 200 ms doubling to 6.4 s.
          for (var i = 0; i < 45; i++) {
            await tester.pump(const Duration(seconds: 1));
          }
          await tester.pumpAndSettle();
          expect(repo.failedReads, 11, reason: 'one load and ten retries');
        } else {
          expect(repo.failedReads, 1, reason: 'an Error is never retried');
        }
        expect(find.text(l10n.modelCatalogLoadFailed), findsOneWidget);
        expect(find.text(providerName), findsNothing);

        // The database answers again; the page is closed and reopened.
        repo.failing = null;
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(providerName), findsOneWidget);
        expect(find.text(l10n.modelCatalogLoadFailed), findsNothing);
      },
    );
  }

  testWidgets('a first load that a retry recovers is not loaded again when '
      'the page is reopened', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    repo = _LockingRepo(db)
      ..failing = _Read.providers
      ..asException = true;
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ocrCatalogProvider.overrideWith((ref) async => const []),
        speechCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await repo.upsertProvider(
      ent.Provider(
        id: 'p',
        name: providerName,
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'k',
      ),
    );
    await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
    await tester.pump();
    expect(repo.failedReads, 1);
    repo.failing = null;
    // Riverpod's first retry, 200 ms later, loads the lists.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text(providerName), findsOneWidget);
    // The failed load and the retry's: the retry's lists are current.
    expect(repo.loads, 2);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
    await tester.pumpAndSettle();
    expect(find.text(providerName), findsOneWidget);
    expect(repo.loads, 2, reason: 'nothing left to reload');
  });
}
