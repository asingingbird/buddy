# OCR evaluation set

Synthetic images with known text, for measuring the OCR engine before and
after a change (see `docs/IMAGE_TRANSLATION_DESIGN.md` §4 and §7). Nothing is
committed but the scripts: the images are generated on demand.

```sh
python3 make_eval.py /tmp/ocr-eval              # writes images + truth.json
cd .. && dart build cli -t bin/bench.dart -o /tmp/ocr-bench
BUDDY_OCR_MODEL_DIR=<model dir> /tmp/ocr-bench/bundle/bin/bench \
  --layout ../../assets/ocr/layout_cdla.onnx --dump /tmp/ocr-out /tmp/ocr-eval/*.png /tmp/ocr-eval/*.jpg
python3 eval/score.py /tmp/ocr-eval /tmp/ocr-out
python3 eval/score.py --same /tmp/ocr-out-before /tmp/ocr-out   # unchanged images
```

`bench --dump` makes its folder if it is missing. For `--same`, run the bench
once on the code before the change with `--dump /tmp/ocr-out-before`, and
again after it with `--dump /tmp/ocr-out`.

Cases: screenshots (English, Chinese, Japanese and Korean at several sizes),
photos with noise and a slight tilt, hard cases (11 px, light grey, coloured
backgrounds, blur, low resolution, noise), tilted and turned pages, keystone,
tilted labels, 14 px text in large photos, dense 14 px text in 4K
screenshots and photographed pages, close columns and table cells, and
vertical Chinese and Japanese. Requires Pillow, numpy, DejaVu and Noto Sans
CJK fonts. `BUDDY_OCR_MODEL_DIR` is only read.
