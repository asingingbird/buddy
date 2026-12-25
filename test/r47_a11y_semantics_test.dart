// The thirteenth review's screen-reader lines (2026-11-14), read from the
// semantics tree in English and Chinese:
//
// * XC-55 line 1: Lookup's fold cards and Scribe's note cards are fold-out
//   buttons with their state, as the owner's SET-35.1 B made Web search,
//   Convert and Call say it, and their refresh, switch, Rename and Delete stay
//   stops of their own.
// * XC-55 line 3: a saved notice's toast says first the title the
//   notification centre's row reads first; a passing error or warning says
//   its level first.
// * SET-38 line 2: Web search's Endpoint override switch reads its status
//   line, which the engine card's name no longer reads.

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/fold_card.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fold_out_spoken.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

const _en = Locale('en');
const _zh = Locale('zh');

AppLocalizations _l10n(Locale locale) => lookupAppLocalizations(locale);

/// Material's spoken Collapsed / Expanded, as an ExpansionTile says them.
String _collapsed(Locale locale) => locale == _zh ? '已收起' : 'Collapsed';
String _expanded(Locale locale) => locale == _zh ? '已展开' : 'Expanded';

/// Where SET-35.1's spoken state is checked: ExpansionTile's three ways.
const _platforms = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
  TargetPlatform.linux,
});

/// One closed Scribe note, titled "Plain".
class _Scribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'plain',
        input: 'Meeting notes',
        title: 'Plain',
        titleEdited: true,
        expanded: false,
      ),
    ],
  );
}

SemanticsNode _root(WidgetTester tester) =>
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!;

List<SemanticsNode> _all(SemanticsNode node) {
  final out = <SemanticsNode>[node];
  node.visitChildren((c) {
    out.addAll(_all(c));
    return true;
  });
  return out;
}

/// Whether [node] is [ancestor] or under it.
bool _within(SemanticsNode node, SemanticsNode ancestor) {
  for (SemanticsNode? n = node; n != null; n = n.parent) {
    if (identical(n, ancestor)) return true;
  }
  return false;
}

