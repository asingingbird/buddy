import 'dart:async';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

// The owner's answers to the nineteenth review's model row cards (owner,
// 2026-11-18): SET-45.2 A, XC-68.6 A, SET-45.3 A, SET-45.4 A and XC-68.4 A.
//
// Text is drawn in the SDK's Roboto and Noto Sans CJK, as on a phone, where a
// position is measured.

const _en = Locale('en');
const _zh = Locale('zh');

class _Store implements SecureKeyStore {
  @override
  Future<String?> read(String ref) async => 'test-key';
  @override
  Future<bool> has(String ref) async => true;
  @override
  Future<void> write(String ref, String secret) async {}
  @override
  Future<void> delete(String ref) async {}
}

class _Coordinator extends ModelDownloadCoordinator {
  _Coordinator(this.initial);
  final Map<String, ModelDownloadState> initial;
  @override
  Map<String, ModelDownloadState> build() {
    super.build();
    return initial;
  }

  @override
  void Function()? stopCallback(String modelId) =>
      initial.containsKey(modelId) ? () {} : null;
}

/// A gateway with two language models, and ElevenLabs with two speech
/// models.
class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    providers: [
      ent.Provider(
        id: 'p',
        name: 'My gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://gateway.example/v1',
        keyRef: 'k',
      ),
      ent.Provider(
        id: 'p-eleven',
        name: 'ElevenLabs',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://api.elevenlabs.io',
        keyRef: 'k-eleven',
        extraHeaders: {'x-voice-vendor': 'elevenlabs'},
      ),
    ],
    models: [
      ent.Model(
        id: 'm1',
        providerId: 'p',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
      ),
      ent.Model(
        id: 'm2',
        providerId: 'p',
        apiName: 'claude-sonnet-4-20250514',
        displayName: 'Claude Sonnet 4',
      ),
      ent.Model(
        id: 'm-ml',
        providerId: 'p-eleven',
        apiName: 'eleven_multilingual_v2',
        displayName: 'Eleven Multilingual v2',
        kind: ModelKind.tts,
      ),
      ent.Model(
        id: 'm-sc',
        providerId: 'p-eleven',
        apiName: 'scribe_v1',
        displayName: 'Scribe v1',
        kind: ModelKind.stt,
      ),
    ],
  );
}

const _openAi = ent.Provider(
  id: 'openai',
  name: 'OpenAI',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://example.test',
  keyRef: 'test.key',
  extraHeaders: {'x-voice-vendor': 'openai'},
);

const _voices = [
  CloudVoiceInfo(voiceId: 'alloy', name: 'alloy'),
  CloudVoiceInfo(voiceId: 'ash', name: 'ash'),
  CloudVoiceInfo(voiceId: 'coral', name: 'coral'),
  CloudVoiceInfo(voiceId: 'echo', name: 'echo'),
  CloudVoiceInfo(voiceId: 'nova', name: 'nova'),
  CloudVoiceInfo(voiceId: 'sage', name: 'sage'),
];

const _mb = 1024 * 1024;

/// Frames enough for the page's catalogs and the sheet's route to settle,
/// without waiting on a loading ring that never stops.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Providers & models in a [size] window, in [locale], with the given model
/// states.
Future<AppLocalizations> _pumpPage(
  WidgetTester tester,
  Locale locale, {
  Size size = const Size(390, 844),
  ProvidersController Function()? models,
  List<CatalogEntry> speech = const [],
  List<UnusedSpeechModel> unused = const [],
  List<OcrCatalogEntry> ocr = const [],
  Map<String, ModelDownloadState> downloads = const {},
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  OrtSupport.debugOverride(true);
  addTearDown(() => OrtSupport.debugOverride(null));
  final db = AppDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      secureKeyStoreProvider.overrideWithValue(_Store()),
      if (models != null) providersControllerProvider.overrideWith(models),
      speechCatalogProvider.overrideWith((ref) async => speech),
      unusedSpeechModelsProvider.overrideWith((ref) async => unused),
      ocrCatalogProvider.overrideWith((ref) async => ocr),
      ocrInstallReadinessProvider.overrideWith(
        (ref) async => const ModelReadinessState.missing(),
      ),
      modelDownloadCoordinatorProvider.overrideWith(
        () => _Coordinator(downloads),
      ),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await db.close();
  });
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      const ProvidersScreen(),
      theme: AppTheme.light(),
      locale: locale,
    ),
  );
  await _settle(tester);
  return lookupAppLocalizations(locale);
}

