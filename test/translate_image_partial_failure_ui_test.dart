import 'dart:convert';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _ReadableStore extends AttachmentStore {
  _ReadableStore(super.db);
  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
    ),
  );
  @override
  Future<ImageSize?> dimensionsOf(String id) =>
      SynchronousFuture(const ImageSize(16, 16));
}

/// A batch that threw used to leave the affected groups showing their own
/// source text while the card read as a plain, uneventful
/// [TranslatePhase.done] — no error, no retry, nothing distinguishing it from
/// a fully successful translation. [ImageEntry.batchesFailed] now carries that
/// signal; this pins the CARD surfacing it: a current-locale error banner
/// explaining how many sections fell back, plus a targeted Retry action.
void main() {
  late AppLocalizations en;

  late AppDatabase db;

  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  ProviderContainer containerWith(ImageEntry entry, {bool readable = false}) {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        if (readable)
          attachmentStoreProvider.overrideWithValue(_ReadableStore(db)),
        translateControllerProvider.overrideWith(TranslateController.new),
      ],
    );
    final ctl = container.read(translateControllerProvider.notifier);
    ctl.state = ctl.state.copyWith(imageEntries: [entry]);
    return container;
  }

  Future<void> pumpTranslateImageTab(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    // The overlay decodes native image pixels outside the widget fake clock.
    await tester.runAsync(() async {
      for (
        var attempt = 0;
        attempt < 100 &&
            find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a partially-failed image shows the failed-section count and a retry '
    'action, not a silent success',
    (tester) async {
      final entry = const ImageEntry(
        id: 'img-partial',
        attachmentId: 'missing-attachment', // resolves to null → no crash
        phase: TranslatePhase.done,
        batchesDone: 3,
        batchesTotal: 3,
        batchesFailed: 1,
      );
      final container = containerWith(entry);
      addTearDown(container.dispose);

      await pumpTranslateImageTab(tester, container);

      expect(find.text(en.translateErrorPartialBatches(1)), findsOneWidget);
      expect(findTooltip(en.actionRetry), findsOneWidget);
    },
  );

  testWidgets(
    'an idle missing image keeps its disabled retry slot after reload',
    (tester) async {
      final entry = const ImageEntry(
        id: 'img-ok',
        attachmentId: 'missing-attachment',
        phase: TranslatePhase.done,
        batchesDone: 1,
        batchesTotal: 1,
      );
      final container = containerWith(entry);
      addTearDown(container.dispose);

      await pumpTranslateImageTab(tester, container);

      expect(findTooltip(en.actionRetry), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is IconButton && widget.tooltip == en.actionRetry,
              ),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets('tapping retry on a partial failure re-runs translateImage', (
    tester,
  ) async {
    final entry = const ImageEntry(
      id: 'img-partial',
      attachmentId: 'missing-attachment',
      phase: TranslatePhase.done,
      batchesDone: 2,
      batchesTotal: 2,
      batchesFailed: 1,
    );
    final container = containerWith(entry, readable: true);
    addTearDown(container.dispose);

    await pumpTranslateImageTab(tester, container);

    await tester.tap(findTooltip(en.actionRetry));
    await tester.pumpAndSettle();

    // No model is configured in this bare container, so the retry run ends in
    // its own (different) error — proving the tap actually re-invoked
    // translateImage() rather than being a no-op that left the old partial-
    // failure message sitting on screen.
    final after = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-partial');
    expect(after.error, en.toolErrorNoModel);
  });
}
