import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  test('English exposes only the approved American grades', () {
    expect(kCallVoicesEn.map((v) => v.sid).toSet(), {
      1,
      2,
      3,
      5,
      6,
      9,
      14,
      16,
      18,
    });
    expect(
      kCallVoicesEn.any((v) => v.name == 'Adam'),
      isFalse,
      reason: 'upstream grades Adam F+',
    );
    expect(kCallVoicesEn.singleWhere((v) => v.note != null).name, 'Heart');
    // The British voices (sid 20-27) need the removed British phonemizer.
    for (final sid in [21, 22, 25, 26]) {
      expect(callVoiceBySid(sid), isNull, reason: 'British sid $sid');
    }
  });

  test('Kokoro voice IDs are ordered by grade then speaker ID', () {
    expect(kCallVoicesEn.map((v) => v.sid), [3, 2, 6, 1, 5, 9, 14, 16, 18]);
  });

  /// The x at which the [column]-th piece of TEXT in the [row]-th voice row is
  /// painted, in global coordinates — the position a reader's eye lines up on.
  ///
  /// Measured off the rendered text, not off the widgets that size it, so the
  /// assertion survives any re-implementation of the layout (Expanded, Table,
  /// Wrap) and still fails the moment a column starts drifting with its content.
  double textLeft(WidgetTester tester, int row, int column) {
    final texts = find.descendant(
      of: find.byType(Row).at(row),
      matching: find.byType(RichText),
    );
    return tester.getTopLeft(texts.at(column * 2)).dx;
  }

  /// The rows of [voices], pumped at [width] so column geometry can be read.
  Future<void> pumpRows(
    WidgetTester tester,
    List<CallVoice> voices, {
    double width = 400,
  }) async {
    await tester.binding.setSurfaceSize(Size(width, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nHost(
        Scaffold(
          body: Builder(
            builder: (context) {
              final l10n = AppLocalizations.of(context);
              return Column(
                children: [
                  for (final v in voices) v.row(l10n, const TextStyle()),
                ],
              );
            },
          ),
        ),
        locale: const Locale('en'),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('CallVoice rows put each column at the SAME x across rows', (
    tester,
  ) async {
    // What alignment actually means: the gender word, the flag+region block, the
    // name and the marker each start at ONE x for every voice in the list. The
    // previous version asserted the four `Expanded.flex` CONSTANTS instead — a
    // restatement of the source, which passes after a layout is rewritten to be
    // misaligned (content-sized columns, a Wrap, different gaps) and fails on a
    // harmless re-proportioning that is still perfectly aligned. Measuring
    // geometry tests the property; reading the flex numbers only tests that
    // nobody edited them.
    //
    // Voices whose columns differ in LENGTH, so equal x positions cannot come
    // from equal content: a short female name, a longer male one, and the only
    // voice carrying the recommendation marker.
    final voices = [
      kCallVoicesEn.firstWhere((v) => v.name == 'Puck'),
      kCallVoicesEn.firstWhere((v) => v.name == 'Michael'),
      kCallVoicesEn.firstWhere((v) => v.name == 'Bella'),
    ];
    await pumpRows(tester, voices);

    // Columns 0-2 (gender, region, name) are present on every row; the marker
    // column only renders text when the voice carries one, so it is checked
    // separately below against the row that has it.
    final first = [for (var c = 0; c < 3; c++) textLeft(tester, 0, c)];
    // The columns advance left to right — a layout that collapsed two of them
    // would report the same x twice and sail through a "all rows agree" check.
    for (var c = 1; c < first.length; c++) {
      expect(
        first[c],
        greaterThan(first[c - 1]),
        reason:
            'column $c starts at ${first[c]}, column ${c - 1} at '
            '${first[c - 1]} — the columns are not in reading order',
      );
    }

    for (var row = 1; row < voices.length; row++) {
      for (var c = 0; c < first.length; c++) {
        expect(
          textLeft(tester, row, c),
          moreOrLessEquals(first[c], epsilon: 0.5),
          reason:
              'voice "${voices[row].name}" column $c starts at '
              '${textLeft(tester, row, c)}, but row 0 starts it at ${first[c]}',
        );
      }
    }
    // Growing the sheet must not grow the gender/country gaps.
    await pumpRows(tester, voices, width: 768);
    for (var c = 0; c < first.length; c++) {
      expect(textLeft(tester, 0, c), moreOrLessEquals(first[c], epsilon: 0.5));
    }
    expect(find.text(' · '), findsNWidgets(voices.length * 2));
    for (final voice in voices) {
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              (widget.properties.label?.contains(voice.name) ?? false),
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets(
    'names share remaining space without reserving an empty note column',
    (tester) async {
      final marked = kCallVoicesEn.where((v) => v.note != null).toList();
      expect(
        marked,
        isNotEmpty,
        reason: 'the catalog must mark at least one voice for this to measure',
      );
      final withShortName = [
        kCallVoicesEn.firstWhere((v) => v.name == 'Puck'),
        ...marked,
      ];
      await pumpRows(tester, [
        ...withShortName,
        kCallVoicesEn.firstWhere((v) => v.name == 'Michael'),
      ]);

      // The name column (index 2) is on every row and is the one whose content
      // varies most; if the layout were content-sized, its x would move.
      final nameX = [
        for (var row = 0; row < 3; row++) textLeft(tester, row, 2),
      ];
      for (final x in nameX) {
        expect(
          x,
          moreOrLessEquals(nameX.first, epsilon: 0.5),
          reason: '$nameX',
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('CallVoice row does not overflow at 320/1.5 scale', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 800));

    final voice = kCallVoicesEn.first;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(320, 800),
          textScaler: TextScaler.linear(1.5),
        ),
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                return l10nHost(
                  Builder(
                    builder: (context) => voice.row(
                      AppLocalizations.of(context),
                      const TextStyle(),
                    ),
                  ),
                  locale: const Locale('en'),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  group('the picker renders English voices in the user language', () {
    /// The catalog for [locale], so a label can be asserted without pumping a
    /// screen around it.
    Future<AppLocalizations> l10nFor(String locale) =>
        AppLocalizations.delegate.load(Locale(locale));

    test('the recommendation marker is localized; names are not', () async {
      final zh = await l10nFor('zh');
      final en = await l10nFor('en');

      final heart = kCallVoicesEn.firstWhere((v) => v.name == 'Heart');
      expect(heart.note, CallVoiceNote.recommended);
      expect(heart.noteLabel(en), en.callVoiceNoteBest);
      expect(heart.noteLabel(zh), zh.callVoiceNoteBest);

      // A voice with no marker renders none.
      final aoede = kCallVoicesEn.firstWhere((v) => v.name == 'Aoede');
      expect(aoede.note, isNull);
      expect(aoede.noteLabel(zh), isNull);

      // 'Bella' is the vendor-given name, not copy, in every locale.
      final bella = kCallVoicesEn.firstWhere((v) => v.name == 'Bella');
      expect(bella.nameLabel(zh), 'Bella');
    });

    testWidgets('a Chinese picker row shows no English copy', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final heart = kCallVoicesEn.firstWhere((v) => v.name == 'Heart');
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: Builder(
              builder: (context) =>
                  heart.row(AppLocalizations.of(context), const TextStyle()),
            ),
          ),
          locale: const Locale('zh'),
        ),
      );
      await tester.pumpAndSettle();

      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      expect(find.text(zh.callVoiceGenderFemale), findsOneWidget);
      expect(find.text('Female'), findsNothing);
      final name = find.textContaining('Heart', findRichText: true);
      expect(name, findsOneWidget);
      expect(
        tester.widget<RichText>(name).text.toPlainText(),
        contains(zh.callVoiceNoteBest),
      );
    });
  });
}
