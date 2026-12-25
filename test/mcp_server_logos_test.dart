import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart'
    show McpServerTile;
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

const _githubLogo = 'assets/brand/github-mark.svg';
const _context7Logo = 'assets/brand/context7-icon.svg';

/// Settings > MCP servers leads the two servers Buddy comes with, Context7
/// and GitHub, with their owners' logos; any other server keeps the generic
/// server glyph.
void main() {
  late AppDatabase db;
  final shot = GlobalKey();

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  McpServerConfig custom(String title) => McpServerConfig(
    id: title,
    title: title,
    url: 'https://notes.example.com/mcp',
    createdAt: DateTime(2026, 1, 1),
  );

  /// Settings' MCP list and a server's page, under one router.
  Future<GoRouter> pumpSettings(
    WidgetTester tester, {
    ThemeData? theme,
    List<McpServerConfig> servers = const [],
  }) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = McpServerRepo(db);
    await tester.runAsync(() async {
      for (final server in servers) {
        await repo.upsert(server);
      }
    });
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Keys()),
      ],
    );
    addTearDown(container.dispose);
    final router = GoRouter(
      initialLocation: McpServersScreen.route,
      routes: [
        GoRoute(
          path: McpServersScreen.route,
          builder: (_, _) => const McpServersScreen(),
        ),
        GoRoute(
          path: '${McpServersScreen.route}/server/:id',
          builder: (_, s) =>
              McpServerDetailScreen(serverId: s.pathParameters['id']!),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      RepaintBoundary(
        key: shot,
        child: UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            theme: theme,
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      ),
    );
    await settle(tester);
    return router;
  }

  Finder tileOf(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(ListTile));

  /// The colour the whole window shows at [at], read from its pixels.
  Future<Color> pixelAt(WidgetTester tester, Offset at) async {
    final color = await tester.runAsync(() async {
      final boundary =
          shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final bytes = (await image.toByteData())!;
      final i = (at.dy.round() * image.width + at.dx.round()) * 4;
      return Color.fromARGB(
        bytes.getUint8(i + 3),
        bytes.getUint8(i),
        bytes.getUint8(i + 1),
        bytes.getUint8(i + 2),
      );
    });
    return color!;
  }

  /// The logo file a row draws, or null when it draws none.
  String? logoIn(WidgetTester tester, Finder within) {
    final pictures = find.descendant(
      of: within,
      matching: find.byType(SvgPicture),
    );
    if (pictures.evaluate().isEmpty) return null;
    final loader = tester.widget<SvgPicture>(pictures).bytesLoader;
    return (loader as SvgAssetLoader).assetName;
  }

  testWidgets('the list: Context7 and GitHub lead with their own logos, a '
      'custom server with the generic glyph, even one named like a built-in '
      'server', (tester) async {
    await pumpSettings(
      tester,
      servers: [custom('Home notes'), custom('Context7 mirror')],
    );

    expect(logoIn(tester, tileOf('Context7')), _context7Logo);
    expect(logoIn(tester, tileOf('GitHub')), _githubLogo);
    for (final title in ['Home notes', 'Context7 mirror']) {
      expect(logoIn(tester, tileOf(title)), isNull, reason: title);
      expect(
        find.descendant(
          of: tileOf(title),
          matching: find.byIcon(AppIcons.mcpServers),
        ),
        findsOneWidget,
        reason: title,
      );
    }
    // The two built-in rows no longer draw the books or code glyphs.
    expect(find.byIcon(AppIcons.mcpDocs), findsNothing);
    expect(find.byIcon(AppIcons.mcpCode), findsNothing);
    expect(tester.takeException(), isNull, reason: 'both SVG files draw');
  });

  testWidgets("a server that keeps a built-in's gallery id at another address "
      "(a restored backup's) draws its glyph, not the maker's logo", (
    tester,
  ) async {
    // Listed as any other server (mcpWithBuiltIns) and treated as custom
    // wherever trust is decided (mcpFromGallery): not the maker's server.
    McpServerConfig elsewhere(String id, String title) => McpServerConfig(
      id: '$id-elsewhere',
      title: title,
      url: 'https://mcp.example.net/$id',
      authKind: McpAuthKind.bearer,
      galleryId: id,
      createdAt: DateTime(2026, 1, 1),
    );
    await pumpSettings(
      tester,
      servers: [
        elsewhere('github', 'Restored code server'),
        elsewhere('context7', 'Restored docs server'),
      ],
    );

    for (final (title, glyph) in [
      ('Restored code server', AppIcons.mcpCode),
      ('Restored docs server', AppIcons.mcpDocs),
    ]) {
      expect(logoIn(tester, tileOf(title)), isNull, reason: title);
      expect(
        find.descendant(of: tileOf(title), matching: find.byIcon(glyph)),
        findsOneWidget,
        reason: '$title keeps the glyph it had before the logos',
      );
    }
    // The real built-in rows still lead with their logos.
    expect(logoIn(tester, tileOf('Context7')), _context7Logo);
    expect(logoIn(tester, tileOf('GitHub')), _githubLogo);
  });

  testWidgets('the logos are drawn, not blank: Context7 as its green badge, '
      'GitHub in the icon colour, on a light and a dark window', (
    tester,
  ) async {
    for (final theme in [ThemeData.light(), ThemeData.dark()]) {
      await pumpSettings(tester, theme: theme);
      Finder pictureIn(String title) =>
          find.descendant(of: tileOf(title), matching: find.byType(SvgPicture));

      // Just inside a logo's left edge, level with its middle: clear of the
      // brackets on Context7's badge, on the body of GitHub's disc.
      Offset inside(String title) {
        final rect = tester.getRect(pictureIn(title));
        return Offset(rect.left + 2, rect.center.dy);
      }

      expect(
        await pixelAt(tester, inside('Context7')),
        const Color(0xFF059669),
        reason: 'the badge is the brand green on ${theme.brightness} too',
      );
      final tint = IconTheme.of(tester.element(pictureIn('GitHub'))).color!;
      expect(
        (await pixelAt(tester, inside('GitHub'))).toARGB32(),
        tint.toARGB32(),
        reason: 'the mark is the icon colour on ${theme.brightness}',
      );
      await tester.pumpWidget(const SizedBox());
    }
  });

  for (final (id, logo) in [
    ('context7', _context7Logo),
    ('github', _githubLogo),
  ]) {
    testWidgets("$id's page leads its header with the same logo", (
      tester,
    ) async {
      final router = await pumpSettings(tester);
      unawaited(router.push('${McpServersScreen.route}/server/$id'));
      await settle(tester);

      expect(logoIn(tester, find.byType(McpServerTile)), logo);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("GitHub's one-colour mark takes the icon colour in each theme; "
      "Context7's icon keeps its own", (tester) async {
    final tints = <ColorFilter?>[];
    final iconColors = <Color?>[];
    for (final theme in [ThemeData.light(), ThemeData.dark()]) {
      await pumpSettings(tester, theme: theme);
      final github = find.descendant(
        of: tileOf('GitHub'),
        matching: find.byType(SvgPicture),
      );
      final context7 = find.descendant(
        of: tileOf('Context7'),
        matching: find.byType(SvgPicture),
      );
      tints.add(tester.widget<SvgPicture>(github).colorFilter);
      iconColors.add(IconTheme.of(tester.element(github)).color);
      expect(
        tester.widget<SvgPicture>(context7).colorFilter,
        isNull,
        reason: 'Context7 is drawn in its own colours',
      );
      await tester.pumpWidget(const SizedBox());
    }
    expect(iconColors[0], isNot(iconColors[1]), reason: 'the themes differ');
    for (var i = 0; i < 2; i++) {
      expect(
        tints[i],
        ColorFilter.mode(iconColors[i]!, BlendMode.srcIn),
        reason: 'theme $i: the mark reads as the glyph beside it would',
      );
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

/// Lets real I/O finish (the database, then the SVG assets), then a pushed
/// page's transition.
Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 150)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}
