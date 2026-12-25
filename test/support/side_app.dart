import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../r2_d_call_support.dart' show TestSpeech;
import 'returning_user_db.dart';

// The real app on a phone on its side, for r37_side_test.dart and the
// REG-247.40 sweeps (reg247_40_sweeps.dart), which run as four files of
// their own so that they run side by side (IMP-19).

/// What the app knows of models: none, one chat model or one image model.
enum SideModels { none, chat, image }

/// The width of Android's three-button bar at the side of a phone on its
/// side.
const threeButtonBar = 48.0;

/// The app (real router and shell) in a [size] window with [padding] as
/// Android reports its bars, in [locale], with [models]: none, one chat
/// model or one image model. [seed] fills the database first.
Future<ProviderContainer> pumpApp(
  WidgetTester tester, {
  required Size size,
  required FakeViewPadding padding,
  Locale locale = const Locale('en'),
  SideModels models = SideModels.chat,
  List<Override> overrides = const [],
  Future<void> Function(ProviderContainer c)? seed,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = padding;
  tester.view.viewPadding = padding;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.localesTestValue = [locale];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  FlutterSecureStorage.setMockInitialValues(
    models == SideModels.none ? {} : {'k1': 'sk-test'},
  );
  final db = await returningUserDatabase();
  addTearDown(db.close);
  final repo = ProviderRepo(db);
  if (models != SideModels.none) {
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
      models == SideModels.chat
          ? const ent.Model(
              id: 'm1',
              providerId: 'p1',
              apiName: 'gpt-test',
              displayName: 'GPT Test',
              caps: ent.ModelCapabilities(vision: true),
              tagIds: [],
            )
          : const ent.Model(
              id: 'm2',
              providerId: 'p1',
              apiName: 'gpt-image-1',
              displayName: 'GPT Image',
              caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
              tagIds: [],
            ),
    );
  }
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      providerRepoProvider.overrideWithValue(repo),
      speechServiceProvider.overrideWithValue(TestSpeech(db)),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  if (seed != null) await seed(container);
  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const BuddyApp()),
  );
  await tester.pumpAndSettle();
  return container;
}

/// Lets the route's transition end, what it loads (a list, a picture)
/// arrive, and the frame settle.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    if (i >= 4 && find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      break;
    }
  }
  await tester.pumpAndSettle();
}

Future<void> go(WidgetTester tester, ProviderContainer c, String to) async {
  c.read(routerProvider).go(to);
  await settle(tester);
}
