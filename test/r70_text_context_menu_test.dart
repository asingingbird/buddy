import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/ui/clipboard_image.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_text_context_menu.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderPhysicalShape;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 't2_chat_widgets_test.dart' show RecordingVoice;

/// R9 A (owner, 2026-11-15): the right-click menu of selectable text and text
/// fields draws its items as the controls' 10 px rounded rect, 40 px tall, 4
/// px from the panel's edges and 4 px apart, as the ⋮ menus' items (owner,
/// 2026-11-16, REG-267 line 3, REG-267.3 C), on a panel in the menus' colour
/// (the raised grey in dark; XC-58 line 2, XC-58.2 A), on Linux and Windows,
/// where Flutter's own items are full-width square bands; macOS and phones
/// keep their own menus. Android's scroll thumb is rounded (8 px, the desktop
/// default) instead of square.

const _prompt = 'a prompt about zithers';
const _reply = 'an answer about klaxons';

class _Chat extends ChatController {
  @override
  String get currentSessionId => 'saved';
  @override
  ChatState build() => const ChatState(
    modelRef: 'p/m',
    messages: [
      ChatMessage(id: 'u', role: Role.user, text: _prompt),
      ChatMessage(id: 'a', role: Role.assistant, text: _reply, modelRef: 'p/m'),
    ],
  );
}

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: const [
      ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'A model',
      ),
    ],
  );
}

Future<void> _pumpChat(WidgetTester tester, {ThemeData? theme}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      providersControllerProvider.overrideWith(_Providers.new),
      chatControllerProvider.overrideWith(_Chat.new),
      voiceStatusProvider.overrideWith(RecordingVoice.new),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await tester.runAsync(db.close);
  });
  await tester.runAsync(() async {
    await db.customSelect('SELECT 1').get();
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const ChatScreen(),
        theme: theme ?? AppTheme.light(),
      ),
    );
    await container.read(providersControllerProvider.future);
  });
  await tester.pumpAndSettle();
}

Finder get _prompts => find.byWidgetPredicate(
  (w) => w is SelectableText && w.textSpan?.toPlainText() == _prompt,
);
Finder get _replies => find.textContaining(_reply, findRichText: true);

