import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart' show explainLlmError;
import 'package:buddy/features/translate/translate_card_bars.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_toolbar.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';
import 'translate_image_batch_controller_test.dart' show FakeOcrService;

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _Store extends AttachmentStore {
  _Store(super.db);
  @override
  Future<Uint8List?> bytesOf(String id) async => Uint8List.fromList([1]);
}

class _Llm implements LlmService {
  _Llm(this.error, {this.park = false});
  final Object? error;
  final bool park;
  final started = Completer<void>();
  final release = Completer<void>();
  LlmCancelToken? token;
  int calls = 0;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    calls++;
    token = cancel;
    if (!started.isCompleted) started.complete();
    if (park) await release.future;
    final failure = error;
    if (failure is LlmError) {
      yield StreamError(failure);
    } else if (failure != null) {
      throw failure;
    } else {
      yield const TextDelta('late translation');
      yield const StreamDone(FinishReason.stop);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

OcrDocument _document() => OcrDocument(
  width: 100,
  height: 100,
  lines: [
    for (var i = 0; i < 50; i++)
      OcrTextLine(
        id: 'g$i',
        text: 'Text $i',
        rect: [0.1, i * 0.02, 0.3, 0.01],
        readingOrder: i,
        estimatedLineHeight: 0.01,
        regionId: 'g$i',
      ),
  ],
  regions: [
    for (var i = 0; i < 50; i++)
      OcrLayoutRegion(
        id: 'g$i',
        kind: OcrRegionKind.text,
        rect: [0.1, i * 0.02, 0.3, 0.01],
        lineIds: ['g$i'],
        readingOrder: i,
      ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer container;
  ProviderContainer host(_Llm llm, {String locale = 'en'}) =>
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(Locale(locale)),
          ),
          attachmentStoreProvider.overrideWithValue(_Store(db)),
          translateModelRefProvider.overrideWith(_Model.new),
          ocrServiceProvider.overrideWithValue(FakeOcrService(_document())),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() async {
    await pumpEventQueue();
    container.dispose();
    await db.close();
  });

  for (final locale in ['en', 'zh']) {
    for (final error in [
      const LlmError(LlmErrorKind.authInvalid, '{"private":"provider JSON"}'),
      StateError('DioException: private transport detail'),
    ]) {
      test(
        'text failure is localized in $locale (${error.runtimeType})',
        () async {
          final llm = _Llm(error);
          final c = host(llm, locale: locale);
          final l10n = lookupAppLocalizations(Locale(locale));
          final ctl = c.read(translateControllerProvider.notifier);
          await pumpEventQueue();
          ctl.setSourceText('initial', 'source');
          await ctl.translate('initial');
          final entry = c.read(translateControllerProvider).entries.first;
          expect(entry.phase, TranslatePhase.error);
          expect(
            entry.error,
            error is LlmError ? l10n.errorAuth : l10n.errorGeneral,
          );
        },
      );
      test(
        'image exception is localized in $locale (${error.runtimeType})',
        () async {
          final c = host(_Llm(error), locale: locale);
          final l10n = lookupAppLocalizations(Locale(locale));
          await c
              .read(translateControllerProvider.notifier)
              .setImage('img-initial', 'file');
          expect(
            c.read(translateControllerProvider).imageEntries.first.error,
            error is LlmError ? l10n.errorAuth : l10n.errorGeneral,
          );
        },
      );
    }
  }

  for (final kind in [
    LlmErrorKind.network,
    LlmErrorKind.authInvalid,
    LlmErrorKind.badRequest,
  ]) {
    test('image finishes with explained $kind when requests fail', () async {
      final error = LlmError(
        kind,
        kind == LlmErrorKind.badRequest ? 'model not found' : 'failed',
      );
      final llm = _Llm(error);
      final c = host(llm);
      await c
          .read(translateControllerProvider.notifier)
          .setImage('img-initial', 'file');
      final entry = c.read(translateControllerProvider).imageEntries.first;
      expect(entry.phase, TranslatePhase.error);
      expect(
        entry.error,
        explainLlmError(lookupAppLocalizations(const Locale('en')), error),
      );
      expect(llm.calls, kind == LlmErrorKind.network ? greaterThan(1) : 1);
    });
  }

  for (final action in [
    'clearEntry',
    'deleteEntry',
    'clearTranslation',
    'deleteImageEntry',
  ]) {
    test('$action cancels its in-flight translation', () async {
      final llm = _Llm(null, park: true);
      final c = host(llm);
      final ctl = c.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      final image = action == 'deleteImageEntry';
      if (!image) ctl.setSourceText('initial', 'source');
      final run = image
          ? ctl.setImage('img-initial', 'file')
          : ctl.translate('initial');
      await llm.started.future;
      switch (action) {
        case 'clearEntry':
          ctl.clearEntry('initial');
        case 'deleteEntry':
          ctl.deleteEntry('initial');
        case 'clearTranslation':
          ctl.clearTranslation('initial');
        case 'deleteImageEntry':
          ctl.deleteImageEntry('img-initial');
      }
      final cancelled = llm.token?.isCancelled;
      llm.release.complete();
      await run;
      expect(cancelled, isTrue);
      if (action == 'clearTranslation') {
        expect(
          c.read(translateControllerProvider).entries.first.translation,
          isEmpty,
        );
      }
    });
  }

  testWidgets('image Stop shows batch progress and cancels the live run', (
    tester,
  ) async {
    final llm = _Llm(null, park: true);
    final c = host(llm);
    final ctl = c.read(translateControllerProvider.notifier);
    final run = ctl.setImage('img-initial', 'file');
    await tester.runAsync(() => llm.started.future);
    final entry = c.read(translateControllerProvider).imageEntries.first;
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: TranslateImageToolbar(
            entry: entry,
            actions: TranslateImageActions(view: () {}, save: () {}),
          ),
        ),
      ),
    );
    expect(
      find.text('${entry.batchesDone} of ${entry.batchesTotal}'),
      findsOneWidget,
    );
    final stop = find.byType(CircleStopButton);
    expect(stop, findsOneWidget);
    // The working bar holds only its Stop, the delete's size.
    expect(
      tester.widget<CircleStopButton>(stop).diameter,
      TranslateDeleteButton.size,
    );
    expect(findTooltip('Delete'), findsNothing);
    expect(findTooltip('Read'), findsNothing);

    await tester.tap(findTooltip('Stop'));
    final cancelled = llm.token?.isCancelled;
    llm.release.complete();
    await tester.runAsync(() => run);

    expect(cancelled, isTrue);
    expect(
      c.read(translateControllerProvider).imageEntries.first.phase,
      TranslatePhase.idle,
    );
    expect(llm.calls, 1);
  });

  testWidgets('the image Stop stays centred beside its batch progress', (
    tester,
  ) async {
    final c = host(_Llm(null));
    Future<void> pumpAt(int done, int total) => tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: TranslateImageToolbar(
            entry: ImageEntry(
              id: 'image',
              phase: TranslatePhase.working,
              batchesDone: done,
              batchesTotal: total,
            ),
            actions: TranslateImageActions(view: () {}, save: () {}),
          ),
        ),
      ),
    );

    for (final (done, total) in [(0, 1), (1, 3), (10, 12)]) {
      await pumpAt(done, total);
      final bar = tester.getRect(find.byType(Scaffold));
      final stop = find.byType(CircleStopButton);
      expect(tester.getCenter(stop).dx, bar.center.dx);
      expect(
        tester.widget<CircleStopButton>(stop).progress,
        total > 1 ? done / total : null,
      );
      expect(
        find.text('$done of $total'),
        total > 1 ? findsOneWidget : findsNothing,
      );
    }
  });
}
