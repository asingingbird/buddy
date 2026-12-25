import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Answers every turn "Noted.".
class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('Noted.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The twelfth review's Chat card CHAT-35 (owner, 2026-11-13, recommended
/// option). Roboto and Noto Sans CJK SC (support/real_fonts.dart), a phone's
/// status and gesture bars as view padding.
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  late AppDatabase db;
  late ProviderContainer c;
  late Directory root;
  late PathProviderPlatform oldPaths;
  setUp(() async {
    oldPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('r37-agentschat-');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
      ],
    );
    final repo = c.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'M',
        caps: ent.ModelCapabilities(vision: true, documents: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c.read(agentsProvider.future);
    await c.read(agentRegistryProvider.future);
  });
  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
    PathProviderPlatform.instance = oldPaths;
    await root.delete(recursive: true);
  });

  /// The app's theme in Roboto with Noto Sans CJK SC behind it, as a device
  /// draws it.
  ThemeData theme({bool dark = false}) {
    final t = dark ? AppTheme.dark() : AppTheme.light();
    return t.copyWith(
      textTheme: t.textTheme.apply(
        fontFamily: 'Roboto',
        fontFamilyFallback: const ['Noto Sans CJK SC'],
      ),
    );
  }

  /// A phone's [size] window under 24 px status and gesture bars, or a
  /// computer's with none.
  void window(WidgetTester tester, Size size, {bool bars = true}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    if (bars) {
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    }
    addTearDown(tester.view.reset);
  }

  /// Takes the page down and lets what it does on leaving end, while the
  /// database is still open.
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(pumpEventQueue);
  }

  group('CHAT-35', () {
    const turns = [
      ShareTurn(
        messageIds: {'u1', 'a1'},
        prompt: 'Remember the milk',
        reply: 'Noted.',
        model: 'gpt-4o',
      ),
      ShareTurn(
        messageIds: {'u2', 'a2'},
        prompt: 'What should I pack for two days in Lisbon?',
        reply:
            'Light layers and comfortable shoes.\n\n'
            'A small umbrella for the evening.\n\n'
            'Sunscreen: the light is strong.',
        model: 'gpt-4o',
      ),
      ShareTurn(
        messageIds: {'u3', 'a3'},
        prompt: 'Plan the first day',
        reply:
            'Morning: walk up to the castle and see the city from its '
            'walls.\n\n'
            'Noon: lunch in Alfama, then the tram down to Baixa.\n\n'
            'Afternoon: the riverside to Belém, the tower and the '
            'monastery.\n\n'
            'Evening: dinner in Bairro Alto and the view from a miradouro.',
        model: 'gpt-4o',
      ),
    ];

    testWidgets('a short and a cut reply read as before the change: each '
        'paragraph a node of its own in the reply\'s viewport, a paragraph '
        'wholly cut off hidden, the turn\'s label its prompt, the model '
        'said after the reply', (tester) async {
      final semantics = tester.ensureSemantics();
      window(tester, const Size(390, 844));
      addTearDown(() => leave(tester));
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const SharePage(turns: turns, initial: 2),
          theme: theme(),
        ),
      );
      await tester.pumpAndSettle();

      /// The node reading the paragraph that starts with [text].
      SemanticsData node(String text) => tester
          .getSemantics(find.textContaining(text, findRichText: true).last)
          .getSemanticsData();
      SemanticsNode turnOf(String text) => tester
          .getSemantics(find.textContaining(text, findRichText: true).last)
          .parent!
          .parent!;

      // Before (the clamp a plain clip): every reply merged into its turn's
      // label, the cut paragraph read too.
      for (final (paragraph, prompt, hidden) in const [
        ('Noted.', 'Remember the milk', false),
        ('Sunscreen: the light is strong.', 'What should I pack', false),
        ('Morning: walk up', 'Plan the first day', false),
        ('Afternoon: the riverside', 'Plan the first day', false),
        ('Evening: dinner', 'Plan the first day', true),
      ]) {
        final data = node(paragraph);
        expect(data.label, startsWith(paragraph), reason: paragraph);
        expect(
          data.flagsCollection.isHidden,
          hidden,
          reason: '$paragraph hidden: $hidden',
        );
        final viewport = tester
            .getSemantics(
              find.textContaining(paragraph, findRichText: true).last,
            )
            .parent!
            .getSemanticsData();
        expect(viewport.scrollPosition, 0, reason: 'in the reply\'s viewport');
        // The turn's label is its prompt; the model's name is said after
        // the reply, where it is drawn (owner, 2026-11-18, CHAT-41.1 A).
        expect(turnOf(paragraph).getSemanticsData().label, startsWith(prompt));
        expect(
          turnOf(paragraph).getSemanticsData().label,
          isNot(contains('gpt-4o')),
        );
        expect(
          turnOf(paragraph)
              .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
              .last
              .label,
          'gpt-4o',
        );
        expect(
          turnOf(paragraph).getSemanticsData().label,
          isNot(contains(paragraph)),
        );
      }
      semantics.dispose();
      await leave(tester);
    });

    for (final dark in [false, true]) {
      testWidgets('the share screen draws a short reply in full colour and '
          'fades only a reply cut at 150 px (${dark ? 'dark' : 'light'})', (
        tester,
      ) async {
        window(tester, const Size(390, 844));
        const key = ValueKey('share');
        addTearDown(() => leave(tester));
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const RepaintBoundary(
              key: key,
              child: SharePage(turns: turns, initial: 2),
            ),
            theme: theme(dark: dark),
          ),
        );
        await tester.pumpAndSettle();
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(key),
        );
        final pixels = (await tester.runAsync(() async {
          final shot = await boundary.toImage();
          final bytes = await shot.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          shot.dispose();
          return bytes;
        }))!;
        final width = boundary.size.width.toInt();

        /// The inkiest grey in [rect]: the darkest pixel on a light page,
        /// the brightest on a dark one.
        double ink(Rect rect) {
          var best = dark ? 0.0 : 255.0;
          for (var y = rect.top.floor(); y < rect.bottom.ceil(); y++) {
            for (var x = rect.left.floor(); x < rect.right.ceil(); x++) {
              final o = (y * width + x) * 4;
              final grey =
                  (pixels.getUint8(o) +
                      pixels.getUint8(o + 1) +
                      pixels.getUint8(o + 2)) /
                  3;
              best = dark
                  ? (grey > best ? grey : best)
                  : (grey < best ? grey : best);
            }
          }
          return best;
        }

        Rect line(String text) =>
            tester.getRect(find.textContaining(text, findRichText: true).last);

        final prompt = ink(line('Remember the milk'));
        expect(prompt, dark ? greaterThan(235) : lessThan(35));
        // Before: 'Noted.' no darker than 124 (dark: 143), the packing
        // reply's last line 123.
        for (final short in ['Noted.', 'Sunscreen: the light is strong.']) {
          expect(
            ink(line(short)),
            moreOrLessEquals(prompt, epsilon: 6),
            reason: '$short is drawn in full colour',
          );
        }
        final clamps = find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_Clamped',
        );
        final cut = tester.getRect(clamps.at(2));
        expect(cut.height, 150);
        expect(
          ink(line('Morning: walk up')),
          moreOrLessEquals(prompt, epsilon: 6),
        );
        // The long reply still fades into its cut: the last 20 px, all on
        // the lines of its third paragraph, are at least half the
        // background.
        final band = Rect.fromLTRB(
          cut.left,
          cut.bottom - 20,
          cut.right,
          cut.bottom,
        );
        final afternoon = line('Afternoon: the riverside');
        expect(afternoon.top, lessThanOrEqualTo(band.top));
        expect(afternoon.bottom, greaterThanOrEqualTo(band.bottom));
        expect(ink(band), dark ? lessThan(160) : greaterThan(130));
        await leave(tester);
      });
    }
  });
}
