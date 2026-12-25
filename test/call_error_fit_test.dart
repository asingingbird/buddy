import 'dart:math' as math;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/linked_text.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/semantics_stops.dart';

const _latest = 'Lovely! What did you like most there?';
const _error = 'Something went wrong. Check your connection and try again.';

/// A call ending in a tutor line, with an error showing; it starts nothing.
class _Call extends CallController {
  @override
  CallState build() => const CallState(
    turns: [
      CallTurn(
        id: 'a1',
        role: Role.assistant,
        text: 'Hi! What would you like to talk about today?',
      ),
      CallTurn(id: 'u1', role: Role.user, text: 'My trip to the museum.'),
      CallTurn(id: 'a2', role: Role.assistant, text: _latest),
    ],
    error: _error,
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}

/// An idle call that couldn't start: no reply model, said in [lang].
class _NoModelCall extends CallController {
  _NoModelCall(this.lang);

  final String lang;

  @override
  CallState build() => CallState(
    error: lookupAppLocalizations(Locale(lang)).callErrorNoReplyModel,
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}

/// An idle call that couldn't start: no voice-input model, said in [lang]
/// (CALL-52 line 2), its phrase “Download a free on-device model” linked.
class _NoVoiceCall extends CallController {
  _NoVoiceCall(this.lang);

  final String lang;

  @override
  CallState build() => CallState(
    error: lookupAppLocalizations(Locale(lang)).voiceNoInputModelRemedy,
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}

final _circle = find.byWidgetPredicate(
  (widget) => widget.runtimeType.toString() == '_PhaseIndicator',
);

/// UNC-172 (owner, 2026-11-11, B): Call's error took half the body's free
/// height, uncounted by the body's fit, so in the shortest windows the latest
/// line fell out of view and the circle beside it was drawn under 48 px. The
/// fit now counts the error: it takes its own height, but never so much that
/// the strip falls under one line or the beside circle under 48 px; the rest
/// of a long error scrolls in its row.
///
/// Its own file: the error's and the turns' heights depend on the font, so
/// this file draws the app's text in the fonts a phone does
/// (support/real_fonts.dart).
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(loadRealFonts);

  Future<void> pumpCall(
    WidgetTester tester, {
    required Size size,
    required FakeViewPadding insets,
    required double scale,
    CallController Function() call = _Call.new,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = insets;
    tester.view.viewPadding = insets;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [const Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(call),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/call');
    await tester.pumpAndSettle();
  }

  /// The transcript's viewport: the strip of the conversation that shows.
  Rect viewport(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byType(FollowingListView<CallTurn>),
          matching: find.byType(Scrollable),
        )
        .first,
  );

  /// The glyph boxes of the last line of [text] on screen.
  List<Rect> lastLine(WidgetTester tester, String text) {
    RenderEditable? editable;
    void visit(RenderObject o) {
      if (o is RenderEditable) {
        editable ??= o;
        return;
      }
      o.visitChildren(visit);
    }

    visit(tester.renderObject(find.text(text)));
    final lines = <double, List<Rect>>{};
    for (final box in editable!.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: text.length),
    )) {
      final rect = MatrixUtils.transformRect(
        editable!.getTransformTo(null),
        box.toRect(),
      );
      lines.putIfAbsent(rect.top.roundToDouble(), () => []).add(rect);
    }
    return lines[lines.keys.reduce((a, b) => a > b ? a : b)]!;
  }

