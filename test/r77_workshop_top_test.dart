import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_layout.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/quiet_notice.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/side_app.dart' as side;

/// Round 77: the owner's requests of 2026-11-17 for the Workshop. The
/// Working on line is drawn as Chat's Incognito note (1), and the options
/// bar, the model button and the Conversation/Changes tabs are as far apart
/// as the eye measures them (2).

/// No helper turn is asked for here.
class _Llm extends Fake implements LlmService {}

/// Attachments written under a temporary app directory.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

const _phone = Size(390, 844);
const _phoneOnSide = Size(844, 390);
const _desktop = Size(1280, 800);

final _en = lookupAppLocalizations(const Locale('en'));

void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  late AppDatabase db;
  late Directory root;
  final containers = <ProviderContainer>[];

  setUp(() async {
    root = Directory.systemTemp.createTempSync('r77-workshop');
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    db = AppDatabase(NativeDatabase.memory());
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'm1',
        displayName: 'M1',
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
  });

  tearDown(() async {
    for (final c in containers) {
      c.dispose();
    }
    containers.clear();
    await db.close();
    ActivityRegistry.instance.reset();
    root.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  /// A new Workshop session in a [size] window, in the app's theme: the
  /// tool's ([inTab]) or Edit with AI's page, [unified] where it can split,
  /// at Text size [textSize].
  Future<ProviderContainer> open(
    WidgetTester tester, {
    Size size = _phone,
    bool inTab = true,
    bool unified = false,
    double textSize = UiTextSizeNotifier.defaultSize,
    Locale locale = const Locale('en'),
    Widget? screen,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
      ],
    );
    containers.add(c);
    await tester.runAsync(() async {
      final settings = c.read(settingsRepoProvider);
      await settings.setBool('workshop.introSeen', true);
      await settings.setBool('workshop.unifiedView', unified);
      await c.read(workshopUnifiedViewProvider.notifier).load();
      await c.read(uiTextSizeProvider.notifier).set(textSize);
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        screen ?? WorkshopScreen(inTab: inTab),
        locale: locale,
        // The app's theme at that size, as the app builds it.
        theme: AppTheme.light(themeSize: textSize),
      ),
    );
    await settle(tester);
    return c;
  }

  Finder notice() => find.ancestor(
    of: find.textContaining(_en.workshopWorkingOn('')),
    matching: find.byType(QuietNotice),
  );

  group('1: Working on, drawn as Chat\'s Incognito note', () {
    for (final size in [_phone, _phoneOnSide, _desktop]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()}: the note\'s '
          'tint, sign, words and place over the box', (tester) async {
        await open(tester, size: size);
        expect(notice(), findsOneWidget);
        final note = tester.widget<QuietNotice>(notice());
        // The Workshop's sign, filled as Incognito's is while it is on.
        expect(note.icon, AppIcons.workshopSelected);
        expect(note.trailingIcon, AppIcons.dropdown);
        expect(note.maxLines, 1);
        expect(note.textAlign, TextAlign.center);

        final theme = Theme.of(tester.element(notice()));
        final colors = theme.colorScheme;
        final fill = tester.widget<Material>(
          find.descendant(of: notice(), matching: find.byType(Material)).first,
        );
        expect(fill.color, colors.secondaryContainer);
        expect(fill.borderRadius, BorderRadius.circular(AppRadius.sm));
        final words = tester.widget<Text>(
          find.descendant(of: notice(), matching: find.byType(Text)),
        );
        expect(words.style?.color, colors.onSecondaryContainer);
        expect(words.style?.fontWeight, FontWeight.w500);
        expect(words.style?.fontSize, theme.textTheme.bodyMedium?.fontSize);
        expect(words.overflow, TextOverflow.ellipsis);

        // Right over the box, as Chat's note, inside its 8 px sides, the
        // words on the box's centre line.
        final pill = tester.getRect(notice());
        final box = tester.getRect(find.byType(ChatInputBar));
        expect(pill.bottom, box.top);
        expect(pill.left, greaterThanOrEqualTo(box.left + AppSpacing.sm));
        expect(pill.center.dx, closeTo(box.center.dx, 0.5));
        final text = tester.getRect(
          find.descendant(of: notice(), matching: find.byType(Text)),
        );
        expect(text.center.dx, closeTo(box.center.dx, 0.5));
      });
    }

    testWidgets('a long name stays on one line, cut, inside the box\'s sides', (
      tester,
    ) async {
      await open(
        tester,
        size: const Size(320, 640),
        textSize: UiTextSizeNotifier.maxSize,
        screen: WorkshopScreen.forAgent(
          draft: const Agent(
            id: 'draft',
            name: 'A coach for the IELTS speaking test, part two',
            surface: AgentSurface.chat,
          ),
        ),
      );
      final pill = tester.getRect(notice());
      final box = tester.getRect(find.byType(ChatInputBar));
      expect(pill.left, greaterThanOrEqualTo(box.left + AppSpacing.sm - 0.01));
      expect(pill.right, lessThanOrEqualTo(box.right - AppSpacing.sm + 0.01));
      final words = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.descendant(of: notice(), matching: find.byType(Text)),
          matching: find.byType(RichText),
        ),
      );
      // Cut on its one line, and as tall as that line.
      expect(words.maxLines, 1);
      expect(words.didExceedMaxLines, isTrue);
      expect(
        words.size.height,
        closeTo(words.getFullHeightForCaret(TextPosition(offset: 0)), 0.5),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap anywhere on it, its sign too, opens the chooser', (
      tester,
    ) async {
      await open(tester);
      expect(find.text(_en.workshopChooseTarget), findsNothing);
      await tester.tap(
        find.descendant(
          of: notice(),
          matching: find.byIcon(AppIcons.workshopSelected),
        ),
      );
      await settle(tester);
      expect(find.text(_en.workshopChooseTarget), findsOneWidget);
    });

    testWidgets('a button to a screen reader, named, with its tooltip', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await open(tester);
      final data = tester
          .getSemantics(
            find.descendant(of: notice(), matching: find.byType(InkWell)),
          )
          .getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(ui.SemanticsAction.tap), isTrue);
      expect(data.tooltip, _en.workshopChooseTarget);
      expect(data.label, contains(_en.workshopWorkingOn(_en.workshopNewAgent)));
      handle.dispose();
    });

    testWidgets('over an editor it only says, the note as Chat\'s', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await open(tester, inTab: false);
      final note = tester.widget<QuietNotice>(notice());
      expect(note.icon, AppIcons.workshopSelected);
      expect(note.onTap, isNull);
      expect(note.trailingIcon, isNull);
      expect(
        find.descendant(of: notice(), matching: find.byType(InkWell)),
        findsNothing,
      );
      final data = tester
          .getSemantics(
            find.descendant(of: notice(), matching: find.byType(Text)),
          )
          .getSemanticsData();
      expect(data.flagsCollection.isButton, isFalse);
      expect(data.hasAction(ui.SemanticsAction.tap), isFalse);
      handle.dispose();
    });
  });

  group('2: the options, the model and the tabs equally apart', () {
    // As drawn: the options' cells or the folded button's icon's ink (the
    // candlestick fills rows 4 to 20 of its 24-unit grid), the model's
    // label (its button has no fill), the tabs' outline, 4 px inside the
    // segmented button's 48 px target.
    (double, double) gaps(WidgetTester tester) {
      final bar = find.byType(AppBar);
      final cells = find.descendant(
        of: find.descendant(of: bar, matching: find.byType(CapabilityBar)),
        matching: find.byType(Row),
      );
      double configBottom;
      if (cells.evaluate().isNotEmpty) {
        configBottom = tester.getRect(cells.first).bottom;
      } else {
        final icon = tester.getRect(
          find.descendant(
            of: find.descendant(
              of: bar,
              matching: find.byType(FoldedCapabilityButton),
            ),
            matching: find.byType(Icon),
          ),
        );
        configBottom = icon.bottom - icon.height * 4 / 24;
      }
      final label = tester.getRect(
        find.descendant(
          of: find.byType(ScrollableModelBar),
          matching: find.byType(RichText),
        ),
      );
      final tabs = tester.getRect(find.byType(SegmentedButton<bool>));
      return (label.top - configBottom, tabs.top + 4 - label.bottom);
    }

    for (final textSize in [
      UiTextSizeNotifier.defaultSize,
      UiTextSizeNotifier.maxSize,
    ]) {
      for (final (size, unified) in [
        (_phone, false),
        (_phoneOnSide, false),
        (_desktop, true),
      ]) {
        testWidgets('${size.width.toInt()}x${size.height.toInt()} at Text '
            'size ${textSize.toInt()}', (tester) async {
          await open(tester, size: size, unified: unified, textSize: textSize);
          final (configToModel, modelToTabs) = gaps(tester);
          expect(configToModel, greaterThan(0));
          expect(modelToTabs, closeTo(configToModel, 0.01));
          // The tabs' target stays clear of the model's.
          final model = tester.getRect(find.byType(ScrollableModelBar));
          final tabs = tester.getRect(find.byType(SegmentedButton<bool>));
          expect(tabs.top, greaterThanOrEqualTo(model.bottom));
        });
      }
    }

    testWidgets('at system text x2 and Text size 20 too', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(tester, size: _phoneOnSide, textSize: 20);
      final (configToModel, modelToTabs) = gaps(tester);
      expect(modelToTabs, closeTo(configToModel, 0.01));
    });

    testWidgets('the split layout keeps Chat\'s header, with no tabs', (
      tester,
    ) async {
      await open(tester, size: _desktop);
      expect(find.byType(SegmentedButton<bool>), findsNothing);
      final bars = tester.widget<ToolHeaderBars>(find.byType(ToolHeaderBars));
      expect(
        tester.getRect(find.byType(AppBar)).height,
        bars.preferredSize.height,
      );
    });
  });

  // Last in the file: they load the fonts the app draws with.
  group('2: with real fonts', () {
    setUpAll(() => loadRealFonts(materialIcons: true));

    // The tabs take from the room under them what they take above past
    // 8 px, so a short window keeps the room it had: on a phone on its side
    // (430 × 390, the app's shell and bars) a new session's page still
    // reaches its footer, the box and Working on onstage, as before the
    // gaps were made equal (r76 CHAT-41 line 2 types in that box).
    testWidgets('430x390: the box and Working on stay onstage', (tester) async {
      final c = await side.pumpApp(
        tester,
        size: const Size(430, 390),
        padding: const FakeViewPadding(top: 24, bottom: 24),
        seed: (c) => c
            .read(providerRepoProvider)
            .upsertModel(
              const ent.Model(
                id: 'm1',
                providerId: 'p1',
                apiName: 'gpt-test',
                displayName: 'GPT Test',
                caps: ent.ModelCapabilities(vision: true, tools: true),
                tagIds: [],
              ),
            ),
      );
      await side.go(tester, c, '/workshop');
      expect(find.byType(SegmentedButton<bool>), findsOneWidget);
      final row = find
          .ancestor(
            of: find.byType(SegmentedButton<bool>),
            matching: find.byType(Padding),
          )
          .first;
      expect(
        tester.getSize(row).height,
        lessThanOrEqualTo(kMinInteractiveDimension + 2 * AppSpacing.sm),
      );
      expect(find.byType(EditableText), findsOneWidget);
      expect(find.textContaining(_en.workshopWorkingOn('')), findsOneWidget);
    });

    testWidgets('the folded options icon fills rows 4 to 20 of its 24-unit '
        'grid, as the gaps take it', (tester) async {
      tester.view.physicalSize = const Size(240, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: ColoredBox(
            color: Color(0xFFFFFFFF),
            child: Align(
              alignment: Alignment.topLeft,
              child: Icon(
                AppIcons.modelSettings,
                size: 240,
                color: Color(0xFF000000),
              ),
            ),
          ),
        ),
      );
      final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
      final rows = await tester.runAsync(() async {
        final image = await layer.toImage(const Rect.fromLTWH(0, 0, 240, 240));
        final data = (await image.toByteData())!;
        image.dispose();
        return [
          for (var y = 0; y < 240; y++)
            if ([
              for (var x = 0; x < 240; x++) data.getUint8((y * 240 + x) * 4),
            ].any((red) => red < 128))
              y,
        ];
      });
      expect(rows!.first, 40);
      expect(rows.last + 1, 200);
    });
  });
}
