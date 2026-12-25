import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

final _en = AppLocalizationsEn();

/// Youdao that can't be reached, as when the phone is offline; counts lookups.
class _OfflineYoudao extends YoudaoDictionaryService {
  _OfflineYoudao() : super(Dio());
  int lookups = 0;

  /// While set, a lookup fails only once it completes, as a request on a
  /// phone takes a while to fail.
  Completer<void>? held;

  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async {
    lookups++;
    await held?.future;
    throw ToolServiceFailure(
      DioException(
        requestOptions: RequestOptions(),
        type: DioExceptionType.connectionError,
      ),
    );
  }
}

/// A model whose calls fail as when the phone is offline; counts calls.
class _OfflineLlm implements LlmService {
  int calls = 0;

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    calls++;
    return Stream.error(const SocketException('offline'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Android's status bar and gesture bar.
const _bars = FakeViewPadding(top: 24, bottom: 24);

/// A phone on its side at the default text size.
const _sideways = [Size(568, 320), Size(640, 360)];

/// TOOLS-35 follow-up (owner, 2026-11-11, recommended option): the shared
/// error panel's direct uses. Saved words' card load error fills a card as
/// tall as the page leaves it; on a phone on its side it scrolls to its
/// message and Retry, as Weather's and Lookup's errors do. Explore's sentence
/// error is in the panel's list, which already scrolls.
///
/// In the real app and shell, with the fonts a phone draws with
/// (support/real_fonts.dart).
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  /// The app at [size], showing Lookup; [seed] runs on its database first.
  Future<ProviderContainer> pumpLookup(
    WidgetTester tester, {
    required Size size,
    required List<Override> overrides,
    required Future<void> Function(ProviderContainer c) seed,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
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
      overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
    );
    addTearDown(container.dispose);
    await tester.runAsync(() => seed(container));
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/tools/dictionary');
    await tester.pumpAndSettle();
    return container;
  }

  /// Pumps, letting real async work run, until [finder] shows.
  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(finder, findsWidgets);
  }

  /// Every layout error so far (an overflow among them), as text.
  List<String> errors(WidgetTester tester) {
    final out = <String>[];
    for (Object? e = tester.takeException(); e != null;) {
      out.add('$e');
      e = tester.takeException();
    }
    return out;
  }

  /// [finder] scrolled into view, wholly on screen and taking taps.
  Future<void> expectReachable(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    final rect = tester.getRect(finder);
    final screen = Offset.zero & tester.view.physicalSize;
    expect(
      screen.intersect(rect),
      rect,
      reason: '$finder at $rect is cut off the screen',
    );
    expect(finder.hitTestable(), findsOneWidget);
  }

  /// The word card's load fails: the cache has no entry and Youdao can't be
  /// reached.
  Future<void> savedWord(ProviderContainer c) async {
    await c
        .read(settingsRepoProvider)
        .setBool('dictionary.savedWords.cardView', true);
    await c
        .read(savedWordsRepoProvider)
        .upsert(SavedWord('lantern', 'en2zh', DateTime(2026, 11, 9)));
  }

  /// Saved words opened from Lookup's top bar, once [shown] is on it.
  Future<void> openSaved(
    WidgetTester tester,
    AppLocalizations l10n,
    Finder shown,
  ) async {
    await tester.tap(findTooltip(l10n.dictionarySavedWordsTitle));
    await waitFor(tester, shown);
  }

  /// Taps the card's Retry: the card loads again, and fails again.
  Future<void> retryCard(
    WidgetTester tester,
    _OfflineYoudao youdao,
    AppLocalizations l10n,
  ) async {
    final held = youdao.held = Completer<void>();
    await tester.tap(find.text(l10n.actionRetry));
    await tester.pump();
    expect(youdao.lookups, 2);
    expect(find.text(l10n.actionRetry), findsNothing, reason: 'not loading');
    held.complete();
    await waitFor(tester, find.text(l10n.actionRetry));
  }

  group('TOOLS-35 follow-up: Saved words\' card load error', () {
    // At 568×320 the deck itself has no room: the shell's bottom bar, the
    // search field and the "1 / 1" line leave its card about 6 px, whatever
    // it shows. That is not the panel's; 640×360 is the side-on phone where
    // the card has room for the panel once it scrolls.
    for (final (locale, l10n) in [
      (const Locale('en'), lookupAppLocalizations(const Locale('en'))),
      (const Locale('zh'), lookupAppLocalizations(const Locale('zh'))),
    ]) {
      testWidgets('card view at 640×360 (${locale.languageCode}): message '
          'and Retry reachable, Retry retries', (tester) async {
        final youdao = _OfflineYoudao();
        await pumpLookup(
          tester,
          size: _sideways.last,
          locale: locale,
          overrides: [
            youdaoDictionaryServiceProvider.overrideWithValue(youdao),
          ],
          seed: savedWord,
        );
        await openSaved(tester, l10n, find.text(l10n.actionRetry));
        expect(errors(tester), isEmpty, reason: 'the card overflowed');
        expect(youdao.lookups, 1);
        await expectReachable(tester, find.text(l10n.errorNetwork));
        await expectReachable(tester, find.text(l10n.actionRetry));
        await retryCard(tester, youdao, l10n);
        expect(errors(tester), isEmpty, reason: 'the card overflowed');
      });
    }

    for (final size in _sideways) {
      final at = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets('a word opened from the list at $at: message and Retry '
          'reachable, Retry retries', (tester) async {
        final youdao = _OfflineYoudao();
        await pumpLookup(
          tester,
          size: size,
          overrides: [
            youdaoDictionaryServiceProvider.overrideWithValue(youdao),
          ],
          seed: (c) async {
            await savedWord(c);
            await c
                .read(settingsRepoProvider)
                .setBool('dictionary.savedWords.cardView', false);
          },
        );
        await openSaved(tester, _en, find.text('lantern'));
        await tester.tap(find.text('lantern'));
        await waitFor(tester, find.text(_en.actionRetry));
        expect(errors(tester), isEmpty, reason: 'the word page overflowed');
        await expectReachable(tester, find.text(_en.errorNetwork));
        await expectReachable(tester, find.text(_en.actionRetry));
        await retryCard(tester, youdao, _en);
        expect(errors(tester), isEmpty, reason: 'the word page overflowed');
      });
    }

    testWidgets('where it fits, the error stays centred in the card', (
      tester,
    ) async {
      await pumpLookup(
        tester,
        size: const Size(390, 844),
        overrides: [
          youdaoDictionaryServiceProvider.overrideWithValue(_OfflineYoudao()),
        ],
        seed: savedWord,
      );
      await tester.tap(findTooltip(_en.dictionarySavedWordsTitle));
      await waitFor(tester, find.text(_en.actionRetry));
      final card = tester.getRect(
        find
            .ancestor(
              of: find.text(_en.errorNetwork),
              matching: find.byType(FutureBuilder<YoudaoEntry?>),
            )
            .first,
      );
      final panel = tester.getRect(
        find
            .ancestor(
              of: find.text(_en.errorNetwork),
              matching: find.byType(Column),
            )
            .first,
      );
      expect(panel.center.dy, closeTo(card.center.dy, 1.0));
      expect(panel.center.dx, closeTo(card.center.dx, 1.0));
    });
  });

  group('TOOLS-35 follow-up: Explore\'s sentence error', () {
    for (final size in _sideways) {
      final at = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets('at $at the panel\'s list scrolls to the message and Retry, '
          'Retry retries', (tester) async {
        final llm = _OfflineLlm();
        await pumpLookup(
          tester,
          size: size,
          overrides: [llmServiceProvider.overrideWithValue(llm)],
          seed: (c) =>
              c.read(settingsRepoProvider).setString('dictionary.model', 'p/m'),
        );
        await waitFor(tester, find.text(_en.actionRetry));
        expect(errors(tester), isEmpty, reason: 'Explore overflowed');
        final calls = llm.calls;
        expect(calls, greaterThan(0));
        // The sentence card is in Explore's list, which scrolls: the panel is
        // laid out whole below the fold rather than cut.
        final list = find.ancestor(
          of: find.text(_en.actionRetry),
          matching: find.byType(Scrollable),
        );
        expect(list, findsOneWidget);
        await expectReachable(tester, find.text(_en.errorNetwork));
        await expectReachable(tester, find.text(_en.actionRetry));
        await tester.tap(find.text(_en.actionRetry));
        await waitFor(tester, find.text(_en.actionRetry));
        expect(llm.calls, greaterThan(calls));
        expect(errors(tester), isEmpty, reason: 'Explore overflowed');
      });
    }
  });
}
