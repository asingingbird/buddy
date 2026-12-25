# debug_tools

Tracked, reusable diagnostic tools for Buddy. **Not part of the app build.**

Per [`docs/ARCHITECTURE.md` §1.4](../docs/ARCHITECTURE.md), every debug tool we
build lives here, is committed to git, and — where it touches production
behavior — **imports the app's real code** (`package:buddy`) instead of copying
it. A tool that duplicates production logic drifts and lies about what the app
does, so drift is not allowed.

Each subfolder has its own `pubspec.yaml`. A package that depends on Buddy
also depends on the Flutter SDK: run `flutter pub get` inside it before use.
The diagnostic entry points still run with `dart run` after dependency setup.

---

## `ocr/` — OCR pipeline (PP-OCRv6 det+rec via dart_onnx)

Imports `OcrEngine` and `LayoutAnalyzer` from `package:buddy`, using the app's
downloaded PP-OCRv6 package via `BUDDY_OCR_MODEL_DIR` and bundled layout model.
BGR preprocessing, detection threshold, tall-image tiling and decoding therefore
match what ships. No diagnostic-only confidence or shape filter alters results.

`dart run` builds dart_onnx's own ONNX Runtime (1.27.0) through its build hook
and loads it, so the tools need no library path (checked on Linux x64;
Apple-silicon Macs get the same hook, not yet run there). The app bundles that
1.27.0 only on macOS; on Android, Linux and Windows it binds sherpa-onnx's
ONNX Runtime 1.28.2 instead (`pubspec.yaml`'s `external_platforms`,
`THIRD_PARTY_NOTICES.md`), so there the tools run a different ONNX Runtime
from the app. The hook leaves the library
at `.dart_tool/lib/libonnxruntime.so` (`libonnxruntime.dylib` on macOS);
`bin/load_probe.dart` asks for it in `DART_ONNX_LIB_PATH`, and every tool takes
another ONNX Runtime from it:

```sh
export BUDDY_OCR_MODEL_DIR="$HOME/Library/Containers/io.github.asingingbird.Buddy/Data/Library/Application Support/io.github.asingingbird.Buddy/ocr_models/pp-ocrv6-small"
cd debug_tools/ocr && flutter pub get
export ORT="$PWD/.dart_tool/lib/libonnxruntime.dylib"  # after a first dart run
```

| Tool | What it does | Run (from `debug_tools/ocr`) |
|------|--------------|------------------------------|
| `bin/ocr_boxes.dart` | Draws the app's recognized line boxes (`recognizeDocument`) in red and prints each line's box and text. | `dart run bin/ocr_boxes.dart <in.jpg> <out.png>` |
| `bin/ocr.dart` | Prints the app's recognized source lines and normalized boxes. | `dart run bin/ocr.dart <image>` |
| `bin/dump_lines.dart` | Prints the app's recognized line boxes, gapAbove, reading order and region. | `dart run bin/dump_lines.dart <image>` |
| `bin/load_probe.dart` | Opens detection and recognition sessions and prints their input/output metadata; it takes no image. | `DART_ONNX_LIB_PATH=$ORT dart run bin/load_probe.dart` |
| `bin/layout_boxes.dart` | Runs the bundled PicoDet layout model (`layout_cdla.onnx`) and draws its text-block boxes | `dart run bin/layout_boxes.dart <in> <out>` |
| `bin/bench.dart` | Times the real engine's OCR stages on each image after a warm-up run; `--dump DIR` writes each image's recognized lines and the chains Translate sends, for an evaluation scorer. Other files replace the package's models with `--det`, `--rec`, `--dict`, `--layout` and `--korean-rec`/`--korean-dict`; `--script korean` reads with the Korean recognizer first. `--threads N` sets the threads a run may use (0, the default, is ONNX Runtime's own count), `--spin 1` lets them spin between runs and `--arena 1` keeps each session's largest buffers; the app does neither. | `dart run bin/bench.dart [--runs N] [--threads N] [--spin 1] [--arena 1] [--dump DIR] IMAGE...` |

---

## Adding a new debug tool

1. Put it under `debug_tools/<area>/bin/`.
2. If it exercises app behavior, `import 'package:buddy/...'` — never copy app
   source into the tool.
3. Add a row to the table above.
4. Commit it. Debug tools are part of the repo, not scratch files.
