import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _LoadingProviders extends ProvidersController {
  @override
  Future<ProvidersState> build() => Completer<ProvidersState>().future;
}

/// The fourteenth review's other.md:1613 note: the spinners Providers &
/// models shows while a list loads are spoken, as "Loading…" (加载中…), like
/// the Weather panel's; nothing drawn changes.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  final cases = <String, (List<Override>, Widget)>{
    'the providers list': (
      [providersControllerProvider.overrideWith(_LoadingProviders.new)],
      const ProvidersScreen(),
    ),
    'the on-device speech lists': (
      const [],
      const Scaffold(
        body: SingleChildScrollView(
          child: VoiceModelsSection(catalog: AsyncLoading()),
        ),
      ),
    ),
    'the OCR list': (
      [
        ocrCatalogProvider.overrideWith(
          (ref) => Completer<List<OcrCatalogEntry>>().future,
        ),
      ],
      const Scaffold(body: OcrModelsSection()),
    ),
  };

  for (final MapEntry(key: name, value: (overrides, home)) in cases.entries) {
    for (final (locale, label) in [
      (const Locale('en'), 'Loading…'),
      (const Locale('zh'), '加载中…'),
    ]) {
      testWidgets('$name\'s loading spinner is spoken as "$label"', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
        );
        addTearDown(container.dispose);
        await tester.binding.setSurfaceSize(const Size(900, 1600));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          l10nProviderHost(container, home, locale: locale),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        final spinners = find.byType(CircularProgressIndicator);
        expect(spinners, findsWidgets);
        for (final spinner in tester.widgetList<CircularProgressIndicator>(
          spinners,
        )) {
          expect(spinner.semanticsLabel, label);
        }
        expect(find.bySemanticsLabel(label), findsWidgets);
        semantics.dispose();
      });
    }
  }
}
