import 'package:buddy/core/support_config.dart';
import 'package:buddy/core/support_launcher.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Chat and Draw offer Report, which never reaches Buddy's support desk;
/// About retains its configured privacy and support endpoints.
const String replyText = 'zithers klaxons quibbles';

const String drawPrompt = 'zebras juggling hexagons';

/// A real, decodable 1×1 greyscale PNG.
const String onePixelPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  /// Every URI the app tried to open during a test, in order.
  late List<Uri> launched;

  /// A build with both endpoints — the public release.
  final configured = SupportConfig(
    email: SupportEmail.tryParse('support@example.com'),
    privacyPolicy: PolicyUrl.tryParse('https://example.com/privacy'),
  );

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    launched = [];
    supportUriLauncher = (uri) async {
      launched.add(uri);
      return true;
    };
  });

  tearDown(() async {
    supportUriLauncher = null;
    SupportConfig.debugReset();
    container.dispose();
    await db.close();
  });

  /// Pumps [screen] at a size tall enough that nothing under test is offscreen.
  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Locale locale = const Locale('en'),
    Size size = const Size(900, 2400),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(size: size),
        child: l10nProviderHost(container, screen, locale: locale),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Seeds a saved chat session with one finished assistant reply, then opens
  /// it to exercise the action row.
  Future<void> seedFinishedReply({
    required String assistantId,
    String text = 'the generated reply',
  }) async {
    final sessions = container.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(id: 's1', title: 'a chat', createdAt: 1, updatedAt: 1),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: 's1_u1',
        sessionId: 's1',
        createdAt: 1,
        message: const Message(role: Role.user, parts: [TextPart('a prompt')]),
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: assistantId,
        sessionId: 's1',
        createdAt: 2,
        message: Message(role: Role.assistant, parts: [TextPart(text)]),
      ),
    );
    await container.read(chatControllerProvider.notifier).openSession('s1');
  }

  /// Seeds a saved Draw session with one finished picture, then opens it.
  /// Seeds a saved Draw session with one finished picture, then opens it.
  ///
  /// The attachment holds a REAL 1×1 PNG: the card decodes it through
  /// `Image.memory`, and placeholder bytes make the image codec throw — which
  /// `flutter_test` then reports as a failure of whichever test pumped it.
  Future<void> seedFinishedDrawing({required String attemptId}) async {
    await db.customStatement(
      'INSERT INTO attachments (id, path, mime, bytes, created_at, ref_count) '
      "VALUES ('f1', 'data:image/png;base64,$onePixelPngBase64', "
      "'image/png', 1, 0, 1)",
    );
    await container
        .read(drawingsRepoProvider)
        .insert(
          Drawing(
            id: '$attemptId.0',
            sessionId: 'd1',
            prompt: drawPrompt,
            modelRef: 'p1/m1',
            attachmentId: 'f1',
            createdAt: 100,
            request: const {'prompt': drawPrompt, 'n': 1},
          ),
        );
    await container.read(drawControllerProvider.notifier).openSession('d1');
  }

  group('Chat action row', () {
    testWidgets('A finished reply offers Copy, Retry and Report', (
      tester,
    ) async {
      SupportConfig.debugRunAs(const SupportConfig());
      await seedFinishedReply(assistantId: 's1_a1');
      await pump(tester, const ChatScreen());

      expect(
        findTooltip('Report'),
        findsOneWidget,
        reason: 'Report is offered whether or not a support desk exists',
      );
      expect(findTooltip('Copy'), findsWidgets);
      expect(findTooltip('Retry'), findsWidgets);
    });

    testWidgets('Report sends nothing to the support desk', (tester) async {
      SupportConfig.debugRunAs(configured);
      await seedFinishedReply(assistantId: 's1_a1');
      await pump(tester, const ChatScreen());

      await tester.tap(findTooltip('Report'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(launched, isEmpty, reason: 'reports go to the provider');
      expect(find.text('a prompt'), findsOneWidget);
    });
  });

  group('Draw action row', () {
    testWidgets('A finished card offers Retry and Report', (tester) async {
      SupportConfig.debugRunAs(configured);
      await seedFinishedDrawing(attemptId: 'att1');
      await pump(tester, const DrawScreen());

      expect(findTooltip('Report'), findsOneWidget);
      expect(findTooltip('Retry'), findsOneWidget);
    });

    testWidgets(
      'Given a build with NO support desk, When the same card is shown, Then '
      'Retry and Report remain',
      (tester) async {
        SupportConfig.debugRunAs(const SupportConfig());
        await seedFinishedDrawing(attemptId: 'att1');
        await pump(tester, const DrawScreen());

        expect(findTooltip('Retry'), findsOneWidget);
        expect(findTooltip('Report'), findsOneWidget);
      },
    );

    testWidgets('A finished card keeps its prompt, Save and stored drawing', (
      tester,
    ) async {
      SupportConfig.debugRunAs(configured);
      await seedFinishedDrawing(attemptId: 'att1');
      await pump(tester, const DrawScreen());

      expect(find.text(drawPrompt), findsOneWidget);
      expect(findTooltip('Save image 1 to device'), findsOneWidget);
      expect(
        await container.read(drawingsRepoProvider).forSession('d1'),
        hasLength(1),
        reason: 'the generated picture remains stored',
      );
    });
  });

  group('About — the privacy and support rows', () {
    testWidgets(
      'Given both endpoints, When About is shown, Then both rows are offered',
      (tester) async {
        SupportConfig.debugRunAs(configured);
        await pump(tester, const AboutSettingsScreen());

        expect(find.text('PRIVACY & SUPPORT'), findsOneWidget);
        expect(find.text('Privacy policy'), findsOneWidget);
        expect(find.text('Contact support'), findsOneWidget);
      },
    );

    testWidgets(
      'Given neither endpoint, When About is shown, Then the whole section is '
      'gone and version information remains',
      (tester) async {
        SupportConfig.debugRunAs(const SupportConfig());
        await pump(tester, const AboutSettingsScreen());

        expect(
          find.text('PRIVACY & SUPPORT'),
          findsNothing,
          reason: 'a header over an empty card is worse than no header',
        );
        expect(find.text('Privacy policy'), findsNothing);
        expect(find.text('Contact support'), findsNothing);
        // The pre-existing About content is unaffected by the gate.
        expect(find.text('Version'), findsOneWidget);
      },
    );

    testWidgets(
      'Given only a policy URL, When About is shown, Then the support row stays '
      'hidden and vice versa',
      (tester) async {
        // The two defines are set independently, so a build can legitimately
        // have one and not the other.
        SupportConfig.debugRunAs(
          SupportConfig(
            privacyPolicy: PolicyUrl.tryParse('https://example.com/privacy'),
          ),
        );
        await pump(tester, const AboutSettingsScreen());
        expect(find.text('Privacy policy'), findsOneWidget);
        expect(find.text('Contact support'), findsNothing);

        SupportConfig.debugRunAs(
          SupportConfig(email: SupportEmail.tryParse('support@example.com')),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await pump(tester, const AboutSettingsScreen());
        expect(find.text('Privacy policy'), findsNothing);
        expect(find.text('Contact support'), findsOneWidget);
      },
    );

    testWidgets(
      'Given the privacy row is tapped, When it opens, Then the configured '
      'https URL is what launches',
      (tester) async {
        SupportConfig.debugRunAs(configured);
        await pump(tester, const AboutSettingsScreen());

        await tester.tap(find.text('Privacy policy'));
        await tester.pumpAndSettle();

        expect(launched, [Uri.parse('https://example.com/privacy')]);
      },
    );

    testWidgets(
      'Given the support row is tapped, When it opens, Then an EMPTY mail to '
      'the desk launches',
      (tester) async {
        SupportConfig.debugRunAs(configured);
        await pump(tester, const AboutSettingsScreen());

        await tester.tap(find.text('Contact support'));
        await tester.pumpAndSettle();

        final uri = launched.single;
        expect(uri.scheme, 'mailto');
        expect(uri.path, 'support@example.com');
        expect(
          Uri.splitQueryString(uri.query).containsKey('body'),
          isFalse,
          reason: 'about them',
        );
      },
    );

    testWidgets(
      'Given no handler for the policy URL, When the row is tapped, Then the '
      'failure is stated rather than swallowed',
      (tester) async {
        SupportConfig.debugRunAs(configured);
        supportUriLauncher = (_) async => false;
        await pump(tester, const AboutSettingsScreen());

        await tester.tap(find.text('Privacy policy'));
        await tester.pumpAndSettle();

        expect(find.text('No app is set up to open that.'), findsOneWidget);
      },
    );

    testWidgets(
      'Given a Chinese locale, When the rows render, Then they are localized',
      (tester) async {
        SupportConfig.debugRunAs(configured);
        await pump(
          tester,
          const AboutSettingsScreen(),
          locale: const Locale('zh'),
        );

        expect(find.text('隐私与支持'), findsOneWidget);
        expect(find.text('隐私政策'), findsOneWidget);
        expect(find.text('联系支持'), findsOneWidget);
      },
    );
  });
}
