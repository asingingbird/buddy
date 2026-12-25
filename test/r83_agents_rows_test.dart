import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/tail_kept_text.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The owner's REG-303.30 C (2026-11-18): where an agent's model and skill
/// count would leave its row's description no room, the description's first
/// words keep the first line and the model is drawn smaller, down to 0.6 of
/// its size, beside the count, or on a line of its own above it. The card's
/// rows: Researcher (Any model), Tutor (GPT-5 mini), Editor (DeepSeek V3.2)
/// and Planner (Claude Sonnet 5.5), each with one skill. These fail at the
/// commit before this build (main `22098a24`), where such rows drew the
/// model and count alone.
///
/// The card measured rows beside Duplicate, Share and Delete; since one ⋮
/// replaced them (owner, 2026-11-19, MENU-1 A) a row's text is 96 px wider,
/// so the card's 390 and 360 px text columns are now those of 294 and
/// 264 px windows, which the exact-line tests use.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  const models = [
    'Any model',
    'GPT-5 mini',
    'DeepSeek V3.2',
    'Claude Sonnet 5.5',
  ];

  for (final lang in ['en', 'zh']) {
    final l10n = lookupAppLocalizations(Locale(lang));
    final description = lang == 'en'
        ? 'Finds and summarizes papers on any topic you name'
        : '帮你查找并总结任何主题的论文和资料来源';
    final firstWord = lang == 'en' ? 'Finds' : '帮你';
    final count = l10n.agentSkillCount(1);
    for (final width in [360.0, 390.0, 412.0]) {
      testWidgets('$lang, ${width.toInt()} px: every row keeps its '
          'description\'s first words, its model and its count whole', (
        tester,
      ) async {
        final rows = await _rows(tester, lang, width, description);
        for (final (i, row) in rows.indexed) {
          final model = i == 0 ? l10n.agentModelAny : models[i];
          final lines = row.lines;
          final reason = '$model: $lines';
          expect(lines.first, startsWith(firstWord), reason: reason);
          expect(lines.length, lessThanOrEqualTo(3), reason: reason);
          for (final line in lines) {
            expect(line.trimLeft(), isNot(startsWith('·')), reason: reason);
          }
          expect(
            lines.where((l) => l.contains(count)),
            hasLength(1),
            reason: reason,
          );
          // Whole on one line: each of these models fits a line at these
          // widths, so none breaks, not even at a space its line ends on
          // (AGT-47 line 13). A model wider than its line wraps between its
          // words (REG-303 line 1): the last two tests.
          expect(
            lines.where((l) => l.contains(model)),
            hasLength(1),
            reason: reason,
          );
          if (row.scale != null) {
            expect(row.scale, inInclusiveRange(0.6, 1), reason: reason);
            expect(lines.where((l) => l.contains(model)), hasLength(1));
          }
          expect(row.spoken, '$description · $model · $count');
        }
      });
    }
  }

  testWidgets('en, the card\'s 390 px column (294 px): "Finds and summ… ·" / '
      '"Claude Sonnet 5.5 · 1 skill", the model drawn smaller', (tester) async {
    final rows = await _rows(
      tester,
      'en',
      294,
      'Finds and summarizes papers on any topic you name',
    );
    for (final i in [2, 3]) {
      expect(rows[i].lines, ['Finds and summ… ·', '${models[i]} · 1 skill']);
      expect(rows[i].scale, lessThan(1));
    }
    // The rows that had room keep their layout.
    expect(rows[0].lines, ['Finds and summ… · ', 'Any model · 1 skill']);
    expect(rows[0].scale, isNull);
  });

  testWidgets('en, the card\'s 360 px column (264 px): where even 0.6 doesn\'t '
      'fit beside the count, the model takes the second line and the count a '
      'third', (tester) async {
    final rows = await _rows(
      tester,
      'en',
      264,
      'Finds and summarizes papers on any topic you name',
    );
    for (final i in [2, 3]) {
      expect(rows[i].lines, ['Finds and s… ·', '${models[i]} ·', '1 skill']);
    }
    // "Any model" fits beside the count at 0.6 of its size or more.
    expect(rows[0].lines, ['Finds and s… ·', 'Any model · 1 skill']);
    expect(rows[0].scale, lessThan(1));
  });

  testWidgets('zh, the card\'s 390 px column (294 px): the model beside the '
      'count, or on a line of its own at full size where it fits', (
    tester,
  ) async {
    final rows = await _rows(tester, 'zh', 294, '帮你查找并总结任何主题的论文和资料来源');
    expect(rows[2].lines, ['帮你查找并总结… ·', 'DeepSeek V3.2 · 1 个技能']);
    expect(rows[2].scale, lessThan(1));
    expect(rows[3].lines, ['帮你查找并总结… ·', 'Claude Sonnet 5.5 ·', '1 个技能']);
    expect(rows[3].scale, 1);
  });

  testWidgets('at OS text ×1.3 the rows keep their description, and the '
      'model and count stay whole', (tester) async {
    final rows = await _rows(
      tester,
      'en',
      390,
      'Finds and summarizes papers on any topic you name',
      textScale: 1.3,
    );
    for (final (i, row) in rows.indexed) {
      final model = i == 0 ? 'Any model' : models[i];
      expect(row.lines.first, startsWith('Finds'), reason: '${row.lines}');
      expect(row.lines.where((l) => l.contains('1 skill')), hasLength(1));
      if (row.scale != null) {
        expect(row.scale, inInclusiveRange(0.6, 1), reason: '${row.lines}');
        expect(row.lines.where((l) => l.contains(model)), hasLength(1));
      }
    }
  });

  testWidgets('where not even the first word fits a line with "… ·", the '
      'model and count are drawn alone, as before', (tester) async {
    final rows = await _rows(
      tester,
      'en',
      264,
      'Internationalization and localization helper for apps',
      models: ['claude'],
    );
    // No sliver of "Internationalization": the tail alone, the model wider
    // than the row wrapping between its words (REG-303 line 1).
    expect(rows.single.lines, ['Claude Sonnet ', '5.5 · 1 skill']);
    expect(rows.single.scale, isNull);
  });

  testWidgets('a model wider than its line even at 0.6 wraps between its '
      'words at 0.6, the count on a line of its own', (tester) async {
    final rows = await _rows(
      tester,
      'en',
      320,
      'Finds and summarizes papers on any topic you name',
      models: ['llama'],
      textScale: 2,
    );
    final lines = rows.single.lines;
    expect(rows.single.scale, 0.6);
    expect(lines.first, endsWith('… ·'), reason: '$lines');
    expect(lines.last, '1 skill');
    final model = lines.sublist(1, lines.length - 1);
    expect(model.length, greaterThan(1), reason: '$lines');
    // Between its words, never inside one.
    for (final line in model.take(model.length - 1)) {
      expect(line, endsWith(' '), reason: '$lines');
    }
    expect(model.join(), 'Llama 3.1 Nemotron Ultra 253B v1 ·');
  });

  testWidgets('Settings › Agents only: elsewhere the tail is drawn alone', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        const Center(
          child: SizedBox(
            width: 114,
            child: TailKeptText(
              lead: 'Finds and summarizes papers on any topic you name',
              tail: 'Claude Sonnet 5.5 · Used by 1 agent',
            ),
          ),
        ),
        scaffold: true,
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    final p = tester.renderObject<RenderParagraph>(find.byType(RichText));
    expect(p.text.toPlainText(), isNot(contains('Finds')));
  });
}

