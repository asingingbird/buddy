import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:buddy/domain/llm/llm_error.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_failure_panel.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The owner's FAMILY-ADVICE A (2026-11-19): every place that turns an error
/// into words says what it is, Chat, a session (Call, the Workshop) or a
/// tool, with no default, so no place outside Chat tells you to start a new
/// chat. Draw's error lines get the tools' existing sentence.
void main() {
  test('every place that shows an error names its place', () {
    final sites = _scanLib();
    expect(
      [
        for (final MapEntry(key: path, value: found) in sites.entries)
          for (final site in found)
            if (site.place.startsWith('missing'))
              '$path: line ${site.line}: ${site.place}',
      ],
      isEmpty,
      reason:
          'Name the place: context: ErrorContext.chat only in Chat, '
          'ErrorContext.session in Call and the Workshop, ErrorContext.tool '
          'everywhere else (owner, 2026-11-19, FAMILY-ADVICE A).',
    );
    expect(
      [
        for (final MapEntry(key: path, value: found) in sites.entries)
          for (final site in found)
            if (site.place == 'forwards' && !_forwarders.contains(path))
              '$path: line ${site.line}: ${site.place}',
      ],
      isEmpty,
      reason:
          'A place passed on in a variable: name it here, or, for a helper '
          'whose callers each name theirs, list its file in _forwarders.',
    );
    expect(
      {
        for (final MapEntry(key: path, value: found) in sites.entries)
          path: found.map((s) => s.place).join(' '),
      },
      _places,
      reason:
          'A place that shows an error was added, removed or changed: choose '
          'its place and list it here.',
    );
  });

  test('only Chat gives Chat\'s advice', () {
    final sites = _scanLib();
    bool chatTurn(String path, String fn) =>
        _chatTurnsElsewhere.contains(path) && fn == 'presentChatError';
    expect([
      for (final MapEntry(key: path, value: found) in sites.entries)
        for (final site in found)
          if (site.place == 'chat'
              ? !_chatFiles.contains(path) && !chatTurn(path, site.fn)
              : _chatFiles.contains(path))
            '$path: line ${site.line}: ${site.fn} ${site.place}',
    ], isEmpty);
  });

  test('the presenter has no default place', () {
    final presenter = File(
      'lib/ui/widgets/error_presenter.dart',
    ).readAsStringSync();
    expect(presenter, isNot(contains('ErrorContext context =')));
    expect(presenter, isNot(contains('this.errorContext =')));
    expect(
      RegExp(r'required ErrorContext context,').allMatches(presenter),
      hasLength(3), // describeError, describeErrorNotice, presentStoredError
    );
    expect(presenter, contains('required this.errorContext,'));
    expect(
      File('lib/ui/widgets/image_pick_error.dart').readAsStringSync(),
      contains('  ErrorContext errorContext,\n  Object error, ['),
    );
  });

  test('the scan sees every form, and only real sites', () {
    expect(
      _sites('''
      // describeError(l10n, e) in a comment is not a site.
      const prose = "describeError(l10n, e)";
      String a() => describeError(l10n, e);
      String b() => describeError(l10n, e, context: ErrorContext.tool);
      String c() => describeErrorNotice(l10n, e).message;
      String d() => presentStoredError(l10n, s, context: ErrorContext.chat);
      Widget e() => SharedErrorPanel(error: e);
      Widget f() => const SharedErrorPanel(error: 'x', errorContext: ErrorContext.session);
      void g() => reportImagePickError(c, ref, 'draw', e, stack);
      void h() => reportImagePickError(c, ref, 'draw', ErrorContext.tool, e);
      String i() => describeError(l10n, e, context: place);
      String j() => explainLlmError(l10n, e);
      String k() => other.describeError(l10n, e);
      String l() => presentChatError(l10n, s);
      ''').map((s) => 'line ${s.line}: ${s.place}'),
      [
        'line 3: missing (describeError)',
        'line 4: tool',
        'line 5: missing (describeErrorNotice)',
        'line 6: chat',
        'line 7: missing (SharedErrorPanel)',
        'line 8: session',
        'line 9: missing (reportImagePickError)',
        'line 10: tool',
        'line 11: forwards',
        'line 12: chat',
        'line 14: chat',
      ],
    );
  });

  // The owner's words for a tool (XC-66.2 A), which Draw now gives.
  const tool = {
    'en':
        'This text is too long for the current model. Choose a model that '
        'handles longer text.',
    'zh': '当前模型放不下这么长的文字。请换用能处理更长文字的模型。',
  };
  const tooLong = DrawBackendFailure(
    LlmError(
      LlmErrorKind.contextLengthExceeded,
      'This request exceeds the maximum prompt length.',
    ),
  );
  for (final locale in ['en', 'zh']) {
    test('Draw\'s too-long line gives the tools\' sentence ($locale)', () {
      final l10n = lookupAppLocalizations(Locale(locale));
      expect(drawFailureLabel(l10n, tooLong), tool[locale]);
      expect(
        drawFailureLabel(l10n, tooLong),
        isNot(l10n.chatErrorContextTooLong),
      );
      // Its other lines keep their words.
      expect(
        drawFailureLabel(
          l10n,
          const DrawBackendFailure(LlmError(LlmErrorKind.network, '')),
        ),
        l10n.errorNetwork,
      );
    });

    testWidgets('Draw\'s error card shows it ($locale)', (tester) async {
      await tester.pumpWidget(
        l10nHost(
          const DrawFailurePanel(failure: tooLong),
          locale: Locale(locale),
          scaffold: true,
        ),
      );
      expect(find.text(tool[locale]!), findsOneWidget);
      final l10n = lookupAppLocalizations(Locale(locale));
      expect(find.text(l10n.chatErrorContextTooLong), findsNothing);
    });
  }
}

