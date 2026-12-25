import 'dart:io';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/features/settings/unused_speech_models_section.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/tag_content_palette.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/history_drawer_page.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestSpeech;
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// The owner's MENU-2 A note, answered for the whole app (2026-11-19):
/// "the delete buttons should always be in red color, so user can notice
/// it's a high risk action". Every action named Delete is drawn in the
/// theme's error red, light and dark: the history rows of Chat, Draw, Call
/// and Scribe, and an unused speech model's Delete. Rename, beside the
/// history Deletes, keeps its grey, and so does a tag chip's × in Manage
/// tags, which already asks (the owner's answer). On the open history row's
/// highlight the red reads 4.5:1: a slightly darker red in light, the same
/// red in dark (the owner's answer). The ⋮ menus' red Delete is
/// test/r86_agents_menu_test.dart's and test/r86_workshop_menu_test.dart's.
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  ThemeData themeOf(Brightness b) =>
      b == Brightness.light ? AppTheme.light() : AppTheme.dark();

  Future<void> host(
    WidgetTester tester,
    Widget screen,
    List<Override> overrides,
    Brightness b,
    Locale locale, {
    bool drawer = false,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(container, screen, theme: themeOf(b), locale: locale),
    );
    await tester.pump();
    if (drawer) {
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      for (
        var i = 0;
        i < 50 && find.byType(HistoryDetailLine).evaluate().length < 2;
        i++
      ) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(seconds: 1));
    } else {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
    }
    expect(tester.takeException(), isNull);
  }

  /// The colour [button]'s icon glyph is painted in.
  Color? glyph(WidgetTester tester, Finder button) => tester
      .widget<RichText>(
        find.descendant(
          of: find.descendant(of: button, matching: find.byType(Icon)),
          matching: find.byType(RichText),
        ),
      )
      .text
      .style
      ?.color;

  /// The icon buttons whose tooltip starts with [prefix].
  Finder buttonsNamed(String prefix) => find.byWidgetPredicate(
    (w) => w is IconButton && (w.tooltip ?? '').startsWith(prefix),
  );

  /// The open row's highlight under [button], if it is on one: the nearest
  /// see-through fill of a box around it.
  Color? highlightUnder(WidgetTester tester, Finder button) {
    for (final e
        in find
            .ancestor(of: button, matching: find.byType(DecoratedBox))
            .evaluate()) {
      final d = (e.widget as DecoratedBox).decoration;
      if (d is BoxDecoration && d.color != null) {
        return d.color!.a < 1 ? d.color : null;
      }
    }
    return null;
  }

  /// Each history row's Delete is red, the theme's error red off the open
  /// row; on the open row's highlight a red that reads 4.5:1 there (in
  /// light a slightly darker one); its Rename keeps the grey.
  void expectHistoryRows(
    WidgetTester tester,
    AppLocalizations l10n,
    Brightness b,
  ) {
    final theme = themeOf(b);
    final red = theme.colorScheme.error;
    final drawer = AppColors.surface(b);
    final deletes = buttonsNamed(l10n.historyDeleteNamed(''));
    final renames = buttonsNamed(l10n.historyRenameNamed(''));
    expect(deletes, findsAtLeast(2));
    var open = 0;
    for (final e in deletes.evaluate()) {
      final button = find.byWidget(e.widget);
      final colour = glyph(tester, button)!;
      final highlight = highlightUnder(tester, button);
      final background = highlight == null
          ? drawer
          : Color.alphaBlend(highlight, drawer);
      final ratio = _contrast(colour, background);
      // ignore: avoid_print
      print(
        'RATIO ${b.name} ${highlight == null ? 'row' : 'open row'}: '
        '${ratio.toStringAsFixed(2)} ($colour)',
      );
      expect(ratio, greaterThanOrEqualTo(4.5), reason: 'Delete reads 4.5:1');
      expect(_isRed(colour), isTrue, reason: 'Delete is red: $colour');
      // The theme red where it reads 4.5:1, else the fewest 5% steps
      // toward the ink that do: one step, #BD2728, on the light highlight.
      expect(
        colour,
        _fewestSteps(theme, background),
        reason: 'the red with the fewest steps that reads 4.5:1',
      );
      if (highlight == null) {
        expect(colour, red, reason: 'the theme red off the open row');
      } else {
        open++;
        if (b == Brightness.light) {
          expect(colour, isNot(red), reason: 'darker on the light highlight');
          expect(
            _contrast(red, background),
            lessThan(4.5),
            reason: 'one step less reads under 4.5:1',
          );
        } else {
          expect(colour, red, reason: 'dark keeps the red');
        }
      }
    }
    expect(open, 1, reason: 'one open row');
    for (final e in renames.evaluate()) {
      expect(
        glyph(tester, find.byWidget(e.widget)),
        AppColors.secondaryText(b),
        reason: 'Rename stays grey',
      );
    }
  }

  for (final b in Brightness.values) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      final run = '${b.name}, ${locale.languageCode}';

      testWidgets('Chat History: each row\'s Delete is red ($run)', (
        tester,
      ) async {
        await host(
          tester,
          const Scaffold(drawer: HistoryDrawer()),
          [
            chatControllerProvider.overrideWith(_Chat.new),
            sessionsControllerProvider.overrideWith(_Sessions.new),
          ],
          b,
          locale,
          drawer: true,
        );
        expectHistoryRows(tester, l10n, b);
      });

      testWidgets('Draw History: each row\'s Delete is red ($run)', (
        tester,
      ) async {
        await host(
          tester,
          const Scaffold(drawer: DrawHistoryDrawer()),
          [
            drawControllerProvider.overrideWith(_Draw.new),
            drawHistoryProvider.overrideWith(_DrawHistory.new),
          ],
          b,
          locale,
          drawer: true,
        );
        expectHistoryRows(tester, l10n, b);
      });

      testWidgets('Call History: each row\'s Delete is red ($run)', (
        tester,
      ) async {
        final speech = TestSpeech(db);
        addTearDown(speech.events.close);
        await tester.runAsync(() async {
          for (final (i, age) in _ages.indexed) {
            await CallRepo(db).saveSession(
              sessionId: 'c$i',
              language: 'en',
              turns: [CallTurn(id: 'c$i-u', role: Role.user, text: 'Hello')],
            );
            await db.customStatement(
              'UPDATE call_sessions SET updated_at = ? WHERE id = ?',
              [_at(age), 'c$i'],
            );
          }
        });
        await host(
          tester,
          const CallScreen(),
          [
            callProvider.overrideWith(_Call.new),
            speechServiceProvider.overrideWithValue(speech),
          ],
          b,
          locale,
          drawer: true,
        );
        expectHistoryRows(tester, l10n, b);
      });

      testWidgets('Scribe: a note\'s Delete is red ($run)', (tester) async {
        await host(
          tester,
          const ScribeScreen(),
          [scribeControllerProvider.overrideWith(_Scribe.new)],
          b,
          locale,
        );
        expect(buttonsNamed(l10n.historyDeleteNamed('')), findsOneWidget);
        expect(
          glyph(tester, buttonsNamed(l10n.historyDeleteNamed(''))),
          themeOf(b).colorScheme.error,
        );
        expect(
          glyph(tester, buttonsNamed(l10n.historyRenameNamed(''))),
          AppColors.secondaryText(b),
          reason: 'Rename stays grey',
        );
      });

      testWidgets('Settings › Voice: an unused model\'s Delete is red ($run)', (
        tester,
      ) async {
        await host(
          tester,
          const Scaffold(body: UnusedSpeechModelsSection(retired: {})),
          [
            unusedSpeechModelsProvider.overrideWith(
              (ref) async => [
                UnusedSpeechModel(
                  subpath: 'speech_models/archive-folder',
                  modelId: 'retired-test',
                  sizeBytes: 1024,
                  directory: Directory('/unused'),
                ),
              ],
            ),
          ],
          b,
          locale,
        );
        final delete = findTooltip(l10n.modelActionDelete);
        expect(delete, findsWidgets);
        expect(glyph(tester, delete.first), themeOf(b).colorScheme.error);
      });

      testWidgets('Manage tags: a tag\'s ×, which already asks, stays grey '
          '($run)', (tester) async {
        await tester.binding.setSurfaceSize(const Size(800, 2400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await host(
          tester,
          const ProvidersScreen(),
          [
            secureKeyStoreProvider.overrideWithValue(_Store()),
            speechCatalogProvider.overrideWith((ref) async => const []),
            ocrCatalogProvider.overrideWith((ref) async => const []),
          ],
          b,
          locale,
        );
        final element = tester.element(find.byType(ProvidersScreen));
        await tester.runAsync(
          () => ProviderScope.containerOf(element)
              .read(providersControllerProvider.notifier)
              .createTag('Doomed', TagContentPalette.providerChoices.first),
        );
        await tester.pumpAndSettle();
        await tester.tap(findTooltip(l10n.providerManageTags));
        await tester.pumpAndSettle();
        final chip = find.widgetWithText(TagPill, 'Doomed');
        expect(chip, findsOneWidget);
        // Its delete (×), named "Delete Doomed", in Manage tags' editor
        // sheet (owner, 2026-11-20, PILL-4 B).
        await tester.tap(findTooltip(l10n.providerEditTags));
        await tester.pumpAndSettle();
        final delete = findTooltip(l10n.deleteNamed('Doomed'));
        expect(delete, findsOneWidget);
        // The one Delete that isn't red (the owner's answer, 2026-11-19).
        expect(glyph(tester, delete), isNot(themeOf(b).colorScheme.error));
        expect(_isRed(glyph(tester, delete)!), isFalse);
      });
    }
  }

  // The OCR and voice models' Delete model was red before the every-Delete
  // rule and stays red: the error red at rest, 4.5:1 on its card.
  for (final b in Brightness.values) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      for (final kind in const ['voice', 'OCR']) {
        testWidgets('$kind Delete model is the theme red at rest '
            '(${b.name}, ${locale.languageCode})', (tester) async {
          OrtSupport.debugOverride(true);
          addTearDown(() => OrtSupport.debugOverride(null));
          final sense = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;
          final ocr = OcrModelCatalog.ppOcrV6;
          ModelDownload ready(String id) => ModelDownload(
            modelId: id,
            downloadUrl: '',
            status: ModelDownloadStatus.ready,
          );
          await host(
            tester,
            Scaffold(
              body: SingleChildScrollView(
                child: kind == 'voice'
                    ? const VoiceModelsSection()
                    : const OcrModelsSection(),
              ),
            ),
            [
              unusedSpeechModelsProvider.overrideWith((ref) async => const []),
              speechCatalogProvider.overrideWith(
                (ref) async => [
                  CatalogEntry(model: sense, download: ready(sense.id)),
                ],
              ),
              ocrCatalogProvider.overrideWith(
                (ref) async => [
                  OcrCatalogEntry(model: ocr, download: ready(ocr.id)),
                ],
              ),
              ocrInstallReadinessProvider.overrideWith(
                (ref) async => const ModelReadinessState.ready(),
              ),
              modelDownloadCoordinatorProvider.overrideWith(_Downloads.new),
            ],
            b,
            locale,
          );
          final delete = find.ancestor(
            of: find.byIcon(AppIcons.delete),
            matching: find.byType(IconButton),
          );
          expect(delete, findsOneWidget);
          expect(
            tester.widget<IconButton>(delete).tooltip,
            l10n.modelActionDelete,
          );
          final red = themeOf(b).colorScheme.error;
          final colour = glyph(tester, delete)!;
          expect(colour, red);
          expect(
            _contrast(colour, AppColors.surface(b)),
            greaterThanOrEqualTo(4.5),
          );
        });
      }
    }
  }

  // Every other background a red Delete sits on, where it is the theme's
  // error red: the ⋮ menus' panel (raised grey in dark), the cards and rows
  // on the surface grey (Scribe's notes, the model rows, Delete all data,
  // an unused model), and the page itself (the MCP server's Delete server).
  for (final b in Brightness.values) {
    test('the theme red reads 4.5:1 on its other backgrounds (${b.name})', () {
      final theme = themeOf(b);
      final red = theme.colorScheme.error;
      for (final (name, background) in [
        ('⋮ menu panel', theme.menuTheme.style!.backgroundColor!.resolve({})!),
        ('surface (cards, rows)', AppColors.surface(b)),
        ('page', AppColors.canvas(b)),
      ]) {
        final ratio = _contrast(red, background);
        // ignore: avoid_print
        print('RATIO ${b.name} $name: ${ratio.toStringAsFixed(2)}');
        expect(ratio, greaterThanOrEqualTo(4.5), reason: name);
      }
    });
  }
}

