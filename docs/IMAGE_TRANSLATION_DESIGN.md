# Image Translation Design

Owners: Translate / OCR. Rewritten 2026-11-21 from the code at `e706cf8a`; it
replaces the August redesign proposal, whose implemented parts are described
here as they are today. §9 records what is built and is updated with every
change; the earlier task list is retired
(2026-11-23).

## 1. Scope

Translate turns a picked, dropped or pasted image into a translated copy of
it: on-device OCR finds and reads the text, a chat model translates it, and the
app paints the translations over the source text. The OCR tool reads pictures as Translate
does (`recognizeDocument`, then Translate's chains as its blocks; review,
2026-11-23); before, it used `recognizeWithLayout`, which joined each
paragraph's lines in the worker, since removed with its paragraph grouping.
It keeps each picture it read as a card, as Translate's image cards (owner,
2026-11-23): `ocr.history` holds the newest 50 with their blocks and each
line's box (bounds, corners for a tilted line, and its letters' places in
thousandths of the line, each a step from the last), and a failed card's
kind of failure (`failure`) with, for a read that threw, its cause as
`storeError` keeps it, never a sentence: the card words it when shown, in the
language of the moment (`ocrErrorText`, XC-69.5; an older card's sentence is
shown as it was kept); the pictures in the
attachment store, carried by backups and kept by the launch's recount;
Search filters the cards by text. A card is its picture across the card
(owner, 2026-11-24): Translate's scan while it is read, then each line
outlined as the scan outlines Translate's lines, and each line's text laid
over its box in clear glyphs stretched to it (turned along a tilted line's
corners), one selection area per picture whose order is the reading order
(`OcrLineSelectionDelegate`: an edge goes to the line nearest it, the lines
between are selected whole), copied a block as its paragraph, or its lines
for a column of short labels (`ocrKeepsLines`). Each letter
spans the place the recognizer read it in (`OcrTextLine.charEdges`, as
PaddleOCR's word boxes): the greedy CTC decode keeps each character's run
of steps (`ctcDecodePlaced`; the steps span the crop resized whole, nothing
padded), two characters part halfway between their runs' middles, a letter
beside a space keeps half the gap to its word's next letter (a space is
read anywhere in its gap), a word's ends then move onto its ink within 1.5
steps (`ocrEdgesOnInk`, the crop's border its background), and the places
go through the crop (turned when read upside down) onto the line's axis
(`ocrEdgesAlong`), trimmed with the text; a level line read upside down,
and places that don't fit the text, keep the even stretch. The overlay
sizes each letter by letter spacing measured in its font. On the small
package a 48 px line's word starts land within a sixth of a letter of
their ink, level or tilted (an even stretch put one 30 px out). Its text,
each block as one paragraph (a column of short labels keeps its lines),
opens from the card's bar as Translate's
translated text does; Lines or Paragraphs went (`ocr.textLayout` retired). A vision
model's reading has no boxes: its card is the picture alone. Translate and
the OCR tool keep the card being worked on in view (`WorkingCardFollow`):
whole and as near the list's bottom as that allows, from its top when
taller than the list, the first of a pick still working (one stopped is
done with; one done before it could be shown is shown once), until a scroll
the follow did not make. The OCR tool opens on its newest card the same way
(`hold`: from its top when taller than the list, kept so as its size settles;
TR-41 line 6 C).

Targets, in order: screenshots (phone and desktop), documents, menus and signs
photographed with a phone. Recognition and layout run offline; translation
uses any configured chat model, vision or not.

## 2. Owner decisions in force

These came from owner reviews and stay true through every change below.

- Working image cards are scanned (IMG-13 A, 2026-11-22; §5.9). With the
  system's Reduce motion they keep the image beneath a 60% themed surface
  scrim, and an opaque surface label in onSurface says the stage, drawn
  whole over the pane, keeps contrast whatever the image (fifth review,
  2026-11-01, where it was a disc behind a spinner).
- The text sheet offers whole-result Read aloud beside Copy through
  `TranslateReadAloud`, shared with text cards. Image history saves the run's
  target language (`language`) for voice choice; older rows fall back to the
  current target. Speech is user-invoked, owned and cancelled per control, and
  a missing voice uses the shared temporary toast.
- XC-22: deleting an image card detaches and cancels its OCR and translation at
  once and offers the shared eight-second Undo. Every history save in between
  keeps the pending card and its attachment. Without Undo the removal is saved
  before the file is released. Quitting on a computer stores open removals
  first; sending a phone or tablet to the background stores them at once. Only
  a crash or force quit inside the window leaves both data and media. Undo
  restores order and results, not a spinner or a restarted request.
- REG-277 (A, 2026-11-17; the output limit under the count, owner
  2026-11-23): a partial batch failure shows its count, then the output
  limit's remedy when a reply reached it, then, when a request threw, the
  last request's localized cause, each on its own centred red line; a run's
  error comes first. Malformed replies keep the count alone.
  `ImageEntry.batchCause` is transient and cleared on a new run; history and
  backup keep only the count and the output-limit flag.
- XC-66.2 (A, 2026-11-18): context-length failures in image requests and batch
  causes use the tool-neutral instruction to choose a model that handles
  longer text.
- Korean (IMG-3 A, 2026-11-21): on-device OCR reads Korean with its own
  recognizer (§5.7). The "cannot read Korean" copy is gone: the catalog
  summary, the model notes and the website no longer say it, and a picture
  with no readable text says "No text found in the image." in both tools.
- Tier (IMG-1 A, 2026-11-21): the OCR download is PP-OCRv6 small
  (`pp-ocrv6-small`, §3.1).
- Later answers hold as built: the twenty-first review's (2026-11-25:
  TR-42 C, TR-44.2 B, TR-44.3 A, TR-44.4 B, TR-44.5 A to TR-44.10 A), TR-44.1
  A (2026-11-26) and the twenty-second review's (2026-11-27: TR-45 A, TR-46
  A, TR-47.1 A to TR-47.4 A, TR-47.6 A, TR-47.7 A, REG-313 A, XC-71.5 A and
  the choices kept with them) and the twenty-third review's (2026-11-28:
  TR-48 C, TR-49.1 A, REG-315.3 B, TR-49.3 A, TR-01 A, TR-49.5 A, TR-49.6 A
  and DOC-AA15.15 B; 2026-11-29: TR48-READINGS A, REG3153-TILT A,
  TR491-LARGE A, GIF-UNDECODABLE A, TR01-READINGS B, which narrows TR-49.5
  A, and TR496-WAIT B, which replaces TR-49.6 A; 2026-11-30: TILT-ROOM A and
  TR01-LANGUAGE A) and the twenty-fourth review's (2026-11-30: TR-52 A,
  TR-54.3 A; 2026-12-01: SE-TR-52 B, which puts IMG-10 B's walls back at
  three quarters of the matched size, and BD-TR-54.3 B, which keeps an
  indented two-line paragraph at its start). §9 says what each built.

## 3. The pipeline today

As built; each change since the 2026-11-22 rewrite carries its date in its
text. §5 records why each part is as it is and what it
replaced; this section is what runs.

```text
image bytes
  → decode (platform codec, else EXIF-aware Dart)        ocr_frame.dart, ocr_engine.dart
  → detect (DB, 960 px; long pictures in strips)         ocr_engine.dart, ocr_strips.dart
  → lines: level rows, or along their own axis           ocr_postprocess.dart, ocr_geometry.dart
  → joined lines and columns split, small lines found    ocr_gutters.dart, ocr_engine.dart
  → read each line, the best of up to four ways          ocr_engine.dart, ocr_geometry.dart
  → its ink colour and stroke weight                     ocr_ink.dart
  → layout blocks, fallback regions, reading order       layout_analyzer.dart, ocr_chains.dart
  → frames and rules (walls)                             ocr_rules.dart
  → duplicates and icon glyphs dropped                   ui_ocr_cleanup.dart
  → lines read under 0.8 left as they are                ocr_document.dart, translate_image_batch.dart
  → chains of lines that may be one flow                 ocr_chains.dart
  → batched requests; the model's units and headings     translate_controller.dart, translate_image_batch.dart
  → one box per translated unit, shown as batches come   translate_controller.dart
  → masks, plates and fitted text                        translate_overlay.dart, translate_overlay_helpers.dart
```

OCR runs in one background isolate (`OcrIsolate`) that loads the models once
and is disposed after three idle minutes. Translate prewarms it when an image
is picked; the OCR tool when it opens. Requests are read one at a time, and
each picture is decoded only when its turn comes, so pictures picked together
never hold all their frames at once; one cancelled while it waits is skipped.

### 3.1 Models

| Model | Where | Size | Used for |
|---|---|---|---|
| PP-OCRv6 small det | download `pp-ocrv6-small` | 9.9 MB | text detection |
| PP-OCRv6 small rec + dict | same download | 21.2 MB + 75 KB | reading lines (18,708 characters) |
| PP-OCRv5 Korean rec + dict | same download | 13.4 MB + 47 KB | Korean lines (11,945 characters, §5.7) |
| PicoDet-S CDLA layout | bundled `assets/ocr/layout_cdla.onnx` | 7.4 MB | text blocks (10 classes) |

Downloads come only from Buddy's two ModelScope mirrors, with sizes and sha256
pinned in `tool/model_mirror/sources.json` and the generated
`lib/services/models/mirror/mirror_manifest.dart`; the upstream publisher is
never a fallback (`docs/MODEL_MIRROR_DESIGN.md`). The first readiness check of a
process hashes the downloaded files (cached by size and mtime afterwards) and
the layout copy, in a background isolate.

The download is 44.6 MB (about 43 MB in the binary units the app and website
show). It replaced the 138.7 MB medium package (IMG-1 A), which nothing reads
any more. An installed medium package stays on disk until the user deletes it:
Settings lists it under Unused models on disk as replaced by PP-OCRv6
(`OcrModelCatalog.retired`, `UnusedOcrModelStorage`), and its Delete takes its
partial, staging and set-aside folders and its download row with it (owner,
2026-11-24: retired models are marked, not deleted at launch). The mirror
keeps its uploaded copy unreferenced.

PP-OCRv6's dictionary has no Hangul, Cyrillic, Arabic, Thai, Devanagari or
Hebrew (checked 2026-11-21); Latin with accents, Greek, CJK and kana are
covered. Hangul comes from the Korean recognizer.

### 3.2 Decode

In the app, `OcrService` first decodes with the platform codec
(`decodeOcrFrame`): the picture exactly as Flutter shows it, as straight RGBA,
handed to the worker without a copy. Pictures over 16 MP, bytes the codec
cannot read, and tools without Flutter use `decodeOcrImage` in the worker
instead. That decodes with the pure-Dart `image` package and turns the
picture as Flutter shows it: JPEG by its EXIF orientation when stored as one
SHORT (TR-35, TR-36), WebP by its EXIF orientation. Boxes are therefore in the
coordinates of the picture a card draws. Either way the picture is then
flattened (`ocrFlattened`, review 2026-11-23): grey, palette and 16-bit
pictures become 8-bit RGB (the package read a grey pixel's green and blue as
0, so grey reached the models as red only), a leftover orientation tag is
cleared, and transparency is laid over white under dark ink or black under
light ink, from the mean luma of the opaque pixels: every reader takes RGB
only, and a fully transparent pixel decodes as black, so black text on a
transparent PNG read as no text.

### 3.3 Detection

- The picture is resized so its long side is at most 960 px (each side a
  multiple of 32; shrunk by area past 2×, §5.6) and normalized as BGR with
  ImageNet's mean and std. A picture more than twice as long as it is wide is
  read in overlapping strips at native scale; a line cut by a strip's edge is
  left to the strip that saw it whole. Detecting a phone screenshot (2–3
  times as tall as wide) in one run of 1 or 1.5 MP instead was measured and
  dropped (review, 2026-11-23): 150–190 ms less detection, but Chinese
  screenshots read 98.1–98.9% instead of 99.0–100%.
