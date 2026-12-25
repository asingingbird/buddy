import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/name_with_mark.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// AGT-59.4 A (owner, 2026-11-30): a long agent name on Settings › Agents
/// wraps between words, as a skill's does (a word wider than the row is
/// drawn smaller, never split), and the small Chat or Draw mark follows its
/// last word, on that word's line. It was one line, cut with "…" inside a
/// word ("Travel planner and budget ad…" at 390 px).
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  const names = {
    'en': [
      'Travel planner and budget adviser',
      'Weekend city walks and museum visits route planning helper',
    ],
    'zh': ['旅行规划师和预算顾问', '周末城市漫步与博物馆参观路线规划助手'],
  };

  Future<void> agentsPage(
    WidgetTester tester,
    String lang,
    Size size, {
    double scale = 1,
    bool longFirst = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const long = Agent(
      id: 'long',
      name: 'Supercalifragilisticexpialidocious',
      surface: AgentSurface.chat,
    );
    final agents = [
      if (longFirst) long,
      for (final (i, name) in names[lang]!.indexed)
        Agent(
          id: 'a$i',
          name: name,
          surface: i.isEven ? AgentSurface.chat : AgentSurface.draw,
          description: 'Plans trips.',
        ),
      const Agent(id: 'w', name: 'Watercolor', surface: AgentSurface.draw),
      if (!longFirst) long,
    ];
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Keys()),
        providersControllerProvider.overrideWith(_Providers.new),
        agentsProvider.overrideWith(() => _Agents(agents)),
        agentRegistryProvider.overrideWith(
          () => _Registry(AgentLibrary(agents: agents, skills: const [])),
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.runAsync(db.close);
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
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
  }

  /// The row's name paragraph and its mark's rectangle.
  ({RenderParagraph name, Rect mark, Rect nameRect}) row(
    WidgetTester tester,
    String name,
    IconData mark,
  ) {
    final text = find.text(name);
    expect(text, findsOneWidget, reason: name);
    final tile = find.ancestor(of: text, matching: find.byType(NameWithMark));
    return (
      name: tester.renderObject<RenderParagraph>(
        find.descendant(of: text, matching: find.byType(RichText)),
      ),
      mark: tester.getRect(
        find.descendant(of: tile, matching: find.byIcon(mark)),
      ),
      nameRect: tester.getRect(text),
    );
  }

  /// The paragraph's lines, as the text it draws on each: laid out again as
  /// it was, at the width it wrapped in.
  List<String> lines(RenderParagraph p) {
    final painter = TextPainter(
      text: p.text,
      textDirection: p.textDirection,
      textScaler: p.textScaler,
      strutStyle: p.strutStyle,
      textHeightBehavior: p.textHeightBehavior,
      textWidthBasis: p.textWidthBasis,
    )..layout(maxWidth: p.constraints.maxWidth);
    final text = p.text.toPlainText();
    final out = <String>[];
    var start = 0;
    while (start < text.length) {
      final end = painter.getLineBoundary(TextPosition(offset: start)).end;
      if (end <= start) break;
      out.add(text.substring(start, end));
      start = end;
    }
    painter.dispose();
    return out;
  }

  for (final lang in ['en', 'zh']) {
    for (final size in const [Size(390, 844), Size(320, 640)]) {
      testWidgets('$lang ${size.width.toInt()}: every name shows whole, '
          'wrapping between words, its mark after its last word', (
        tester,
      ) async {
        await agentsPage(tester, lang, size);
        for (final (i, name) in names[lang]!.indexed) {
          final r = row(
            tester,
            name,
            i.isEven ? AppIcons.settingsChat : AppIcons.settingsDraw,
          );
          expect(r.name.didExceedMaxLines, isFalse, reason: name);
          final shown = lines(r.name);
          expect(shown.join(), name, reason: 'every character shows');
          if (lang == 'en') {
            for (final line in shown.take(shown.length - 1)) {
              expect(
                line.endsWith(' '),
                isTrue,
                reason: '"$name" breaks between words: "$line"',
              );
            }
          }
          // The longer names wrap here; the row grows instead of cutting.
          if (i == 1 || size.width < 390) {
            expect(shown.length, greaterThan(1), reason: name);
          }
          // The mark sits on the last line, right after its last character.
          final last = r.name
              .getBoxesForSelection(
                TextSelection(
                  baseOffset: name.length - 1,
                  extentOffset: name.length,
                ),
              )
              .last;
          final origin = r.name.localToGlobal(Offset.zero);
          final lastRight = origin.dx + last.right;
          final lastMiddle = origin.dy + (last.top + last.bottom) / 2;
          expect(r.mark.left, moreOrLessEquals(lastRight + 4, epsilon: 0.5));
          expect(
            r.mark.center.dy,
            moreOrLessEquals(lastMiddle, epsilon: 1),
            reason: '$name: the mark is on its last line',
          );
          expect(r.mark.right, lessThanOrEqualTo(size.width));
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('a word wider than the row is drawn smaller, never split, and '
      'its mark still follows it', (tester) async {
    await agentsPage(
      tester,
      'en',
      const Size(320, 640),
      scale: 2,
      longFirst: true,
    );
    const name = 'Supercalifragilisticexpialidocious';
    final r = row(tester, name, AppIcons.settingsChat);
    expect(lines(r.name), [name]);
    expect(r.mark.left, greaterThan(r.nameRect.left));
    expect(r.mark.right, lessThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
  });
}

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      ent.Model(
        id: 'claude',
        providerId: 'p',
        apiName: 'claude',
        displayName: 'Claude Sonnet 5.5',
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

class _Registry extends AgentRegistry {
  _Registry(this.library);
  final AgentLibrary library;
  @override
  Future<AgentLibrary> build() async => library;
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}
