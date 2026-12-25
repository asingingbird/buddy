# Mirrored model licenses

Every artifact Buddy mirrors keeps its upstream license and attribution. This
directory holds the license text and provenance note that ship beside each
mirrored artifact, keyed by the `licenseDir` field in `../sources.json`.

`prepare` copies the matching directory into the staged tree, so a published
mirror is never a bare copy of someone else's weights.

| licenseDir | Artifacts | License | Attribution to preserve |
| --- | --- | --- | --- |
| `qwen3-asr` | `speech/qwen3-asr-0.6b`, `speech/qwen3-asr-1.7b` | Apache-2.0 | Alibaba Cloud Qwen team; ONNX exports via sherpa-onnx / zengshuishui |
| `sensevoice` | `speech/sensevoice` | FunASR Model License v1.1 | FunASR / Alibaba; model name `SenseVoiceSmall` must be retained |
| `kokoro` | `speech/kokoro-en` | Apache-2.0; bundled espeak-ng data GPL-3.0-or-later (`espeak-ng-COPYING`) | hexgrad Kokoro-82M v1.0; dataset attribution (Koniwa CC BY 3.0, SIWIS CC BY 4.0); espeak-ng source link |
| `ppocr-small` | `ocr/pp-ocrv6-small` (PP-OCRv6 small, PP-OCRv5 Korean recognizer) | Apache-2.0 | PaddlePaddle Authors (PaddleOCR) |
| `picodet-layout` | `ocr/picodet-layout` | Apache-2.0 | PaddlePaddle Authors (PaddleDetection / CDLA) |
| `silero-vad` | `vad/silero` | MIT | Silero Team |
| `onnxruntime` | `runtime/onnxruntime` (ONNX Runtime 1.31.0 libraries, for picos) | MIT; the components built in are listed in `ThirdPartyNotices.txt` | Microsoft Corporation; `ThirdPartyNotices.txt` as shipped in the release archives |
| `real-esrgan` | `upscale/realesr-general-x4v3`, `upscale/realesrgan-x4plus` (Real-ESRGAN in ONNX, for picos) | BSD-3-Clause | Xintao Wang et al. (Real-ESRGAN); the ONNX export by picos's `tool/upscale/convert.py`, with the networks of Real-ESRGAN and BasicSR |

The on-device chat models (Qwen3.5 4B and 9B GGUFs, and Gemma 3 4B before
them) are deliberately absent: Buddy no longer offers on-device chat models.
MeloTTS (`speech/melotts-zh-en`) is absent too, since on-device read-aloud
became English only. Pronunciation models (`pronunciation/en` and
`pronunciation/zh`) are absent since pronunciation feedback moved to the
chosen provider model. PP-OCRv6 medium (`ocr/pp-ocrv6-medium`, licenseDir
`ppocr`) is absent since the OCR download became PP-OCRv6 small with the
Korean recognizer; its `ppocr` NOTICE stays as the record of the copy
uploaded. Copies already uploaded to the mirror stay there, unreferenced by
the app.

## Provenance of the bundled assets

`ocr/picodet-layout` and `vad/silero` are staged from the assets committed in
this repository rather than re-downloaded, so the mirror publishes exactly
the bytes Buddy ships. PP-OCRv6 small and the Korean recognizer are
downloaded from the official PaddlePaddle ONNX repositories, with the
general dictionary from GreatV/oar-ocr v0.7.0 and the Korean one from
PaddleOCR; they are not app-bundled models. `sources.json` pins each file's size, SHA-256 and source.
The ONNX Runtime libraries are not Buddy's: picos, the same owner's image
viewer, downloads them from the mirror. Microsoft publishes them only inside
its release archives, so each is extracted from its archive, pinned by the
archive's SHA-256 as well as its own.
The Real-ESRGAN models are picos's too. Real-ESRGAN publishes them only as
PyTorch weights, so picos's `tool/upscale/convert.py` exports them to ONNX;
they are staged from its output with `prepare --from` and pinned by their
SHA-256, which the script reproduces. The NOTICE names the weights each was
converted from and their SHA-256.

## Adding a license

Create `<licenseDir>/LICENSE` with the upstream text, verbatim, plus
`<licenseDir>/NOTICE` naming the original authors and any modification (for
example a quantization or an ONNX export). Never paraphrase a license.
