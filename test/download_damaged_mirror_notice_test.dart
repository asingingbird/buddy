// BD-SPEECH-57.1 C (the owner, 2026-12-01): a model download that arrives
// damaged keeps its short toast, "Failed to download SenseVoice: The
// download was damaged. Try again.", and the copy kept in Notifications
// says where to choose another mirror, its "Settings → General" a link
// that opens the page; tapping the toast opens Notifications. Before, both
// said only "Try again", so a user whose downloads kept arriving damaged
// met the mirror setting only in the On-device guide (the owner's note on
// SPEECH-57.1 B: "let user to change the mirror").
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/linked_text.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:buddy/ui/widgets/settings_paths.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// A speech model download whose files fail their published check.
class _DamagedDownload extends SpeechModelManager {
  _DamagedDownload(super.repo, this.failure);
  final Object failure;

  @override
  Future<void> download(
    SpeechModel m, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) async => throw failure;

  @override
  void cancel(String modelId) {}
}

/// The owner's words: the toast's, and the copy Notifications keeps.
const _texts = {
  'en': (
    toast:
        'Failed to download SenseVoice: The download was damaged. Try again.',
    kept:
        'Failed to download SenseVoice: The download was damaged. Try '
        'again, or choose another mirror in Settings → General → Model '
        'downloads.',
    link: 'Settings → General',
  ),
  'zh': (
    toast: 'SenseVoice 下载失败：下载的文件已损坏，请重试。',
    kept: 'SenseVoice 下载失败：下载的文件已损坏。请重试，或在“设置 → 通用 → 模型下载”中选择其他镜像。',
    link: '设置 → 通用',
  ),
};

