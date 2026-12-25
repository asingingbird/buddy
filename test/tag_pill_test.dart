import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/tag_content_palette.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/model_tags_dialog.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// SET-47 line 5 (owner, 2026-11-24, A): a tag's name shows whole in Manage
/// tags, a model's Tags dialog and on a model's row: wider than its room it
/// wraps between words at its full size and the pill grows taller, by the
/// rule for text wider than its room (XC-45.12), as Weather's chips. The
/// chips drew it on one line and faded the end ("…and writin").
const _medium = 'Long-context research and writing';
const _long = 'Long-form academic writing and literature reviews';
const _zh = '适合长篇学术写作、文献综述与长篇报告的大模型';

/// The pill's text as drawn, checked against a painter laid out the same
/// way at the paragraph's width: every line is drawn inside the pill, and a
/// line breaks only between words (Chinese may break between any two
/// characters).
void expectWhole(WidgetTester tester, Finder pill, String text) {
  final label = find.descendant(of: pill, matching: find.text(text));
  expect(label, findsOneWidget, reason: text);
  final p = tester.renderObject<RenderParagraph>(label);
  final painter = TextPainter(
    text: p.text,
    textDirection: p.textDirection,
    textScaler: p.textScaler,
    locale: p.locale,
    strutStyle: p.strutStyle,
    textWidthBasis: p.textWidthBasis,
  )..layout(maxWidth: p.size.width);
  addTearDown(painter.dispose);
  expect(
    p.size.height,
    greaterThanOrEqualTo(painter.height - 0.5),
    reason:
        '"$text": every line drawn (${painter.computeLineMetrics().length})',
  );
  final box = tester.getRect(
    find.descendant(of: pill, matching: find.byType(Material)).first,
  );
  final drawn = tester.getRect(label);
  expect(box.top, lessThanOrEqualTo(drawn.top), reason: text);
  expect(box.bottom, greaterThanOrEqualTo(drawn.bottom), reason: text);
  expect(box.left, lessThanOrEqualTo(drawn.left), reason: text);
  expect(box.right, greaterThanOrEqualTo(drawn.right), reason: text);
  if (RegExp(r'[\u4E00-\u9FFF]').hasMatch(text)) return;
  var offset = 0;
  while (offset < text.length) {
    final line = painter.getLineBoundary(TextPosition(offset: offset));
    if (line.end >= text.length || line.end <= offset) break;
    expect(
      text[line.end - 1] == ' ' || text[line.end] == ' ',
      isTrue,
      reason: '"$text" breaks inside a word at ${line.end}',
    );
    offset = line.end;
  }
}

