import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/providers/provider_test_button.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/settings/unused_speech_models_section.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The owner's recommended options for the tenth review's Settings cards
/// (2026-11-11, SET-33.1 to SET-33.12, SET-33.16, SET-33.18, SET-33.19): what
/// lines up with what, where a value wraps and what a hint says.
///
/// Drawn with Roboto and Noto Sans CJK SC, as on a phone
/// (support/real_fonts.dart): the test font draws every glyph a full em wide,
/// so widths and wraps would not be a device's.
/// The pumps are top-level so a render harness can reuse them.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

/// The app's light theme at Buddy's Text size [themeSize], every text role
/// drawn in Roboto with Noto Sans CJK SC for Chinese.
ThemeData setBTheme({double themeSize = UiTextSizeNotifier.defaultSize}) {
  final t = AppTheme.light(themeSize: themeSize);
  const cjk = ['Noto Sans CJK SC'];
  TextStyle? r(TextStyle? s) =>
      s?.copyWith(fontFamily: 'Roboto', fontFamilyFallback: cjk);
  return t.copyWith(
    textTheme: t.textTheme.apply(fontFamily: 'Roboto', fontFamilyFallback: cjk),
    primaryTextTheme: t.primaryTextTheme.apply(
      fontFamily: 'Roboto',
      fontFamilyFallback: cjk,
    ),
    appBarTheme: t.appBarTheme.copyWith(
      titleTextStyle: r(t.appBarTheme.titleTextStyle),
    ),
    listTileTheme: t.listTileTheme.copyWith(
      titleTextStyle: r(t.listTileTheme.titleTextStyle),
      subtitleTextStyle: r(t.listTileTheme.subtitleTextStyle),
    ),
  );
}

/// A [width]×[height] window at OS text [scale].
void setBWindow(
  WidgetTester tester, {
  required double width,
  double height = 900,
  double scale = 1,
}) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (scale != 1) {
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }
}

/// An in-memory database and a container over it, both torn down.
ProviderContainer setBContainer({List<Override> overrides = const []}) {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final container = ProviderContainer(
    overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
  );
  addTearDown(container.dispose);
  return container;
}

Future<AppLocalizations> setBL10n(Locale locale) =>
    AppLocalizations.delegate.load(locale);

/// The vertical tops of [text]'s lines, one per line.
List<double> lineTops(WidgetTester tester, Finder text) {
  final p = tester.renderObject<RenderParagraph>(text);
  final length = p.text.toPlainText().length;
  final tops = <double>{
    for (final box in p.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: length),
      boxHeightStyle: ui.BoxHeightStyle.max,
    ))
      box.top,
  };
  return tops.toList()..sort();
}

/// The global rect of [text]'s characters [start] to [end].
Rect glyphRect(WidgetTester tester, Finder text, int start, int end) {
  final p = tester.renderObject<RenderParagraph>(text);
  final boxes = p.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: end),
  );
  var rect = boxes.first.toRect();
  for (final b in boxes.skip(1)) {
    rect = rect.expandToInclude(b.toRect());
  }
  return rect.shift(p.localToGlobal(Offset.zero));
}

Finder richTextOf(Finder text) =>
    find.descendant(of: text, matching: find.byType(RichText)).first;

// ---- SET-33.1: Browse ----

const browseProvider = ent.Provider(
  id: 'openai',
  name: 'OpenAI',
  kind: ProviderKind.openai,
  baseUrl: 'https://api.openai.com/v1',
  keyRef: 'k-openai',
);

/// A provider's Browse with GPT-4.1 and GPT Image already added and three
/// models not yet added.
Future<void> pumpBrowse(
  WidgetTester tester, {
  required double width,
  double scale = 1,
}) async {
  setBWindow(tester, width: width, height: 800, scale: scale);
  await tester.pumpWidget(
    l10nHost(
      BrowseModelsDialog(
        provider: browseProvider,
        existing: const {'gpt-4.1', 'gpt-image-1'},
        fetch: (_) async => [
          'gpt-4.1',
          'gpt-image-1',
          'gpt-4o',
          'o3',
          'o4-mini',
        ],
        onAdd: (_) async {},
      ),
      theme: setBTheme(),
      scaffold: true,
    ),
  );
  await tester.pumpAndSettle();
}