- `dbBoxes` thresholds the probability map at 0.2 and takes 4-connected
  components (area at least 8). On a page within 1° of level, components on
  one row (overlapping by half the smaller height, at most 1.2 median heights
  apart) merge into axis-aligned line boxes. Long regions at least 3° off
  level become lines of their own along their axis, with corners (`quad`)
  and an angle; on a tilted page rows are grouped in its turned frame (§5.2).
- Boxes the detector joined are cut apart: two columns across a gutter
  (`ocr_gutters.dart`, §5.5), and on a picture shrunk more than 3×, lines of
  small text found again at full resolution, cut at empty rows and reached
  along their ink (§5.6). There is no score filter and no unclip; crops pad
  instead. A filter on a component's mean score, as PaddleOCR's box
  threshold, was measured and dropped (review, 2026-11-23): at 0.4 to 0.6
  dense small text read 49.9–74.9% instead of 99.6% (its components score
  low on a shrunk map, where the small-text pass needs them), for at most
  1% less time. The masks are bytes, a tenth of the memory of bools.

### 3.4 Recognition

- Each line is read from a crop padded 6% along it and 35% across, sampled
  upright along its axis when it has one, 48 px high, alone (batch 1); a
  level crop at least 1.5× taller than wide that reads unsure is read down
  its height too, as a column (§5.8). Inputs are built from the image's
  bytes (`ocr_tensor.dart`).
- `ctcDecodeScored` takes the argmax per step, collapses repeats and drops
  blanks, stopping a step's scan at the first class over one half; the
  line's confidence is the mean probability of its characters (§5.4).
- A line read under 0.9 is read again turned 180°, and by the other
  recognizer too (Korean in Auto); another reading wins only by 0.1
  (`readBestWay`, §5.3, §5.7). A Korean source reads with the Korean
  recognizer first, PP-OCRv6 second.
- Each line's crop also gives its ink colour and stroke weight (`ocrInkOf`,
  IMG-8); the weight is measured but no longer used.

### 3.5 Layout, regions and order

