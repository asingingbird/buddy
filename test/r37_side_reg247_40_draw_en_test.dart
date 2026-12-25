import 'package:buddy/features/draw/draw_screen.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/real_fonts.dart';
import 'support/reg247_40_sweeps.dart';

/// REG-247.40's sweeps for an empty Draw in English, a quarter of the 256
/// cases (support/reg247_40_sweeps.dart).
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  emptySetupSweeps(DrawScreen, const Locale('en'));
}
