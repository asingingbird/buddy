import 'package:buddy/services/notification/durable_removal.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Pending extends DeferredItemRemovals {
  @override
  Set<String> build() => {};
  void replace(Set<String> ids) => state = ids;
}

class _Speech implements SpeechModelManager {
  int calls = 0;
  @override
  Future<List<CatalogEntry>> catalog() async {
    calls++;
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Ocr implements OcrModelManager {
  int calls = 0;
  @override
  Future<List<OcrCatalogEntry>> catalog() async {
    calls++;
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'XC-64: pending model deletion and Undo do not reload either catalog',
    () async {
      final speech = _Speech();
      final ocr = _Ocr();
      final pending = _Pending();
      final container = ProviderContainer(
        overrides: [
          speechModelManagerProvider.overrideWithValue(speech),
          ocrModelManagerProvider.overrideWithValue(ocr),
          deferredItemRemovalsProvider.overrideWith(() => pending),
        ],
      );
      addTearDown(container.dispose);
      container.read(deferredItemRemovalsProvider.notifier);
      final a = container.listen(speechCatalogProvider, (_, _) {});
      final b = container.listen(ocrCatalogProvider, (_, _) {});
      addTearDown(a.close);
      addTearDown(b.close);
      await container.read(speechCatalogProvider.future);
      await container.read(ocrCatalogProvider.future);
      for (final ids in <Set<String>>[
        {'speech:sense'},
        {},
        {'ocr:pp'},
        {},
        {'unused-speech:path'},
        {},
      ]) {
        pending.replace(ids);
        await pumpEventQueue();
        expect(speech.calls, 1);
        expect(ocr.calls, 1);
        expect(container.read(speechCatalogProvider).isLoading, isFalse);
        expect(container.read(ocrCatalogProvider).isLoading, isFalse);
      }
      // Real disk changes still explicitly refresh the appropriate catalog.
      container.invalidate(speechCatalogProvider);
      await container.read(speechCatalogProvider.future);
      expect(speech.calls, 2);
      expect(ocr.calls, 1);
    },
  );
}