// ---- SET-33.2: Test connection ----

/// Test connection in the Add provider dialog's start-aligned column, as wide
/// as the dialog gives it on a 320 px phone (x 48 to 264), at OS text
/// [scale].
Future<void> pumpTestConnection(WidgetTester tester, {double scale = 2}) async {
  setBWindow(tester, width: 320, height: 640, scale: scale);
  await tester.pumpWidget(
    l10nHost(
      Center(
        child: SizedBox(
          width: 216,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ConnectionTestAction(busy: false, onTest: () {}, onStop: () {}),
            ],
          ),
        ),
      ),
      theme: setBTheme(),
      scaffold: true,
    ),
  );
  await tester.pumpAndSettle();
}

// ---- SET-33.3: Speakers header ----

const sixSpeakers = [
  Speaker(
    name: 'Alloy',
    voiceId: 'alloy',
    gender: SpeakerGender.female,
    description: '',
  ),
  Speaker(
    name: 'Ash',
    voiceId: 'ash',
    gender: SpeakerGender.male,
    description: '',
  ),
  Speaker(
    name: 'Coral',
    voiceId: 'coral',
    gender: SpeakerGender.female,
    description: '',
  ),
  Speaker(
    name: 'Echo',
    voiceId: 'echo',
    gender: SpeakerGender.male,
    description: '',
  ),
  Speaker(
    name: 'Sage',
    voiceId: 'sage',
    gender: SpeakerGender.female,
    description: '',
  ),
  Speaker(
    name: 'Verse',
    voiceId: 'verse',
    gender: SpeakerGender.male,
    description: '',
  ),
];

/// The Edit speech model dialog's Speakers block, six speakers saved, on a
/// [width] phone.
Future<void> pumpSpeakers(WidgetTester tester, {required double width}) async {
  setBWindow(tester, width: width, height: 900);
  final container = setBContainer();
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      FormDialog(
        title: 'Edit speech model',
        submitLabel: 'Save',
        cancelLabel: 'Cancel',
        onSubmit: () async {},
        children: const [
          SpeakersBlock(modelId: 'voices', initialSpeakers: sixSpeakers),
        ],
      ),
      theme: setBTheme(),
      scaffold: true,
    ),
  );
  await tester.pumpAndSettle();
}

// ---- SET-33.4: Unused models on disk ----

/// Unused models on disk with two leftover model folders, as on the speech
/// page (24 px page padding).
Future<void> pumpUnused(WidgetTester tester) async {
  setBWindow(tester, width: 390, height: 844);
  final container = setBContainer(
    overrides: [
      unusedSpeechModelsProvider.overrideWith(
        (ref) async => [
          UnusedSpeechModel(
            subpath: 'speech_models/whisper-small-old',
            sizeBytes: 240 * 1024 * 1024,
            directory: Directory('/unused/whisper-small-old'),
          ),
          UnusedSpeechModel(
            subpath: 'speech_models/kokoro-v0',
            sizeBytes: 310 * 1024 * 1024,
            directory: Directory('/unused/kokoro-v0'),
          ),
        ],
      ),
    ],
  );
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      const SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: 24),
        child: UnusedSpeechModelsSection(),
      ),
      theme: setBTheme(),
      scaffold: true,
    ),
  );
  await tester.pumpAndSettle();
}

// ---- SET-33.5 to SET-33.7: Voice & speech ----

/// An OpenAI-compatible speech provider with one read-aloud model.
const voiceProvider = ent.Provider(
  id: 'p-tts',
  name: 'OpenAI',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://speech.example.com',
  extraHeaders: {'x-voice-vendor': 'openai'},
  keyRef: 'k-p-tts',
  enabled: true,
);
const voiceModel = ent.Model(
  id: 'm-tts',
  providerId: 'p-tts',
  apiName: 'gpt-4o-mini-tts',
  displayName: 'GPT-4o mini TTS',
  kind: ModelKind.tts,
);

