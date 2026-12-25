import 'dart:ui' as ui;

import 'package:buddy/ui/tokens.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Tests the actual ink above the Call pill, not just an assigned overlay.
Future<void> expectCallStopPaint(WidgetTester tester, Finder stop) async {
  final pill = find.ancestor(of: stop, matching: find.byType(Material)).first;
  final rect = tester.getRect(pill);
  final boundaryFinder = find.byKey(const ValueKey('call-stop-scene'));
  final boundary = tester.renderObject<RenderRepaintBoundary>(boundaryFinder);
  final origin = tester.getTopLeft(boundaryFinder);
  final point = Offset(rect.left + 5, rect.center.dy);
  Future<Color?> pixel() => tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final x = (point.dx - origin.dx).floor();
    final y = (point.dy - origin.dy).floor();
    final offset = (y * image.width + x) * 4;
    final result = Color.fromARGB(
      bytes!.getUint8(offset + 3),
      bytes.getUint8(offset),
      bytes.getUint8(offset + 1),
      bytes.getUint8(offset + 2),
    );
    image.dispose();
    return result;
  });

  final surface = AppColors.surface(Brightness.dark);
  final error = AppColors.error(Brightness.dark);
  // Drain the idle action's tap splash before testing its replacement Stop.
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  expect(await pixel(), surface);
  void expectTint(Color? actual, double opacity) {
    final expected = Color.alphaBlend(
      error.withValues(alpha: opacity),
      surface,
    );
    expect(actual, isNotNull);
    expect(actual!.r, closeTo(expected.r, 1 / 255));
    expect(actual.g, closeTo(expected.g, 1 / 255));
    expect(actual.b, closeTo(expected.b, 1 / 255));
  }

  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  try {
    await mouse.moveTo(point);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expectTint(await pixel(), 0.16);
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 300));
    Focus.of(tester.element(stop)).requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expectTint(await pixel(), 0.16);
    final touch = await tester.startGesture(point);
    try {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(await pixel(), isNot(surface));
    } finally {
      await touch.cancel();
    }
  } finally {
    await mouse.removePointer();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }
}
