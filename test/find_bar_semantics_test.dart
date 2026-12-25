import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter/semantics.dart' show Assertiveness, SemanticsData;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

/// A search over [total] matches that steps as a list's search does,
/// wrapping round at either end.
class _Search extends StatefulWidget {
  const _Search({required this.query, required this.total});
  final TextEditingController query;
  final int total;

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> {
  var _current = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        FindBar(
          controller: widget.query,
          total: widget.total,
          current: _current,
          onChanged: (_) {},
          onStep: (by) =>
              setState(() => _current = (_current + by) % widget.total),
          onClose: () {},
        ),
        const Spacer(),
        ElevatedButton(onPressed: () {}, child: const Text('Send')),
      ],
    ),
  );
}

/// XC-45 line 29 (Android 15 emulator, TalkBack 15, the Workshop's
/// Search): a double-tap on Next or Previous match moved the match and said
/// nothing, and the count ("2/2"), the field's suffix, was a stop of its own
/// that TalkBack read after Send. Now the field reads the count with itself
/// ("apple. Edit box. 2 of 5"), and each step, by the arrows or by Enter and
/// Shift+Enter, says the match it moved to. The bar is shared by Chat,
/// Draw, Call, the Workshop and the code panel.
///
/// The count is the field's label, not its hint, which Flutter's desktop
/// bridges drop (REG-247 line 28: Narrator, Orca and VoiceOver on a Mac got
/// no count). A step is an announcement only where the platform supports
/// one; on Android, which deprecates them (XC-50 line 20), the bar's live
/// region says it.
void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final code = locale.languageCode;

    Future<TextEditingController> pump(WidgetTester tester, int total) async {
      final query = TextEditingController(text: 'apple');
      addTearDown(query.dispose);
      await tester.pumpWidget(
        l10nHost(
          _Search(query: query, total: total),
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      return query;
    }

    testWidgets('the count is read with the search field, not as a stop of '
        'its own ($code)', (tester) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, 5);
      final stops = semanticsStops(tester)
          .map((node) => node.getSemanticsData())
          .where(
            (d) =>
                d.label.isNotEmpty ||
                d.value.isNotEmpty ||
                d.tooltip.isNotEmpty ||
                d.hint.isNotEmpty,
          )
          .toList();
      expect(
        stops.where((d) => d.label == '1/5' || d.value == '1/5'),
        isEmpty,
        reason: 'no stop of its own for the count',
      );
      final field = stops.singleWhere((d) => d.flagsCollection.isTextField);
      expect(field.value, 'apple');
      expect(field.label, l10n.searchMatchPosition(1, 5));
      expect(field.hint, isEmpty, reason: 'a hint is lost on the desktop');
      // Still shown beside the query.
      expect(find.text('1/5'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('where announcements are supported (iOS, the desktop), each '
        'step announces the match it moved to ($code)', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(supportsAnnounce: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final semantics = tester.ensureSemantics();
      await pump(tester, 5);
      tester.takeAnnouncements();
      Future<String> said(Future<void> Function() step) async {
        await step();
        await tester.pumpAndSettle();
        final announced = tester.takeAnnouncements();
        expect(announced, hasLength(1));
        expect(announced.single.assertiveness, Assertiveness.polite);
        return announced.single.message;
      }

      expect(
        await said(() => tester.tap(findTooltip(l10n.searchNextMatch))),
        l10n.searchMatchPosition(2, 5),
      );
      expect(
        await said(() => tester.tap(findTooltip(l10n.searchNextMatch))),
        l10n.searchMatchPosition(3, 5),
      );
      expect(
        await said(() => tester.tap(findTooltip(l10n.searchPreviousMatch))),
        l10n.searchMatchPosition(2, 5),
      );
      expect(
        await said(
          () => tester.testTextInput.receiveAction(TextInputAction.search),
        ),
        l10n.searchMatchPosition(3, 5),
      );
      expect(
        await said(() async {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        }),
        l10n.searchMatchPosition(2, 5),
      );
      // The field reads the new count too.
      final field = semanticsStops(tester)
          .map((node) => node.getSemanticsData())
          .singleWhere((d) => d.flagsCollection.isTextField);
      expect(field.label, l10n.searchMatchPosition(2, 5));
      semantics.dispose();
    });

    // Android sets no-announce; TalkBack speaks a live region whose label
    // changes from one tree update to the next.
    Future<void> withoutAnnouncements(WidgetTester tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
    }

    /// After [step], the frames TalkBack gets: the live region quiet, then
    /// saying the new match, with no announcement; returns what it says.
    Future<String> regionSays(
      WidgetTester tester,
      Future<void> Function() step,
    ) async {
      List<SemanticsData> saying() => semanticsStops(tester)
          .map((node) => node.getSemanticsData())
          .where((d) => d.flagsCollection.isLiveRegion && d.label.isNotEmpty)
          .toList();
      await step();
      await tester.pump();
      expect(saying(), isEmpty, reason: 'quiet for the frame of the step');
      await tester.pump();
      expect(
        tester.takeAnnouncements().map((a) => a.message),
        isEmpty,
        reason: 'no announcement where the platform discourages them',
      );
      final region = saying().single;
      expect(
        region.flagsCollection.isAccessibilityFocusBlocked,
        isTrue,
        reason: 'not a stop of its own',
      );
      await tester.pumpAndSettle();
      expect(tester.takeAnnouncements(), isEmpty);
      return region.label;
    }

    testWidgets('on Android, each step is said by a live region, not an '
        'announcement ($code)', (tester) async {
      await withoutAnnouncements(tester);
      final semantics = tester.ensureSemantics();
      await pump(tester, 5);
      expect(tester.takeAnnouncements(), isEmpty);
      expect(
        semanticsStops(
          tester,
        ).where((node) => node.getSemanticsData().flagsCollection.isLiveRegion),
        isEmpty,
        reason: 'nothing to say before a step',
      );

      expect(
        await regionSays(
          tester,
          () => tester.tap(findTooltip(l10n.searchNextMatch)),
        ),
        l10n.searchMatchPosition(2, 5),
      );
      expect(
        await regionSays(
          tester,
          () => tester.tap(findTooltip(l10n.searchPreviousMatch)),
        ),
        l10n.searchMatchPosition(1, 5),
      );
      expect(
        await regionSays(
          tester,
          () => tester.testTextInput.receiveAction(TextInputAction.search),
        ),
        l10n.searchMatchPosition(2, 5),
      );
      expect(
        await regionSays(tester, () async {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        }),
        l10n.searchMatchPosition(1, 5),
      );
      final field = semanticsStops(tester)
          .map((node) => node.getSemanticsData())
          .singleWhere((d) => d.flagsCollection.isTextField);
      expect(field.label, l10n.searchMatchPosition(1, 5));
      semantics.dispose();
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('on Android, a step to the same match is said again ($code)', (
      tester,
    ) async {
      await withoutAnnouncements(tester);
      final semantics = tester.ensureSemantics();
      await pump(tester, 1);
      for (var i = 0; i < 2; i++) {
        expect(
          await regionSays(
            tester,
            () => tester.tap(findTooltip(l10n.searchNextMatch)),
          ),
          l10n.searchMatchPosition(1, 1),
        );
      }
      semantics.dispose();
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }
}
