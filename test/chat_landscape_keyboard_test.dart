import 'package:buddy/app/app.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Answers every prompt with the same short reply.
class _FakeLlm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    yield const TextDelta('Noted.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _en = lookupAppLocalizations(const Locale('en'));

/// Chat on a phone on its side with the on-screen keyboard up. A real
/// landscape Gboard is 235-255 px tall, which left Chat's header (the toolbar
/// and the model row under it) all of the window above it: the message box
/// was neither on screen nor in the UI tree, and you typed blind. Now, while
/// a keyboard is up in a window too short for the whole header, three lines
/// and the box, the model row folds, as the Workshop's
/// header rows do (AGT-30), and Chat's one page (CHAT-31.4, REG-235) shows
/// the box's foot above the keyboard. A portrait phone keeps the row.
///
/// The fonts a phone draws with (support/real_fonts.dart): the header's and
/// the box's heights are theirs.
void main() {
  setUpAll(loadRealFonts);

  /// The app (real router and shell) with one chat model, in a [size] window
  /// under a [statusBar] and above a 24 px gesture bar, at OS text [scale]
  /// and Buddy's Text size [textSize].
  Future<void> pumpChat(
    WidgetTester tester, {
    required Size size,
    required double statusBar,
    double scale = 1.0,
    double? textSize,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: statusBar, bottom: 24);
    tester.view.viewPadding = FakeViewPadding(top: statusBar, bottom: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [const Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'Test',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        extraHeaders: {},
        keyRef: 'k1',
        enabled: true,
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-test',
        displayName: 'GPT Test',
        caps: ent.ModelCapabilities(),
        tagIds: [],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        llmServiceProvider.overrideWithValue(_FakeLlm()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    if (textSize != null) {
      await tester.runAsync(
        () => container.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await tester.pumpAndSettle();
    }
  }

  final composer = find.byType(ChatInputBar, skipOffstage: false);
  final field = find.descendant(
    of: composer,
    matching: find.byType(TextField, skipOffstage: false),
  );
  final appBar = find.descendant(
    of: find.byType(ChatScreen),
    matching: find.byType(AppBar),
  );
  // The model row's button, by the model it names.
  final modelRow = find.descendant(of: appBar, matching: find.text('GPT Test'));
  final toolbar = findTooltip(_en.chatHistory);

  Future<void> send(WidgetTester tester, String text) async {
    await tester.enterText(field, text);
    await tester.pumpAndSettle();
    final button = findTooltip(_en.actionSend);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 15));
    }
    await tester.pumpAndSettle();
  }

  /// Focuses the message box and opens an on-screen keyboard [height] tall.
  /// As on Android, the gesture bar it covers leaves `padding` but not
  /// `viewPadding`.
  Future<void> openKeyboard(
    WidgetTester tester, {
    required double statusBar,
    required double height,
  }) async {
    await tester.tap(field);
    await tester.pumpAndSettle();
    tester.view.padding = FakeViewPadding(top: statusBar);
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    await tester.pumpAndSettle();
  }

  Future<void> closeKeyboard(
    WidgetTester tester, {
    required double statusBar,
  }) async {
    tester.view.resetViewInsets();
    tester.view.padding = FakeViewPadding(top: statusBar, bottom: 24);
    await tester.pumpAndSettle();
  }

  for (final scenario in const [
    // A Pixel 7 on its side with Gboard (buddy_e3, measured: 28 dp status
    // bar, 261 dp keyboard): at the default text the model row folds and
    // the toolbar stays; at OS text ×2 the toolbar would leave the taller
    // field cut, so it folds too.
    (Size(914, 411), 28.0, 261.0),
    // A 360 dp phone on its side with Gboard (buddy_e4's): the toolbar
    // alone would leave the field 6.5 px, so it folds too.
    (Size(640, 360), 28.0, 235.0),
  ]) {
    final (size, statusBar, keyboard) = scenario;
    final window = '${size.width.toInt()}x${size.height.toInt()}';
    for (final (scale, textSize) in const [
      (1.0, null),
      (2.0, null),
      (2.0, UiTextSizeNotifier.maxSize),
    ]) {
      final text = 'OS text ×$scale${textSize == null ? '' : ', Text size 20'}';
      final toolbarFolds = size.height < 400 || scale > 1;
      final folds = toolbarFolds ? 'the header' : 'the model row';
      for (final started in [false, true]) {
        testWidgets('on a $window phone on its side at $text, a '
            '${keyboard.toInt()} px keyboard folds $folds and shows the '
            'message box\'s field above it '
            '(${started ? 'a chat' : 'a new chat'})', (tester) async {
          await pumpChat(
            tester,
            size: size,
            statusBar: statusBar,
            scale: scale,
            textSize: textSize,
          );
          if (started) await send(tester, 'How do I say good morning?');
          expect(modelRow, findsOneWidget);
          expect(toolbar, findsOneWidget);
          final header = tester.getRect(appBar).bottom;

          await openKeyboard(tester, statusBar: statusBar, height: keyboard);
          expect(tester.takeException(), isNull);
          final top = size.height - keyboard;
          expect(modelRow, findsNothing);
          if (toolbarFolds) {
            expect(toolbar, findsNothing);
            expect(tester.getRect(appBar).bottom, statusBar);
          } else {
            expect(toolbar, findsOneWidget);
            expect(tester.getRect(appBar).bottom, lessThan(header));
            expect(
              tester.getRect(appBar).bottom,
              greaterThanOrEqualTo(statusBar + kToolbarHeight),
            );
          }
          // The box's foot at the keyboard's top, and all of its field in
          // view below the header.
          expect(tester.getRect(composer).bottom, moreOrLessEquals(top));
          final box = tester.getRect(field);
          expect(box.bottom, lessThanOrEqualTo(top));
          expect(box.top, greaterThanOrEqualTo(tester.getRect(appBar).bottom));
          expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);

          // What is typed shows.
          await tester.enterText(field, 'And good night?');
          await tester.pumpAndSettle();
          expect(tester.getRect(field).bottom, lessThanOrEqualTo(top));
          expect(tester.takeException(), isNull);

          // The header returns with its height when the keyboard closes; the
          // box keeps its text and focus.
          await closeKeyboard(tester, statusBar: statusBar);
          expect(modelRow, findsOneWidget);
          expect(toolbar, findsOneWidget);
          expect(tester.getRect(appBar).bottom, header);
          expect(find.text('And good night?'), findsOneWidget);
          expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('on a $window phone on its side the box\'s focus without a '
        'keyboard (a hardware keyboard) folds nothing', (tester) async {
      await pumpChat(tester, size: size, statusBar: statusBar);
      final header = tester.getRect(appBar).bottom;
      await tester.tap(field);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(modelRow, findsOneWidget);
      expect(tester.getRect(appBar).bottom, header);
    });
  }

  for (final scale in const [1.0, 2.0]) {
    testWidgets('a 390x844 phone in portrait at OS text ×$scale keeps the '
        'model row with the keyboard up', (tester) async {
      await pumpChat(
        tester,
        size: const Size(390, 844),
        statusBar: 24,
        scale: scale,
      );
      await send(tester, 'How do I say good morning?');
      final header = tester.getRect(appBar).bottom;

      await openKeyboard(tester, statusBar: 24, height: 300);
      expect(modelRow, findsOneWidget);
      expect(toolbar, findsOneWidget);
      expect(tester.getRect(appBar).bottom, header);
      expect(tester.getRect(composer).bottom, moreOrLessEquals(844 - 300));
      expect(tester.takeException(), isNull);
    });
  }

  // A tablet on its side has room: nothing folds, and the box sits at the
  // keyboard's top. Before, the shell's side layout handed the page the
  // keyboard's inset again after resizing for it, so the page made room
  // twice and the box was hidden though 430 dp were free (Android 16
  // tablet emulator, REG-237 line 15).
  testWidgets('a 1280x800 tablet on its side keeps its header and shows the '
      'box at the keyboard\'s top', (tester) async {
    await pumpChat(tester, size: const Size(1280, 800), statusBar: 24);
    await send(tester, 'How do I say good morning?');
    final header = tester.getRect(appBar).bottom;

    await openKeyboard(tester, statusBar: 24, height: 370);
    expect(modelRow, findsOneWidget);
    expect(toolbar, findsOneWidget);
    expect(tester.getRect(appBar).bottom, header);
    expect(tester.getRect(composer).bottom, moreOrLessEquals(800 - 370));
    final box = tester.getRect(field);
    expect(box.top, greaterThanOrEqualTo(header));
    expect(box.bottom, lessThanOrEqualTo(800 - 370));
    expect(tester.takeException(), isNull);
  });
}