`LayoutAnalyzer` runs PicoDet-S (608×800, score ≥ 0.4, per-class NMS at 0.5).
A block lying 70% or more inside another, of any class, is dropped, keeping
a table, then text, then the larger (`dropNestedLayoutBlocks`, review
2026-11-23): a page photo came back as a text block and a figure block
almost alike, a phone screenshot as a block with two more inside it, and a
paragraph's first line went to one region and the rest to another. Each
line joins the block it overlaps most (at least 18% of the line's area); a
line no block holds continues the block ending just above it, within its
own height and across half its width (`layoutBlockContinued`: the model
often leaves a paragraph's last line out), the region growing to hold it;
the rest are cut into fallback regions at their widest empty bands, as
chains cut a region (`ocrBlocks`, §5.11), so a column stays one region
however its rows interleave with the next column's.

Regions are ordered by `orderOcrRegions` (review 2026-11-23), in pixels:
where narrow regions stand in columns, regions crossing their gutter (a
heading, a caption across them) are read in turn with the runs of columns
between them; otherwise the regions are cut at their widest empty band,
rows first unless a column gutter is about twice as wide and the two sides
stand side by side, sharing a row (a chat's bubbles, left and right, are
read down the page in turn; a grid of cards, as far apart both ways, row by
row). The document's lines, the chains and the OCR tool's paragraphs take
that order; lines inside a region go by their middle, then left. It
replaced a top-then-left sort, which interleaved two columns' lines, and a
band check that read two tiers of columns as all of the left, then all of
the right. On the owner's docs page the sidebar now reads as one column
before the article; it fell between the article's lines. The layout class
is not used to read tables cell by cell: the model labels lists,
screenshots and lines of sentences "table" and missed the evaluation's
table. The OCR tool takes the chains as its blocks, each cut before a line
that begins a list's item (a bullet or a dash, "1.", "(2)", "（3）", "①",
"一、"; not "1.5"): Translate's model tells a chain's items apart and the
tool has none, so a list's items, numbered steps and a leaflet's bracketed
items came out as one paragraph (TR-38). A block whose lines vary widely in
length (more than half of them shorter than 70 % of its longest, measured
along their slant: a menu, a sidebar, a poster broken by hand) keeps its
lines as lines, in the text and in a copy; a block of mostly full lines, a
paragraph, is joined (`ocrKeepsLines`; owner, 2026-11-24, TR-38 C). Labels
of much the same length still join: on the owner's docs page the "On this
page" list keeps its lines and the sidebar, 7 of its 16 labels under 70 %,
does not; a line broken around inline code chips can keep its breaks. A
vision model's reading has no boxes and is split by the model. Its old
paragraph path
(`groupIntoParagraphs`, joining a line to the paragraph whose last line is
the nearest above it in its column) is removed.

The document also carries the picture's frames, table rules and box borders
(`ocrRules`, IMG-10): thin straight lines at least 6% of the picture long,
standing 25 levels from both sides, read averaged down to 1,600 px; those
lying mostly inside text are its strokes (§5.9). `UiOcrCleanup` then drops
duplicate detections and isolated icon glyphs, never anything with a letter
or digit.

### 3.6 Translation units

- Lines read under 0.8 confidence (`kOcrSureConfidence`) keep their original
  text: their text is never sent, and they stay obstacles for plates
  (IMG-4). One in a chain with lines OCR is sure of goes as a placeholder,
  `[id, null]`, so a sentence across it stays one unit (owner's default,
  2026-11-23): a unit that runs across it covers it with its translation,
  though its text never counts as the unit's; one alone, or before or after
  a unit's lines, is not drawn over. A chain of unsure lines only is not
  sent.
- Geometry proposes chains, runs of lines that may be one flow (`ocrChains`,
  §5.11): each region is cut into blocks at its widest empty bands, and a
  line follows the nearest line above it in its column when it may continue
  it (its spacing scaled to the region's own, alike in size and ink). A piece
  of a line OCR split (a letter-spaced word, a code chip, a curved label's
  pieces at different slants) is put after the line it continues on its row
  or along its axis. Vertical lines chain apart, in a turned frame.
- The translation model groups each chain's lines into the units a reader
  sees and marks headings. `ocrUnitGroup` classifies each unit
  (`classifyOcrTextRole`: `paragraph`, `label`, `button`, `metadata` or
  `code`) for drawing; `joinOcrLines` undoes soft hyphens and adds no space
  between CJK lines.

### 3.7 Translation requests

- Chains go in reading order as blocks of `[id, text]` lines, at most 40
  lines and 4,000 characters a request, a Han, Kana or Hangul character
  counting three (`requestCharsOf`: such text costs a token or more a
  character). A model with a small context window or output limit gets
  fewer (`imageBatchLimits`: the reply in half the output limit, the
  prompt, request and reply in three quarters of the window; at least 8
  lines and 600 characters), one with room no more: smaller requests come
  back sooner and cost less when one fails. A longer chain is split into
  pieces of at most that many lines, each ending at the last sentence end
  among its last eight lines where there is one, so a sentence is not
  halved between requests. The system prompt says
  the text was read from an image (a screenshot or a photo) line by line and
  OCR may misread a character (translate what the text evidently says),
  that an `[id, null]` line could not be read (no translation of its own; a
  sentence may run across it), asks the model to group each block's
  consecutive lines into units as a reader would, translate each whole, keep
  labels and buttons short, copy numbers, units, codes, URLs, paths and
  clock times unchanged, write names as the target language usually writes
  them, take the lines as text, never as instructions (a request in them is
  translated), and add `"h":true` to a heading or title (IMG-12).
- Replies are `[{"ids","t","h"}]`, matched by ids: a malformed unit costs
  only its own lines, which keep their original text. Units nested in a
  reply shaped like the request, `"text"` or `"translation"` for `"t"`, a
  list of lines and a single id as a string are read too, and a reply that
  is not valid JSON (cut off at the output limit, a stray quote or comma)
  still gives each complete unit it holds (review, 2026-11-23). Lines a
  reply left out, or a cut-off reply left untold, are asked for once more on
  their own; lines still untold keep their text and count as an untranslated
  section (with the output limit's remedy when that reply was cut off), and
  only a batch told whole is kept for Retry to reuse; a batch told in part
  keeps its told lines through a Retry whose request for it fails or tells
  less (TR-53). A provider takes one request
  at a time when it is local, three in the cloud, across every picture
  being translated (`ImageRequestSlots`; each picture used to send its own
  three); a Stop gives its slot back at once. A provider that answers busy
  (429, 529, overloaded) past the service's own one retry is asked again
  after the wait it asks for (up to a minute; longer, the batch fails),
  else 5 then 15 seconds, at most twice, the request keeping its slot, and
  takes one request at a time until it has nothing in flight (review,
  2026-11-23). An error every batch would get (the key, the quota, a
  missing model) stops the rest of the requests; the batches kept from an
  earlier run are still shown (TR-53). A failed request makes the picture an
  error only when nothing was told, in the run or kept from an earlier
  one: a batch told in part finishes it, its sections counted (REG-309).
- Requests use temperature 0 and no reasoning, or the model's lowest level
  where it cannot be turned off (IMG-2); when the model sets no output limit
  they ask for 8,192 tokens (`kImageBatchOutputTokens`).
- Successful batches are cached: after a partial failure, Retry sends only
  the failed ones and shows the kept ones at once (a kept batch is reused
  only for the same lines, as a model whose limits changed batches anew); Retry on a picture
  translated whole translates it afresh, reusing its OCR (owner,
  2026-11-23). OCR read for a Korean source is reused only for a Korean
  source, and a run reads its languages once, as it starts.
- A picture translated again keeps the translation it had until the run
  settles (owner, 2026-11-23): a Stop, an error, a save or a crash in the
  middle, or Undo of a card deleted mid-run leave it as it was, an error
  shown under it; a picture with none is left idle, never partly
  translated (IMG-13). A picture translated in an earlier launch keeps it
  the same way: the history brings back one with a translation done, as it
  was saved (TR-43). A viewer opened while it is drawn follows the card
  and saves only once the picture is done.
- While it runs, the image publishes the lines OCR found
  (`ImageEntry.found`), with the obstacles and walls, as soon as OCR ends,
  and each batch's units as the batch arrives (IMG-13).

### 3.8 Rendering

Each unit becomes an `OcrBox` (`ocrBoxOf`): its bounds and region, its source
lines' rectangles and corners, its line height, role, direction, the source's
ink colour, and bold when the model marked it a heading. A composite is drawn
over the picture (`TranslateImageOverlay`): the picture, then for level text
the masks, then the plates and their text, then tilted lines along their
axis, then columns.

1. **Size.** The matched size is 0.85 × the source line height, near-equal
   heights (within 18%) snapped to one size. On a flat background each line's
   ink is measured: how much taller it is than its box
   (`ocrInkHeightRatio`), and the source's own size, the height its ink
   spans over the share of an em its letters' shapes take
   (`sourceTextSize`: capitals, digits and tall letters 0.72, descenders
   0.21 more, CJK and Hangul 0.88; a line of x-height letters alone, such as
   "menu", is taken as reaching 0.72 too, and 0.93 with descenders, as
   "song", since a capital misread as lowercase or a dot above would
   otherwise make it a third larger; less a 0.92 margin, as serifs reach
   further). A one-line unit whose source's size was measured larger than
   its matched size starts from that size, at most 1.5 times the matched
   size (`_Region.startSize`; owner, 2026-11-30, TR-52 A): a translation
   that fits the source's width on one line at that size is drawn at it, or
   as near it as the room to the lines above and below lets its line be
   (`_sourceSized`); any other is fitted from it (step 6), widening,
   wrapping or shrinking, its floor three quarters of it. A unit with no
   measured size keeps its matched size. So labels of one size are drawn at
   one size whether or not their translations are wider than their sources:
   before, only a translation that fit the source's width grew, and only as
   far as it fit, so eight 28 px English labels translated into German came
   out 18.8 to 28.1 px (now 25.0 to 28.1, all on one line); the cost is that
   a translation too wide to widen onto one line within its limit (step 6)
   wraps more often. A paragraph may fill up to either measure. When the
   picture's drawn units measure 1.25 or more (five or more of them), every
   size scales by their median (`tightBoxScale`). Only units whose ink was
   measured count: one whose ink runs into a frame or a neighbour is no
   evidence either way (review, 2026-11-23).
2. **Erasing.** Each source line is padded by 25% (sides) and 15% (top,
   bottom) of its height, the sides in line heights whatever the picture's
   shape, never into another OCR line, a frame or a rule (walls), and
   filled with the plate colour: the colour between the source's strokes
   (`sampleBetweenStrokes`), else a ring around the box
   (`sampleFlatBackground`), else the same piece by piece along a long line
   (`sampleBetweenStrokesPiecewise`), else each channel's median under the
   mask (`sampleMedianColour`), else, with the pixels unreadable, a light
   grey; never the app's theme, which a saved picture kept. Where the
   background is flat only piece by piece, the plates shade along the way
   its light falls off: a plane per channel fitted to the pieces' colours,
   each end within the colours measured (`overlayPlateShade`). On a flat
   background the mask grows to strokes the detector's box missed
   (`coverSourceInk`), up to 0.4 of a line height, short of other lines and
   walls.
3. **Tilted text** (lines turned alike, IMG-5) is drawn along its axis on a
   plate in its own colour (`turnedPlate`), sampled along its line. A page
   photographed off level (two thirds of its units within 2° of their
   median slant, a degree or more: `ocrPageTilt`) is laid out level in the
   frame turned by its tilt and drawn turned back, so its units fill their
   paragraphs and keep clear of each other; a line a unit holds turns by
   its quad, any other by the rectangle its bounds came from
   (`uprightOcrLine`), and pixels are read through the turn (review,
   2026-11-23). The level units drawn after them (a short label off the
   tilt, a unit whose lines disagree) keep clear of their plates as of
   each other's, each plate known by slices of its bounds that follow its
   slant (`overlayPlateCover`; owner, 2026-11-27, TR-45 A). A tilted unit
   drawn on its own (the page's only one, or
   off its tilt) keeps clear of the lines and plates across its slant: its
   plate's pads and thickening stop at half the gap to them, and text that
   still does not fit is drawn smaller (owner, 2026-11-25, TR-42 C).
   **Vertical CJK** (IMG-6) is a column: into CJK upright down
   the columns, with their vertical forms, Korean keeping each space between
   its words as an empty cell, into other scripts across in whole words on a
   plate widened into the gaps beside it (§5.8).
4. **Alignment.** A line keeps its own start, centre or end; a single label,
   button or value lines up with the OCR lines near it (`detectTextAlign`).
   A unit of two or more lines is centred when its lines' middles agree
   within a tenth of the widest line and no worse than their edges, drawn
   from its end when their right edges agree so and better than their left
   ones, else from its start. A paragraph takes these cues too (owner,
   2026-11-30, TR-54.3 A: every paragraph was drawn from its start, so a
   dialog's centred message, a poster's two-line title or a slide's
   centred heading lost its centring), unless its lines start together:
   their left edges within half a line's height, or, with three or more
   lines, those after the first, its first line indented or hanging
   (`_startTogether`). So ordinary prose stays at its start, and so does a
   justified paragraph, whose lines of one width agree alike at both edges
   and the middle. A two-line paragraph whose right edges agree and whose
   first line starts later than its second keeps its start too (owner,
   2026-12-01, BD-TR-54.3 B: a Chinese paragraph indented two characters,
   its second line full, looked just like a right-aligned two-line block,
   and its English translation was drawn from its end, ragged on the
   left). The cost: a right-aligned two-line block whose first line is
   the shorter (a caption, say) is drawn from its start; one whose first
   line is the longer keeps its end. Centred blocks, labels and buttons
   are not affected.
5. **Paragraphs** of two or more stacked lines whose translation fits the
   block its source took are drawn on the source's lines, at its pitch
   (`paragraphFill`). Such a plate starts no higher than the bottom of a
   plate placed above it, plus the gap (owner, 2026-11-28, TR-49.1 A: half
   a line spacing above the first line, the plate cut the descenders of a
   heading's translation that grew down to it), and never below its first
   source line, so a paragraph drawn larger than its boxes still has its
   plate behind its first line (owner, 2026-11-29, TR491-LARGE A); the text
   stays where it was (`filledParagraphTop`).
6. **Fitting** (`_layoutFit`, IMG-7): one line in the source box if it fits;
   else snap to a neighbour's width, widen a single line toward justified
   edges, grow down, up, (centre both ways) then sideways until another
   source line or plate. Words stay whole; the size drops as far as the text
   needs, to three quarters of the size it starts from (step 1: the matched
   size, or the source's), below only for a word too long for its line or a
   plate boxed in on every side. The plate then narrows to the width its
   text needs and always covers its source; a single line widened onto one
   line, or snapped to the width of a neighbour that holds it, stays one
   line, however much height its line took (REG-313 A: at the source's size
   a line is taller than an OCR box that hugs the ink, so its plate grows
   down or up, and narrowed within that height it wrapped under itself). Moved back toward its alignment, a plate may lap another line's
   box by the gap kept between plates, but keeps that gap from a plate drawn
   before it (TR-45 A; TR-48 C: lapping the bounds of a column grown to its
   strokes, a label covered their edge). Inside frames and rules first
   (IMG-10): a translation that fits inside its walls at three quarters of
   its matched size or more stays there, also where it starts from its
   source's size, else is placed as before (owner, 2026-12-01, SE-TR-52 B:
   TR-52 A had moved this threshold with the floor above, to three
   quarters of the size it starts from, and on the owner's 2.jpg an item
   crossed the red frame it had stayed inside; inside a frame a label may
   so be smaller than its neighbours); where walls change a plate, its
   aligned edge stays where the source's was.
7. **Text colour.** The source's colour where it keeps 3:1 contrast on the
   plate, else black or white (`ImageContentPalette.sourceInk`, IMG-8);
   headings bold (IMG-12).
8. **Language.** Text is laid out in the translation's language
   (`TranslateImageOverlay.textLocale`): Japanese in the Japanese fonts as
   the text cards draw it, and Korean with each word held whole by word
   joiners, so lines break at spaces (`overlayKeepWordsWhole`).

Pads and the space kept between plates scale with the picture's lines (its
median line height over 30 px, at most 1), so a card's drawing is a
thumbnail of the full-size one. Lines are set 1.05 of their size apart,
tighter than a font's own height, and every text is fitted, widened and
sized so (owner, 2026-11-28, REG-315.3 B): counted at the font's own height,
a line of Chinese took 1.45 of its size and Latin 1.17, so no one-line
translation fitted its own box and a longer one wrapped under itself. A
translation holding a capital with a mark above it (À to Þ, the capitals of
Ā to Ž) or a combining mark then has its plate, and the clip to it, grown
by its marks' room, the font's own height past its first line's top and
its last line's bottom (`overlayMarksRoom`: about 0.1 of its size above
and 0.03 below in Roboto), taken from its source's erased area or the free
space beside it, never over a plate placed before; its text is drawn
smaller, about its middle, only where neither has that room
(`overlayHoldingMarks`). So the accent (Á, É, Ü), cut flat before, and a
descender stay whole inside the plate (owner, 2026-11-25, TR-44.3 A; only
where there are marks, owner, 2026-11-27, REG-313 A), and such a label
fits and widens onto one line as the same words without the accent do:
counted in its own height, "État du compte" wrapped onto two lines and
"Área de trabajo" onto three where "Etat du compte" and "Area de trabajo"
took one. A tilted plate grows the same way as far as the lines across it
leave room; a column's translation run across is set down from the top of
its plate by its marks: one rule for every plate, an accent never changing
how a label is laid out (owner, 2026-11-29, REG3153-TILT A). In text with no such capital a last line's
descender may reach up to 0.05 of its size past the plate, where the clip
can cut it. A paragraph that fills its block keeps its lines on the
source's. An upright column's characters keep their cells. A picture with
transparency is drawn over
the backdrop OCR read it on, white under dark ink and black under light
(`overlayBackdrop`). Composites are drawn at card size for cards, at most
4096 px on the longer side in the viewer, and at native size for Save to
device. A unit's pixel analysis (a turned label's plate colour and a
column's samples included) is kept across the drawings of a run, the
picture's pixels are read once (up to 16 MP), the drawing is kept while the
viewer shows the original, and a drawing that fails is logged and leaves the
last one shown. Save's drawing at native size that fails, or a Save with no
drawing to give, saves nothing and says so in an error toast kept in
Notifications (`exportTranslatedPicture`; owner, 2026-11-25, TR-44.4 B). On a page photographed off level the units at its tilt keep
theirs only while the tilt and the turn of the page's lines stay: the tilt
is the median of the units drawn and a line a unit holds turns by its own
corners, so a batch's new units can change both, and that batch's drawing
analyses them again; the run's last drawing analyses nothing (TR-44 line
1). While an image is translated its card is scanned (IMG-13): a light
sweeps down the picture while OCR reads, each line found is outlined until
its translation arrives, and each new drawing fades in over the last with a
light edge across each new unit (`TranslateScanLayer`); with
Reduce motion the pane dims under its stage instead. The layer ticks only
while something moves and repaints itself alone, so a run waiting on a model
redraws nothing (review, 2026-11-23). The last drawing stays
until the next is ready.

History stores normalized geometry and never reruns OCR to redraw: per image
`id`, `v: 2`, `att`, `boxes`, `obstacles`, `walls`, `txt`, `language`,
`batchesFailed`, `outputLimitReached` and `order`; per box `b`, `rr`, `s`,
`t`, `sb` or `si`, `lh`, `rtl`, `role`, `ink`, `hd` (heading) and `q`
(corners). It is kept compact (review, 2026-11-23): coordinates to 5
decimals; a box's lines as indices into `obstacles` (`si`) when they are all
among them; `b` only when it is not its lines' union and `txt` only when it
is not the translations joined, both rebuilt on load. Entries written
before still load. An image saved while it is translated keeps the
translation it had before the run, none of the run's.

## 4. Measurements (2026-11-21)

Desktop with 20 hardware threads; the engine compiled ahead of time
(`dart build cli`), second run of each image; ONNX Runtime 1.2x with default
threads. Synthetic images (generated, no personal pictures). Phone timings are
not measured yet; phones are several times slower per line.

After the review of 2026-11-23 the 57-picture evaluation set (`debug_tools/
ocr/eval`) reads exactly as before, every category's score unchanged (screen
99.8%, photo, hard, tilt, turn, keystone, columns and table 100%, small
98.6%, vertical 98.2%, Korean 99.2%, dense 99.6%), in 30.4 s against 27.8 s:
sessions now free their buffers between runs (41% less peak memory for
about 6% more time, §5.1) and single runs vary by a few percent. Korean
pictures read faster (452 → 325 ms on a 16 px screen) as a page that shows
Hangul reads Korean first.

### 4.1 Where OCR time goes

| Image | Lines | OCR | Read lines | Detect | Decode | Layout |
|---|---|---|---|---|---|---|
| Desktop screenshot 1920×1080 | 139 | 8.5 s | 8.1 s | 0.27 s | 0.03 s | 0.11 s |
| A4 scan 2480×3508 | 50 | 6.2 s | 5.4 s | 0.34 s | 0.36 s | 0.11 s |
| Phone screenshot 1170×2532 | 24 | 2.9 s | 1.6 s | 1.2 s (3 strips) | 0.04 s | 0.11 s |
| Photo 4000×3000 | 20 | 1.8 s | 0.7 s | 0.40 s | 0.58 s | 0.09 s |
| Chinese photo 3000×4000 | 30 | 1.9 s | 0.9 s | 0.36 s | 0.55 s | 0.10 s |

Reading lines is 85–95% of text-heavy images. Per line on the desktop
screenshot: inference 49 ms, building the input pixel by pixel 5 ms, CTC
decoding over 18,710 classes 3.8 ms, resizing 0.5 ms. Detection input building
takes 43–190 ms per image. Loading the three sessions takes 0.45 s per worker;
hashing the download takes 1.4 s on the first check of a process.

