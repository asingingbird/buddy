// The twelfth-review decisions on Settings and the carried-over cards
// (owner, 2026-11-13): SET-36.1 A (the OCR and Unused models' load failures
// centred), SET-36.2 A (cloud speech rows' buttons under the name below
// 600 px), SET-35.1 B (fold-out headers say Collapsed / Expanded), SET-35.2 A
// (Web search's fold-out headers 48 px tall) and XC-52.4 + UNC-252 A (five
// Chinese button names spaced).
//
// The real app and shell where the page's layout matters, Android's 24 dp
// bars, the fonts a phone draws with (support/real_fonts.dart).

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_correction_service.dart'
    show GrammarAlternative;
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/model_tag_chip.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fold_out_spoken.dart';
import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

const _en = Locale('en');
const _zh = Locale('zh');
const _bars = FakeViewPadding(top: 24, bottom: 24);

AppLocalizations _l10n(Locale locale) => lookupAppLocalizations(locale);

/// Material's spoken Collapsed / Expanded, as an ExpansionTile says them.
String _collapsed(Locale locale) => locale == _zh ? '已收起' : 'Collapsed';
String _expanded(Locale locale) => locale == _zh ? '已展开' : 'Expanded';

/// An ElevenLabs provider with three cloud speech models, as the card's
/// renders have it.
Future<void> _seedElevenLabs(ProviderRepo repo) async {
  await repo.upsertProvider(
    const ent.Provider(
      id: 'p-eleven',
      name: 'ElevenLabs',
      kind: ProviderKind.openAiCompatible,
      baseUrl: 'https://api.elevenlabs.io',
      extraHeaders: {'x-voice-vendor': 'elevenlabs'},
      keyRef: 'k-eleven',
      enabled: true,
    ),
  );
  for (final (id, name, api, kind) in const [
    ('m-ml', 'Eleven Multilingual v2', 'eleven_multilingual_v2', ModelKind.tts),
    ('m-fl', 'Eleven Flash v2.5', 'eleven_flash_v2_5', ModelKind.tts),
    ('m-sc', 'Scribe v1', 'scribe_v1', ModelKind.stt),
  ]) {
    await repo.upsertModel(
      ent.Model(
        id: id,
        providerId: 'p-eleven',
        apiName: api,
        displayName: name,
        kind: kind,
        caps: const ent.ModelCapabilities(),
        tagIds: const [],
      ),
    );
  }
}

