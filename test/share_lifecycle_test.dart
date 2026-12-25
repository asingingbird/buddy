import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/share/html_pdf.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/save_document_action.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Printer extends HtmlPdf {
  final started = Completer<void>();
  final result = Completer<PrintedPdf>();

  @override
  Future<PrintedPdf> printToPdf(String html) {
    started.complete();
    return result.future;
  }
}

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<NavigatorState> open(
    WidgetTester tester, {
    required ShareDelivery deliver,
    HtmlPdf? printer,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          htmlPdfProvider.overrideWithValue(printer),
        ],
        child: l10nHost(
          SharePage(
            turns: const [
              ShareTurn(messageIds: {'1'}, prompt: 'Question', reply: 'Answer'),
            ],
            initial: 0,
            deliver: deliver,
          ),
          messages: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    final preparing = AppLocalizations.of(
      tester.element(find.byType(SharePage)),
    ).sharePreparing;
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while ((printer is _Printer
              ? !printer.started.isCompleted
              : find.text(preparing).evaluate().isNotEmpty) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    return tester.state<NavigatorState>(find.byType(Navigator).first);
  }

  for (final finishDismissal in [false, true]) {
    testWidgets('does not deliver when preparation finishes after dismissal '
        '(transition finished: $finishDismissal)', (tester) async {
      final printer = _Printer();
      final delivered = <ShareFile>[];
      final navigator = await open(
        tester,
        printer: printer,
        deliver: (file) async {
          delivered.add(file);
          return SaveDocumentOutcome.shared;
        },
      );
      await tester.tap(find.text('PDF'));
      await tester.pump();
      await tester.tap(find.text('Share').last);
      await tester.pump();
      navigator.pop();
      if (finishDismissal) await tester.pump(const Duration(seconds: 1));

      printer.result.complete((bytes: Uint8List.fromList([1]), pages: 1));
      await tester.pumpAndSettle();

      expect(delivered, isEmpty);
      expect(find.byType(SharePage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('does not pop the screen underneath when delivery finishes '
      'after dismissal', (tester) async {
    final result = Completer<SaveDocumentOutcome>();
    final navigator = await open(tester, deliver: (_) => result.future);
    await tester.tap(find.text('Share').last);
    await tester.pump();
    navigator.pop();
    await tester.pumpAndSettle();

    result.complete(SaveDocumentOutcome.shared);
    await tester.pumpAndSettle();

    expect(find.byType(SharePage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('does not pop another route when delivery finishes under it', (
    tester,
  ) async {
    final result = Completer<SaveDocumentOutcome>();
    final navigator = await open(tester, deliver: (_) => result.future);
    await tester.tap(find.text('Share').last);
    await tester.pump();
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Other route')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    result.complete(SaveDocumentOutcome.shared);
    await tester.pumpAndSettle();

    expect(find.text('Other route'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('does not show an error when preparation fails after dismissal', (
    tester,
  ) async {
    final printer = _Printer();
    final navigator = await open(
      tester,
      printer: printer,
      deliver: (_) async => SaveDocumentOutcome.shared,
    );
    await tester.tap(find.text('PDF'));
    await tester.pump();
    await tester.tap(find.text('Share').last);
    await tester.pump();
    navigator.pop();
    await tester.pumpAndSettle();

    printer.result.completeError(StateError('Printer unavailable'));
    await tester.pumpAndSettle();

    expect(find.text('View'), findsNothing);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SharePage)),
      listen: false,
    );
    expect(container.read(notificationServiceProvider), isEmpty);
    expect(find.byType(SharePage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
