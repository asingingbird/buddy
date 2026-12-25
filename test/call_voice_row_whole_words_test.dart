import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// A call whose state the test sets; it starts nothing.
class _Call extends CallController {
  @override
  CallState build() => const CallState();

  @override
  Future<void> start({String language = 'en'}) async {}
}

class _TextSize extends UiTextSizeNotifier {
  _TextSize(this.size);
  final double size;

  @override
  double build() => size;
}

/// CALL-59.1 A (owner, 2026-11-30): Call's Options › Voice draws a voice's
/// name and its note as one label by XC-45.12's rule. They wrap between
/// words, and where one word is wider than the column (“Recommended” at
/// Text size 20 with the system's text at ×2 in a computer window, where it
/// read “Heart ·” / “Recom” / “mended”) the whole label is drawn at the
/// size that word needs, never split inside it; at every smaller size the
/// label is drawn at its own size.
///
/// Its own file: the widths are the fonts a Linux window draws with, Roboto
/// and Noto Sans CJK SC (support/real_fonts.dart) and the bundled Twemoji
/// flags, which stay loaded for every test here.
void main() {
  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
    final flags = FontLoader('TwemojiFlags')
      ..addFont(
        Future.value(
          ByteData.sublistView(
            File('assets/fonts/TwemojiMozilla.ttf').readAsBytesSync(),
          ),
        ),
      );
    await flags.load();
  });

  for (final (scale, textSize, locale, smaller) in const [
    (2.0, 20.0, Locale('en'), true),
    (1.5, 20.0, Locale('en'), false),
    (2.0, 14.0, Locale('en'), false),
    (1.0, 20.0, Locale('en'), false),
    (1.0, 14.0, Locale('en'), false),
    (2.0, 20.0, Locale('zh'), false),
  ]) {
    testWidgets('in a 1280×800 window at Text size ${textSize.toInt()} and '
        'the system\'s text ×$scale the Voice tab splits no word of the '
        'recommended voice\'s label'
        '${smaller ? ', drawn smaller' : ', drawn at its own size'} '
        '(${locale.languageCode})', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            callProvider.overrideWith(_Call.new),
            speechServiceProvider.overrideWithValue(IdleCallSpeech()),
            uiTextSizeProvider.overrideWith(() => _TextSize(textSize)),
          ],
        );
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const CallScreen(),
            locale: locale,
            // Buddy's Text size, as the app's theme takes it.
            theme: AppTheme.light(themeSize: textSize),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(() => pumpEventQueue(times: 30));
        await tester.pump();
        final l10n = AppLocalizations.of(
          tester.element(find.byType(CallScreen)),
        );

        // Options › Voice.
        await tester.tap(find.byIcon(Icons.tune));
        await tester.runAsync(() => pumpEventQueue(times: 30));
        await tester.pumpAndSettle();
        DefaultTabController.of(
          tester.element(find.byType(TabBarView)),
        ).animateTo(2);
        await tester.pumpAndSettle();
        await tester.runAsync(() => pumpEventQueue(times: 30));
        await tester.pumpAndSettle();

        final label = 'Heart · ${l10n.callVoiceNoteBest}';
        final text = find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == label,
        );
        expect(text, findsOneWidget);
        final p = tester.renderObject<RenderParagraph>(text);
        // A line that starts between two letters splits a word.
        double top(int i) => p
            .getBoxesForSelection(
              TextSelection(baseOffset: i, extentOffset: i + 1),
            )
            .first
            .top;
        final letter = RegExp('[A-Za-z]');
        for (var i = 1; i < label.length; i++) {
          if (!letter.hasMatch(label[i - 1]) || !letter.hasMatch(label[i])) {
            continue;
          }
          expect(
            top(i),
            moreOrLessEquals(top(i - 1), epsilon: 0.5),
            reason:
                '“$label” breaks between “${label[i - 1]}” and '
                '“${label[i]}”',
          );
        }

        // Drawn inside the name's column: smaller only where a word can't
        // fit it.
        final drawn = MatrixUtils.transformRect(
          p.getTransformTo(null),
          Offset.zero & p.size,
        );
        final column = tester.getRect(
          find.ancestor(of: text, matching: find.byType(Expanded)).first,
        );
        expect(drawn.left, moreOrLessEquals(column.left, epsilon: 0.5));
        expect(drawn.right, lessThanOrEqualTo(column.right + 0.5));
        if (smaller) {
          expect(
            drawn.width,
            lessThan(p.size.width * 0.75),
            reason: 'the label drawn at the size “Recommended” needs',
          );
        } else {
          expect(
            drawn.width,
            moreOrLessEquals(p.size.width, epsilon: 0.01),
            reason: 'drawn at its own size',
          );
        }
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        await tester.runAsync(db.close);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
