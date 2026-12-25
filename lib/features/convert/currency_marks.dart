import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../ui/currency_identity_palette.dart';
import 'currency_info.dart' show markedCurrencies, regionalCurrencies;

/// Vector artwork for the currencies Convert lists that have no flag, drawn
/// beside flags at 16-48 px: one disc (radius .47 of the box, a hairline
/// rim) per currency, with a flat emblem on it. No raster, no fonts, so it
/// is the same on every platform and at every text scale.
///
/// Official marks, traced here as paths from the logos' known geometry:
/// - BTC, the Bitcoin logo (an orange disc, a white tilted B with two bars
///   at each end): public domain, en.bitcoin.it/wiki/Promotional_graphics.
/// - BCH, the Bitcoin Cash logo (the same tilted B on green): CC0,
///   Wikimedia Commons File:Bitcoin_Cash.png.
/// - LTC, the Litecoin logo (a blue disc, a white barred L): MIT, Litecoin
///   Foundation, per Wikimedia Commons File:Litecoin_Logo.jpg.
///
/// Regional marks, Buddy's own artwork, for the currencies several
/// countries or territories share (owner, 2026-11-26, Everyday currencies
/// B): XAF a globe with its equator, XOF a sunrise, XCD a sun over the sea,
/// XPF the Southern Cross and XCG an arc of islands over a wave. Convert
/// lists no other currency without a flag.
class CurrencyMarkPainter extends CustomPainter {
  const CurrencyMarkPainter(this.code, {this.dark = false});
  final String code;
  final bool dark;

  static const codes = {...markedCurrencies, ...regionalCurrencies};

  static const _white = CurrencyIdentityPalette.mark;

