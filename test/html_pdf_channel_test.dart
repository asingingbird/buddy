// The share screen's PDF printer hands its page and its PDF to the app's
// runner as files (PLAT-38). As a channel argument a share with many
// pictures (a page of a hundred MB or more) was copied whole into Android's
// Java heap by Flutter's codec, and its OutOfMemoryError ended Buddy before
// the user had picked a format; the PDF came back the same way.
import 'dart:convert';
import 'dart:io';

import 'package:buddy/features/share/html_pdf.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('html_pdf');
  late Directory root;
  late HtmlPdf printer;
  final calls = <MethodCall>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('html-pdf-');
    printer = HtmlPdf(folder: () async => root);
    calls.clear();
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await root.delete(recursive: true);
  });

  void runner(Future<Object?> Function(Map<Object?, Object?> args) print) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return print(call.arguments as Map<Object?, Object?>);
        });
  }

  // A page as large as the shares that ended Buddy is not needed: what goes
  // over the channel must not grow with the page at all.
  final page = '<!doctype html><p>Draw · 画</p>${'x' * 300000}';
  final pdf = Uint8List.fromList(utf8.encode('%PDF-1.7 two pages'));

  test('the page goes as a file and the PDF comes back as one: the channel '
      'carries two paths and a page count', () async {
    runner((args) async {
      expect(args.keys, unorderedEquals(['page', 'pdf']));
      expect(File(args['page']! as String).readAsStringSync(), page);
      await File(args['pdf']! as String).writeAsBytes(pdf);
      return {'pages': 2};
    });
    final printed = await printer.printToPdf(page);
    expect(printed.bytes, pdf);
    expect(printed.pages, 2);
    final message = const StandardMethodCodec().encodeMethodCall(calls.single);
    expect(message.lengthInBytes, lessThan(1024));
  });

  test(
    'both files are gone once the PDF is read, or the runner fails',
    () async {
      runner((args) async {
        await File(args['pdf']! as String).writeAsBytes(pdf);
        return {'pages': 1};
      });
      await printer.printToPdf(page);
      expect(root.listSync(), isEmpty);

      runner((args) async {
        throw PlatformException(code: 'not_printed', message: 'renderer gone');
      });
      await expectLater(
        printer.printToPdf(page),
        throwsA(isA<PlatformException>()),
      );
      expect(root.listSync(), isEmpty);
    },
  );

  test('no page count or no PDF file is no PDF', () async {
    runner((args) async => {'pages': 1});
    await expectLater(printer.printToPdf(page), throwsStateError);
    runner((args) async {
      await File(args['pdf']! as String).writeAsBytes(pdf);
      return {'pages': 0};
    });
    await expectLater(printer.printToPdf(page), throwsStateError);
    expect(root.listSync(), isEmpty);
  });

  // PLAT-44 line 4 (and PLAT-38 on Android): when the web engine's content
  // process ends mid-print (a crash, or the system ending it for memory under
  // a very large page), no other callback comes. Without a handler the PDF
  // row waited for good on iOS and macOS, and Android ended Buddy. The
  // runners can't run here, so this reads them: each handles the end by
  // finishing the print with a failure.
  group('a print whose web engine stopped ends with an error', () {
    String body(String source, String signature) {
      final start = source.indexOf(signature);
      expect(start, isNonNegative, reason: 'no $signature');
      final open = source.indexOf('{', start + signature.length);
      var depth = 0;
      for (var i = open; i < source.length; i++) {
        if (source[i] == '{') depth++;
        if (source[i] == '}' && --depth == 0) {
          return source.substring(open, i + 1);
        }
      }
      fail('unbalanced $signature');
    }

    for (final runner in ['ios', 'macos']) {
      test('$runner: WebKit content process', () {
        final swift = File('$runner/Runner/HtmlPdf.swift').readAsStringSync();
        final handler = body(
          swift,
          'func webViewWebContentProcessDidTerminate(_ webView: WKWebView)',
        );
        expect(handler, contains('finish(.failure('));
        // finish runs the completion once; a late layout must not print
        // after it.
        expect(
          body(swift, 'private func finish('),
          contains('self.completion = nil'),
        );
        final late = runner == 'ios' ? 'func render()' : 'func printPage()';
        expect(
          body(swift, late),
          startsWith('{\n    guard completion != nil else { return }'),
        );
      });
    }

    test('android: WebView renderer', () {
      final kotlin = File(
        'android/app/src/main/kotlin/android/print/HtmlPdfWriter.kt',
      ).readAsStringSync();
      final handler = body(kotlin, 'override fun onRenderProcessGone(');
      expect(handler, contains('finish.done(0, '));
      expect(handler, contains('return true'));
    });
  });
}