/// Chat's own places: its controller, its screen and its history drawer.
const _chatFiles = {
  'lib/features/chat/chat_controller.dart',
  'lib/features/chat/chat_screen.dart',
  'lib/features/sessions/history_drawer.dart',
};

/// A Chat conversation's turn shown outside Chat, with Chat's words: the
/// Workshop's chat picker shows a picked chat's failed turn as Chat does
/// (coordinator's ruling, 2026-11-19, FAMILY-ADVICE A). Only its
/// presentChatError call may name Chat there.
const _chatTurnsElsewhere = {
  'lib/features/agents/workshop/session_attach_picker.dart',
};

/// The helpers that pass their caller's place on.
const _forwarders = {
  'lib/ui/widgets/error_presenter.dart',
  'lib/ui/widgets/image_pick_error.dart',
};

/// Every place that turns an error into words, in source order, and the
/// place it names (owner, 2026-11-19, FAMILY-ADVICE A).
///
/// Chat's controller, screen and history drawer name Chat, as does the
/// Workshop's chat picker for a Chat conversation's turn. Call's reply,
/// topics and failed saves, its call list, and the Workshop name a session.
/// Speech (dictation and voices, in Call too: one turn or one reply, as
/// Call's checks), the tools, Settings, model downloads and sharing name a
/// tool. The presenter and the image-pick helper pass their caller's place
/// on.
const _places = <String, String>{
  'lib/features/agents/workshop/session_attach_picker.dart': 'chat session',
  'lib/features/agents/workshop/workshop_controller.dart':
      'session session session',
  'lib/features/agents/workshop/workshop_replies.dart': 'session session',
  'lib/features/agents/workshop/workshop_screen.dart': 'session session',
  // A call's failed save names the session, as Chat's names Chat (owner,
  // 2026-11-30, CALL-58 B).
  'lib/features/call/call_controller.dart':
      'session session tool tool tool session session tool',
  // A word recording the proxy couldn't fetch names a tool, as Lookup's
  // would (owner, 2026-11-27, CALL-54.2 A).
  'lib/features/call/call_screen.dart':
      'session session session tool tool tool tool tool',
  'lib/features/chat/chat_controller.dart':
      'chat chat chat chat chat chat chat chat',
  'lib/features/chat/chat_screen.dart': 'chat chat chat chat chat',
  'lib/features/convert/convert_controller.dart': 'tool',
  'lib/features/convert/convert_screen.dart': 'tool',
  'lib/features/dictionary/dictionary_controller.dart': 'tool tool tool tool',
  'lib/features/dictionary/dictionary_screen.dart': 'tool tool',
  'lib/features/dictionary/saved_words_screen.dart': 'tool tool',
  'lib/features/dictionary/widgets/explore_panel.dart': 'tool',
  'lib/features/draw/annotation_editor.dart': 'tool tool tool',
  // A generation's background time that can't be had says so as a
  // tool's error (owner, 2026-11-30, DRAW-48 A).
  'lib/features/draw/draw_controller.dart': 'tool tool tool tool',
  'lib/features/draw/draw_history_drawer.dart': 'tool',
  'lib/features/draw/draw_screen.dart': 'tool tool tool tool tool',
  'lib/features/models/model_download_coordinator.dart': 'tool',
  'lib/features/models/ocr_readiness_notice.dart': 'tool tool',
  'lib/features/ocr/ocr_screen.dart': 'tool',
  'lib/features/ocr/ocr_screen_controller.dart': 'tool',
  'lib/features/providers/ocr_models_section.dart': 'tool',
  'lib/features/providers/provider_test_button.dart': 'tool',
  'lib/features/providers/providers_screen.dart':
      'tool tool tool tool tool tool tool tool tool tool',
  'lib/features/scribe/scribe_controller.dart': 'tool',
  'lib/features/scribe/scribe_screen.dart': 'tool tool tool',
  'lib/features/sessions/history_drawer.dart': 'chat chat chat',
  'lib/features/settings/cloud_speech_models_section.dart': 'tool tool',
  'lib/features/settings/update_check_controller.dart': 'tool',
  'lib/features/settings/voice_models_screen.dart': 'tool',
  'lib/features/share/share_page.dart': 'tool',
  'lib/features/translate/translate_controller.dart':
      'tool tool tool tool tool',
  'lib/features/translate/translate_read_aloud.dart': 'tool',
  'lib/features/translate/translate_screen.dart': 'tool',
  'lib/features/voice/mic_button.dart': 'tool',
  'lib/features/voice/voice_status_controller.dart': 'tool',
  'lib/features/weather/tool_error_view.dart': 'tool',
  'lib/features/weather/weather_controller.dart': 'tool tool',
  'lib/features/weather/weather_screen.dart': 'tool tool',
  'lib/services/search/search_service_provider.dart': 'tool',
  'lib/ui/widgets/error_presenter.dart': 'forwards forwards forwards forwards',
  'lib/ui/widgets/image_pick_error.dart': 'forwards',
  'lib/ui/widgets/model_tags_dialog.dart': 'tool',
  'lib/ui/widgets/provider_connection_fields.dart': 'tool',
};