  static Color _disc(String code) => switch (code) {
    'BTC' => CurrencyIdentityPalette.bitcoin,
    'BCH' => CurrencyIdentityPalette.cash,
    'LTC' => CurrencyIdentityPalette.litecoin,
    'XAF' => CurrencyIdentityPalette.centralAfrica,
    'XOF' => CurrencyIdentityPalette.westAfrica,
    'XCD' => CurrencyIdentityPalette.caribbean,
    'XPF' => CurrencyIdentityPalette.pacific,
    _ => CurrencyIdentityPalette.antilles, // XCG
  };

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final c = Offset(s / 2, s / 2);
    canvas.drawCircle(c, s * .47, Paint()..color = _disc(code));
    canvas.drawCircle(
      c,
      s * .47 - s * .0075,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(.75, s * .03)
        ..color = dark
            ? CurrencyIdentityPalette.rimDark
            : CurrencyIdentityPalette.rimLight,
    );
    canvas.save();
    canvas.scale(s);
    switch (code) {
      case 'BTC':
      case 'BCH':
        _bitcoin(canvas);
      case 'LTC':
        _litecoin(canvas);
      case 'XAF':
        _equator(canvas);
      case 'XOF':
        _sunrise(canvas);
      case 'XCD':
        _sunAndSea(canvas);
      case 'XPF':
        _southernCross(canvas);
      default: // XCG
        _islandArc(canvas);
    }
    canvas.restore();
  }

  // All below draw in a unit box (the canvas is scaled by the size).

  Paint _stroke(double w, {StrokeCap cap = StrokeCap.round}) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = cap
    ..strokeJoin = StrokeJoin.round
    ..color = _white;

  Paint get _fill => Paint()..color = _white;

  void _bitcoin(Canvas canvas) {
    canvas.translate(.5, .5);
    canvas.rotate(14 * math.pi / 180);
    final b = Path()
      ..moveTo(-.11, -.22)
      ..lineTo(-.11, .22)
      ..moveTo(-.11, -.22)
      ..lineTo(.03, -.22)
      ..cubicTo(.16, -.22, .16, -.005, .03, -.005)
      ..lineTo(-.11, -.005)
      ..moveTo(.0, -.005)
      ..lineTo(.05, -.005)
      ..cubicTo(.2, -.005, .2, .22, .05, .22)
      ..lineTo(-.11, .22);
    final paint = _stroke(.085, cap: StrokeCap.butt)
      ..strokeJoin = StrokeJoin.miter;
    canvas.drawPath(b, paint);
    for (final x in const [-.045, .035]) {
      canvas.drawLine(
        Offset(x, -.32),
        Offset(x, -.22),
        _stroke(.055, cap: StrokeCap.butt),
      );
      canvas.drawLine(
        Offset(x, .22),
        Offset(x, .32),
        _stroke(.055, cap: StrokeCap.butt),
      );
    }
  }

  void _litecoin(Canvas canvas) {
    final paint = _stroke(.085, cap: StrokeCap.butt)
      ..strokeJoin = StrokeJoin.miter;
    canvas.drawPath(
      Path()
        ..moveTo(.41, .24)
        ..lineTo(.41, .74)
        ..lineTo(.68, .74),
      paint,
    );
    canvas.drawLine(const Offset(.30, .58), const Offset(.60, .44), paint);
  }

  void _equator(Canvas canvas) {
    const c = Offset(.5, .5);
    final p = _stroke(.05);
    canvas.drawCircle(c, .24, p);
    canvas.drawLine(const Offset(.26, .5), const Offset(.74, .5), p);
    canvas.drawOval(Rect.fromCenter(center: c, width: .22, height: .48), p);
  }

  void _sunrise(Canvas canvas) {
    const c = Offset(.5, .63);
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: .15),
      math.pi,
      math.pi,
      true,
      _fill,
    );
    canvas.drawLine(
      const Offset(.22, .66),
      const Offset(.78, .66),
      _stroke(.05),
    );
    for (var i = 1; i <= 5; i++) {
      final a = math.pi + i * math.pi / 6;
      canvas.drawLine(
        c + Offset(math.cos(a), math.sin(a)) * .22,
        c + Offset(math.cos(a), math.sin(a)) * .30,
        _stroke(.045),
      );
    }
  }

  Path _wave(double y, double x0, double x1) {
    final path = Path()..moveTo(x0, y);
    final n = 2;
    final w = (x1 - x0) / (n * 2);
    for (var i = 0; i < n; i++) {
      final x = x0 + i * 2 * w;
      path.quadraticBezierTo(x + w / 2, y - .07, x + w, y);
      path.quadraticBezierTo(x + 1.5 * w, y + .07, x + 2 * w, y);
    }
    return path;
  }

  void _sunAndSea(Canvas canvas) {
    canvas.drawCircle(const Offset(.5, .37), .105, _fill);
    canvas.drawPath(_wave(.58, .24, .76), _stroke(.05));
    canvas.drawPath(_wave(.72, .24, .76), _stroke(.05));
  }

  /// The Antilles as an arc of islands of different sizes over the sea.
  void _islandArc(Canvas canvas) {
    const c = Offset(.5, .95);
    const radius = .42;
    const sizes = [.05, .065, .08, .065, .05];
    for (var i = 0; i < sizes.length; i++) {
      final a = math.pi * (1.28 + i * .11);
      canvas.drawCircle(
        c + Offset(math.cos(a), math.sin(a)) * radius,
        sizes[i],
        _fill,
      );
    }
    canvas.drawPath(_wave(.78, .24, .76), _stroke(.05));
  }

  void _star(Canvas canvas, Offset c, double r) {
    final path = Path();
    for (var i = 0; i < 10; i++) {
      final a = -math.pi / 2 + i * math.pi / 5;
      final rad = i.isEven ? r : r * .45;
      final p = c + Offset(math.cos(a), math.sin(a)) * rad;
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(path..close(), _fill);
  }

  void _southernCross(Canvas canvas) {
    _star(canvas, const Offset(.5, .27), .105);
    _star(canvas, const Offset(.5, .73), .12);
    _star(canvas, const Offset(.28, .52), .105);
    _star(canvas, const Offset(.71, .44), .105);
    _star(canvas, const Offset(.61, .60), .06);
  }

  @override
  bool shouldRepaint(CurrencyMarkPainter old) =>
      code != old.code || dark != old.dark;
}
