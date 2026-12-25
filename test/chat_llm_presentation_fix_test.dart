import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  testWidgets(
    'stored terminal markers are localized for cards, Copy and Share',
    (tester) async {
      late AppLocalizations l10n;
      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) {
              l10n = AppLocalizations.of(context);
              return const SizedBox();
            },
          ),
        ),
      );
      expect(
        presentChatError(l10n, 'chat.finish:contentFilter'),
        l10n.chatReplySafety,
      );
      expect(presentChatError(l10n, 'chat.finish:length'), l10n.chatReplyLimit);
      expect(
        presentChatError(l10n, 'chat.finish:thinkingLimit'),
        l10n.chatThinkingUsedOutputLimit,
      );
      expect(l10n.chatThinkingUsedOutputLimit, contains('Providers & models'));
      expect(l10n.chatThinkingUsedOutputLimit, contains('Edit'));
      expect(l10n.chatThinkingUsedOutputLimit, contains('output token limit'));
      expect(
        presentChatError(l10n, 'chat.finish:toolLimit'),
        l10n.chatToolRoundLimit,
      );
      expect(
        presentChatError(l10n, 'chat.attachmentRejected:raw rejection'),
        l10n.chatAttachmentRejected,
      );
      expect(l10n.chatFetchCount(0), '0 pages read');
      expect(l10n.chatFetchCount(1), '1 page read');
      expect(l10n.chatFetchCount(2), '2 pages read');
      for (final code in [403, 404]) {
        final request = RequestOptions(path: 'download');
        final error = DioException(
          requestOptions: request,
          type: DioExceptionType.badResponse,
          response: Response(requestOptions: request, statusCode: code),
        );
        final message = describeError(l10n, error, context: ErrorContext.chat);
        expect(message, l10n.errorHttpStatus(code));
        expect(message, isNot(contains('chat model')));
        expect(message, isNot(contains('API key')));
      }
      expect(
        describeError(
          l10n,
          const LlmError(LlmErrorKind.cancelled, 'cancel'),
          context: ErrorContext.chat,
        ),
        '',
      );
      expect(
        describeError(
          l10n,
          StateError('secret native exception'),
          context: ErrorContext.chat,
        ),
        l10n.errorGeneral,
      );
    },
  );

  testWidgets('mixed Chinese and kana tags only kana spans Japanese', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        const Scaffold(
          body: AppMarkdown(data: '中文骨直、引用「かな」后的中文。', fontSize: 16),
        ),
      ),
    );
    final japanese = <String>[];
    void visit(InlineSpan span) {
      if (span is TextSpan) {
        if (span.style?.locale?.languageCode == 'ja' && span.text != null) {
          japanese.add(span.text!);
        }
        for (final child in span.children ?? const <InlineSpan>[]) {
          visit(child);
        }
      }
    }

    for (final widget in tester.allWidgets.whereType<RichText>()) {
      visit(widget.text);
    }
    expect(japanese.join(), contains('かな'));
    expect(japanese.join(), isNot(contains('中文')));
    expect(japanese.join(), isNot(contains('骨')));
  });

  test(
    'Japanese detection excludes shared middle dot and length punctuation',
    () {
      expect(AppTypography.isJapaneseText('中文・中文ー'), isFalse);
      expect(AppTypography.isJapaneseText('かな'), isTrue);
    },
  );
}
