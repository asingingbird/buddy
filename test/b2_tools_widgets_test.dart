import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';
import 'support/tooltip_finder.dart';

class ToolsCurrencyCatalog extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}

class ToolsWeather extends WeatherController {
  static const report = WeatherReport(
    city: 'London',
    current: CurrentWeather(
      temp: 21,
      humidity: 55,
      condition: WeatherCondition.clearDay,
    ),
  );
  int refreshCalls = 0;
  final complete = Completer<void>();
  @override
  WeatherState build() =>
      const WeatherState(phase: WeatherPhase.done, report: report);
  @override
  Future<void> refresh() async {
    refreshCalls++;
    state = const WeatherState(phase: WeatherPhase.working, report: report);
    await complete.future;
    state = const WeatherState(phase: WeatherPhase.done, report: report);
  }
}

class ToolsScribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'note',
        input: 'Source text',
        output: 'Retained useful writing',
        title: 'My note',
        phase: ScribePhase.error,
        error: 'Retry this attempt.',
      ),
    ],
  );
}

class ToolsSaveFiles extends FileSelectorPlatform {
  ToolsSaveFiles(this.path);
  final String path;
  String? name;
  List<XTypeGroup>? groups;
  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    name = options.suggestedName;
    groups = acceptedTypeGroups;
    return FileSaveLocation(path);
  }
}

class ToolsAiDictionary extends DictionaryController {
  @override
  DictState build() {
    super.build();
    return const DictState(
      phase: DictPhase.done,
      word: 'glimmerish',
      markdown:
          '**glimmerish**\n\nA glimmerish definition.\n\nAn ordinary glimmerish use.',
    );
  }
}

