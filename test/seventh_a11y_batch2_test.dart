import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/send_key_handler.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Seventh-review decisions, batch 2: screen-reader names and keyboard-only
/// focus marks for the shared pickers (XC-27, XC-36.6, REG-192, XC-38).
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<AppLocalizations> pumpGeneral(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(c, const GeneralSettingsScreen(), locale: locale),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.delegate.load(locale);
  }

  Future<ProviderContainer> pumpTranslate(
    WidgetTester tester,
    Locale locale,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        translateControllerProvider.overrideWith(_Translate.new),
        ocrServiceProvider.overrideWithValue(_Ocr()),
        ocrReadinessProvider.overrideWith(
          (ref) => const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    addTearDown(c.dispose);
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const TranslateScreen(),
        locale: locale,
        theme: l10nTheme(),
      ),
    );
    await tester.pumpAndSettle();
    return c;
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets(
      'General reads each picker row and the modifier pill once, as name, '
      'value, button ($locale)',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final l10n = await pumpGeneral(tester, locale: locale);
        for (final (picker, name, value) in [
          (
            find.byType(MenuPickerField<ThemeMode>),
            l10n.themeModeTitle,
            l10n.themeModeSystem,
          ),
          (
            find.byType(MenuPickerField<UiLanguage>),
            l10n.languageAppLanguage,
            l10n.languageSystemDefault,
          ),
          (
            find.byType(MenuPickerField<SendModifier>),
            l10n.chatSendKeyModifierTitle,
            SendModifier.shift.label,
          ),
        ]) {
          expect(
            tester.getSemantics(picker),
            matchesSemantics(
              label: name,
              value: value,
              isButton: true,
              hasExpandedState: true,
              isExpanded: false,
              hasTapAction: true,
              isFocusable: true,
              hasFocusAction: true,
            ),
          );
          expect(
            _spokenLines(tester).where((line) => line == name),
            hasLength(1),
            reason: '$name is heard once',
          );
        }
        semantics.dispose();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('Translate names its source and target language pills '
        '($locale)', (tester) async {
      final semantics = tester.ensureSemantics();
      final c = await pumpTranslate(tester, locale);
      final l10n = await AppLocalizations.delegate.load(locale);
      final pills = find.byType(MenuPickerField<TranslateLang?>);
      String shown(Finder pill) => tester
          .widget<Text>(find.descendant(of: pill, matching: find.byType(Text)))
          .data!;
      for (final (pill, name) in [
        (pills.first, l10n.translateSourceLanguage),
        (pills.last, l10n.translateTargetLanguage),
      ]) {
        expect(
          tester.getSemantics(pill),
          matchesSemantics(
            label: name,
            value: shown(pill),
            isButton: true,
            hasExpandedState: true,
            isExpanded: false,
            hasTapAction: true,
            isFocusable: true,
            hasFocusAction: true,
          ),
        );
      }
      c
          .read(translateControllerProvider.notifier)
          .setTarget(TranslateLang.empty);
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(pills.last).getSemanticsData().label,
        l10n.translateTargetNotSelected,
      );
      semantics.dispose();
    });
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('a $kind open and choice leave no dropdown outline; a key '
        'brings it back', (tester) async {
      int? chosen;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Center(
              child: PanelDropdown<int>(
                value: 1,
                options: const [1, 2, 3],
                label: (v) => 'Option $v',
                onSelected: (v) => chosen = v,
                width: 240,
                groupId: 'panel',
              ),
            ),
          ),
        ),
      );
      final picker = find.byType(PanelDropdown<int>);
      Border? outline() {
        final box = tester
            .widgetList<DecoratedBox>(
              find.descendant(of: picker, matching: find.byType(DecoratedBox)),
            )
            .firstWhere((w) => w.position == DecorationPosition.foreground);
        return (box.decoration as BoxDecoration).border as Border?;
      }

      await tester.tap(picker, kind: kind);
      await tester.pumpAndSettle();
      expect(outline(), isNull, reason: 'open');
      await tester.tap(find.text('Option 2'), kind: kind);
      await tester.pumpAndSettle();
      expect(chosen, 2);
      expect(outline(), isNull, reason: 'after the choice');
      await tester.tap(picker, kind: kind);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(
        outline(),
        Border.all(color: AppTheme.light().colorScheme.primary, width: 2),
        reason: 'keyboard use shows where focus is',
      );
    });
  }

  testWidgets('a mouse choice in a General pill leaves no focus on it', (
    tester,
  ) async {
    final l10n = await pumpGeneral(tester);
    await tester.tap(
      find.byType(MenuPickerField<ThemeMode>),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(l10n.themeModeDark).last,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.themeModeDark), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<MenuPickerField<ThemeMode>>(),
      isNull,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets(
    'a dictation language pick leaves the keyboard down, and a keyboard pick '
    'returns focus to the language button',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final speech = _Speech();
      final scope = ProviderContainer(
        overrides: [
          speechServiceProvider.overrideWithValue(speech),
          appDatabaseProvider.overrideWithValue(db),
        ],
      );
      final text = TextEditingController();
      addTearDown(scope.dispose);
      addTearDown(text.dispose);
      addTearDown(speech.events.close);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            theme: AppTheme.light(),
            builder: (context, child) =>
                MobileKeyboardDismissScope(child: child!),
            home: Scaffold(
              body: Column(
                children: [
                  const Spacer(),
                  ChatInputBar(
                    controller: text,
                    sending: false,
                    canSend: true,
                    onSend: () {},
                    onStop: () {},
                    onAttach: () {},
                    pendingImages: const [],
                    onRemoveImage: (_) {},
                    onReplaceImage: (_, _) {},
                    canAttach: false,
                    onAttachDoc: () {},
                    pendingDocs: const [],
                    onRemoveDoc: (_) {},
                    canAttachDoc: false,
                    onCamera: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      // A screen reader activates controls without a pointer, so the
      // composer keeps its focus (and the keyboard) while dictation starts.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
      tester.semantics.tap(_byTooltip('Voice input'));
      await tester.pump();
      speech.events.add(const SttStateChanged(SttListenState.listening));
      await tester.pump(const Duration(milliseconds: 300));
      tester.semantics.tap(_byTooltip('Recognition language'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      tester.semantics.tap(find.semantics.byLabel('Chinese'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(speech.languages, ['zh']);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<EditableText>(),
        isNull,
      );

      final button = Focus.of(tester.element(find.byIcon(Icons.language)));
      button.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // The current language's row has focus; Down moves to Chinese.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(speech.languages, ['zh', 'zh']);
      expect(FocusManager.instance.primaryFocus, button);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}

/// Every line a screen reader can reach: each node's merged label, split at
/// the line breaks that join sibling texts in one node.
List<String> _spokenLines(WidgetTester tester) {
  final lines = <String>[];
  void visit(SemanticsNode node) {
    if (!node.isMergedIntoParent) {
      lines.addAll(node.getSemanticsData().label.split('\n'));
    }
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  tester.binding.rootPipelineOwner.visitChildren((owner) {
    final root = owner.semanticsOwner?.rootSemanticsNode;
    if (root != null) visit(root);
  });
  return lines;
}

/// The button a screen reader finds by its tooltip.
SemanticsFinder _byTooltip(String tooltip) =>
    find.semantics.byPredicate((node) => node.tooltip == tooltip);

class _Ocr implements OcrService {
  @override
  Future<void> prewarm() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Translate extends TranslateController {
  @override
  Future<void> translate(String id) async {}
}

class _Speech implements SpeechService {
  final events = StreamController<SttEvent>.broadcast();
  final languages = <String?>[];

  @override
  Future<bool> requestMicPermission() async => true;

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('test');

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      SpeechInputSession(
        events: events.stream,
        stop: () async {},
        cancel: () async {},
        pause: () async {},
        resume: () async {},
        onSetLanguage: (locale) async => languages.add(locale),
      );

  @override
  Future<void> cancelListening() async {}

  @override
  Future<List<SttLocale>> sttLocales() async => const [
    SttLocale('en'),
    SttLocale('zh'),
  ];

  @override
  Future<String?> sttLocalePref() async => 'en';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