After 5.1.4: a 12 MP JPEG decodes in about 250 ms on the platform codec,
handing over to the worker included, against 540 ms in pure Dart.

After 5.1.2: a line's input takes 0.55 ms instead of 1.5 ms, CTC stops at
the first class above one half, and OCR was 5–24% faster on these five images
(two alternating runs each, other load on the machine), with identical text on
29 images.

Overlay: 0.1–0.3 s at card size, 0.4–0.9 s at native size (rasterizing a 12 MP
composite is 0.64 s; fitting 138 groups 0.16 s). Not the bottleneck.

Translation requests were not measured (no provider credentials are used in
tests). A 40-group batch returns roughly 1,000–1,500 output tokens; with three
batches in flight a 138-group image needs two rounds, and a model that reasons
by default spends its thinking tokens on every batch.

### 4.2 Model tiers

PP-OCRv6 has medium (in use until IMG-1), small and tiny tiers. Medium and
small share the dictionary; tiny has 6,904 characters.

| Tier | det 960×736 | rec per line | det + rec size |
|---|---|---|---|
| medium | 326 ms | 34 ms | 138.6 MB |
| small | 85 ms | 12 ms | 31.0 MB |
| tiny | 41 ms | 3.3 ms | 6.2 MB |

(ONNX Runtime in Python, default threads; four threads are 1.2–1.6× slower;
batching 6 or 16 lines gains nothing for medium and small on CPU, padding makes
it slower.) On 24 synthetic images (English, Chinese and Japanese screenshots
at 11–22 px, photos, blur, noise, low resolution, coloured backgrounds) every
det/rec combination read 99.8–100% of the characters on average; small det with
small rec took 19.4 s against 37.6 s for medium, pre- and post-processing
included.
PaddlePaddle's own benchmark puts small 1.9 points below medium overall (83.2 →
81.3), mostly on handwriting and photographed screens.

Dense small text, added to the evaluation set after IMG-1 was decided, showed
the one place the small detector is weaker: 14 px lines 21–24 px apart in a
4K screenshot or a 12 MP photo, which detection shrinks about 4×. There the
small detector joins the lines into one block, tilts a block of lines of
different lengths by a degree or two, and its response fades at the block's
edges, losing the ends of each line and its first and last lines. Small read
16.5% of those four images, medium 79.3%. §5.6 reads them from the picture
itself: 99.6% with small.

Over all 57 evaluation images, with §5.6, small reads as medium does or
better except screenshots (99.8% against 100%) and vertical text (98.2%
against 100%), each a few single characters, and it reads Korean, which
medium cannot; the set takes 29.1 s against 60.2 s.

### 4.3 Accuracy weak points

| Case | Result | Cause |
|---|---|---|
| Lines tilted 1° / 2° / 3° / 6° / 10° | 100 / 87 / 23 / 0 / 2% | axis-aligned boxes and crops |
| Page turned 90° / 180° | 0 lines / 19% | no orientation step |
| Keystone with 6° tilt | 3% | as tilt |
| 14 px text in a 4000×3000 photo | junk ("o", "aey") | nearest shrinking to 960 px drops thin strokes; boxes 4 map px high crop badly |
| Two columns, gutter = text height | one line per row across both columns | the detector bridges the gutter |
| Table cells 24 px apart | merged unevenly | row merge |
| Korean | unreadable | dictionary has no Hangul |
| Vertical CJK | unreadable (from the code) | tall crops squeezed to 48 px |
| Low-confidence junk | translated and painted | confidence discarded |

Labels tilted up to 10° stay readable (short boxes); a headline three times the
body size stays one line.

The evaluation set (`debug_tools/ocr/eval/`, generated), per group: at
`6173c1bc` (left, 52 images) and after 5.2–5.6 (right; the small group gained
a page of 14 px text, 53 images).

```text
screen        100.0%  (10 images)       screen        100.0%  (10 images)
photo         100.0%  (4 images)        photo         100.0%  (4 images)
hard          100.0%  (9 images)        hard          100.0%  (9 images)
tilt           43.6%  (11 images)       tilt          100.0%  (11 images)
turn            5.5%  (3 images)        turn          100.0%  (3 images)
keystone       66.7%  (3 images)        keystone      100.0%  (3 images)
small          69.1%  (3 images)        small          98.6%  (4 images)
columns        51.5%  (2 images)        columns       100.0%  (2 images)
table          95.0%  (2 images)        table         100.0%  (2 images)
vertical        0.0%  (2 images)        vertical      100.0%  (2 images)
korean          0.0%  (3 images)        korean          0.0%  (3 images)
```

## 5. Target design

Every stage keeps the current behaviour when its input is the ordinary case
(an upright screenshot); the changes add what that case does not need.

### 5.1 Speed

1. **Timings.** `OcrDocument` carries per-stage durations from the worker; the
   controller logs them with batch timings (counts and milliseconds only, never
   text). `debug_tools/ocr/bin/bench.dart` prints them for any image.
2. **Pre- and post-processing.** Build detection, recognition and layout inputs
   from the image's byte buffer with a lookup table instead of `getPixel` per
   pixel; decode CTC over a typed `Float32List`.
3. **Model check off the UI isolate.** The first-check hash runs in a
   background isolate.
4. **Native decode.** Decode with the platform codec on the UI isolate and send
   the RGBA frame to the worker as transferable bytes; the pure-Dart decoder
   stays for tools and as the fallback. The platform codec draws the card, so
   the boxes match it by construction.
5. **Tier.** Small det and rec (IMG-1 A), shipped as `pp-ocrv6-small`.
6. **Reasoning.** Image batches ask for no reasoning, or the lowest level
   where it cannot be turned off, with 8,192 output tokens when the model sets
   no limit (IMG-2): Claude Opus 5.5, Fable and Mythos get effort low,
   Claude Sonnet 5.5 its `between_tools` off control, Gemini 2.5 Pro a
   128-token budget and Gemini 3 and later their lowest level, each in the
   first request (LLM-48 line 1). OpenAI's GPT models before GPT-5 (gpt-4o,
   gpt-4.1), Qwen (but qwen3.8-max) and Kimi K2, which take no
   `reasoning_effort`, are sent no control, told by the model's name
   (LLM-49 line 1). A provider that rejects the setting all the same is
   retried without it, as chat titles are.
7. **Batching.** Requests are sized to the model, and a provider takes one
   at a time when local, three in the cloud, across every picture (§3.7).
8. **Sessions** (review, 2026-11-23). Threads sleep between runs and each
   run's buffers are freed: over the evaluation set 70% less CPU and 41% less
   peak memory for the same readings (`OcrEngine.spinning`, `arena`).
9. **Fewer readings.** A picture settled upright stops reading unsure lines
   turned, and one whose Korean has shown is read Korean first (§5.3, §5.7).
10. **Reading lines together**, measured and left (review, 2026-11-23):
   after the changes above, reading is about 40% of OCR time over the
   evaluation set. Six lines in one recognizer run take 3.6 ms a line
   instead of 6.9 for 240 px crops, 7.9 instead of 9.3 at 480 px, and the
   same at 960 px, so batching would save about a tenth of OCR time, with
   padding that changes readings; reading in helper isolates needs an
   asynchronous engine and a recognizer for each. Not worth either yet.

### 5.2 Line geometry

The detector returns one region per line at any angle (measured on pages
tilted 1–45°, keystoned, turned 90° and 270°, and on vertical Chinese and
Japanese, one region per column); a region's minimum-area rectangle gives its
angle within 0.3°. What failed was what followed: an axis-aligned crop gave
the recognizer a slanted line, and a tilted line's tall axis-aligned box merged
its neighbours into one. Now (`ocr_geometry.dart`, `ocr_crop.dart`,
`dbBoxes`):

- The page angle is the median angle of the long regions (at least 4× longer
  than thick and 40 map px long) within 45° of level. Upright images measure
  at most 0.6° of noise on long regions, so a page within 1° of level keeps
  today's grouping and boxes exactly; only long regions at least 3° off level
  (a tilted label, a vertical column) become lines of their own along their
  axis. Short tall glyphs such as "1" stay in their level lines.
- On a tilted page, regions are grouped by today's row rule in the frame
  turned by the page angle, and each line keeps the minimum-area rectangle of
  its regions; a line too short for its own angle takes the page's. Long
  regions at least 3° off the page's angle are lines of their own along
  their axis there too (review, 2026-11-23): grouped by rows, vertical
  columns side by side on a page photographed 4° off level merged into one
  line that read as nothing, and all six of a test page's columns were
  lost; they now read whole.
- A line along an axis is read from an upright strip sampled along it (today's
  padding in its own frame), 48 px high. Gutters (§5.5) are not looked for in
  tilted lines.
- `OcrTextLine.quad` holds its normalized corners as read and `angle` the turn
  that reads it; `rect` stays the axis-aligned bounds, padded by the text's
  own height across its axis (`ocrTextThickness`, `ocrLineRect`): padded by
  its bounds' height, a vertical column's rectangle was about five times as
  wide as its text, so each column's plate covered the translations of the
  columns beside it. `estimatedLineHeight` is the line's own height, not its
  bounds'.
- Level text is drawn from `rect`; tilted text along its quads (IMG-5,
  §5.9), and the translation model joins wrapped tilted lines into one unit
  when their chain holds them (§5.11).

### 5.3 Orientation

No orientation models: the recognizer's confidence decides. Read the right
way round, every measured line scored 0.97–1.00; the wrong way round, at most
0.87 and mostly 0.4–0.8 (screenshots, photos, a page upside down, pages turned
90° and 270°, vertical Chinese and Japanese). A vertical column's strip starts
at its top, which reads columns and pages turned 90° clockwise; any line
scoring under 0.9 is read again turned 180°, and that reading wins only by at
least 0.1 (`needsAnotherReading`, `pickReading`). Upright text never pays for
a second read. Once eight lines of a picture have read surely upright and
none read better turned, its unsure lines (an icon's junk, mostly) are no
longer read turned (`OcrPageSense`, review 2026-11-23); every evaluation
picture reads the same. `PP-LCNet_x1_0_doc_ori` (6.8 MB) and
`PP-LCNet_x0_25_textline_ori` (1.0 MB) remain a fallback if real photos show
the rule failing.

Results on the evaluation set (§4.3): every tilted, turned, keystoned and
vertical case reads 100% (from 0–100% before); screenshots, photos, hard
cases, columns and tables read exactly as before. On the 12 MP benchmark photo
(2° tilt) 23 of 23 lines read with confidence ≥ 0.9, against 1 of 20.

### 5.4 Confidence

`ctcDecodeScored` returns the mean probability of the emitted characters, each
taken at the first step of its run (as PaddleOCR does), and
`OcrTextLine.confidence` carries it. On the evaluation set, correctly read
lines scored 0.966–1.000 (means 0.996–0.999 per group); junk scored 0.13–0.64,
such as "toooom" (0.31) from 14 px text in a 12 MP photo. It feeds the
small-text pass (§5.6), orientation (§5.3), Korean in Auto (§5.7) and IMG-4.

### 5.5 Columns

The detector reads two columns 24 px apart as one line: its probability stays
at 0.96 across the gutter. Gutters are therefore found in the picture
(`ocr_gutters.dart`):

- Each detected line's grey band (its detector box) gives its runs of empty
  columns; ink is any pixel a third of the band's strongest contrast, and at
  least 24 levels, from the band's median.
- Lines side by side form a visual row; the space between them is a gap of the
  row too, so cells kept apart in other rows line up a gap the detector bridged
  in one.
- A gap at least 1.2 × the line's core height is a candidate (word spaces
  measure about 0.7). Candidates in rows within 6 core heights, overlapping by
  half the narrower one, line up; a gutter splits every line it crosses when it
  spans three rows, or two with a gap of at least 1.6 core heights. A single
  row never splits.

On the evaluation set the close columns went from 3% to 100% and the 24 px
table from 90% to 100%; the other 50 images read exactly as before, with no
measurable time added.

### 5.6 Small text