/// The settings card that holds [text].
Finder _cardOf(String text) => find
    .ancestor(of: find.text(text).first, matching: find.byType(SettingsCard))
    .first;

/// The content area of the open Browse voices sheet: the room between its
/// filter field and its Import row, where the list goes.
Rect _roomOf(WidgetTester tester, Finder inside) => tester.getRect(
  find.ancestor(of: inside, matching: find.byType(Expanded)).first,
);

/// What a screen reader hears, in tree order.
List<String> _spoken(WidgetTester tester) => [
  for (final node in semanticsStops(tester)) spokenName(node),
];

/// The semantics node a screen reader hears as [name].
SemanticsNode _nodeNamed(WidgetTester tester, String name) =>
    semanticsStops(tester).singleWhere((node) => spokenName(node) == name);

/// The names of the semantics nodes that report keyboard focus.
List<String> _focusedNames(WidgetTester tester) => [
  for (final node in semanticsStops(tester))
    if (node.getSemanticsData().flagsCollection.isFocused == Tristate.isTrue)
      spokenName(node),
];

/// Tabs until the control around [inside] has keyboard focus, as a keyboard
/// user does, then reads which named node a screen reader is told about.
Future<List<String>> _tabOnto(WidgetTester tester, Finder inside) async {
  var tabs = 0;
  while (Focus.maybeOf(tester.element(inside))?.hasPrimaryFocus != true) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 50));
    expect(++tabs, lessThan(60), reason: 'Tab reaches $inside');
  }
  return _focusedNames(tester);
}

/// An OpenAI speech model's Speakers block in a 390 × 844 phone window, in
/// [locale], with Browse voices tapped over [fetch] as the vendor's catalog.
/// Returns the speakers each change staged, the last one current. Setting
/// [present] false takes the block away and leaves the sheet's route open.
Future<List<List<Speaker>>> _openBrowseVoices(
  WidgetTester tester,
  Locale locale,
  Future<List<CloudVoiceInfo>> Function({LlmCancelToken? cancelToken}) fetch, {
  ValueNotifier<bool>? present,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [appDatabaseProvider.overrideWithValue(db)],
  );
  addTearDown(() async {
    container.dispose();
    await db.close();
  });
  final staged = <List<Speaker>>[];
  final block = SpeakersBlock(
    modelId: 'm',
    provider: _openAi,
    fetchVoices: fetch,
    onChanged: (speakers, _) => staged.add(speakers),
  );
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      present == null
          ? block
          : ValueListenableBuilder<bool>(
              valueListenable: present,
              builder: (context, shown, _) =>
                  shown ? block : const SizedBox.shrink(),
            ),
      theme: AppTheme.light(),
      locale: locale,
      scaffold: true,
    ),
  );
  await _settle(tester);
  final l10n = lookupAppLocalizations(locale);
  await tester.tap(findTooltip(l10n.settingsVoiceBrowseVoices));
  await _settle(tester);
  return staged;
}

/// A fetch the test answers itself: each call adds its token and its answer.
class _Requests {
  final tokens = <LlmCancelToken?>[];
  final answers = <Completer<List<CloudVoiceInfo>>>[];