const _fns = {
  'describeError',
  'describeErrorNotice',
  'presentStoredError',
  'SharedErrorPanel',
  'reportImagePickError',
  ..._chatWrappers,
};

/// Chat's own wrappers (chat_controller.dart): they always give Chat's words.
const _chatWrappers = {'explainLlmError', 'presentChatError'};

/// Each lib file's places, in source order.
Map<String, List<({int line, String fn, String place})>> _scanLib() => {
  for (final entity in Directory('lib').listSync(recursive: true))
    if (entity is File && entity.path.endsWith('.dart'))
      if (_sites(entity.readAsStringSync()) case final sites
          when sites.isNotEmpty)
        entity.path.replaceAll('\\', '/'): sites,
};

List<({int line, String fn, String place})> _sites(String source) {
  final parsed = parseString(content: source, throwIfDiagnostics: false);
  final visitor = _Sites(parsed.lineInfo);
  parsed.unit.accept(visitor);
  return visitor.sites;
}

class _Sites extends RecursiveAstVisitor<void> {
  _Sites(this.lines);
  final LineInfo lines;
  final sites = <({int line, String fn, String place})>[];

  void _check(String fn, ArgumentList arguments, int offset) {
    final named = {
      for (final a in arguments.arguments.whereType<NamedArgument>())
        a.name.lexeme: a.argumentExpression,
    };
    final positional = arguments.arguments.whereType<Expression>().toList();
    final Expression? place = switch (fn) {
      _ when _chatWrappers.contains(fn) => null,
      // Its place comes after the tag, before the error.
      'reportImagePickError' =>
        positional.length > 3 && _isPlace(positional[3]) ? positional[3] : null,
      'SharedErrorPanel' => named['errorContext'],
      _ => named['context'],
    };
    final line = lines.getLocation(offset).lineNumber;
    sites.add((
      line: line,
      fn: fn,
      place: switch (place) {
        _ when _chatWrappers.contains(fn) => 'chat',
        PrefixedIdentifier(:final identifier) when _isPlace(place) =>
          identifier.name,
        SimpleIdentifier() => 'forwards',
        _ => 'missing ($fn)',
      },
    ));
  }

  static bool _isPlace(Expression e) =>
      e is PrefixedIdentifier && e.prefix.name == 'ErrorContext';

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // Unresolved, `SharedErrorPanel(…)` parses as a call too.
    if (node.target == null && _fns.contains(node.methodName.name)) {
      _check(node.methodName.name, node.argumentList, node.offset);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final type = node.constructorName.type.name.lexeme;
    if (_fns.contains(type)) _check(type, node.argumentList, node.offset);
    super.visitInstanceCreationExpression(node);
  }
}