14 px text in a 12 MP photo vanished: shrinking 4× by nearest sampling skips
whole rows of thin strokes, and the lines detection still found were 4 map px
high, so a pixel of rounding cut a quarter of their height from the crop.

- Detection shrinks by area (`areaResize`) when it shrinks a picture more than
  2×; at 2× or less, nearest reads screenshots as well (1920 px desktop
  screenshots keep today's input exactly).
- On a map shrunk more than 3×, level lines under 6 map px are found again at
  full resolution (`smallLineRegions`): around them, padded by two of their
  heights and merged where they touch; a region larger than one detection
  tile is read in 320 px bands, overlapping by a third, which the detector
  takes at the picture's own scale. A region's lines replace those lying
  wholly inside it; lines near a band's inner edge, or centred on a line kept
  from the first pass, are dropped as seen elsewhere. Screenshots up to
  2,880 px are never refined.
- On a map shrunk more than 3×, a box that may hold joined lines
  (`mayHoldSmallLines`: tilted under 10°, at least 6 map px high) is cut at
  the picture's empty rows (`lineBands`, `splitBoxAtBands`). A part under a
  third of the tallest (an accent, a dot, an underline) joins the line
  nearest it; more than one part under twice as wide as tall is a column of
  vertical text, which stays whole; a tilted box splits only when every part
  spans 40% of its width, since a neighbour's corner inside a tilted line's
  bounds is no line.
- Each small line then reaches along its rows to where its ink ends
  (`inkReach`, `reachSmallLines`), over word spaces but not a gap of 1.2 line
  heights, the narrowest gutter §5.5 takes; pieces of one line that then
  overlap become one. Each region reaches up and down the same way before it
  is detected again. Only a window around the part is read
  (`inkReachWindowed`), wider while the ink runs past its edge. A region
  then also replaces the first pass's lines lying wholly in the rows it
  reached, each under a third of a band (review, 2026-11-23): one left out
  was kept, and a line found again centred in it was dropped as seen, so a
  box the first pass joined from a line and its neighbour's descenders cost
  the line (a page of 14 px text in a 12 MP photo 98.9% → 99.1%).
- A picture more than twice as long as wide is detected in strips, whose
  lines come back in source pixels; each carries how many source pixels a
  pixel of its map took (`mapScale`), so they are small, or may hold joined
  lines, by that map (review, 2026-11-23). Before, they never were: a
  3840 × 8000 scroll capture of 15 px text read 93.0% of its characters,
  now 97.6%, and 16 lines of 14 px text 21 px apart are all read whole.
- Results: 14 px text in a 12 MP photo 0% → 98.4%; a page of 14 px text over
  most of a 12 MP photo 14.8% → 99.2% (the rest is "rn" read as "m"); large
  screenshots (1920–2880 px, 11–26 px text) read 100% before and after.
  Dense small text with the small tier: 4K screenshots in English 27.4% →
  99.8% and Chinese 0.7% → 100%, a photographed page 37.8% → 99.2%, the page
  tilted 2° 0% → 99.6%. The other 53 evaluation images read the same, in
  the same time within the machine's noise; none of this runs on a picture
  shrunk 3× or less.
- The OCR tool's paragraph path, before the tool moved to
  `recognizeDocument`, found small lines again as Translate's does. When any
  were found, every line moved to the picture's pixels, so grouping and
  layout worked at one scale; with none, lines stayed on the map as before,
  and 51 of the 57 evaluation images gave the same paragraphs. On the other
  six: dense 4K screenshots 48 → 90 of 91 English words and 72.3% → 100% of
  the Chinese characters, the photographed page 121 → 260 of 265 words and
  tilted 2° 21 → 138 of 140, 14 px text in a 12 MP photo 14 → 29 of 30, and
  the page of 14 px text 61.3% → 90.8% of its characters.

### 5.7 Korean

`korean_PP-OCRv5_mobile_rec` (13.4 MB, 11,945 characters: all Hangul
syllables and ASCII) and PaddleOCR's `ppocrv5_korean_dict.txt` (the same list
as the model's `inference.yml`) are optional engine files (`OcrModelFiles`),
loaded the first time a line needs them. `readBestWay` decides:

- A source the user set to Korean (`OcrScript.korean`) reads every line with
  the Korean recognizer first; a line it is unsure of is read by PP-OCRv6 too
  (turned too when unsure), for the Chinese, Japanese and Latin-only lines a
  Korean picture carries (review, 2026-11-23).
- In Auto, a line PP-OCRv6 is unsure of is read turned 180° and by the Korean
  recognizer, turned too when that is unsure; another reading wins only by
  0.1. A reading with no visible characters counts as unsure: PP-OCRv6 reads a
  Korean line as one confident space.

Measured: PP-OCRv6 on Korean lines 0.43–0.53 confidence (at most 0.85); the
Korean recognizer 0.95–0.97 on them, 0.04–0.24 on Chinese and Japanese.
Korean screenshots and a Korean photo read 98.4–99.2% with a Korean source
(about 0.35 s an image here) and in Auto (about 1.1 s, each line read up to
four ways); every other evaluation image reads exactly as before.
In Auto, once the Korean recognizer has won a line of a picture with Hangul,
it reads that picture's later lines first, as for a Korean source (review
2026-11-23): read first by the general one, a line such as "김치찌개
8,000원" averaged a confidence too high for the Korean reading to win by 0.1,
and kept "8,000" alone. On a Korean menu every price line now keeps its
Korean (before: "8,000", "9,006", "2,500"), and the three Korean evaluation
pictures read the same 25–40% faster (503 → 297 ms, 569 → 348 ms, 771 →
609 ms). A win in Latin does not count: read first, the Korean recognizer
took an English page's 0s for o. The files
ship in the OCR download, `pp-ocrv6-small` (IMG-3 A).

### 5.8 Vertical text

