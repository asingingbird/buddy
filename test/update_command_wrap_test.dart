import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:buddy/core/support_config.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/update_check_controller.dart';
import 'package:buddy/features/settings/widgets/update_check_row.dart';
import 'package:buddy/services/update/update_action.dart';
import 'package:buddy/services/update/update_checker.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

// Check for updates' command to copy, in a narrow window (owner,
// 2026-12-01, SE-SET-57.14 C): where it doesn't fit one line, each command
// after "&&" starts a line and lines break only between words, so
// "--only-upgrade" is never split, with space above and below the text in
// its box; Copy, and copying a selection, give the command on one line.
// Drawn in the bundled code font, DroidSansMono, at its real widths.

/// Answers Check for updates with [body].
class _Server implements HttpClientAdapter {
  _Server(this.body);

  final String body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    body,
    200,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );

  @override
  void close({bool force = false}) {}
}

const _download =
    'https://github.com/asingingbird/buddy/releases/download/v1.2.0';

/// The website's latest.json with 1.2.0 out.
final _latest = jsonEncode({
  'version': '1.2.0',
  'notes': 'https://github.com/asingingbird/buddy/releases/tag/v1.2.0',
  'downloads': {
    'flatpak': '$_download/io.github.asingingbird.buddy-1.2.0.flatpak',
    'deb': 'https://asingingbird.github.io/buddy/apt',
  },
});

const _flatpakCommand =
    'flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak';