class _Row {
  _Row(this.lines, this.scale, this.spoken);
  final List<String> lines;

  /// The model's share of its size where drawn smaller, else null.
  final double? scale;
  final String spoken;
}

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    models: [
      ent.Model(
        id: 'gpt',
        providerId: 'p',
        apiName: 'gpt',
        displayName: 'GPT-5 mini',
      ),
      ent.Model(
        id: 'deepseek',
        providerId: 'p',
        apiName: 'deepseek',
        displayName: 'DeepSeek V3.2',
      ),
      ent.Model(
        id: 'claude',
        providerId: 'p',
        apiName: 'claude',
        displayName: 'Claude Sonnet 5.5',
      ),
      ent.Model(
        id: 'llama',
        providerId: 'p',
        apiName: 'llama',
        displayName: 'Llama 3.1 Nemotron Ultra 253B v1',
      ),
    ],
  );
}

class _Agents extends AgentsNotifier {
  _Agents(this.agents);
  final List<Agent> agents;
  @override
  Future<List<Agent>> build() async => agents;
}

/// Settings › Agents at [width] px with the card's four rows (or one row
/// per model id in [models]), each row's description and tail as drawn.
Future<List<_Row>> _rows(
  WidgetTester tester,
  String lang,
  double width,
  String description, {
  double textScale = 1,
  List<String?> models = const [null, 'gpt', 'deepseek', 'claude'],
}) async {
  tester.view.physicalSize = Size(width, 2000);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final names = lang == 'en'
      ? ['Researcher', 'Tutor', 'Editor', 'Planner']
      : ['研究助理', '家教', '编辑', '规划师'];
  final db = AppDatabase(NativeDatabase.memory());
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      providersControllerProvider.overrideWith(_Providers.new),
      agentsProvider.overrideWith(
        () => _Agents([
          for (final (i, model) in models.indexed)
            Agent(
              id: 'a$i',
              name: names[i],
              surface: AgentSurface.chat,
              description: description,
              modelRef: model == null ? null : 'p/$model',
              skillIds: const ['s'],
            ),
        ]),
      ),
    ],
  );
  addTearDown(() async {
    c.dispose();
    await db.close();
  });
  await tester.runAsync(() => c.read(providersControllerProvider.future));
  await tester.pumpWidget(
    l10nProviderHost(
      c,
      const AgentsScreen(),
      locale: Locale(lang),
      theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
    ),
  );
  await tester.pumpAndSettle();
  final rows = <_Row>[];
  for (final element in find.byType(TailKeptText).evaluate()) {
    final text = find.descendant(
      of: find.byElementPredicate((e) => e == element),
      matching: find.byType(RichText),
    );
    final p = tester.renderObject<RenderParagraph>(text);
    final root = p.text as TextSpan;
    final base = root.style!.fontSize!;
    double? scale;
    root.visitChildren((span) {
      final size = span.style?.fontSize;
      if (span != root && size != null && span is TextSpan) {
        scale = size / base;
      }
      return true;
    });
    final widget = tester.widget<Text>(
      find.descendant(
        of: find.byElementPredicate((e) => e == element),
        matching: find.byType(Text),
      ),
    );
    rows.add(
      _Row(
        _lines(p),
        scale,
        (widget.semanticsLabel ?? widget.data ?? '')
            .replaceAll('\u2060', '')
            .replaceAll('\u00A0', ' '),
      ),
    );
  }
  expect(rows, hasLength(models.length));
  await tester.pumpWidget(const SizedBox());
  return rows;
}

/// [p]'s lines as drawn, past its line breaks, with the drawing-only joiners
/// taken out.
List<String> _lines(RenderParagraph p) {
  final text = p.text.toPlainText();
  final painter = TextPainter(
    text: p.text,
    textDirection: p.textDirection,
    maxLines: p.maxLines,
    ellipsis: p.overflow == TextOverflow.ellipsis ? '…' : null,
    textScaler: p.textScaler,
    locale: p.locale,
    strutStyle: p.strutStyle,
    textWidthBasis: p.textWidthBasis,
    textHeightBehavior: p.textHeightBehavior,
  )..layout(maxWidth: p.constraints.maxWidth);
  final lines = <String>[];
  var offset = 0;
  final count = painter.computeLineMetrics().length;
  while (offset < text.length && lines.length < count) {
    if (text[offset] == '\n') {
      offset++;
      continue;
    }
    final line = painter.getLineBoundary(TextPosition(offset: offset));
    if (line.end <= offset) break;
    lines.add(
      text
          .substring(line.start, line.end)
          .replaceAll('\u2060', '')
          .replaceAll('\u00A0', ' '),
    );
    offset = line.end;
  }
  painter.dispose();
  return lines;
}
