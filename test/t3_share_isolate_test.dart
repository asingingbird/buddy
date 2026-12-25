import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/share/html_pdf.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_host.dart';

class _ObservedTurn extends ShareTurn {
  const _ObservedTurn(this.observed) : super(messageIds: const {'1'});
  final SendPort observed;

  @override
  String get reply {
    observed.send(Isolate.current.hashCode);
    return '```dart\nfinal answer = 42;\n```';
  }
}

class _ObservedPrinter extends HtmlPdf {
  final printed = Completer<void>();
  final pages = <String>[];
  final isolates = <int>[];

  @override
  Future<PrintedPdf> printToPdf(String html) async {
    pages.add(html);
    isolates.add(Isolate.current.hashCode);
    printed.complete();
    return (bytes: Uint8List.fromList([1]), pages: 1);
  }
}

void main() {
  testWidgets(
    'builds the shared HTML off UI isolate but prints on UI isolate',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final observed = ReceivePort();
      final isolates = <int>[];
      final subscription = observed.listen(
        (value) => isolates.add(value as int),
      );
      final printer = _ObservedPrinter();
      final mainIsolate = Isolate.current.hashCode;
      addTearDown(() async {
        await subscription.cancel();
        observed.close();
        await db.close();
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            htmlPdfProvider.overrideWithValue(printer),
          ],
          child: l10nHost(
            SharePage(turns: [_ObservedTurn(observed.sendPort)], initial: 0),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (!printer.printed.isCompleted &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      expect(isolates.any((isolate) => isolate != mainIsolate), isTrue);
      expect(printer.isolates, [mainIsolate]);
      expect(printer.pages.single, contains('answer'));
    },
  );
}
