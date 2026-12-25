// The layer rule (DESIGN.md §4) on the library pages, Settings › Agents,
// Skills and MCP servers, and on Settings › Notifications. Each is drawn in
// the whole app shell with real fonts at 1920×1080, 1280×800 and on a
// 390×844 phone, and its gaps are measured on the visible boxes: the top
// bar, the search field's outline, and the first row's highlight or banner.
// A wrapped Agents or Skills row's highlight fills its 72 px row, as an MCP
// server's (owner, 2026-11-28, XC-72.1 A).
import 'dart:convert';

import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/agents/agents_search_row.dart';
import 'package:buddy/features/agents/library_page.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';

/// The top bar, search and rows of a library page (Agents, Skills, MCP
/// servers): R1 8, R3 16, R4 16 at the sides, R5 the first row on top.
Map<String, double> _libraryGaps(WidgetTester tester, {bool banner = false}) {
  final page = find.byType(LibraryPage);
  final bar = rectOf(
    tester,
    find.descendant(of: page, matching: find.byType(AppBar)),
  );
  final search = rectOf(
    tester,
    find.descendant(
      of: find.byType(AgentsSearchRow),
      matching: find.byType(TextField),
    ),
  );
  final rows = find.descendant(of: page, matching: find.byType(ListTile));
  // A row's highlight: the tile's own, or the 72 px row a short tile is
  // centred in whose highlight fills it (owner, 2026-11-27,
  // SET51.17-SCOPE B: MCP servers' rows).
  Rect highlight(Finder tile) {
    final filled = find.ancestor(of: tile, matching: find.byType(FilledMinRow));
    return tester.getRect(filled.evaluate().isEmpty ? tile : filled.first);
  }

  final row = highlight(rows.first);
  final second = highlight(rows.at(1));
  final lead = rectOf(
    tester,
    find.byWidget(tester.widget<ListTile>(rows.first).leading!),
  );
  final scroll = tester.state<ScrollableState>(
    find.ancestor(of: rows.first, matching: find.byType(Scrollable)).first,
  );
  final gaps = {
    'bar->search': search.top - bar.bottom,
    'search start': search.left - bar.left,
    'search end': bar.right - search.right,
    'search height': search.height,
    'row content start': lead.left - row.left,
    'row start': row.left - bar.left,
    'second below first': second.top - row.bottom,
    'down': scroll.axisDirection == AxisDirection.down ? 1.0 : 0.0,
  };
  if (banner) {
    final box = rectOf(
      tester,
      find.descendant(of: page, matching: find.byType(SettingsInfoBanner)),
    );
    gaps['search->banner'] = box.top - search.bottom;
    gaps['banner start'] = box.left - bar.left;
    gaps['banner end'] = bar.right - box.right;
    gaps['banner->row'] = row.top - box.bottom;
  } else {
    gaps['search->row'] = row.top - search.bottom;
  }
  return gaps;
}

Future<void> _seedLibraries(ProviderContainer container) async {
  final repo = container.read(agentRepoProvider);
  await repo.upsert(
    const Agent(
      id: 'tutor',
      name: 'Tutor',
      surface: AgentSurface.chat,
      description: 'Explains step by step.',
      systemPrompt: 'Explain.',
    ),
  );
  await repo.upsert(
    const Agent(
      id: 'travel',
      name: 'Travel planner',
      surface: AgentSurface.chat,
      description: 'Plans trips.',
      systemPrompt: 'Plan.',
      sortOrder: 1,
    ),
  );
  await repo.upsertSkill(
    const Skill(
      id: 'notes',
      name: 'Notes',
      description: 'Keeps notes short.',
      instructions: 'Keep.',
    ),
  );
  await repo.upsertSkill(
    const Skill(
      id: 'cite',
      name: 'Cite sources',
      description: 'Adds sources.',
      instructions: 'Cite.',
    ),
  );
}

/// The box of the InkWell a tap on [tile]'s row goes to, which draws the
/// row's press, hover and focus highlight: the tile's own when it has an
/// onTap, else the nearest one around it ([FilledMinRow]'s).
Rect _tapHighlight(WidgetTester tester, Finder tile) {
  final own = find.descendant(of: tile, matching: find.byType(InkWell)).first;
  if (tester.widget<InkWell>(own).onTap != null) return tester.getRect(own);
  return tester.getRect(
    find
        .ancestor(
          of: tile,
          matching: find.byWidgetPredicate(
            (w) => w is InkWell && w.onTap != null,
          ),
        )
        .first,
  );
}

/// As [_seedLibraries], with descriptions whose grey line wraps on a phone
/// in English.
Future<void> _seedWrapped(ProviderContainer container) async {
  final repo = container.read(agentRepoProvider);
  await repo.upsert(
    const Agent(
      id: 'tutor',
      name: 'Tutor',
      surface: AgentSurface.chat,
      description: 'Explains each step of a problem, then checks your answer.',
      systemPrompt: 'Explain.',
    ),
  );
  await repo.upsert(
    const Agent(
      id: 'travel',
      name: 'Travel planner',
      surface: AgentSurface.chat,
      description: 'Plans trips with trains, hotels and a day-by-day list.',
      systemPrompt: 'Plan.',
      sortOrder: 1,
    ),
  );
  await repo.upsertSkill(
    const Skill(
      id: 'notes',
      name: 'Notes',
      description: 'Keeps notes short, with one heading for every topic.',
      instructions: 'Keep.',
    ),
  );
  await repo.upsertSkill(
    const Skill(
      id: 'cite',
      name: 'Cite sources',
      description: 'Adds a source with a link after every fact it states.',
      instructions: 'Cite.',
    ),
  );
}