/// A right-click on [target]; with [select], on a word double-clicked first,
/// as when copying out of a message.
Future<void> _rightClick(
  WidgetTester tester,
  Finder target, {
  bool select = false,
}) async {
  final at = tester.getCenter(target.first);
  if (select) {
    for (var i = 0; i < 2; i++) {
      final click = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
      );
      await click.up();
      await click.removePointer();
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }
  final gesture = await tester.startGesture(
    at,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await gesture.up();
  await gesture.removePointer();
  await tester.pumpAndSettle();
}

/// The open desktop menu's items are 10 px rounded, 40 px tall, 4 px from the
/// panel's edges and 4 px apart, on the menus' panel colour.
void _expectRoundedMenu(WidgetTester tester, {required String item}) {
  final menu = find.byType(DesktopTextSelectionToolbar);
  expect(menu, findsOneWidget);
  expect(find.descendant(of: menu, matching: find.text(item)), findsOneWidget);
  final material = find.descendant(of: menu, matching: find.byType(Material));
  final panel = tester.getRect(material.first);
  final theme = Theme.of(tester.element(menu));
  final colour = tester
      .renderObject<RenderPhysicalShape>(
        find
            .descendant(
              of: material.first,
              matching: find.byType(PhysicalShape),
            )
            .first,
      )
      .color;
  expect(colour, theme.menuTheme.style!.backgroundColor!.resolve({}));
  if (theme.brightness == Brightness.dark) {
    expect(colour, theme.colorScheme.surfaceContainerHigh);
  }
  final buttons = find.descendant(of: menu, matching: find.byType(TextButton));
  expect(buttons, findsWidgets);
  final rects = [
    for (final button in buttons.evaluate())
      tester.getRect(find.byWidget(button.widget)),
  ];
  for (final button in buttons.evaluate()) {
    final shape = (button.widget as TextButton).style!.shape!.resolve({});
    expect(
      (shape! as RoundedRectangleBorder).borderRadius,
      BorderRadius.circular(AppRadius.sm),
    );
  }
  for (final (i, rect) in rects.indexed) {
    expect(rect.height, 40);
    expect(rect.left - panel.left, AppSpacing.xs);
    expect(panel.right - rect.right, AppSpacing.xs);
    expect(
      rect.top - (i == 0 ? panel.top : rects[i - 1].bottom),
      AppSpacing.xs,
    );
  }
  expect(panel.bottom - rects.last.bottom, AppSpacing.xs);
}

void main() {
  final desktop = TargetPlatformVariant({
    TargetPlatform.linux,
    TargetPlatform.windows,
  });

  testWidgets('a prompt\'s right-click menu: rounded items, inset', (
    tester,
  ) async {
    await _pumpChat(tester);
    await _rightClick(tester, _prompts, select: true);
    _expectRoundedMenu(tester, item: 'Copy');
    await tester.pumpWidget(const SizedBox());
  }, variant: desktop);

  testWidgets('a reply\'s right-click menu: rounded items, inset, in dark', (
    tester,
  ) async {
    await _pumpChat(tester, theme: AppTheme.dark());
    await _rightClick(tester, _replies, select: true);
    _expectRoundedMenu(tester, item: 'Copy');
    await tester.pumpWidget(const SizedBox());
  }, variant: desktop);

  testWidgets('the composer\'s right-click menu: rounded items, inset', (
    tester,
  ) async {
    // The composer takes pictures: with one alone on the clipboard its menu
    // offers Paste (owner, 2026-11-23), drawn as the other items are.
    final original = readClipboardImage;
    final originalFiles = readClipboardFiles;
    readClipboardImage = () async =>
        Uint8List.fromList(image.encodePng(image.Image(width: 1, height: 1)));
    // No files copied in a file manager, which the menu reads first.
    readClipboardFiles = () async => const [];
    addTearDown(() {
      readClipboardImage = original;
      readClipboardFiles = originalFiles;
    });
    await _pumpChat(tester);
    final composer = find.byType(TextField).first;
    await tester.enterText(composer, 'draft words');
    await tester.pumpAndSettle();
    await _rightClick(tester, composer);
    _expectRoundedMenu(tester, item: 'Select all');
    _expectRoundedMenu(tester, item: 'Paste');
    await tester.pumpWidget(const SizedBox());
  }, variant: desktop);

  testWidgets('an empty field with nothing to paste opens no empty menu', (
    tester,
  ) async {
    // No item to show (no text to cut, copy or select, none to paste): no
    // panel either, as Flutter's own menu does.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async =>
          call.method == 'Clipboard.hasStrings' ? {'value': false} : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: TextField(contextMenuBuilder: appTextContextMenu),
        ),
      ),
    );
    await _rightClick(tester, find.byType(TextField));
    expect(tester.takeException(), isNull);
    expect(find.byType(DesktopTextSelectionToolbar), findsNothing);
    await tester.pumpWidget(const SizedBox());
  }, variant: desktop);

  testWidgets('macOS keeps its own right-click menu', (tester) async {
    await _pumpChat(tester);
    await _rightClick(tester, _prompts);
    expect(find.byType(CupertinoDesktopTextSelectionToolbar), findsOneWidget);
    expect(find.byType(DesktopTextSelectionToolbar), findsNothing);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'phones keep the platform menu',
    (tester) async {
      await _pumpChat(tester);
      await tester.longPress(_prompts.first);
      await tester.pumpAndSettle();
      expect(
        find.byType(
          defaultTargetPlatform == TargetPlatform.iOS
              ? CupertinoTextSelectionToolbar
              : TextSelectionToolbar,
        ),
        findsOneWidget,
      );
      expect(find.byType(DesktopTextSelectionToolbar), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('Android\'s scroll thumb is rounded', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scrollbar(
          controller: controller,
          thumbVisibility: true,
          child: ListView(
            controller: controller,
            children: [for (var i = 0; i < 50; i++) Text('row $i')],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Flutter paints a square thumb as a rect, a rounded one as an rrect.
    expect(find.byType(Scrollbar), paints..rrect());
    expect(AppTheme.light().scrollbarTheme.radius, const Radius.circular(8));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