  for (final (name, size, insets, scale, wholeError) in const [
    (
      '568×320 on its side under a 24 px status bar',
      Size(568, 320),
      FakeViewPadding(top: 24),
      1.0,
      true,
    ),
    (
      '568×320 on its side under a 24 px status bar',
      Size(568, 320),
      FakeViewPadding(top: 24),
      2.0,
      false,
    ),
    (
      'a 360×300 split under a 35 px status bar',
      Size(360, 300),
      FakeViewPadding(top: 35),
      1.0,
      false,
    ),
    (
      'a 360×300 split under a 35 px status bar',
      Size(360, 300),
      FakeViewPadding(top: 35),
      2.0,
      false,
    ),
    (
      'a 390×844 phone',
      Size(390, 844),
      FakeViewPadding(top: 24, bottom: 24),
      2.0,
      true,
    ),
  ]) {
    testWidgets('UNC-172: in $name at ×${scale.toInt()} with an error '
        'showing, the latest line shows whole, the circle is at least '
        '48 px and the error ${wholeError ? 'shows whole' : 'scrolls in the '
                  'rest'}', (tester) async {
      await pumpCall(tester, size: size, insets: insets, scale: scale);
      expect(tester.takeException(), isNull);
      final transcript = viewport(tester);
      final line = lastLine(tester, _latest);
      expect(
        line.every(
          (glyph) =>
              glyph.top >= transcript.top - 0.01 &&
              glyph.bottom <= transcript.bottom + 0.01,
        ),
        isTrue,
        reason:
            'the last line of the latest words shows whole in the '
            'transcript $transcript: $line',
      );
      final disc = tester.getRect(_circle);
      final beside = disc.left >= transcript.right;
      // A line of a tutor turn: bodyLarge's 16 px at 1.5, scaled.
      final lineHeight = 1.5 * 16 * scale;
      if (beside) {
        expect(disc.height, greaterThanOrEqualTo(48 - 0.01));
        expect(
          transcript.height,
          greaterThanOrEqualTo(math.max(lineHeight, 48) - 0.01),
        );
      } else {
        expect(disc.size, const Size.square(72));
        expect(transcript.height, greaterThanOrEqualTo(lineHeight - 0.01));
      }
      // The error under the strip, its first line in view; whole, or the
      // strip at the least it may be with the rest a scroll in its row.
      final errorText = tester.getRect(find.text(_error));
      final errorRow = tester.getRect(
        find
            .ancestor(
              of: find.text(_error),
              matching: find.byType(SingleChildScrollView),
            )
            .first,
      );
      expect(errorRow.top, greaterThanOrEqualTo(transcript.bottom - 0.01));
      expect(errorText.top, moreOrLessEquals(errorRow.top, epsilon: 0.01));
      final whole = errorText.bottom <= errorRow.bottom + 0.01;
      expect(whole, wholeError);
      if (!whole) {
        expect(
          transcript.height,
          moreOrLessEquals(
            beside ? math.max(lineHeight, 48) : lineHeight,
            epsilon: 0.01,
          ),
          reason: 'the error is cut while the strip has room to spare',
        );
      }
      // Nothing of the body overlaps: the controls under the error.
      final end = tester.getRect(
        find
            .ancestor(
              of: find.byIcon(Icons.call_end),
              matching: find.byType(InkWell),
            )
            .first,
      );
      expect(end.top, greaterThanOrEqualTo(errorRow.bottom - 0.01));
    });
  }

  // Its Options → Models drawn semibold as a link, kept whole on a line
  // where it fits, and its lines balanced (owner, 2026-11-24): counted as
  // drawn, at every width the error shows whole, its row no taller than it.
  // In Chinese its lines mix fonts, whose lines are of different heights.
  // The no voice-input error's phrase too, kept whole the same way
  // (owner, 2026-11-29, REMEDY-ONE-LINE B).
  for (final (name, call) in [
    ('Options → Models', _NoModelCall.new),
    ('Download a free on-device model', _NoVoiceCall.new),
  ]) {
    for (final lang in ['en', 'zh']) {
      testWidgets('an error naming $name is counted as its link draws it: '
          'whole, at every width ($lang)', (tester) async {
        await pumpCall(
          tester,
          size: const Size(320, 700),
          insets: FakeViewPadding.zero,
          scale: 1,
          call: () => call(lang),
        );
        final link = find.byType(LinkedText);
        for (var width = 320.0; width <= 720; width += 1) {
          tester.view.physicalSize = Size(width, 700);
          await tester.pumpAndSettle();
          final row = find
              .ancestor(of: link, matching: find.byType(SingleChildScrollView))
              .first;
          final scroll = tester.state<ScrollableState>(
            find.descendant(of: row, matching: find.byType(Scrollable)).first,
          );
          expect(scroll.position.maxScrollExtent, 0, reason: 'at $width px');
          final text = tester.getRect(
            find.descendant(of: link, matching: find.byType(RichText)),
          );
          // The text's height, and the 8 px under it.
          expect(
            tester.getRect(row).height,
            moreOrLessEquals(text.height + 8, epsilon: 0.01),
            reason: 'at $width px',
          );
        }
      });
    }
  }

  // REMEDY-ONE-LINE B (owner, 2026-11-29): the phrase moves whole to the
  // next line where it would otherwise wrap, as a Settings path does, and
  // the balanced lines (CALL-52 line 3) are never so narrow they split it.
  // Before: "Download a free / on-device model" at 320 px, its stop one
  // line of it.
  for (final width in [320.0, 390.0, 411.0]) {
    for (final lang in ['en', 'zh']) {
      testWidgets('REMEDY-ONE-LINE B: at ${width.toInt()} px ($lang) the no '
          'voice-input error keeps its phrase whole on one line, all of it in '
          'its stop', (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpCall(
          tester,
          size: Size(width, 700),
          insets: FakeViewPadding.zero,
          scale: 1,
          call: () => _NoVoiceCall(lang),
        );
        final l = lookupAppLocalizations(Locale(lang));
        final phrase = l.notificationsLinkDownloadModel;
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byType(LinkedText),
            matching: find.byType(RichText),
          ),
        );
        final drawn = paragraph.text.toPlainText(includeSemanticsLabels: false);
        final joined = phrase.runes
            .map((c) => c == 0x20 ? '\u00a0' : String.fromCharCode(c))
            .join('\u2060');
        final shown = drawn.contains(joined) ? joined : phrase;
        final start = drawn.indexOf(shown);
        expect(start, greaterThanOrEqualTo(0), reason: drawn);
        // On one line: laid out as the paragraph is, the phrase ends on the
        // line it starts on.
        final painter = TextPainter(
          text: paragraph.text,
          textDirection: paragraph.textDirection,
          textScaler: paragraph.textScaler,
          locale: paragraph.locale,
        )..layout(maxWidth: paragraph.constraints.maxWidth);
        final line = painter.getLineBoundary(TextPosition(offset: start));
        painter.dispose();
        expect(
          start + shown.length,
          lessThanOrEqualTo(line.end),
          reason: 'the phrase on one line: $drawn',
        );
        // Named in the app's language, whatever the error's.
        final ui = AppLocalizations.of(tester.element(find.byType(LinkedText)));
        final stop = semanticsStops(tester).singleWhere(
          (n) =>
              n.label ==
              ui.notificationsLinkSemantics(phrase, ui.settingsProviders),
        );
        var rect = stop.rect;
        for (SemanticsNode? at = stop; at != null; at = at.parent) {
          if (at.transform case final transform?) {
            rect = MatrixUtils.transformRect(transform, rect);
          }
        }
        // Every letter of it in its stop.
        for (var i = start; i < start + shown.length; i++) {
          if (drawn[i] == '\u2060') continue;
          final box = paragraph
              .getBoxesForSelection(
                TextSelection(baseOffset: i, extentOffset: i + 1),
              )
              .first
              .toRect();
          final centre = paragraph.localToGlobal(box.center);
          expect(rect.contains(centre), isTrue, reason: '"${drawn[i]}" $rect');
        }
        semantics.dispose();
      });
    }
  }
}
