import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/domain/llm/llm_error.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    test(
      'XC-66.2 $locale tool context propagates through typed wrappers',
      () async {
        final l10n = await AppLocalizations.delegate.load(locale);
        const cause = LlmError(
          LlmErrorKind.contextLengthExceeded,
          'private detail',
        );
        for (final error in [cause, const ToolServiceFailure(cause)]) {
          expect(
            describeError(l10n, error, context: ErrorContext.tool),
            l10n.toolErrorContextLength,
          );
          expect(
            describeErrorNotice(
              l10n,
              error,
              context: ErrorContext.tool,
            ).message,
            l10n.toolErrorContextLength,
          );
          expect(
            describeError(l10n, error, context: ErrorContext.chat),
            l10n.chatErrorContextTooLong,
          );
        }
        expect(
          describeError(
            l10n,
            const LlmError(LlmErrorKind.network, ''),
            context: ErrorContext.tool,
          ),
          l10n.errorNetwork,
        );
      },
    );
  }
  test('known failures never expose raw details in Chinese', () {
    final l10n = AppLocalizationsZh();
    for (final kind in LlmErrorKind.values) {
      expect(
        describeError(
          l10n,
          LlmError(kind, 'raw provider diagnostic'),
          context: ErrorContext.chat,
        ),
        isNot(contains('raw provider diagnostic')),
      );
    }
    expect(
      describeError(
        l10n,
        const FormatException('raw diagnostic'),
        context: ErrorContext.chat,
      ),
      l10n.errorGeneral,
    );
    expect(
      describeError(
        l10n,
        Exception('raw diagnostic'),
        context: ErrorContext.chat,
      ),
      l10n.errorGeneral,
    );
  });

  test('service failure preserves its typed network cause', () {
    final l10n = AppLocalizationsZh();
    expect(
      describeError(
        l10n,
        const ToolServiceFailure(SocketException('raw detail')),
        context: ErrorContext.tool,
      ),
      l10n.errorNetwork,
    );
    expect(
      describeError(
        l10n,
        ToolServiceFailure(
          DioException(
            requestOptions: RequestOptions(),
            type: DioExceptionType.cancel,
          ),
        ),
        context: ErrorContext.tool,
      ),
      isEmpty,
    );
  });

  testWidgets('panel preserves an already localized message', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
          body: SharedErrorPanel(
            error: 'Localized cause',
            errorContext: ErrorContext.chat,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Localized cause'), findsOneWidget);
  });
  group('describeError mappings', () {
    testWidgets('maps LlmError kinds to localized text', (tester) async {
      late AppLocalizations l10n;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) {
              l10n = AppLocalizations.of(context);
              return const Placeholder();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        describeError(
          l10n,
          const LlmError(LlmErrorKind.authInvalid, ''),
          context: ErrorContext.chat,
        ),
        l10n.errorAuth,
      );
      expect(
        describeError(
          l10n,
          const LlmError(LlmErrorKind.quotaExceeded, ''),
          context: ErrorContext.chat,
        ),
        l10n.errorQuota,
      );
      expect(
        describeError(
          l10n,
          const LlmError(LlmErrorKind.rateLimited, ''),
          context: ErrorContext.chat,
        ),
        l10n.errorRateLimit,
      );
      expect(
        describeError(
          l10n,
          const LlmError(LlmErrorKind.network, ''),
          context: ErrorContext.chat,
        ),
        l10n.errorNetwork,
      );
      expect(
        describeError(
          l10n,
          const LlmError(LlmErrorKind.timeout, ''),
          context: ErrorContext.chat,
        ),
        l10n.errorTimeout,
      );
      expect(
        describeError(
          l10n,
          const LlmError(LlmErrorKind.server, ''),
          context: ErrorContext.chat,
        ),
        l10n.errorServer,
      );
      expect(
        describeError(
          l10n,
          const SocketException('offline'),
          context: ErrorContext.chat,
        ),
        l10n.errorNetwork,
      );
      expect(
        describeError(
          l10n,
          DioException(
            requestOptions: RequestOptions(),
            type: DioExceptionType.connectionError,
          ),
          context: ErrorContext.chat,
        ),
        l10n.errorNetwork,
      );
    });
  });

  group('SharedErrorPanel widget', () {
    testWidgets('renders message and retry button when onRetry provided', (
      tester,
    ) async {
      var retried = false;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SharedErrorPanel(
              error: const SocketException('no internet'),
              onRetry: () => retried = true,
              errorContext: ErrorContext.chat,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SharedErrorPanel), findsOneWidget);
      expect(
        find.text('Network error. Check your connection.'),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(retried, isTrue);
    });
  });
}
