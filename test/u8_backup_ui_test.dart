import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/app/app_exit_guard.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_layout.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/model_host_provider.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/send_key_handler.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_ui_fixture.dart';
import 'support/fault_injection.dart';
import 'support/l10n_host.dart';

/// Owner decisions of 2026-11-08 (eighth review, UI changes): Back up's and
/// Restore's busy line is a notice at the top of the page, so their bar never
/// grows (REG-229); the quit question scrolls and its focused Keep running is
/// readable (REG-230); a backup notice's icon sits on its first line
/// (XC-41.1); a preference that fails to save goes back to what is stored and
/// says so (SET-27.1; since the ninth review every setting on General and
/// Voice & speech's model rows, SET-29.2).
void main() {
  tearDown(() {
    ActivityRegistry.instance.reset();
    AppExitGuard.reset();
  });

  /// Every kind of work but the data wipe, Back up and Restore, as the
  /// card's sixteen.
  void registerEverything() {
    for (final kind in Activity.values) {
      if (kind.exclusive || kind == Activity.erase) continue;
      ActivityRegistry.instance.begin(kind);
    }
  }

  const failed = 'Could not save the setting.';

  group('SET-27.1 a failed save puts the stored value back and says so', () {
    late AppDatabase db;
    late _FailingWrites settings;
    late ProviderContainer container;
    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      db = AppDatabase(NativeDatabase.memory());
      settings = _FailingWrites(db);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsRepoProvider.overrideWithValue(settings),
        ],
      );
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    List<AppNotification> errors() => [
      for (final notice in container.read(notificationServiceProvider))
        if (notice.level == NotificationLevel.error) notice,
    ];

    test('Theme', () async {
      final theme = container.read(uiThemeModeProvider.notifier);
      await theme.set(ThemeMode.light);
      settings.failing.add('ui.themeMode');
      await theme.set(ThemeMode.dark);
      expect(container.read(uiThemeModeProvider), ThemeMode.light);
      expect(await settings.getString('ui.themeMode'), 'light');
      expect(errors().map((notice) => notice.message), [failed]);
    });

    test('Text size', () async {
      final size = container.read(uiTextSizeProvider.notifier);
      await size.set(16);
      settings.failing.add('ui.textSize');
      await size.set(18);
      expect(container.read(uiTextSizeProvider), 16);
      expect(errors().map((notice) => notice.message), [failed]);
    });

    test('App language, its message in the language put back', () async {
      final language = container.read(uiLanguageProvider.notifier);
      await language.set(UiLanguage.zh);
      settings.failing.add('ui.language');
      await language.set(UiLanguage.en);
      expect(container.read(uiLanguageProvider), UiLanguage.zh);
      expect(errors().map((notice) => notice.message), ['未能保存该设置。']);
    });

    test('a newer choice is not put back by an older failure', () async {
      final theme = container.read(uiThemeModeProvider.notifier);
      final write = Gate<void>();
      settings.held['ui.themeMode'] = write;
      final first = theme.set(ThemeMode.dark);
      settings.held.clear();
      await theme.set(ThemeMode.light);
      write.fail();
      await first;
      expect(container.read(uiThemeModeProvider), ThemeMode.light);
      expect(errors().map((notice) => notice.message), [failed]);
    });
  });

  group('SET-27.1 on Voice & speech', () {
    late AppDatabase db;
    late _FailingWrites settings;
    setUp(() {
      final dir = Directory.systemTemp.createTempSync('set271');
      addTearDown(() => dir.delete(recursive: true));
      PathProviderPlatform.instance = _Paths(dir.path);
      db = AppDatabase(NativeDatabase.memory());
      settings = _FailingWrites(db);
    });
    tearDown(() => db.close());

    /// Voice & speech with Kokoro installed, so Speaking speed shows.
    Future<ProviderContainer> pump(WidgetTester tester) async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsRepoProvider.overrideWithValue(settings),
          speechModelManagerProvider.overrideWith(
            (ref) => _Kokoro(ref.watch(providerRepoProvider)),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.binding.setSurfaceSize(const Size(900, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(container, const VoiceSettingsScreen()),
      );
      await tester.pumpAndSettle();
      return container;
    }

    List<String> errors(ProviderContainer container) => [
      for (final notice in container.read(notificationServiceProvider))
        if (notice.level == NotificationLevel.error) notice.message,
    ];

    testWidgets('Speaking speed goes back to the stored speed', (tester) async {
      await settings.setString('voice.tts.speed', '1.25');
      final container = await pump(tester);
      settings.failing.add('voice.tts.speed');
      double speed() => tester.widget<Slider>(find.byType(Slider)).value;
      expect(speed(), 1.25);
      await tester.drag(find.byType(Slider), const Offset(200, 0));
      await tester.pumpAndSettle();
      expect(speed(), 1.25);
      expect(find.text('1.25×'), findsOneWidget);
      expect(errors(container), [failed]);
      expect(find.text(failed), findsOneWidget, reason: 'the error pop-up');
    });

    testWidgets('Recognition language stays on the stored language', (
      tester,
    ) async {
      final container = await pump(tester);
      settings.failing.add('voice.stt.locale');
      await tester.tap(find.byType(MenuPickerField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chinese').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<MenuPickerField<String>>(
              find.byType(MenuPickerField<String>),
            )
            .value,
        '',
      );
      expect(await settings.getString('voice.stt.locale'), isNull);
      expect(errors(container), [failed]);
    });
  });

  group("SET-29.2 General's other settings put the stored value back", () {
    late AppDatabase db;
    late _FailingWrites settings;
    late ProviderContainer container;
    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      db = AppDatabase(NativeDatabase.memory());
      settings = _FailingWrites(db);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsRepoProvider.overrideWithValue(settings),
        ],
      );
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    List<String> errors() => [
      for (final notice in container.read(notificationServiceProvider))
        if (notice.level == NotificationLevel.error) notice.message,
    ];

    test('Enter key', () async {
      final enter = container.read(sendKeySettingProvider.notifier);
      await enter.set(false);
      settings.failing.add(SendKeySetting.key);
      await enter.set(true);
      expect(container.read(sendKeySettingProvider), isFalse);
      expect(await settings.getBool(SendKeySetting.key), isFalse);
      expect(errors(), [failed]);
    });

    test('Modifier key', () async {
      final modifier = container.read(sendModifierSettingProvider.notifier);
      await modifier.set(SendModifier.ctrl);
      settings.failing.add(SendModifierSetting.key);
      await modifier.set(SendModifier.alt);
      expect(container.read(sendModifierSettingProvider), SendModifier.ctrl);
      expect(await settings.getString(SendModifierSetting.key), 'ctrl');
      expect(errors(), [failed]);
    });

    test('Download from', () async {
      final host = container.read(modelHostProvider.notifier);
      await host.set(ModelHostPreference.modelScopeCn);
      settings.failing.add('models.host');
      await host.set(ModelHostPreference.modelScopeAi);
      expect(
        container.read(modelHostProvider),
        ModelHostPreference.modelScopeCn,
      );
      expect(await settings.getString('models.host'), 'modelscope-cn');
      expect(errors(), [failed]);
    });

    test('Title model, and its Clear', () async {
      final title = container.read(titleModelRefProvider.notifier);
      await title.set('p/title');
      settings.failing.add(titleModelSettingKey);
      await title.set('p/other');
      expect(container.read(titleModelRefProvider), 'p/title');
      await title.set(null);
      expect(container.read(titleModelRefProvider), 'p/title');
      expect(await settings.getString(titleModelSettingKey), 'p/title');
      expect(errors(), [failed]);
    });

    test('a newer choice is not put back by an older failure', () async {
      final host = container.read(modelHostProvider.notifier);
      final write = Gate<void>();
      settings.held['models.host'] = write;
      final first = host.set(ModelHostPreference.modelScopeCn);
      settings.held.clear();
      await host.set(ModelHostPreference.modelScopeAi);
      write.fail();
      await first;
      expect(
        container.read(modelHostProvider),
        ModelHostPreference.modelScopeAi,
      );
      expect(errors(), [failed]);
    });
  });

  group('SET-29.2 on Voice & speech', () {
    late AppDatabase db;
    late _FailingWrites settings;
    setUp(() async {
      final dir = Directory.systemTemp.createTempSync('set292');
      addTearDown(() => dir.delete(recursive: true));
      PathProviderPlatform.instance = _Paths(dir.path);
      db = AppDatabase(NativeDatabase.memory());
      settings = _FailingWrites(db);
      final providers = ProviderRepo(db);
      await providers.upsertProvider(
        const ent.Provider(
          id: 'cloud',
          name: 'Cloud speech',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.invalid',
          keyRef: 'key',
          extraHeaders: {'x-voice-vendor': 'openai'},
        ),
      );
      for (final (id, name, kind) in [
        ('whisper', 'Whisper', ModelKind.stt),
        ('tts', 'Cloud voice', ModelKind.tts),
      ]) {
        await providers.upsertModel(
          ent.Model(
            id: id,
            providerId: 'cloud',
            apiName: id,
            displayName: name,
            kind: kind,
          ),
        );
      }
    });
    tearDown(() => db.close());

    for (final (title, key, model) in [
      ('Dictation model', SpeechBackendResolver.kDictationModel, 'Whisper'),
      ('Live STT model', SpeechBackendResolver.kLiveModel, 'Whisper'),
      (
        'Read-aloud model',
        SpeechBackendResolver.kReadAloudModel,
        'Cloud voice',
      ),
    ]) {
      testWidgets('$title stays on the stored model and says so', (
        tester,
      ) async {
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            settingsRepoProvider.overrideWithValue(settings),
            speechModelManagerProvider.overrideWith(
              (ref) => _Kokoro(ref.watch(providerRepoProvider)),
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.binding.setSurfaceSize(const Size(900, 2400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          l10nProviderHost(container, const VoiceSettingsScreen()),
        );
        await tester.pumpAndSettle();
        settings.failing.add(key);
        await tester.tap(find.text(title).first);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(ModelPickerSheet),
            matching: find.text(model),
          ),
        );
        await tester.pumpAndSettle();
        expect(await settings.getString(key), isNull);
        expect(find.textContaining('$model · Cloud speech'), findsNothing);
        expect(
          [
            for (final notice in container.read(notificationServiceProvider))
              if (notice.level == NotificationLevel.error) notice.message,
          ],
          [failed],
        );
      });
    }
  });

  /// OS text ×2.0, the cards' largest text.
  void largeText(WidgetTester tester) {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  group('REG-229 the busy line is a notice at the top of the page', () {
    final busy = find.textContaining('Available when nothing else is running.');
    double bar(WidgetTester tester) =>
        tester.getSize(find.byType(BackupBottomBar)).height;

    /// The busy line is a highlighted notice above [content], not in the bar,
    /// and the bar still says what it said with nothing running.
    void expectOnTop(WidgetTester tester, Finder content, String supporting) {
      final notice = find.ancestor(
        of: busy,
        matching: find.byType(BackupNotice),
      );
      expect(notice, findsOneWidget);
      expect(tester.widget<BackupNotice>(notice).warning, isTrue);
      expect(
        find.ancestor(of: busy, matching: find.byType(BackupBottomBar)),
        findsNothing,
      );
      expect(
        tester.getRect(notice).bottom,
        lessThan(tester.getRect(content).top),
      );
      expect(
        find.descendant(
          of: find.byType(BackupBottomBar),
          matching: find.text(supporting),
        ),
        findsOneWidget,
      );
      // The app bar and its Back stay clear of the bar.
      expect(
        tester.getRect(find.byType(AppBar)).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(BackupBottomBar)).top),
      );
    }

    backupTestWidgets('on Back up', (tester) async {
      largeText(tester);
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await fixture.pump(
        tester,
        const BackupExportScreen(),
        size: const Size(320, 568),
      );
      final idle = bar(tester);
      registerEverything();
      await tester.pumpAndSettle();
      expect(bar(tester), idle);
      expectOnTop(
        tester,
        find.byType(SettingsSectionLabel).first,
        'Enter a passphrase that meets all 6 rules',
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save backup…'),
            )
            .onPressed,
        isNull,
      );
    });

    backupTestWidgets('on Restore', (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final file = await fixture.backup(tester);
      await fixture.pump(
        tester,
        BackupRestoreScreen(filePath: file.path),
        size: const Size(320, 568),
      );
      await backupWait(
        tester,
        () => find.text('Unlock backup').evaluate().isNotEmpty,
      );
      await tester.enterText(find.byType(TextField), 'Tr0ubad0ur&3');
      await tester.pump();
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, 'Unlock backup'),
      );
      Finder restore() => find.widgetWithText(FilledButton, 'Restore');
      await backupWait(tester, () => restore().evaluate().isNotEmpty);
      // Unlocked at the default size: the review page is what is measured.
      largeText(tester);
      await tester.pumpAndSettle();
      final idle = bar(tester);
      registerEverything();
      await tester.pump();
      expect(bar(tester), idle);
      expectOnTop(
        tester,
        find.byType(SettingsCard).first,
        'Buddy reloads afterwards',
      );
      expect(tester.widget<FilledButton>(restore()).onPressed, isNull);
    });
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    backupTestWidgets('DATA-42.8 the Unlocking… button fits a 320 px phone at '
        'the largest text (${locale.languageCode})', (tester) async {
      largeText(tester);
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final file = await fixture.backup(tester);
      await fixture.pump(
        tester,
        BackupRestoreScreen(filePath: file.path),
        locale: locale,
        size: const Size(320, 568),
      );
      final l10n = lookupAppLocalizations(locale);
      await backupWait(
        tester,
        () => find.text(l10n.backupUnlock).evaluate().isNotEmpty,
      );
      await tester.enterText(find.byType(TextField), 'Tr0ubad0ur&3');
      await tester.pump();
      final button = find.byType(FilledButton);
      await backupStart(tester, button);
      await tester.pump();
      // Still checking the passphrase: the spinner and the whole label show
      // inside the button.
      final label = find.text(l10n.backupUnlocking);
      expect(label, findsOneWidget);
      expect(tester.takeException(), isNull);
      final box = tester.getRect(button);
      for (final part in [
        label,
        find.descendant(
          of: button,
          matching: find.byType(CircularProgressIndicator),
        ),
      ]) {
        final rect = tester.getRect(part);
        expect(box.left, lessThanOrEqualTo(rect.left), reason: '$part');
        expect(box.right, greaterThanOrEqualTo(rect.right), reason: '$part');
        expect(box.bottom, greaterThanOrEqualTo(rect.bottom), reason: '$part');
      }
    });
  }

  testWidgets('XC-41.1 a backup notice centres its icon on its first line', (
    tester,
  ) async {
    largeText(tester);
    const text =
        'Available when nothing else is running. Running now: Chat, '
        'Model download.';
    for (final warning in [true, false]) {
      await tester.pumpWidget(
        l10nHost(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 360,
              child: BackupNotice(text: text, warning: warning),
            ),
          ),
          scaffold: true,
        ),
      );
      final paragraph = tester.renderObject<RenderParagraph>(find.text(text));
      final first = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 1),
            boxHeightStyle: ui.BoxHeightStyle.max,
          )
          .single;
      expect(paragraph.size.height, greaterThan(2 * first.toRect().height));
      final line = paragraph.localToGlobal(first.toRect().center).dy;
      expect(
        tester.getRect(find.byIcon(AppIcons.statusWarning)).center.dy,
        moreOrLessEquals(line, epsilon: 0.5),
        reason: 'warning: $warning',
      );
    }
  });

  group('REG-230 the quit question', () {
    /// The quit question at the desktop minimum window (360×480) with OS
    /// text ×2.0 and every kind of work running.
    Future<void> ask(WidgetTester tester, {bool dark = false}) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      tester.view.physicalSize = const Size(360, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      largeText(tester);
      late BuildContext page;
      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) {
              page = context;
              return const Scaffold(body: SizedBox());
            },
          ),
          theme: dark ? AppTheme.dark() : AppTheme.light(),
        ),
      );
      AppExitGuard.promptContext = () => page;
      addTearDown(() => AppExitGuard.promptContext = null);
      registerEverything();
      expect(AppExitGuard.mayExit(), isFalse);
      await tester.pumpAndSettle();
    }

    final keep = find.widgetWithText(TextButton, 'Keep running');

    backupTestWidgets('scrolls its title and text; the answers stay', (
      tester,
    ) async {
      await ask(tester);
      expect(tester.takeException(), isNull);
      final scrollable = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Scrollable),
      );
      final end = find.textContaining(
        'Quitting stops this work before it finishes.',
      );
      final title = tester.getRect(find.text('Quit Buddy?'));
      final answers = tester.getRect(keep);
      expect(tester.getRect(end).bottom, greaterThan(answers.top));
      await tester.drag(scrollable, const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('Quit Buddy?')).top, lessThan(title.top));
      expect(
        tester.getRect(end).bottom,
        lessThanOrEqualTo(tester.getRect(scrollable).bottom),
      );
      expect(tester.getRect(keep), answers);
    });

    for (final dark in [false, true]) {
      backupTestWidgets(
        'Keep running draws its focused label in the accent text colour '
        '(${dark ? 'dark' : 'light'})',
        (tester) async {
          await ask(tester, dark: dark);
          Color? label() => tester
              .renderObject<RenderParagraph>(find.text('Keep running'))
              .text
              .style
              ?.color;
          expect(
            label(),
            dark ? const Color(0xFF8ECBFF) : const Color(0xFF005A9E),
          );
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          expect(
            label(),
            Theme.of(tester.element(keep)).colorScheme.primary,
            reason: 'only while focused',
          );
        },
      );
    }
  });
}

