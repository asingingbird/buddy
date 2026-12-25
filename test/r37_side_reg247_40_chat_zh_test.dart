import 'package:buddy/features/chat/chat_screen.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/real_fonts.dart';
import 'support/reg247_40_sweeps.dart';

/// REG-247.40's sweeps for an empty Chat in Chinese, a quarter of the 256
/// cases (support/reg247_40_sweeps.dart).
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  emptySetupSweeps(ChatScreen, const Locale('zh'));
}
