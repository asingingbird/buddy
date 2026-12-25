import 'package:material_ui/material_ui.dart';

import '../../ui/text/flag_text.dart';
import 'currency_info.dart';
import 'currency_marks.dart';

/// A shared identity for picker, triggers and loading marquee: the flag of
/// the currency's country or region, the official mark of BTC, BCH or LTC,
/// or the regional mark of XOF, XAF, XCD, XPF or XCG. Convert lists no other
/// currency (`convertListsCurrency`).
class CurrencyIdentity extends StatelessWidget {
  const CurrencyIdentity(this.code, {super.key, this.size = 24});
  final String code;
  final double size;

  /// Same-country currencies share a flag; each mark is its own.
  static String identityKey(String code) =>
      CurrencyMarkPainter.codes.contains(code) ||
          !isRegionFlag(currencyInfoOf(code).flag)
      ? code
      : currencyInfoOf(code).flag;

  /// A graphic, as an icon is: it keeps its [size] at every text size, the
  /// system text scale included, so a flag drawn as text always fits its box
  /// (DESIGN.md: ordinary icons are a fixed size).
  @override
  Widget build(BuildContext context) =>
      MediaQuery.withNoTextScaling(child: _identity(context));

  Widget _identity(BuildContext context) {
    if (CurrencyMarkPainter.codes.contains(code)) {
      return ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          child: CustomPaint(
            painter: CurrencyMarkPainter(
              code,
              dark: Theme.of(context).brightness == Brightness.dark,
            ),
          ),
        ),
      );
    }
    final flag = currencyInfoOf(code).flag;
    // A code with neither is never listed, so never drawn: its box stays.
    if (!isRegionFlag(flag)) return SizedBox.square(dimension: size);
    return ExcludeSemantics(
      child: SizedBox(
        width: size,
        height: size,
        child: Center(
          // One em tall, the box's height: the flag's ink sits inside it,
          // where the theme's taller line was cut by the box.
          child: Text.rich(
            TextSpan(
              children: buildFlagAwareSpans(
                flag,
                TextStyle(fontSize: size, height: 1),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