  Future<List<CloudVoiceInfo>> fetch({LlmCancelToken? cancelToken}) {
    tokens.add(cancelToken);
    final answer = Completer<List<CloudVoiceInfo>>();
    answers.add(answer);
    return answer.future;
  }
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  // ------------------------------------------------------------ SET-45.2 A
  for (final locale in [_en, _zh]) {
    final language = locale.languageCode;
    testWidgets('SET-45.2 $language: a filter that matches no voice says No '
        'matches, centred where the list goes', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      await _openBrowseVoices(tester, locale, ({cancelToken}) async => _voices);
      expect(find.byType(CheckboxListTile), findsNWidgets(6));

      await tester.enterText(find.byType(TextField), 'zebra');
      await _settle(tester);
      expect(find.byType(CheckboxListTile), findsNothing);
      // Before: a blank sheet, with no message at all.
      final message = find.text(l10n.historyNoMatches);
      expect(message, findsOneWidget);
      expect(l10n.historyNoMatches, language == 'en' ? 'No matches' : '没有匹配结果');
      final room = _roomOf(tester, message);
      final text = tester.getRect(message);
      expect(text.center.dx, moreOrLessEquals(room.center.dx, epsilon: 0.5));
      expect(text.center.dy, moreOrLessEquals(room.center.dy, epsilon: 0.5));
      expect(find.text(l10n.settingsVoiceNoVoicesForProvider), findsNothing);

      // Changing the filter brings the matching voices back, and clearing it
      // the whole list; a filter of only spaces matches every voice.
      await tester.enterText(find.byType(TextField), 'all');
      await _settle(tester);
      expect(message, findsNothing);
      expect(find.byType(CheckboxListTile), findsOneWidget);
      final row = tester.widget<CheckboxListTile>(
        find.byType(CheckboxListTile),
      );
      expect((row.title! as Text).data, 'alloy');
      await tester.enterText(find.byType(TextField), '');
      await _settle(tester);
      expect(message, findsNothing);
      expect(find.byType(CheckboxListTile), findsNWidgets(6));
      await tester.enterText(find.byType(TextField), '  ');
      await _settle(tester);
      expect(message, findsNothing);
      expect(find.byType(CheckboxListTile), findsNWidgets(6));
    });
  }

  // ------------------------------------------------------------ XC-68.6 A
  for (final locale in [_en, _zh]) {
    final language = locale.languageCode;
    testWidgets('XC-68.6 $language: Stop keeps Browse voices open with '
        'Stopped and Retry, and Retry loads the voices again', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      final requests = _Requests();
      final staged = await _openBrowseVoices(tester, locale, requests.fetch);
      expect(find.byType(CircleStopButton), findsOneWidget);

      await tester.tap(find.byType(CircleStopButton));
      await _settle(tester);
      expect(requests.tokens.single!.isCancelled, isTrue);
      // Before: Stop closed the sheet.
      expect(
        find.text(l10n.settingsVoiceVoicesForProvider('OpenAI')),
        findsOneWidget,
      );
      final stopped = find.text(l10n.actionStopped);
      final retry = find.widgetWithText(TextButton, l10n.actionRetry);
      expect(stopped, findsOneWidget);
      expect(retry, findsOneWidget);
      expect([
        l10n.actionStopped,
        l10n.actionRetry,
      ], language == 'en' ? ['Stopped', 'Retry'] : ['已停止', '重试']);
      // Centred where the list goes, as Browse models' Stopped is.
      final group = find.ancestor(of: stopped, matching: find.byType(Column));
      final room = _roomOf(tester, stopped);
      expect(
        tester.getRect(group.first).center.dy,
        moreOrLessEquals(room.center.dy, epsilon: 0.5),
      );
      expect(
        tester.getRect(stopped).center.dx,
        moreOrLessEquals(room.center.dx, epsilon: 0.5),
      );
      expect(
        tester.getRect(retry).center.dx,
        moreOrLessEquals(room.center.dx, epsilon: 0.5),
      );
      expect(find.byType(TextField), findsNothing);

      // The stopped load's late answer changes nothing.
      requests.answers.first.complete(const [
        CloudVoiceInfo(voiceId: 'late', name: 'Late voice'),
      ]);
      await _settle(tester);
      expect(find.text('Late voice'), findsNothing);
      expect(stopped, findsOneWidget);

      await tester.tap(retry);
      await tester.pump();
      expect(requests.tokens, hasLength(2));
      expect(requests.tokens.last!.isCancelled, isFalse);
      expect(find.byType(CircleStopButton), findsOneWidget);
      expect(stopped, findsNothing);
      requests.answers.last.complete(_voices.take(2).toList());
      await _settle(tester);
      expect(find.byType(CheckboxListTile), findsNWidgets(2));

      // What the second load found imports as before. Its name and its id
      // read 'ash'; one tile holds both.
      await tester.tap(find.widgetWithText(CheckboxListTile, 'ash').first);
      await tester.pump();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.speechVoicesImportAction(1)),
      );
      await _settle(tester);
      expect(find.byType(BottomSheet), findsNothing);
      expect(staged.last.map((speaker) => speaker.voiceId), ['ash']);
    });

    testWidgets('XC-68.6 $language: a failed load shows the shared error '
        'panel, and its Retry loads the voices again', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      var attempts = 0;
      const error = LlmError(LlmErrorKind.network, 'private cause');
      await _openBrowseVoices(tester, locale, ({cancelToken}) async {
        if (++attempts == 1) throw error;
        return _voices;
      });
      // Before: the error's words alone, with no way to try again.
      final panel = find.byType(SharedErrorPanel);
      expect(panel, findsOneWidget);
      expect(tester.widget<SharedErrorPanel>(panel).error, same(error));
      expect(
        find.text(describeError(l10n, error, context: ErrorContext.tool)),
        findsOneWidget,
      );
      expect(find.textContaining('private cause'), findsNothing);
      expect(
        find.descendant(
          of: panel,
          matching: find.byIcon(AppIcons.statusErrorOutline),
        ),
        findsOneWidget,
      );
      final retry = find.descendant(
        of: panel,
        matching: find.text(l10n.actionRetry),
      );
      expect(retry, findsOneWidget);
      final room = _roomOf(tester, panel);
      expect(
        tester.getRect(panel).center.dy,
        moreOrLessEquals(room.center.dy, epsilon: 0.5),
      );
      expect(find.text(l10n.settingsVoiceNoVoicesForProvider), findsNothing);

      await tester.tap(retry);
      await _settle(tester);
      expect(attempts, 2);
      expect(panel, findsNothing);
      expect(find.byType(CheckboxListTile), findsNWidgets(6));
    });
  }

  testWidgets('XC-68.6: closing Browse voices cancels a Retry still loading', (
    tester,
  ) async {
    final l10n = lookupAppLocalizations(_en);
    final requests = _Requests();
    final staged = await _openBrowseVoices(tester, _en, requests.fetch);
    final before = staged.length;
    await tester.tap(find.byType(CircleStopButton));
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, l10n.actionRetry));
    await tester.pump();
    expect(requests.tokens.last!.isCancelled, isFalse);

    Navigator.of(tester.element(find.byType(CircleStopButton))).pop();
    await _settle(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(requests.tokens, hasLength(2));
    expect(requests.tokens.last!.isCancelled, isTrue);
    requests.answers.last.complete(_voices);
    await _settle(tester);
    expect(staged, hasLength(before));
    expect(tester.takeException(), isNull);
  });

  testWidgets('XC-68.6: leaving the Speakers block cancels a Retry still '
      'loading', (tester) async {
    final l10n = lookupAppLocalizations(_en);
    final requests = _Requests();
    await _openBrowseVoices(tester, _en, requests.fetch);
    await tester.tap(find.byType(CircleStopButton));
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, l10n.actionRetry));
    await tester.pump();
    expect(requests.tokens.last!.isCancelled, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    expect(requests.tokens, hasLength(2));
    expect(requests.tokens.last!.isCancelled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('XC-68.6: Retry on a sheet its Speakers block left behind '
      'loads nothing', (tester) async {
    final l10n = lookupAppLocalizations(_en);
    var attempts = 0;
    final present = ValueNotifier(true);
    addTearDown(present.dispose);
    await _openBrowseVoices(tester, _en, ({cancelToken}) async {
      attempts++;
      throw const LlmError(LlmErrorKind.network, 'offline');
    }, present: present);
    final panel = find.byType(SharedErrorPanel);
    final retry = find.descendant(
      of: panel,
      matching: find.text(l10n.actionRetry),
    );
    expect(retry, findsOneWidget);

    present.value = false;
    await _settle(tester);
    expect(find.byType(SpeakersBlock), findsNothing);
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await _settle(tester);
    // Nothing was fetched for a block that is gone, and nothing failed.
    expect(attempts, 1);
    expect(find.text(l10n.actionRetry), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // ------------------------------------------------------------ SET-45.3 A
  group('SET-45.3: the OCR row names each download step as the speech rows '
      'do', () {
    final sense = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;
    final ocr = OcrModelCatalog.ppOcrV6;

    ModelDownloadState step(String name, DownloadPhase phase, int got) =>
        ModelDownloadState(
          displayName: name,
          progress: DownloadProgress(
            phase: phase,
            fraction: phase == DownloadPhase.downloading ? .3 : null,
            receivedBytes: phase == DownloadPhase.downloading ? got : null,
            totalBytes: phase == DownloadPhase.downloading
                ? (got == 40 * _mb ? 132 : 155) * _mb
                : null,
          ),
        );

    // Each step's words on the speech row and on the OCR row.
    const words = {
      'zh': {
        DownloadPhase.downloading: (
          '正在下载… 47 MB / 155 MB',
          '正在下载… 40 MB / 132 MB（30%）',
        ),
        DownloadPhase.verifying: ('正在验证…', '正在验证…'),
        DownloadPhase.extracting: ('正在解压…', '正在解压…'),
        DownloadPhase.installing: ('正在安装…', '正在安装…'),
      },
      // English is unchanged.
      'en': {
        DownloadPhase.downloading: (
          'Downloading… 47 MB / 155 MB',
          'Downloading… 40 MB / 132 MB (30%)',
        ),
        DownloadPhase.verifying: ('Verifying…', 'Verifying…'),
        DownloadPhase.extracting: ('Extracting…', 'Extracting…'),
        DownloadPhase.installing: ('Installing…', 'Installing…'),
      },
    };

    for (final locale in [_zh, _en]) {
      final language = locale.languageCode;
      for (final MapEntry(key: phase, value: (speechText, ocrText))
          in words[language]!.entries) {
        testWidgets('$language ${phase.name}', (tester) async {
          await _pumpPage(
            tester,
            locale,
            size: const Size(390, 2400),
            speech: [CatalogEntry(model: sense)],
            ocr: [OcrCatalogEntry(model: ocr)],
            downloads: {
              sense.id: step(sense.displayName, phase, 47 * _mb),
              ocr.id: step(ocr.displayName, phase, 40 * _mb),
            },
          );
          // Before, in Chinese: 下载中…, 验证中…, 解压中… and 安装中… on the
          // OCR row.
          expect(
            find.descendant(
              of: _cardOf(sense.displayName),
              matching: find.text(speechText),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: _cardOf(ocr.displayName),
              matching: find.text(ocrText),
            ),
            findsOneWidget,
          );
        });
      }
    }

    // The OCR tool's and Translate's model notices show the same words.
    test('a download with no sizes, or only a fraction, too', () {
      for (final (locale, expected) in [
        (_zh, ['正在下载…', '正在下载…（30%）', '正在下载… 12 MB / 40 MB']),
        (
          _en,
          ['Downloading…', 'Downloading… (30%)', 'Downloading… 12 MB / 40 MB'],
        ),
      ]) {
        final l10n = lookupAppLocalizations(locale);
        String message(ModelReadinessState state) =>
            modelReadinessMessage(l10n, state, displayName: 'PP-OCRv6');
        expect([
          message(const ModelReadinessState.preparing()),
          message(
            ModelReadinessState.installing(
              const DownloadProgress(
                phase: DownloadPhase.downloading,
                fraction: .3,
              ),
            ),
          ),
          message(
            ModelReadinessState.installing(
              const DownloadProgress(
                phase: DownloadPhase.downloading,
                receivedBytes: 12 * _mb,
                totalBytes: 40 * _mb,
              ),
            ),
          ),
        ], expected);
        expect(
          message(const ModelReadinessState.preparing()),
          l10n.modelStatusDownloadingNoSize,
        );
      }
    });
  });

  // ------------------------------------------------------------ SET-45.4 A
  for (final locale in [_en, _zh]) {
    for (final width in [390.0, 1280.0]) {
      final tag = '${locale.languageCode}, ${width.round()} px';
      testWidgets("SET-45.4 $tag: an unused model's Delete ends in the "
          "on-device cards' column", (tester) async {
        final kokoro = SpeechModelCatalog.byId(
          'sherpa-kokoro-multi-lang-v1_0',
        )!;
        await _pumpPage(
          tester,
          locale,
          size: Size(width, width > 1000 ? 800 : 844),
          speech: [
            CatalogEntry(
              model: kokoro,
              download: ModelDownload(
                modelId: kokoro.id,
                downloadUrl: '',
                status: ModelDownloadStatus.ready,
              ),
            ),
          ],
          unused: [
            UnusedSpeechModel(
              subpath: 'speech_models/Old model',
              sizeBytes: 152 * _mb,
              directory: Directory('/unused-card-fixture'),
            ),
          ],
        );
        await tester.scrollUntilVisible(
          find.text('Old model'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await _settle(tester);
        final details = find.descendant(
          of: _cardOf(kokoro.displayName),
          matching: find.byIcon(AppIcons.modelDetails),
        );
        final card = tester.getRect(_cardOf('Old model'));
        final delete = find.descendant(
          of: _cardOf('Old model'),
          matching: find.byIcon(AppIcons.delete),
        );
        final glyph = tester.getRect(delete);
        // Before: 8 px short of the column, 28 px inside the card.
        expect(
          glyph.right,
          moreOrLessEquals(tester.getRect(details).right, epsilon: 0.01),
        );
        expect(card.right - glyph.right, moreOrLessEquals(20, epsilon: 0.01));
        // The tile's end padding is the on-device cards' 8 px.
        final button = find.ancestor(
          of: delete,
          matching: find.byType(IconButton),
        );
        expect(
          card.right - tester.getRect(button).right,
          moreOrLessEquals(8, epsilon: 0.01),
        );
      });
    }
  }

  // ------------------------------------------------------------ XC-68.4 A
  // What a screen reader hears for each model's buttons; tooltips stay.
  const spoken = {
    'en': {
      'GPT-4.1': ['Tags for GPT-4.1', 'Edit GPT-4.1', 'Remove GPT-4.1'],
      'Claude Sonnet 4': [
        'Tags for Claude Sonnet 4',
        'Edit Claude Sonnet 4',
        'Remove Claude Sonnet 4',
      ],
      'Eleven Multilingual v2': [
        'Edit Eleven Multilingual v2',
        'Remove Eleven Multilingual v2',
      ],
      'Scribe v1': ['Edit Scribe v1', 'Remove Scribe v1'],
    },
    // Spaced, as every Chinese button name is (XC-68.5 A).
    'zh': {
      'GPT-4.1': ['GPT-4.1 的标签', '编辑 GPT-4.1', '移除 GPT-4.1'],
      'Claude Sonnet 4': [
        'Claude Sonnet 4 的标签',
        '编辑 Claude Sonnet 4',
        '移除 Claude Sonnet 4',
      ],
      'Eleven Multilingual v2': [
        '编辑 Eleven Multilingual v2',
        '移除 Eleven Multilingual v2',
      ],
      'Scribe v1': ['编辑 Scribe v1', '移除 Scribe v1'],
    },
  };

  for (final locale in [_en, _zh]) {
    final language = locale.languageCode;
    final names = spoken[language]!;

    Future<AppLocalizations> open(WidgetTester tester) async {
      final l10n = await _pumpPage(
        tester,
        locale,
        size: const Size(390, 2400),
        models: _Models.new,
      );
      await tester.tap(find.text('My gateway'));
      await _settle(tester);
      await tester.tap(find.text('ElevenLabs'));
      await _settle(tester);
      return l10n;
    }

    testWidgets('XC-68.4 $language: provider and cloud speech model buttons '
        'name their model, their tooltips unchanged', (tester) async {
      final semantics = tester.ensureSemantics();
      final l10n = await open(tester);
      final heard = _spoken(tester);
      // Each row is heard as its name and API name, then its buttons. Before:
      // Tags, Edit model and Remove model on every row.
      for (final MapEntry(key: model, value: buttons) in names.entries) {
        final row = heard.indexWhere((h) => h.startsWith('$model\n'));
        expect(row, isNonNegative, reason: model);
        expect(
          heard.sublist(row + 1, row + 1 + buttons.length),
          buttons,
          reason: model,
        );
        for (final name in buttons) {
          expect(heard.where((h) => h == name), hasLength(1), reason: name);
        }
      }
      for (final one in [
        l10n.modelActionTags,
        l10n.modelActionEdit,
        l10n.modelActionRemove,
      ]) {
        expect(heard, isNot(contains(one)), reason: one);
      }
      // The drawn tooltips keep their one name.
      expect(findTooltip(l10n.modelActionTags), findsNWidgets(2));
      expect(findTooltip(l10n.modelActionEdit), findsNWidgets(4));
      expect(findTooltip(l10n.modelActionRemove), findsNWidgets(4));
      semantics.dispose();
    });

    testWidgets('XC-68.4 $language: a screen reader activates the named '
        'buttons', (tester) async {
      final semantics = tester.ensureSemantics();
      final l10n = await open(tester);
      final tags = _nodeNamed(tester, names['GPT-4.1']![0]);
      final data = tags.getSemanticsData();
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.flagsCollection.isEnabled, Tristate.isTrue);
      semanticsOwner(tester).performAction(tags.id, SemanticsAction.tap);
      await _settle(tester);
      expect(find.text(l10n.modelTagsTitle('GPT-4.1')), findsOneWidget);
      Navigator.of(
        tester.element(find.text(l10n.modelTagsTitle('GPT-4.1'))),
      ).pop();
      await _settle(tester);

      final edit = _nodeNamed(tester, names['Scribe v1']![0]);
      semanticsOwner(tester).performAction(edit.id, SemanticsAction.tap);
      await _settle(tester);
      expect(find.text(l10n.settingsVoiceEditSpeechModel), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('XC-68.4 $language: Tab onto a model button focuses its '
        'named node', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      // GPT-4.1's buttons, the card's first: before, Tab reached nodes named
      // Tags, Edit model and Remove model.
      Finder first(IconData icon) => find
          .descendant(of: _cardOf('My gateway'), matching: find.byIcon(icon))
          .first;
      expect(await _tabOnto(tester, first(AppIcons.tagOutline)), [
        names['GPT-4.1']![0],
      ]);
      expect(await _tabOnto(tester, first(AppIcons.edit)), [
        names['GPT-4.1']![1],
      ]);
      expect(await _tabOnto(tester, first(AppIcons.delete)), [
        names['GPT-4.1']![2],
      ]);
      semantics.dispose();
    });

    testWidgets('XC-68.4 $language: Tab onto a cloud speech model button '
        'focuses its named node', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      // The ElevenLabs card's first row: before, Tab reached nodes named
      // Edit model and Remove model.
      Finder first(IconData icon) => find
          .descendant(of: _cardOf('Scribe v1'), matching: find.byIcon(icon))
          .first;
      expect(await _tabOnto(tester, first(AppIcons.edit)), [
        names['Eleven Multilingual v2']![0],
      ]);
      expect(await _tabOnto(tester, first(AppIcons.delete)), [
        names['Eleven Multilingual v2']![1],
      ]);
      semantics.dispose();
    });
  }
}
