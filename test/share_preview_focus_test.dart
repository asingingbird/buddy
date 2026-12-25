import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/share/html_pdf.dart' show htmlPdfProvider;
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/save_document_action.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'support/l10n_host.dart';

class _Launcher extends UrlLauncherPlatform {
  final opened = <String>[];
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}

/// A reply whose link is in view, then twelve short paragraphs, then a link
/// cut off under the preview's 150 px.
final _reply = [
  'Read [the ferry page](https://ferry.example.com/) first.',
  for (var i = 1; i <= 12; i++) 'Paragraph $i of the answer.',
  'The source is [the EU page](https://europa.eu/).',
].join('\n\n');

/// CHAT-56.6 A (owner, 2026-11-27): on the Share screen a turn's reply
/// preview takes no keyboard focus, so Tab goes from row to row and never
/// stops on a link or badge in a preview, a hidden one below its 150 px cut
/// included, which scrolled the preview to its end for good. A click or tap
/// on a link in a preview still opens it. Links elsewhere keep their Tab
/// stops (test/reply_link_keyboard_test.dart).
void main() {
  late _Launcher launcher;
  late AppDatabase db;

  setUp(() {
    final previous = UrlLauncherPlatform.instance;
    launcher = _Launcher();
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() => UrlLauncherPlatform.instance = previous);
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          htmlPdfProvider.overrideWithValue(null),
        ],
        child: l10nHost(
          SharePage(
            turns: [
              ShareTurn(
                messageIds: const {'u1', 'a1'},
                prompt: 'Where do ferries leave?',
                reply: _reply,
              ),
              const ShareTurn(
                messageIds: {'u2', 'a2'},
                prompt: 'Thanks',
                reply: 'You are welcome.',
              ),
            ],
            initial: 0,
            title: 'Ferries',
            deliver: (_) async => SaveDocumentOutcome.saved,
          ),
          theme: AppTheme.light(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The first turn's preview: its clamp's scroll position.
  ScrollPosition clamp(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byWidgetPredicate(
                (w) =>
                    w is SingleChildScrollView &&
                    w.physics is NeverScrollableScrollPhysics,
              ),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  /// Whether the keyboard's focus is inside a reply preview.
  bool inPreview() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    var inside = false;
    context.visitAncestorElements((e) {
      if (e.widget is AppMarkdown) inside = true;
      return !inside;
    });
    return inside;
  }

  testWidgets('Tab goes through the screen without stopping in a preview, '
      'which keeps its start', (tester) async {
    await pump(tester);
    expect(clamp(tester).pixels, 0);
    final stops = <Rect>[];
    for (var i = 0; i < 12; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(inPreview(), isFalse, reason: 'Tab $i stopped in a preview');
      expect(clamp(tester).pixels, 0, reason: 'Tab $i scrolled the preview');
      stops.add(FocusManager.instance.primaryFocus!.rect);
    }
    // It went round the screen's own stops: the rows among them.
    expect(stops.toSet().length, greaterThan(2));
  });

  testWidgets('a click on a link in a preview still opens it', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await pump(tester);
      await tester.tapOnText(find.textRange.ofSubstring('the ferry page'));
      await tester.pumpAndSettle();
      expect(launcher.opened, ['https://ferry.example.com/']);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