/// How many lines the pill's name takes.
int linesOf(WidgetTester tester, Finder pill, String text) {
  final p = tester.renderObject<RenderParagraph>(
    find.descendant(of: pill, matching: find.text(text)),
  );
  final painter = TextPainter(
    text: p.text,
    textDirection: p.textDirection,
    textScaler: p.textScaler,
  )..layout(maxWidth: p.size.width);
  final lines = painter.computeLineMetrics().length;
  painter.dispose();
  return lines;
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  void window(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// Providers & models with one provider and one model carrying [labels]
  /// as tags.
  Future<AppLocalizations> pumpProviders(
    WidgetTester tester,
    List<String> labels, {
    String lang = 'en',
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = ProviderRepo(db);
    await tester.runAsync(() async {
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'My Gateway',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://gateway.example.com',
          extraHeaders: {},
          keyRef: 'k1',
          enabled: true,
        ),
      );
      for (final (i, label) in labels.indexed) {
        await repo.upsertTag(
          ent.Tag(
            id: 'long$i',
            label: label,
            colorValue: TagContentPalette.orange,
            sortOrder: i,
          ),
        );
      }
      await repo.upsertModel(
        ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gateway-model',
          displayName: 'Gateway Model',
          tagIds: [for (var i = 0; i < labels.length; i++) 'long$i'],
        ),
      );
    });
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const ProvidersScreen(),
        locale: Locale(lang),
        theme: AppTheme.light(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('My Gateway'));
    await tester.pumpAndSettle();
    return AppLocalizations.delegate.load(Locale(lang));
  }

  /// A model's Tags dialog over [tags], [selected] ticked.
  Future<void> pumpTagsDialog(
    WidgetTester tester,
    List<ent.Tag> tags, {
    Set<String> selected = const {},
    String lang = 'en',
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        child: l10nHost(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showModelTagsDialog(
                context: context,
                title: 'Tags',
                initialSelected: selected,
                tagsOf: (_) => tags,
                onCreateTag: (_, _, _) async {},
              ),
              child: const Text('open'),
            ),
          ),
          locale: Locale(lang),
          theme: AppTheme.light(),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Finder pillIn(Finder where, String label) =>
      find.descendant(of: where, matching: find.widgetWithText(TagPill, label));

  group("a model's Tags dialog", () {
    for (final size in [const Size(390, 844), const Size(1280, 800)]) {
      for (final (lang, label) in [('en', _medium), ('en', _long)]) {
        testWidgets('"$label" whole at ${size.width.toInt()} px, selected or '
            'not', (tester) async {
          window(tester, size);
          final tags = [
            const ent.Tag(id: 'd', label: 'Daily', colorValue: 0xFF2196F3),
            ent.Tag(
              id: 'l',
              label: label,
              colorValue: TagContentPalette.orange,
            ),
          ];
          for (final selected in [
            <String>{},
            {'l'},
          ]) {
            await pumpTagsDialog(tester, tags, selected: selected, lang: lang);
            expectWhole(tester, pillIn(find.byType(Dialog), label), label);
            await tester.tap(find.text('Cancel'));
            await tester.pumpAndSettle();
          }
        });
      }
    }

    testWidgets('zh "$_zh" whole at 390 px', (tester) async {
      window(tester, const Size(390, 844));
      await pumpTagsDialog(tester, [
        const ent.Tag(id: 'l', label: _zh, colorValue: 0xFF2196F3),
      ], lang: 'zh');
      expectWhole(tester, pillIn(find.byType(Dialog), _zh), _zh);
    });

    testWidgets('a long name takes two lines and the pill grows; a short '
        "one looks as Flutter's chip drew it", (tester) async {
      window(tester, const Size(390, 844));
      await pumpTagsDialog(
        tester,
        [
          const ent.Tag(id: 'd', label: 'Daily', colorValue: 0xFF2196F3),
          const ent.Tag(id: 'c', label: 'Coding', colorValue: 0xFF2196F3),
          ent.Tag(id: 'l', label: _long, colorValue: TagContentPalette.orange),
        ],
        selected: {'c'},
      );
      Rect drawn(String label) => tester.getRect(
        find
            .descendant(
              of: pillIn(find.byType(Dialog), label),
              matching: find.byType(Material),
            )
            .first,
      );
      // As the chips measured: 38 px tall, the name 17 px in, 14 px text;
      // the selected one's check before its name.
      final daily = drawn('Daily');
      expect(daily.height, 38);
      expect(
        tester.getRect(find.text('Daily')).left - daily.left,
        closeTo(17, 0.01),
      );
      final coding = drawn('Coding');
      expect(coding.height, 38);
      expect(
        tester.getRect(find.text('Coding')).left - coding.left,
        closeTo(37, 0.01),
      );
      expect(
        find.descendant(
          of: pillIn(find.byType(Dialog), 'Coding'),
          matching: find.byType(Icon),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: pillIn(find.byType(Dialog), 'Daily'),
          matching: find.byType(Icon),
        ),
        findsNothing,
      );
      // Two lines of 20 px between the same 9 px insets.
      final long = pillIn(find.byType(Dialog), _long);
      expect(linesOf(tester, long, _long), 2);
      expect(drawn(_long).height, 58);
    });

    testWidgets('a tap selects and deselects, and Save returns the choice', (
      tester,
    ) async {
      window(tester, const Size(390, 844));
      List<String>? saved;
      await tester.pumpWidget(
        ProviderScope(
          child: l10nHost(
            Builder(
              builder: (context) => TextButton(
                onPressed: () async => saved = await showModelTagsDialog(
                  context: context,
                  title: 'Tags',
                  initialSelected: const {'d'},
                  tagsOf: (_) => [
                    const ent.Tag(
                      id: 'd',
                      label: 'Daily',
                      colorValue: 0xFF2196F3,
                    ),
                    ent.Tag(
                      id: 'l',
                      label: _medium,
                      colorValue: TagContentPalette.orange,
                    ),
                  ],
                  onCreateTag: (_, _, _) async {},
                ),
                child: const Text('open'),
              ),
            ),
            theme: AppTheme.light(),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final semantics = tester.ensureSemantics();
      expect(
        tester.getSemantics(pillIn(find.byType(Dialog), 'Daily')),
        matchesSemantics(
          label: 'Daily',
          isButton: true,
          hasSelectedState: true,
          isSelected: true,
          hasTapAction: true,
          hasFocusAction: true,
          isFocusable: true,
          hasEnabledState: true,
          isEnabled: true,
        ),
      );
      semantics.dispose();
      await tester.tap(find.text('Daily'));
      await tester.tap(find.text(_medium));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(saved, ['l']);
    });
  });

  group('Manage tags and the model row', () {
    for (final size in [const Size(390, 844), const Size(1280, 800)]) {
      for (final lang in ['en', 'zh']) {
        final label = lang == 'en' ? _long : _zh;
        testWidgets('"$label" whole at ${size.width.toInt()} px', (
          tester,
        ) async {
          window(tester, size);
          final l10n = await pumpProviders(tester, [label], lang: lang);
          // The model's row.
          expectWhole(tester, find.widgetWithText(TagPill, label).first, label);
          await tester.tap(findTooltip(l10n.providerManageTags));
          await tester.pumpAndSettle();
          expectWhole(tester, pillIn(find.byType(Dialog), label), label);
        });
      }
    }

    testWidgets("a short tag on a model's row looks as the chip did: 30 px "
        'tall, its name 17 px in', (tester) async {
      window(tester, const Size(390, 844));
      await pumpProviders(tester, ['Work']);
      final pill = find.widgetWithText(TagPill, 'Work');
      final box = tester.getRect(
        find.descendant(of: pill, matching: find.byType(Material)).first,
      );
      expect(box.height, 30);
      expect(
        tester
                .getRect(find.descendant(of: pill, matching: find.text('Work')))
                .left -
            box.left,
        closeTo(17, 0.01),
      );
    });
  });
}