/// Voice & speech on a [width] window at OS text [scale]: with [readAloud]
/// the OpenAI read-aloud model above is picked (so Speaking speed shows),
/// otherwise nothing is installed and both no-model cards show. Tall, so the
/// lazy list builds every card.
Future<AppLocalizations> pumpVoice(
  WidgetTester tester, {
  required double width,
  double scale = 1,
  bool readAloud = false,
  Locale locale = const Locale('en'),
}) async {
  final dir = Directory.systemTemp.createTempSync('r26_setb_voice');
  addTearDown(() => dir.delete(recursive: true));
  PathProviderPlatform.instance = _FakePathProvider(dir.path);
  setBWindow(tester, width: width, height: 3000, scale: scale);
  final container = setBContainer();
  if (readAloud) {
    final repo = container.read(providerRepoProvider);
    await repo.upsertProvider(voiceProvider);
    await repo.upsertModel(voiceModel);
    await container
        .read(settingsRepoProvider)
        .setString(SpeechBackendResolver.kReadAloudModel, 'p-tts/m-tts');
  }
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      const VoiceSettingsScreen(),
      theme: setBTheme(),
      locale: locale,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
  return setBL10n(locale);
}

// ---- SET-33.8: Notifications ----

/// Settings › Notifications with an info, a voice input alert, an error and
/// a warning.
Future<AppLocalizations> pumpNotifications(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
}) async {
  setBWindow(tester, width: 390, height: 844);
  final container = setBContainer();
  final notices = container.read(notificationServiceProvider.notifier);
  notices.push('Saved your chat.', level: NotificationLevel.info);
  notices.missingSpeechInput('No voice input model yet.');
  notices.push('Could not reach OpenAI.', level: NotificationLevel.error);
  notices.push('Key is rate-limited.', level: NotificationLevel.warning);
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      const NotificationsScreen(),
      theme: setBTheme(),
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
  return setBL10n(locale);
}

// ---- SET-33.9, SET-33.12: General › Text size ----

/// Settings › General on a [width] window at OS text [scale], Buddy's Text
/// size [textSize], scrolled to the Text size card.
Future<AppLocalizations> pumpGeneral(
  WidgetTester tester, {
  required double width,
  double height = 844,
  double scale = 1,
  double textSize = UiTextSizeNotifier.defaultSize,
  Locale locale = const Locale('en'),
}) async {
  setBWindow(tester, width: width, height: height, scale: scale);
  final container = setBContainer();
  await tester.runAsync(
    () => container.read(uiTextSizeProvider.notifier).set(textSize),
  );
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      const GeneralSettingsScreen(),
      theme: setBTheme(themeSize: textSize),
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
  final l10n = await setBL10n(locale);
  await tester.scrollUntilVisible(
    find.text(l10n.actionResetToDefault),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  return l10n;
}

// ---- SET-33.10, SET-33.16: Navigation bar ----

/// Settings › Navigation bar over the real app and shell on a [size] window
/// under a 24 px status bar, with the bar list [visible] saved (null: a new
/// install's bar).
Future<AppLocalizations> pumpNavigationEditor(
  WidgetTester tester, {
  required Size size,
  List<String>? visible,
  Locale locale = const Locale('en'),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 24);
  tester.view.viewPadding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
  tester.platformDispatcher.localesTestValue = [locale];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  FlutterSecureStorage.setMockInitialValues({});
  final db = await returningUserDatabase();
  addTearDown(db.close);
  if (visible != null) {
    await SettingsRepo(db).setString(
      'nav.bar.config',
      jsonEncode({'visible': visible, 'hidden': <String>[]}),
    );
  }
  final container = ProviderContainer(
    overrides: [appDatabaseProvider.overrideWithValue(db)],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const BuddyApp()),
  );
  await tester.pumpAndSettle();
  unawaited(container.read(routerProvider).push('/settings/navigation'));
  await tester.pumpAndSettle();
  return setBL10n(locale);
}

Finder inNavigationEditor(Finder matching) => find.descendant(
  of: find.byType(NavigationSettingsScreen),
  matching: matching,
);

