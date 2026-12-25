import 'package:material_ui/material_ui.dart';

/// Owner-approved content colours, never UI/status roles, for the
/// currencies Convert lists without a flag: the official marks of three
/// (bitcoin, cash, litecoin) and Buddy's regional marks for the five that
/// several countries or territories share, painted by `CurrencyMarkPainter`
/// to sit beside the flags (DESIGN.md, Convert).
abstract final class CurrencyIdentityPalette {
  // Bitcoin's orange (public domain logo), Bitcoin Cash's green (CC0 logo)
  // and Litecoin's blue (MIT logo).
  static const bitcoin = Color(0xFFF7931A);
  static const cash = Color(0xFF0AC18E);
  static const litecoin = Color(0xFF345D9D);
  // The shared currencies' regional marks: XAF, XOF, XCD, XPF and XCG.
  static const centralAfrica = Color(0xFF2E8B57);
  static const westAfrica = Color(0xFFD9780F);
  static const caribbean = Color(0xFF1F8FC4);
  static const pacific = Color(0xFF5B63C9);
  static const antilles = Color(0xFF8E5BB5);
  // Emblem ink on the discs, and the hairline rim that parts a disc from the
  // page in each theme.
  static const mark = Color(0xFFFFFFFF);
  static const rimLight = Color(0x33202A38);
  static const rimDark = Color(0x3DFFFFFF);
}