void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  /// The app (real router and shell) at Providers & models in a [width] ×
  /// 800 window with Android's bars, in [locale]; [seed] fills the database
  /// first.
  Future<ProviderContainer> pumpProviders(
    WidgetTester tester, {
    required double width,
    required Locale locale,
    List<Override> overrides = const [],
    Future<void> Function(ProviderRepo repo)? seed,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = _bars;
    tester.view.viewPadding = _bars;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({'k-eleven': 'sk-test'});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    if (seed != null) await seed(repo);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        ...overrides,
      ],
      // A failed catalog stays failed: Riverpod's automatic retry would put
      // it back to loading, where the speech and OCR lists spin.
      retry: (count, error) => null,
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/settings/providers');
    await tester.pumpAndSettle();
    return container;
  }

  /// Scrolls the page until [finder] is built and on screen.
  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  /// [paragraph]'s lines, top to bottom: each line's text and the global box
  /// of its characters other than spaces.
  List<({String text, Rect box})> lines(RenderParagraph paragraph) {
    final text = paragraph.text.toPlainText();
    final rows = <({double top, StringBuffer text, Rect? ink})>[];
    for (var i = 0; i < text.length; i++) {
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: i, extentOffset: i + 1),
      );
      if (boxes.isEmpty) continue;
      final box = boxes.first.toRect();
      final row = rows.indexWhere((r) => (box.top - r.top).abs() < 1);
      final ink = text[i].trim().isEmpty ? null : box;
      if (row < 0) {
        rows.add((top: box.top, text: StringBuffer(text[i]), ink: ink));
      } else {
        final r = rows[row];
        r.text.write(text[i]);
        if (ink != null) {
          rows[row] = (
            top: r.top,
            text: r.text,
            ink: r.ink?.expandToInclude(ink) ?? ink,
          );
        }
      }
    }
    rows.sort((a, b) => a.top.compareTo(b.top));
    return [
      for (final r in rows)
        if (r.ink case final ink?)
          (
            text: r.text.toString().trim(),
            box: Rect.fromPoints(
              paragraph.localToGlobal(ink.topLeft),
              paragraph.localToGlobal(ink.bottomRight),
            ),
          ),
    ];
  }

  // ------------------------------------------------------------- SET-36.1

  group('SET-36.1: the OCR and Unused models\' load failures are centred as '
      'the speech catalog\'s', () {
    for (final locale in [_en, _zh]) {
      for (final width in [320.0, 390.0]) {
        final tag = '${locale.languageCode}, ${width.toInt()} px';
        testWidgets('speech and OCR catalogs fail ($tag)', (tester) async {
          await pumpProviders(
            tester,
            width: width,
            locale: locale,
            overrides: [
              speechCatalogProvider.overrideWith(
                (ref) => Future.error('offline'),
              ),
              ocrCatalogProvider.overrideWith((ref) => Future.error('offline')),
            ],
          );
          final message = find.text(_l10n(locale).modelCatalogLoadFailed);
          await reveal(tester, message.last);
          // One under each voice heading (SET-38.1), then OCR's.
          expect(message, findsNWidgets(3));
          final speech = lines(tester.renderObject(message.first));
          final ocr = lines(tester.renderObject(message.last));
          expect(ocr.length, speech.length, reason: 'the same words, wrapped');
          for (var i = 0; i < ocr.length; i++) {
            // Before: the OCR line started at the page's 24 px margin
            // (24.1-283.9 at 390 px; zh 24.1-180.9).
            expect(
              ocr[i].box.center.dx,
              moreOrLessEquals(width / 2, epsilon: 1),
              reason: 'OCR line "${ocr[i].text}" ${ocr[i].box}',
            );
            expect(
              ocr[i].box.left,
              moreOrLessEquals(speech[i].box.left, epsilon: 0.5),
              reason: 'OCR line ${i + 1} runs as the speech one',
            );
          }
        });

        testWidgets('the Unused models list fails ($tag)', (tester) async {
          await pumpProviders(
            tester,
            width: width,
            locale: locale,
            overrides: [
              speechCatalogProvider.overrideWith((ref) async => []),
              ocrCatalogProvider.overrideWith((ref) async => []),
              unusedSpeechModelsProvider.overrideWith(
                (ref) => Future.error('offline'),
              ),
            ],
          );
          final message = find.text(_l10n(locale).modelCatalogLoadFailed);
          await reveal(tester, message);
          for (final line in lines(tester.renderObject(message))) {
            // Before: from the page's 24 px margin.
            expect(
              line.box.center.dx,
              moreOrLessEquals(width / 2, epsilon: 1),
              reason: 'Unused line "${line.text}" ${line.box}',
            );
          }
        });
      }
    }
  });

  // ------------------------------------------------------------- SET-36.2

  group('SET-36.2: cloud speech rows put their buttons under the name below '
      '600 px', () {
    Future<void> openElevenLabs(
      WidgetTester tester, {
      required double width,
      required Locale locale,
    }) async {
      await pumpProviders(
        tester,
        width: width,
        locale: locale,
        overrides: [
          speechCatalogProvider.overrideWith((ref) async => []),
          ocrCatalogProvider.overrideWith((ref) async => []),
          unusedSpeechModelsProvider.overrideWith((ref) async => []),
        ],
        seed: _seedElevenLabs,
      );
      await reveal(tester, find.text('ElevenLabs'));
      await tester.tap(find.text('ElevenLabs'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('scribe_v1'));
    }

    // The API name alone: the kind shows as the row's tag (owner,
    // 2026-11-25, SET-49 line 10 A).
    const names = [
      'Eleven Multilingual v2',
      'eleven_multilingual_v2',
      'Eleven Flash v2.5',
      'eleven_flash_v2_5',
      'Scribe v1',
      'scribe_v1',
    ];

    for (final locale in [_en, _zh]) {
      for (final width in [320.0, 360.0]) {
        final tag = '${locale.languageCode}, ${width.toInt()} px';
        testWidgets('every name breaks only between words, the buttons on a '
            'right-aligned row under it ($tag)', (tester) async {
          await openElevenLabs(tester, width: width, locale: locale);
          final l10n = _l10n(locale);
          for (final name in names) {
            final paragraph = tester.renderObject<RenderParagraph>(
              find.text(name),
            );
            final drawn = lines(paragraph);
            // Before, at 320 px: "eleven_multili" / "ngual_v2 · TTS".
            final joined = drawn.map((l) => l.text).join(' ');
            expect(
              joined,
              name,
              reason: '"$name" breaks inside a word: $drawn',
            );
          }
          final card = tester.getRect(
            find
                .ancestor(
                  of: find.text('ElevenLabs'),
                  matching: find.byType(SettingsCard),
                )
                .first,
          );
          // The buttons' 48 px targets (their tooltips hold the 32 px
          // highlight).
          Finder target(String tooltip) => find.ancestor(
            of: findTooltip(tooltip),
            matching: find.byType(IconButton),
          );
          final edits = target(l10n.modelActionEdit);
          final removes = target(l10n.modelActionRemove);
          expect(edits, findsNWidgets(3));
          expect(removes, findsNWidgets(3));
          for (var i = 0; i < 3; i++) {
            final api = tester.getRect(find.text(names[i * 2 + 1]));
            final edit = tester.getRect(edits.at(i));
            final remove = tester.getRect(removes.at(i));
            expect(edit.top, greaterThanOrEqualTo(api.bottom), reason: 'under');
            expect(remove.top, edit.top, reason: 'one row');
            expect(edit.right, lessThanOrEqualTo(remove.left), reason: 'order');
            expect(
              card.right - remove.right,
              moreOrLessEquals(16, epsilon: 0.5),
              reason: '16 px inside the card',
            );
            expect(edit.height, greaterThanOrEqualTo(48));
            expect(remove.height, greaterThanOrEqualTo(48));
          }
        });
      }
    }

    testWidgets('a card 600 px wide or more keeps them beside the name', (
      tester,
    ) async {
      await openElevenLabs(tester, width: 1200, locale: _en);
      final card = tester.getRect(
        find
            .ancestor(
              of: find.text('ElevenLabs'),
              matching: find.byType(SettingsCard),
            )
            .first,
      );
      expect(card.width, greaterThanOrEqualTo(600));
      final name = tester.getRect(find.text('Eleven Multilingual v2'));
      final edit = tester.getRect(findTooltip('Edit model').first);
      expect(edit.left, greaterThan(name.right), reason: 'beside');
      expect(edit.top, lessThan(name.bottom + 24), reason: 'beside');
    });

    // SET-49 line 10 A (owner, 2026-11-25): a row named its kind twice,
    // "scribe_v1 · STT" over an STT tag.
    for (final locale in [_en, _zh]) {
      testWidgets('each row gives its API name alone and its kind once, as '
          'its tag (${locale.languageCode})', (tester) async {
        await openElevenLabs(tester, width: 390, locale: locale);
        for (final (api, kind) in const [
          ('eleven_multilingual_v2', 'TTS'),
          ('eleven_flash_v2_5', 'TTS'),
          ('scribe_v1', 'STT'),
        ]) {
          expect(find.text(api), findsOneWidget, reason: api);
          expect(find.textContaining('$api ·'), findsNothing, reason: api);
          final row = find
              .ancestor(of: find.text(api), matching: find.byType(Column))
              .first;
          expect(
            find.descendant(of: row, matching: find.text(kind)),
            findsOneWidget,
            reason: '$api: its kind once, as its tag',
          );
          expect(
            find.descendant(
              of: row,
              matching: find.descendant(
                of: find.byType(ModelTagChip),
                matching: find.text(kind),
              ),
            ),
            findsOneWidget,
            reason: '$api: the tag says it',
          );
        }
      });
    }
  });

  // ------------------------------------------------- SET-35.1 and SET-35.2

  /// Web search with Tavily holding two keys, in a 360 px phone window, in
  /// the app's theme.
  Future<AppLocalizations> pumpWebSearch(
    WidgetTester tester,
    Locale locale,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(c.dispose);
    await tester.runAsync(
      () => c.read(searchConfigRepoProvider).setKeys('tavily', ['k1', 'k2']),
    );
    tester.view.physicalSize = const Size(360, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const WebSearchSettingsScreen(),
        locale: locale,
        theme: AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();
    return _l10n(locale);
  }

  group('SET-35.1: fold-out headers say Collapsed or Expanded, as an '
      'ExpansionTile does', () {
    for (final locale in [_en, _zh]) {
      final tag = locale.languageCode;

      testWidgets("Web search's API keys and Endpoint override ($tag)", (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        final l10n = await pumpWebSearch(tester, locale);
        for (final label in [
          l10n.webSearchApiKeys,
          l10n.webSearchEndpointOverride,
        ]) {
          final header = find.text(label).first;
          // Before: no hint, closed or open.
          expect(
            tester.getSemantics(header),
            isSemantics(
              isButton: true,
              hasExpandedState: true,
              isExpanded: false,
              hasTapAction: true,
              hint: _collapsed(locale),
            ),
            reason: '$label, closed',
          );
          await tester.tap(header);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(header),
            isSemantics(
              isButton: true,
              hasExpandedState: true,
              isExpanded: true,
              hasTapAction: true,
              hint: _expanded(locale),
            ),
            reason: '$label, open',
          );
        }
        // The open API keys' Add key stays outside the header's button.
        final keysNode = tester.getSemantics(
          find.text(l10n.webSearchApiKeys).first,
        );
        for (
          SemanticsNode? n = tester.getSemantics(
            find.text(l10n.webSearchAddKey).first,
          );
          n != null;
          n = n.parent
        ) {
          expect(identical(n, keysNode), isFalse, reason: 'Add key');
        }
        semantics.dispose();
      });

      testWidgets("Call's Pronunciation and Grammar chips ($tag)", (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        const turns = [
          CallTurn(
            id: 'u1',
            role: Role.user,
            text: 'I want a coffee',
            pronCritique: PronCritique(words: [], overall: 'Clear overall.'),
            reviewed: true,
            grammarScore: 100,
            grammarAlternatives: [
              GrammarAlternative(
                text: "I'd love a coffee.",
                note: 'Warmer, among friends.',
              ),
            ],
          ),
          CallTurn(
            id: 'u2',
            role: Role.user,
            text: 'Hello',
            grammarFailed: true,
            grammarError: 'call.grammar:interrupted',
          ),
        ];
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: l10nHost(
              SingleChildScrollView(
                child: Column(
                  children: [
                    for (final turn in turns)
                      CallBubble(key: ValueKey(turn.id), turn: turn),
                  ],
                ),
              ),
              locale: locale,
              scaffold: true,
            ),
          ),
        );
        await tester.pump();
        final l10n = _l10n(locale);
        for (final label in [l10n.callPronunciation, l10n.callGrammar]) {
          final chip = find.text(label).first;
          expect(
            tester.getSemantics(chip),
            isSemantics(
              isButton: true,
              hasExpandedState: true,
              isExpanded: false,
              hint: _collapsed(locale),
            ),
            reason: '$label, closed',
          );
          await tester.tap(chip);
          await tester.pump();
          expect(
            tester.getSemantics(chip),
            isSemantics(
              isButton: true,
              hasExpandedState: true,
              isExpanded: true,
              hint: _expanded(locale),
            ),
            reason: '$label, open',
          );
        }
        // The failed check's chip retries rather than folding out: its hint
        // says so (CALL-42.1 A).
        expect(
          tester.getSemantics(find.text(l10n.callGrammarCheckFailed)),
          isSemantics(isButton: true, hint: l10n.actionRetry),
          reason: 'the retry chip',
        );
        semantics.dispose();
      });

      testWidgets("Convert's Rate history header is a fold-out button "
          '($tag)', (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view.physicalSize = const Size(390, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            currencyCatalogProvider.overrideWith(_OfflineCurrencies.new),
            currencyControllerProvider.overrideWith(MockCurrencyController.new),
            fxHistoryControllerProvider.overrideWith(
              MockFxHistoryController.new,
            ),
          ],
        );
        addTearDown(c.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const ConvertScreen(),
            locale: locale,
            theme: AppTheme.light(),
          ),
        );
        await tester.pumpAndSettle();
        final header = find.text(_l10n(locale).convertRateHistory);
        // Before: neither a button nor an expanded state.
        expect(
          tester.getSemantics(header),
          isSemantics(
            isButton: true,
            hasExpandedState: true,
            isExpanded: false,
            hasTapAction: true,
            hint: _collapsed(locale),
          ),
          reason: 'closed',
        );
        await tester.tap(header);
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.getSemantics(header),
          isSemantics(
            isButton: true,
            hasExpandedState: true,
            isExpanded: true,
            hasTapAction: true,
            hint: _expanded(locale),
          ),
          reason: 'open',
        );
        // The open card's body is outside the header's button: its Retry is
        // a button of its own, not a part of the header's node (before: the
        // header's button took the whole open card, Retry inside it).
        final l10n = _l10n(locale);
        final headerNode = tester.getSemantics(header);
        expect(
          headerNode.getSemanticsData().label,
          isNot(contains(l10n.actionRetry)),
          reason: "the header's spoken name",
        );
        final retry = find.text(l10n.actionRetry);
        expect(retry, findsOneWidget);
        final retryNode = tester.getSemantics(retry);
        expect(
          retryNode,
          isSemantics(
            isButton: true,
            hasTapAction: true,
            label: l10n.actionRetry,
          ),
          reason: 'Retry, its own button',
        );
        for (SemanticsNode? n = retryNode; n != null; n = n.parent) {
          expect(
            identical(n, headerNode),
            isFalse,
            reason: "Retry is not inside the header's button",
          );
        }
        semantics.dispose();
      });
    }
  });

  group('SET-35.1: the new state is spoken after a tap, as an ExpansionTile '
      'speaks it', () {
    // Before: nothing was said after a tap on any platform; the new state
    // was heard only when the header was focused again.
    const platforms = TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.linux,
    });
    for (final locale in [_en, _zh]) {
      final tag = locale.languageCode;

      testWidgets("Web search's API keys and Endpoint override ($tag)", (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        final said = recordAnnouncements(tester);
        // The key store's iOS keychain migration, which has no native side
        // in a test.
        const privateStorage = MethodChannel('buddy_private_storage');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(privateStorage, (_) async => null);
        addTearDown(
          () => messenger.setMockMethodCallHandler(privateStorage, null),
        );
        final l10n = await pumpWebSearch(tester, locale);
        for (final label in [
          l10n.webSearchApiKeys,
          l10n.webSearchEndpointOverride,
        ]) {
          await expectStateSpokenAfterTaps(
            tester,
            find.text(label).first,
            collapsed: _collapsed(locale),
            expanded: _expanded(locale),
            said: said,
            settle: tester.pumpAndSettle,
            reason: label,
          );
        }
        semantics.dispose();
      }, variant: platforms);

      testWidgets("Convert's Rate history ($tag)", (tester) async {
        final semantics = tester.ensureSemantics();
        final said = recordAnnouncements(tester);
        tester.view.physicalSize = const Size(390, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            currencyCatalogProvider.overrideWith(_OfflineCurrencies.new),
            currencyControllerProvider.overrideWith(MockCurrencyController.new),
            fxHistoryControllerProvider.overrideWith(
              MockFxHistoryController.new,
            ),
          ],
        );
        addTearDown(c.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const ConvertScreen(),
            locale: locale,
            theme: AppTheme.light(),
          ),
        );
        await tester.pumpAndSettle();
        final label = _l10n(locale).convertRateHistory;
        await expectStateSpokenAfterTaps(
          tester,
          find.text(label),
          collapsed: _collapsed(locale),
          expanded: _expanded(locale),
          said: said,
          settle: () => tester.pump(const Duration(milliseconds: 300)),
          reason: label,
        );
        semantics.dispose();
      }, variant: platforms);
    }
  });

  group("SET-35.2: Web search's fold-out headers are 48 px tall", () {
    for (final locale in [_en, _zh]) {
      testWidgets('at the default text size (${locale.languageCode})', (
        tester,
      ) async {
        final l10n = await pumpWebSearch(tester, locale);
        for (final (label, icon) in [
          (l10n.webSearchApiKeys, AppIcons.apiKey),
          (l10n.webSearchEndpointOverride, AppIcons.externalLink),
        ]) {
          final header = tester.getRect(
            find
                .ancestor(
                  of: find.text(label).first,
                  matching: find.byType(InkWell),
                )
                .first,
          );
          // Before: 40 px (41 in the whole app).
          expect(header.height, 48, reason: label);
          final iconBox = tester.getRect(find.byIcon(icon).first);
          final text = tester.getRect(find.text(label).first);
          expect(
            iconBox.center.dy,
            moreOrLessEquals(header.center.dy, epsilon: 0.5),
            reason: '$label: the row is centred',
          );
          expect(
            text.center.dy,
            moreOrLessEquals(header.center.dy, epsilon: 1),
            reason: '$label: the row is centred',
          );
        }
      });
    }
  });

  // ------------------------------------------------- XC-52.4 + UNC-252

  test('XC-52.4 + UNC-252: the five Chinese button names space the name', () {
    final zh = _l10n(_zh);
    expect(zh.convertCurrencyPin('JPY'), '置顶 JPY');
    expect(zh.convertCurrencyUnpin('EUR'), '取消置顶 EUR');
    expect(zh.modelAutoDetectOne('视觉（图片输入）'), '检测 视觉（图片输入）');
    expect(zh.weatherEditCitiesIn('France'), '编辑 France 的城市');
    expect(zh.moreActionsNamed('Travel planner'), 'Travel planner 的更多操作');
    // English is unchanged.
    final en = _l10n(_en);
    expect(en.convertCurrencyPin('JPY'), 'Pin JPY');
    expect(en.convertCurrencyUnpin('EUR'), 'Unpin EUR');
    expect(en.modelAutoDetectOne('Vision'), 'Detect Vision');
    expect(en.weatherEditCitiesIn('France'), 'Edit cities in France');
    expect(
      en.moreActionsNamed('Travel planner'),
      'More actions for Travel planner',
    );
  });
}

class _OfflineCurrencies extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}