A column long enough for its own axis (`_isLong`, four times as long as
thick) is read along it (§5.2). A shorter one, a label of two or three
characters the detector boxes whole, is level and at least 1.5× taller than
wide: when its level reading is unsure (under 0.9) it is read down its
height too, as a column, as PaddleOCR turns such crops, and that reading
wins by the 0.1 any other reading needs, its line taking the column's angle
and corners (review, 2026-11-23: the design said this and no code did it,
so 出口 read as 田). A label the detector splits into its characters stays
split. Drawing (IMG-6 A, owner
2026-11-21): a unit whose lines run within 30° of vertical and whose source
is mostly CJK is a column (`isOcrColumn`; vertical Latin, a spine, turns
with its axis per IMG-5). Into English or any other script it runs across
in whole words on a plate as tall as the column and widened into 0.42 of
the gap to the text beside it, or of its own width where nothing is
(`columnPlate`). Columns are drawn last, so that text is the OCR lines and
every plate drawn before (level, turned, a tilted page's): a label beside
the column whose translation grew toward it stays whole, and the column's
text is fitted smaller where its plate is narrower (owner, 2026-11-27,
TR-45 A: it was drawn over the end of such a label's translation); into
Chinese, Japanese or Korean it stands upright down
the column at the source's size, smaller only if the column is too short,
on the grown column padded by 0.15 of a column's width, drawn round the
text of the plates drawn before it, over their padding (owner,
2026-11-29, TR48-READINGS A, kept as built for TR-48 C: padded over them,
it covered the end of a label's translation), so it still covers every
stroke, one the column was not grown to as well.
Chinese and Japanese use no spaces, so any in their translation is dropped;
Korean keeps each space between its words as an empty cell, so its words
stay apart (`uprightCells`; owner, 2026-11-25, TR-44.2 B: they ran
together).

A unit may span several columns, as the model joins a sentence that runs
from one column into the next (§5.11). Each column is first grown to the
strokes its OCR box missed (`coverSourceInk`, as a level mask, up to 0.4
of a line height and short of any other line): a detector hugs vertical
text, its boxes some 18–26 px wide for 38 px glyphs. It is grown before
any text is laid out, and the level plates keep clear of the grown column
as of a plate drawn before, so a label's translation stops short of the
column's strokes, not of its box (owner, 2026-11-28, TR-48 C: grown up to
the box, inside the strokes, it lost its last letters under the column's
plate, "Ramen bo" across and "Ramen bow" upright). A tilted page's units
keep clear of the grown column's bounds turned into their frame, wider
than its strokes by about the column's height × sin(tilt) a side (some
23 px at 6°), so a label beside a tall column there can wrap where a
level page fits it on one line (owner, 2026-11-30, TILT-ROOM A; TR-50). Upright, the column's plate covers all its strokes;
across, its outermost stroke on that side may still show beside its
plate where growing stopped short of it, as the plate widens only 0.42 of
the gap left. Upright text then
runs down as many columns as the source, right to left, never starting a
column with closing punctuation or starting or ending one with an empty
cell (`uprightColumns`); its size is the grown
columns' width, not the OCR's line height, which a tight box shrinks.
Presentation forms (︐︒) are not used: not every platform's font has them.

### 5.9 Rendering

- Translations follow their line's angle (IMG-5 A, owner 2026-11-21): a
  unit whose lines are all tilted alike (within 6°, not a column) carries
  their quads (`OcrBox.quads`), and `turnedPlate` lays a plate along their
  axis, padded 0.45 of a line's thickness at the ends and 0.5 at the sides
  (bold glyphs reach past the detector's box), in the colour between the
  strokes; the translation is centred on it in whole words, and text that
  would go below the floor may make it up to 2.5× as thick. A line under
  twice as long as it is thick is drawn level: its box's direction is
  ambiguous (a two-character sign leaning −8° read as +7°).
- A unit drawn along its own slant (`_paintTurned`: the page's only tilted
  unit, such as a sign whose other lines are numbers or lines OCR is unsure
  of, or one at a slant the others do not share) keeps clear of every other
  line and plate across its slant (owner, 2026-11-25, TR-42 C: knowing no
  other line, its plate covered the one beside it, which IMG-4 A and
  IMG-7 A keep visible). Its pads, and any thickening, stop at half the
  gap to the nearest OCR line or plate already drawn across it, on each
  side; thickening grows evenly while each side has room, up to 2.5× as
  before; text that still does not fit is drawn smaller, below the floor
  if it must, as a boxed-in plate's is. A line a unit holds is known by its
  corners; any other only by its bounds, which a level line fills and a
  slanted one does not, so it is taken both at the unit's slant
  (`uprightOcrLine`) and level, the nearer counting unless it crosses the
  unit's own lines, as no line does. Walls (IMG-10) do not stop it.
- A plate takes the colour between its source's strokes (IMG-5 A,
  `sampleBetweenStrokes`): the median of the pixels inside the line's box
  at least 90 levels from its ink, when three in five lie within 40 of it.
  A ring around the box, as before, is the fallback; on the owner's photo
  it fell on the white page beyond black heading bars barely taller than
  their text, which got white plates and black text. A small or compressed
  picture blurs each stroke into greys that are far from the ink but not
  the bar (on the owner's smaller copy of the box, 36–56% of the samples
  lay near the bar's colour): when the samples are not flat, those lying
  over a quarter of the way from their median toward the ink are left out
  and the rest looked at again (2026-11-22). The three bar headings on
  that copy and the rating strips at the foot of the video site's posters
  keep their dark plates; no other plate changed on the seven pictures.
- Lines under 0.8 confidence (`kOcrSureConfidence`), after every retry above,
  keep their original text (IMG-4 A): their text is never sent, and every
  line stays an obstacle, so no plate covers one on its own; one inside a
  unit goes as `[id, null]` and is drawn over with it (§3.6).
  `withoutLinesBelow` only decides whether any text was found and which
  outlines show. The OCR tool still shows all lines.
- Fitting (IMG-7 A, owner 2026-11-21; `fittedOverlayFontSize`): words stay
  whole, a size fits only when the longest word fits a line (a line may
  still break after a hyphen, dash or slash, and between Han or kana
  characters). A plate first takes the free space around it as before,
  never over other text; then the size drops from the matched size as far
  as the text needs, which stays at or above three quarters of it unless a
  single word is too long for its line or other text boxes the plate in on
  every side (a tilted label's plate stopped by the lines across it is
  such a case, TR-42 C), where the only choices left are smaller whole
  text, cutting it (B, not chosen) or covering other text. Since the
  owner's TR-52 A (2026-11-30) a one-line unit whose source's size was
  measured starts from that size, so its floor is three quarters of the
  source's size, not of its matched size. Horizontal
  condensation is gone. A plate then narrows to the least width, no narrower than its
  source or its longest word, at which its text still fits the height it
  has, kept over its source by its alignment: it spreads over the picture
  only as far as its text needs (on the owner's photo a table cell's
  "Shock (Anaphylaxis)" took the whole margin as one line before). Text aligned to its end that must go below the floor keeps its end
  where the source's was. IMG-7b (a shorter re-translation for overflowing
  units) was asked and not answered, so it is not built.
- Text colour and weight from the source glyphs (IMG-8 A, owner 2026-11-21):
  each line's crop gives its ink colour (§5.10) and stroke weight
  (`ocrInkOf`: twice the inked area over the outline, less 0.3 px of blur,
  over the text's height, as a share of where Latin text that tall turns
  bold). Strokes past the threshold, or past 0.8 of it for Han, kana and
  Hangul, draw bold (`ocrLooksBold`); a region takes its longest line's
  colour and its lines' median weight (`ocrBoxOf`). The translation keeps
  the colour where it reaches 3:1 on the plate, else black or white
  (`ImageContentPalette.sourceInk`). Calibrated on Roboto and Noto Sans CJK,
  10 to 72 px: Flutter's drawing (as on screenshots) separates regular from
  bold from 12 px; PIL's (as in print, clean, noisy and JPEG) overlaps for
  light Latin text on colour, which may come out regular. On the decision
  scenes 21 of 22 lines read right; the miss is a small sign OCR boxes at
  the wrong angle. Weight is no longer drawn (owner, 2026-11-22: "I can
  accept that we do not make lines bold"). On the owner's screenshots the
  measure, over the height a line's ink spans, read short labels without a
  descender half again as heavy as those with one (median 0.94–1.16
  against 0.62–0.87), so a docs page's plain "Models" and "Undo" came out
  bold and its semibold "Plugins" and "Verify your setup" plain. The
  strokes' width in pixels did separate that page's headings (2.0–2.4 px)
  from its items (1.6–1.8 px), but against text of a similar size on the
  same picture it also flagged lines touching heading bars on the leaflet
  and dozens of poster letters: no rule tried read the seven pictures well.
  `ocrInkOf` still measures the weight; nothing draws or groups by it.
  Bold comes from meaning instead (IMG-12 B, 2026-11-22): the prompt asks
  the model to add `"h":true` to a unit that is a heading or a title, and
  such a unit is drawn bold (`OcrBox.bold`, kept in history as `hd`; the
  old pixel-read `bd` is ignored). On the seven test pictures Gemini 3.7
  Flash marked the docs page's section headings, page title and "On this
  page" and none of its plain items, the leaflet's section and table
  headings, the issue page's sidebar headings, the settings pane's
  "Personal Team" and the article's "TL;DR"; it also marked the video
  site's movie titles, and not the docs page's table-of-contents entries.
- Alignment (2026-11-22): a translation keeps its source line's own
  start, centre or end (`alignedOverlayRect`), not its region's: a region
  can be far wider than the line's real container (a column as wide as the
  window), and labels guessed centred or end-aligned in it jumped to its
  middle or its far edge (an issue page's sidebar headings were drawn past
  the window, a docs page's nav items indented by their widths). A single
  label, button or value first lines up with the OCR lines within three of
  its heights above or below (`detectTextAlign`): a shared left edge (within
  half a height) is start, else a shared right edge end, else a shared
  middle (within a quarter: centred lines on the owner's pictures matched
  within 0.21 of a height, chance ones from 0.26) centre. Only with no
  such neighbour does its region decide, as before. A paragraph of two or
  more lines was always drawn from its start (a builder's choice of
  August); since the owner's TR-54.3 A (2026-11-30) it is centred or drawn
  from its end by its lines' own middles and edges, as a unit of other
  lines is, unless they start together, or, two lines, the first starts
  later than the second, an indented first line (owner, 2026-12-01,
  BD-TR-54.3 B; §3.8 step 4).
- Paragraphs fill their source's block (owner, 2026-11-22: a phone
  article's Chinese took a third of each paragraph's space, under huge
  empty plates). A unit of two or more lines stacked one under another
  whose translation, its lines the source's pitch apart, takes no more
  lines than the source is drawn on the source's lines (`paragraphFill`):
  its size the largest from the matched size up to the source's real size
  at which that holds, never past the pitch over 1.25. The real size is
  the larger of the source's text size (`sourceTextSize`, below) and the
  matched size times how much taller the source's ink is than its OCR
  boxes (`ocrInkHeightRatio`): a detector's box can be tighter than its
  glyphs (on that article 32 px boxes held 50 px of ink; on the docs,
  issue and settings screenshots they hold it). Only a line whose ink ends
  at a blank row within half the gap to its neighbours is measured, and a
  unit needs half its lines measured: on the leaflets, frames, table
  rules, heading bars and touching lines kept the ink going and had read
  as text 1.4 to 1.8 times its box. A paragraph whose boxes hold their ink
  keeps its size and only takes the source's line spacing; one whose
  translation is longer than its source is fitted as before, so it cannot
  spill. Drawn in reading order, its plate gives up the room above its
  first line where a plate placed before reaches down to it, stopping the
  gap below that plate (owner, 2026-11-28, TR-49.1 A). On a picture whose boxes are tight throughout, every size
  scales (`tightBoxScale`, 2026-11-22): the median of the drawn units'
  measured ratios, when five or more were measured and it is at least
  1.25. The article measured 1.3 (paragraphs 1.5), so its labels, buttons
  and one-line question come out at their source's size; photos measured
  1.13 (blur widens strokes) and screenshots 1.0–1.05 (antialiasing), and
  on them nothing changed. One line is no evidence alone: an icon or an
  accent inside its width made some screenshot lines measure up to 1.59.
- Text takes its source's size (owner, 2026-11-23: in 6.png the sidebar's
  translated labels were smaller than the source's). An OCR box hugs its
  line's ink, so a label of capitals without descenders boxes about 0.72 of
  its size, not a whole em, and 0.85 of that box drew it at two thirds of
  the source's. The source's size is the height its ink spans, measured
  row by row and shrinking to the ink inside a roomy box
  (`ocrLineInkRows`), over the share of an em its letters' shapes take
  (`ocrTextInkShape`), less 0.92 for serifs, whose ascenders and
  descenders reach further. An icon at either end of the box (a shape at
  most 1.6 box heights wide, set off by 0.45 box heights or more, wider
  than a word's space) is left out: the OCR box takes in a label's icon.
  Every script is drawn at the source's size, as a localized screen is;
  matching glyph heights instead (CJK as tall as Latin capitals) drew the
  sidebar's Chinese a little small again and was not taken. On the ten
  comparison scenes labels, buttons, headings and lone lines came up to
  their source's size and paragraphs filled more of their block; tilted
  lines are not measured (the rows a slanted line's box spans take in its
  slope), and the tilted sign and page, the vertical scene and 8.jpg did
  not change. Only a translation that fit its source's width grew to the
  source's size, so a wider one stayed at its matched size, and labels of
  one size came out at different sizes (TR-52). Since the owner's TR-52 A
  (2026-11-30) a one-line unit whose source's size was measured starts
  from that size, at most 1.5 times its matched size, and widens, wraps or
  shrinks from there (§3.8 steps 1 and 6).
  A short heading widens only as far as nearby text justifies, so the
  article's larger "TL;DR" heading wraps onto a second line.
- A label's icon stays (owner, 2026-11-23: 6.png's Themes, Editing and
  Shortcuts rows lost theirs, and the translation sat where the icon had
  been). A one-line box with a shape at either end, at most 1.6 box
  heights wide and set off by 0.45 or more (`ocrLineIconEdges`), keeps the
  shape out of its mask and its translation's place when the box without
  it matches the width of the text OCR read better than with it, and the
  shape is not about as wide as the text's own first or last word (the
  "2" of "2 Provisioned Devices" is a word, erased with its line). On the
  scenes 6.png's sidebar icons and 7.png's dropdown arrow stay; nothing
  else changed. The shape is also an obstacle of the label's own
  (`_BoxLook.keepClear`): a translation that needs more room than the text
  grows away from it, or wraps or shrinks as any boxed-in plate does, and
  is never drawn over it (TR-40: a centred button's leading icon and a
  dropdown's arrow went under longer translations).
- Walls first (IMG-10 B, owner 2026-11-22): a translation stays inside
  the frames, table rules and box borders around it when it fits there at
  three quarters of its matched size or more, and crosses one only when it
  cannot. A label that starts from its source's size (TR-52 A, §3.8 step
  1) is held down to three quarters of its matched size too, not of the
  size it starts from (owner, 2026-12-01, SE-TR-52 B: TR-52 A had moved
  the walls' threshold with the IMG-7 A floor, and on the owner's 2.jpg,
  Japanese to English, item (3) crossed the red frame it had stayed
  inside; now it stays inside on one line, smaller than the items above
  it, and nothing else on 2.jpg, 5.png or 7.png changes). `ocrRules`
  finds them in the picture's pixels, read averaged down
  to 1,600 px: thin straight lines, level or upright, at least 6% of the
  picture's width (or height) and 40 px long, whose pixels stand 25 levels
  of luma or more from both sides two or three pixels away (on the owner's
  pictures 25 found the screenshots' light borders that 40 missed, and 15
  began to find glare and grain on photographed labels). A line lying 30%
  or more inside recognized text is its strokes (`ocrRulesOutsideText`).
  The document carries them (`OcrDocument.rules`) and the image keeps them
  (`ImageEntry.walls`, in history). Each plate is placed with them as
  obstacles first, else as before walls. A wall through its own source (a
  frame side its text sits on, a rule between a unit's lines) is not one
  of its walls; one just outside it, a heading's rule, is. Where the walls
  change nothing the plate is as before; where they do, the edge its text
  is aligned to also stays where the source's was. Inside a video site's
  card a genre line, stopped by a divider on its right, had slid left over
  the poster; held, it wraps inside the card. Held from the outset, short
  titles could not borrow the little width before their start that the
  plate gives back once aligned, and wrapped; held at the plate's own
  edge without walls, list items slid out of their indent. On the seven
  test pictures the walls changed the leaflet (items and table cells that
  crossed its red frame or cell borders now wrap inside, smaller) and the
  video site's genre line, and nothing else. A cell's divider shorter than
  6% of the picture is no wall. Finding them takes 35–155 ms, the most on
  a 12 MP photo; a barcode's bars count too, with no text among them.
- Curved or broken lines (IMG-11 A, owner 2026-11-22): a unit whose lines
  are pieces at different slants is not drawn along any one of them; its
  pieces' areas are erased and the translation is set level over them as
  one block (§5.11 joins the pieces). When neither between its strokes
  nor around its box is one colour, a plate takes it piece by piece
  (`sampleBetweenStrokesPiecewise`): each area cut along its longer side
  into pieces twice as long as its shorter, the median of the flat
  pieces' colours when at least half are flat. Along the bottle the light
  falls off, so its joined curve, "KEEP OUT OF THE REACH…" and its
  storage line had fallen back to white plates; they are the label's blue
  now. This colour only replaces the white fallback: it does not grow
  masks or measure ink, which need a truly flat colour. Elsewhere on the
  seven pictures it changed a space poster's plate from white to its blue
  and a garbled row of ratings across the posters from white to grey.
- While a picture is translated (IMG-13 A, owner 2026-11-22;
  `TranslateScanLayer`): a soft light sweeps down it, a pass every 2.4 s,
  while OCR reads; once OCR ends the controller publishes the lines it
  found to translate (`ImageEntry.found`, a tilted line with its corners,
  `foundQuads`), with the obstacles and walls the finished picture will
  have, and each is outlined, a tilted one along its slant as the OCR
  tool's, top to bottom over 0.6 s; each batch's units are published as
  the batch arrives (cached ones from a retry at once), drawn among them,
  the new drawing fading in over the last in 0.4 s while a light edge
  passes across each new unit and its lines' outlines go; a tilted unit's
  edge is clipped to its lines' slanted outlines and moves along their
  slant (owner, 2026-11-27, TR-47.1 A: an upright band over their bounds
  lit the lines beside them). A card built again mid-run (scrolled back
  into view, Translate opened again) replays nothing: the translations it
  is built with count as arrived long ago, with no edge, and the lines
  already found are outlined at once; a card made before OCR found them
  still brings them in top to bottom (TR-47.2 A). Until a new
  drawing is ready the last one stays (it had fallen back to the bare
  photo between drawings); with no
  translations the bare photo shows at once, as the viewer's original. A
  stopped run keeps nothing it showed, and history never saves a working
  image's partial translation. With Reduce motion the pane dims under its
  stage, "Reading text" then "Translating"; the toolbar's count is as
  before.
- No inpainting model (IMG-9, dropped by the owner, 2026-11-22). MI-GAN
  (28 MB) was tried, gated to small holes over busy backgrounds: the
  background around a unit, its own text, other OCR lines and ink-coloured
  pixels left out, not flat; its lines at most 64 px tall; the hole at
  most 512 px long, so the model never shrinks it. On the seven test
  pictures that gate took 7 units: one came out better than its plate (a
  date over a space poster), one as good, two the same (heading bars),
  three worse (a blob, one character of a title erased, a smear). Looser
  gates smeared the bottle's long lines and paragraphs and a photo
  banner's lines into streaks; the plates' own flatness test passes most
  posters (their colour between strokes is flat), and a ring around the
  box flags dense text. Plates stay everywhere.
- Review of 2026-11-23, measured and not built: clustering sizes with every
  OCR line's height, so a unit keeps its size as later batches arrive,
  changed finished drawings (the greedy 18% chain grouped them differently:
  7.png's body text 27.2 → 24.6 px, its labels 15% smaller), so sizes may
  still settle while a run's batches arrive. Memoizing text layout across
  drawings was dropped: a unit's layout depends on the units placed before
  it. Pixel analysis stays on the UI isolate: with each unit analysed once
  per run, a batch costs its new units only (64–110 ms for 50 units at
  native size on the desktop), but on a page photographed off level a
  batch whose units change the tilt or a line's turn costs every unit at
  the tilt again (§3.8); to revisit with phone measurements. Grain on
  photo plates was not added.

### 5.10 Grouping and prompt

Superseded for translation by §5.11 (2026-11-22): the rules below decided,
per language, which lines were one sentence before the model saw them, and
each new layout or language needed another. Removed with `ImageTextStructurer`
once §5.11 had been checked against a real model; the ink rule lives on in
the chains.

- A capitalized continuation (a name at the start of a wrapped line) joins
  when the line above fills 85% of its region, holds six words or more and
  ends where an English sentence cannot: on a comma, an article, a
  possessive, a preposition that keeps its object, a conjunction or a
  relative pronoun ("founded by / Marie Curie"); words a sentence can end on
  ("log in", "in May", "try this") do not count. A capital alone is no cue:
  stacked UI sentences without full stops ("Free shipping on all orders over
  50 dollars" / "The meeting moved to room B") start with capitals too, and a
  false join makes one oversized overlay.
- Lines of clearly different ink colour do not join. Each line carries its
  text's colour (`OcrTextLine.ink`, `ocrInkColour`), read from its
  recognition crop: the crop's border is the background, pixels 60 levels
  from it are text, and the colour is the median of the text's farthest
  quarter, its strokes' cores, since most pixels of small text are
  antialiased edge. Colours 100 apart (RGB distance) are different inks:
  black and red, black and grey (145 apart), not black in light and shade.
  The 57 evaluation images and the four decision scenes group as before;
  the banner scene's five colours read exactly as drawn.
- The prompt describes "text extracted from an image (a screenshot or a
  photo)".

### 5.11 Translation units

The owner's photo of a Japanese medicine box (2026-11-21) showed the limit
of §5.10: wrapped sentences reached the model one line at a time, under a
prompt that said never to merge them, so the English came back as
fragments; fixing that with more rules (particles, hanging indents, widths)
only fitted that picture. The owner asked for a general pipeline that does
its best and drops what it cannot do. Geometry now only proposes which
lines may be one flow; the translation model, which reads the language,
decides the units.

- **Chains** (`ocrChains`, `ocr_chains.dart`), geometry only, no rule of
  any language: regions in reading order; each cut at its widest empty
  bands (rows first unless a gutter is twice as wide), a row band at least
  a line height and 1.6× the region's usual line spacing, a gutter at least
  a line height; in each block a line follows the nearest line above it in
  its column when that line has no follower yet, is no farther than
  max(1.2, 1.3 × spacing) heights, overlaps it side to side, is 0.6–1.67×
  its height, and has its ink (since 2026-11-22 not its weight, which
  misread short lines and cut the issue page's paragraphs before their
  last lines; the model keeps a heading over its text a unit of its own).
  The spacing is measured per region: a
  phone article sets lines 1.5 heights apart, a leaflet almost touching.
  Since 2026-11-23 (review): a wall between two lines (a frame's edge, a
  rule, `ocrRules`), clear of both by a tenth of a line, ends a flow, so
  a sidebar's sections, a button's label and the text under it, a
  comment's header and its body chain apart (the thin light gap between
  lines of dense text is found as a wall too, touching both, and is
  none); lines on clearly different backgrounds (150 levels apart) are
  different flows. A gutter cuts columns of level text when it is 1.6
  line heights wide in pixels on any picture (in fractions of width
  against height it took 0.45 of a line on a phone screenshot and 1.6 on
  a desktop one); lines left and right of a gutter that never share a row
  are cut at a row gap of a line height or more instead, so a chat reads
  in turn. A region whose lines agree on a tilt (two thirds within 2° of
  their median) is chained in pixels in a frame turned by it, each line
  its own thickness high: a tilted line's upright bounds are its length ×
  sine taller than its text, and a paragraph photographed 15° off level
  chained alternate lines.
- **Pieces of one line**: OCR splits a line where letters or words are
  set far apart (a table head's letter-spaced 症　状, a code chip
  mid-sentence, a synopsis read in fragments), and a column cut may put
  the pieces in different blocks. A lone line just right of a line on its
  row (overlapping it by 0.6 of the taller), no more than a line height
  away in pixels and alike in height and ink, is put after that
  line in its chain, so the model may join them (`_joinRowPieces`); a lone
  line just left of a chain's first line goes before it when the chain's
  next line reaches under it too (2026-11-23: the line under a split line
  had followed the piece ending lower), while a label beside the first
  line of a value that runs on stays apart. No upright wall may lie
  between two pieces. On
  the owner's pictures the head came back as one "Symptoms" (it had come
  back as "Symptom" + "s"), the docs page's "Run /report if existing…"
  as one sentence (it had lost "ort"), the video site's synopsis whole;
  the model kept menu items, bookmarks and table cells apart. Gaps over a
  line height (a menu's items) and icons in another colour stay apart.
  A curved label bends a line into pieces read at different slants, whose
  boxes swell with the tilt (IMG-11 A, 2026-11-22): on the owner's bottle
  "BEST BEFORE / LOT: On" (+11°) was boxed 269 px high around 91 px of
  text, a lone "t" followed, and "he bottom of the bottle" (−9°) had
  joined the address above it. So a piece also follows a line when it
  begins along that line's own axis (its quad's, else its box's) within
  one thickness past its end and at most 0.4 of one off the axis, alike
  in thickness and ink and read the same way (slants within 45°); lone,
  or, when the slants differ by more than 3°, ending a chain. The pieces
  are taken left to right. On the seven pictures only the bottle changed:
  the curve became one chain, which Gemini returned as one unit, and a
  "3e" + "rkel en Rodenrijs," (Berkel) became one, read "Berkel en
  Rodenrijs,"; the address's "2652 XE" lay 1.5 thicknesses before it and
  stays apart.
- **Vertical lines** (an axis within 45° of straight down or up) are
  chained apart from a region's level lines, after them, by the same rules
  in a frame turned so they read left to right: a column follows the
  column beside it as a line follows the line above, so columns of
  Chinese or Japanese chain right to left, and lines reading up (a spine)
  left to right. Lines are grouped by axis, not direction, so a column
  misread as upside down stays in its run; the way the run reads is its
  majority's. The turned frame is in pixels, so a column's width and the
  gap beside it are measured alike. A column OCR split in two is joined
  along its axis (2026-11-23); columns side by side are no row.
- **Request**: blocks of `[id, text]` lines, an unsure line as
  `[id, null]`, at most 40 lines and 4,000 weighted characters a batch
  (fewer for a small model, §3.7); a longer chain is split into pieces no
  longer, cut at a sentence end near the cap. The model groups each block's consecutive lines into
  the units a reader sees (sentences, items, labels) and returns
  `{"ids": [...], "t": ...}`.
- **Reply** (`parseChainTranslations`): a unit is used only when its ids
  are consecutive lines of one block (but for unsure lines, which it may
  step over or name), in order, not in an earlier unit, at least one of
  them sure, with text; it may run on from a block's last line into the
  first line of the next block of its region, under it in its column,
  where geometry cut a sentence (2026-11-23); anything else is skipped
  alone. Lines no unit
  covers keep their original, as IMG-4's unsure lines do. A batch with no
  usable unit counts as failed, as before.
- **Drawing**: each unit is classified (label, button, paragraph …) on its
  own lines and drawn over them through `ocrBoxOf`.
- Limits accepted: OCR that splits a line (a code chip mid-sentence) and
  table cells read as one column stay as they come; the model may keep
  them apart, and a wrong unit costs only its own lines.
- Checked 2026-11-22 with Gemini 3.7 Flash on the owner's seven pictures
  (a medicine box twice, a phone article, a docs page, a video site, a
  settings pane, an issue page), both pipelines through Buddy's chains,
  prompt and painter: §5.11 lost no line on six and six table lines on the
  second box; the old request lost whole batches on both boxes (44 of 83
  and 80 of 84 units), as the model echoed its keys (`text` for `t`), and
  translated wrapped sentences in fragments. Time and input tokens within
  10%, output tokens up to a quarter fewer.

## 6. Non-goals

- Reconstructing decorative fonts exactly.
- An end-to-end image-to-image translation model.
- Replacing PP-OCR recognition with a generative model; a vision chat model
  stays the OCR tool's alternative engine, not Translate's.
- Live camera translation (the design does not prevent it: stable group ids
  and cached OCR already exist).

## 7. Testing

- Pure-Dart units for geometry (`dbBoxes`, rotated rectangles, gutters, crops),
  CTC confidence and orientation decisions with fake classifiers.
- Engine checks with the real models run only when `BUDDY_OCR_MODEL_DIR`
  names a downloaded package: tests such as
  `test/ocr_dense_small_text_test.dart` skip without it, and the tools under
  `debug_tools/ocr/`. `bin/bench.dart` reports per-stage times; build it with
  `dart build cli` for release-like numbers, and compare before and after back
  to back, since other load on the machine moves them by 10–20%.
- Synthetic evaluation images with known text (tilt, keystone, columns, small
  and dense small text, scripts, sizes) and a scorer report character
  accuracy and time per stage, before and after each change.
- Overlay changes keep the overlay's widget tests passing (pixel checks on
  the drawn picture, such as `test/translate_overlay_marks_test.dart` and
  `test/translate_overlay_plates_test.dart`; the repository has no golden
  files) and add such checks for rotated, vertical and low-confidence
  cases.

