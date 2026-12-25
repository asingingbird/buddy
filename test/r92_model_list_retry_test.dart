// SET-49 line 4 A (owner, 2026-11-25: "do A, you can fix it now"): a model
// list that can't be read says "Could not load models. Please try again."
// with Retry under it, which reads the list again; the OCR models' Unused
// models on disk list says so too, where it showed nothing. The speech and
// OCR lists are kept for the run, so before Retry nothing could try again
// short of a restart (Riverpod's own retries end after 38 s; the OCR list
// has none).
import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/unused_ocr_models.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

const _en = Locale('en');
const _zh = Locale('zh');
const _bars = FakeViewPadding(top: 24, bottom: 24);

/// Which list fails, and how its loads go.
enum _List { speechCatalog, ocrCatalog, unusedSpeech, unusedOcr }

/// A list's loads: each call takes the next result; the last one repeats.
/// A `null` result is a load that waits on [hold].
class _Loads {
  _Loads(this.results);

  final List<Object?> results;
  int count = 0;
  Completer<void>? hold;

  Future<T> next<T>(T ok) {
    final r = results[count < results.length ? count : results.length - 1];
    count++;
    if (r == null) {
      hold = Completer<void>();
      return hold!.future.then((_) => ok);
    }
    return r == 'ok' ? Future.value(ok) : Future.error(r);
  }
}

void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  /// The app (real router and shell) at Settings › Providers & models,
  /// 390×844 with Android's bars, in [locale]; [failing] loads per [loads],
  /// every other model list loads empty.
  Future<void> pumpProviders(
    WidgetTester tester,
    Locale locale,
    _List failing,
    _Loads loads,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = _bars;
    tester.view.viewPadding = _bars;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(ProviderRepo(db)),
        speechCatalogProvider.overrideWith(
          (ref) => failing == _List.speechCatalog
              ? loads.next(<CatalogEntry>[])
              : Future.value(<CatalogEntry>[]),
        ),
        ocrCatalogProvider.overrideWith(
          (ref) => failing == _List.ocrCatalog
              ? loads.next(<OcrCatalogEntry>[])
              : Future.value(<OcrCatalogEntry>[]),
        ),
        unusedSpeechModelsProvider.overrideWith(
          (ref) => failing == _List.unusedSpeech
              ? loads.next(<UnusedSpeechModel>[])
              : Future.value(<UnusedSpeechModel>[]),
        ),
        unusedOcrModelsProvider.overrideWith(
          (ref) => failing == _List.unusedOcr
              ? loads.next(<UnusedOcrModel>[])
              : Future.value(<UnusedOcrModel>[]),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/settings/providers');
    // Past Riverpod's own retries (the last at 38.2 s), where nothing tried
    // again before Retry.
    await tester.pump(const Duration(seconds: 40));
    await tester.pumpAndSettle();
  }

  /// Scrolls [finder] into view.
  Future<void> show(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  for (final locale in [_en, _zh]) {
    final l10n = lookupAppLocalizations(locale);
    final message = find.text(l10n.modelCatalogLoadFailed);
    final retry = find.widgetWithText(TextButton, l10n.actionRetry);

    for (final list in _List.values) {
      testWidgets('${list.name}: a failed list says so with Retry, and Retry '
          'reads it again (${locale.languageCode})', (tester) async {
        // Fails until Retry (past Riverpod's retries), then loads.
        final loads = _Loads(['offline']);
        await pumpProviders(tester, locale, list, loads);
        // The speech catalog's failure shows under Speech to text and under
        // Read aloud, each with its Retry.
        final shown = list == _List.speechCatalog ? 2 : 1;
        await show(tester, message.first);
        // A list first read when it is scrolled to (the speech models'
        // unused list) starts Riverpod's retries only then: past them too,
        // so only Retry can read it again (SET-52 line 8).
        await tester.pump(const Duration(seconds: 40));
        await tester.pumpAndSettle();
        expect(message, findsNWidgets(shown));
        expect(retry, findsNWidgets(shown));
        expect(
          tester.getRect(retry.first).top,
          greaterThanOrEqualTo(tester.getRect(message.first).bottom),
          reason: 'Retry under the message',
        );
        final before = loads.count;
        loads.results
          ..clear()
          ..add('ok');
        await tester.tap(retry.first);
        await tester.pumpAndSettle();
        expect(loads.count, before + 1, reason: 'Retry read the list again');
        expect(message, findsNothing, reason: 'the list loaded');
        expect(retry, findsNothing);
      });
    }

    testWidgets('unusedOcr: the failure stays shown while Retry reads the '
        'list again (${locale.languageCode})', (tester) async {
      final loads = _Loads(['offline']);
      await pumpProviders(tester, locale, _List.unusedOcr, loads);
      await show(tester, message);
      loads.results
        ..clear()
        ..add(null);
      await tester.tap(retry);
      await tester.pump();
      expect(message, findsOneWidget, reason: 'kept while it reads');
      loads.hold!.complete();
      await tester.pumpAndSettle();
      expect(message, findsNothing);
    });
  }

  test('the OCR models\' unused list has no automatic retry', () {
    // Riverpod's default would retry a failing read for 38 s behind the
    // user's back; this list is read when Settings opens it, and on Retry.
    final source = File(
      'lib/services/ocr/unused_ocr_models.dart',
    ).readAsStringSync();
    expect(source, contains('retry: (retryCount, error) => null'));
  });
}