void main() {
  setUpAll(() async {
    await (FontLoader('DroidSansMono')..addFont(
          Future.value(
            ByteData.sublistView(
              File('assets/fonts/DroidSansMono-Regular.ttf').readAsBytesSync(),
            ),
          ),
        ))
        .load();
  });

  tearDown(SupportConfig.debugReset);

  /// About in a [channel] build, [width] px wide, after Check for updates
  /// found 1.2.0.
  Future<void> pumpUpdate(
    WidgetTester tester, {
    DistChannel channel = DistChannel.deb,
    required double width,
    Locale locale = const Locale('en'),
    double textScale = 1,
  }) async {
    // A fresh tree for each window: About and its check start again.
    await tester.pumpWidget(const SizedBox());
    SupportConfig.debugRunAs(
      SupportConfig(
        channel: channel,
        privacyPolicy: PolicyUrl.tryParse('https://example.test/privacy'),
        email: SupportEmail.tryParse('support@example.test'),
      ),
    );
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        updateCheckerProvider.overrideWithValue(
          UpdateChecker(adapter: _Server(_latest), abi: Abi.linuxX64),
        ),
      ],
    );
    addTearDown(c.dispose);
    final size = Size(width, 1600);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: l10nProviderHost(
          c,
          const AboutSettingsScreen(),
          locale: locale,
          theme: AppTheme.light(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(UpdateCheckRow));
    await tester.pumpAndSettle();
  }

  Finder command() => find.descendant(
    of: find.byType(UpdateCheckRow),
    matching: find.byType(SelectableText),
  );

  /// The command's text as the box shows it.
  String shown(WidgetTester tester) =>
      tester.widget<SelectableText>(command()).data!;

  /// The field that draws the command.
  RenderEditable editable(WidgetTester tester) => tester
      .state<EditableTextState>(
        find.descendant(of: command(), matching: find.byType(EditableText)),
      )
      .renderEditable;

  /// The lines the command is drawn on, each as its characters, by where
  /// each character's box lies: a line the text wraps itself counts.
  List<String> drawnLines(WidgetTester tester) {
    final text = shown(tester);
    final field = editable(tester);
    final lines = <double, StringBuffer>{};
    for (var i = 0; i < text.length; i++) {
      if (text[i] == '\n') continue;
      final boxes = field.getBoxesForSelection(
        TextSelection(baseOffset: i, extentOffset: i + 1),
      );
      expect(boxes, hasLength(1), reason: 'offset $i');
      lines
          .putIfAbsent(boxes.single.top.roundToDouble(), StringBuffer.new)
          .write(text[i]);
    }
    final tops = lines.keys.toList()..sort();
    return [for (final top in tops) '${lines[top]}'];
  }

  /// The command box: the hairline box around the text and Copy.
  Rect box(WidgetTester tester) => tester.getRect(
    find.ancestor(of: command(), matching: find.byType(DecoratedBox)).first,
  );

  group('the .deb\'s apt command', () {
    for (final width in [320.0, 360.0, 390.0]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets(
          '${width.toInt()} px (${locale.languageCode}): each command '
          'starts a line, and lines break only between words',
          (tester) async {
            await pumpUpdate(tester, width: width, locale: locale);
            final text = shown(tester);
            // The words as typed, each break in a space's place.
            expect(text.replaceAll('\n', ' '), aptUpgradeCommand);
            final lines = text.split('\n');
            expect(lines.length, greaterThan(1), reason: 'a narrow window');
            // The second command starts a line, after the && that ends the
            // first; from Buddy's narrowest Linux window up the first
            // command has its line, and on a 320 px phone it takes two.
            final end = lines.indexWhere((l) => l.endsWith('update &&'));
            expect(end, isNot(-1));
            expect(lines[end + 1], startsWith('sudo apt'));
            if (width >= 360) {
              expect(lines.first, 'sudo apt update &&');
              expect(lines[1], startsWith('sudo apt install'));
            }
            expect(lines, isNot(contains(startsWith('&&'))));
            // Drawn on those lines and no others: no line breaks itself, so
            // --only-upgrade is whole.
            expect(drawnLines(tester), lines);
            expect(
              lines.where((l) => l.contains('--only-upgrade')),
              hasLength(1),
            );
            // Space above and below the text inside its box.
            final textRect = tester.getRect(command());
            expect(textRect.top - box(tester).top, greaterThanOrEqualTo(8));
            expect(
              box(tester).bottom - textRect.bottom,
              greaterThanOrEqualTo(8),
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets('larger text: measured at the reader\'s size', (tester) async {
      await pumpUpdate(tester, width: 360, textScale: 1.3);
      final lines = shown(tester).split('\n');
      final end = lines.indexWhere((l) => l.endsWith('update &&'));
      expect(end, isNot(-1));
      expect(lines[end + 1], startsWith('sudo apt'));
      // Drawn on the lines shown: each measured at 1.3×, none too wide.
      expect(drawnLines(tester), lines);
      expect(lines, contains(startsWith('--only-upgrade')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a desktop-wide window keeps it on one line', (tester) async {
      await pumpUpdate(tester, width: 1280);
      expect(shown(tester), aptUpgradeCommand);
      expect(drawnLines(tester), [aptUpgradeCommand]);
    });

    testWidgets('lines break only where the next word doesn\'t fit, at any '
        'width', (tester) async {
      // Every window from Buddy's narrowest Linux window to one that fits
      // the command, at fractional widths too: the lines drawn are the
      // lines shown, each as full as the next word allows.
      for (var width = 360.0; width <= 700; width += 7.3) {
        await pumpUpdate(tester, width: width);
        // Measured in the style the field draws with.
        final style = editable(tester).text!.style;
        double measure(String line) {
          final painter = TextPainter(
            text: TextSpan(text: line, style: style),
            textDirection: TextDirection.ltr,
          )..layout();
          final width = painter.maxIntrinsicWidth;
          painter.dispose();
          return width;
        }

        final lines = shown(tester).split('\n');
        expect(drawnLines(tester), lines, reason: '$width px');
        if (lines.length == 1) continue;
        // The text's room: what the box gives it, less the caret's 2 px
        // and the 1 px gap the field keeps at a line's end.
        final room = editable(tester).constraints.maxWidth - 3;
        for (var i = 0; i + 1 < lines.length; i++) {
          expect(measure(lines[i]), lessThanOrEqualTo(room), reason: '$width');
          if (lines[i].endsWith('&&')) continue;
          var next = lines[i + 1].split(' ').first;
          if (lines[i + 1].startsWith('$next &&')) next = '$next &&';
          expect(
            measure('${lines[i]} $next'),
            greaterThan(room),
            reason: '$width px: "$next" fits after "${lines[i]}"',
          );
        }
      }
    });
  });

  testWidgets('the .flatpak\'s command breaks between words too, and the '
      'bundle\'s name, wider than a line, wraps where the line runs out', (
    tester,
  ) async {
    await pumpUpdate(tester, channel: DistChannel.flatpak, width: 360);
    final text = shown(tester);
    expect(text.replaceAll('\n', ' '), _flatpakCommand);
    final lines = text.split('\n');
    expect(lines, contains('io.github.asingingbird.buddy-1.2.0.flatpak'));
    final drawn = drawnLines(tester);
    // --user whole on one line; the name on lines of its own, more than one.
    expect(drawn.where((l) => l.contains('--user')), hasLength(1));
    expect(drawn.length, greaterThan(lines.length));
    expect(
      drawn.sublist(lines.length - 1).join(),
      'io.github.asingingbird.buddy-1.2.0.flatpak',
    );
    expect(tester.takeException(), isNull);
  });

  test('DESIGN.md says so, beside the wrapping rule it differs from', () {
    final design = File(
      'DESIGN.md',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    for (final words in [
      'Where a command doesn\'t fit one line, each command after `&&` starts '
          'a line (`sudo apt update &&`, then `sudo apt install …`), an '
          'operator ending the line of the word before it, and lines break '
          'only between words, so `--only-upgrade` and `--user` stay whole',
      'Copy, and copying a selection, give the command on one line, its '
          'breaks as spaces (owner, 2026-12-01, SE-SET-57.14 C).',
      'and so does a command to copy, which breaks only at spaces, so an '
          'option a user may type stays whole (Check for updates; owner, '
          '2026-12-01, SE-SET-57.14 C).',
    ]) {
      expect(design, contains(words));
    }
  });

  group('copying gives the command on one line', () {
    late String? copied;

    setUp(() => copied = null);

    void mockClipboard(WidgetTester tester) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
    }

    testWidgets('Copy', (tester) async {
      mockClipboard(tester);
      await pumpUpdate(tester, width: 360);
      expect(shown(tester), contains('\n'));
      await tester.tap(
        find.descendant(
          of: find.byType(UpdateCheckRow),
          matching: find.byType(CopyButton),
        ),
      );
      await tester.pump();
      expect(copied, aptUpgradeCommand);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('Ctrl+A, Ctrl+C, and part of it', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        mockClipboard(tester);
        await pumpUpdate(tester, width: 360);
        expect(shown(tester), contains('\n'));
        await tester.tap(command());
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(copied, aptUpgradeCommand);

        // A selection across a break: the words, a space between them.
        final start = aptUpgradeCommand.indexOf('update');
        final end = aptUpgradeCommand.indexOf(' install');
        final field = tester.state<EditableTextState>(
          find.descendant(of: command(), matching: find.byType(EditableText)),
        );
        field.userUpdateTextEditingValue(
          field.textEditingValue.copyWith(
            selection: TextSelection(baseOffset: start, extentOffset: end),
          ),
          SelectionChangedCause.keyboard,
        );
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(copied, 'update && sudo apt');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('the right-click menu\'s Copy', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        mockClipboard(tester);
        await pumpUpdate(tester, width: 360);
        expect(shown(tester), contains('\n'));
        final field = tester.state<EditableTextState>(
          find.descendant(of: command(), matching: find.byType(EditableText)),
        );
        field.selectAll(SelectionChangedCause.keyboard);
        await tester.pump();
        field.showToolbar();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy').last);
        await tester.pumpAndSettle();
        expect(copied, aptUpgradeCommand);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
