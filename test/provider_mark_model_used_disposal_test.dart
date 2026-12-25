import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _GatedRepo extends ProviderRepo {
  _GatedRepo(super.db, this.point);
  final String point;
  bool armed = false;
  final entered = Completer<void>();
  final release = Completer<void>();
  Future<void> gate(String name) async {
    if (armed && name == point && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
  }

  @override
  Future<List<ent.Model>> allModels() async {
    await gate('read');
    return super.allModels();
  }

  @override
  Future<void> updateModelPreservingLearned(
    ent.Model model, {
    bool clearLearnedOverrides = false,
  }) async {
    await gate('update');
    return super.updateModelPreservingLearned(
      model,
      clearLearnedOverrides: clearLearnedOverrides,
    );
  }

  @override
  Future<String?> getMeta(String key) async {
    await gate('refresh');
    return super.getMeta(key);
  }
}

void main() {
  for (final point in ['read', 'update', 'refresh']) {
    test(
      'model usage completion after disposal during $point is harmless',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final repo = _GatedRepo(db, point);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            providerRepoProvider.overrideWithValue(repo),
          ],
        );
        addTearDown(db.close);
        await repo.upsertProvider(
          const ent.Provider(
            id: 'p',
            name: 'P',
            kind: ProviderKind.openai,
            baseUrl: 'https://example.invalid',
            keyRef: 'key',
          ),
        );
        await repo.upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'm',
            displayName: 'M',
          ),
        );
        await c.read(providersControllerProvider.future);
        final controller = c.read(providersControllerProvider.notifier);
        repo.armed = true;
        final pending = controller.markModelUsed('p/m');
        await repo.entered.future;
        c.dispose();
        repo.release.complete();
        await expectLater(pending, completes);
        await pumpEventQueue();
      },
    );
  }
}