void main() {
  for (final language in ['en', 'zh']) {
    for (final size in [14.0, 20.0]) {
      testWidgets('currency fields fit $language text $size', (tester) async {
        tester.view.physicalSize = Size(size == 20 ? 360 : 500, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            currencyCatalogProvider.overrideWith(ToolsCurrencyCatalog.new),
            currencyControllerProvider.overrideWith(MockCurrencyController.new),
            fxHistoryControllerProvider.overrideWith(
              MockFxHistoryController.new,
            ),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const ConvertScreen(),
            locale: Locale(language),
            theme: l10nTheme(themeSize: size),
          ),
        );
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        final fields = find.byWidgetPredicate(
          (w) =>
              w is InputDecorator &&
              [
                language == 'en' ? 'From' : '从',
                language == 'en' ? 'To' : '到',
              ].contains(w.decoration.labelText),
        );
        expect(fields, findsNWidgets(2));
        final first = tester.getRect(fields.first);
        final last = tester.getRect(fields.last);
        expect(
          size == 20 ? last.top > first.bottom : last.top == first.top,
          isTrue,
        );
        for (final field in [fields.first, fields.last]) {
          final code = find.descendant(
            of: field,
            matching: find.byWidgetPredicate(
              (w) => w is Text && ['USD', 'EUR'].contains(w.data),
            ),
          );
          expect(code, findsOneWidget);
          expect(
            tester.getRect(field).contains(tester.getRect(code).topLeft),
            isTrue,
          );
          expect(
            tester.getRect(field).contains(tester.getRect(code).bottomRight),
            isTrue,
          );
        }
        expect(tester.takeException(), isNull);
        if (size == 14) {
          // A larger theme outline gap must change the fit decision too:
          // this catches both omitted decoration and a hard-coded 8 dp fix.
          final theme = l10nTheme(themeSize: size);
          final border = OutlineInputBorder(gapPadding: 40);
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              const ConvertScreen(),
              locale: Locale(language),
              theme: theme.copyWith(
                inputDecorationTheme: theme.inputDecorationTheme.copyWith(
                  border: border,
                  enabledBorder: border,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.getRect(fields.last).top,
            greaterThan(tester.getRect(fields.first).bottom),
          );
          expect(tester.takeException(), isNull);
        }
      });
    }
    testWidgets('Lookup short hint fits phone in $language', (tester) async {
      tester.view.physicalSize = const Size(360, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const DictionaryScreen(),
          locale: Locale(language),
          theme: l10nTheme(themeSize: 14),
        ),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(find.byIcon(AppIcons.lookup), findsOneWidget);
      expect(find.byIcon(AppIcons.translateArrow), findsNothing);
      final field = tester.widget<TextField>(find.byType(TextField).first);
      expect(
        field.decoration!.hintText,
        language == 'en' ? 'Word or phrase' : '单词或短语',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Lookup title appears once while definitions and ordinary uses remain',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          dictionaryControllerProvider.overrideWith(ToolsAiDictionary.new),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      // The search field holds the kept word; the card shows it once.
      final word = find.text('glimmerish');
      expect(
        find.descendant(of: find.byType(TextField), matching: word),
        findsOneWidget,
      );
      expect(word, findsNWidgets(2));
      final markdown = tester.widget<AppMarkdown>(find.byType(AppMarkdown));
      expect(
        markdown.data,
        'A glimmerish definition.\n\nAn ordinary glimmerish use.',
      );
    },
  );

  testWidgets(
    'Weather refresh uses identical paint and slot without dimming report',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final weather = ToolsWeather();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          weatherControllerProvider.overrideWith(() => weather),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const WeatherScreen(),
          theme: l10nTheme(themeSize: 14),
        ),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      // find.byTooltip skips the tooltip refreshing keeps out of semantics.
      final button = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Refresh',
      );
      final slot = tester.getRect(button);
      final icon = tester.getRect(find.byIcon(Icons.refresh));
      await tester.tap(button);
      await tester.pump();
      final progress = find.byType(CircularProgressIndicator);
      expect(progress, findsOneWidget);
      expect(tester.getRect(button), slot);
      expect(tester.getRect(progress), icon);
      expect(
        tester.widget<CircularProgressIndicator>(progress).strokeAlign,
        -1,
      );
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(of: progress, matching: find.byType(IconButton)),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(button);
      await tester.pump();
      expect(weather.refreshCalls, 1);
      final panel = find.byType(WeatherPanel);
      expect(
        find.ancestor(
          of: panel,
          matching: find.byWidgetPredicate(
            (w) => w is Opacity && w.opacity < 1,
          ),
        ),
        findsNothing,
      );
      expect(find.text('London'), findsOneWidget);
      weather.complete.complete();
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.refresh), findsOneWidget);
    },
  );

  testWidgets('Scribe Copy and Save retain output and show local saved check', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('b2-tools-save');
    final files = ToolsSaveFiles('${dir.path}/note.md');
    final old = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = files;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          scribeControllerProvider.overrideWith(ToolsScribe.new),
        ],
      );
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(() async {
        FileSelectorPlatform.instance = old;
        debugDefaultTargetPlatformOverride = null;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
        c.dispose();
        await db.close();
        dir.deleteSync(recursive: true);
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const ScribeScreen(),
          theme: l10nTheme(themeSize: 14),
        ),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      final output = find.byWidgetPredicate(
        (w) => w is AppMarkdown && w.data == 'Retained useful writing',
      );
      expect(
        tester.getTopLeft(find.byType(SharedErrorPanel)).dy,
        lessThan(tester.getTopLeft(output).dy),
      );
      await tester.ensureVisible(find.byType(CopyButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CopyButton));
      await tester.pumpAndSettle();
      expect(copied, 'Retained useful writing');
      final save = find.byType(SaveToFileButton);
      final size = tester.getSize(save);
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 8));
        while (DateTime.now().isBefore(deadline)) {
          if (File(files.path).existsSync()) break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      final savedDeadline = DateTime.now().add(const Duration(seconds: 8));
      while (findTooltip('Saved').evaluate().isEmpty &&
          DateTime.now().isBefore(savedDeadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 200));
      expect(File(files.path).readAsStringSync(), 'Retained useful writing');
      // With the save's date and time (TR-41 line 11 B).
      expect(files.name, matches(RegExp(r'^scribe-note_\d{8}-\d{6}\.md$')));
      expect(files.groups!.single.extensions, ['md']);
      expect(findTooltip('Saved'), findsOneWidget);
      expect(tester.getSize(save), size);
      expect(
        find.descendant(of: save, matching: find.byIcon(AppIcons.statusCheck)),
        findsOneWidget,
      );
      expect(c.read(notificationServiceProvider), isEmpty);
      await tester.pump(const Duration(seconds: 2));
      expect(findTooltip('Save'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'model warning prose keeps sentence terms and proper model names',
    (tester) async {
      for (final language in ['en', 'zh']) {
        await tester.pumpWidget(
          l10nHost(
            Builder(
              builder: (context) {
                final l10n = AppLocalizations.of(context);
                return Column(
                  children: [
                    Text(
                      modelOverrideWarning(
                        l10n,
                        'GPT-Pro',
                        'temperature',
                      ).message,
                    ),
                    Text(
                      modelOverrideWarning(
                        l10n,
                        'GPT-Pro',
                        'reasoning',
                      ).message,
                    ),
                    Text(l10n.workshopToolOther(l10n.workshopToolWebSearch)),
                    Text(l10n.workshopToolOther(l10n.workshopToolWebFetch)),
                    Text(l10n.chatTemperature),
                    Text(l10n.chatReasoningEffort),
                  ],
                );
              },
            ),
            locale: Locale(language),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        if (language == 'en') {
          expect(
            find.textContaining('leaves out temperature for GPT-Pro'),
            findsOneWidget,
          );
          expect(
            find.textContaining('leaves out reasoning effort for GPT-Pro'),
            findsOneWidget,
          );
          expect(find.text('Used web search'), findsOneWidget);
          expect(find.text('Used page reading'), findsOneWidget);
          expect(find.text('Temperature'), findsOneWidget);
          expect(find.text('Reasoning effort'), findsOneWidget);
        } else {
          expect(find.textContaining('不再包含随机度'), findsOneWidget);
          expect(find.textContaining('不再包含思考强度'), findsOneWidget);
          expect(find.text('使用了联网搜索'), findsOneWidget);
          expect(find.text('使用了读取网页'), findsOneWidget);
        }
      }
    },
  );
}