void main() {
  setUpAll(setUpLayerFonts);

  for (final win in layerWindows) {
    group('${win.name}:', () {
      for (final (name, route) in [
        ('Agents', '/settings/agents'),
        ('Skills', '/settings/skills'),
        ('MCP servers', McpServersScreen.route),
      ]) {
        testWidgets('$name: Search 8 under the bar, the first '
            '${name == 'MCP servers' ? 'banner' : 'row'} 16 under Search, '
            '16 px sides, top down', (tester) async {
          final app = await pumpLayerApp(tester, win, seed: _seedLibraries);
          await app.go(tester, route);
          final mcp = name == 'MCP servers';
          final gaps = _libraryGaps(tester, banner: mcp);
          expectLayerGaps('$name ${win.name}', gaps, {
            'bar->search': 8,
            if (mcp) ...{
              'search->banner': 16,
              'banner start': 16,
              'banner end': 16,
              // The banner keeps its own 8 above the rows, inside the
              // content.
              'banner->row': 8,
            } else
              'search->row': 16,
            'search start': 16,
            'search end': 16,
            // The rows' highlight runs edge to edge, their content 16 in.
            'row start': 0,
            'row content start': 16,
            'second below first': 0,
            'down': 1,
            // The app's one search box, 36 px (owner, 2026-12-01,
            // BD-SEARCH-HEIGHT C); UNC-292 B's row shrinks with it.
            'search height': 36,
          });
          if (!mcp) {
            final first = find.descendant(
              of: find.byType(ListTile).first,
              matching: find.text(name == 'Agents' ? 'Tutor' : 'Notes'),
            );
            expect(first, findsOneWidget, reason: 'the first item on top');
          } else {
            expect(find.byType(McpServerTile), findsWidgets);
          }
          await app.dispose(tester);
        });
      }

      testWidgets('Notifications: the banner 16 under the bar, the '
          'Settings pages\' 24 px sides, newest on top', (tester) async {
        const older = 'Downloaded the Kokoro voice.';
        const newer = 'Could not reach the weather service.';
        final app = await pumpLayerApp(
          tester,
          win,
          // Stored newest first, as a new notice is.
          seed: (container) => container
              .read(settingsRepoProvider)
              .setString(
                'notifications.unread',
                jsonEncode([
                  for (var i = 1; i >= 0; i--)
                    AppNotification(
                      id: i,
                      message: i == 0 ? older : newer,
                      level: NotificationLevel.info,
                      at: DateTime(2026, 11, 24, 9, i),
                    ).toJson(),
                ]),
              ),
        );
        await app.go(tester, '/settings/notifications');
        final screen = find.byType(NotificationsScreen);
        final bar = rectOf(
          tester,
          find.descendant(of: screen, matching: find.byType(AppBar)),
        );
        final first = rectOf(
          tester,
          find.descendant(
            of: screen,
            matching: find.byType(SettingsInfoBanner),
          ),
        );
        expectLayerGaps(
          'Notifications ${win.name}',
          {
            'bar->first': first.top - bar.bottom,
            'start': first.left - bar.left,
            'end': bar.right - first.right,
          },
          {'bar->first': 16, 'start': 24, 'end': 24},
        );
        double topOf(String message) => tester
            .getRect(
              find
                  .descendant(
                    of: screen,
                    matching: find.textContaining(message, findRichText: true),
                  )
                  .first,
            )
            .top;
        expect(topOf(newer), lessThan(topOf(older)));
        await app.dispose(tester);
      });
    });
  }

  // XC-72.1 A (owner, 2026-11-28): every library row's press, hover and
  // focus highlight fills its 72 px row, as MCP servers' rows' do. A row
  // whose grey line wraps (a phone in English) took ListTile's 62 px
  // compact branch, its highlight centred in the slot, the first 21 px
  // under Search; now the highlight is the whole row, 16 px under it.
  group('XC-72.1 A: a wrapped library row highlights its whole row', () {
    final phone = layerWindows.singleWhere((w) => w.name == '390x844');
    for (final (name, route, first) in const [
      ('Agents', '/settings/agents', 'Tutor'),
      ('Skills', '/settings/skills', 'Notes'),
    ]) {
      testWidgets('$name at 390 px in English: each row\'s highlight is its '
          '72 px row, the first 16 under Search', (tester) async {
        final app = await pumpLayerApp(tester, phone, seed: _seedWrapped);
        await app.go(tester, route);
        final page = find.byType(LibraryPage);
        final search = rectOf(
          tester,
          find.descendant(
            of: find.byType(AgentsSearchRow),
            matching: find.byType(TextField),
          ),
        );
        final tiles = find.descendant(
          of: page,
          matching: find.byType(ListTile),
        );
        expect(
          find.descendant(of: tiles.first, matching: find.text(first)),
          findsOneWidget,
        );
        for (var i = 0; i < 2; i++) {
          final tile = tiles.at(i);
          final slot = tester.getRect(
            find.ancestor(of: tile, matching: find.byType(MinRowHeight)).first,
          );
          expect(
            tester.getSize(tile).height,
            lessThan(72),
            reason: 'the grey line wraps: a compact tile',
          );
          expect(slot.height, 72);
          expect(_tapHighlight(tester, tile), slot, reason: '$name row $i');
        }
        expectLayerGaps(
          '$name wrapped ${phone.name}',
          {
            'search->highlight':
                _tapHighlight(tester, tiles.first).top - search.bottom,
          },
          {'search->highlight': 16},
        );
        await app.dispose(tester);
      });
    }
  });
}