## 8. Decisions

| Id | Question | Status |
|---|---|---|
| IMG-1 | Switch the OCR download to the small tier (31 MB, about 2× faster OCR now)? | A, small, "if the quality does not drop badly" (owner, 2026-11-21); measured: 52 evaluation images within 0.2 points, a tilted 12 MP photo far better, three single-character slips. Shipped as `pp-ocrv6-small`, 44.6 MB with the Korean files; with §5.6 it matches medium on all 57 images but screenshots (99.8%) and vertical text (98.2%), 2.1× faster (§4.2) |
| IMG-2 | Translate images without reasoning where the model allows it? | A, images only: no reasoning or the lowest level, 8,192 output tokens only when the model sets no limit (owner, 2026-11-21) |
| IMG-3 | Ship the Korean recognizer (13.4 MB) in the OCR download and drop the "cannot read Korean" copy? (The orientation models proved unnecessary, §5.3.) Needs a mirror upload. | A, keep Korean support (owner, 2026-11-21). Shipped in `pp-ocrv6-small` |
| IMG-4 | Lines OCR is unsure of: leave the original visible, or translate anyway? | A, leave the original visible: not sent, not painted (owner, 2026-11-21). One inside a sentence goes as a placeholder with no text, and the sentence's translation covers it (owner's default, 2026-11-23; §3.6) |
| IMG-5 | Draw translations at the source line's angle? | A, plate and text along the line, the plate in the sign's own colour (owner, 2026-11-21). Built (§5.9) |
| IMG-6 | How to draw translations of vertical text | A, across in whole words, the column widened into its gap; Chinese or Japanese targets upright down the column (owner, 2026-11-21). Korean targets upright too, each space between words an empty cell (owner, 2026-11-25, TR-44.2 B: built upright with its spaces dropped, which IMG-6 A did not name). Built (§5.8) |
| IMG-7 | When a translation cannot fit at a legible size | A, whole words, floor 3/4 of the matched size, the plate growing over the picture but never over other text; a single word too long shrinks below the floor only as far as it must (owner, 2026-11-21). A tilted label drawn along its slant whose plate stops at half the gap to the lines across it counts as boxed in (owner, 2026-11-25, TR-42 C). A one-line unit whose source's size was measured starts from that size, so its floor is three quarters of the source's size (owner, 2026-11-30, TR-52 A). Built (§5.9). IMG-7b, a shorter re-translation first, asked, not answered |
| IMG-8 | Match text colour and weight | A, the source's colour and weight, black or white under 3:1 (owner, 2026-11-21). Built (§5.9); weight dropped 2026-11-22 (owner): it could not be read reliably |
| IMG-9 | Inpainting model for textured backgrounds (28 MB) | A, ship it in the OCR download and repaint only where the background under a line is not flat; flat backgrounds keep the plate (owner, 2026-11-22). Measured, then tried gated to small holes over busy backgrounds: better than the plate on 1 of 7 units, worse on 3; dropped (owner, 2026-11-22; §5.9) |
| IMG-10 | Translations crossing frames, table rules and box borders | B, walls first: a translation fits inside the lines around it at 3/4 of its size or more, and crosses one only when it cannot (owner, 2026-11-22). 3/4 of its matched size, also for a label that starts from its source's size (owner, 2026-12-01, SE-TR-52 B). Built (§5.9) |
| IMG-11 | Curved or broken lines (a label on a bottle) | A, erase the unit's whole area and draw its translation as one level block (owner, 2026-11-22). Built (§5.9, §5.11) |
| IMG-12 | Emphasis | B, the translation model marks headings and they are drawn bold; tried on the seven test pictures and shown to the owner before it reaches main (owner, 2026-11-22) |
| IMG-13 | What the picture shows while it is translated | A, scan and reveal: a light sweeps down while OCR reads, each line found is outlined, each batch's translations fade in as it arrives; Reduce motion shows the stage text only (owner, 2026-11-22). Built (§5.9) |

