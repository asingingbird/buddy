import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/image_picking.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/list_search.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [
      TranslationEntry(id: 'one', source: 'Hello', order: 0),
      TranslationEntry(id: 'blank'),
    ],
    imageEntries: [],
  );
  @override
  void settleEmptiedCards() {}
}

class _Scribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'one',
        input: 'Hello',
        mode: ScribeMode.format,
        titleEdited: true,
      ),
    ],
  );
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _NoModel extends TranslateModelRefNotifier {
  @override
  String? build() => null;
}

class _ScribeModel extends ScribeModelNotifier {
  @override
  String? build() => 'p/m';
}

class _NoScribeModel extends ScribeModelNotifier {
  @override
  String? build() => null;
}

class _Failure implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    yield const StreamError(
      LlmError(LlmErrorKind.contextLengthExceeded, 'raw diagnostic'),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Ocr extends OcrService {
  _Ocr() : super(resolveModel: () async => null);
  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();
  @override
  Future<OcrDocument> recognizeDocument(
    dynamic bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async => const OcrDocument(
    width: 16,
    height: 16,
    lines: [
      OcrTextLine(
        id: 'one',
        text: 'Hello',
        rect: [0, 0, 1, 1],
        readingOrder: 0,
        estimatedLineHeight: 1,
      ),
    ],
    regions: [],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());
  for (final language in ['en', 'zh']) {
    final noModel = language == 'en'
        ? 'Choose a model in the top bar first.'
        : '请先在顶部栏选择一个模型。';
    final tooLong = language == 'en'
        ? 'This text is too long for the current model. Choose a model that handles longer text.'
        : '当前模型放不下这么长的文字。请换用能处理更长文字的模型。';
    for (final scribe in [false, true]) {
      testWidgets(
        'XC-66.4 $language ${scribe ? 'Scribe' : 'Translate'} no-match/match/clear',
        (tester) async {
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              translateControllerProvider.overrideWith(_Translate.new),
              scribeControllerProvider.overrideWith(_Scribe.new),
              ocrReadinessProvider.overrideWithValue(
                const AsyncData(ModelReadinessState.checking()),
              ),
            ],
          );
          addTearDown(() async {
            await tester.runAsync(() => pumpEventQueue());
            c.dispose();
          });
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              scribe ? const ScribeScreen() : const TranslateScreen(),
              locale: Locale(language),
            ),
          );
          await tester.pumpAndSettle();
          await openListSearch(tester);
          final message = language == 'en' ? 'No matches' : '没有匹配结果';
          final field = find.descendant(
            of: find.byType(HistorySearchField),
            matching: find.byType(TextField),
          );
          expect(find.text(message), findsNothing);
          await tester.enterText(field, '  ZeBrA  ');
          await tester.pumpAndSettle();
          expect(find.text(message), findsOneWidget);
          expect(find.byKey(const ValueKey('one')), findsNothing);
          await tester.enterText(field, '  HeLLo  ');
          await tester.pumpAndSettle();
          expect(find.text(message), findsNothing);
          expect(find.byKey(const ValueKey('one')), findsOneWidget);
          await tester.enterText(field, '');
          await tester.pumpAndSettle();
          expect(find.text(message), findsNothing);
          expect(find.byKey(const ValueKey('one')), findsOneWidget);
          // An empty library is not a failed search; Translate with only its
          // blank input card is (owner, 2026-11-18, REG-303.23 A).
          if (scribe) {
            c.read(scribeControllerProvider.notifier).state =
                const ScribeState();
          } else {
            c.read(translateControllerProvider.notifier).state =
                const TranslateState(imageEntries: []);
          }
          await tester.enterText(field, 'zebra');
          await tester.pumpAndSettle();
          expect(find.text(message), scribe ? findsNothing : findsOneWidget);
        },
      );
      for (final absent in [false, true]) {
        testWidgets(
          'XC-66.${absent ? '6' : '2'} $language ${scribe ? 'Scribe' : 'Translate'} real error path',
          (tester) async {
            final l10n = await AppLocalizations.delegate.load(Locale(language));
            final c = ProviderContainer(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                appLocalizationsProvider.overrideWithValue(l10n),
                translateControllerProvider.overrideWith(_Translate.new),
                scribeControllerProvider.overrideWith(_Scribe.new),
                translateModelRefProvider.overrideWith(
                  absent ? _NoModel.new : _Model.new,
                ),
                scribeModelProvider.overrideWith(
                  absent ? _NoScribeModel.new : _ScribeModel.new,
                ),
                llmServiceProvider.overrideWithValue(_Failure()),
                ocrReadinessProvider.overrideWithValue(
                  const AsyncData(ModelReadinessState.checking()),
                ),
              ],
            );
            addTearDown(() async {
              await tester.runAsync(() => pumpEventQueue());
              c.dispose();
            });
            await tester.runAsync(
              () => scribe
                  ? c.read(scribeControllerProvider.notifier).run('one')
                  : c
                        .read(translateControllerProvider.notifier)
                        .translate('one'),
            );
            final error = scribe
                ? c.read(scribeControllerProvider).entries.single.error
                : c.read(translateControllerProvider).entries.first.error;
            expect(error, absent ? noModel : tooLong);
            await tester.pumpWidget(
              l10nProviderHost(
                c,
                scribe ? const ScribeScreen() : const TranslateScreen(),
                locale: Locale(language),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text(absent ? noModel : tooLong), findsOneWidget);
            if (absent) expect(find.text(l10n.modelSelect), findsOneWidget);
            expect(
              describeError(
                l10n,
                const LlmError(LlmErrorKind.contextLengthExceeded, ''),
                context: ErrorContext.chat,
              ),
              l10n.chatErrorContextTooLong,
            );
            await tester.runAsync(() => pumpEventQueue());
          },
        );
      }
    }
    testWidgets('XC-66.2 $language image request is tool neutral', (
      tester,
    ) async {
      final l10n = await AppLocalizations.delegate.load(Locale(language));
      final directory = Directory.systemTemp.createTempSync('r81-images');
      PathProviderPlatform.instance = _Paths(directory.path);
      addTearDown(() => directory.deleteSync(recursive: true));
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appLocalizationsProvider.overrideWithValue(l10n),
          translateModelRefProvider.overrideWith(_Model.new),
          llmServiceProvider.overrideWithValue(_Failure()),
          ocrServiceProvider.overrideWithValue(_Ocr()),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
        ],
      );
      addTearDown(() async {
        await tester.runAsync(() => pumpEventQueue());
        c.dispose();
      });
      final controller = c.read(translateControllerProvider.notifier);
      await tester.runAsync(() => pumpEventQueue());
      await tester.runAsync(
        () => controller.addImages([
          PickedImage(
            bytes: image.encodePng(image.Image(width: 16, height: 16)),
            mime: 'image/png',
          ),
        ]),
      );
      await tester.runAsync(() async {
        for (var i = 0; i < 100; i++) {
          if (controller.state.imageEntries.any(
            (entry) => entry.phase == TranslatePhase.error,
          )) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      expect(
        controller.state.imageEntries
            .where((entry) => entry.attachmentId != null)
            .single
            .error,
        tooLong,
      );
      await tester.pumpWidget(
        l10nProviderHost(c, const TranslateScreen(), locale: Locale(language)),
      );
      await tester.runAsync(() async {
        for (var i = 0; i < 30; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      expect(find.text(tooLong), findsOneWidget);
    });
  }
}
