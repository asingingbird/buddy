import 'package:material_ui/material_ui.dart';

import '../settings/voice_models_screen.dart';
import 'ocr_models_section.dart';

/// The local-model sections (re-exported by `local_model_sections.dart`).
///
/// This library is the ONLY place `providers_screen.dart` reaches the
/// speech-model section and the OCR section from.

/// The downloadable speech (STT / TTS) model section, plus the
/// cloud-speech providers it manages alongside them.
Widget? buildVoiceModelsSection() => const VoiceModelsSection();

/// The on-device OCR model section.
Widget? buildOcrModelsSection() => const OcrModelsSection();