void main() {
  // --------------------------------------------------------- XC-55 line 1
  group('XC-55 line 1: Lookup and Scribe fold-outs say their state', () {
    for (final locale in [_en, _zh]) {
      final tag = locale.languageCode;
      final l10n = _l10n(locale);

      /// Lookup's two cards as the dictionary builds them: Forms & synonyms
      /// with its Ask the model again, Sentence of the day with its refresh
      /// and its switch.
      Future<void> pumpLookupCards(WidgetTester tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nHost(
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FoldCard(
                    title: l10n.dictionaryFormsSynonyms,
                    refresh: FoldCardRefresh(
                      onRefresh: () {},
                      onStop: () {},
                      tooltip: l10n.dictionaryActionAskModelAgain,
                    ),
                    child: const Text('forms'),
                  ),
                  const SizedBox(height: 16),
                  FoldCard(
                    title: l10n.dictionaryDailySentence,
                    refresh: FoldCardRefresh(
                      onRefresh: () {},
                      onStop: () {},
                      tooltip: l10n.dictionaryDailySentenceRefresh,
                    ),
                    trailing: Tooltip(
                      message: l10n.dictionaryDailySentenceToggle,
                      child: AppSwitch(
                        label: l10n.dictionaryDailySentenceToggle,
                        value: true,
                        onChanged: (_) {},
                      ),
                    ),
                    child: const Text('sentence'),
                  ),
                ],
              ),
            ),
            locale: locale,
            theme: AppTheme.light(),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> pumpScribe(WidgetTester tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            scribeControllerProvider.overrideWith(_Scribe.new),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        tester.view.physicalSize = const Size(390, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const ScribeScreen(),
            locale: locale,
            theme: AppTheme.light(),
          ),
        );
        await tester.pumpAndSettle();
      }

      /// [header] is a fold-out button saying [expanded]'s state, named
      /// [name] alone.
      void expectFoldOut(
        WidgetTester tester,
        Finder header, {
        required bool expanded,
        required String name,
        required String reason,
      }) {
        expect(
          tester.getSemantics(header),
          isSemantics(
            isButton: true,
            hasExpandedState: true,
            isExpanded: expanded,
            hasTapAction: true,
            label: name,
            hint: expanded ? _expanded(locale) : _collapsed(locale),
          ),
          reason: reason,
        );
      }

      testWidgets("Lookup's fold cards are fold-out buttons ($tag)", (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pumpLookupCards(tester);
        for (final title in [
          l10n.dictionaryFormsSynonyms,
          l10n.dictionaryDailySentence,
        ]) {
          final header = find.text(title);
          // Before: no button, no expanded state, no hint, closed or open.
          expectFoldOut(
            tester,
            header,
            expanded: false,
            name: title,
            reason: '$title, closed',
          );
          await tester.tap(header);
          await tester.pumpAndSettle();
          expectFoldOut(
            tester,
            header,
            expanded: true,
            name: title,
            reason: '$title, open',
          );
        }
        // The refreshes and the switch stay buttons of their own, outside
        // the header's name.
        for (final tip in [
          l10n.dictionaryActionAskModelAgain,
          l10n.dictionaryDailySentenceRefresh,
        ]) {
          expect(
            tester.getSemantics(findTooltip(tip)),
            isSemantics(isButton: true, hasTapAction: true, tooltip: tip),
            reason: tip,
          );
        }
        final toggle = tester.getSemantics(find.byType(AppSwitch));
        expect(
          toggle,
          isSemantics(
            label: l10n.dictionaryDailySentenceToggle,
            hasToggledState: true,
            isToggled: true,
            hasTapAction: true,
          ),
          reason: 'the switch',
        );
        expect(
          identical(
            toggle,
            tester.getSemantics(find.text(l10n.dictionaryDailySentence)),
          ),
          isFalse,
          reason: "the switch is not the header's node",
        );
        semantics.dispose();
      });

      testWidgets("Scribe's note cards are fold-out buttons ($tag)", (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pumpScribe(tester);
        final header = find.text('Plain');
        expectFoldOut(
          tester,
          header,
          expanded: false,
          name: 'Plain',
          reason: 'closed',
        );
        await tester.tap(header);
        await tester.pumpAndSettle();
        expectFoldOut(
          tester,
          header,
          expanded: true,
          name: 'Plain',
          reason: 'open',
        );
        // Rename and Delete stay buttons of their own.
        final headerNode = tester.getSemantics(header);
        for (final tip in [
          l10n.historyRenameNamed('Plain'),
          l10n.historyDeleteNamed('Plain'),
        ]) {
          final node = tester.getSemantics(findTooltip(tip).first);
          expect(
            node,
            isSemantics(isButton: true, hasTapAction: true, tooltip: tip),
            reason: tip,
          );
          expect(identical(node, headerNode), isFalse, reason: tip);
        }
        semantics.dispose();
      });

      testWidgets("Lookup's fold cards speak the new state after a tap "
          '($tag)', (tester) async {
        final semantics = tester.ensureSemantics();
        final said = recordAnnouncements(tester);
        await pumpLookupCards(tester);
        for (final title in [
          l10n.dictionaryFormsSynonyms,
          l10n.dictionaryDailySentence,
        ]) {
          await expectStateSpokenAfterTaps(
            tester,
            find.text(title),
            collapsed: _collapsed(locale),
            expanded: _expanded(locale),
            said: said,
            settle: tester.pumpAndSettle,
            reason: title,
          );
        }
        semantics.dispose();
      }, variant: _platforms);

      testWidgets("Scribe's note cards speak the new state after a tap "
          '($tag)', (tester) async {
        final semantics = tester.ensureSemantics();
        final said = recordAnnouncements(tester);
        await pumpScribe(tester);
        await expectStateSpokenAfterTaps(
          tester,
          find.text('Plain'),
          collapsed: _collapsed(locale),
          expanded: _expanded(locale),
          said: said,
          settle: tester.pumpAndSettle,
          reason: 'Plain',
        );
        semantics.dispose();
      }, variant: _platforms);
    }
  });

  // --------------------------------------------------------- XC-55 line 3
  group("XC-55 line 3: a toast says the centre's title first", () {
    for (final locale in [_en, _zh]) {
      final tag = locale.languageCode;
      final l10n = _l10n(locale);
      const message = 'Could not save.';

      Future<ProviderContainer> pumpHost(WidgetTester tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            appLocalizationsProvider.overrideWithValue(l10n),
          ],
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          container.dispose();
          await tester.runAsync(db.close);
        });
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const SizedBox.expand(),
            locale: locale,
            theme: AppTheme.light(),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        return container;
      }

      /// The one live region's label once [push] has shown its toast.
      Future<String> spoken(
        WidgetTester tester,
        ProviderContainer container,
        void Function(NotificationService notices) push,
      ) async {
        push(container.read(notificationServiceProvider.notifier));
        await tester.runAsync(() => pumpEventQueue(times: 20));
        await tester.pumpAndSettle();
        final live = _all(
          _root(tester),
        ).where((n) => n.getSemanticsData().flagsCollection.isLiveRegion);
        expect(live, hasLength(1), reason: 'one toast');
        final label = live.single.getSemanticsData().label;
        // The message is read once, from the live region.
        expect(
          _all(_root(tester)).where(
            (n) =>
                !identical(n, live.single) &&
                n.getSemanticsData().label.contains(message),
          ),
          isEmpty,
          reason: 'the message is read once',
        );
        container.read(notificationServiceProvider.notifier).hideToast();
        await tester.pumpAndSettle();
        return label;
      }

      // Before: the message alone, whatever the notice.
      for (final (level, word) in [
        (NotificationLevel.error, l10n.notificationsLevelError),
        (NotificationLevel.warning, l10n.notificationsLevelWarning),
        (NotificationLevel.info, l10n.notificationsLevelInfo),
      ]) {
        testWidgets('a saved ${level.name} toast says "$word" first ($tag)', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          final container = await pumpHost(tester);
          expect(
            await spoken(
              tester,
              container,
              (notices) => notices.push(message, level: level),
            ),
            '$word\n$message',
          );
          semantics.dispose();
        });
      }

      testWidgets('a missing voice-input model\'s toast says the centre\'s '
          'title first ($tag)', (tester) async {
        final semantics = tester.ensureSemantics();
        final container = await pumpHost(tester);
        final title = l10n.settingsVoiceVoiceInput;
        expect(
          await spoken(
            tester,
            container,
            (notices) => notices.missingSpeechInput(message),
          ),
          '$title\n$message',
          reason: 'the toast',
        );
        // The centre's row reads the same title first.
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const NotificationsScreen(),
            locale: locale,
            theme: AppTheme.light(),
          ),
        );
        await tester.pumpAndSettle();
        final row = find.text(title);
        expect(row, findsOneWidget, reason: "the centre's row title");
        expect(
          tester.getSemantics(row).getSemanticsData().label,
          startsWith('$title\n'),
          reason: "the centre's row reads its title first",
        );
        semantics.dispose();
      });

      testWidgets('a passing toast says an error\'s or a warning\'s level '
          'first, an info its message alone ($tag)', (tester) async {
        final semantics = tester.ensureSemantics();
        final container = await pumpHost(tester);
        for (final (level, word) in [
          (NotificationLevel.error, l10n.notificationsLevelError),
          (NotificationLevel.warning, l10n.notificationsLevelWarning),
        ]) {
          expect(
            await spoken(
              tester,
              container,
              (notices) => notices.flash(message, level: level),
            ),
            '$word\n$message',
            reason: 'a passing ${level.name}',
          );
        }
        expect(
          await spoken(tester, container, (notices) => notices.flash(message)),
          message,
          reason: 'a passing info notice',
        );
        expect(
          await spoken(
            tester,
            container,
            (notices) => notices.flashUndo(message, onUndo: () {}),
          ),
          message,
          reason: 'an Undo',
        );
        semantics.dispose();
      });
    }
  });

  // --------------------------------------------------------- SET-38 line 2
  group("SET-38 line 2: Endpoint override's switch reads its status", () {
    for (final locale in [_en, _zh]) {
      final tag = locale.languageCode;
      final l10n = _l10n(locale);

      testWidgets('the switch and its status are one node ($tag)', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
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
          () =>
              c.read(searchConfigRepoProvider).setKeys('tavily', ['k1', 'k2']),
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
        final card = find.byKey(const ValueKey('engine-tavily'));
        await tester.tap(
          find.descendant(
            of: card,
            matching: find.text(l10n.webSearchEndpointOverride),
          ),
        );
        await tester.pumpAndSettle();
        final toggle = find.descendant(
          of: card,
          matching: find.byWidgetPredicate(
            (w) => w is AppSwitch && w.label == l10n.webSearchCustomEndpoint,
          ),
        );
        final status = find.descendant(
          of: card,
          matching: find.text(l10n.webSearchOfficialEndpoint),
        );
        expect(toggle, findsOneWidget);
        expect(status, findsOneWidget);
        final node = tester.getSemantics(toggle);
        // Before: "Using your custom endpoint" alone; the status was read
        // in the engine card's name.
        expect(
          node,
          isSemantics(
            label:
                '${l10n.webSearchCustomEndpoint}\n'
                '${l10n.webSearchOfficialEndpoint}',
            hasToggledState: true,
            isToggled: false,
            hasEnabledState: true,
            isEnabled: true,
            hasTapAction: true,
          ),
          reason: 'the switch with its status',
        );
        expect(
          identical(tester.getSemantics(status), node),
          isTrue,
          reason: "the status is the switch's node",
        );
        final name = tester.getSemantics(
          find.descendant(of: card, matching: find.text('Tavily')),
        );
        expect(
          name.getSemanticsData().label,
          isNot(contains(l10n.webSearchOfficialEndpoint)),
          reason: "the engine card's name",
        );
        // The URL field stays a node of its own beside the switch.
        final field = tester.getSemantics(
          find.descendant(of: card, matching: find.byType(TextField)),
        );
        expect(_within(field, node), isFalse, reason: 'the URL field');
        expect(_within(node, field), isFalse, reason: 'the URL field');
        // With a custom endpoint in use, the status repeats the switch's
        // name: said once.
        await tester.enterText(
          find.descendant(of: card, matching: find.byType(TextField)),
          'https://search.example.com',
        );
        await tester.runAsync(() async {
          await tester.tap(toggle);
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(toggle),
          isSemantics(
            label: l10n.webSearchCustomEndpoint,
            hasToggledState: true,
            isToggled: true,
            hasTapAction: true,
          ),
          reason: 'a custom endpoint in use',
        );
        semantics.dispose();
      });
    }
  });
}