/// The − badge's centre minus its icon's centre, on the editor's bar button
/// for [id].
Offset badgeOffset(WidgetTester tester, String id) {
  final button = inNavigationEditor(
    find.byWidgetPredicate((w) => w is NavRailButton && w.item.id == id),
  );
  final icon = find.descendant(of: button, matching: find.byType(Icon)).first;
  final slot = find.ancestor(of: button, matching: find.byType(Stack)).first;
  final badge = find.descendant(
    of: slot,
    matching: find.byIcon(AppIcons.navTakeOffBar),
  );
  return tester.getCenter(badge) - tester.getCenter(icon);
}

// ---- SET-33.18: the licence pages ----

/// About, then Open-source licenses.
Future<AppLocalizations> pumpAboutAndLicences(WidgetTester tester) async {
  setBWindow(tester, width: 390, height: 844);
  final container = setBContainer();
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      const AboutSettingsScreen(),
      theme: setBTheme(),
    ),
  );
  await tester.pumpAndSettle();
  return setBL10n(const Locale('en'));
}

Future<void> openLicences(WidgetTester tester, AppLocalizations l10n) async {
  final tile = find.text(l10n.aboutLicenses);
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tap(tile);
  // The route's transition; the licence list loads in the background.
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

// ---- SET-33.19: OCR models ----

/// OCR models with PP-OCRv6's files reported damaged, in a [width] window
/// (24 px page padding, as on Providers & models).
Future<AppLocalizations> pumpOcrDamaged(
  WidgetTester tester, {
  required double width,
  Locale locale = const Locale('en'),
}) async {
  setBWindow(tester, width: width, height: 800);
  final container = setBContainer(
    overrides: [
      ocrReadinessProvider.overrideWithValue(
        const AsyncData(ModelReadinessState.corrupt()),
      ),
      ocrCatalogProvider.overrideWith(
        (ref) async => [OcrCatalogEntry(model: OcrModelCatalog.ppOcrV6)],
      ),
    ],
  );
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      const SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: 24),
        child: OcrModelsSection(),
      ),
      theme: setBTheme(),
      locale: locale,
      scaffold: true,
    ),
  );
  await tester.pumpAndSettle();
  return setBL10n(locale);
}