/// The WCAG contrast ratio of two opaque colours.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return ((la > lb ? la : lb) + 0.05) / ((la > lb ? lb : la) + 0.05);
}

/// The theme red moved toward the ink in the fewest 5% steps that read
/// 4.5:1 on [background] (none where the red already does).
Color _fewestSteps(ThemeData theme, Color background) {
  final red = theme.colorScheme.error;
  for (var step = 0; step <= 20; step++) {
    final c = Color.lerp(red, theme.colorScheme.onSurface, step / 20)!;
    if (_contrast(c, background) >= 4.5) return c;
  }
  return theme.colorScheme.onSurface;
}

/// Whether [c] is a red: its hue within 20° of red, and saturated.
bool _isRed(Color c) {
  final hsl = HSLColor.fromColor(c);
  return (hsl.hue <= 20 || hsl.hue >= 340) && hsl.saturation > 0.4;
}

class _Downloads extends ModelDownloadCoordinator {
  @override
  Map<String, ModelDownloadState> build() {
    super.build();
    return const {};
  }
}

final _now = DateTime.now();
const _ages = [Duration.zero, Duration(hours: 3), Duration(days: 2)];
int _at(Duration age) => _now.subtract(age).millisecondsSinceEpoch;

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => 's1';
}

class _Sessions extends SessionsController {
  @override
  Future<List<SessionRow>> build() async => [
    for (final (i, age) in _ages.indexed)
      SessionRow(
        id: 's$i',
        title: 'Visit $i',
        createdAt: _at(age),
        updatedAt: _at(age),
      ),
  ];
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState();
  @override
  String get currentSessionId => 'd1';
}

class _DrawHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => [
    for (final (i, age) in _ages.indexed)
      DrawSessionEntry(
        sessionId: 'd$i',
        title: 'Visit $i',
        imageCount: 1,
        updatedAt: _at(age),
        thumbnailId: '',
      ),
  ];
}

class _Call extends CallController {
  @override
  CallState build() => const CallState();
  @override
  Future<void> start({String language = 'en'}) async {}
  @override
  String? get currentSessionId => 'c1';
}

class _Scribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'plain',
        input: 'Meeting notes',
        title: 'Plain',
        titleEdited: true,
        expanded: false,
      ),
    ],
  );
}

class _Store implements SecureKeyStore {
  @override
  Future<String?> read(String ref) async => null;
  @override
  Future<void> write(String ref, String secret) async {}
  @override
  Future<void> delete(String ref) async {}
  @override
  Future<bool> has(String ref) async => false;
}