void main() {
  final model = SpeechModelCatalog.all.first;

  ProviderContainer container(AppDatabase db, String lang, Object failure) =>
      ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(Locale(lang)),
          ),
          speechModelManagerProvider.overrideWithValue(
            _DamagedDownload(ProviderRepo(db), failure),
          ),
        ],
      );

  Future<void> download(ProviderContainer c) => c
      .read(modelDownloadCoordinatorProvider.notifier)
      .download(
        kind: ModelDownloadKind.speech,
        modelId: model.id,
        displayName: model.displayName,
      );

  for (final lang in _texts.keys) {
    final words = _texts[lang]!;
    for (final failure in const <Object>[
      ChecksumMismatch(),
      DownloadSizeMismatch('model.bin.part is 53 bytes, expected 4096'),
    ]) {
      test('($lang) a ${failure.runtimeType} keeps the longer sentence in '
          'Notifications, its Settings → General a link, and the toast '
          'short', () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = container(db, lang, failure);
        addTearDown(c.dispose);
        await download(c);

        final notice = c.read(notificationServiceProvider).single;
        expect(notice.level, NotificationLevel.error);
        expect(notice.message, words.kept);
        expect(notice.summary, words.toast);
        final link = noticeLink(notice)!;
        expect(link.range.textInside(notice.message), words.link);
        expect(link.route, NotificationAction.generalSettings.location);
      });
    }
  }

  group('at 390 px', () {
    setUpAll(loadRealFonts);

    for (final lang in _texts.keys) {
      final words = _texts[lang]!;
      testWidgets('($lang) the toast says the short sentence, and tapping '
          'it opens Notifications, which keeps the longer one', (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final c = container(db, lang, const ChecksumMismatch());
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: SizedBox.expand()),
            ),
            GoRoute(
              path: '/settings/notifications',
              builder: (_, _) => const NotificationsScreen(),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp.router(
              routerConfig: router,
              locale: Locale(lang),
              theme: AppTheme.light(),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (_, child) =>
                  NotificationToastScope(router: router, child: child!),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.runAsync(() => download(c));
        await tester.pumpAndSettle();

        expect(find.text(words.toast), findsOneWidget);
        expect(find.textContaining('mirror'), findsNothing);
        expect(find.textContaining('镜像'), findsNothing);

        await tester.tap(find.text(words.toast));
        await tester.pumpAndSettle();

        expect(router.state.uri.path, '/settings/notifications');
        expect(
          find.textContaining(
            lang == 'en' ? 'choose another mirror' : '选择其他镜像',
            findRichText: true,
          ),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 9));
        c.dispose();
        await tester.runAsync(db.close);
      });
    }
  });

  // Found 2026-12-01 by the page writer of review 24's third page: at 320
  // px in Chinese the centre underlined the whole “设置 → 通用 → 模型下载”,
  // at 390 px only its “设置 → 通用”. The link starts where the longer path
  // does, so where that path had to be kept whole for its line, the link
  // took the whole path's range. Only the link is underlined and tapped, at
  // every width, and the path is still kept whole where it fits a line.
  group('only the link is underlined, at every width', () {
    setUpAll(loadRealFonts);

    final body = realFontStyle(14).copyWith(height: 1.4);
    const linkStyle = TextStyle(fontWeight: FontWeight.w600);
    final joiners = RegExp('[\u200b\u2060]');
    String read(String drawn) =>
        drawn.replaceAll(joiners, '').replaceAll('\u00a0', ' ');

    for (final lang in _texts.keys) {
      final words = _texts[lang]!;
      final message = words.kept;
      final path = settingsPathRanges(message).single;
      // The notice's link, which begins the path, and one that ends it.
      final tail = path.textInside(message).substring(words.link.length + 3);
      for (final phrase in [words.link, tail]) {
        test('($lang) the fitted link is “$phrase”, from 160 to 800 px, its '
            'path whole wherever it fits a line', () {
          final link = TextRange(
            start: message.indexOf(phrase),
            end: message.indexOf(phrase) + phrase.length,
          );
          expect(link.start, greaterThanOrEqualTo(path.start));
          expect(link.end, lessThanOrEqualTo(path.end));
          expect(link.end - link.start, lessThan(path.end - path.start));
          InlineSpan span(String drawn, TextRange? at) => TextSpan(
            style: body,
            children: [
              TextSpan(text: at!.textBefore(drawn)),
              TextSpan(text: at.textInside(drawn), style: linkStyle),
              TextSpan(text: at.textAfter(drawn)),
            ],
          );
          // The path with the quotes and stop kept with it, all in the
          // link's weight: at least as wide as it is drawn.
          final whole = TextPainter(
            text: TextSpan(
              text: message.substring(path.start - 1, path.end + 1),
              style: body.merge(linkStyle),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          final pathWidth = whole.width;
          whole.dispose();
          final wrong = <String>[];
          var fitted = 0;
          for (var width = 160.0; width <= 800; width += 1) {
            final drawn = fitSettingsPaths(
              message,
              link: link,
              width: width,
              style: (body, linkStyle),
              span: span,
              textScaler: TextScaler.noScaling,
              textDirection: TextDirection.ltr,
              locale: Locale(lang),
            );
            if (drawn.text != message) fitted++;
            expect(read(drawn.text), message, reason: '$width');
            final at = drawn.link!;
            if (read(at.textInside(drawn.text)) != phrase) {
              wrong.add('$width: ${read(at.textInside(drawn.text))}');
            }
            // Where the path's first and last characters are drawn.
            int drawnAt(int offset) {
              var i = 0;
              for (var seen = 0; seen < offset; i++) {
                if (!joiners.hasMatch(drawn.text[i])) seen++;
              }
              while (joiners.hasMatch(drawn.text[i])) {
                i++;
              }
              return i;
            }

            final painter = TextPainter(
              text: span(drawn.text, at),
              textDirection: TextDirection.ltr,
              locale: Locale(lang),
            )..layout(maxWidth: width);
            int line(int offset) =>
                painter.getLineBoundary(TextPosition(offset: offset)).start;
            if (width >= pathWidth) {
              expect(
                line(drawnAt(path.start)),
                line(drawnAt(path.end - 1)),
                reason: 'whole at $width',
              );
            }
            painter.dispose();
          }
          expect(fitted, isPositive, reason: 'some width fits the path');
          expect(wrong, isEmpty);
        });
      }

      for (final width in const [320.0, 390.0]) {
        testWidgets('($lang) at ${width.toInt()} px Notifications underlines '
            'and links “${words.link}” alone', (tester) async {
          tester.view.physicalSize = Size(width, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final c = container(db, lang, const ChecksumMismatch());
          final router = GoRouter(
            initialLocation: '/settings/notifications',
            routes: [
              GoRoute(
                path: '/settings/notifications',
                builder: (_, _) => const NotificationsScreen(),
              ),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: c,
              child: MaterialApp.router(
                routerConfig: router,
                locale: Locale(lang),
                theme: AppTheme.light(),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
              ),
            ),
          );
          await tester.runAsync(() => download(c));
          await tester.pumpAndSettle();

          final linked = find.byType(LinkedText);
          expect(linked, findsOneWidget);
          final paragraph = tester.widget<RichText>(
            find.descendant(of: linked, matching: find.byType(RichText)),
          );
          final tappable = <String>[];
          paragraph.text.visitChildren((child) {
            if (child is TextSpan && child.recognizer != null) {
              tappable.add(child.text!);
            }
            return true;
          });
          expect(tappable.map(read), [words.link]);

          // The strokes drawn in the link's colour: one line, as wide as
          // the link's words as drawn (a fitted path's joiners take the
          // text's letter spacing), not the path's.
          final context = tester.element(linked);
          final ink = context.appAccentText;
          final strokes = <Rect>[];
          expect(
            tester.renderObject(linked),
            paints..everything((method, args) {
              if (method == #drawRect &&
                  (args[1] as Paint).color.toARGB32() == ink.toARGB32()) {
                strokes.add(args[0] as Rect);
              }
              return true;
            }),
          );
          final phrase = TextPainter(
            text: TextSpan(
              text: tappable.single,
              style: Theme.of(context).textTheme.bodyMedium!.merge(linkStyle),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          expect(strokes, hasLength(1));
          expect(strokes.single.width, closeTo(phrase.width, 0.5));
          phrase.dispose();
          // 320 px keeps the path whole by joining it; 390 px draws it as
          // written.
          expect(
            tappable.single != words.link,
            width == 320,
            reason: 'the path fitted at 320 px only',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          c.dispose();
          await tester.runAsync(db.close);
        });
      }
    }
  });
}