void main() {
  setUpAll(loadRealFonts);

  group('SET-33.1: Browse\'s ✓ and +', () {
    for (final (width, scale) in [(390.0, 1.0), (320.0, 2.0)]) {
      testWidgets('at $width px ×$scale, an added model\'s ✓ is centred '
          'where the + of the models not yet added is', (tester) async {
        await pumpBrowse(tester, width: width, scale: scale);
        double centreX(Finder f) => tester.getCenter(f).dx;
        final rows = find.byType(ListTile);
        final checks = find.descendant(
          of: rows,
          matching: find.byIcon(AppIcons.statusCheck),
        );
        final adds = find.descendant(
          of: rows,
          matching: find.byIcon(AppIcons.add),
        );
        expect(checks, findsNWidgets(2));
        expect(adds, findsNWidgets(3));
        final column = centreX(adds.first);
        for (final f in [
          ...List.generate(2, checks.at),
          ...List.generate(3, adds.at),
        ]) {
          expect(centreX(f), closeTo(column, 0.5));
        }
      });
    }
  });

  group('SET-33.2: Test connection', () {
    testWidgets('wrapped at 320 px ×2, each line is centred in the label and '
        'the button keeps the dialog\'s width', (tester) async {
      await pumpTestConnection(tester);
      final l10n = await setBL10n(const Locale('en'));
      final label = richTextOf(find.text(l10n.providerTestConnection));
      expect(lineTops(tester, label), hasLength(2), reason: 'it wraps');
      final text = l10n.providerTestConnection;
      final space = text.indexOf(' ');
      final middle = tester.getRect(label).center.dx;
      final first = glyphRect(tester, label, 0, space);
      final second = glyphRect(tester, label, space + 1, text.length);
      expect(first.center.dx, closeTo(middle, 0.5));
      expect(second.center.dx, closeTo(middle, 0.5));
      expect(tester.getSize(find.byType(OutlinedButton)).width, 216);
    });
  });

  group('SET-33.3: the Speakers header', () {
    for (final width in [320.0, 390.0, 412.0]) {
      testWidgets('at $width px the buttons end at the content\'s right edge '
          'and the title starts at its left', (tester) async {
        await pumpSpeakers(tester, width: width);
        final l10n = await setBL10n(const Locale('en'));
        final title = find.text(l10n.settingsVoiceSpeakers);
        final content = tester.getRect(
          find.ancestor(of: title, matching: find.byType(Column)).first,
        );
        final edit = findTooltip(l10n.settingsVoiceEditSpeakers);
        final buttons = tester.getRect(
          find.ancestor(of: edit, matching: find.byType(Wrap)).first,
        );
        expect(tester.getRect(title).left, closeTo(content.left, 0.5));
        expect(buttons.right, closeTo(content.right, 0.5));
        // The last button's tap target ends there too.
        expect(
          tester
              .getRect(
                find.ancestor(of: edit, matching: find.byType(IconButton)),
              )
              .right,
          closeTo(content.right, 0.5),
        );
      });
    }
  });

  group('SET-33.4: Unused models on disk', () {
    testWidgets('the cards keep the 8 px gap of the other model cards', (
      tester,
    ) async {
      await pumpUnused(tester);
      final cards = find.byType(SettingsCard);
      expect(cards, findsNWidgets(2));
      expect(
        tester.getRect(cards.at(1)).top - tester.getRect(cards.at(0)).bottom,
        closeTo(8, 0.01),
      );
    });
  });

  group('SET-33.5: Get model', () {
    for (final width in [390.0, 1280.0]) {
      testWidgets('at $width px it ends at the card\'s content edge', (
        tester,
      ) async {
        final l10n = await pumpVoice(tester, width: width);
        for (final message in [
          l10n.settingsVoiceNoInputModel,
          l10n.settingsVoiceNoReadAloudVoice,
        ]) {
          final card = find
              .ancestor(
                of: find.text(message),
                matching: find.byType(SettingsCard),
              )
              .first;
          final button = find.descendant(
            of: card,
            matching: find.byType(TextButton),
          );
          expect(
            tester.getRect(button).right,
            closeTo(tester.getRect(card).right - 16, 0.5),
            reason: message,
          );
          if (width == 390) {
            expect(
              lineTops(tester, richTextOf(find.text(message))),
              hasLength(1),
              reason: '$message fits on one line',
            );
          }
        }
      });
    }
  });

  group('SET-33.6, SET-33.7: Voice & speech columns', () {
    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets('Speaking speed starts where Read-aloud model does '
          '($locale)', (tester) async {
        final l10n = await pumpVoice(
          tester,
          width: 390,
          readAloud: true,
          locale: locale,
        );
        expect(
          tester.getRect(find.text(l10n.settingsVoiceSpeakingSpeed)).left,
          closeTo(
            tester.getRect(find.text(l10n.settingsVoiceReadAloudModel)).left,
            0.5,
          ),
        );
      });

      testWidgets('the Voice input note starts at the cards\' and section '
          'labels\' edge ($locale)', (tester) async {
        await pumpVoice(tester, width: 390, locale: locale);
        final edge = tester.getRect(find.byType(SettingsSectionLabel).first);
        expect(tester.getRect(find.byType(SettingsCard).first).left, edge.left);
        expect(tester.getRect(find.byType(Table)).left, edge.left);
      });
    }
  });

  group('SET-33.8: Notifications', () {
    testWidgets('every alert\'s title starts at the same x', (tester) async {
      final l10n = await pumpNotifications(tester);
      final lefts = [
        for (final title in [
          l10n.notificationsLevelInfo,
          l10n.settingsVoiceVoiceInput,
          l10n.notificationsLevelError,
          l10n.notificationsLevelWarning,
        ])
          tester.getRect(find.text(title).last).left,
      ];
      for (final left in lefts) {
        expect(left, closeTo(lefts.first, 0.5));
      }
    });
  });

  group('SET-33.9: Reset to default', () {
    for (final textSize in [14.0, 12.0, 10.0]) {
      testWidgets('恢复默认 starts under the hint at Text size $textSize', (
        tester,
      ) async {
        final l10n = await pumpGeneral(
          tester,
          width: 390,
          height: 1400,
          textSize: textSize,
          locale: const Locale('zh'),
        );
        expect(
          tester.getRect(find.text(l10n.actionResetToDefault)).left,
          closeTo(tester.getRect(find.text(l10n.textSizeHint)).left, 0.5),
        );
      });
    }
  });

  group('SET-33.12: the Text size readout', () {
    for (final width in [320.0, 360.0]) {
      testWidgets('at $width px, OS text ×2, it is one line', (tester) async {
        await pumpGeneral(tester, width: width, height: 2000, scale: 2);
        final value = find.text(
          UiTextSizeNotifier.defaultSize.toStringAsFixed(1),
        );
        expect(lineTops(tester, richTextOf(value)), hasLength(1));
      });
    }

    testWidgets('at OS text ×1 the box stays 44 px', (tester) async {
      await pumpGeneral(tester, width: 390);
      final value = find.text(
        UiTextSizeNotifier.defaultSize.toStringAsFixed(1),
      );
      expect(
        tester
            .getSize(
              find.ancestor(of: value, matching: find.byType(SizedBox)).first,
            )
            .width,
        44,
      );
    });
  });

  group('SET-33.10: the bar preview\'s − badge', () {
    // On the side rail (default text) the badge's centre is 23 px right of
    // its icon's; the bottom bar keeps that at every width.
    for (final (name, size, visible) in [
      ('the side rail at 1024 px', const Size(1024, 768), null),
      ('the bottom bar at 320 px', const Size(320, 640), null),
      ('the bottom bar at 390 px', const Size(390, 844), null),
      (
        'a four-button bottom bar at 599 px',
        const Size(599, 900),
        ['chat', 'draw', 'call', 'settings'],
      ),
    ]) {
      testWidgets('sits 23 px right of its icon on $name', (tester) async {
        await pumpNavigationEditor(tester, size: size, visible: visible);
        expect(badgeOffset(tester, 'draw').dx, closeTo(23, 0.5));
      });
    }
  });

  group('SET-33.16: Navigation bar\'s hint', () {
    for (final (locale, hint) in [
      (
        const Locale('en'),
        'Tap + to move a tool onto the bar, − to take it off. Anything that '
            'does not fit appears under Tools.',
      ),
      (const Locale('zh'), '点击 + 把工具移到导航栏，点击 − 移出。放不下的会显示在“发现”里。'),
    ]) {
      testWidgets('says tools that don\'t fit appear under Tools ($locale)', (
        tester,
      ) async {
        await pumpNavigationEditor(
          tester,
          size: const Size(390, 844),
          visible: const ['chat', 'draw', 'settings'],
          locale: locale,
        );
        expect(inNavigationEditor(find.text(hint)), findsOneWidget);
      });
    }
  });

  group('SET-33.18: the licence pages', () {
    testWidgets('show the back arrow where About and every Settings page '
        'have it', (tester) async {
      final l10n = await pumpAboutAndLicences(tester);
      Rect arrowIn(Finder page) => tester.getRect(
        find
            .descendant(
              of: find.descendant(
                of: page,
                matching: find.byType(BackButtonIcon),
              ),
              matching: find.byType(RichText),
            )
            .first,
      );
      final about = arrowIn(find.byType(AboutSettingsScreen));
      await openLicences(tester, l10n);
      final licences = arrowIn(find.byType(LicensePage));
      expect(licences.left, closeTo(about.left, 0.5));
      expect(licences.width, closeTo(about.width, 0.5));
      expect(licences.center.dy, closeTo(about.center.dy, 0.5));
    });
  });

  group('SET-33.19: OCR\'s damaged-files message', () {
    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets('starts under the icon at 1280 px ($locale)', (tester) async {
        await pumpOcrDamaged(tester, width: 1280, locale: locale);
        final l10n = await setBL10n(locale);
        final message = find.text(
          l10n.modelReadinessDamaged(OcrModelCatalog.ppOcrV6.displayName),
        );
        expect(
          tester.getRect(message).left,
          closeTo(tester.getRect(find.byIcon(AppIcons.navOcr)).left, 0.5),
        );
      });
    }
  });
}
