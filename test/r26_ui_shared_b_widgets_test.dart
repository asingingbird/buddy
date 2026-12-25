// The owner's tenth-review UI cards on shared widgets, built with their
// recommended options (owner, 2026-11-11, "the rest just use your
// recommanded options"): XC-50.2 (Search's 0/0), XC-50.4 (a dropdown's value
// stays put when its menu opens), XC-50.7 (dialog edges at large text),
// XC-50.10 (the Thinking panel under Android's non-linear text scaling),
// XC-50.13 (each image's Annotate names it) and XC-50.18 (the API name
// hint's "e.g."). The fonts a phone draws with, Roboto and Noto Sans CJK SC
// (support/real_fonts.dart), so sizes are real.

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/reasoning_block.dart';
import 'package:buddy/ui/widgets/rename_dialog.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// Android 14's non-linear font scaling at 200 % (AOSP
/// FontScaleConverterFactory): 12 sp grows to 24 but 14 sp only to 26.
class _Aosp200 extends TextScaler {
  const _Aosp200();

  static const _from = [8.0, 10, 12, 14, 18, 20, 24, 30, 100];
  static const _to = [16.0, 20, 24, 26, 30, 34, 36, 38, 100];

  @override
  double scale(double fontSize) {
    if (fontSize <= _from.first) return fontSize * _to.first / _from.first;
    for (var i = 1; i < _from.length; i++) {
      if (fontSize <= _from[i]) {
        final t = (fontSize - _from[i - 1]) / (_from[i] - _from[i - 1]);
        return _to[i - 1] + t * (_to[i] - _to[i - 1]);
      }
    }
    return fontSize;
  }

  @override
  // ignore: deprecated_member_use
  double get textScaleFactor => 2;

  @override
  TextScaler clamp({
    double minScaleFactor = 0,
    double maxScaleFactor = double.infinity,
  }) => this;

  @override
  bool operator ==(Object other) => other is _Aosp200;

  @override
  int get hashCode => 200;
}

void main() {
  setUpAll(loadRealFonts);

  void window(WidgetTester tester, Size size, {double scale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  group('XC-50.2: "No matches" gives way to 0/0 where it does not fit', () {
    Future<void> pumpBar(
      WidgetTester tester, {
      required Size size,
      required double scale,
      Locale locale = const Locale('en'),
    }) async {
      window(tester, size, scale: scale);
      final controller = TextEditingController(text: 'zzzz');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        l10nHost(
          // Chat's search bar: 16 px before it, 8 after.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 40, 8, 0),
            child: Align(
              alignment: Alignment.topCenter,
              child: FindBar(
                controller: controller,
                total: 0,
                current: 0,
                onChanged: (_) {},
                onStep: (_) {},
                onClose: () {},
              ),
            ),
          ),
          locale: locale,
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final (locale, size) in const [
      (Locale('en'), Size(320, 640)),
      (Locale('en'), Size(360, 740)),
      (Locale('zh'), Size(320, 640)),
    ]) {
      testWidgets('${locale.languageCode} ${size.width.toInt()} px ×2: 0/0 '
          'shows and the query keeps its room; still read as the words', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pumpBar(tester, size: size, scale: 2, locale: locale);
        final l10n = lookupAppLocalizations(locale);
        expect(find.text(l10n.searchNoMatches), findsNothing);
        expect(find.text('0/0'), findsOneWidget);
        final typed = tester.getRect(find.text('zzzz', findRichText: true));
        final count = tester.getRect(find.text('0/0'));
        expect(
          count.left,
          greaterThanOrEqualTo(typed.right),
          reason: 'the count leaves the typed text whole',
        );
        expect(
          find.bySemanticsLabel(RegExp(RegExp.escape(l10n.searchNoMatches))),
          findsWidgets,
          reason: 'a screen reader still hears the words',
        );
        semantics.dispose();
      });
    }

    testWidgets('a wide window keeps "No matches"', (tester) async {
      await pumpBar(tester, size: const Size(390, 844), scale: 1);
      expect(find.text('No matches'), findsOneWidget);
      expect(find.text('0/0'), findsNothing);
    });
  });

  group('XC-50.4: a dropdown\'s value stays in place when its menu opens', () {
    const languages = ['Auto-detect', 'English', 'Chinese (Simplified)'];

    Future<void> pumpPicker(WidgetTester tester, Widget picker) async {
      window(tester, const Size(390, 844));
      await tester.pumpWidget(
        l10nHost(
          Padding(
            padding: const EdgeInsets.only(top: 80),
            child: Align(alignment: Alignment.topCenter, child: picker),
          ),
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final (what, picker) in [
      (
        'a Translate pill sized to its options',
        MenuPickerField<String>.pill(
          value: 'Auto-detect',
          items: languages,
          itemLabel: (s) => s,
          onChanged: (_) {},
          sizeToOptions: true,
          wrapLabel: true,
        ),
      ),
      (
        'a fixed-width settings pill',
        MenuPickerField<String>.pill(
          value: 'English',
          items: languages,
          itemLabel: (s) => s,
          onChanged: (_) {},
          width: 200,
        ),
      ),
    ]) {
      testWidgets('$what: the value is centred on the pill, where its menu '
          'row draws it', (tester) async {
        await pumpPicker(tester, picker);
        final value = picker.value;
        final pill = tester.getRect(find.byType(InkWell).first);
        final closed = tester.getRect(find.text(value));
        expect(
          closed.center.dx,
          moreOrLessEquals(pill.center.dx, epsilon: 0.5),
          reason: 'centred on the pill',
        );
        await tester.tap(find.text(value));
        await tester.pumpAndSettle();
        final row = tester.getRect(find.text(value).last);
        expect(
          row.center.dx,
          moreOrLessEquals(closed.center.dx, epsilon: 0.5),
          reason: 'the menu draws it where it was',
        );
        for (final label in languages) {
          final paragraph = tester.renderObject<RenderParagraph>(
            find.text(label).last,
          );
          expect(paragraph.size.height, lessThan(30), reason: label);
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the field style\'s menu rows start where its value does', (
      tester,
    ) async {
      await pumpPicker(
        tester,
        SizedBox(
          width: 300,
          child: MenuPickerField<String>.field(
            label: 'Kind',
            value: 'English',
            items: languages,
            itemLabel: (s) => s,
            onChanged: (_) {},
          ),
        ),
      );
      final closed = tester.getRect(find.text('English'));
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      final row = tester.getRect(find.text('English').last);
      expect(row.left, moreOrLessEquals(closed.left, epsilon: 0.5));
    });
  });

  group('XC-50.7: at large text a dialog\'s fields and buttons end at one '
      'edge', () {
    for (final (locale, size, scale, inset) in const [
      (Locale('en'), Size(320, 640), 2.0, 8.0),
      (Locale('zh'), Size(320, 640), 2.0, 8.0),
      (Locale('en'), Size(1000, 420), 2.0, 8.0),
      (Locale('en'), Size(390, 844), 1.0, 24.0),
    ]) {
      testWidgets('Rename, ${locale.languageCode} ${size.width.toInt()}×'
          '${size.height.toInt()} ×$scale: title, field and Save all '
          '${inset.toInt()} px in', (tester) async {
        window(tester, size, scale: scale);
        await tester.pumpWidget(
          l10nHost(
            Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => showRenameDialog(context, current: 'Notes'),
                  child: const Text('open'),
                ),
              ),
            ),
            locale: locale,
            theme: AppTheme.light(),
            scaffold: true,
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        final l10n = lookupAppLocalizations(locale);
        final dialog = tester.getRect(
          find
              .descendant(
                of: find.byType(Dialog),
                matching: find.byType(Material),
              )
              .first,
        );
        final title = tester.getRect(find.text(l10n.actionRename).last);
        final field = tester.getRect(find.byType(TextField));
        final save = tester.getRect(find.byType(FilledButton));
        expect(title.left - dialog.left, moreOrLessEquals(inset, epsilon: .5));
        expect(field.left - dialog.left, moreOrLessEquals(inset, epsilon: .5));
        expect(
          dialog.right - field.right,
          moreOrLessEquals(inset, epsilon: .5),
          reason: 'the field ends where Save does',
        );
        expect(
          dialog.right - save.right,
          moreOrLessEquals(inset, epsilon: .5),
          reason: 'Save ends at the body\'s edge',
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('XC-50.10: the Thinking panel under Android\'s non-linear scaling', () {
    testWidgets('200 %: paragraph, list and quote text are drawn at one size', (
      tester,
    ) async {
      window(tester, const Size(360, 800));
      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const _Aosp200()),
              child: const SingleChildScrollView(
                child: ReasoningBlock(
                  // Chat's Text size 14, the panel's prose two below.
                  fontSize: 12,
                  text: 'Paragraph line.\n\n- List line\n\n> Quote line',
                ),
              ),
            ),
          ),
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      await tester.tap(find.byType(ExpansionTile));
      await tester.pumpAndSettle();
      double drawnHeight(String text) =>
          tester.getRect(find.text(text, findRichText: true)).height;
      final paragraph = drawnHeight('Paragraph line.');
      expect(
        drawnHeight('List line'),
        moreOrLessEquals(paragraph, epsilon: 0.5),
        reason: 'a list grows as its paragraphs do',
      );
      expect(
        drawnHeight('Quote line'),
        moreOrLessEquals(paragraph, epsilon: 0.5),
        reason: 'a quote grows as its paragraphs do',
      );
    });
  });

  group('XC-50.13: each pending image\'s Annotate names it', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('${locale.languageCode}: "Annotate image 2", like its '
          '"Remove image 2"', (tester) async {
        window(tester, const Size(390, 844));
        // The thumbnails read their pictures from this store: none are
        // there, so they stay placeholders.
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            attachmentStoreProvider.overrideWithValue(AttachmentStore(db)),
          ],
        );
        addTearDown(container.dispose);
        addTearDown(() => tester.runAsync(db.close));
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            Row(
              children: [
                for (final n in [1, 2])
                  PendingAttachmentThumb(
                    fileId: 'f$n',
                    number: n,
                    onRemove: () {},
                    onReplace: (_, _) {},
                  ),
              ],
            ),
            locale: locale,
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        final l10n = lookupAppLocalizations(locale);
        final expected = {
          'en': ['Annotate image 1', 'Annotate image 2'],
          'zh': ['标注图片 1', '标注图片 2'],
        }[locale.languageCode]!;
        for (final name in expected) {
          expect(findTooltip(name), findsOneWidget, reason: name);
        }
        expect(findTooltip(l10n.chatAnnotate), findsNothing);
      });
    }
  });

  test('XC-50.18: the English API name hint says "e.g.", as Chinese does', () {
    expect(
      lookupAppLocalizations(const Locale('en')).modelApiNameHint,
      'e.g. gpt-4o, claude-sonnet-5-5',
    );
    expect(
      lookupAppLocalizations(const Locale('zh')).modelApiNameHint,
      '例如：gpt-4o、claude-sonnet-5-5',
    );
  });
}
