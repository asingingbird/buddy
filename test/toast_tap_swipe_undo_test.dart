import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:buddy/ui/widgets/settings_paths.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// TOAST-2 A (owner, 2026-11-13): the toast's tap, swipe, Dismiss and Undo
/// layouts, and its short text (owner's change 1).
/// - A saved notice's toast opens Settings › Notifications when tapped; a
///   passing toast's tap and a tap on an Undo toast's body do nothing.
/// - A finger swiping the toast up dismisses it; a mouse drag doesn't.
/// - Undo and ✕ sit on the message's line where it fits one line beside them,
///   and on a row of their own under it where it wraps.
/// - A saved notice whose message takes more than two lines in the toast
///   shows its short text there; where two lines hold it, the whole message.
///
/// The fonts a phone draws with (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  late ProviderContainer container;
  late GoRouter router;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appLocalizationsProvider.overrideWithValue(
          lookupAppLocalizations(const Locale('en')),
        ),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  NotificationService notices() =>
      container.read(notificationServiceProvider.notifier);

  Future<AppLocalizations> pumpApp(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Undo's label comes from the service's catalog: the test's language.
    container.updateOverrides([
      appDatabaseProvider.overrideWithValue(db),
      appLocalizationsProvider.overrideWithValue(
        lookupAppLocalizations(locale),
      ),
    ]);
    router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Scaffold(
            appBar: AppBar(title: const Text('Buddy')),
            body: const Center(child: Text('Home')),
          ),
        ),
        GoRoute(
          path: '/settings/notifications',
          builder: (_, _) => Scaffold(
            appBar: AppBar(title: const Text('Centre')),
            body: const SizedBox.expand(),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          locale: locale,
          theme: AppTheme.light(),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) =>
              NotificationToastScope(router: router, child: child!),
        ),
      ),
    );
    await settle(tester);
    return lookupAppLocalizations(locale);
  }

  String location() => router.state.uri.path;

  /// The mouse cursor over [finder]'s centre.
  Future<MouseCursor?> cursorOver(WidgetTester tester, Finder finder) async {
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      pointer: 1,
    );
    await mouse.addPointer(location: tester.getCenter(finder));
    await tester.pump();
    final cursor = RendererBinding.instance.mouseTracker
        .debugDeviceActiveCursor(1);
    await mouse.removePointer();
    return cursor;
  }

  testWidgets('on a computer a saved toast shows the hand; a passing toast '
      'and an Undo toast\'s body the arrow', (tester) async {
    await pumpApp(tester, size: const Size(1200, 800));
    notices().push('Could not save.', level: NotificationLevel.error);
    await settle(tester);
    expect(
      await cursorOver(tester, find.text('Could not save.')),
      SystemMouseCursors.click,
    );
    notices().flash('Saved');
    await settle(tester);
    expect(
      await cursorOver(tester, find.text('Saved')),
      SystemMouseCursors.basic,
    );
    notices().flashUndo('Item deleted', onUndo: () {});
    await settle(tester);
    expect(
      await cursorOver(tester, find.text('Item deleted')),
      SystemMouseCursors.basic,
    );
  });

  testWidgets('a screen reader hears that tapping a saved toast opens '
      'Notifications; a passing toast has no such hint', (tester) async {
    final semantics = tester.ensureSemantics();
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = await pumpApp(tester, locale: locale);
      SemanticsNode live() => tester.getSemantics(
        find
            .byWidgetPredicate(
              (w) => w is Semantics && w.properties.liveRegion == true,
            )
            .first,
      );
      notices().push('Could not save.', level: NotificationLevel.error);
      await settle(tester);
      expect(live().getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      expect(live().hintOverrides?.onTapHint, l10n.toastOpenNotificationsHint);
      notices().flash('Saved');
      await settle(tester);
      expect(live().hintOverrides?.onTapHint, isNull);
      expect(live().getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
      notices().hideToast();
      await settle(tester);
    }
    semantics.dispose();
  });

  testWidgets('a saved toast opens the centre when tapped', (tester) async {
    await pumpApp(tester);
    notices().push('Could not save.', level: NotificationLevel.error);
    await settle(tester);
    await tester.tap(find.text('Could not save.'));
    await tester.pumpAndSettle();
    expect(location(), '/settings/notifications');
    expect(find.text('Could not save.'), findsNothing);
  });

  testWidgets('a passing toast and an Undo toast\'s body do nothing when '
      'tapped', (tester) async {
    final l10n = await pumpApp(tester);
    notices().flash('Saved');
    await settle(tester);
    await tester.tap(find.text('Saved'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(location(), '/');
    expect(find.text('Saved'), findsOneWidget, reason: 'still shown');

    var undone = 0;
    final undo = notices().flashUndo('Item deleted', onUndo: () => undone++);
    await settle(tester);
    var closed = false;
    unawaited(undo.closed.then((_) => closed = true));
    await tester.tap(find.text('Item deleted'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(location(), '/');
    expect(find.text('Item deleted'), findsOneWidget);
    expect(find.text(l10n.actionUndo), findsOneWidget);
    expect(undone, 0);
    expect(closed, isFalse, reason: 'the Undo window is still open');
  });

  testWidgets('✕ dismisses without opening the centre', (tester) async {
    final l10n = await pumpApp(tester);
    notices().push('Could not save.', level: NotificationLevel.error);
    await settle(tester);
    await tester.tap(findTooltip(l10n.actionDismiss));
    await tester.pumpAndSettle();
    expect(find.text('Could not save.'), findsNothing);
    expect(location(), '/');
    expect(container.read(notificationServiceProvider), hasLength(1));
  });

  testWidgets('a finger swiping the toast up dismisses it; a short swipe '
      'springs back; a mouse drag does nothing', (tester) async {
    await pumpApp(tester);
    notices().push('Could not save.', level: NotificationLevel.error);
    await settle(tester);
    final text = find.text('Could not save.');
    final rest = tester.getRect(text);

    // Short of 24 px, slowly: the toast comes back.
    final short = await tester.startGesture(tester.getCenter(text));
    for (var i = 0; i < 4; i++) {
      await short.moveBy(const Offset(0, -5));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.getRect(text).top, lessThan(rest.top), reason: 'follows');
    await short.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(text), rest);

    // A mouse drag is not a swipe.
    await tester.drag(
      text,
      const Offset(0, -80),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(text), rest);

    await tester.drag(text, const Offset(0, -60));
    await tester.pumpAndSettle();
    expect(text, findsNothing);
    expect(location(), '/', reason: 'a swipe is not a tap');
  });

  for (final width in const [390.0, 320.0]) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final lang = locale.languageCode;
      testWidgets('$width px ($lang): Undo and ✕ sit on a one-line message\'s '
          'line and under a wrapped one', (tester) async {
        final l10n = await pumpApp(
          tester,
          size: Size(width, 844),
          locale: locale,
        );
        final undoButton = find.ancestor(
          of: find.text(l10n.actionUndo),
          matching: find.byType(FilledButton),
        );
        final close = find.descendant(
          of: findTooltip(l10n.actionDismiss),
          matching: find.byType(Icon),
        );
        Rect card(String message) => tester.getRect(
          find
              .ancestor(of: find.text(message), matching: find.byType(Material))
              .first,
        );

        notices().flashUndo(l10n.historyItemDeleted, onUndo: () {});
        await settle(tester);
        final one = tester.getRect(find.text(l10n.historyItemDeleted));
        final pill = tester.getRect(undoButton);
        final x = tester.getRect(close);
        expect(pill.center.dy, closeTo(one.center.dy, 0.5));
        expect(x.center.dy, closeTo(one.center.dy, 0.5));
        expect(pill.left, greaterThan(one.left));
        expect(x.left, greaterThan(pill.right));
        expect(
          tester
              .getSize(
                find.descendant(
                  of: undoButton,
                  matching: find.byType(Material),
                ),
              )
              .height,
          32,
          reason: 'a 32 px tonal pill',
        );
        // 8 + 48 + 8: Dismiss's target is the row's height.
        expect(card(l10n.historyItemDeleted).height, closeTo(64, 1));
        final inlineCloseRight = card(l10n.historyItemDeleted).right - x.right;
        notices().hideToast();
        await settle(tester);

        final long = l10n.voiceNoInputModelRemedy;
        notices().flashUndo(long, onUndo: () {});
        await settle(tester);
        final text = tester.getRect(find.text(long));
        final wrappedPill = tester.getRect(undoButton);
        final wrappedX = tester.getRect(close);
        expect(wrappedPill.top, greaterThan(text.bottom));
        expect(wrappedX.top, greaterThan(text.bottom));
        expect(
          wrappedPill.center.dy,
          closeTo(wrappedX.center.dy, 0.5),
          reason: 'one bottom row',
        );
        expect(wrappedX.left, greaterThan(wrappedPill.right));
        final box = card(long);
        expect(
          box.right - wrappedX.right,
          closeTo(inlineCloseRight, 0.5),
          reason: 'the ✕ keeps its place at the right',
        );
        // The bottom row's 48 px targets sit 10 px above the card's foot.
        expect(box.bottom - (wrappedPill.center.dy + 24), closeTo(10, 1));
      });
    }
  }

  // XC-58 line 3 A (owner, 2026-11-16): where a Settings path can't fit a
  // line beside ✕ (English at 320 px, OS text ×1), ✕ moves to a row of its
  // own under the message, with Undo's foot, and the path stays whole; at
  // 390 px, and in Chinese, ✕ stays beside the message.
  for (final (width, lang) in const [
    (320.0, 'en'),
    (390.0, 'en'),
    (320.0, 'zh'),
  ]) {
    testWidgets('XC-58.3 $width px ($lang): ✕ under a message whose path '
        'can\'t fit beside it, the path whole', (tester) async {
      final l = await pumpApp(
        tester,
        size: Size(width, 844),
        locale: Locale(lang),
      );
      final own = width == 320 && lang == 'en';
      for (final (message, path) in [
        (l.errorAuth, '${l.settingsTitle} → ${l.settingsProviders}'),
        (
          l.speechRemedyVoiceInputDownloadModel,
          '${l.settingsTitle} → ${l.settingsVoice}',
        ),
      ]) {
        notices().push(message, level: NotificationLevel.warning);
        await settle(tester);
        final text = tester.getRect(find.text(message));
        final x = tester.getRect(
          find.descendant(
            of: findTooltip(l.actionDismiss),
            matching: find.byType(Icon),
          ),
        );
        if (own) {
          expect(x.top, greaterThan(text.bottom), reason: message);
          final card = tester.getRect(
            find
                .ancestor(
                  of: find.text(message),
                  matching: find.byType(Material),
                )
                .first,
          );
          // ✕'s 48 px target sits 10 px above the card's foot, as Undo's.
          expect(card.bottom - (x.center.dy + 24), closeTo(10, 1));
        } else {
          expect(x.left, greaterThan(text.right), reason: message);
        }
        final paragraph = tester.renderObject<RenderParagraph>(
          find
              .descendant(
                of: find.text(message),
                matching: find.byType(RichText),
              )
              .first,
        );
        expect(
          _pathSplits(paragraph, path),
          isFalse,
          reason: '“$path” whole in “$message”',
        );
        notices().hideToast();
        await settle(tester);
      }
    });
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lang = locale.languageCode;
    testWidgets('($lang) a long saved notice says its short text at 390 px '
        'and its whole message where two lines hold it', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      // Three lines at 390 px, two in a desktop's 520 px toast.
      final (message, summary) = lang == 'en'
          ? (
              l10n.endpointCredentialsRefused,
              l10n.endpointCredentialsRefusedShort,
            )
          : (
              l10n.chatSummaryDocumentTooLarge('report.pdf'),
              l10n.chatSummaryDocumentTooLargeShort('report.pdf'),
            );
      await pumpApp(tester, locale: locale);
      notices().push(
        message,
        summary: summary,
        level: NotificationLevel.warning,
      );
      await settle(tester);
      expect(find.text(summary), findsOneWidget);
      expect(find.text(message), findsNothing);
      expect(
        container.read(notificationServiceProvider).single.message,
        message,
      );
      notices().hideToast();
      await settle(tester);

      await pumpApp(tester, size: const Size(1200, 800), locale: locale);
      notices().push(
        message,
        summary: summary,
        level: NotificationLevel.warning,
        dedupeKey: 'again',
      );
      await settle(tester);
      expect(find.text(message), findsOneWidget);
      expect(find.text(summary), findsNothing);
    });
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lang = locale.languageCode;
    testWidgets('($lang) the lines each short text and each saved notice '
        'without one takes in a 320 px toast at OS text ×1', (tester) async {
      final l = lookupAppLocalizations(locale);
      const engine = 'Perplexity';
      const file = 'report.pdf';
      final readAloud = l.speechCapabilityReadAloud;
      final voiceInput = l.speechCapabilityVoiceInput;
      final zh = l.settingsVoiceLanguageZh;
      final shorts = {
        'endpointCredentialsRefused': l.endpointCredentialsRefusedShort,
        'endpointRedirectRefused': l.endpointRedirectRefusedShort,
        'speechRemedyDownloadModel': l.speechRemedyDownloadModelShort(
          readAloud,
        ),
        'voiceReadAloudEnglishOnly': l.voiceReadAloudEnglishOnlyShort(zh),
        'voiceReadAloudEnglishOnly(this language)': l
            .voiceReadAloudEnglishOnlyShort(l.voiceScriptThisLanguage),
        'webSearchKeyInvalidNotice': l.webSearchKeyInvalidNoticeShort(engine),
        'webSearchKeyLimitNotice': l.webSearchKeyLimitNoticeShort(engine),
        'modelLearnedOverride': l.modelLearnedOverrideShort(
          'gpt-4o-mini',
          l.modelOverrideReasoningEffort,
        ),
        for (final (name, refusal) in [
          ('redirect', l.searchRedirectRefusedShort),
          ('keyless', l.searchRedirectRefusedKeylessShort),
          ('credentials', l.endpointCredentialsRefusedShort),
        ])
          'searchEngineNotice($name)': l.searchEngineNotice(engine, refusal),
        'chatSummaryDocumentTooLarge': l.chatSummaryDocumentTooLargeShort(file),
        // A damaged model download's toast; Notifications keeps where to
        // choose another mirror (owner, 2026-12-01, BD-SPEECH-57.1 C).
        'modelDownloadFailed(damaged)': l.modelDownloadFailed(
          'Whisper Large v3 Turbo',
          l.errorDownloadDamaged,
        ),
        'aboutDeleteAllPartial(1)': l.aboutDeleteAllPartialShort(1),
        'aboutDeleteAllPartial(123)': l.aboutDeleteAllPartialShort(123),
        // The font resets' messages name the page to pick another font on
        // (REG-263.22 B). Raised in the language the font can't show, so
        // each only in its own; the family name is the user's, measured
        // short and long.
        if (lang == 'en')
          for (final family in const ['Roboto', 'Noto Sans Devanagari'])
            'fontResetEnglish($family)': l.fontResetEnglishShort(family),
        if (lang == 'zh')
          for (final family in const ['Roboto', 'Noto Sans Devanagari'])
            'fontResetChinese($family)': l.fontResetChineseShort(family),
      };
      // Every saved notice the toast shows whole: those with no short text,
      // with a cause where one is put in (a network error, a 503).
      final cause = l.errorNetwork;
      final whole = {
        'errorAuthMissing': l.errorAuthMissing,
        'errorAuth': l.errorAuth,
        // A 403's own sentence (owner, 2026-11-30, LLM-58.3 A).
        'errorForbidden': l.errorForbidden,
        'errorQuota': l.errorQuota,
        'errorRateLimit': l.errorRateLimit,
        'errorNetwork': l.errorNetwork,
        // A certificate this device doesn't trust (owner, 2026-11-30,
        // LLM-58.1 A).
        'errorCertificateUntrusted': l.errorCertificateUntrusted,
        'errorTimeout': l.errorTimeout,
        'errorServer': l.errorServer,
        'errorGeneral': l.errorGeneral,
        'errorHttpStatus': l.errorHttpStatus(503),
        'errorContentFiltered': l.errorContentFiltered,
        'errorBadRequest': l.errorBadRequest,
        'endpointInsecureRefused': l.endpointInsecureRefused,
        'searchEngineNotice(insecure)': l.searchEngineNotice(
          engine,
          l.endpointInsecureRefused,
        ),
        'searchEngineNotice(unreachable)': l.searchEngineNotice(
          engine,
          l.toolServiceUnreachable,
        ),
        'chatErrorContextTooLong': l.chatErrorContextTooLong,
        'chatToolRoundLimit': l.chatToolRoundLimit,
        // No short text (owner, 2026-11-15, REG-263.34 B).
        'chatSummaryAttachmentMissing': l.chatSummaryAttachmentMissing(file),
        'providerBaseUrlInvalid': l.providerBaseUrlInvalid,
        // An address that answered with a web page (owner, 2026-11-30,
        // LLM-58.2 A).
        'providerBaseUrlWebPage': l.providerBaseUrlWebPage,
        'voiceAutoDetectUnsupported': l.voiceAutoDetectUnsupported,
        'chatProviderNotFound': l.chatProviderNotFound,
        'chatModelNotFound': l.chatModelNotFound,
        'toolServiceUnreachable': l.toolServiceUnreachable,
        'speechRemedyAddCloudKey': l.speechRemedyAddCloudKey(readAloud),
        'speechRemedyConnectMicrophone': l.speechRemedyConnectMicrophone(
          voiceInput,
        ),
        'speechRemedyUnavailable': l.speechRemedyUnavailable(readAloud),
        'speechRemedyUnsupported': l.speechRemedyUnsupported(readAloud),
        'speechRemedyVoiceInputAddCloudKey':
            l.speechRemedyVoiceInputAddCloudKey,
        // Raised whole too (no short text): voice input with no model, and
        // either capability on a Mac older than ORT needs.
        'speechRemedyVoiceInputDownloadModel':
            l.speechRemedyVoiceInputDownloadModel,
        'speechRemedyUnsupportedOs': l.speechRemedyUnsupportedOs(
          readAloud,
          '15.5',
          '14.7',
        ),
        'speechRemedyVoiceInputUnsupportedOs': l
            .speechRemedyVoiceInputUnsupportedOs('15.5', '14.7'),
        'voiceMicPermissionDenied': l.voiceMicPermissionDenied,
        'voiceNoInputModelRemedy': l.voiceNoInputModelRemedy,
        'voiceInputError': l.voiceInputError(l.voiceAutoDetectUnsupported),
        'keyStoreHardwareChanged': l.keyStoreHardwareChanged,
        'keyStoreKeyringLocked': l.keyStoreKeyringLocked,
        'keyStoreReenterKey': l.keyStoreReenterKey,
        'incomingFileOpenFailed': l.incomingFileOpenFailed,
        'backupImportFailed': l.backupImportFailed,
        'callErrorNoReplyModel': l.callErrorNoReplyModel,
        'callErrorEmptyReply': l.callErrorEmptyReply,
        // Free talk's (owner, 2026-11-27, REG-314.1 A).
        'callErrorEmptyReplyFreeTalk': l.callErrorEmptyReplyFreeTalk,
        'callErrorReplyFailed': l.callErrorReplyFailed(cause),
        'callErrorTtsFailed': l.callErrorTtsFailed(cause),
        'callErrorReadAloudFailed': l.callErrorReadAloudFailed(cause),
        'drawModelUnavailable': l.drawModelUnavailable,
        // Chat's and the tools' too, for a refusal that asks for account
        // verification (owner, 2026-11-30, LLM-55 A).
        'drawAccessDenied': l.drawAccessDenied,
        'drawRetryReferenceUnsupported': l.drawRetryReferenceUnsupported,
        'drawTitleModelWarning': l.drawTitleModelWarning,
        'modelCatalogLoadFailed': l.modelCatalogLoadFailed,
        'modelDownloadFailed': l.modelDownloadFailed(
          'Whisper Large v3 Turbo',
          l.errorHttpStatus(503),
        ),
        'settingSaveFailed': l.settingSaveFailed,
        'supportLaunchFailed': l.supportLaunchFailed,
        'reportEmailAppMissing': l.reportEmailAppMissing('support@x.ai'),
        'shareFailed': l.shareFailed(cause),
        'shareNotSaved': l.shareNotSaved,
        'agentSaveFailed': l.agentSaveFailed(l.agtCheckRequired('name')),
        'agentDuplicateFailed': l.agentDuplicateFailed,
        'toolsDictionaryAudioFailed': l.toolsDictionaryAudioFailed,
        'providerAddFailed': l.providerAddFailed,
        'modelAddFailed': l.modelAddFailed,
        'providerUpdateFailed': l.providerUpdateFailed,
        'imageSaveFailed': l.imageSaveFailed,
        'webSearchKeysSaveFailed': l.webSearchKeysSaveFailed,
        'removalSearchKeyFailed': l.removalSearchKeyFailed,
        'removalPartialFailed': l.removalPartialFailed,
        'mcpSettingsSaveFailed': l.mcpSettingsSaveFailed,
        'mcpSettingsDeleteFailed': l.mcpSettingsDeleteFailed,
      };

      /// [texts]' line counts in a saved toast's message at [width], laid out
      /// as the toast draws them: their Settings paths kept whole where they
      /// fit a line ([fitSettingsPaths], REG-263.22 B), on the card's whole
      /// row where a path can't fit beside ✕ but fits there, as ✕ then takes
      /// a row of its own (XC-58 line 3 A).
      Future<Map<String, int>> lines(
        double width,
        Map<String, String> texts,
      ) async {
        await pumpApp(tester, size: Size(width, 844), locale: locale);
        notices().push('Measure', level: NotificationLevel.warning);
        await settle(tester);
        final shown = tester.renderObject<RenderParagraph>(
          find.text('Measure'),
        );
        final beside = shown.constraints.maxWidth;
        // ✕'s 48 px and its 4 px gap given back to the message.
        final whole = beside + 4 + kMinInteractiveDimension;
        TextPainter laidOut(String value, double line) {
          final drawn = fitSettingsPaths(
            value,
            width: line,
            style: shown.text.style ?? const TextStyle(),
            span: (text, _) => TextSpan(text: text, style: shown.text.style),
            textScaler: shown.textScaler,
            textDirection: TextDirection.ltr,
            locale: locale,
          ).text;
          return TextPainter(
            text: TextSpan(text: drawn, style: shown.text.style),
            textDirection: TextDirection.ltr,
            textScaler: shown.textScaler,
            locale: locale,
          )..layout(maxWidth: line);
        }

        bool splits(String value, double line) {
          final painter = laidOut(value, line);
          final drawn = painter.plainText;
          var from = 0;
          var split = false;
          for (final path in settingsPathRanges(value)) {
            final written = path.textInside(value);
            final at = drawn.indexOf(written, from);
            if (at < 0) continue;
            from = at + written.length;
            double dy(int o) => painter
                .getOffsetForCaret(TextPosition(offset: o), Rect.zero)
                .dy;
            if (dy(at) != dy(from - 1)) split = true;
          }
          painter.dispose();
          return split;
        }

        final counts = <String, int>{};
        for (final MapEntry(:key, :value) in texts.entries) {
          final line = splits(value, beside) && !splits(value, whole)
              ? whole
              : beside;
          final painter = laidOut(value, line);
          counts[key] = painter.computeLineMetrics().length;
          painter.dispose();
        }
        notices().hideToast();
        await settle(tester);
        return counts;
      }

      Map<String, int> over(Map<String, int> counts, int most) => {
        for (final MapEntry(:key, :value) in counts.entries)
          if (value > most) key: value,
      };

      final short = await lines(320, shorts);
      final saved = await lines(320, whole);
      // A notice's text says what happened and what to do; fitting two lines
      // is a means, not a requirement (owner, 2026-11-14, owner requests item
      // 2), and three lines at 320 px are accepted (XC-55.2 B). Those at four
      // lines or more are reported to the owner with the build.
      expect(over(short, 2), {
        if (lang == 'en') ...{
          'voiceReadAloudEnglishOnly': 3,
          'voiceReadAloudEnglishOnly(this language)': 3,
          'modelLearnedOverride': 3,
          'searchEngineNotice(redirect)': 3,
          'searchEngineNotice(keyless)': 3,
          'searchEngineNotice(credentials)': 3,
          'fontResetEnglish(Roboto)': 3,
          'fontResetEnglish(Noto Sans Devanagari)': 3,
          // The longest model name; the toast it said whole before
          // BD-SPEECH-57.1 C, unchanged.
          'modelDownloadFailed(damaged)': 4,
        },
        if (lang == 'zh') ...{
          'modelDownloadFailed(damaged)': 3,
          'fontResetChinese(Noto Sans Devanagari)': 3,
        },
      });
      expect(
        over(saved, 2),
        lang == 'en'
            ? {
                // “Settings → Providers & models” (200 px) and “Settings →
                // Voice & speech” (173.5 px) are wider than the 172 px line
                // beside ✕, so ✕ takes a row of its own and the message the
                // card's 224 px, where each is whole (XC-58 line 3 A): a
                // line or two fewer than when they broke at their spaces.
                'errorCertificateUntrusted': 3,
                'errorAuth': 3,
                // The owner's words for a 403 (LLM-58.3 A).
                'errorForbidden': 5,
                'errorQuota': 5,
                'errorHttpStatus': 3,
                'errorContentFiltered': 3,
                'errorBadRequest': 3,
                // The rule names the local network now (owner, 2026-11-29,
                // LAN-HTTP C, the card's words): two lines more; and the
                // forms that count (owner, 2026-11-30, SET-57.16 A, the
                // card's words): two more.
                'endpointInsecureRefused': 7,
                'searchEngineNotice(insecure)': 7,
                'searchEngineNotice(unreachable)': 3,
                'chatErrorContextTooLong': 6,
                'chatToolRoundLimit': 4,
                'chatSummaryAttachmentMissing': 4,
                'providerBaseUrlInvalid': 3,
                // The owner's words (LLM-58.2 A).
                'providerBaseUrlWebPage': 4,
                'voiceAutoDetectUnsupported': 4,
                'chatProviderNotFound': 3,
                'chatModelNotFound': 3,
                'toolServiceUnreachable': 3,
                'speechRemedyAddCloudKey': 3,
                'speechRemedyConnectMicrophone': 3,
                'speechRemedyVoiceInputAddCloudKey': 3,
                'speechRemedyVoiceInputDownloadModel': 4,
                'speechRemedyUnsupportedOs': 5,
                'speechRemedyVoiceInputUnsupportedOs': 5,
                'voiceMicPermissionDenied': 4,
                'voiceNoInputModelRemedy': 3,
                'voiceInputError': 5,
                // Settings → Network named too (owner, 2026-11-28,
                // DATA-64.1 A): two lines more, and one more; and
                // Weather's Air quality card, for the WAQI token (owner,
                // 2026-12-01, WEATHER-TOKEN.1 A): two more.
                'keyStoreHardwareChanged': 10,
                'keyStoreKeyringLocked': 6,
                // Its four paths whole on the card's row; and Weather's
                // Air quality card (WEATHER-TOKEN.1 A): a line more.
                'keyStoreReenterKey': 7,
                'incomingFileOpenFailed': 4,
                'callErrorNoReplyModel': 3,
                'callErrorEmptyReply': 4,
                'callErrorEmptyReplyFreeTalk': 3,
                'callErrorReplyFailed': 3,
                'callErrorTtsFailed': 3,
                'callErrorReadAloudFailed': 3,
                'drawModelUnavailable': 3,
                // Chat's and the tools' too (LLM-55 A).
                'drawAccessDenied': 5,
                'drawRetryReferenceUnsupported': 4,
                'drawTitleModelWarning': 4,
                'modelDownloadFailed': 5,
                'reportEmailAppMissing': 3,
                'shareFailed': 3,
                'toolsDictionaryAudioFailed': 3,
                'imageSaveFailed': 3,
              }
            : {
                // A whole “设置 → 服务商与模型” moves to the next line, a
                // line more than when it broke after the arrow (REG-263.22
                // B, the owner's answer: every path, pop-ups included).
                'errorAuthMissing': 4,
                'errorAuth': 4,
                'errorForbidden': 5,
                'errorQuota': 3,
                // The local network named too (LAN-HTTP C): a line more;
                // and the forms that count (SET-57.16 A): two more.
                'endpointInsecureRefused': 6,
                'searchEngineNotice(insecure)': 6,
                'chatErrorContextTooLong': 3,
                'chatToolRoundLimit': 3,
                'chatSummaryAttachmentMissing': 3,
                'providerBaseUrlInvalid': 4,
                'providerBaseUrlWebPage': 3,
                'voiceAutoDetectUnsupported': 3,
                'speechRemedyAddCloudKey': 4,
                'speechRemedyVoiceInputAddCloudKey': 4,
                'speechRemedyVoiceInputDownloadModel': 4,
                'speechRemedyUnsupportedOs': 4,
                'speechRemedyVoiceInputUnsupportedOs': 4,
                'voiceNoInputModelRemedy': 3,
                'voiceInputError': 4,
                // Settings → Network named too (DATA-64.1 A); and
                // Weather's Air quality card (WEATHER-TOKEN.1 A): two lines
                // more, and one more.
                'keyStoreHardwareChanged': 10,
                'keyStoreKeyringLocked': 5,
                'keyStoreReenterKey': 8,
                'incomingFileOpenFailed': 3,
                'callErrorEmptyReply': 3,
                'drawAccessDenied': 3,
                'drawRetryReferenceUnsupported': 3,
                'drawTitleModelWarning': 3,
                'modelDownloadFailed': 4,
                'reportEmailAppMissing': 3,
              },
      );
    });
  }
}

Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(() => pumpEventQueue(times: 20));
  await tester.pumpAndSettle();
}

/// Whether [path]'s first and last characters are on different lines in
/// [paragraph], whatever joiners its drawn text has.
bool _pathSplits(RenderParagraph paragraph, String path) {
  final drawn = paragraph.text.toPlainText(includeSemanticsLabels: false);
  final at = <int>[];
  final plain = StringBuffer();
  for (var i = 0; i < drawn.length; i++) {
    final c = drawn[i];
    if (c == '\u2060' || c == '\u200b') continue;
    plain.write(c == '\u00a0' ? ' ' : c);
    at.add(i);
  }
  final start = plain.toString().indexOf(path);
  expect(start, isNonNegative, reason: '$path in “$drawn”');
  double line(int offset) =>
      paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dy;
  return line(at[start]) != line(at[start + path.length - 1]);
}
