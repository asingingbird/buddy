import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/control_hit_target.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The owner's request of 2026-11-20, in chat: on a Settings › MCP servers
/// page, a tool's inputs fold, a line in its tool's box, highlights in the
/// list rows' rounded rect, while the actions card's rows, boxes under
/// full-width dividers, highlight their whole box (DESIGN.md §2).
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    // The app's fonts, so the rows wrap as they do for a user.
    await loadRealFonts(materialIcons: true);
  });

  late AppDatabase db;
  late _Keys keys;
  late ProviderContainer c;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
      ],
    );
  });

  /// Unmounts the page, then closes the database it was reading.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });
  }

  void window(WidgetTester tester, Size size, {double textScale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (textScale != 1) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
  }

  /// Pumps [home], letting its database reads finish in real time between
  /// frames.
  Future<void> host(WidgetTester tester, Widget home, Locale locale) async {
    await tester.pumpWidget(l10nProviderHost(c, home, locale: locale));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
  }

  group("a server's page", () {
    final tool = McpToolInfo.fromJson(
      fakeTool(
        'search',
        title: 'Search',
        description: 'Searches the notes.',
        inputSchema: {
          'type': 'object',
          'properties': {
            'query': {'type': 'string'},
            'mode': {'type': 'string'},
            'tags': {'type': 'string'},
          },
        },
      ),
    )!;

    Future<TestGesture> page(WidgetTester tester, String lang) async {
      window(tester, const Size(390, 1100));
      await tester.runAsync(
        () => c
            .read(mcpServerRepoProvider)
            .upsert(
              McpServerConfig(
                id: 'n',
                title: 'Notes',
                // Nothing listens there; the page contacts it only on
                // Refresh tools.
                url: 'https://notes.invalid/mcp',
                authKind: McpAuthKind.bearer,
                toolPolicy: {'search': tool.policy(on: true)},
                createdAt: DateTime(2026),
              ),
            ),
      );
      keys.values['mcp.n.key'] = 'secret';
      await host(
        tester,
        const McpServerDetailScreen(serverId: 'n'),
        Locale(lang),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      return mouse;
    }

    /// Hovers [target] and returns its box in the coordinates of the
    /// Material its highlight paints on, with that Material.
    Future<(Rect, MaterialInkController)> hover(
      WidgetTester tester,
      TestGesture mouse,
      Finder target,
    ) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(target));
      await tester.pumpAndSettle();
      final ink = Material.of(tester.element(target));
      final origin = (ink as RenderBox).localToGlobal(Offset.zero);
      return (tester.getRect(target).shift(-origin), ink);
    }

    for (final (lang, inputs, actions) in [
      ('en', '3 inputs', ['Refresh tools', 'Replace key', 'Delete server']),
      ('zh', '3 个输入参数', ['刷新工具', '更换密钥', '删除服务器']),
    ]) {
      testWidgets("$lang: a tool's inputs fold highlights in a rounded rect "
          "in line with the card's widgets, shorter than its target, under a "
          'gap', (tester) async {
        final mouse = await page(tester, lang);
        final fold = find.ancestor(
          of: find.text(inputs),
          matching: find.byType(InkWell),
        );
        final (rect, ink) = await hover(tester, mouse, fold);
        expect(
          ink,
          paints..rrect(
            rrect: RRect.fromRectAndRadius(
              rect,
              const Radius.circular(AppRadius.sm),
            ),
          ),
        );
        // 16 px in from each side of the tool's card, as its text and its
        // Approval field are (owner, 2026-11-20).
        final box = tester.getRect(fold);
        final card = tester.getRect(
          find
              .ancestor(
                of: find.text(inputs),
                matching: find.byType(SettingsCard),
              )
              .first,
        );
        final description = tester.getRect(find.text('Searches the notes.'));
        expect(box.left - card.left, moreOrLessEquals(AppSpacing.md));
        expect(card.right - box.right, moreOrLessEquals(AppSpacing.md));
        expect(box.left, moreOrLessEquals(description.left));
        // Shorter than its 48 px target, with a gap above it.
        expect(box.height, lessThan(48));
        expect(
          box.top - description.bottom,
          greaterThanOrEqualTo(AppSpacing.xs),
        );
        final target = tester.getRect(
          find
              .ancestor(of: fold, matching: find.byType(ControlHitTarget))
              .first,
        );
        expect(target.height, greaterThanOrEqualTo(48));
        // A tap in the target's margin, above the highlight, still opens it.
        expect(find.byIcon(AppIcons.expandLess), findsNothing);
        await tester.tapAt(Offset(box.center.dx, target.top + 2));
        await tester.pumpAndSettle();
        expect(find.byIcon(AppIcons.expandLess), findsOneWidget);
        await finish(tester);
      });

      testWidgets('$lang: each action row highlights its whole box', (
        tester,
      ) async {
        final mouse = await page(tester, lang);
        for (final action in actions) {
          final row = find.ancestor(
            of: find.text(action),
            matching: find.byType(ListTile),
          );
          final (rect, ink) = await hover(tester, mouse, row);
          // The highlight is clipped to the row's shape: its corners are
          // inside it, as its middle is (a rounded rect leaves them out).
          expect(
            ink,
            paints..clipPath(
              pathMatcher: isPathThat(
                includes: [
                  rect.center,
                  rect.topLeft + const Offset(1, 1),
                  rect.topRight + const Offset(-1, 1),
                  rect.bottomLeft + const Offset(1, -1),
                  rect.bottomRight + const Offset(-1, -1),
                ],
              ),
            ),
            reason: action,
          );
          await mouse.moveTo(Offset.zero);
          await tester.pumpAndSettle();
        }
        await finish(tester);
      });
    }
  });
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