/// A settings store whose writes of [failing] keys fail, as on a full disk,
/// and whose write of a [held] key waits for its gate.
class _FailingWrites extends SettingsRepo {
  _FailingWrites(super.db);
  final failing = <String>{};
  final held = <String, Gate<void>>{};

  Future<void> _check(String key) async {
    final gate = held[key];
    if (gate != null) await gate.future;
    if (failing.contains(key)) throw const InjectedFault('disk full');
  }

  @override
  Future<void> setString(String key, String value) async {
    await _check(key);
    return super.setString(key, value);
  }

  @override
  Future<void> setDouble(String key, double value) async {
    await _check(key);
    return super.setDouble(key, value);
  }

  @override
  Future<void> setBool(String key, bool value) async {
    await _check(key);
    return super.setBool(key, value);
  }

  @override
  Future<void> remove(String key) async {
    await _check(key);
    return super.remove(key);
  }
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

const _kokoro = 'sherpa-kokoro-multi-lang-v1_0';

/// The speech catalog with Kokoro installed, so read-aloud has a voice.
class _Kokoro extends SpeechModelManager {
  _Kokoro(super.repo);

  @override
  Future<List<CatalogEntry>> catalog() async => [
    for (final model in SpeechModelCatalog.all)
      CatalogEntry(
        model: model,
        download: model.id == _kokoro
            ? ModelDownload(
                modelId: model.id,
                downloadUrl: 'https://example.invalid/model',
                extractSubpath: model.id,
                status: ModelDownloadStatus.ready,
              )
            : null,
      ),
  ];

  @override
  Future<String?> installedDirFor(String id) async =>
      id == _kokoro ? '/installed/$id' : null;
}