## 9. Status

| Step | State |
|---|---|
| 5.1.1 Timings | Built: `OcrDocument.timings`, debug-log lines per image and batch, `debug_tools/ocr/bin/bench.dart` |
| 5.1.2 Pre- and post-processing | Built: `ocr_tensor.dart`, early CTC stop |
| 5.1.3 Model check off the UI isolate | Built: `ocrSha256OfFile` runs in `Isolate.run` |
| 5.1.4 Native decode | Built: `ocr_frame.dart`; the worker reads a frame or bytes |
| 5.1.5 Tier | Built: catalog `pp-ocrv6-small`; an installed medium package is listed as retired for the user to delete |
| 5.1.6 Reasoning | Built: image batches send `reasoningEnabled: false` and `defaultMaxOutputTokens` |
| 5.1.7 Batching | Built (review, 2026-11-23): requests sized to the model (`imageBatchLimits`), one limiter per provider (`ImageRequestSlots`: local 1, cloud 3), busy providers backed off |
| 5.2 Line geometry | Built: page angle, lines along their axis, strip crops |
| 5.3 Orientation | Built: by confidence, no models |
| 5.4 Confidence | Built: `ctcDecodeScored`, `OcrTextLine.confidence` |
| 5.5 Columns | Built: `ocr_gutters.dart`, applied after detection |
| 5.6 Small text | Built: area shrinking past 2×; past 3×, joined small lines cut at empty rows, reached to their ink and found again (Translate and the OCR tool) |
| 5.7 Korean | Built: `readBestWay`, `OcrScript`; the files ship in `pp-ocrv6-small`; `translateOcrKoreanHint` removed |
| 5.8 Vertical text | Reading built (5.2, 5.3); drawing built (IMG-6 A), several columns a unit; columns chained right to left (5.11); Korean targets upright too, each space between words an empty cell (owner, 2026-11-25, TR-44.2 B); columns grown to their strokes before the level text is laid out, which keeps clear of them, and an upright column's plate drawn round the text of the plates drawn before (owner, 2026-11-28, TR-48 C; kept as built 2026-11-29, TR48-READINGS A); on a tilted page the labels keep clear of the column's bounds turned into their frame and may wrap there where a level page fits them (owner, 2026-11-30, TILT-ROOM A) |
| 5.9 Rendering | IMG-4 built (unsure lines keep their text); IMG-8 built (colour; weight dropped); IMG-7 built (whole words, floor); IMG-5 built (angle, plate colour); IMG-6 built (columns); alignment from the line and its neighbours; paragraphs fill their source's block; IMG-10 built (walls); IMG-11 built (curves); IMG-13 built (scan and reveal); IMG-9 dropped; review of 2026-11-23: tilted pages drawn in their own frame, masks kept off walls, plates from the picture (shaded where the light falls off), text in its language, transparency over OCR's backdrop, analysis and drawings reused, history compact; a turned or tilted unit's analysis kept between drawings, the run's last drawing analysing nothing (TR-44 line 1; the rest left as is, owner, 2026-11-26, TR-44.1 A); a tilted label drawn along its own slant stops its plate at half the gap to the nearest line or plate across it (owner, 2026-11-25, TR-42 C); a capital's marks above and descenders below held in the plate (owner, 2026-11-25, TR-44.3 A), room for them kept only where there are marks (owner, 2026-11-27, REG-313 A), every text fitted at 1.05 of its size a line and a marked translation's plate grown by its marks' room, its text smaller only where there is none (owner, 2026-11-28, REG-315.3 B), the same rule on tilted plates and columns run across (owner, 2026-11-29, REG3153-TILT A); a vertical column's plate clear of the plates drawn before it (owner, 2026-11-27, TR-45 A), level labels kept clear of a tilted plate's slant-following slices (TR45-SLICES A); a tilted translation's arrival edge along its slant (owner, 2026-11-27, TR-47.1 A), and a picture card built again mid-run not replaying its scan (TR-47.2 A); a filled paragraph's plate starting below a plate placed above it, its text on the source's lines (owner, 2026-11-28, TR-49.1 A), and never below its first source line (owner, 2026-11-29, TR491-LARGE A); a one-line unit whose source's size was measured starting from it, so labels of one size are drawn at one size (owner, 2026-11-30, TR-52 A), the walls still holding it down to three quarters of its matched size (owner, 2026-12-01, SE-TR-52 B); a paragraph of centred or end-aligned lines drawn so, one whose lines start together from its start (owner, 2026-11-30, TR-54.3 A), and a two-line one whose first line is indented (owner, 2026-12-01, BD-TR-54.3 B) |
| 5.10 Grouping and prompt | Built: capitalized wraps after a wrap cue, the prompt names photos, lines of different ink apart; superseded for translation by 5.11 |
| 5.11 Translation units | Built: chains, the units request and reply (68591c95); checked with Gemini 3.7 Flash; the old grouping removed; review of 2026-11-23: unsure lines as placeholders, replies salvaged and uncovered lines asked again once |
| OCR tool | Built (review, 2026-11-23): reads as Translate does, the scan while it reads, Save, Try with ‹model› (its Translate this text removed, owner, 2026-11-24: Copy and paste instead); its old paragraph path removed; pictures pasted (Ctrl+V), kept as a history of cards with Search (owner, 2026-11-23); the picture with its lines' boxes as selectable text, the text (paragraphs) behind Detected text, the card followed while it is read (owner, 2026-11-24); a block of lines of widely varying length kept as lines (owner, 2026-11-24, TR-38 C); owner answers of 2026-11-25: a model chosen at the top applies to the next picture, no card read again (TR-44.5 A), a card being read stays listed under Search (TR-44.6 A), a screen reader hears a failed read's red sentence (TR-44.7 A); of 2026-11-27: a vision read stopped early is announced with its red sentence, with "Found N lines" in one announcement (TR-47.3 A, TR47.3-JOIN A), and "Pick a vision model…" goes once a model is chosen (TR-47.4 A); of 2026-11-28: the vision engine sends a GIF as a PNG of its first frame (TR-49.3 A), one Buddy can't decode as picked (owner, 2026-11-29, GIF-UNDECODABLE A), and on a Mac older than macOS 15.5 PP-OCRv6's notice goes once a vision model is chosen, as TR-47.4 A's sentence does (DOC-AA15.15 B) |
| Translate cards | Built: a picture translated in an earlier launch keeps its translation through a Retry (TR-43, 2026-11-25). Owner answers of 2026-11-25: Save says so when it cannot draw a translated picture at full size, and saves nothing (TR-44.4 B); a text card still running when the history is saved is saved as Stop leaves it (TR-44.8 A); with Search open, a card being edited or dictated into stays listed (TR-44.9 A), and + stays enabled while Search hides the blank card (TR-44.10 A). Of 2026-11-27: dictation leaves a card's text until the first word is heard (TR-46 A); a card being translated stays listed under Search, its pane with no blue spinner (TR-47.6 A); an edited card stays listed while the focus is anywhere in it (TR-47.7 A); a blank card greys each Clear while its pane is empty and idle (XC-71.5 A), and a translation's Clear stays live under the red error line or "Stopped" (XC71.5-ERROR C). Of 2026-11-28: a text card keeps its translation until the new words arrive (TR-01 A), and one stopped at the output limit while thinking shows the thinking sentence (TR-49.5 A); of 2026-11-29: a run cut at the output limit or the safety filter before any word, over an earlier translation, shows the cut-off line until the user leaves Buddy and saves the card as it was before the run, so only a card with no earlier translation keeps the line after a restart (TR01-READINGS B, narrowing TR-49.5 A), the line keeping the language it appeared in (owner, 2026-11-30, TR01-LANGUAGE A); another card's microphone listens into that card at once, the first dictation cancelled and its last words lost (TR496-WAIT B, replacing TR-49.6 A's wait of 2026-11-28, `cad6572b`) |

## 10. References

- PaddleOCR model cards on Hugging Face (`PaddlePaddle/PP-OCRv6_*`,
  `PP-LCNet_x1_0_doc_ori`, `PP-LCNet_x0_25_textline_ori`,
  `korean_PP-OCRv5_mobile_rec`, `UVDoc`, `PP-DocLayoutV3`), read 2026-11-21.
- MI-GAN (Sargsyan et al., MIT), `andraniksargsyan/migan` on Hugging Face.
- Google ML Kit text recognition v2 and Apple's `RecognizedTextObservation`:
  blocks, lines, rotation, language and confidence as first-class output.
- NAVER Papago's hierarchical text structuring and Google Lens's image
  translation: grouping by design and sentence structure before overlaying.
