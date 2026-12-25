# Buddy UI design system

## 1. Product character

Buddy is a quiet, operational assistant. Settings surfaces prioritize clear
ownership, predictable hierarchy, and native platform behavior over decorative
effects. New work preserves the existing Material vocabulary and avoids
introducing a competing visual language.

## 2. Color and material

- Use `ThemeData.colorScheme` for UI foregrounds, backgrounds, borders and
  status colours. Existing `AppColors` roles in `lib/ui/tokens.dart` remain
  approved shared theme tokens, not permission to add local palettes.
- Tooltips sit on the theme's `inverseSurface` with `onInverseSurface` text, so
  they read clearly over either canvas.
- Raw colour constructors, ARGB literals (including tag choices), rendered CSS
  colours and `Colors.*` (except `Colors.transparent`) must be centralized.
  The gate in `test/ui/color_material_rule_test.dart` approves **individual
  named constants**, not files or whole palette classes. New constants require
  an owner decision and updates to this inventory and the gate together.
- Approved content exceptions in `lib/ui/content_palette.dart`:
  `WeatherScenePalette` encodes weather-condition gradients with paired,
  contrast-tested foregrounds; `AqiReadingPalette` encodes AQI severity;
  `RateTrendPalette` distinguishes rising exchange-rate series;
  `DiffHighlightPalette` distinguishes added/removed lines; and
  `CodeHighlightPalette` pairs syntax highlighting with its code canvas,
  border and foreground for rendering and export. None is a general UI palette.
- `CurrencyIdentityPalette` in `lib/ui/currency_identity_palette.dart` is the
  owner-approved colourful currency-art exception: the discs of the three
  official marks (`bitcoin`, `cash`, `litecoin`) and of the five regional
  marks (`centralAfrica`, `westAfrica`, `caribbean`, `pacific`,
  `antilles`), the white emblem `mark` and the hairline rims `rimLight` and
  `rimDark`. They are content colours, painted as vectors by
  `CurrencyMarkPainter` (`lib/features/convert/currency_marks.dart`).
  Issuer flags remain Twemoji; Convert lists no currency without a flag or
  one of those marks, so no code badge stands in for one and no flag is
  guessed.
- `ImageContentPalette` in `lib/ui/image_content_palette.dart` preserves the
  user's annotation inks, exported inpainting-mask pixels and sampled image
  backgrounds, with adaptive contrasting overlay text, and gives a picture
  whose pixels can't be read a light neutral grey plate (`neutralPlate`),
  never the app's surface, which a saved picture would keep.
  `TagContentPalette` in `lib/ui/tag_content_palette.dart` preserves
  user-selected, persisted tag colours and supplies a contrasting selection
  mark. Its `blue`, `green`, `cyan`, `purple`, `yellow`, `pink` and `orange`
  ARGB constants are reused by `modelChoices`, `providerChoices` and
  starter/voice/local tag seeds; the two picker orders intentionally differ.
  Export CSS derives from `AppColors` and `CodeHighlightPalette` rather than
  owning another rendered palette.
- The executable constant inventory names each of the 14 weather scenes;
  AQI `_lightBands`/`_darkBands`; rate `_risingLight`/`_risingDark`; diff
  `_addedLight`/`_addedDark`/`_removedLight`/`_removedDark`; code `_lightInks`,
  `_darkInks` and paired light/dark ink, surface and border constants; image
  `annotationRed`, `annotationWhite`, `annotationBlack`, `annotationInks`,
  `neutralPlate`;
  and the seven tag ARGB constants above plus `_lightSelectionInk` and
  `_darkSelectionInk`. Base `AppColors` constants are
  registered individually too; theme construction itself has no raw-value
  exemption. Mask pixels reuse named annotation extremes.
- Only the exact constructors in `ImageContentPalette.sampledBackground`
  (opaque supplied RGB) and `TagContentPalette.swatch` (persisted supplied
  ARGB) are approved data conversions. They cannot hide new literal colours.
- Text on coloured backgrounds must retain at least 4.5:1 contrast in light
  and dark appearances; select the matching foreground role, not fixed white.
- Model and voice tag labels use `onSurface` over their unchanged 18% tag-colour
  tint, in both shared chips and compact picker tags, and so do the chips of
  Manage tags and the per-model Tags dialog (its 12% unselected and 30% selected
  tints), keeping their size, tints and delete buttons; the contrast gate
  measures those dialog chips at ≥7:1 light and ≥4.5:1 dark (owner, 2026-11-06,
  XC-28). Why: secondary ink fails 4.5:1 for several persisted hues; neutral
  primary ink keeps identity readable.
- A colour swatch's screen-reader label names its colour: a tag's “Tag
  color: Blue” / “标签颜色：蓝色” (Blue, Green, Cyan, Purple, Yellow and Pink,
  and the Batch tag's Orange; `TagContentPalette.nameOf`) and Annotate's
  “Annotation color: Red” / “标注颜色：红色” (Red, Orange, Yellow, Green,
  Blue, Purple, White and Black; `ImageContentPalette.inkName`); only a
  colour outside the palette is named by its hex code. Nothing on screen
  changes (owner, 2026-11-28, SET-54.16 A). Why: a hex code tells a
  listener nothing about the colour.
- Selected menu labels and non-destructive provider actions use `appAccentText`
  (#005A9E light / #8ECBFF dark), not the accent fill token. Draw's unselected
  options use `appOptionText` (#59595E light / #B0B0B5 dark). Accent fills are
  unchanged. The contrast gate measures these inks on selected menu tints,
  settings cards, sheets and raised Draw segments at ≥4.5:1 in both themes.
  Measured light/dark ratios: selected menu 6.02:1 / 7.24:1, settings card
  6.52:1 / 9.83:1, sheet 6.43:1 / 9.86:1 and Draw segments 5.40:1 / 5.68:1
  (`test/ui/option_text_contrast_test.dart`).
- A lit navigation button, on the bottom bar and the side rail, keeps its
  accent icon on the 12% accent wash and draws its label in the normal text
  colour (`appInk`, #1D1D1F light / #F5F5F7 dark), as a selected tab does:
  13.2:1 light and 13.7:1 dark on the wash, where the accent label read 3.68:1
  and 4.09:1. The other labels stay `appSecondaryText` (owner, 2026-11-10,
  XC-43; `test/ui/option_text_contrast_test.dart`).
- `SettingsCard` gives its text and outlined buttons `appAccentText`; the
  accent fill reads 4.31:1 on the card. Web access's empty **None** and **Off**
  badges and the agent editor's size note use `appOptionText` (5.40:1 light,
  5.68:1 dark on the badge grey). A dialog or sheet opened from inside a card
  keeps the app's button ink, as do dialog and page buttons elsewhere (owner,
  2026-11-06, XC-32; `test/seventh_settings_b_batch2_test.dart`). Scribe's
  card, its own `appSurface` Material beside `SettingsCard`, gives **Add
  instructions**, a typed instruction and its bulb the same ink (6.52:1 light,
  9.83:1 dark); its filled action buttons keep the accent fill (owner,
  2026-11-08, XC-32; `test/xc32_scribe_ink_test.dart`). **Show** on a hidden
  result takes it on Scribe's card, a saved answer's card in Saved words and
  Lookup's AI card (6.52:1 light / 9.83:1 dark on `appSurface`, 7.10:1 /
  8.05:1 on Lookup's card; the accent fill read 4.31:1 and 3.82:1), while
  Chat's, the Workshop's, Draw's and Call's hidden lines keep
  the app's button ink on their pages (REG-237.4). The on-device OCR model's
  notice on a card (an OCR card, the OCR tool's card that adds a picture and
  Translate's picture card) gives its buttons, **Download PP-OCRv6 model**,
  **Redownload** and **Open settings**, the same ink (6.52:1 light, 9.83:1
  dark on `appSurface`; the accent read 4.31:1 in light), while the OCR
  page's own notice on the white page keeps the accent (owner, 2026-11-30,
  XC-73.3 A; `OcrReadinessNotice.onCard`, `test/ocr_notice_card_ink_test.dart`).
- A citation marker draws one badge for each number it names: `[3, 5]` two,
  and a range `[3-5]` three (3, 4 and 5), in the reply, in a search of the
  conversation and on the Share export, and Copy leaves out just those
  markers; a marker naming a number with no source stays text (owner,
  2026-11-28, CHAT-57.10 A), in all of them: the Share export no longer
  links the numbers that have one, so with no source 4 "See [1, 3-5]." and
  "[1, 4]" stay as typed in the reply, Copy and the shared page (owner,
  2026-11-29, CITE-COPY B). The three read a marker in the same places:
  right after a word or number too ("October 2025[4]", "regions[3-5]"),
  never as a link's text (`[1](url)`), so the shared page links it and Copy
  leaves it out as one after a space; an index written in prose
  ("values[1]") in a reply with a source 1 is a badge, a link and left out
  too (owner, 2026-11-29, CITE-SHARE-SPACE A). A numbered reference-style
  link ("[1]" with its "[1]: https://…", "[the notes][1]", "[1][notes]")
  is a link in the reply and on the page, never badges, so Copy keeps it as
  typed, its definition too, as it keeps an inline link "[1](url)"
  (review 23, COPY-REFLINKS).
- Markdown's `[n]` citation badges draw their number in `appAccentText` on the
  unchanged 14% accent pill (5.85:1 light on the page and Lookup's card, 6.92:1
  dark on Lookup's card, where the accent fill read 3.87:1 and 3.27:1), and so
  do Lookup's tappable "Do you mean" words (7.10:1 / 8.05:1; XC-45.1). Both
  rules: `test/tool_card_ink_test.dart`. The Share export's badges use the
  same ink on the same pill (`--badge-fg`; 5.85:1 light, 10.90:1 dark;
  `test/share_palette_test.dart`). The source line a badge jumps to keeps
  its 12% accent tint, and on screen its link takes the same `--badge-fg` ink
  and its site name the text colour (6.02:1 and 14.27:1 light, where the
  accent and muted grey read 3.98:1 and 4.30:1); other sources and print
  keep the list's own colours (owner, 2026-11-11, XC-50.17, recommended
  option).
- Search marks each match with the app's orange at 25% (`SearchMarks.match`),
  its text in its own ink, and the current match with the same orange at
  full strength (`SearchMarks.current`, #FF9F0A) and the dark text (#1D1D1F)
  in both themes, wherever Search marks words (Chat's replies, the user's
  messages and the code panel, the Workshop, Draw's prompts, Call's
  transcript). Every run in the current match, a link, a tappable word,
  inline code or a line of code, takes that ink in place of its own. The
  two fills are 1.7:1 apart in the light theme and 6.7:1 in the dark (the
  current match was the orange at 60%: 1.3:1 and 2.6:1), and the current
  match's text reads 8.2:1 in both. A code block whose match is folded away
  keeps its light tint and, when current, its 2 px orange outline. A
  selection is painted under the solid fill, so it no longer tints the
  current match; what it copies is the same (owner, 2026-12-01,
  SEARCH-CURRENT B; `test/ui/search_current_match_contrast_test.dart`).
- Status, readiness, download, connection-test, key-health and success/warning
  labels use neutral `onSurface` (or readable `onSurfaceVariant`) text; a leading
  status icon carries the semantic colour. Do not tint status words or scores.
  Destructive controls and actual error diagnostics may retain `error` only
  when the painted foreground/background pair reaches 4.5:1, except the explicitly
  accepted transient `LabeledStop` interaction states and a red Delete's hover,
  focus and press (both below). Labelled Stops use the verified resting
  `error`/`surface` pair, not raw system red; circle Stops pair an `error` ring
  and square with a light `errorContainer` fill.
  `test/ui/status_text_contrast_test.dart` gates these roles and Stop contrast.
- Every action named Delete, a button or a menu item, is drawn in
  `colorScheme.error`, its icon and its words, wherever it appears (the ⋮
  menus; the history rows of Chat, Draw, Call and Scribe; the model rows;
  Delete all data), so it reads as the risky action, except a tag's × in
  Edit tags, which already asks; its confirmation keeps its red button.
  The rule covers only actions named Delete: Remove, Discard and Clear keep
  their own colours, with a bin icon or not (grey Remove model, Remove key
  and Remove card; red Remove provider and the voice model's Discard).
  The 4.5:1 rule for a red Delete applies at rest: where the red would read
  under 4.5:1 on what it is drawn over, as on the open history row's
  highlight in light, it is moved toward the ink in 5% steps, the fewest
  that reach 4.5:1 (`deleteRedOn`), and dark keeps the red, which passes;
  hover, focus and press are brief states that may read lower (owner,
  2026-11-19, MENU-2 A note and its answers).
- Use `SettingsCard` for grouped settings that need a bounded surface.
- Config dropdown switch rows are sized by the switch's 48 px target, with
  horizontal padding but no extra vertical padding; wrapped labels may grow
  the row. Control cards keep 8 px padding around their targets.
- A switch's place follows its 48 px target everywhere in the app (Chat's and
  the Workshop's options, every settings row): the row places the target at
  its inset, and the 32.5 px track is centred in it, so it ends 7.75 px inside
  a field or dropdown under it that ends at the inset, as on the MCP pages
  (owner, 2026-11-15, UNC-291 B). Why: one rule for every switch, rather than
  a switch moved out on four MCP rows with its target 8 px from the card.
- A text button under text it belongs to starts its label (or icon) on that
  text: Settings › MCP servers' Review under a changed tool (in a 16 px row),
  Use API key in the URL under the red line and Context7's and GitHub's
  get-a-key links under their help keep their pill and padding, start-aligned,
  and are moved out by their start padding (`McpInlineTextButton`, mirrored
  for right to left) (owner, 2026-11-15, REG-263-5-6 A).
- Buttons, icon buttons, interactive chips and segmented buttons use standard
  visual density and Material padded tap targets. A minimum 48 px hit/semantic
  target is not a 48 px painted control. An icon button's hover, focus and
  pressed highlight is `kIconButtonHighlight` (32 px): just enough to hold its
  24 px icon with 4 px around it. The theme sets it for plain icon buttons, and
  the top bar, model rows, Convert, notifications, the capability bar, and
  the ⋮ of the Agents, Skills and MCP servers rows and of the Workshop's
  sessions (owner, 2026-11-11, recommended
  option, AGT-38.13; their 48 px target stays) use the same token. Other
  controls keep their own compact visual minimums and grow
  naturally for scaled text. A pill-shaped button keeps its type's Material
  default padding inside the pill, so its label never reaches the rounded
  ends; one that must line up its label or icon is moved out by that padding
  rather than given less (owner, 2026-11-15). Scribe's Refine, Elaborate and
  Shorten keep it too: three equal buttons in a row where each label fits one
  with that padding (the desktop, a tablet, Chinese at every phone width), and
  one under another, full width, where they don't (owner, 2026-11-15,
  SCRIBE-1 B). In English they stack below a 459 px window, every phone
  included, and form a row with the sparkle from 459 px (owner, 2026-11-16,
  REG-267 line 13 B): below the 360 px card where the sparkle shows, a row
  also needs the labels to hold a sparkle row at 360 px, so the row never
  breaks up when the sparkle comes on. A Scribe button with an icon (the
  sparkle, or Stop's square) splits that padding's sum evenly before the icon
  and after the label, so the two sit on its middle; its width is unchanged
  (owner, 2026-11-16, REG-267 line 2 A). The
  pill-padding rule covers button types
  only: a pill that is a label, not a control, keeps its own padding, as
  Weather's air-quality source badge does, whose tile is the tap target
  (owner, 2026-11-15, UNC-320 A). Hover, focus, selection and
  pressed ink follow the control's circle or rounded-rect shape, never its
  invisible target padding. A list row's highlight is the list rows' 16 px
  rounded rectangle (`AppRadius.md`), as `ListTile` rows have from the theme,
  in the Font and Currency pickers' own rows too (owner, 2026-11-15, R1 A).
  The exception is the options panel's AGENTS card (Chat, the Workshop,
  Draw) and the cards of the Skills and MCP servers sheets its rows open
  (the agent's skills and Other skills; the servers): their rows (the agent,
  Skills, MCP servers; a skill; a server) are boxes stacked under full-width
  dividers, so a row's highlight fills its whole box edge to edge and the
  card's rounded corners clip the first and last row (`StackedRowsCard`;
  owner, 2026-11-16). So does every Settings card whose rows are boxes
  under full-width dividers, keeping its own dividers (`StackedRows`; owner,
  2026-11-20): a Settings › MCP servers page's actions (Refresh tools,
  Replace key, Remove key or Add key, Enter address, Delete server), About's
  cards (up to three), Back up's Include and Restore's Include and destination
  approvals. Rows not divided so keep the rounded highlight, as do rows
  behind inset dividers (Voice & speech's, the notification centre's), and
  a line inside a box that isn't a box of its own: an MCP tool's inputs
  fold (“3 inputs”) highlights in a 10 px rounded rect 16 px in from each
  side of its tool's card, in line with the card's text and Approval field,
  and shorter than its 48 px target, so a gap stays under the description
  (owner, 2026-11-20). Back up's and Restore's
  History rows already fill theirs, from the checkbox's divider to the
  card's edge.
  Shapes with no ink are rounded as well: a thin progress bar is clipped to a
  pill (`AppRadius.pill`) as Backup's is, in the OCR download notice,
  Settings → Providers → OCR and Back up's loading history card (R6 A); a
  Markdown table's outer corners are the code blocks' 8 px, its inner grid
  unchanged (R7 A); a loaded web image in a reply is clipped at the
  thumbnails' 10 px, and Translate's image panes and OCR's image at 16 px,
  with their `ImageViewerButton` focus ring following. Where a picture
  doesn't fill its pane or box, the picture itself is rounded and ringed,
  not the box around it (the button's `picture`, `PictureClipper`) (R8 A
  and the owner's note; all owner, 2026-11-15).
  Two Flutter defaults are rounded too: the scroll thumb is 8 px rounded on
  every platform (`scrollbarTheme`; a pill on Android's 4 px thumb), and the
  right-click menu of selectable text and text fields on Linux and Windows
  draws its items as the controls' 10 px rounded rect, as tall as the ⋮
  menus' (40 px), 4 px from the panel's edges and 4 px apart (owner,
  2026-11-16, REG-267 line 3 C), on the menus' panel colour (in dark the
  raised grey `surfaceContainerHigh`, not the black page's; owner,
  2026-11-16, XC-58 line 2 A),
  labelled in the app's body text (`appTextContextMenu`, and
  `appSelectionContextMenu` for a `SelectionArea`, passed as
  `contextMenuBuilder` at every `SelectableText`, `SelectionArea` and text
  field; test/ui/text_context_menu_rule_test.dart guards new ones). macOS
  keeps its own menu, already rounded, and phones the platform's (owner,
  2026-11-15, R9 A).
  A filled control paints its fill on its own Material, never on a box inside
  its InkWell, which covers the ink. Every control on Call's
  dark canvas (the topic pills, the circle, End, Mute, Redo and Options, Hear
  again, Read, Replay, the Pronunciation and Grammar chips and the retry chip,
  the US/UK buttons) takes the tint its top-bar buttons draw there in every
  appearance: Call's dark ink at 8% on hover and 10% on focus and press, where
  the app's own 4% wash of its ink would not show; a control tile lights its
  square from its caption too (owner, 2026-11-14).
- Custom compact controls use `ControlHitTarget` outside their clipped
  Material/InkWell. It centres the painted child in the invisible target and
  forwards padding hits to the child; a decorative 48 px wrapper alone is not
  an enlarged target. Never force segmented buttons' painted height with an
  outer minimum-height constraint: fills follow intrinsic segment height while
  borders stretch, leaving an empty band. Extra hit space belongs outside the
  painted shape.
- A row of tag colour circles (Manage tags, a model's Tags dialog) is
  `TagColorRow`: each 28 px circle keeps its 48 px `ControlHitTarget`, and the
  row is shifted back by the target's 10 px margin so the first circle starts
  where the field, chips and heading above it start; its target overhangs the
  dialog's padding, where nothing else is (owner, 2026-11-11, REG-247.11,
  recommended option). `FormDialog` keeps its start padding inside the body,
  so taps on that overhang reach the circle too and its whole 48 px target
  works, with nothing moved (REG-247.11 follow-up; owner, 2026-11-11,
  recommended option).
- Compact-target exceptions (owner decision, 2026-11-04, XC-25): these
  existing controls keep their current painted size and tap area, below the
  48 px default. The `MenuPickerField` pill (36 px tall), the only trigger of
  every `SettingsPickerRow`, Translate's language pills and the Send-modifier
  pill, and its menu rows (40 px); the shared scroll-to-bottom button (40 px)
  in Chat, Draw, Call, the Workshop and Translate, and as Translate's in the
  OCR tool (owner, 2026-11-24, XC-69.7 A) and Scribe (owner, 2026-11-27,
  TOOLS-50.3 A); Navigation settings' + and
  − badges (32 px targets; the − keeps its 22 px paint); Call's transcript feedback chips, Pronunciation and
  Grammar (34 px), its playback chips, Replay, Read and Hear again (32 px),
  and its US/UK Hear chips (28 px); Call options' tab strip (34 px); the
  Convert tab bar (40 px) and the cloud-speech Browse tab bar (34 px); and a
  reply's MCP tools rows (24 px), as compact as the Web access card's rows
  they line up with (owner, 2026-11-20, REPLY-1 A; a mis-tap opens the
  neighbouring call's details, which Back closes).
  Sizes are at the default text size and grow with it: a tab grows by as
  much as its label's line does, and a label wider than its tab is drawn
  smaller as a whole, just enough to fit, on one line, each tab at its own
  size: an English word as XC-44's segments are (at Text size 20 and OS
  text ×2 a fixed 38-pixel Convert tab cut “Currency” and “Units”), and a
  Chinese label or one of several words (“TTS (128)”, 语音识别（12）) too, rather
  than cut at its end (owner, 2026-11-11, XC-45.20, recommended option).
  Why: they sit in dense rows, menus and overlays where a 48 px target either
  makes the row visibly taller (menu rows, tab bars) or overlaps the control
  beside it. The owner compared both alternatives on real renders, invisible
  48 px targets under the same look and visibly 48 px controls, and kept the
  current density. Every exception still meets WCAG 2.2 AA 2.5.8's 24 × 24 px
  minimum target, and neither store requires 48 px: Google Play's pre-launch
  accessibility check only suggests it, and Apple's 44 pt is Human Interface
  Guidelines advice, not an App Review rule.
  Limits: the exceptions cover these controls only, and each must stay at or
  above 24 × 24 px. New controls, and these controls when redesigned, use the
  48 px default; another exception is added here with its reason.
  Capped reaching targets (2026-12-01, following the owner's
  BD-SEARCH-HEIGHT C; the owner may overrule): a search box's button, drawn at the
  36 px box's height or less, keeps a 48 px target reaching past the box
  into the gaps around it (§4's One search box); where a neighbour's target
  already stands in a gap, it stops where that one begins, 48 × 46 px, so
  no two targets overlap: Get weather and the clear × over Weather's line
  with Retry above a kept report (they and Retry take 4 px each of the 8 px
  gap), and the find bar's steps under the Workshop's Conversation/Changes
  tabs and under a code panel's header (4 px to their touch rows). Why: a
  36 px control needs 6 px each side for a 48 px target, these gaps keep
  only 4 of their 8 px clear, and only ROWS-1 B's pills may share a band.
- Overlapping-target exception (owner, 2026-11-24, ROWS-1 B): wrapped rows
  of pills stand 8 px apart on their outlines, as the pills in a row do, in
  the model picker's group chips (Recently added, By provider, By tag) and
  in the Recently cards of Lookup and Weather (`RecentlyCard`). Their 48 px
  targets keep their size, so the rows' targets overlap, by up to 6 px at
  the default text, in the gap between the outlines only: a tap on a pill
  always reaches that pill, and one in the shared band reaches the row
  below. Each pill keeps at least 42 px of its target to itself, and once
  larger text makes an outline 48 px tall nothing overlaps. A pill drawn
  taller than the others (a place's name on two lines) keeps the others'
  room above and below its outline, so the rows beside it stand 8 px off it
  and stop short of it, at every Text size: taller than its target it gets
  that whole room; at Text size 10 and 11, still inside it, what its target
  leaves short of it, 4.5 px each side at 10 (owner, 2026-11-25, REG-312
  line 8 A). Why: the owner found the
  wrapped rows too far apart ("the first line and second line gap is too
  big") and chose 8 px over rows whose targets only meet (10 to 14 px
  apart), on renders with the targets drawn.
- Use dividers and tonal colour shifts already provided by the theme. No
  custom shadow effects are approved: this includes `Shadow`, `BoxShadow`,
  `TextStyle.shadows` and custom `shadowColor` (also the former toast shadow).
  Transparent shadow suppression and ordinary framework elevation are allowed.
- A divider between the rows of a card either runs from edge to edge or is
  inset; an inset divider stops `AppSpacing.md` (16 px) from both of the card's
  edges, where the rows' content starts and ends, never from the left one only
  (owner, 2026-11-14: the notification centre's and Voice & speech's dividers).
- Use `MissingKeyBanner` and existing notice-card primitives for actionable
  configuration states.
- `QuietNotice` highlights important qualifiers and active modes (connected
  keyboard, incognito, what the Workshop is working on) with the soft
  `secondaryContainer` tint and the paired `onSecondaryContainer` text and
  decorative icon, at medium weight. The tint
  must read as emphasis, not a disabled chip, while keeping AA text contrast
  in both appearances. No shadow, animation or notification semantics.
  Chat's Incognito and summary notes over the message box keep its 8 px sides
  and centre their lines, so one that wraps reads as the one-line pill does
  (owner, 2026-11-11, XC-50.5, recommended option). The Workshop's Working on
  line over its box is the same note (owner, 2026-11-17): the filled
  handyman (`AppIcons.workshopSelected`, the Workshop's sign, filled as
  Incognito's is while on), the words on one line, cut with an ellipsis, and
  in the tool a ▾ after them as large and as far from them as the sign, so
  they stay on the box's centre line; there the whole pill is one button
  (ink over its tint, "Choose what to work on" as its tooltip), and over an
  editor it only says, its tooltip the whole line.

## 3. Typography

- English labels, titles, headers, and actions use sentence case (e.g. "Voice & speech", "Providers & models", "API key", "STT model"). Proper nouns and acronyms retain their capitalization.
- Lists joined in code (names, languages, levels, field names) use the
  `listSeparator` catalog entry: `, ` in English, `、` in Chinese, matching how
  the Chinese catalog writes enumerations (版本、许可与隐私). Place hierarchies
  (county, state, country) and quote attributions are not lists and keep their
  comma (owner, 2026-11-06, XC-36.8). Whole sentences joined in code (the
  reasons a save was refused, in the agent and skill editors, import,
  History's restore and the Workshop's no-longer-applies line) use the
  `sentenceSeparator` entry: a space in English, nothing in Chinese, whose
  。 needs none (owner, 2026-11-11, XC-50.19, recommended option).
- In model-override warning prose and Workshop activity sentences, use localized sentence-context setting/tool terms (`temperature`, `reasoning effort`, `web search`), not title-style settings labels. Chinese has no literal gap before the parameter/tool placeholder. Proper model/provider names are unchanged. Why: inserting a settings-row title into prose breaks sentence case.
- The web tools, searching the web and reading pages, are one feature named **Web access** | 联网访问 wherever the app or the guides name it: Chat's and the Workshop's switch, an agent's tool setting, Settings → Web access (whose only section is **Search engines** | 搜索引擎) and the reply's card (“Web access · 2 searches · 2 pages read” | “联网访问 · 2 次搜索 · 读取 2 个网页”). “web search” | 联网搜索 stays for a search itself, as the Workshop's activity line says, and the guide page keeps its address (`settings/web-search`) and its old anchors (owner, 2026-11-20, WEB-1 A; it was “Web search” | 联网搜索, though it also reads pages).
- Reasoning effort labels always use `reasoningEffortLabel`: Min/Low/Med/High/XHigh/Max (最小/低/中/高/超高/最大); Off and Auto are separate modes, and wire names never appear as UI labels.
- Claude offers Low/Med/High/Max, not XHigh, on every route: adaptive effort and compatible gateways send XHigh as High, and legacy budgets give XHigh Max's budget. A saved XHigh preference reads (and runs) as High without being rewritten; History and Workshop Changes resolve a saved effort against the agent's pinned model, as its editor does. Gemini 2.5 follows the same rule (owner, 2026-11-28, LLM-52 B): its budgets stop at the model's documented largest (24,576 on 2.5 Flash and Flash-Lite, 32,768 on 2.5 Pro; `ReasoningProfile.geminiHighestThinkingBudget`), so 2.5 Flash and Flash-Lite offer Low/Med/High and the other 2.5 models Low/Med/High/Max; a saved XHigh or Max reads and runs as High on Flash and Flash-Lite, and a saved XHigh as Max on the others, without being rewritten, and no budget sent goes past the largest, whatever level is saved. Other providers keep their own supported tiers. Why: a tier the model never runs as its own must not be shown as if it did.
- A model's thinking is kept in local history and goes back to the provider on the OpenAI-compatible wire, as each assistant turn's `reasoning_content`, only where the provider asks for it: DeepSeek (api.deepseek.com, or a model named deepseek…; REG-27 A) and Kimi (api.moonshot.ai or api.moonshot.cn, or a model named kimi-…), whose API refuses a tool round's next request without the thinking of the call before it. Kimi is REG-27 A's documented exception (owner, 2026-11-30, LLM-56 A); DeepSeek's thinking switch, sent with reasoning off, stays DeepSeek's. Every other endpoint, Groq's included, gets none. Why: an unrelated endpoint may refuse a field it doesn't take, and which providers get it back is the owner's list.
- Agent settings diff lines (History, Workshop Changes) join label and value through the `agentSettingLine` catalog pattern, a web search warning joins the engine's name through `searchEngineNotice`, and Lookup's AI answer, live or saved, joins each section label through `dictionarySectionLabel`, so Chinese uses the full-width colon (随机度：0.2, Tavily：…, 释义：) like its other label/value strings. Why: a colon built in code is ASCII in every locale.
- Detected Japanese replies use Japanese Han glyph shaping only with language evidence: at least two kana and a 20% kana share of CJK letters outside quotations, and no contrary evidence. Contrary evidence is a kana-free phrase of five or more Han letters that is clearly Chinese (it has a Simplified-only letter such as 这, 们 or 语), wherever it stands, or Han-only prose that makes up a fifth or more of those letters: kana-free sentences, and the closing phrase of a kana sentence. Table rows, headings, list items, emphasis-only lines (a bold label such as **注意点**：), kana-free lines without sentence punctuation (dates, titles) and a 、-phrase that leads into a kana clause are not prose; a kana-free line that ends in ： or : counts as prose only when it has one of these letters: 是, 们 or 們, 这 or 這, 吗 or 嗎, 呢, 吧, a Simplified-only letter, or a Traditional form that modern Japanese writes another way (說嗎產眾歷歲擊辦啟幫錄會學對實關來國點體當經與樣應讓聽參), or the word 日語, which Japanese writes 日本語 (owner, 2026-11-10, REG-237.13–14; owner, 2026-11-11, REG-237.14 C). 是 doesn't count inside 是正, 是非, 是認 or 国是, words Japanese writes (owner, 2026-11-11, REG-237.13 B). So 以下是常用的日語問候：, 日語中常見的問候方式如下： and 日本人每天都會用到的問候語： count, and a heading such as 日本語能力試験対策： or a label such as 是正勧告対応手順： doesn't. Closing emphasis (`**`, `__`, `*`, `_`) or a citation number (`[1]`, `[3, 5]`) after the colon still ends the line in a colon, so 以下是常用的**日語問候：** and 以下是常用的日語問候：[1] count as well, while the letter test is unchanged, so 日本語能力**試験対策：** stays a label (owner, 2026-11-11, APP-21.2, recommended option). The four 是 words are a short fixed list, so another Japanese word with 是 still counts. The Traditional forms and 日語 apply only to this colon check, not headings, list labels or other language rules; the list is bounded evidence, not a complete detector: a Traditional intro without any of them is a label, so the reply it opens takes Japanese shapes throughout, its Chinese glosses included, while a Japanese label written in old forms (國學院大學…：) counts as Chinese, and rare Japanese quotations using these forms can remain ambiguous. Such an intro keeps a Traditional-Chinese reply that lists Japanese words Chinese, glosses included (owner, 2026-11-08, APP-17.2), while a Japanese reply that opens with a kanji heading keeps Japanese shapes; a colon line under five Han letters (意味：) never counts. A Japanese document's kana-free blocks inherit its shaping, short Chinese paragraphs included; in its blocks with kana, kanji that touch no kana (a bracketed word, a label before a colon, a date or a time) take it too, unless the run has a Simplified-only letter. Local mixed runs retain sentence, quotation and comma boundaries; Japanese documents keep comma-separated names together. A long Han introduction (four or more letters) to a Japanese word in mixed prose retains its own shaping. Why: one parenthesized Japanese word must not change the glyphs of an otherwise Chinese answer, and a table, label or date line must not change those of a Japanese one; ambiguous Han-only prose is evidence only when it is a real share of the reply.
- System-picker actions use an ellipsis only when they immediately open a system picker, never when navigating to setup. One exception: Import keeps no ellipsis though it opens the file picker, both the skill editor's Import (“Import” | “导入”), beside Preview, and the library pages' Import from file (“Import from file” | “从文件导入”), one of the round +'s ways on Settings › Agents, Skills and MCP servers (owner, 2026-11-20; the owner moved it from the top bar into the + on 2026-11-21 and named it Import from file on 2026-11-24). Every English and Chinese ellipsis follows the text before it without a space (`Loading…`, `加载中…`), in actions, progress messages and prose alike, in the app and the guides, including one that stands in for a name or value (“Report to…”, “向…举报”), which is a catalog message of its own rather than a placeholder filled with `…`; the literal `agent_…` id prefix stays as written. Native menus already use the platform's unspaced form (`Settings…`, `设置…`). Why: the owner decided (2026-11-06) on unspaced ellipses everywhere, so in-app text, native menus and the guides read the same. Chinese prose uses full-width brackets, unspaced “quotes” and —— dashes; Settings paths are quoted as “设置 → 服务商与模型”. Quoted items side by side take no 、 between the quotes (“刷新工具”“审核”和更换密钥, “始终询问”“有风险时询问”或“始终允许”), as GB/T 15834 writes them, in the app and the guides (owner, 2026-11-27, XC-71.9 A).
- Chinese uses one term per concept: on-device is 本地 (the On-device provider, Kokoro · 本地, 本地文字识别), the same word as the Local tag; a voice you pick for read-aloud or Call is 声音 (浏览声音, 声音 ID), while 语音 stays for speech and the 语音 settings page (语音输入, 语音识别); the sampling temperature is 随机度 on every slider and on the model capability checkbox, while Convert's physical temperature stays 温度. The other concepts use their established term, set by the label or most of the copy: a provider is 服务商 (服务商与模型, 添加服务商), the top bar 顶部栏 in every message and guide (Call's Free talk lines, the errors that point at it; owner, 2026-11-28, XC-72.8 A), the dictionary 词典 (the Lookup tab), so Lookup's model is 词典模型 (its picker's title, “Lookup model” in English, and the guides; owner, 2026-11-28, XC-72.10 A), Incognito 临时对话 (the toggle and its banner), reasoning effort 思考强度 (Chat's option and the capability checkbox), Base URL 基础 URL (the field and the errors that name it), Lookup's Forms 形态, an agent's or a skill's description 描述 (the field's label, History's rows, the check messages and 替换描述 alike; owner, 2026-11-27, XC-71.10 A), a list filter 筛选 (筛选模型…, 筛选声音…), the model picker 模型选择器 and an image model 图像模型 (Draw's 选择图像模型), whose capabilities are 图片生成 and 图片编辑 (the model's checkboxes); the speech provider's Vendor field stays 供应商, and the providers' safety filter stays 安全过滤器. An OCR model is OCR 模型 (the Providers & models section, the OCR model picker's title and the Settings row's subtitle), while speech recognition's 语音识别模型 is another concept; the OCR tool is OCR in Chinese too wherever English names it OCR (its tab and rail button, its Tools tile, its name in a busy notice, the Settings notes and the guides, their nav and the tool's own page included), with a space each side where Chinese text touches it, while 识别 stays the verb (识别文字, 视觉识别, 正在识别文字) (owner, 2026-11-28, XC-72.11 note: “use OCR, even for chinese”); the act is OCR too where English says OCR (Getting started's quit paragraph, 翻译图片卡片中的 OCR, and the iPhone's camera permission, 进行 OCR), while the on-device errors keep 本地文字识别, as their English says “text recognition” (owner, 2026-11-29, ZH-SHIBIE-LEFT B); a new-session button is 新建会话 in Call and the Workshop, like 新建智能体 and 新建技能, while 新会话 stays the name of an untitled Workshop session. A Chat conversation is 对话 (History's title 对话 and its 还没有对话, 搜索此对话), while 会话 stays a Call or Workshop session. Why: 本地, 声音 and 随机度 are the owner's terminology decision (2026-11-06), OCR 模型 and 新建会话 the owner's follow-up decisions (2026-11-07), and 对话 in Chat History the owner's (2026-11-08); the others follow the established term, so a screen and its messages never name one thing two ways.
- Native file-picker filter labels come from the active app catalog at each picker call; extension/MIME/UTI definitions remain separate. Use Images / 图片, Documents / 文档, Markdown, Text / 文本, Buddy backup / Buddy 备份, Buddy agent or skill / Buddy 智能体或技能 and Buddy MCP server / Buddy MCP 服务器. Why: the platform displays these labels verbatim, even in a Chinese app.
- Native Chinese Copy is 复制 and Smart Copy/Paste is 智能复制/粘贴. Linux launchers share 使用自备 API 密钥的 AI 助手; English remains Bring-your-own-key AI assistant. Why: menus and distribution formats describe the same actions and app.
- `AppIcons` registers one glyph per purpose and only live production purposes. Its gate rejects unused constants as well as new inline glyphs. Create agent, manage Agents, dictionary lookup and weather requests have their own purposes; none borrows Edit or Translate. Scribe and Translate add-card buttons pair `primaryContainer` with `onPrimaryContainer`.
- Choosing a picture and taking a photo draw one outlined pair everywhere,
  `AppIcons.attachPhoto` (a picture) and `attachCamera` (a camera): the
  attachment panels of Chat, the Workshop and Draw, Translate's card bar,
  beside its outlined microphone and copy icons, and OCR's Take photo and
  Choose image; the labels stay as they are (owner, 2026-11-25, XC-70.8 A).
- Settings › MCP servers leads the two built-in servers with their owners'
  logos, not glyphs: Context7's green badge and GitHub's mark
  (`McpServerLeading`; the SVG files are in `assets/brand/`, their notice in
  `assets/licenses/mcp-logos-NOTICE.txt`). GitHub's one-colour mark takes the
  row's icon colour, so it reads in both themes. A logo is drawn only for a
  server that is its gallery entry as reviewed (`mcpFromGallery`: the entry's
  own address and sign-in); any other server keeps its glyph
  (`mcpServerIcon`), whatever it is named, and so does one that keeps a
  built-in's gallery id at another address (a restored backup's), which Buddy
  treats as custom wherever trust is decided. The agent pages and the chat's
  Tools sheet still draw the built-in servers' glyphs (owner, 2026-11-28).
- The sparkle is `AppIcons.aiAction` / `aiActionOutline`, "AI does this": Scribe's Summarize, Format and Refine / Elaborate / Shorten buttons and the cloud read-aloud model's quick import. The Workshop is `AppIcons.workshop` / `workshopSelected`, the handyman (outline, filled while open), in its bar and side-bar button, its Tools tile, the agent and skill editors' Edit with AI, the agent picker's Improve from this chat and New agent → Describe it (owner, 2026-11-15, UNC-287).
- Keep section headings and their content separated by a blank line; use shared spacing tokens between UI sections.
- Section labels use `SettingsSectionLabel`.
- Provider Edit and Web access share key masking: at least 16 characters show
  first four and last four, including exactly 16 (owner-confirmed `>= 16`
  boundary, 2026-11-18, SET-43.6 B); 8–15 show only the last four after ••••,
  under eight show ••••. Missing keys remain distinct. Existing previews are re-masked
  from the key store without changing secrets. Chinese access tokens use 令牌;
  AI token counts keep Token. Browse models' filters with no results say No
  matching models, and Browse voices' says No matches (没有匹配结果; owner,
  2026-11-18, SET-45.2 A); speech tabs keep the field's 16 px horizontal inset.
- Card titles use the surrounding theme's `titleSmall` treatment.
- Settings values and model names use `bodyMedium`.
- Supporting metadata, API names, and URLs use `bodySmall` with
  `onSurfaceVariant`.
- Settings → General → Text size is the single base size for all app text:
  14 logical pixels by default, with the theme's role ratios retained. This is
  Material's body-medium size, more readable than the former 12.8 interface
  default without the density cost of a 16-pixel base. OS text scaling remains
  active. Content, controls and metadata share this scale. A compact (dense)
  list row's title, which the row would set at 13 px whatever the Text size,
  carries 13/14 of the body text itself, 13 px at the default: Add model's and
  Edit model's capability rows, Browse voices' names, Chat's outline rows and
  Draw's Provider details (owner, 2026-11-30, SET-57.1 A). Markdown takes the
  OS text size once: its lists, headings, quotes, tables, code, inline code,
  citation badges and math grow by the same multiple as its paragraphs where
  the OS scales text linearly, since Flutter already scales a widget span
  with the text around it; tooltips on them keep the OS size (XC-42).
  Android 14 and later scale large text by less than small text, and there a
  block grows by its Markdown's prose size's factor, not its own size's: at
  200 % a reply's paragraphs grow ×1.85 and its blocks, h1–h3 included,
  ×1.86, while h4–h6, plain text, grow by their own size's ×1.75; the
  Thinking panel's paragraphs, set smaller than the Text size, and its lists
  and quotes grow alike, ×2 (owner, 2026-11-11, XC-50.10, recommended
  option: the Markdown's outer text takes its prose size). Markdown
  headings are 32, 24, 20 and 16
  (h4–h6) pixels at the default Text size and keep that ratio to it at any
  other, whatever size the surrounding prose is set in. A numbered list's
  number ends the same gap before its text as a bullet leaves (13 pixels),
  in a column widened for a wider number, so "10." stays on one line. A
  list nested in a list item stops indenting where an item's text would
  keep less than 6 ems (six times the reply's text size) beside its bullet
  or number: from that level down, each item's bullet or number hangs in
  the column of the item it is nested in, and its text starts where that
  item's does, so a deep list never runs past the reply, at any width; the
  levels above it are drawn as before (CHAT-51 line 9). A list that opens
  its item's first line (`- - - text`, many levels on one line) draws its
  first item's marker beside that item's; a level that stops indenting
  would draw it on that marker, and draws none, so the line shows the
  markers that have room, then the text, and a copy still gives each level
  its marker (owner, 2026-11-26, CHAT-51.9 markers A). A quote nested in a
  quote or a list item stops indenting the same way: past the 6-em point
  its text starts where the level above's does and its bar is drawn over
  the bar of the quote above, or at the start of the item's bullet column;
  a list in a quote hangs its bullet or number into the room left of the
  quote's text, while that quote still indents only as far as its bar and
  padding (20 pixels), so a bullet stays clear of the bar. Lists and
  quotes nested in turn so draw every level up to the nesting limit: in a
  358-pixel reply (a 390-pixel phone) their levels 11 to 20 start their
  text in one place, 86 pixels wide, and in 20 quotes alone the 14th to
  the 20th start theirs where the 13th does, 98 pixels wide; the deepest
  drew a letter a line, then nothing but their bars (owner, 2026-11-26,
  CHAT-51.9 mixed depths A). A shared web page and its PDF stop at a fixed
  depth instead (§5, Bulk selection). Inside a quote or a
  list item, each paragraph or heading after the first block is a block of
  its own, 16 pixels below the block before it as top-level paragraphs are,
  and starts where the item's or quote's text does; a list after a
  paragraph in a quote starts on the line below it, as a list nested in a
  list item does. They were drawn on one line ("ends here.Its second
  paragraph."). A tight list's items, whose paragraphs CommonMark leaves
  unwrapped, and a quote or item that holds one paragraph are drawn as
  before; a shared page gives an item's later paragraphs its own paragraph
  gap, as it gives a quote's (owner, 2026-11-26, C).
- Tool names inside navigation buttons and Tools launcher tiles are part of
  those buttons and stay one line inside them. Navigation uses fixed 12-pixel
  labels and 24-pixel icons. The larger Tools launcher tiles retain their
  card-title weight: fixed 15.4-pixel labels at weight 600, with 30-pixel icons.
  These sizes do not follow the app Text size preference. Button geometry and
  grid column count adapt to actual localized labels and OS text scaling;
  never shrink, clip or wrap a tool name, except on the bottom bar or rail as below.
  A bottom-bar button is as tall as its icon and label need (56 pixels up to
  OS text ×2) and as wide as the widest label among the buttons the bar then
  shows, so the bar fits as many as it can: at OS text ×2 in English it is 76
  pixels tall, with Chat, Tools and Settings on a 320-pixel phone and five
  buttons at 568 pixels, and its highlight is a wide, short box (owner,
  2026-11-08, APP-17.3). The bar always keeps Chat, Tools and Settings: when
  even those don't fit at full size (iOS's largest text, up to ×3.12), each
  takes a third of the bar and a label wider than its button is drawn at the
  size that fits, as Lookup's headword is, while the others keep the full OS
  size. Navigation is the only place a tool name is drawn smaller: at ×3.12
  on a 390-pixel phone “Settings” is drawn at about ×2.7 and the bottom bar
  is 87 pixels tall (owner, 2026-11-10, APP-19.2). At first launch the
  saved bar is Chat, Draw, Call and Settings, which with Tools fills the
  five buttons a phone shows (5 × 64 pixels from 320 pixels); Translate and
  the Workshop wait in Tools with the other tools, the Workshop added in
  Settings › Navigation bar (owner, 2026-11-14), and a saved bar is kept, a
  new tool joining it hidden (owner, 2026-11-10, APP-19.1). The
  side rail keeps squares and shows the most that fit its height, each as
  large as the widest label among them: at OS text ×2 in English
  “Settings” sets 97-pixel squares, so a phone on its side keeps Chat, Tools
  and Settings (owner, 2026-11-10, APP-18).
  When three full-size squares don't fit at iOS's larger accessibility text,
  Chat, Tools and Settings share the rail's usable height equally in squares;
  only a label wider than its square is drawn smaller. The rail can become
  narrower, and other tools still wait in Tools. At OS ×2 and below this
  changes nothing (owner, 2026-11-10, APP-19.3).
  The rail is planned on the window without the on-screen keyboard and stays
  under it, as the bottom bar does in portrait, so a keyboard never changes
  its buttons or squares; only the page beside it gives way (owner,
  2026-11-11, APP-19.7). Why: planned in what Gboard left, the squares
  shrank below their icon and label and overflowed: 27-pixel squares under
  a 261-pixel keyboard at 914×411, 19-pixel ones under a 235-pixel keyboard
  at 640×360 (REG-237.15).
  The rail's grey runs the window's full height, under the status and gesture
  bars and across a side cutout, as the bottom bar's does, and meets the
  divider beside it end to end; only its buttons keep to the safe area
  (owner, 2026-11-11, REG-247.15, recommended option).
  Settings → Navigation bar lays out the same bar and offers + only for a tool
  whose own label still fits; a greyed + names its tool when tapped: “No room
  for {tool} on the bar — remove a tool first.” / “导航栏放不下“{tool}”——请先移除
  一个工具。”, true whether or not other tools still fit (owner, 2026-11-09,
  APP-17.5). When the bar holds only Chat, Tools and Settings, none of which
  can be taken off, and has room for no tool (a phone at very large text),
  removing can't help, so the grid's heading says “At this text size the bar
  has room only for Chat, Tools and Settings.” / “在当前文字大小下，导航栏只放得下
  “聊天”“发现”和“设置”。” and a greyed + “No room for {tool} on the bar at this
  text size.” / “在当前文字大小下，导航栏放不下“{tool}”。”; the tools stay under
  Tools (owner, 2026-11-11, SET-33.14). A tool in your bar list that the bar
  has no room for (the shell shows it under Tools) heads the page with its −,
  under “No room on the bar,
  so these are under Tools. Tap − to take one off.” / “导航栏放不下，这些工具显示在
  “发现”里。点击 − 可将其移出导航栏。”, so every tool has one place on the page
  (owner, 2026-11-10, SET-28). Ordinary icons otherwise use a fixed 24-pixel
  default, independent of the Text size setting and the system text scale;
  Convert's currency flags, drawn as text, and its painted marks are such
  graphics and keep their 20- and 24-pixel boxes (at OS text ×2 the flag had
  outgrown its box and showed only its top strip).
- Toolbar chrome is a deliberate exception requested by the owner: capability
  icons are fixed 18 pixels, with a 20-pixel folded icon. The model bar paints
  at compact content height (18-pixel icon, 1-pixel gap, scaled 0.9× status
  line and 4 pixels of padding: 35.6 pixels at the default); the capability
  (config) bar adds 3 pixels above and below its icons and status lights
  (41.6 pixels). Padded targets retain at least 48 pixels of hit/semantic
  height without growing the painted bar or hover/focus/ink highlight.
  Large app/OS text grows the content height, not the icons.
  Translate, OCR, Scribe and Lookup put the model button in their app bar's
  title: it follows the full system text, as Chat's does, rather than the app
  bar's 1.34× title limit, so at OS text ×2 it is 48.2 px with the larger text
  in every tool, and a bar whose button outgrows 56 px (Text size 20 with OS
  text ×2) grows to hold it (owner, 2026-11-11, UNC-212). It is capped at the
  room that keeps it centred on the bar (the window less twice the wider side
  and 16 px, at most 280 px), so a long name shows its end in the centre, as
  in Chat, with its tooltip and the picker naming it whole: 176 px for
  Translate, Scribe and OCR with its cards at 320 px (owner, 2026-11-11,
  XC-48), where “PP-OCRv6” shows whole. Where the right-hand buttons are the
  wider side (Lookup, or OCR with its cards, on the bar without Back) the bar
  still centres a title that reaches them, so there the button may also take
  those 16 px: 208 px at 320 px, and a longer name is still cut and scrolls
  to its end (owner, 2026-11-12, recommended option, UNC-226, made when
  OCR's Run again and Clear sat on the right of its bar; since 2026-11-23
  OCR's bar holds only Search). That scroll is for a model's name, whose
  end is its distinctive part: Buddy's own words in the button (Lookup's
  Dictionary only, Select model, Draw's Select image model) are drawn whole
  on their one line, smaller where the button's room is too narrow, as a
  centred top-bar title is (CALL-36.2), never cut: scrolled to its end,
  Dictionary only read “ctionary only” on a 320 px phone at OS text ×2
  (found 2026-12-01 by a page writer; `test/model_label_whole_test.dart`).
  Chat, Draw and Workshop keep at least 7 px between the painted config and
  model pills. Chat, Draw and the Workshop also separate the two action
  rows' 48 px targets by at least 2 px, reserving the header's extra height
  below the unchanged 56 px action toolbar. At the largest text the expanded
  config takes its
  natural height below that row (the header grows, about 15 px at Text size 20
  with OS text ×2) rather than scaling its 18 px icons down (XC-36.14).
  Chat's History, New, Incognito, Read, Search and Outline use their measured
  targets, not a device breakpoint: tighten the normal 4 px gaps down to 2 px
  before moving Incognito and Read onto the model line, beneath History and
  Outline respectively. Keep the model picker centred between them; mirror
  these columns in RTL. Draw shares the measured gap rule for History, New,
  Search and Outline; it has no Incognito or Read pair to relocate. The
  Workshop's top bar is Chat's too, with no title (owner, 2026-11-16):
  History (in its tool) and New session (+) on the left, its options bar
  centred in that row (folded to one Model settings button in a panel under
  600 px, as Chat's) and its model button centred under it across the whole
  window, and on a window wide enough to split, a Split view / Unified view
  button before Search and Outline. Where its Conversation/Changes tabs head
  the page below (a window under 900 px, or the unified layout), they sit as
  far below the model button's label as that label sits below the options
  bar, as drawn (owner, 2026-11-17): from the unfolded bar's cells, or the
  ink of the folded button's icon (the candlestick fills rows 4 to 20 of
  its 24-unit grid, the same in the icon font on every platform), to the
  label's line, and from that line to the tabs' outline. The text font's
  own air inside its line (Roboto, SF, Segoe or a Chinese font) is left as
  it is. At the default text that is 34.3 px on a phone and 25.2 px with the
  options unfolded; 30.8 and 20 px at Text size 20, where the header's
  empty 1.5 px foot under the model's target goes to the tabs.
  `ToolHeaderBars.configToModelPill` and `modelPillToEnd` give the room.
  Below the tabs only their target's 4 px past the outline remains: an
  open Search bar sits 8 px under the outline and the conversation's first
  message 16 px, and on the Changes tab the Profile/Skills tabs 8 px and the
  first card 16 px under them, every layer 16 px in from the sides, as the
  layer rule (§4) has it; the wide layout's Changes pane follows the same
  rule under the top bar (2026-11-24; the row's old 8 px under the tabs,
  kept so that every short window kept its room, is gone, and a short
  window has that much more).
  Chat's header, and the gap above the model, are unchanged. Why: the tabs
  were 33 px below the label, 7.8 px more than the label below the unfolded
  options (29.5 against 20 at Text size 20); on a phone the ink read 38 px
  above the label and 37 below, now 38 and 39. An extra
  Back action participates in the same measurement. Call's Back, History,
  New, Tips, Search and Outline follow it too, measured on the bar less any
  cutout or side navigation bar: where they have no room 4 px apart (under
  320 px on its page from Tools) the gaps tighten to 2 px, and under 312 px
  New and Tips move to the title row, New under Back (History on the tab)
  and Tips under Outline, the title between them; that row is then a
  button's 48 px tall, taken from the body (owner, 2026-11-11, CALL-37,
  recommended option). Chat and Draw fold their
  config below 600 px of actual panel width, after accounting for the shell
  rail. Constrain the config to the primary targets' free interval even in
  expanded mode.
  Centre the config pill on the panel when possible, otherwise within the
  non-overlapping free space.
  Why: narrow windows must retain every action without overlapping targets,
  shrinking their touch areas, or losing the model selection control.
  Chat and Draw's no-model setup regions scroll vertically within the height
  left above the composer, including with the keyboard open; where that height
  is under three lines of conversation, the setup scrolls with Chat's message
  box or Draw's prompt box as one page instead (below). Retain their icon,
  padding, full copy and setup action; centre the card when it fits.
  Why: setup instructions and their destination stay reachable on small phones
  without hiding the keyboard or redesigning the chosen empty state.
  Chat keeps its message box, with its notes and the 8 px gap above them,
  below the conversation while the conversation keeps at least three lines of
  its text (plus the list's padding) above it. On a window too short for that
  (a phone on its side, even at the default text; large text; a phone
  keyboard) the conversation and the box scroll as one page that opens at the
  box, with the whole conversation above it, so nothing overflows at any
  window or text size, Text size 20 included; a box taller than the page
  shows its foot first. The box keeps its focus, draft, attachments and a
  recording as it moves between the two, and while it has the focus a
  keyboard that opens shows its foot. Search, Outline and Scroll to latest
  message move through the page, and a streaming reply is followed with the
  box in view. When the box grows or shrinks in the page (its + menu, the
  recording row, dictated or typed lines) while the page shows its foot, or
  while it has the focus and is in view, the page keeps its foot at the
  window's foot, and a box that grows out of the room below the conversation
  joins the page with its foot shown; a reader who scrolled away from the box
  stays where they are, and Scroll to latest message shows whenever the
  page's end moves below the window without a scroll while the page isn't
  following it (REG-235). A chat not started yet places its greeting or setup
  the same way (owner, 2026-11-08, CHAT-31.4: the rule OCR's result follows,
  TR-27.4). The Workshop's conversation and its message box, with the box's
  notes and gap, follow the same rule, and so does its hint before a session
  starts (AGT-31.10). So do Draw's pictures and its prompt box, with the box's
  notes and the 8 px gap above them: a short window opens at the prompt box
  with the pictures above it, and a canvas with no pictures yet places its
  greeting or setup the same way (owner, 2026-11-10, DRAW-28.1). In that one
  page Chat's and Draw's greeting or setup sits at the page's foot, just above
  the box, with no gap below it, so on a 568×320 phone on its side with
  three-button navigation (its bar at the side) the greeting shows in the
  strip under the top bar; with gesture navigation the bar at the bottom
  leaves that strip too short and the greeting is a scroll up; a window with
  room keeps it centred (owner, 2026-11-11, REG-247.22, recommended option).
  Without a model, where that strip can't show the setup's last button,
  Providers & models, whole, the model row folds away as it does with the
  keyboard up (in Chat the app's name where the model would be, Incognito and
  the read-aloud status; in Draw its Select image model button: none of use
  until a model is added; Chat's agent button stays in the top bar) and the
  page stays one page while it is folded, even where the room it frees would
  hold three lines, so the button shows whole above the box with either
  navigation (at OS text ×2 with gesture navigation, up to about 568×326 in
  English and 568×330 in Chinese, the toolbar left still covers its top), the
  rest of the setup a scroll up; with a model nothing folds for it (owner,
  2026-11-12, REG-247.22, recommended option; `test/r33_side_test.dart`,
  320-480 px tall). Where nothing folds (taller windows, and beside the side
  rail, 640-915 px wide on a phone on its side, with either navigation and
  the bar on either side) the setup has its own box between the top bar and
  the message box: centred where it fits, and where it is taller than its
  box it shows its foot first, Providers & models whole just above the
  message box and the icon and title a scroll up, as in the one page; with a
  model nothing changes (owner, 2026-11-13, REG-247.40, recommended option;
  `test/support/reg247_40_sweeps.dart`, run by
  `test/r37_side_reg247_40_{chat,draw}_{en,zh}_test.dart`). Draw's +,
  microphone and Generate sit beside the field at its foot, so all three
  show when the page opens there above the keyboard; Chat and the Workshop
  keep their centred buttons (owner, 2026-11-10, DRAW-28.2). Why: at
  568×320 with the largest text the box ran 43 px under the bottom bar and no
  conversation showed; with Search open, the box focused and a file attached,
  the Workshop's conversation ran 54 px past a 320×568 phone at Text size 20;
  Draw's fixed column left its pictures 25 px at 568×320 and none at OS text
  ×2 with Text size 20, where it ran 19 px (en) and 23 px (zh) past the
  window, and with the keyboard up on a 320×568 phone at ×2 it ran 50 px (en)
  under the keyboard (175 px at Text size 20); one page cuts nothing. At
  568×320 opening + put the field 17.5 px under the window's foot and the
  menu's close button on the bottom bar before the page followed the box
  (REG-235).
  In Chat, Draw, Call and the Workshop, Scroll to latest message
  stays hidden while the conversation's strip is shorter than the 40 px button,
  its 16 px bottom margin and two lines of the list's own text at the current
  app and OS text sizes, plus any bottom system inset that overlaps the list.
  The button stays 16 px above the list's visible bottom: above a system bar
  when the list reaches under it, with no extra gap where the composer, Call's
  controls or the shell's bar already keeps the list clear. The overlap is
  measured in the window, so a consumed SafeArea inset is not counted twice.
  It returns as soon as the strip is tall enough; scrolling still reaches the
  end while it is hidden. This is an exception to
  showing it whenever the page's end is below the window, beside the existing
  keep-off-the-header rule (AGT-38.18 A, owner, 2026-11-12, recommended option).
  Why: wide Workshop Search with the keyboard up left a 74 px strip at 914×411
  and 900×400 (70 px once Search sat 8 px under the top bar, the layer rule;
  82 with the 36 px search box, 2026-12-01),
  and the button covered the only reply line.
  The composer's field is at least a button tall with its line centred
  there, so a line that fits sits on the buttons' centre (the hint at the
  default text, in Chat and the Workshop as before). Draw's hint shows
  whole while its box is empty (two lines in English at OS text ×2); at the
  first letter the field drops to the typed text's height, so one typed
  line sits on the buttons' line (7 px above their centre at ×2, where the
  line with its padding is taller than a button), and the box grows back
  when cleared (owner, 2026-11-11, REG-247.5). Why: the hint sat 3.5 px and
  "A fox" 4.6 px below the buttons' centre at the default text, and at ×2
  the field kept the hint's 84 px after typing, "A fox" a line above
  Generate; the box gets 42 px shorter at the first letter there (5 px in
  Chinese, whose one hint line is taller than a typed one) rather than cut
  the hint (XC-45.12).
  In the narrow Workshop the Conversation/Changes row joins that page too in
  a window too short for it, three lines and the box: everything below the
  toolbar scrolls as one page, the row first (the options and model bars are
  in the top bar, as in Chat, and the "Working on…" line over the box, where
  Chat's notes are; owner, 2026-11-16). A new session's page opens at its
  top, the row whole below the toolbar, also after the window turns (owner,
  2026-11-15: "Open scrolled to the top, so the options bar shows", when the
  options bar was still in that page); a tap on its box or a key typed in it
  shows the box whole, so nothing is typed into a box out of view. A session
  with replies (opened from History, or after the window turns) opens at its
  latest reply and the box, as before; scroll up to reach the row (owner,
  2026-11-15). The
  toolbar and an open search bar stay above it, and Scroll to latest message
  keeps off the row. The Changes tab follows the conversation's rule at its
  own height: its Profile/Skills tabs, the proposal and its buttons scroll
  below the row as one page from the top, so Conversation
  stays in reach; its note before a proposal, and the setup note when no
  model can use tools, scroll with them the same way. A roomy window keeps
  them above the conversation as before (owner, 2026-11-09, AGT-31.11). Why:
  on a phone on its side at OS text ×2 the header rows and the row took 236
  of the 240 px below the toolbar, leaving the conversation and the box 4 px;
  at Text size 20 they cut the row by 28 px.
  The narrow Workshop folds its model row, as Chat's, and its
  Conversation/Changes row with it, while any field of its conversation (the
  composer or Search) has an on-screen keyboard; the options bar stays in the
  toolbar, and the model row and the tabs row return when the keyboard
  closes. While
  that keyboard is Search's, the message box, its notes and the gap above it
  fold too, and come back with the draft and attached files as soon as Search
  or the keyboard closes; the box stays while it has the keyboard itself
  (scrolling with the conversation as one page where three lines don't fit
  above it, as above), and Send, Stop and + are out of sight while a search
  is typed (owner, 2026-11-08, AGT-31.7). An on-screen keyboard is an IME
  inset more than
  96 dp above the bottom system bar; a hardware keyboard, with or without
  the IME's own strip (Gboard keeps a 48 dp one), folds nothing (owner,
  2026-11-08, AGT-30; AGT-30.1, 2026-11-11). Search's up and down arrows
  count as part of the field for the tap-outside rule, so the box or search
  field keeps the focus and the keyboard while they step (AGT-31.13). Chat,
  Draw and the wide Workshop
  fold their header rows (their model row, Chat's with Incognito and the
  voice status) while an
  on-screen keyboard is up for the box or Search in a window too short for
  the whole header, three lines and the box, and the toolbar too where the
  folded header still leaves the box's field cut; the narrow
  Workshop folds its toolbar the same way once its rows have folded. While
  Search has the wide Workshop's keyboard, its bar stands in for the box,
  which folds with its notes as in the narrow layout, and Search keeps its
  arrows and Close where the toolbar folds; Changes stays beside the
  conversation. At 914×411 (a phone 900 dp or wider on its side, Gboard's top
  at 150 dp) the box's field sits at 95-116 dp and Search's at 32-80 dp,
  where both were under the keyboard (168-189 and 227-275 dp); a 1280×800
  tablet with a 370 dp keyboard keeps the whole header (owner, 2026-11-11,
  AGT-36). And
  where even that leaves the field cut (568×320 at OS text ×2 and Text size
  20), the 16 px gap under Chat's, Draw's and the Workshop's box folds last
  and its hint keeps to one line; all return when the keyboard closes
  (coordinator, 2026-11-10 and 2026-11-11; the
  owner may overrule: on a phone on its side Gboard's 210-261 dp left
  Chat's header the whole window and no box, Draw's box was wholly under
  it). The fold goes by
  the window's height alone, so a roomy portrait phone (390×844) keeps
  them, but a small one folds too: with a 300 dp keyboard Chat's and Draw's
  model row folds at 320×568 already at OS text ×1, and at OS text ×2 and
  Text size 20 the toolbar of Chat, Draw and the Workshop too. Translate
  folds its language bar the same way while an on-screen keyboard is up for
  a field in its list (a card's or Search) and the page is too short for the
  toolbar, the bar and one line of that field with the list's 8 px top
  padding, and its toolbar too where that still leaves the field cut: at
  640×360 with a 235 dp keyboard both fold and the list gets the whole 97 px
  above it, the typed line whole; at 914×411 with 261 dp only the bar folds
  and the list keeps 66 px; a portrait phone and a hardware keyboard fold
  nothing, and a bar heading the list (REG-242) scrolls with it instead;
  both return as the keyboard closes, Back staying the system gesture
  meanwhile (owner, 2026-11-11, recommended option, TR-29). The Agents
  screen folds its toolbar and tabs, and hides its New button, while an
  on-screen keyboard is up for the Agents, Skills or Workshop search in a
  window too short for the toolbar, the tabs, the search row and one row:
  at 640×360 (250 dp keyboard) and 914×411 (261 dp) the field is whole
  above the keyboard, where it was wholly or two-thirds under it; there is
  no Back, Import or tab switch until the keyboard closes, and a portrait
  phone (411×914, 300 dp) and a hardware keyboard fold nothing (owner,
  2026-11-11, recommended option, AGT-38.3). Likewise, while
  an on-screen keyboard leaves a picker sheet below its 200 px minimum, its
  drag handle folds, and the model picker's title and group chips with it,
  its field compact at the sheet's top and the results scrolling under it,
  so a result can be read and picked while typing (XC-41.21). In a
  window short enough for the one page above, the fold comes first, and the
  header rows and the row rejoin the page when the keyboard
  closes. Why: at 320×568 with the largest text size, the header would leave
  the composer no room, and with it folded the box's wrapped hint still left
  Search's matches 6 px in English (154 px with the box folded too); at
  360×640 the Workshop's header left Search's
  matches none. While Search is open in a window too short to show a line of
  the page under its bar (a phone on its side), Chat and Draw fold the model
  row, and the toolbar too if still needed, and the Workshop its toolbar while
  Search has the on-screen keyboard; the bar then has its own Close, and all
  return when Search or the keyboard closes (coordinator, 2026-11-11; the
  owner may overrule: at 568×320 Search's bar left Draw's and Chat's page
  0-13 dp, and with Gboard up the field was under the keyboard). When the
  page then grows (the keyboard closes), the current match is shown again
  unless the reader has scrolled since or is typing in the message box, so a
  match found with the keyboard up isn't left above the page under the bar
  (coordinator, 2026-11-11).
- Circular go actions explicitly pair `primary` fill with `onPrimary` ink;
  `PrimaryActionButton` supplies the 24-pixel glyph and minimum 48-pixel target
  for Weather and Look up. Do not inherit neutral IconTheme
  ink on a filled action or recolour the already-paired agent avatar.
- General → Theme offers System (default), Light and Dark, persisted before
  the app opens. Call deliberately retains its dark canvas, and everything on
  it uses Call's dark roles (`AppColors.ink`, `secondaryText`, `error` and
  `accent` of `Brightness.dark`) in every theme: the feedback chips and their
  panels, the US/UK Hear chips, the inline error and its action, the
  Replay, Read and Hear again pills, which share one idle look, and the
  transcript's search bar and Scroll to latest message (CALL-35). Sheets
  raised over it follow the app theme. Why: the light theme's roles are
  near-black on black (owner, 2026-11-06).
- Every setting on General (Theme, Font, Text size, App language, Download
  from, Title model and its Clear, Enter key, Modifier key), Voice & speech's
  Dictation, Live STT and Read-aloud models, Voice (the shared voice picker,
  Call's Voice tab too), Speaking speed and Recognition language, the
  Navigation bar (each + and −, and a drag's new order) and
  Web access's engine order and each engine's Endpoint override switch and
  address apply at once and save behind it. A save that fails puts the
  stored value back and shows the error “Could not save the setting.” /
  “未能保存该设置。”, kept in Notifications (owner, 2026-11-08, SET-27.1; the
  rest of General and the model rows since the ninth review, SET-29; the
  Navigation bar since the tenth review, SET-33 line 13; Web access since the
  seventeenth review's fix round, SET-42 line 8; the Voice and Call's Voice
  tab, owner, 2026-11-28, SET-54.15 A). Why: what the screen shows is what
  Buddy uses next time.
- General → Font picks the app's font from the device's installed families
  (owner, 2026-11-14, owner request 4; one picker since the owner's redesign
  the same day): the theme's every text role, the `AppTypography` roles
  (which take the theme's family and fallback rather than naming their own)
  and Call's dark canvas draw in it, with the system CJK list
  (`AppTypography.cjkFallback`) after it, so Chinese in an English UI still
  shows. On Linux a desktop's Latin fonts come between them (Noto Sans,
  Ubuntu, Cantarell, DejaVu Sans, Liberation Sans, Arial:
  `AppTypography.linuxLatinFallback`): Roboto, the platform family Flutter
  names there, is rarely installed, and the Chinese font then drew English
  with its full-width ’ “ ” (“Buddy’ s”). So English draws as on the
  desktop, and “ ” in Chinese narrow, as on every other platform, whose own
  Latin font comes first (owner, 2026-11-23, A). There is one Font row and one picker, the app's searchable sheet:
  **System default** first (the platform's typography), then the families
  that can draw the app's language A→Z, each name drawn in its own font, the
  current one ticked: in English those with Latin letters, in Chinese those
  with Chinese letters (`SystemFont.supports`; every platform's listing
  reports both). Hidden families (a leading `.` or `@`) and emoji, symbol
  and icon fonts are left out. When the app's language changes (App
  language, or the system's language while App language follows it,
  including a change made while Buddy was closed, checked once at start-up
  without holding the first frame) to one the chosen font can't draw, Font
  goes back to System default and one saved
  warning says so in the new language — “{font} can't show Chinese, so Buddy
  switched to the system default font.” / “{font} 无法显示中文，已改用系统默认
  字体。” (English likewise) — whose whole message, in Notifications, opens
  General (`fontLanguageGuardProvider`). Code (Markdown's code font, the web-search
  endpoints' `monospace`, the agent diff's `DroidSansMono`), flag emoji, icon
  fonts and the Share page's exported HTML keep their own fonts: the export is
  read on other devices,
  where this device's font may not exist. Japanese text keeps the Japanese
  fonts through `AppTypography.japanese`, which names their family rather
  than only a fallback (a style merged over the theme keeps the theme's
  family in front, so a chosen font with Chinese letters drew Japanese in
  Chinese letter forms): Markdown's Japanese runs, Japanese translations, and
  in a Japanese dictionary entry its headword and each sense, example and
  phrase with kana; the card's own labels (section titles, numbering,
  part-of-speech tags) keep the chosen font (font check, 2026-11-14). The
  name is stored as `ui.font` and carried by backups like the other `ui.*`
  settings; a stored font this device doesn't have (uninstalled, or restored
  from another device) is kept but not applied, a language switch leaves it
  alone, and the row says Buddy uses the system default. The retired font
  for Chinese (`ui.chineseFont`) is never backed up and is removed when the
  font setting loads. The device's fonts are read once per run, and again
  when the picker opens and when Buddy returns to the foreground while a
  stored font is missing, so a reinstalled font is listed and chosen again
  then, and the same when a listing that had failed succeeds; one that can't
  draw the app's language is then set back to System default with the same
  warning as a language switch (REG-263 line 16). The engine may still draw
  it in a fallback until Buddy restarts (Windows keeps the font set it loaded
  at start, and fontconfig rescans at most every 30 s), which the guide
  says. Why: Buddy's text should read in the font the user reads best, and
  a chosen font must never leave the app's language to whatever fallback the
  platform picks.

## 4. Spacing and layout

- Use `AppSpacing` tokens. The base rhythm is four logical pixels.
- **The layer rule** (owner, 2026-11-24: "we should have consistent paddings
  between each layer"). A screen stacks up to four layers: its top bar (one
  line, as OCR's, or two, as Chat's) or title bar; a control row under it
  (Translate's language pickers, Convert's tabs, the Workshop's
  Conversation/Changes tabs, the field of Weather, Lookup and Saved words);
  Search, when it is open; and its content (a conversation, cards, recents, a
  list). Not every screen has all four. Measured on what is drawn (an
  outline, a fill, a row's highlight) at the default text size:
  - the top bar to the first layer under it, a control row or Search: 8 px
    (`AppSpacing.sm`);
  - between stacked layers (a control row to Search): 8 px;
  - the last layer, or the top bar when there is none, to the first content
    item: 16 px (`AppSpacing.md`). In a conversation (Chat, Draw, Call, the
    Workshop) that is the first message's fill, or a reply's first line,
    not its row's box: the list's top padding takes off the first row's own
    top margin (`FollowingListView.leadingMarginOf`: 8 px for a prompt
    bubble or a Call reply, 16 for a Chat or Workshop reply's block), so
    the whole conversation sits 8 px higher than it did and the gaps
    between messages are unchanged (owner, 2026-11-25, REG-312.6 A);
  - 16 px sides for every layer and the content, except the Settings form
    pages' 24, Call's transcript (CALL-36.6) and the tabs of Call's Options
    sheet, which keep 8 px sides so the five share one row from 360 dp
    (REG-184 A) while its title and rows are 16 px in (owner, 2026-11-27,
    CALL-54.4 A);
  - content starts at the top; no list is built bottom-up. Time-ordered work
    (Chat, Draw, Call, the Workshop, Translate, OCR, Scribe) runs oldest to
    newest, the newest at the bottom beside its composer or add card, and
    opens on the newest when it overflows, except Translate, which opens
    where it was left (TR-27.5; at the top the first time), and Scribe,
    which opens at the top (owner, 2026-11-24, LAYOUT-1 A); recents,
    libraries and notifications put the newest at the top. An empty screen
    may centre its greeting or first card;
  - Search, when open, keeps its place between the control row and the
    content rather than scrolling with the cards, except in a window too
    short for it (under 360 px of list; AGT-33.7).
  A sheet's bare title plays the top bar's part: under it a Search or a
  control row stands 8 px, and content that follows it with neither between
  stands 16 px, as Convert's Category and Unit sheets and Weather's Air
  quality source do (owner, 2026-11-25, XC-70.1 A). Call's Options sheet
  follows it too: its tabs 8 px under “Options”, and each tab's first row (or
  Free talk's greyed note on Models) 16 px under the tabs (owner, 2026-11-27,
  CALL-54.4 A), the Speed tab's “Speaking speed” line too, with no exception,
  in that tab's own 24 px sides and bottom (owner, 2026-11-28, CALL-55.4 A).
  A voice list's loading spinner and its “No voices imported for this model
  yet. …” line take the first row's place, in Call's Voice tab (16 px under
  the tabs) and in Voice & speech's Voice sheet (16 px under its bare
  title): 16 px in, at the start of the line, never centred (owner,
  2026-11-28, CALL-55.1 A).
  A line over kept
  content with its button (Weather's refresh error and missing-unit line,
  with Retry) is one layer: a box holding the text and the button as drawn
  (its highlight's box), each centred in it, as tall as the taller; the
  whole box stands 8 px under the control row (every control in it) and
  the content 16 px under the box, and the button's 48 px target, centred
  on the button, reaches past the box into the gaps, as a chip's does
  (owner, 2026-11-27, TOOLS-50.4 A; WX-RETRY note: "the error text and
  the retry button is considered as one layer ... the whole layer keep a
  8px gap with city box and get weather button, not just the text").
  The picture text sheets
  (the OCR tool's Detected text, a Translate picture's Translated text; one
  builder, `PictureTextSheet`) stand Copy and Read's highlight boxes 8 px
  under the title and the text box 16 px under them; their 48 px targets
  reach past the boxes, into the title's own room above (owner, 2026-11-27,
  XC-71.14 A). Their 8.5 px inset from the column stays: the icons line up
  with the text inside the box.
  Owner decisions that set their own distances stay: the Workshop tabs below
  the model label (2026-11-17), the search row of Agents, Skills and MCP
  servers (UNC-292 B; it shrinks with the 36 px box, below), a
  picker sheet whose header has buttons keeping
  their 48 px touch row above Search (LAYOUT-3 A), and the Share screen's
  list (CHAT-33.4). The tests
  `layer_spacing_*_test.dart` and `call_options_layer_test.dart` render every
  screen this covers with real fonts at 1920×1080, 1280×800 and 390×844 and
  check these gaps.
- **One search box** (owner, 2026-12-01: "I noticed the search box in
  different tools have different height, we should fix that", and "in the
  search boxes,maybe we should all use the same text "search" instead of
  "search the conversation""). Every box a user types into to find
  something is the shared `SearchBox` (`lib/ui/widgets/search_box.dart`):
  Lookup's word field, Weather's city field, the list searches
  (`HistorySearchField`: Translate, the OCR tool, Scribe, Saved words and the
  Chat, Draw, Call and Workshop History drawers), the Agents, Skills and MCP
  servers search rows, the model, font, skill, MCP server, currency and
  Workshop session pickers, a chat's Skills and MCP tools sheets, Browse
  models, Browse voices, Backup's history picker and the find bar of a
  conversation or a code panel (`FindBar`). It is 36 px tall at the default
  text size (owner, 2026-12-01, BD-SEARCH-HEIGHT C: "36 px for every box",
  with their note: "make sure our layers pading rule still works"; it was 48
  for a day), the list searches' height by XC-40's rule; larger text grows
  it, keeping 4 px above and below the line ("a 36 px minimum height instead
  of a fixed one, with 4 px (`AppSpacing.xs`) above and below the line",
  owner, 2026-11-08, XC-40 A): 38 px at Text size 20. A hint that wraps
  between words onto a second line grows it while it shows (XC-50.14,
  XC-73.1). One look: the theme's outline (10 px corners), no fill, a 20 px
  magnifier (Lookup's and Weather's, TOOLS-39.1) in a 48 px slot, the content
  text and a secondary-text hint. Its hint is “Search” / “搜索”
  (`commonSearch`), one word, which fits one line; only a box that asks for
  something by name keeps its own: Lookup's “Word or phrase” (TOOLS-30.2 A)
  and Weather's “Enter a city”. A picker sheet folded by an on-screen
  keyboard on a phone on its side keeps its hint on one line (XC-41 line 21);
  the box is 36 px there too (it was 40 there beside the 48 px boxes).
  A box's own buttons are drawn at its height or less, laid out as drawn, so
  the box and its row stand by their outlines under the layer above and over
  the content (the layer rule, above), and each keeps its 48 px touch
  target, centred on what is drawn, reaching past the box into the gaps
  around it (`ReachingTarget`; the page round them is a `ReachScope`, which
  gives those gaps' taps to the target): Lookup's Look up and Weather's Get
  weather, round and square at the box's height, 36 px circles at the
  default text size; the clear × in their boxes (24 px); the find bar's
  steps and Close, the theme's 32 px icon buttons in 48 px wide slots; and
  Browse models' Show all in the box, a pill as tall as its label and its
  Material padding (36 px in English, so the box is 36; 37 in Chinese, whose
  line is 1 px taller, and the box with it, since a pill keeps its padding,
  owner, 2026-11-15). The rules that allow it: “A minimum 48 px
  hit/semantic target is not a 48 px painted control” and “Extra hit space
  belongs outside the painted shape” (§2), as Weather's Retry's target
  “reaches past the box into the gaps, as a chip's does” (TOOLS-50.4 A) and
  the card lists' +
  (XC-72.2 A); a screen reader reads each as one node its target's size.
  Where another target stands in a gap, the reach stops at it, so no two
  targets overlap (§2's capped reaching targets): over Weather's line above
  a kept report (a refresh's error, a missing unit) Get weather's and the
  clear ×'s reach 4 px down and Retry's, centred on its 40 px button or
  taller, at most the other 4 of the 8 px gap; a find bar's steps under the
  Workshop's Conversation/Changes tabs reach up only to their targets' end,
  4 px, and a code panel's up only to its header's touch row, 4 px: each of
  these is 48 × 46 px. The
  Agents, Skills and MCP servers search rows shrink with their box (UNC-292
  B's row): 8 + 36 + 8 = 52 px. Measured before, at 390 and 1280 px in en
  and zh: the list searches were 36 px, the dense outlined boxes (the Agents
  rows, the pickers, Browse models, Backup, the find bar) 48 and Lookup's
  and Weather's 53, growing three ways (38, 54-56 and 62 at Text size 20);
  then all 48 at Text sizes 14 and 20 (2026-12-01; Browse's with Show all in
  it 56); now 36 at Text size 14 and 38 at 20, the layer rule's 8 px above
  and 16 px below (8 over a control row) unchanged on every screen with a
  box, in English and Chinese. `test/search_box_height_test.dart` reads
  every box in its screen, and that no other field in `lib/` draws a
  magnifier of its own; `test/search_box_layers_test.dart` the gaps around
  each at 390 and 1280 px, Text size 14 and 20, en and zh; and
  `test/search_box_targets_test.dart` each target's size, its taps and that
  it covers no other target.
- The card lists of Translate, the OCR tool and Scribe follow the layer rule
  (DESIGN.md §4; owner, 2026-11-24): the language pickers or Search 8 px
  under the top bar and Search 8 px under the pickers, the first card 16 px
  under the last of them (or the top bar), and 16 px sides, foot and card
  gaps. The round "+" under Translate's and Scribe's cards is placed by its
  drawn 40 px disc: 16 px under the last card (or the last layer, when Search
  lists no card) and 16 px over the list's end, its 48 px target, centred on
  the disc, reaching 4 px into those gaps, as a chip's does; a greyed "+"
  keeps that place, so it never moves as it greys, its ring alone then about
  22.7 px from the card (owner, 2026-11-28, XC-72.2 A). Each list is read
  down, oldest first.
- Settings sections stack vertically and own their scrolling through the
  existing parent screen.
- Provider cards use `AppSpacing.sm` between siblings; so do the speech
  page's model cards, Unused models on disk included (owner, 2026-11-11,
  SET-33.4, recommended option). The OCR models section has its own Unused
  models on disk under its card, drawn by the same `UnusedModelCards`: every
  OCR package on disk the catalog no longer offers, the retired PP-OCRv6
  medium package as Replaced by PP-OCRv6, each with a Delete that asks first
  and offers the shared Undo; nothing else deletes them (owner, 2026-11-24,
  request 17, REG-310).
- Voice & speech's read-aloud cards (Read-aloud model, Speaking speed, Voice)
  are `AppSpacing.sm` apart whichever model reads: a Deepgram model, which has
  no Speaking speed card, leaves one gap, not two (owner, 2026-11-30, SET-57.3
  A).
- A model list that can't be read (the speech and OCR catalogs, and both
  Unused models on disk lists) says "Could not load models. Please try
  again." with Retry under it, which reads that list again; the message
  stays while it reads. The OCR models' Unused models on disk list says so
  too, under its card, where it showed nothing (owner, 2026-11-25, SET-49
  line 4 A), where the list's heading would stand: 16 px under the PP-OCRv6
  card, 24 px when no card shows (owner, 2026-11-27, SET-52.7 A). The speech
  list's failure keeps its spacing.
- Model-row action semantics name their target (Download {name}, View details
  for {name}, Delete {name}, Resume {name}, Discard/Pause/Stop {name} download),
  including OCR and unused packages and the language and cloud speech model
  rows (Tags for {name}, Edit {name}, Remove {name}; owner, 2026-11-18,
  XC-68.4 A), without changing visible tooltips. Empty
  unused-model headings disappear during Undo and return with restored rows;
  section headings after loading/errors use 24 px, or 16 px after a real card.
  Installed and unused model confirmations share Delete {name}? / the eight-second
  Undo and downloaded-file deletion explanation / Delete (owner, 2026-11-18).
- An on-device model card (speech and OCR) narrower than 600 px puts its
  controls (Installed, Delete, Resume, discard, details, the unsupported
  sentence) on a right-aligned row under its name and summary, as it does
  while downloading, so the text gets the card's width and breaks only between
  words; wider cards keep them beside (owner, 2026-11-11, SET-30, recommended
  option). That row's right inset is the side controls' 8 px, so every card's
  details button is in one column in every state (owner, 2026-11-11,
  REG-247.13, recommended option). An Unused models card's end padding is that
  8 px too, so its Delete ends in the same column (owner, 2026-11-18,
  SET-45.4 A). While the controls are under the text, the name and summary
  keep 16 px from the card's right edge, as from its left;
  beside them they keep 8 (owner, 2026-11-12, REG-249.6, recommended option).
- A finished on-device model download reads Installing…, with nothing to
  stop, until the model's new files are checked and its list read again, so
  no row offers a download for a model just installed (the speech cards,
  since `17fa2ffa`). For PP-OCRv6 the OCR tool and Translate read the same,
  and "PP-OCRv6 downloaded and ready to use." shows only once it reads
  Installed (owner, 2026-11-30, SET-57.6 A).
- An on-device model's details sheet (its eye button) is a list of its
  facts: the name, the summary and a divider, then labelled rows (Size; Mode
  for a speech model; Languages as text, joined as the app's lists are, not
  chips (owner, 2026-11-20); License; Notes; an OCR model's Files, Path and Source), and for a
  speech model a divider and its Strengths and Limitations (owner,
  2026-11-20, MODEL-1 B; no link to the model's card). Its words follow each
  model's own card, checked 2026-11-20 (MODEL-2 A): no figure the card
  doesn't give, the languages it names, and the license in its own row, not
  in Notes. The rows share one label column as wide as their widest label at
  the current text size, 12 px before the values, which start 92 px in at
  least: nothing moves at the default size, and at a large Text size a label
  neither splits inside a word ("Language" / "s") nor touches its value
  (owner, 2026-11-30, SET-57.2 A). The column takes at most half the row; a
  label longer than that wraps between words, and a word longer than that is
  drawn smaller (§7).
- On a provider card narrower than 600 px, as on a phone, each language or
  cloud speech model's buttons (Tags, Edit model, Remove model; the cloud rows
  have no Tags) sit on a right-aligned row under its name, API name and tags,
  so the names get the card's width and break only between words, the
  on-device model cards' rule; the buttons keep their 48 px targets, and wider
  cards keep them beside the name (owner, 2026-11-12, SET-34, recommended
  option; the cloud speech rows, owner, 2026-11-13, SET-36.2, recommended
  option).
- A search engine card keeps its status pill beside the name and
  subtitle, all pills one width at one right edge; where a word of the name or
  subtitle would not fit beside the pill, the pill moves under them, and the
  API keys and Endpoint override badges shrink to their own text where a word
  of their label would not fit beside the shared width. The pill's width and
  each word are measured in the font they are drawn in (owner, 2026-11-11,
  SET-32, recommended option).
- The Settings hub's rows keep their existing 16 px horizontal inset inside
  either side system bar; no-bar and portrait spacing stays unchanged (owner,
  2026-11-18, SET-43.7 A). Its first row starts 16 px under the top bar, as
  every page's first item (the layer rule, §4). The hub's scroll viewport
  still spans the side system strip, so drags there scroll the page
  (CHAT-37.1 A); only the rows
  gain the inset, without adding the bar twice. Chat, Draw and Workshop options lists stay 8 px
  below the top system bar and above the bottom one, shortening and scrolling
  where needed without changing row heights, width or selection reveal
  (XC-65 A). Their scrollbars use only the list's own padding, not the window's
  system-bar padding (APP-26.2 A, separately chosen). Every dropdown list
  keeps the same 8 px, and keeps it from the app's bottom bar and an open
  keyboard too (owner, 2026-11-18, IMP-57 A; §5 Choosing from options).
- Settings rows keep a 72 px floor on every Settings page (owner, 2026-11-27,
  SET-51.17 A, the rule XC-61.4 A and XC-66.1 A set for Agents and Skills;
  SET51.17-SCOPE B, every page's rows with a grey line): a row whose grey
  line leaves it short (ListTile's compact branch once the line wraps, 62 px
  in English; a custom row's own padding) stays 72 px with its text
  centred: on the main list and in About's cards (`FilledMinRow`: About's
  rows are boxes under full-width dividers, and the main list's first row's
  highlight stands 16 px under the top bar, as the layer rule measures it,
  where a centred 62 px one stood 21), Voice & speech's Dictation model,
  Live STT model, Read-aloud model and Voice rows and General's Font and
  Title model rows (`FilledMinRow`, a tap anywhere in the row opening its
  picker; Title model's unmerged, so its Clear stays a control of its own)
  (owner, 2026-11-28, SET-54.2 A), MCP servers' rows (`FilledMinRow`
  unmerged, so a row's ⋮ stays a control of its own; Agents', Skills' and
  the agent editor's MCP rows the same, owner, 2026-11-28, XC-72.1 A) and
  Back up's and
  Restore's Include rows (`FilledMinCheckRow`, the row taking the tap and
  the keyboard's focus and toggling the box), whose press, hover and focus
  highlight fills the whole 72 px row; Back up's and Restore's History rows
  (the choose target 72 px); Providers & models' Unused models on disk
  cards, speech and OCR (`MinRowHeight`: name, status and size centred,
  Delete at the card's end; owner, 2026-11-28, SET-54.12 A); and the
  provider cards' top rows in Providers & models, language and speech
  (`MinHeightHeaderLines`: laid out as ListTile lays out a two-line row
  while the address takes one line, centred in 72 px once it wraps). So
  Check for updates keeps its height at rest, while checking and after a
  result, and nothing under it moves: 72 px, or the height its first grey
  line needs where that line takes three (77 px on a 320 px phone in
  English), a shorter line centred in it (owner, 2026-11-28, SET-54.3 A).
  Taller rows keep their height; one-line rows stay 56 px. A provider
  card's model rows keep their own layout (`ProviderModelRow`), already
  over 72 px with their buttons beside or under the name. On a computer
  these rows show the hand under the mouse, as every row that takes a tap
  does, and the arrow where the row takes none (About's Buddy and
  Version); a control of the row's own (MCP servers' ⋮, Title model's
  Clear) keeps its own cursor (owner, 2026-11-28, REG-315.1 A).
- Settings rows share their columns (owner, 2026-11-11, recommended options):
  Voice & speech's Speaking speed title starts 16 px after its icon like the
  list rows around it (SET-33.6), and the note under Voice input starts at the
  cards' and section labels' edge (SET-33.7); every Notifications alert's icon
  sits in one 28 px badge, so the titles share one x (SET-33.8; one 18 px icon
  for every level since NOTIF-2 A, 2026-11-13); General's Text size readout
  box is as wide as “00.0” at the device's text size, at least 44 px, so the
  value never wraps
  (SET-33.12), and Reset to default's label starts under the hint above it
  at any label width, 恢复默认 included (SET-33.9): the button keeps the text
  buttons' pill highlight with their own inside padding (12 px at the default
  text size), so the label never reaches the pill's rounded ends, and sits
  that padding out so its label keeps that line (owner, 2026-11-15). Smaller
  text and Larger text (A− and A+, `AppIcons.textSmaller` and `textLarger`,
  plain icon buttons with 48 px targets) end Reset to default's line, Larger
  text's target ending where the readout does, or take a line of their own
  under it, still at the end, where both don't fit (`ActionsPagerFooter`).
  A press moves one of the slider's 0.1 divisions from the size the readout
  shows, to the very value the slider gives there, applied and saved as a
  slide is; each is off at its end of 10 to 20, and holding one doesn't
  repeat (owner, 2026-11-26: a slide's value is hard to hit on a phone); a Web
  access key row's drag
  handle sits in the card's 24 px icon column and a hidden Recheck keeps its
  place, so every key's status icon shares one column (SET-33.11). A key
  row highlights while hovered without becoming a tap target (`HoverRow`, as
  Browse models' rows do); its stripe and that highlight are 10 px rounded
  rectangles inset 4 px from the card's sides, the row's padding 4 px less so
  nothing in it moves, and a dragged key lifts as a 16 px rounded card, as an
  engine does; the API keys fold header keeps its rectangular highlight
  (owner, 2026-11-15, R5 A). OCR
  models' damaged-files message starts at the card's start under the icon at
  every width (SET-33.19). On Settings › Navigation bar's preview the −
  badge's centre sits as far right of its icon's centre as on the rail, at
  every bar width, at the same height (SET-33.10). About's Open-source
  licenses pages are Flutter's, under Buddy's top-bar back arrow: 22 px, in
  the same place as every Settings page's (SET-33.18). A licence's row
  highlights in the list rows' rounded rectangle, hovered, pressed and
  selected alike (Flutter's square tint of the wide layout's selected row
  becomes the row's own rounded fill), 8 px in from both sides of the list,
  its text 16 px inside it: full width, it met the window's edge on one side
  and went under the licence card, which overlaps the list's end, on the
  other (owner, 2026-11-23). A licence published in Chinese as
  well, FunASR's for SenseVoice, shows in Chinese while Buddy is; the
  others are published in English only (owner, 2026-11-22). About's Debug
  log row, which only a debug build lists, shows its file when tapped: a
  desktop's file manager opens with the log selected (FileManager1's
  ShowItems on Linux, else its folder through xdg-open; Finder; Explorer),
  and on a phone, whose Files app can't reach Buddy's own files, the share
  sheet takes it, as it takes a backup; a missing file or a file manager
  that won't start says so (`revealInFileManager`; owner, 2026-11-24, DEBUG-1 A).
  With no log file the row is not a tap target.
- Reorder feedback lifts only the visible card, row or pill. Inter-item gaps
  stay outside its Material/elevation/shape; preserve the list's resting spacing
  and drop extent. `ReorderableItemSpacing` omits outer padding only inside its
  proxy scope, preserving framework reorder semantics. Web access's engines and
  navigation buttons use it; reorderable grids own gaps through their delegates.
- A status icon beside text that may wrap (web searches and their list's
  header, passphrase rules, connection results, model strengths, the backup
  pages' `BackupNotice`s, the share screen's failed turn,
  the missing-key banner, Voice & speech's no-model cards)
  and a `ChoiceCard`'s radio beside its title (Weather's air-quality sheet,
  Backup's Merge/Replace) sit in a start-aligned row as a
  `FirstLineIcon`, sized to the text's first line, so it stays on that line's
  centre at every text size instead of floating at the row's top or beside
  the paragraph's middle. A no-model card's Get button stays centred on its
  message. Call's error line is centred under the conversation (owner,
  2026-11-24), its wrapped lines balanced: the narrowest width that keeps the
  line count, so a full line never sits over a lone word, and Chinese keeps
  its words whole (owner, 2026-11-24, CALL-52 line 3 A, as built). It keeps
  its `FirstLineIcon` beside the text's first line, the two centred together
  as one block, the text as wide as its longest line, each line starting
  beside the icon (owner, 2026-11-29, CALL-ERR-ICON A). The settings info
  banners (`SettingsInfoBanner`) and Chat's notes
  (`QuietNotice`, such as Incognito's) keep their icon centred on the whole
  message, since it labels the message rather than its first line (owner,
  2026-11-11, XC-50.6). Get model keeps its own width, at most half the row so
  its label can still wrap, at the card's end, and the message takes the rest
  (owner, 2026-11-11, SET-33.5, recommended option). The web-search list's
  header (“Web access · 2 searches · 1 page read”) wraps between words at
  full size before its arrow (§7's word rule; REG-247.1), and the opened
  list's turn headings start at their rows' edge (CHAT-33.1); the share
  screen's failed turn has its icon on the message's first line, as a failed
  search in Chat's web-search list has its error icon on the query's first
  line (CHAT-33.3; owner, 2026-11-11, recommended options). A page the user
  declined to open stays in that list as Declined, as the tool-call card
  shows a declined call: a grey no mark, “Declined” at the row's end, counted
  apart in the header (“Web access · 1 page read · 1 page declined”), never turning it red
  (C67-6 A, owner, 2026-11-15). A page that failed to load is counted in
  neither: the header counts only the pages read (“Web access · 1 page
  read” for one read and one failed), the failed page shown by its red row
  and the card's red icon, and a card whose pages all failed names no page
  (“Web access”; owner, 2026-11-28, CHAT-57.12 A). The Workshop's helper
  line for a declined page reads
  “Declined: page reading” / “已拒绝：读取网页” in the secondary grey, not the red
  “Could not complete” (owner, 2026-11-15). The Workshop Changes pane's
  warnings ("used by 2 agents", "Some fields changed both here and in the
  proposal") and Chat's agent "needs tools" warning do the same: a 20 px and
  a 16 px sign on the first line (owner, 2026-11-11, recommended option,
  AGT-38.7).
- Dialog fields use `AppSpacing.sm`; larger conceptual breaks use
  `AppSpacing.md` or `AppSpacing.lg`.
- Controls must remain usable at narrow mobile widths and with Chinese labels.
  Action rows, including thumbnail shortcuts, wrap rather than shrinking 48 px
  targets or clipping. Pager counters may wrap at large text scales while their
  arrow targets stay full-size.
- Backup completion, error and progress cards retain the full settings width,
  with centred inner content capped at 560 logical pixels. Actions, the
  progress card's Cancel included, use natural widths (at least 160 px),
  centred, on desktop and fill the content column below 420 pixels, so
  Cancel keeps its width when the card turns into a done or error card
  (`BackupWorkingView`; owner, 2026-11-11, DATA-46.3, recommended option).
  A running page keeps the idle page's back button, in the same place and
  each platform's shape; only its tap asks before cancelling (owner,
  2026-11-11, DATA-46.1, recommended option). Passphrase
  fields reserve identical visibility-control space; file-card actions align
  to the trailing content edge and wrap below metadata on narrow layouts.
- Chat, Draw and Call history drawers share a responsive width capped at 420
  logical pixels, always leaving a visible 64-pixel strip for tap-to-dismiss.
  They mark the open item alike: a rounded (`AppRadius.sm`) 12% `primary` wash,
  rows 4 px apart and no hairlines between them (XC-12); the Workshop's
  history drawer marks its open session with the same wash behind the rows'
  own colours (owner, 2026-11-15, REG-263.29). They share one page
  (`HistoryDrawerPage`): the title sits beside its new-item button while its
  longest word fits there, else takes the row with the button under it at the
  row's end (CHAT-31.5), drawn smaller only where a word is wider than the
  whole row (XC-45.12); the search field sits 8 px under that title row and
  the first row 16 px under the field (the layer rule, DESIGN.md §4; it was
  16 under the title row); the title, button and search field stay above the
  list while they leave it a row, and in a shorter drawer, such as a phone on
  its side at the largest text, scroll with the list as one page, as the model
  picker's do (CHAT-32.3). A row's title and an English line under it break
  only between words, a word wider than the column drawn smaller (XC-45.2,
  CALL-32.7); a Chinese line under it wider than the row puts each part on
  a line of its own, drawn smaller when wider than the row but not below 0.6
  of its size, where it wraps instead (UNC-187), in Chat, Draw, Call and Workshop alike
  (REG-234.2, CHAT-32.10; §7).
  Chinese row titles keep their chosen size and show every character without
  a two-line limit in Chat, Draw and Call. English titles still stop at two
  lines; the line underneath keeps its rules. At 320 px, OS text ×2 and Text
  size 20, 周末去博物馆参观 takes eight lines (480 px) in Chat and Draw, so
  fewer items fit and short windows need scrolling (owner, 2026-11-10, XC-45.17).
- Code blocks put the language and Copy/Save actions in a separate themed
  header above the code canvas; actions must never overlap the code. Static
  HTML/PDF export keeps the header without interactive buttons. The language
  name is the header's label, not the reply's: a selection across the block
  neither highlights nor copies it (owner, 2026-11-18, CHAT-38.4 A). JSON
  takes JavaScript's highlighting: each line is highlighted on its own, and
  the JSON grammar colours nothing it doesn't see inside a whole object, so
  a JSON block was all one colour (owner, 2026-11-20, TOOL-1 B).
- A selection across a reply copies each paragraph, heading, code line, table
  row and list item on a line of its own, a paragraph, list, code block or
  table inside a quote or a list item too, and a quote inside a list item
  or a quote; a row's cells with a tab between them, one for each empty
  cell between them, and, in a copy of more than one line, one for each
  empty cell before the first (none for a cell with text left out of the
  selection); and, in a copy of more than one line, each list item taken
  from its start after its bullet (•) or number (1.), a nested item two
  spaces in for each level, except one drawn on the first line of the item
  its list opens (`- - text`), which follows that item's bullet or number
  ("• • text"); a word or a line alone is copied without, and a task
  item's box is not copied (owner, 2026-11-19, CHAT-51.2 A).
- A link in a reply is drawn, and copied, with nothing between it and what
  follows it on its line: “see the EU page.”, 另见欧盟页面。, “(the docs)”.
  The space the Markdown package ends every link with stays only where the
  link ends its paragraph, heading, list item or cell, or a line before a
  break, and a tap past the end of that line opens nothing (owner,
  2026-11-24, XC-69 line 1 A).
- A reply's paragraph, heading or table cell whose formatting marks
  (backticks, `*`, `_`, `~`, `[` and web addresses) times its length in
  characters pass 50 million is shown as typed wherever replies are drawn,
  searched or shared (Chat, the Workshop, Share): its marks visible, with no
  code, emphasis, link, formula or citation badge drawn in it, since
  formatting it took seconds; every other one is drawn as before (owner,
  2026-11-19, CHAT-51.1 A). A run of letters and digits with no space after
  it (base64 data, a hash) is passed in one step, where markdown's parser
  took seconds over a long one; it is parsed and drawn as before.
- When the Markdown package throws on a reply, for any reason, the reply is
  shown as typed, one paragraph of plain text in the reply's prose style
  that the reply's selection takes as any other, a search's matches marked
  on it; searched as its typed text; and shared as escaped text, its lines
  kept; and the error is logged (a debug build's log). All three go through
  one step (`replyOrTyped`, markdown_patch.dart), in Chat, the Workshop,
  search and Share; a reply the package parses is drawn as before (owner,
  2026-11-19, Markdown family A). A reply whose quotes, lists, footnotes and
  alerts nest more than 20 deep (`maxReplyNesting`) throws as it is parsed
  and goes the same way: the package parsed one, but Flutter's own build
  overflowed its stack drawing it, leaving an error box where the reply was
  (CHAT-51 line 7).
- Weather's report panel: a condition icon (`WeatherConditionIcon`) draws its
  Weather Icons glyph with the glyph's ink centred in its square box, from a
  table of the 14 glyphs' ink boxes read from the vendored font, and scaled
  down to fit when the ink is wider or taller than the box; the box sizes, the
  layouts and what a screen reader says are unchanged (owner, 2026-11-11,
  recommended option, TOOLS-37). Why: the font's 1.45 em line and its glyphs
  up to 1.29 em wide drew rain, storm and snow below the text they stand
  beside and let fog and wind run into the legend's labels. Each daily row's
  low and high columns take the width of the widest reading ("-88°", "188°")
  in the high's style at the current OS and Buddy text sizes, never less than
  36 px per OS text step, so a reading never breaks before its degree sign and
  the columns line up from row to row (owner, 2026-11-11, recommended option,
  TOOLS-38.1). Two detail tiles and their 8 px gap fill the width less a
  hundredth of a pixel, so the tiles end where the big card ends (owner,
  2026-11-11, recommended option, TOOLS-38.4). A tile's top row takes the
  tile's width: the air-quality badge sits at its end and wraps under the icon
  only when the two don't fit (owner, 2026-11-11, recommended option,
  REG-247.16). The detail tiles read Humidity, Pressure / UV index, Wind /
  Visibility, Cloud cover / Dew point, Air quality / Sunrise, Sunset, on
  screen and to a screen reader, so the two with today's maximum under their
  reading share a row and the two that describe the sky share another.
  Pressure shows the pressure reduced to sea level (Open-Meteo's
  `pressure_msl`), the figure weather reports give, not the pressure at the
  ground, which reads far lower in a high city (about 834 hPa in Denver);
  the tile keeps its name, Pressure | 气压, and its hPa or inHg (owner,
  2026-11-28, TOOLS-51.4 A).
  Every fetch asks Open-Meteo for the forecast twice, metric (its defaults,
  °C and km/h) and imperial (°F, mph): the same pair for every user, so the
  unit, which follows the device's region until the user picks °C or °F,
  never leaves the device, and each unit shows Open-Meteo's own figures,
  never a conversion; a °C/°F tap shows the other one, with no fetch. Air
  quality is asked once, for both; sea-level pressure (always hPa) shows in
  inHg and visibility (metres) in mi in imperial, converted on the device as
  before (owner, 2026-11-26, PA-api-2, Weather °F B, both unit sets every
  time).
  When one unit's request fails or answers in other units and the
  other arrives, the report shows in the unit that arrived; with the chosen
  unit the one missing, a line over the report, as a refresh's error is,
  reads "Couldn't load the weather in °F, so it shows in °C." | "无法以 °F
  加载天气，因此改用 °C 显示。" (and the same with the units the other way
  round) beside Retry, which asks for both again. The °C/°F button keeps
  naming the unit the figures are in, as it does everywhere else; a tap on
  it chooses that unit, and the line goes (owner, 2026-11-27, TOOLS-50.2 A:
  the line kept as built, its Chinese reworded so the unit is how the
  weather is loaded and 改用 says it switched). Only a pair with both units
  is kept for reuse, so going back to the place asks again.
  A °C/°F tap uses the other unit only once it is saved: when the settings
  store refuses it, the unit and the report stay as they were and “Could
  not save the setting.” / “未能保存该设置。”, kept in Notifications, says
  so, as the Air quality source sheet's Save does (TOOLS-54 line 8, found
  2026-12-01; WEATHER-TOKEN.3 A).
  Open-Meteo is asked for the current visibility and cloud cover; the Cloud
  cover tile ("Cloud cover" | "云量", a cloud) reads e.g. "75%", and a value
  the payload lacks hides its tile (owner, 2026-11-20). Visibility comes in
  metres and shows in km, or mi in imperial: to
  the nearest 10 m or ft below 1 km or 0.1 mi, as in fog, then with one
  decimal under 10 and whole above (coordinator, 2026-11-20). Wind's subtitle
  is today's strongest gust on the place's clock, Open-Meteo's daily
  `wind_gusts_10m_max` in the wind's unit and rounded as the wind is,
  worded as UV's maximum: "Max gust 38 km/h today" | "今日最大阵风 38 km/h";
  with no value for today there is no subtitle (owner, 2026-11-20). Each row
  of tiles is as tall as its taller tile, which keeps its own height, the
  shorter one's content at its top: a "today's maximum" line or the
  air-quality badge made a tile taller than the one beside it, and which tiles
  pair depends on what a place's report has, a missing humidity moving every
  later tile one place on (owner, 2026-11-20). A tile's reading has no line
  limit: one wider than its tile, as an English air-quality band on a phone
  ("130 · Unhealthy (sensitive)"), wraps between words and its row grows to
  it (owner, 2026-11-25, TOOLS-48 line 9 A). The air-quality reading takes
  the colour of the band named beside it, on the reading's own scale: the
  six US bands and the six European bands (good, fair, moderate, poor, very
  poor, extremely poor) each take `AqiReadingPalette`'s six inks in order,
  so a European 90, "Very poor", is purple and a European 45, "Moderate",
  orange, while a US "Moderate" stays yellow; no new colours (owner,
  2026-11-30, TOOLS-54.5 A). Air quality, the one tile that
  opens something, paints its fill and outline on its own Material under its
  ink, so a mouse over it, keyboard focus and a press tint it as they do the
  Rate history card; its content sits 1 px further out on each side, the
  outline no longer padding it (owner, 2026-11-25, TOOLS-48 line 8 A). The
  report's title is the place's whole name, county, region and country
  included, wrapping between words at full size with the card growing, the
  °C/°F and Refresh buttons centred on its column (owner, 2026-11-25,
  TOOLS-48 line 10 A). The two forecast cards are titled as a pair:
  "Hourly forecast" | "每小时预报" and "Daily forecast" | "每日预报" (owner,
  2026-11-25, XC-70.13 A).
- Weather's air-quality source: saving a different source in its sheet takes
  the old source's reading and its Sources credit off the report at once, and
  the Air quality tile shows the app's spinner (2 px stroke, as the Refresh
  spinner's) on its value's line until the new source's reading arrives; a
  screen reader hears the tile's name with Loading… as its state, and a second
  switch while one loads shows only the latest source's result (owner,
  2026-11-20). While it loads, the tile's badge names the source it waits for
  and a °C/°F tap keeps it waiting; if the fetch fails, the tile reads as an
  air-quality failure does, "—" with the Estimate badge, under the report's
  error and Retry, and a °C/°F tap doesn't bring the old reading back. A
  switch is Open-Meteo ↔ WAQI as the fetch reads it, WAQI counting only with a
  token: WAQI chosen without one saves Open-Meteo, so it is no switch and
  refreshes as before (coordinator, 2026-11-20). A new token for WAQI is a
  switch too, as when it replaces a rejected one: the tile spins with the
  Stations badge until the station reading arrives or, the token rejected
  again, the estimate with the red dot; the same token saved again refreshes
  as before (owner, 2026-11-20). The WAQI token is kept in the secure key
  store, as every other credential is, so the privacy policy's word on
  credentials holds for it (`WaqiTokenStore`, slot `weather.waqiToken`).
  A token an earlier build kept in the settings table moves there once at
  launch, and leaves the table; one the key store can't take stays in the
  table, still used, for a later launch to move. A backup carries it with
  the API keys, under the same name as before, and a restore writes it to
  the key store; Delete all data deletes it. The database's pre-upgrade
  copies keep an old token until they expire (owner, 2026-11-30, DOC-AB17
  B). Back up's **API keys** row names it (owner, 2026-12-01,
  WEATHER-TOKEN.2 A). Linux's two key-store notices say to type it again in
  Weather's Air quality card (owner, 2026-12-01, WEATHER-TOKEN.1 A). Save in
  the Air quality source sheet uses a token or source only once it is saved:
  when the key store refuses the token, or the source can't be saved, the
  error “Could not save the setting.” / “未能保存该设置。”, kept in
  Notifications, says so, the sheet stays open with the token typed to try
  again, and Weather keeps the token and source saved before (owner,
  2026-12-01, WEATHER-TOKEN.3 A).
- A tool page's error and loading views, Weather's and Lookup's
  (`ToolErrorView` and their "Getting weather for …" / "Looking up …" views,
  through `ScrollWhenShort`), stay centred in the page's body when they fit
  and scroll when the body is too short for them, a phone on its side or the
  largest text; inside a list, where the height isn't bounded, they are
  unchanged. Weather's city page is one scroll view of Recently used, the
  Cities heading and the drag-reorderable grid, so Add city and every saved
  city can be scrolled to (owner, 2026-11-11, recommended option, TOOLS-35).
  Saved words' card load error, the shared panel straight in a card as tall
  as the page leaves it (the deck's page or a word opened from the list),
  scrolls the same way; Explore's sentence error is in Explore's list, which
  scrolls already (owner, 2026-11-11, recommended option, TOOLS-35
  follow-up).
  The saved-city cards line up with the Cities heading on both sides (owner,
  2026-11-11, recommended option, TOOLS-38.3), on a computer too: the city
  page is one scroll view, so its scrollbar is drawn at the window's edge, in
  the page's 16 px margin, and no gutter is kept for it (owner, 2026-11-12,
  recommended option, UNC-223). A Recently used chip is a plain pill as wide
  as its name, 16 px either side, up to the card's width, and only past that
  does the name wrap between words (XC-45.12); the whole pill is its button,
  highlighted whole under the mouse, and its pin and × live in Edit recently
  used, the card's pencil (owner, 2026-11-20; UNC-224's pin and × in the
  chip superseded). City pills, country titles and the pill editor's names
  wrap between words (XC-45.12): every country card is as tall as the most
  lines any of its pills or titles needs (owner, 2026-11-11, recommended
  option, TOOLS-38.11, TOOLS-38.14). A country card's pencil opens its
  cities in the shared pill editor ("Pill lists" in §5; TOOLS-38.7's
  Edit cities pills superseded). The refresh error above a kept report
  joins the report's centred 600 px column, as does the field row while a
  report is kept. Retry's target ends at the column's 16 px inner edge and
  is vertically centred with the error message. The line (the refresh
  error, or the missing-unit line) is one layer under the field row: a box
  holding the message and Retry's button as drawn (40 px, its hover and
  press highlight), each centred in it, as tall as the taller (40 px for
  one or two lines), 8 px under the city field and the round Get weather
  button, and the report 16 px under the box, as far as under the field
  without the line; Retry keeps its 48 px target, centred on its button,
  reaching 4 px into the gaps above and below it and never onto the field
  row, and is read as one button that size (owner, 2026-11-27, WX-RETRY
  note; TOOLS-50.4 A measured the 8 px to the message alone, which let the
  highlight touch the Get weather button; it first stood 14 px under the
  field and 30 above the report). Without a report, the city
  field and cities still use the page width (owner, 2026-11-17, TOOLS-42.13 a
  and Retry note; supersedes REG-247.17's page-wide wording). The city field
  sits 8 px under the top bar, and Recently used (or the cities, a report,
  the places to choose from) 16 px under the field (the layer rule, §4).
  Why: at 568×320 the error lost its message and Retry, at OS text ×2 the saved
  cities were pushed off the page and their names cut to "San Fra…", and the
  cards started 24 px inside their heading.

## 5. Reusable primitives and states

### OS file drop targets

`FileDropTarget` adds OS file ingress to Chat and Workshop message
inputs, Draw's reference-image composer, OCR's Choose image input (the empty
page's picker, or the add card at the foot of its card list; a drop on a card
cancels), and Translate's blank input card. Highlight only that input's
box, never the conversation, result list, window or whole panel. Only a drop
inside the input adds files; dropping elsewhere cancels silently, without an
error or attachment. Hidden routes, unavailable OCR pickers and disabled
composers do not accept drops. A drop target must own input through every
enclosing navigator: root dialogs, drawers and dropdown local history disable
the underlying target until they close.

Settings › Agents and Settings › Skills take a drop anywhere on the page below
the search row (owner, 2026-11-16, request 34), and so does Settings › MCP
servers, the same `LibraryPage` (request 29): the only places a drop zone is a
whole page, since the page is the import's place, not one input on it. The
zone is `LibraryPage`'s Import (`LibraryImport`), placed by `AgentsSearchPage`
from the page's `LibraryDropScope`: under the fixed search row, or the whole
page where the row scrolls with the list. Its highlight is the shared one, with
the page's hint: "Drop an agent or skill file to import" on Agents and Skills,
"Drop an MCP server file to import" (拖放 MCP 服务器文件以导入) on MCP servers.
Each dropped file is imported in turn as Import imports a picked one: on
Agents and Skills with the same preview, conflict choices and refusals (a
folder or unreadable file gets the import's "isn't a Buddy agent or skill"
warning); on MCP servers a server file opens Add's setup page filled in from
it, with no preview, and anything else gets "This file isn't a Buddy MCP
server." (`mcpServerImport`). The dropped original is never deleted.

While files hover, a near-opaque `surface` zone tinted with `primary` covers
the input inside a 2 px `primary` border. Centre the blue `fileDrop` icon beside
an `onSurface` `titleSmall` hint, so it never collides with underlying controls.
**Why:** primary text over this translucent tinted scrim measured about 4.24:1
in light theme, below 4.5:1; its painted ratio also depends on what lies behind
the scrim. `onSurface` is the most robust text role. Keep the primary icon,
border and tinted background. `ComposerShell` traces its rounded box
(`AppRadius.sm`, no inset); image inputs use `AppRadius.md`. The overlay never
resizes content or intercepts ordinary pointer input.

Each surface reuses its picker ingestion, capability, size, format and staged
file ownership rules. Chat and Workshop share one capability-first
check: a photo needs image (vision) support, a text file (.txt, .md, .csv,
.json) goes to any model as text, a PDF needs document support and a video
needs document and video support, checked before size or content, and each
refusal is one catalog sentence naming the missing capability and the
model-selection remedy. Earlier turns follow the same rule
(`chatModelReadsAttachment`): their text files go to every model, and photos,
PDFs and video only to a model that reads them (owner, 2026-11-08). This also
applies to Workshop and Continue with a summary. A turn containing
only omitted attachments sends `[Attachments omitted]` to the model. A provider
refusal for attachments, including combined payload size, leaves those files
out of later requests; if the refused turn has no files of its own, only the
earlier files that request carried are omitted. Stored attachments remain.
Every attachment goes to the model exactly as the user chose it, with every
detail it holds (where and when a photo was taken or a video recorded, the
phone or camera, a document's author and apps): nothing is removed on any
upload path, Chat's, the Workshop's, a Chat summary's, OCR Vision's and
Draw's references and masks alike, and a file Buddy can't read goes as it is,
as any other (owner, 2026-11-27: "change of idea, let's just send the original
arttachment, do not remove anything, keep it original, because sometimes it
might be useful like when user explicitly ask the model when and where this
photo is taken", and "the attachment is added / uploaded by user, we just
accept, we do not take the responsibility to remove the sensitive data, leave
that to user"). This reverses the night page's "Photo and video details" A and
"PDF details" A (owner, 2026-11-26, DATA-59) and the refusal of a picture or
video Buddy couldn't read; the owner's rule for outgoing requests (2026-11-26)
allows what the user explicitly provides, and an attachment the user chose is
that. The privacy pages and the guides say so plainly: Buddy removes nothing,
and checking what to attach is the user's choice and responsibility. The
cleaners those answers built (`withoutHiddenDetails` in
lib/core/upload_metadata.dart, `withoutPictureDetails` in
lib/core/photo_metadata.dart, lib/core/video_metadata.dart and
lib/core/pdf_metadata.dart) are no longer called and stay, with their tests,
for the owner to remove. A Chat or Workshop photo (`normalizeChatImage`) is
the file the user chose when every model takes it: a JPEG, PNG or WebP at
most 2048 px on its longer side (`chatImageMaxSide`) and 3.75 MB
(`visionImageBytesLimit`, 5 MB of base64, the vision limit OCR fits to),
stored with its own type and its own orientation tag, every detail in it
(owner, 2026-11-27, PHOTO-DETAILS-UNREAD B, reversing PHOTO-ASIS-SIZE B,
which sent photos as they are up to 8000 px). Sending a larger photo as it
is, for its place and time, gains nothing, as a model is given a photo's
pixels and not its details: Anthropic's vision page (read 2026-11-27) says
"Does Claude read image metadata? No, Claude does not parse or receive any
metadata from images passed to it." Any other picture (larger, as a
camera's photo of about 4000 × 3000 px is, or a GIF, which Gemini doesn't
take and OpenAI takes only still) is made a JPEG of at most 2048 px that
carries nothing copied from the original (owner,
2026-11-27: "when a photo Buddy can't read itself and turned into Buddy's own
2048 px JPEG by the phone, we should not copy anything to that photo. the
rule is we should not edit the attachment, just add what's handed to us"):
only its pixels (`pixelsOnly`, lib/features/chat/chat_attachment_policy.dart),
its EXIF orientation turned into them so it shows the right way up and its
transparency laid on white, at its new size. No EXIF (place, time, camera,
the orientation tag), XMP, IPTC, comment, C2PA record, PNG text or other
chunk goes with it, nor what follows the original's end (a gain map, a
motion photo's video). Its colour profile (ICC) stays and nothing else
(owner, 2026-11-27, COLOUR-PROFILE B), so a picture in a wider colour space
(Display P3, Adobe RGB) looks as the photo does rather than duller: the
image package decodes without converting colours, so the remade pixels are
still the profile's. A GIF's profile, in its ICCRGBG1012 extension, which
the image package's GIF decoder skips, is read by Buddy
(`_gifColourProfile`, shared with OCR's Vision fit) and stays as well. Only
a profile for such pixels stays, RGB on a colour picture and grey on a
greyscale PNG (a JPEG Buddy writes is in colour, so a grey profile is left
out of it); one for other pixels (CMYK, which the image package turns into
RGB) is left out, and an original without one gets none. So a picture
Buddy has to make again goes without the original's details (place, time,
camera); to send them, the user attaches a file that
goes as it is, a JPEG, PNG or WebP of at most 2048 px and 3.75 MB. A marked-up
photo (Annotate) is such a JPEG of the editor's picture (CHAT-54 line 1 keeps
it a JPEG), with nothing of the photo it marks up, not even its colour
profile: Flutter turns the photo's colours into sRGB as it decodes it
(Impeller, its default renderer) or as it draws it (Skia), and the editor's
PNG holds no profile, so the editor's pixels are sRGB, which a picture
without a profile is read as (checked on both renderers, 2026-11-27); a
wide-colour photo's colours beyond sRGB are clipped there. The copier that
gave a remade JPEG its original's details (`pictureDetailSegments`,
`withPictureDetails` and `withDetailsOfFile`, lib/core/picture_details.dart
and lib/features/chat/chat_image_picker.dart, with their HEIF, PNG, WebP,
GIF and C2PA readers; ORIG-C2PA A and ORIG-DROPS A chose what it left out)
is no longer called and stays, with its tests, for the owner to remove. On a
phone Chat and the Workshop take the original
photo, not the picker's copy of at most 2048 px, and treat it as a computer
does (owner, 2026-11-27, ORIG-PICKER C): on Android image_picker with no
size or quality hands over a copy of the photo's own file, and the camera
app's; on
iPhone and iPad, where image_picker makes a JPEG or PNG of every photo, the
runner's PHPicker (`ChatPhotoOriginals` in ios/Runner/AppDelegate.swift,
`chat_photo_originals`) copies each picked file as the library holds it
(`preferredAssetRepresentationMode = .current`), counting those it can't
load (an iCloud-only photo with no network, a failed copy), which Chat, the
Workshop and Draw then name in one warning after adding the others,
`chatPhotosNotLoaded` (owner, 2026-11-30, CHAT-65.6 A), and the camera's shot
comes as a full-size JPEG with the camera's details, iOS giving no file; a
shot over 2048 px, as cameras take them, is then made again like any other
picture, without them. Each of those copies, and the ones OCR's and
Translate's photo library and camera hand over, is deleted once it has
been read, used or refused (`deletePhotoCopies`, lib/ui/file_picking.dart;
DATA-64 line 6): on iPhone and iPad the runner's `tmp/chat_photo_*` and
image_picker's `tmp/image_picker_*`, on Android image_picker's in the
cache folder, with the folder it makes for each library photo's copy. No
other file is touched, and on a computer, where the pickers hand over the
user's own files, nothing is. The larger copy image_picker keeps on
Android beside one it shrank (OCR's and Translate's at most 4096 px) is
left to Android's own trimming of the cache folder, and a copy left by a
pick Buddy didn't finish (it quit or crashed) to the system's own cleanup
and to Delete all data. On Android Buddy notes where the photos go (the
chat, the Workshop session, the Draw session or a lost reference's place
on one of its cards, OCR or Translate; `pickingPhotosFor`,
lib/ui/lost_photos.dart) before it opens the camera or a photo picker,
and clears the note when the picker returns. When Android ends Buddy while
the picker is in front, image_picker keeps the photos for
`retrieveLostData`, which the next launch asks for
(lib/app/lost_photo_recovery.dart): they go to the noted place as a pick's
would, a saved chat, Workshop session or Draw session opened again and a
new chat or canvas with nothing in it a new one again, and their copies
are deleted; when that place is gone (an Incognito chat, a Workshop on an
editor's unsaved values or over an editor, a saved session or Draw card no
longer there) or nothing noted it, a warning kept in Notifications says
once “A photo taken while Android closed Buddy couldn't be added.” /
“Android 关闭 Buddy 时拍下的照片未能添加。” (owner, 2026-11-30, PLAT-41 A, as
SHARE-KILLED B keeps a shared file). Buddy's own File and Back up picks
keep theirs (UNC-188). A picture
Buddy's decoder can't read (a HEIC, as iPhones and some Android
phones save, or one it knows but can't decode, such as a PNG with a bad
checksum, a CMYK JPEG without its Adobe segment or a picture over its
2^28-pixel budget: every decode failure counts, owner, 2026-11-28,
CHAT-57.1 A) or over 10 MB, and a RAW photo, a DNG or another RAW built as
a TIFF, whose photo the image package's TIFF decoder never reaches (it
would send the RAW's small preview; PRORAW-DETAILS B, CHAT-57 line 13), is
made a JPEG of at most 2048 px by the device
(`chat_image_thumbnail`), turned upright, and goes as the device made it:
Buddy copies nothing into it (owner, 2026-11-27, as above); a TIFF the
device can't read is made again by Buddy, as before. On a phone Buddy also
decodes no picture declaring more than 108 megapixels (12,000 x 9,000,
above every phone camera mode whose photos fit in 10 MB), half that for a
PNG of 16 bits a channel: its decoders read the size from the header first,
and such a picture goes to the device as one over 10 MB does, where a small
file declaring a huge size made Buddy decode up to 268 megapixels, 1 to
2 GB (owner, 2026-11-30, CHAT-65.2 A); a computer reads it as before. A
computer has no
such decoder (no runner there answers the channel), so on a computer
Chat and the Workshop refuse a picture Buddy can't read with the
attachment warning (`chatAttachmentLimit`), which is not saved, and still
add the other files of the same pick or drop (owner, 2026-11-28,
CHAT-57.1 A, as REG-155 A rules for a rejected attachment). Neither native
decoder passes the original's metadata on: Android decodes the pixels
(BitmapFactory, reading only the orientation tag through ExifInterface) and
compresses a new JPEG (`Bitmap.compress`); iOS makes a thumbnail of the
pixels (`CGImageSourceCreateThumbnailAtIndex`, turned by the orientation)
and encodes it (`UIImage.jpegData`). What a device's encoder writes of its
own, such as the colour profile of the pixels it decoded, is handed over as
it is: the phone's JPEG stays as the phone made it (COLOUR-PROFILE B).
Android's photo picker (used by image_picker from
Android 16, and wherever it answers ACTION_GET_CONTENT) zeroes a photo's
location unless the app holds ACCESS_MEDIA_LOCATION and asks for the
original; Buddy asks for neither (owner, 2026-11-27, ANDROID-LOC B: no new
permission). So that a user can send a photo's location, Chat's and the
Workshop's **File** (the document picker, `chatFileTypes`) lists pictures
too on Android (JPEG, PNG, GIF, WebP, HEIC and HEIF), and a picture picked
there is added as a photo through `readChatImage` (owner, 2026-11-27,
ANDROID-FILE A: kept as built), so its location goes only when the photo
goes as it is, a JPEG, PNG or WebP of at most 2048 px and 3.75 MB: a larger
one, as a camera's photo is, is made again without it. On a computer File
lists no pictures, but one typed past the dialog's filter takes the same
path: a picture Buddy reads, of at most 10 MB (a JPEG, PNG, WebP or GIF),
is added as a photo, and a HEIC or a picture over 10 MB, which needs a
phone's decoder, gets the attachment warning, not saved (owner,
2026-11-28, REG-315.2 C). Draw's **Photo** and
**Camera** on a phone take the same path (owner, 2026-11-27,
DRAW-PHONE-ORIG A): the photo's own file (`pickChatImages`, the runner's
picker on iPhone and iPad; `takeChatPhoto`), then `readChatImage`, so a
reference goes as chosen within Chat's limits, else as a JPEG of at most
2048 px, Buddy's keeping only the original's colour profile
(COLOUR-PROFILE B) and the phone's with nothing of the original copied into
it, and a HEIC, which `drawReferenceMime` refuses, is taken as the phone's
JPEG.
Add again picks one photo (`limit` 1 to the runner's picker), Photo any
number, read one at a time until the references are full. A computer's
pick or drop still sends each file as it is, and OCR and Translate keep
the picker's copy of at most 4096 px wide (`pickImages`). One pick, drop or
paste adds at most the 50 pictures Translate's image history keeps, so it
never removes its own first ones: `pickImages`' `limit` asks the photo
library's picker for no more, and of more chosen elsewhere the first 50 are
taken, with a passing warning, “Translate keeps 50 pictures; the first 50
were added.” / “翻译最多保留 50 张图片，已添加前 50 张。” (owner, 2026-11-30,
TR-54.10 A). Draw gets no new
option; its guide says a reference picked with Photo on Android comes
without its location. The guides say so. Shared pages and
their PDFs take each picture as it is stored, its details with it, the same
rule (owner, 2026-11-27, ORIG-SHARE B: "the attachment is added / uploaded
by user, we just accept, we do not take the responsibility to remove the
sensitive data, leave that to user"): `browserShowsPicture`
(lib/features/share/share_html.dart) only checks that a browser can show it,
a JPEG, PNG, GIF, WebP or BMP whose header gives its size; Share's
`stripImageChunks` and `stripGifExtensions` are no longer called and stay,
with their tests, for the owner to remove. A prompt's 96 px thumbnail of a
WebP is turned by its EXIF orientation in the page (`image-orientation:none`
and a CSS transform per orientation), as Buddy shows it, since Chromium
(Chrome, and Android's WebView, which prints the PDF) ignores a WebP's
orientation while it turns a JPEG by its own; the square box turns in place.
Draw's results are left to the browser. The
**+** menu and drops stay available while a reply streams, so the next message
can be prepared; without a model the composer takes no drop.
Draw's prompt box, + and reference drops also stay available while an image
is generated; its microphone and Enter submission stay off, and the running
request retains its original prompt (owner, 2026-11-17, DRAW-33.2 A).
In Chat's box the draft's photos start at the file chips' left edge (owner, 2026-11-11,
CHAT-33.2, recommended option), and a file chip's name too long for it ends
in “…” on one line, in the box and in the sent message alike (CHAT-33.6,
recommended option). Draw accepts only
reference images within the selected model's capability and count limits, and
stops reading dropped files once the count is full. A Draw pick or drop raises
one warning for all its refusals (left-out files and folders, format, limit):
one reason keeps its own sentence, and format (or left-out files) plus the
limit joins the two sentences in one catalog message. `FileDropTarget.onImages`
hands such an owner the drop with whether anything was left out, instead of the
target's own warning (REG-196.15).
OCR uses the first supported image, matching its single-image picker. While an
OS drag is over Translate's list, the list scrolls to the bottom so the blank
text input card is in view, by the drop zones' own rule (`FileDragObserver`,
`offersFileDrops`): only where the platform takes drops, the on-device OCR is
ready and no dialog or menu covers Translate. A drag never clears Search: while
Search has text, the blank card stays listed under its matches during the drag,
for a second after it while its drop may still arrive (GTK sends the leave
first), and from a drop's arrival on it until the drop is in, however long its
files take to resolve or open (`FileDropTarget.onReceiving`). A drop on it
clears Search, as Choose image does (owner, 2026-11-06, REG-188; 2026-11-07,
TR-25). Without a drag, Search lists only its
matches, and a text card while it is edited or dictated into: its field
focused, or its dictation running, it stays listed whatever its text, and
Search filters it again once the focus has left the card (its field and its
own buttons, so Tab reaches them; owner, 2026-11-27, TR-47.7 A) and no press
is down on the list, or dictation has ended (owner, 2026-11-25, TR-44.9 A).
A card being translated, text or picture, stays listed whatever the query,
with its Stop (and a picture's scan): its run starts by clearing what Search
matched, its translation or the picture's text, and when the run ends it
leaves only if its new text doesn't match (owner, 2026-11-27, TR-47.6 A, the
OCR tool's rule of TR-44.6 A).
While Search hides the blank card, + stays enabled: it closes Search and
goes to the blank card, adding none (owner, 2026-11-25, TR-44.10 A).
Only the blank card highlights and accepts the drop; existing cards
never take one. Supported
images each create a new image card at the bottom in drop order (the
controller's `addImages`: `addImageEntry` then `setImage`, so leaving the page
while they save keeps them); the list follows the cards a pick or drop adds
until a scroll leaves the bottom (its first card starts the follow, its later
ones don't start it again; one stopped is done with), and a pick that adds
none leaves it where it is.
It never replaces an existing card.
Image-only inputs collect unsupported files and folders per drop and show one
temporary localized warning, never a saved notification. Supported siblings
still ingest; genuine read/decode failures remain errors. Originals stay owned
by the user. OS drops are enabled on macOS, Windows, Linux and web; Android
and iPhone/iPad retain their existing photo and file pickers, with no drop
zone. The vendored desktop_drop has no Android or iOS implementation, so
neither accepts an OS drag (upstream's Android listener accepted every drag
and released content-URI access before delivering the drop).
Windows and Linux hand over the dropped files' own paths (Linux's portal
drops: document-portal paths), and so does a Mac for a Finder file; a file
the source app only promises (a photo dragged out of Photos, a Mail
attachment) is written first into the sandbox's own `tmp/Drops/<time>`, and
Delete all data removes that folder (UNC-86). Every drop is read while it is
handled, and what Buddy keeps of it is a copy in its own storage (an
attachment, a picture's bytes, an imported agent, skill or server), so after
each launch's first frame Buddy also removes the staged drops older than a
day, by each folder's own time (a promised photo may keep its original's
older one); links go unfollowed, nothing else in `tmp/` is touched, and a
failure is only logged (owner, 2026-11-26, "Mac drop folder" B).


### Bulk selection and connection tests

Share and backup history use `SelectAllButton`: a labelled `RoundCheck` with
checked semantics. It selects all items, then clears them when tapped again.
The share screen keeps one gap on each side: its list 8 px from the window,
each turn 8 px inside its tinted card and the bottom bar 16 px, so the count
starts under the checks and Share ends where the bubbles end (owner,
2026-11-11, CHAT-33.4, recommended option). Its title (“1 selected”) follows
the centred-title rule (§7; CHAT-33.5). Each turn's reply in its list is cut
at 150 px and fades over its last 40 px only when something it draws ends
below the cut: a line's glyphs, a picture, a drawn box (a code block's
panel, a table's borders, a quote's bar, a chip's outline, a heading's rule,
a `---` rule) or a formula (its whole box, for its radicals, braces and rules,
so a formula whose box crosses the cut fades even where its ink ends a pixel or
two above it: 4 of 988 replies in the check's set, the kind REG-255 line 2
already accepts for text). Empty space under it (the markdown's block and
list-item margins, the rest of a line's box under its glyphs) doesn't count, so
a reply whose other drawn content all shows is drawn in full colour (owner,
2026-11-13, CHAT-35, recommended option). The fade is the reply's own: its
last 40 px fade out to nothing rather than under a band of the page colour, so
the row's hover and press highlight and its selected tint show through it
(owner, 2026-11-14, CHAT-36.2 A, recommended option). A prompt's bubble holds
its pictures, then its files as Chat's file chips, then its text, as Chat's
bubble does, and a prompt of pictures or files only gets a bubble of just
those (CHAT-37.2 A; owner, 2026-11-16, UNC-346 A); Draw's generated pictures
stay below the bubble, on the left, so a reference picture and the results are
told apart. Each shows its first 8, the files then a “+N more” / “还有 N 个”
chip (owner, 2026-11-15); Chat's own bubble shows every file. A screen reader
hears each part's count where it is drawn, in the turn's label: the prompt's
pictures (“2 pictures”), its files, its text, then Draw's results; then the
reply, and after it, each a node of its own, what is drawn under it: its
line, then the model's name (owner, 2026-11-18, CHAT-41.1 A, in share and
pick mode; a turn with no reply keeps them in its label, after the prompt).
A reply cut short carries the line Chat draws under it (owner, 2026-11-18,
CHAT-48.4 A): its error (the output limit, the safety filter or another) in
the failed turn's row, with the error icon on its first line; Stopped / 已停止,
with no icon, in the grey and size of the model's name, as Chat's card draws
them alike (the owner's note on CHAT-48.4). The web page and the PDF say the
same under the reply (Stopped in the muted grey of the model line), and
Chat's Copy puts the line after the text, a blank line between.
A picture whose file is gone, or that no browser can show (ORIG-SHARE B),
is left out of the web page and the PDF (CHAT-54 line 4), but keeps its place:
the broken-picture glyph over “Picture left out” / “已略去图片” in the muted
grey, in a thumbnail's 96 px box with the page's hairline border, or a square
cell among Draw's results (owner, 2026-11-27, CHAT-56.5 A). A Draw edit's
reference picture whose file is gone, which its card shows as the missing
tile, keeps its place among the prompt's pictures the same way, and the
share screen counts it (owner, 2026-11-28, DRAW-45.2 A) and draws it as the
card's missing-picture tile (`DrawMissingPicture`, at the thumbnails' 56
px, icon only), which a screen reader hears as the tile's words after the
prompt's picture count; a picture the screen merely fails to load keeps
the plain square (owner, 2026-11-29, DRAW-SHARE-SQUARE B). A reference that
is a copy of a hidden picture is still left out.
The web page and the PDF nest a reply's lists and quotes as Chat does until
they are 8 deep, counted together; deeper ones stop indenting, as Chat's do
past 6 ems. A page can't measure the room a level leaves, so its depth is
fixed, the one that keeps 6 ems on a 390-pixel phone: a list indents 32
pixels and a quote 20, so 8 levels take at most 256 of the reply's 358 and
leave 102, 6.4 ems of the page's 16-pixel text (a 9th list would leave 70).
Past it, a list in an item hangs its markers in that item's column and starts
its text where the item's does; a quote in a quote draws its bar over that
quote's, and a quote in an item at the start of the item's marker column, its
text where theirs is; a list in a quote hangs its markers into the 20 pixels
left of the quote's text while that quote indents, clear of its bar, or into
the column the quote stopped in; and a list that opens its item's line
(`- - text`, or through such quotes, `- > - text`) draws no marker of its own,
so twelve levels on one line show 8 markers, then the text. At 390 pixels no
level's text is narrower than 102 pixels and nothing runs past the page
(lists and quotes in turn share 138 pixels, quotes alone 198); before, the
deepest ran off the page or drew a letter a line, then nothing. A page whose
replies nest 8 deep or less is byte for byte as it was, its style included:
the rule is written only into a page that needs it (owner, 2026-11-26, shared
page deep nesting A).
Provider draft and edit forms share `ConnectionTestAction`. While a test runs,
the Test connection button itself becomes the outlined error-red Stop in the
same place and returns when the test ends. The result (`ConnectionTestResult`:
a success or error icon and the message) appears under the button in a slot
two lines tall that is reserved from the start, so a result never changes the
dialog's size; a longer message ends in an ellipsis and its tooltip holds the
whole text.

### Settings section

`SettingsSectionLabel` introduces one responsibility. A provider-management
section contains resources only; a call-options section contains active call
choices only.

Settings › About's sections run from what the app is to the risky action:
Application (Buddy, Version, Check for updates, Open-source licenses, and
a debug build's Debug log), Help (Help & user guide, the guide's one row in
Settings: Settings' main list has none, a second there being a duplicate;
owner, 2026-11-30), Privacy & support, and Your data (Delete all data) at
the foot. Why: identity first, as the options panels' cards (Tool options
panels), and the one destructive action last, away from the rows people
open often. A section whose rows are all hidden (no guide, no policy or
support address) is hidden with its label. Help, Privacy policy and the
first-run notice's policy link open the one address the build names,
`HELP_URL` and `PRIVACY_POLICY_URL`, whatever the app's language; the
website's own language menu switches its pages between English and Chinese
(owner, 2026-11-27: "can we just use HELP_URL and PRIVACY_POLICY_URL and
add a zh/en language toggle?", in place of SET-51.11 A's Chinese addresses
from build values of their own).
Both addresses, and `SUPPORT_EMAIL`, are compiled-in defaults (the published
guide, policy and support mailbox): `--dart-define` overrides one, as a fork's
build does, and an explicit empty define hides its row (owner, 2026-11-30:
"do A").

Check for updates sits under Version, the number it compares, and only in a
build that names where it is distributed (`DIST_CHANNEL`; no row without
one, unlike Help, which every build carries by default; a Microsoft Store build also needs
`MS_STORE_PRODUCT_ID`). It checks only the source Buddy was installed from,
never another channel's (owner, 2026-11-26: "it only check updates from the
source it was installed"; `DistChannel.source`):

- Google Play, the Microsoft Store and Flathub update Buddy themselves, so
  the row asks nothing: a link row like About's others, its subtitle the
  store's sentence (“Google Play keeps Buddy up to date.”), the link icon at
  its end, 72 px or more with its text centred where that sentence wraps
  and its highlight filling the row (`FilledMinRow`; owner, 2026-11-28,
  SET-54.17 A), and a tap anywhere in it opens the store's page, its app
  first (`market://`,
  `ms-windows-store://`, `appstream://`), else its web page. Flathub's build
  is Flathub's only by its `flathub` define (its manifest passes it); the
  release's Linux binary run in a Flatpak sandbox is the `.flatpak` bundle.
- The App Store builds ask Apple's lookup, in the storefront of the
  device's App Store account (What requests say about the app); the
  downloads (`.apk`, `.dmg`, a Windows installer once there is one,
  `.flatpak`, and the `.deb` from the apt repository) ask the website's
  `latest.json`. Only when tapped, a data fetch with the
  8 s bounds: the subtitle names whom it asks (Buddy's website, or the App
  Store), then **Checking…** with the Stop spinning in the row's end slot
  (`CircleStopButton.forIcon`, its ring the slot's 24 px in the 32 px
  highlight, its 48 px target over the slot), which cancels the request and
  returns the row to its first subtitle, saying nothing more (owner,
  2026-11-27, CH-26 note: "the spinning circle should be a stop button
  within spinning circle like what's other places"); the slot stays
  reserved at rest so the text never rewraps; then the result as a status
  line: a 16 px status icon on the first line of neutral subtitle text (§2),
  `statusSuccess` in green for “Buddy is up to date.”, `updateAvailable` in
  the accent for “Version X is available.”. Under an available version, in
  line with the row's text, the way to get it: an outlined button with the
  link icon (Open the App Store; Download version X, the channel's download
  from `latest.json`, else the release page) and, from
  the website, a Release notes text button
  beside it; the bundle then “Then install it as before, in the folder you
  saved it to:” over its install command, which names the file just
  downloaded: each release names the bundle for its version,
  `io.github.asingingbird.buddy-1.2.0.flatpak`, so a new one never lands beside an older
  bundle of the same name and the command never installs that one again
  (owner, 2026-11-27, SET-51.10 A; in a phone-wide window the name wraps
  inside the box), and the `.deb` first “Update it in
  your software center, or run:” over the apt command, which upgrades Buddy
  alone, `sudo apt update && sudo apt install --only-upgrade buddy` (owner,
  2026-11-30, SET-57.14 A, note: "the update command should only upgrade
  buddy, "sudo apt upgrade" would upgrade all packages"; every `.deb` comes
  from the apt repository, as the public release carries none), each in the
  code font in a hairline box as wide as the command, with a compact Copy at
  its end. Where a command doesn't fit one line, each command after `&&`
  starts a line (`sudo apt update &&`, then `sudo apt install …`), an
  operator ending the line of the word before it, and lines break only
  between words, so `--only-upgrade` and `--user` stay whole; only a word
  wider than the whole line, the bundle's name in a phone-wide window, still
  wraps where the line runs out. The text then keeps 8 px above and below it
  in the box; on one line the box keeps Copy's height. Copy, and copying a
  selection, give the command on one line, its breaks as spaces (owner,
  2026-12-01, SE-SET-57.14 C).
  Where the button's label wraps (Download version 1.2.0 on a 320 px phone
  in English), each line is centred and the button grows to hold them, 8 px
  above and below, as Test connection's label does (SET-33.2); on one line
  it keeps its 40 px (owner, 2026-11-27, SET-51.19 A).
  Release notes stands beside the button, its pill 8 px after the outline,
  where both fit the row; where it takes a line of its own (under a
  wrapped or wide Download version on a phone, and always on the `.deb`,
  under the apt command) it is moved out by its start padding, so its
  label starts on the row's text, under the button's edge or the command
  box, as a text button under the text it belongs to does (§2; owner,
  2026-11-28, SET-54.1 A).
  A failed check raises the error notice (“Couldn't check for updates:
  <reason>”, kept in Notifications) and the row returns to its first
  subtitle, to tap again. In a release build a 404 for `latest.json` is
  such a failure (“… The server returned an error (HTTP 404). Try again
  later.”), as after the first release it means the file or the site is
  lost; a debug or profile build reads it as “Buddy is up to date.”, as
  before the first release the website has none (owner, 2026-11-30,
  PLAT-44.17 B).
- An `.apk` build's Download version X first asks which of the release's
  APKs to download (owner, 2026-11-27, CH-10 note: "show a dialog before
  downloading, let uer choose"), in a dialog, “Choose the APK” / 选择 APK:
  a line saying version X has one APK for each kind of processor, then one
  row per APK `latest.json` lists, named for a user (“64-bit ARM (most
  phones)”, “32-bit ARM (older phones)”, “64-bit x86 (Chromebooks and
  emulators)”) over its ABI; the one best for the device adds “Best for this
  device” after its ABI, the first of the ABIs Android lists for it
  (`Build.SUPPORTED_ABIS`, read through the runner's `buddy/device_abis`
  channel) the release has, so a 64-bit ARM phone is offered arm64-v8a even
  after a 32-bit install, and without Android's list the ABI the build runs
  as; one it can't run adds “Doesn't run on this device” and is greyed out,
  kept so the list always shows every APK. One Android won't install over
  the running build adds “Can't replace this install” / 无法替换当前安装
  and is greyed out too (owner, 2026-11-28, SET-54.14 A): Flutter gives
  each split APK the versionCode of its ABI's code (armeabi-v7a 1,
  arm64-v8a 2, x86_64 4) × 1000 + the build number, and Android refuses an
  update whose versionCode is lower than the installed one's, so the APK
  of a lower ABI than the running build's can't replace it (installing it
  would mean uninstalling Buddy, which deletes its data). A row greyed for
  both says only “Doesn't run on this device”. Best for this device is
  never a greyed row: the first of Android's ABIs the release has that can
  replace the running build. A tap downloads that APK; Cancel
  downloads nothing. A release that lists no APK opens its page at once,
  and so does one none of whose APKs runs on the device, when Android's
  list is known: the user picks a file there (owner, 2026-11-28,
  REG-315.7 A, as CH-11 A recorded: “Kept: with no APK for the phone's
  processor, the release page opens.”). Where at least one runs, the
  dialog asks as above, even when that one can't replace the running
  build and every row is greyed: each row says why.

### MCP servers

Settings › MCP servers (MCP 服务器) sits after Skills, right above Web access
(owner, 2026-11-14): tool sources
together, Providers kept to model vendors (MCP_PLAN §6.1). Buddy adds remote
servers only, by web address (owner, 2026-11-14); no screen offers or
mentions local servers. The Settings row's subtitle (“Online services with
tools for chats and agents” / 为对话和智能体提供工具的在线服务), the list's
intro and its empty sentence say what an MCP server is, naming no server: an
online service that gives chats and agents tools to use, such as looking up
documentation or working with the user's apps and files online (owner,
2026-11-16, REG-267 line 16 note: “mcp servers are not just context7,
github”). Three pages: the list is a `LibraryPage` (below), the
other two each a `ListView` with Web access's 24 px sides (`AppSpacing.lg`)
and end space:

- **List.** Settings › Agents' and Skills' page (`LibraryPage`), its
  Import a shared server file (below): their search row (the 36 px box,
  §4) inset 16 px, kept when there are no servers (filters as the user
  types, by
  name or host, matched as the model picker matches; the Agents and Skills
  pages' “No matches” (没有匹配结果) in place of the rows when none do; owner,
  2026-11-14 and 2026-11-15), an info banner under
  it (what an MCP server is, then where a chat turns servers on and what
  Approval does; 16 px under the field, as a list's first row, and 8 px
  above the rows: the layer rule, DESIGN.md §4; it was 8 under the field),
  one bare row per server (its gallery
  icon, name, host only, status line, then a ⋮, “More actions for <name>”,
  whose menu holds Share and Delete, Delete red as on the Agents and Skills
  pages (owner, 2026-11-19, MENU-1 A; two buttons from requests 29 and 33
  until then)), and the pages' round + at the foot, whose Create from
  scratch is Add (owner, 2026-11-21). The
  list only lists: there is no on/off switch here or on a server's page; a
  conversation turns a server on or off in its options (owner, 2026-11-16,
  request 29). Delete asks first (`confirmDestructive`, Delete server words)
  and offers the shared eight-second Undo; the hidden server and its key remain
  stored until the toast closes. Pending servers are unavailable to Chat,
  the agent editor and the Workshop helper; backups wait for the window.
  Share asks, when a key is saved for the server or its address looks
  personal (a token-like path segment or host label, MCP_PLAN §6.1), whether
  the file includes it: Cancel, Include key, and the filled Share without key
  (the default), which leaves a personal address out too, for the importer to
  enter their own (ChkMcp74, 2026-11-16). With no key saved the question is
  the address's alone, in its own words: “Include the address of {name}?” /
  “要包含 {name} 的地址吗？”, Cancel, Include address (包含地址) and the filled
  Share without address (不含地址分享) (owner, 2026-11-18, REG-276.9 A). Then
  the file (`.bs`, a Buddy share file, owner 2026-11-21; MCP_PLAN §6.1
  "Sharing") is
  saved or shared as an agent's is. Import, a file dropped on the page and a
  `.bs` opened from another app (Open with, registered on all five
  platforms: owner, 2026-11-18, IMP-27 A) open Add's setup page filled in
  from the file, to connect and save as any server. When a server in the
  list already has the file's address (any case, without a query or a last
  `/`), a question comes first:
  “{name} is already added” / “{name} 已添加”, Cancel, Add a copy (添加副本:
  that setup page) and the filled Open (打开: the server's page) (owner,
  2026-11-18, SET-41.1 A). The status line
  starts with a 6 px dot on its first line's centre:
  accent Connected, the warning orange (`AppColors.systemOrange`, as a
  warning notice) Needs a key, error Error, grey Not checked yet and
  Connecting… (a Refresh tools running); then “· N tools on”; a
  failure's reason or the count of changed tools follows on a line of its
  own. The status is what the server's last ask found, saved with its row
  (`McpServerStatus`: when, the error, the listed hashes); Needs a key is a
  key-store probe. GitHub on a fresh install (built in, never set up, needs
  its key) reads Needs a key until the key store says its key is saved, in
  the list, its page's header and a chat's MCP servers sheet (its switch
  greyed, a tap saying it needs a key and where it is added), also while
  the store hasn't answered (a locked keyring retries for seconds; one that
  can't answer never does), the signal the chat's count uses (owner,
  2026-11-28, SET-54.4 A), and so does its row in an agent's MCP servers
  (Edit agent), its switch greyed and a tap saying the same, the agent's
  On or Off kept for when the key is saved (owner, 2026-11-29,
  AGENT-GITHUB-SWITCH A). A built-in server not stored yet (Context7 on a fresh
  install) whose first use fails is stored with that error, still never
  listed and with no tool chosen, so Settings, its page and a chat's sheet
  read Error with the reason, as for a stored server, until a later use
  sets it up (owner, 2026-11-27, SET-52.2 A). Needs its address, in the
  same orange and before Needs a
  key, is a server with no address, whose row shows No address (没有地址) in
  place of its host: a backup made without keys left out a custom server's
  address that may hold a secret (owner, 2026-11-16, DATA-50 A). A chat's
  Tools sheet shows it off and greyed with that status, the agent
  server picker greys it, and an agent editor's row for it is greyed with
  its switch off and locked (✎ Edit server still enters the address; the
  agent's choice is kept), until its address is entered. Opening the list, a server's page or a chat's MCP
  servers sheet asks no server anything (owner, 2026-11-14). Why: each open
  listed every server again, so its status flashed Connecting… and spent
  the servers' rate limits for nothing.
  A Chat, Workshop or Free talk message waits at most 10 s for a server's
  tools (`mcpTurnToolsTimeout`), every server it uses asked at once, a
  never-used built-in server's setup included; one that misses it offers no
  tools for that message and its row reads Error with the time-out, and
  the next message asks it again (SET-52.2 A). Connect and Refresh tools
  keep 30 s (`McpClient.defaultTimeout`), and a message that joins a
  Refresh tools list under way still waits only its 10 s (owner,
  2026-11-28, SET-53 A). Why: a server that never answered held every
  message 30 s, with nothing saying why, and a never-used Context7 held the
  other servers back by its 30 s.
  A Refresh tools that joins a message's list under way keeps its 30 s
  from the list's start, while the message still stops waiting at its
  10 s and goes on without that server's tools; the shared request stops
  once nothing waits on it, recorded as a time-out when a message's wait
  was the last (owner, 2026-11-29, SET53-REFRESH B). Why: Refresh tools
  is pressed for the server's full answer, and it ended with the
  message's 10 s. Once a message has given up, Stop on Refresh tools stops
  the request and nothing is recorded on the server's row; the next message
  or Refresh asks again, while a call that can't give up (a tool call) keeps
  its request to the end (owner, 2026-11-30, SET53-STOP A; SET-52.5 A).
  Above 1.5× text the row (`McpServerTile`) puts the icon,
  name and buttons on one line and the lines under them at the row's full
  width, so a status wraps between words rather than inside one. With no
  servers the page is the search row over one sentence (“No MCP servers
  yet.”, then what an MCP server is), as an empty agent or
  skill library (UNC-292 B). Why: three neighbouring Settings rows, one page
  style.
- **Built-in servers and Add.** Context7 and GitHub are built in (owner,
  2026-11-21): always listed first, never added, and never deleted, so their
  ⋮ holds Share alone. Add opens a custom server's setup (`McpServerSetupScreen`)
  at once; there is no gallery page (828584ee removed it).
- **Setup.** The purpose, one card of fields (Context7's optional API key
  with its help and a link to get one; GitHub's token with a link to where
  it's made and its Read-only switch; or a custom server's Name, URL,
  Authentication `MenuPickerField` with one help line under it saying how the
  choice sends the key, and its secret fields), the filled Connect button,
  which becomes its own Stop in its place while it runs, as Test connection
  does: the slot as wide as the wider of the two, so neither label wraps
  (停止 with its icon is wider than 连接), and a press ends the attempt and
  gives Connect back at once with no error (owner, 2026-11-27, SET-52.5 A);
  and an error line in error red that a screen reader hears. Secrets, a
  secret URL included, are obscured fields; above 1.5× text a key field's
  name sits above it, where it wraps, instead of a one-line floating label.
  Connect
  lists the tools in one divided card; the data notice (`SettingsInfoBanner`)
  and Save follow, Save at the end edge. Changing a field clears the listed
  tools, and a list a running Connect brings after the change is not taken:
  Connect again (SET-44). Once a Connect has listed tools (a field changed
  since included), leaving without Save — the back button, system Back, the
  back swipe — asks first with `confirmDestructive`: “Discard this server?”,
  Keep editing and Discard in error red (owner, 2026-11-14). On iOS the
  page's own swipe is off while it may not pop, so `GuardedBackSwipe` turns
  a swipe from the leading 20 px edge into the same question.
- **Words for secrets.** Authentication choices are None, API key or token
  (bearer), API key in a header (the header name starts as `X-API-Key`,
  editable) and API key in the URL, so a user can match a server's docs.
  Everything generic says “key” (Needs a key, Replace key, a refused key),
  which covers tokens too; only GitHub's field keeps its own “Personal access
  token” (owner, 2026-11-14). An address with a query is refused under the
  other three choices with an inline error and a **Use API key in the URL**
  text button that switches the choice and keeps the URL, so a key in a query
  never lands in plain settings.
- **Server page.** A header card (host, sign-in kind when there is one —
  GitHub's “Personal access token”, Context7's “API key” —, the status line
  without its reason; no switch), the Tools card (the reason goes here on
  failure), a secondary note under it (“Last checked …”, then that opening
  the page contacts nothing; a chat that needs the tools, Refresh tools,
  Review and a key change do), and one card of actions: Refresh tools, Replace key
  (Replace URL), and Delete server in error red, confirmed with
  `confirmDestructive`; for a server that needs its address, Enter address
  (输入地址) and Delete server only, the Tools card saying why, and Enter
  address opens the custom server's setup page filled in with its name and
  sign-in kind, whose Save keeps it the same server
  (`McpServerPrefill.forServer`). While Refresh tools runs, its row is
  greyed and the Tools card shows, in place of its list, the app's spinning
  Stop (`CircleStopButton`, 40 px, centred), the run's only sign of work,
  which ends it and gives the page back as it was; Enter on the row puts
  the focus on that Stop, and the Stop gives it back to the row (owner,
  2026-11-27, MCP-REFRESH note: "grey the refresh button in the row and show
  the spinning stop button in the card"; SET-52.5 A's Stop row and the
  card's blue spinner superseded). The Tools card shows the tools as saved with their
  choices (`McpToolPolicy.definition`), or as this run last listed them;
  while nothing has listed them yet (Context7 on a fresh install), it says
  “Tools not listed yet. Refresh tools lists them.” / “尚未列出工具。点“刷新
  工具”即可列出。”, and only a server listed with none says it offers no
  tools (owner, 2026-11-25, SET-49.8 A). A key missing on this device, of
  any kind, is added: its row and its dialog's title read Add key (a URL
  kind's field keeps “URL with its API key”), and the Tools card says “No key
  is saved for this server on this device. Add it with Add key.” / “此设备上
  没有保存这个服务器的密钥。请通过“添加密钥”添加。”; a setup page, which has
  no such row, ends it “Enter its key above.” / “请在上方输入密钥。” (owner,
  2026-11-25, SET-49.3 A). Until the key store answers (a locked keyring
  retries for seconds; one that can't answer never does), a built-in server
  known to wait for its key (never set up, needs one: GitHub on a fresh
  install) reads Add key from the first frame, with no Remove key or Set up
  again, the signal the chat's count uses; other servers keep their label
  until it answers (owner, 2026-11-27, SET-52.4 A). A URL kind's dialog
  (Add key or Replace URL) keeps Save greyed until its field holds an http
  or https address with a host, as Connect takes one; other text says under
  the field, in error red, “Enter the server's whole URL, with its key in
  it.” / “请输入服务器的完整 URL，其中包含密钥。”, an address Connect would
  refuse for its safety (plain HTTP to another computer, a username in it)
  says Connect's reason there, and saving refuses a value with no http or
  https address and host from anywhere, as the field is the server's
  address too (owner, 2026-11-27, SET-52.3 A; XC-70.5 A). Context7's setup
  page with its field empty keeps a key only when one is saved on this
  device; otherwise it connects and saves keyless, as its field says (owner,
  2026-11-25, SET-49.2 A);
  a saved row is Changed by the saved hashes, and its Review lists the
  tools first for the new definition. Tool choices save on change, so the
  page never asks before leaving. An entry whose key is optional (Context7)
  offers Add key while keyless, and Replace key and Remove key (confirmed)
  once it has one; each switches the stored auth kind and the key store
  together, keeps the tool choices and lists the tools again. GitHub, whose
  token is required, has Remove key (confirmed: “Remove the token?”) and
  Set up again once its token is saved: Remove key deletes the token and
  keeps the server and its tool choices, so it reads Needs a key and Add
  key opens its setup; Set up again opens that setup on its own address
  (token, Read-only, tools), saving over the same server. Its header says
  Read-only or Full access under the token, the host being the same for
  both addresses (owner, 2026-11-24, REG-308 A). With a token saved on this
  device, the setup's token field left empty keeps it, as Context7's key
  field does: Connect is enabled, and the field's hint, shown while it is
  focused, says “Leave empty to keep the saved token” / “留空则保留已保存的
  令牌”; GitHub shows a token once, when it is made (owner, 2026-11-30,
  SET-57.5 B). Every
  dialog's Cancel closes it with no result, as Back and the barrier do
  (`FormDialog`; Add key's Cancel had stayed open, owner, 2026-11-16).

A tool row (`McpToolTile`) shows the tool's title (semibold) with a Changed
(tertiary tint) or New (accent tint) badge beside it, its `AppSwitch` (“Use
<tool>”) at the end, up to four lines of its description, then a 48 px fold
(“N inputs”, or “Full description” when only the description is cut) that
opens the whole description and each input: name, type and “required”, its
description and allowed values, what the model is sent. A Review text button
follows under a changed tool, then a `SettingsPickerRow` for Approval (Always
ask / Ask when risky / Always allow; owner, 2026-11-15). Its help is a line
for the chosen one (none for Always ask), then, for a tool Buddy reviewed as
read-only, a line saying so; on Ask when risky such a tool has one line
instead, saying it never asks (“Buddy reviewed this tool as read-only, so it
never asks.”), and the lines speak of “the chat”, as no chat is open there
(owner, 2026-11-16, REG-267 line 17 A). Ask when risky's line goes on: “While
another Custom server's tools are on, it asks from the first message.” /
“开着其他自定义服务器的工具时，从第一条消息起就会询问。” (owner, 2026-11-18,
REG-276.7 A). Word joiners keep the Chinese lines' words whole, the never-asks
line's 已将, 工具, 审核, 只读, 因此, 从不 and 询问 too (owner, 2026-11-18,
REG-276.11 A). Each choice keeps the definition it was made on
(`McpToolPolicy.definition`, beside its hash). Review opens a dialog 420 px at
most: what changed since then, as Before and Now (name, description, each
input added, removed or changed, the rest of the input schema as JSON, the
server's hints), or the whole new version when no copy was kept; Cancel and
Accept. The rest of the schema includes `required` when its list changed in
a way no input's row shows (its order, or a name with no input), and a
description whose only change is spaces or line breaks at its start or end
says so under Description (“Only spaces or line breaks at its start or end
changed; the words are the same.”); its JSON is drawn as a code block, as a
chat's MCP tool call draws its output, never as plain text (owner,
2026-11-25, SET-49.1 A and its note). It includes `properties` too when
neither side lists an input through it (an empty `properties` added or
dropped); a title equal to the tool's name added or dropped says under Name
“Only the title the server sends changed; the name shown is the same.” /
“仅服务器发送的标题有变化，显示的名称相同。” over Before and Now (None for
no title); an input whose schema is true or false shows as a changed input
with its raw schema as JSON; and, as a last check, a change no section
shows brings the whole definition, before and now as JSON, under Whole
definition (完整定义), so Review never shows only its title (owner,
2026-11-27, SET-52.1 A). Accept keeps the tool on and sets it
back to Always ask, unless
it is a reviewed read-only tool of its gallery entry (coordinator,
2026-11-14; MCP_PLAN §12). Why: the server's own words are untrusted, so the
user reads them before a changed tool is offered again.

MCP image output tells the helper/model “shown to the user” only when the same
image passes the card's character, base64 and decoded-pixel limits; otherwise
it says “not shown to the user” (REG-284.3 A). This tool-output text stays English.
A call's details show under Output only what the server wrote (its text, a
link it sent, a file's text), never these notes about pictures, audio and
files, which only the model gets; its pictures show as before (owner,
2026-11-18, REG-276.8 A).
The chat's Tools sheet, the agent pages and the Workshop's proposal card draw
each gallery server's own glyph (`mcpServerIcon`, XC-61.5 A); Settings › MCP
servers leads the built-in servers with their owners' logos instead (§3,
`McpServerLeading`); custom servers keep the plain server icon.
The Workshop helper sees full ordinary server hosts, but only the final two
domain labels when a custom server's host itself may hold a secret. Gallery
hosts and hosts whose secret is solely in a path remain unchanged (REG-284.7 A).
Settings section labels expose their own heading nodes (XC-61.1 A). Menu picker
triggers expose button and expanded/collapsed state; an open menu is a named
route scope with reachable Dismiss, and background actions leave the semantics
tree. An open dropdown list (`MenuPickerField`) closes when the window changes
size (APP-24 line 1) or the system's theme or language changes, and opens in
the new look when tapped again (owner, 2026-11-30, XC-73.4 A). Panel dropdown menus live in the root overlay so blocking background
semantics does not block their own rows (APP-23 A). The options bar of Chat,
Draw and the Workshop, and its folded button on a narrow screen, say
collapsed, then expanded while the options dropdown is open (“Model
settings, button, collapsed”; owner, 2026-11-18, APP-27.2 A); Chat's bar
with no model, which opens the agent picker sheet, has no such state. Each
of the bar's cells keeps 4 px on either side, so two text readouts side by
side, as the Workshop's and Free talk's Reasoning effort and Temperature,
stand at least 8 px apart at any text size (“Auto  Auto”, never “Auto Auto”,
with larger text on a computer; owner, 2026-11-30, XC-73.2 A). Tools hub and Navigation
editor grids use a 140 px minimum target: a 360 px phone has two 156 px hub
tiles (148 px in the Navigation editor), while 320 px retains one column
(APP-24.3 A). The hub's grid starts 16 px under the top bar and 16 px in from
the sides, as every page's first item (the layer rule, §4); the Navigation
editor keeps its 24 px.



### Network (proxy)

Settings › Network (网络) sits right after Web access, above Navigation bar:
how Buddy connects, after the online services it reaches (owner,
2026-11-26, proxy: "we need to add a proxy mode in settings, that user can
add a proxy, all connections should go through user's proxy"). Its row's
subtitle is “A proxy for every connection Buddy makes” | “为 Buddy 的所有连接设置代理”;
its icon `AppIcons.settingsNetwork`.

- **Page.** A `SettingsInfoBanner` (with a proxy on, every connection goes
  through it; one that can't reach it fails, never going around it), the
  PROXY section's `SettingsCard`, then Test proxy and Save, and a closing
  banner naming what the proxy can't carry: links opened in the browser, the
  system's file and photo pickers, sharing and app store updates. The card
  holds, 16 px in: the **Use a proxy** row (its name in `bodyLarge`, a
  status line under it in `bodySmall` onSurfaceVariant: “Every connection
  goes through 127.0.0.1:7890.” or “Buddy uses no proxy.” | “Buddy 不使用代理。”,
  true with or without a system proxy and for the page reader (owner,
  2026-11-27, XC-71.7 A, without “of its own”), then the `AppSwitch`);
  **Type** (`MenuPickerField`: HTTP, SOCKS5); **Host** and **Port** on one
  row, Port 120 px wide, digits only, or, where Host beside Port would cut
  its hint or its longest error (measured as the fields draw them, as
  `BesideOrBelow` measures: a 320 px phone, a 360 px one in English), Port
  on its own line under Host, each the card's width (owner, 2026-11-27,
  SET-51.5 A); **Username (optional)**; **Password (optional)**, obscured
  and enabled once a username is typed; **Connect directly to**, two to six
  lines, with its help under it. Labels float above their fields; fields are
  8 px apart.
- **Saving.** The switch applies at once. On saves the fields with it, and
  stays off, naming what's missing or wrong under each field, until every
  field is valid (Host and Port filled in; a username, password and direct
  list it can use; an HTTP proxy's password, with a username, neither
  empty nor holding a `;` nor a space at either end, which dart:io's proxy
  string can't carry: “An HTTP proxy's password can't be empty, contain a
  semicolon or start or end with a space.” under Password; owner,
  2026-11-27, CH-9 B: only credentials typed on the page are held to it,
  so a stored password, saved before or restored, or one the key store
  couldn't read at launch, keeps working while other fields are saved);
  off keeps the fields. Edited fields wait for **Save** (a
  `FilledButton` at the row's end, enabled only while they differ from what's
  saved). Leaving with edits unsaved asks “Discard your changes?” (Keep
  editing / Discard), the back swipe included (`GuardedBackSwipe`).
- **Test proxy.** The shared `ConnectionTestAction` (its Stop in its place
  while it runs) and `ConnectionTestResult` under it, which here reserves
  nothing (`reserve: false`; the provider dialogs keep their fixed two-line
  slot): the help sentence sits 4 px under Test proxy and Save, 8 px under
  the drawn outline, and a result, when there is one, goes between them with
  all its lines, never cut (owner, 2026-11-27, SET-51.18 A). Test checks the
  fields as typed, unsaved, by one HEAD request through the proxy to
  `https://example.com/` (IANA's reserved example domain), and only a tap
  sends it; the result says how long the answer took, or what failed at the
  proxy (`proxyProblemText`), or, when the proxy reached example.com but the
  certificate that came back through it isn't one this device trusts (what
  a proxy that inspects https sends), “The proxy works, but example.com's
  security certificate isn't trusted on this device. The proxy may inspect
  https: use another proxy, or have it pass Buddy's connections through.” /
  “代理可用，但本机不信任 example.com 的安全证书。代理可能在检查 https 流
  量：请换用其他代理，或让它直接放行 Buddy 的连接。” (owner, 2026-11-28,
  SET-54.8 A), or, for any other failure, a TLS one included, that
  example.com couldn't be reached through it.
- **Routing.** One place: `BuddyHttpOverrides` (`HttpOverrides.global`, set
  before `runApp`) gives every `HttpClient` the app or a package makes
  `NetworkProxy`'s `findProxy` and connection factory: dio's adapter,
  `Image.network`, `WebSocket.connect` and the Deepgram socket, mirror
  probes. The page reader (`WebFetcher`, which pins its own sockets) asks
  `NetworkProxy.tunnel`; a word's Youdao recording is fetched in Dart and
  played from its bytes, since the platform players fetch a URL themselves.
  Each word's recording, per accent, is kept in Buddy's temp folder for the
  run, so a repeat tap plays it at once with no request (owner, 2026-11-26,
  Recording cache B). A failed download, an empty answer or a web page is
  never kept; at most 8 MB are kept, the least recently played going first.
  Quitting starts their deletion and never waits for it (`QuitCleanup`): on
  macOS every quit (its orderly shutdown before `_exit(0)`), on Linux and
  Windows the window close and Quit in the quit question, on Android when
  Buddy's activity ends with its engine. Back sends Buddy to the background
  on every Android (APP-33 A), and iOS gives no reliable quit notice, so
  there, after a crash, and for a file Windows still holds, the next
  launch's temp-folder sweep removes them; Delete all data removes them at
  once.
  Through an HTTP proxy a plain `http://` request goes to the proxy in
  absolute form (`GET http://host/path`, its Proxy-Authorization with it),
  as HTTP proxies expect, so a proxy that tunnels only port 443 (Squid's
  default) still carries it; `https://` and WebSockets (RFC 6455) tunnel
  with `CONNECT`; SOCKS5 tunnels everything with its `CONNECT`, username
  and password (RFC 1929) when set (owner, 2026-11-26, plain http B). The
  absolute-form route names the proxy by a token for the settings'
  generation, so a client's pooled proxy connections never outlive a
  change; credentials dart:io's proxy string can't carry (a `;`, surrounding
  space, an empty password) tunnel with `CONNECT` instead: the page refuses
  such a password (CH-9 B), so only one saved before or restored from a
  backup made then, or such a username, still does. Every way sends
  host names to the proxy, which resolves them. With the proxy on, a
  connection that can't be made through it fails with a `ProxyException`;
  nothing falls back to a direct connection. This device's own addresses
  (`localhost`, 127.0.0.0/8, `::1`) and the local network's
  (`isLocalNetworkHost`: private, link-local and unique-local addresses,
  `.local` names) always go direct, the proxy on or off (`alwaysGoesDirect`;
  owner, 2026-11-30, DATA-67 A: a server there answers only on the user's
  own network, so a proxy elsewhere could only read what it was handed, a
  key-less server's plain HTTP included, before failing; a company proxy
  that is the only way to an internal 10.x server is no longer used for
  it), as do the hosts the bypass list names (host names exactly,
  `*.suffix` for subdomains, IP addresses, CIDR ranges, which match numbers
  only: no name is looked up).
  Connections wait at launch until the saved proxy is loaded. A change of
  route closes every connection already open. Off, connections go as
  dart:io makes them: direct, or through the proxy the `http_proxy` /
  `https_proxy` environment variables name, except the page reader
  (`WebFetcher`: web_fetch, Scribe's Summarize, a reply's approved
  pictures), which always connects directly: it resolves and checks each
  address itself, against DNS rebinding. This device's own addresses and the
  local network's never go to that proxy either, whatever `no_proxy` lists,
  as Go's standard library treats localhost (owner, 2026-11-30, SET-57.7
  A): the HTTPS rule lets a key go over plain HTTP to this device only
  because it never leaves it.
- **Errors.** A request the proxy couldn't make names the proxy wherever it
  surfaces to the user (`describeError`: “Can't reach the proxy at
  127.0.0.1:7890. Check it in Settings → Network, or turn the proxy off
  there.”; toast “Can't connect through the proxy”), whether it can't be
  reached, needs or refuses the credentials, can't connect onward, isn't
  that kind of proxy, or accepted the connection but answered nothing to
  the handshake (“The proxy at 127.0.0.1:10809 accepted the connection but
  didn't answer. Check its type and port.”: SOCKS5 chosen for an HTTP
  proxy's port, which waits for a whole request; owner, 2026-11-27,
  SET-51.8 B). Stored errors keep it (`proxy_<kind>` codes). A 407 to
  an absolute-form request is the same refusal, never retried, whatever
  Proxy-Authenticate headers it carries: dart:io hands `authenticateProxy`
  one with exactly one, and the page reader, which sends plain http to
  sites, takes one with none or several as the refusal too; a proxy's 502
  to one is an answer like a server's. No provider, MCP server or search
  engine is reached that way: plain HTTP goes only to this device or the
  local network, which connect directly (DATA-67 A). A page read
  or web search the proxy couldn't make tells the model only what failed,
  in fixed words that name neither the proxy's address nor anything it
  answered (“web_fetch failed: The network's proxy couldn't connect to the
  site.”, `ProxyException.messageWithoutAddress`): the address is what the
  user typed into Settings, not what they gave the model. The page reader
  tries plain http after a refused https tunnel, through the proxy too.
  The places whose own sentence would blame something else name the proxy
  too (owner, 2026-11-27, SET-51.7 A): Settings › MCP servers (and a tool
  call's details, from the `proxy:<kind>:<address>` code a server's row
  keeps), a web-search key's recheck (“Exa: Can't reach the proxy at …”),
  Scribe's Summarize of a link (the address from `WebFetchException.proxy`,
  never from its message) and Lookup's and Saved words' recordings; other
  failures keep their own words. Deepgram's listen socket gives its
  client the socket's 10 s as its connection timeout, so a proxy that
  never answers fails naming the proxy within it, not as a time-out.
- **Page reader.** With the proxy on it sends names, not addresses: the
  name-level refusals (`localhost`, single-label names, `.local`,
  `.internal`, `.home.arpa`, private addresses written as numbers) stay; a
  public name the proxy resolves to a private address is the proxy's
  network's to refuse.
- **Storage.** The fields in the settings table (`network.proxy.*`), the
  password in the secure key store (`network.proxy.password`), read only
  when a username is set and the store holds one, asked first, so a
  password never stored (a SOCKS5 proxy saved without one, a restore
  without API keys) raises no “couldn't be read” notice on Linux, and one
  stored that can't be read still does; that notice and the hardware one
  name Settings → Network, where it is typed again (owner, 2026-11-28,
  DATA-64.1 A). Delete all data deletes the password.
- **Backups.** A backup carries the fields with the other settings and the
  password only with **API keys**, as a provider's key travels (owner,
  2026-11-26, proxy backups B), and only with the fields: a backup with API
  keys but without App settings leaves the password out, as its restore
  could never write it (owner, 2026-11-27, DATA-62.7 A). Back up's
  **API keys** row says so whatever App settings is, in the Backup
  guide's words: “… MCP server tokens, the WAQI token and your proxy's
  password (with App settings) …” | “……MCP 服务器令牌、WAQI 令牌及代理密码
  （需同时包含应用设置）……” (owner, 2026-11-28, DATA-64.4 A; the WAQI token
  named since the owner's WEATHER-TOKEN.2 A, 2026-12-01). The proxy is a
  destination for every connection, so a restore that would turn one on, off
  or point it elsewhere (both off counts as the same) is a row of the
  restore's address review, unchecked as every row is: **Proxy for every
  connection**, its badge **Turns a proxy on**, **Changed URL** or **Turns
  the proxy off**, this device's and the backup's proxy as
  `socks5://user@host:port` (off: “Off: no proxy” | “关闭：不使用代理”; owner,
  2026-11-27, XC-71.7 A; a proxy turned on labelled “Address” | “代理地址”, not
  the providers' 接口地址), a differing Connect directly to list under them,
  and, for a proxy turned on, the note that every connection would go
  through it and that one this device can't reach is turned off in Settings
  → Network. With a proxy row in it, the review's heading and hint name the
  proxy (“Review the addresses and the proxy before finishing” |
  “完成恢复前请确认地址和代理”, the hint adding that an approved proxy carries every
  connection Buddy makes); without one they keep REG-263.12 A's words
  (owner, 2026-11-27, DATA-62.11 A). Declined, this device keeps its proxy;
  the password restores only with the proxy it belongs to (approved, or the
  same as here), bound to it as a provider's key is to its address. A
  restored proxy takes effect as the app restarts after the restore; if it
  can't be reached, every request fails naming it, and Settings → Network,
  which needs no network, turns it off.

### Provider card

`SettingsCard` wraps an `ExpansionTile` with a transparent divider. The
collapsed state shows provider name and `kind · base URL`. The expanded state
shows model rows, a divider, and `ProviderActionsFooter` with Edit, Browse,
Model, and Remove actions. They form one evenly spaced row where it fits;
otherwise (every phone) two rows of two, Edit · Browse over Model · Remove,
each column centred in its half of the card. A column's buttons are as wide as
its widest, with their icons at one start edge, so Edit's and Model's icons line
up instead of each being centred by its label (owner, 2026-11-11, SET-33.17).
Providers & models and Voice & speech's cloud cards share this footer.
An agent's or a skill's History card wraps its version's `ExpansionTile` the
same way (a transparent divider, no line along its top or bottom open or
shut), so an opened version keeps the card's hairline all round, in light and
dark (owner, 2026-11-28, AGT-57.3 A).

States:

- configured with models
- configured without models
- missing API key
- expanded and collapsed
- destructive removal confirmation where the existing controller requires it

### Model row

A `ListTile` shows display name, API identifier, and concise provider-specific
settings such as voice. Provider-management rows expose Edit model and Remove
model only.

Language-model rows also expose the shared Tags action and render assigned
tags as small tag pills, each name whole (`TagPill`, SET-47 line 5). Cloud speech model rows render their automatic voice
tags as chips and have no Tags action; their API name stands alone, the STT
or TTS tag naming the kind (owner, 2026-11-25, SET-49 line 10 A). On a provider card narrower than
600 px, both kinds of row put their buttons (Tags, Edit model, Remove model;
Edit model and Remove model on a cloud row) on a right-aligned row under the
name, API name and tags; wider cards keep them beside (§4, SET-34, SET-36.2;
one layout, `ProviderModelRow`). Internal routing
metadata such as `voice:` and `mode:` remains invisible and is preserved
whenever tags change. Provider model rows reuse `ModelTagChip`; model-picker
tags deliberately keep their smaller borderless radius-6 presentation for
dense selection lists.
A tag Buddy seeds (Local, Live, Batch and the six starter tags Daily, Coding,
Vision, Reasoning, Fast and Cheap) shows by its fixed id in the app's
language (`tagLabel`: 日常, 编程, 视觉, 思考, 快速, 便宜 in Chinese) while its
stored label stays English, so backups are unchanged; a tag the user made
keeps the name they typed (owner, 2026-11-24, SET-47 line 9 A).

### Model and voice discovery

Browse lists show recommended current entries first. Preview, legacy, and
secondary entries remain reachable through the shared **Show all** control.
Every model Add/Edit form requires a nonblank **Display name**, shows the
localized required-name validation, and disables submission until it is filled.
Why: a missing name must neither discard a form nor expose a raw API ID as its
new label. Existing saved names are not rewritten. Browse still keeps a vendor
label or seeds a readable name with `readableModelName` for later editing
(`anthropic/claude-opus-5.5` → Claude Opus 5.5), without claiming exact branding.
Provider APIs are used when they expose authoritative account-specific data;
otherwise Buddy uses a documented static catalog and keeps manual entry as the
fallback.
An empty shared model picker offers **Providers & models**, closes its sheet,
and pushes that exact settings page; Back returns to the originating tool. A
voice picker (`voice: true`) pushes its speech section,
`/settings/providers?section=speech`, like every other speech setup action
(owner, 2026-11-06, XC-36.2).
A search that matches nothing in a picker that has models says **No matching
models** (没有匹配的模型) without that button; the button belongs to an empty
picker only (owner, 2026-11-06, XC-36.11).
The picker's message, No matching models or No models with its button, keeps
the 16 px inset of the title and search field above it and centres its lines,
the button's label included; Providers & models' load error is padded and
centred like its empty state (owner, 2026-11-11, REG-243, recommended option).
Browse's error, empty and stopped messages are centred in the room the sheet
leaves and, where that is less, scroll from the top like the picker's
(XC-41.18), so Retry and Edit can be reached on a phone on its side or at the
largest text (owner, 2026-11-11, REG-247.12, recommended option). They use the
shared `ScrollWhenShort`, as the tool pages' messages do.
Browse voices (a cloud speech model's Speakers) does the same for its stopped,
error and no-match messages: its Stop keeps the sheet open with Stopped and
Retry, a failed load shows the shared error panel with Retry, and Retry loads
the voices again (owner, 2026-11-18, XC-68.6 A); a filter that matches no
voice says No matches there (SET-45.2 A).
Browse's filter field is 8 px under its title; the first model is 16 px
under the field, or, where speech models are split, the STT/TTS tabs 8 px
under it and the first model 16 px under the tabs (the layer rule,
DESIGN.md §4; they were 12, 16, 12 and 12).
In Browse an added model's ✓ is centred in the 48 px slot of the + button
that the models not yet added show, so the rows end in one column (owner,
2026-11-11, SET-33.1, recommended option); the cloud speech Browse is the
same list.
The agent editor's skill picker words a miss the same way: while skills are
left to add, a search that matches none of them says **No matching skills**
(没有匹配的技能). "Every skill in the library is already on this agent." is for
a library with nothing left to add, and an empty library shows "No skills
yet…" (owner, 2026-11-07, AGT-28 line 4).
Single-capability checks replace only their originating 18 px glyph with
`CircleStopButton.forIcon`, preserving its highlight and target. The capabilities
header Stop is reserved for full Auto-detect; each Stop cancels its own ticket.
Where the Capabilities heading wouldn't fit beside Auto-detect, Auto-detect
goes on its own line under the full-size heading, and each capability's name
draws a word too wide for its room smaller, never split (§7) (owner,
2026-11-25, SET-49 line 11 B, with the owner's note: "but should align the
"auto detect" button and the word "Capabilities""). The button's box, which a press
highlights and which is the Stop's outline while probing, starts where the
heading's text does, so its icon sits 12 px in from the word (owner,
2026-11-27, SET-51.15 B). The fit is tested on the whole heading on one line,
so on a 320 px phone it goes under in Chinese as in English and 模型能力
stays on one line (owner, 2026-11-29, CAP-HEADING-FIT A; the SET-49 card
had said nothing splits in Chinese).

### Pill lists

Every list of pills the user owns, Lookup's Recently looked up, Weather's
Recently used and a country's cities, a cloud speech model's speakers and the
model tags, is edited in one shared editor (owner, 2026-11-20). The list itself
shows plain pills with no buttons on them; a pinned pill carries a 12 px
filled pin, in the accent and leaning 45°, inside its top end corner (2 px
from the top, 3 px from the end), and a screen reader hears it as Pinned
(PILL-1 B). The pin is a mark, not a button: the pill keeps its tap and its
target. A chip draws it through `PinMarkBorder`, a hand-painted pill through
`PinMarkPainter`.

The pencil (`AppIcons.edit`) at the end of the list's header raises the
editor in the app's picker sheet, at the standard height, as tall as the
model picker (owner, 2026-11-20): the list's title ("Edit recently looked up",
"Edit recently used", "Edit {country}", "Edit speakers", "Edit tags") with
"Drag to reorder. Pinned items stay first." under it. Each pill is a row at
least 48 px tall with 10 px corners: the drag handle in a 40 px slot, the
name, which wraps between words and makes every row as tall as the longest
needs, then Pin and × in 48 px slots, the × on the sheet's end line. The
pinned rows come first, tinted with the accent (12% light, 24% dark) and
their pin filled in the accent, with a line under them (PILL-2 C); the
others are `surfaceContainerHighest`. Each group is its own reorderable
grid, so a drag never crosses the line, and the group a drag can't reach
fades to 40% while it lasts. Pin moves a row to the end of the pinned; Unpin
to the front of the others. Pin's hover is the accent at 14%, ×'s the grey
(owner, 2026-11-20). As many columns as give each row 240 px: one on a
phone, two in a wide window's 520 px sheet. Each row is one screen-reader
stop carrying the moves within its group; Pin and × are buttons inside it.

A removal says Removed and an unpin Unpinned, each with Undo (REG-156),
except where the list's own rules say otherwise: the speakers are staged
until the model is saved and show no Undo (XC-36.10), and a tag's × is named
Delete and asks first (REG-247.35). A list filled only by use (the recent
words, Recently used, a country's cities) closes the sheet when its last
item goes; the speakers and the tags keep theirs, with their own Add. Pinned
recent words and places keep their slots past the cap (12 words, 6 places),
the others filling the rest newest first. Not lists, and unchanged: Call's
topics, the model picker's shortcuts, a result's phrases, attachments and
Draw's mask, a skill's agents, choices and filters, Translate's language
pickers, and a model's Tags dialog, which follows the tags' order.

### Cloud speech speakers

Cloud Speech model forms have the full **Speakers** editor: wrapping speaker
pills, import, browse, and manual add/edit/remove controls. Speaker edits,
removals included, are staged until the model dialog is saved: Save commits
them, Cancel leaves the model and its speakers unchanged, so removing a speaker
shows no Undo toast (owner, 2026-11-06, XC-36.10). The block's header keeps
Import, Browse voices and Edit speakers at its end: beside the title while
they fit, otherwise on the row under it, still at the right edge, where Edit
speakers may wrap under the others (owner, 2026-11-11, SET-33.3, recommended
option).
Edit speakers uses the 32 px icon-button highlight, as Import top voices and
Browse voices beside it do (owner, 2026-11-11, REG-247.14, recommended
option), and opens the speakers in the shared pill editor ("Pill lists"
above; SET-31's in-place edit mode superseded, owner, 2026-11-20): a name
opens that speaker's details, and Add speaker sits under the list. A pin or
a removal there is staged with the rest, so it shows no Undo, as above.
SPEECH-27.5 (owner seventh review, 2026-11-06): saving a cloud TTS model whose
API name moves between OpenAI TTS and Gemini TTS on the OpenAI-compatible route
clears its speakers, its picked voice and its Call voice, including voices
imported in that dialog. Why: each family rejects the other's voice names, so a
kept voice would fail every read; voices are imported again after saving.

### Call options

Call Options tabs are one compact 34 px row at the default Text size from
360 dp wide: each slot is its localized label plus the tab's two 1 px borders,
rounded up, and a tab has 6 px vertical and no horizontal padding. They wrap
into two visible rows when five labels or their scaled slots cannot fit. Labels
wrap naturally and height grows; no horizontal scrolling or ellipsis.
Why: narrow phones at large Text sizes must expose every option by name, and at
the default size one row keeps the options in view (owner, 2026-11-06).
The Speed tab scrolls, as the other four tabs do, where the sheet is too
short for it (a phone on its side, the largest text), so its slider and hint
are a scroll away rather than cut off; where it fits it sits at the page's
top, 16 px under the tabs (owner, 2026-11-11, CALL-38, recommended option;
2026-11-28, CALL-55.4 A). A voice with
no speed control says so in the tab's 24 px sides, its lines centred
(CALL-39.1, recommended option), the sentence centred in the page; on a page
too short to centre it, it starts 16 px under the tabs (owner, 2026-11-28,
CALL-55.4 A).

Call learning aids are topic suggestions, reply hints, session titles,
persisted grammar feedback, and pronunciation analysis of available recorded
user audio (Free talk, below, has none but titles). Transcript action buttons use compact visual chrome with readable
UI-scaled labels. A turn's chips (Pronunciation, Grammar, and Replay and
Read) share the widest chip's width whichever panel is open between them, so
opening one moves nothing; the panels keep their own width (owner,
2026-11-11, CALL-39.5, recommended option). The Grammar panel's wand sits on
the corrected sentence's first line as `FirstLineIcon`, no taller than that
line (19 px at the default size; CALL-39.3, recommended option). The tips are
plain text under one selection area, so they end where their label and the
learner's bubbles end and can still be selected and copied, across tips too
(CALL-39.6, recommended option).
Learner-requested help (Show tips) has a 35-second deadline; a failure is only
logged, with no notice and no Stop aids control. Automatic hints/topics,
grammar, title and review work never expose a Stop either; the circle interrupts the tutor and End
stops the call. The tutor is never interrupted by voice: the microphone stays
closed while the tutor thinks and speaks, so speech or background noise cannot
cut it off; tapping the circle stops the reply and listening resumes (owner,
2026-11-07).
Read, Hear again, Replay and pronunciation word recordings are unavailable
while the tutor thinks or speaks; the circle remains the way to interrupt
it (owner, 2026-11-17, CALL-45.7 A).
A US or UK word recording that can't play hands the microphone back, then
raises Lookup's notice, “Couldn't play pronunciation. Check your
connection.” / “无法播放发音。请检查网络连接。”, or the proxy's sentence when
the proxy failed, as Read and Hear again give theirs (owner, 2026-11-27,
CALL-54.2 A).
Without a reply model (including Chat's followed model), starting Call refuses
before greeting or listening (IMP-37 A).
Failed pronunciation checks keep a red failed chip and the stored provider
cause, with Retry from the saved recording for at most three attempts total;
a successful retry restores the normal feedback (CALL-45.3 A).
Retry has no arrow or spoken hint while its request runs, pronunciation is Off,
the recording is absent or unreadable, or three attempts have been used.
While its request runs, and while the recording is checked, the arrow's place
stays empty, so the turn's chips keep one width (owner, 2026-11-18,
REG-303.12 A). Availability is checked asynchronously, once per recording
reference, and remembered rather than read again each time the chip appears;
Retry uses the model selected now, never the earlier scorer (owner, 2026-11-18).
Final-save titles run in the background under session ownership; New and History
never wait for the model. Interrupted idle History reviews resume when Call
becomes visible again.
Deleting Draw or Call cancels that session's title immediately, before Undo;
Undo restores saved content without resuming the cancelled title request.
Deleting a call also stops its pronunciation checks at once, waiting or
running, so nothing of it is sent after Delete. After Undo, a turn whose first
check was stopped has no pronunciation feedback and no Retry; a turn whose
Retry was stopped keeps its earlier failure and Retry (owner, 2026-11-18,
CALL-49.1 A).
Grammar WHY, ALT usage notes and pronunciation explanations use the UI language;
corrected, alternative and repeat phrases stay in the practice language.
Their requests name that language (en or zh), and an Auto-detect call's topics
request names the app's language it opens in; the privacy pages say so (owner,
2026-11-26, DATA-59 "Call feedback language" A and "Call auto-detect" A).
Every reply's request, tutor and Free talk, tells the model the date and time
in UTC, labelled UTC, and that it doesn't know the learner's local time or
time zone, so it greets by no time of day and guesses none until they say
(`_timeBlock`; owner, 2026-11-26, DATA-59 "Call clock" A): the local time,
set against when the request arrived, told the provider the UTC offset.
Its words: “It is now Thursday, 2026-11-26, 15:28 UTC. You do not know the
local time or time zone of the person you are talking to, so do not greet
them by the time of day or guess what time it is for them; if they tell you,
go by what they say. Use the date when it is relevant and ignore it
otherwise. Their date may be a day earlier or later than this; if they ask
the day or the date, give it as UTC's and say it may differ where they are.
Never announce the time unprompted.” The learner's date can be a day either
side of UTC's, so the model gives UTC's and says so (owner, 2026-11-27,
CALL-54.3 A); nothing more about the learner is sent.
Call has no share or export action: a text-only transcript was not useful, so
Share is offered only in Chat and Draw.

Free talk (自由对话) is the Level tab's fourth row, after Advanced: a spoken
conversation set up like a chat (owner, 2026-11-24, then their redesign the
same day). It is no tutor (`CallLevel.isTutor` false): no level directive or
tutor rules, no topics or tips (the bar drops Show tips), no grammar or
pronunciation check (a turn said there is marked `freeTalk` in its saved
grammar state and is never checked, at any level), and no Redo (greyed, as End
and Mute are before a call). Read, Replay, Hear again, Report and the greeting
stay; recordings are kept for Replay. The top bar becomes Chat's two rows
(`ToolHeaderBars`): Chat's own option row and model row (`ChatOptionsBar`,
`ChatModelBar`, shared with Chat) on Free talk's own options
(`callFreeTalkOptionsProvider`, a `ChatOptions` kept in the settings for every
Free talk call, FREE-1 A), drawn in Call's dark colours, text without a style
of its own (the model row's app name with no chat model set up) in the dark
theme's ink, as Chat's is in the app's. The bar and its
options dropdown stay dark; every sheet it opens follows the app's
appearance, as Call's Options and History do: Select model
(`ChatModelBar.pickerInAppTheme`, opened from the navigator's context), Choose
agent, Skills and MCP servers (owner, 2026-11-25, CALL-53.3 A). Its Skills
sheet says a change there changes every Free talk call
(`chatSkillsHintFreeTalk`), and its approval card's notes say “This call …”
in English (`McpApprovalWord.call`; Chinese keeps 此对话, which fits a call;
owner, 2026-11-25, CHAT-54.2 A), as does its warning when the servers offer
more than 40 tools: “This call's MCP servers offer 52 tools. Buddy sends at
most 40 with each reply, so 12 were left out. …” / “…Buddy 每次回复最多发送
40 个…” (`mcpCallToolCap`; owner, 2026-11-27, REG-314.5 A; Chat keeps
`mcpChatToolCap`, and the Workshop says “This session's MCP servers …” /
“此会话的 MCP 服务器……”, `mcpWorkshopToolCap`, owner, 2026-11-28, DOC-AA15.14
B). Its agent rules are
Chat's (`applyAgentOptions`, `agentOptionsOverridden`), and the warning under
the agent's card when the agent turns on tools the model can't use
(“Talker needs tools; this model can't use them”, `AgentChatExtras`) names
Free talk's own agent, never Chat's, as Chat's names Chat's (owner,
2026-11-28, CHAT-57.4 A); web access starts on
(FREE-3 A); Show reasoning is left out, since a call shows no reasoning. It
talks only with a model chosen for it in its top bar and follows no other,
neither the reply model nor Chat's (owner, 2026-11-26: “we need user to
choose a model, otherwise show a message like what's in chat and refuse to
start”); a model saved there before stays its model. Its model row picks no
default (`ChatModelBar.picksDefault` false): with none chosen it reads
Select model / 选择模型 and saves nothing. With none, the call doesn't start,
when Call opens or on a tap: no greeting, nothing heard or sent. Where the
conversation goes it says why as Chat's empty chat does, in Chat's look (its
icon and centred lines, in Call's dark colours; `_FreeTalkNoModel`): with
chat models set up, “Choose a model in the top bar first.” / “请先在顶部栏选择一个模型。”
(`toolErrorNoModel`); with none, Chat's own “Add a provider and model to get
started” / “先添加一个服务商和模型即可开始”, “Open Settings → Providers & models to
connect one.” and its Providers & models button. A model chosen there then
starts the empty call, as opening Call does. An idle, empty tutor call refused
with “No model is set to reply” and then switched to Free talk drops that
error and its watch, so only Free talk's message shows, and a model then
chosen in the top bar starts the call (owner, 2026-11-27, REG-314.2 A). Its
pop-up, if still on screen, goes at once at the switch, and one not shown
yet never shows; a different pop-up raised since stays, and Notifications
keeps the error (owner, 2026-11-27, CALL-TOAST B;
`NotificationService.closeToast`). So does a refused tutor call with turns
on screen (opened from History, ended with End, or one whose reply model
went away mid-call): the switch gives way to an empty Free talk call, and
the refusal's pop-up goes with its error (CALL-55 line 5). A
Free talk call opened from
History waits for a tap, and while it has no model its error line says the
same: “Choose a model in the top bar first.”, or with no chat model “Free
talk has no model to reply with. Add one in Settings → Providers & models.” /
“自由对话没有可用于回复的模型。请在“设置 → 服务商与模型”中添加。”, the underlined “Settings →
Providers & models” opening that page. With no chat model set up at all, that
sentence also pops up once a run as a notice of its own
(`NotificationAction.providers`; owner, 2026-11-25, REG-312.1 A); tutor
levels keep “Options → Models”. Options → Models is greyed there with a line
saying why. A reply with no text says “The model returned no reply. Choose
another model in the top bar.” / “模型没有返回任何回复。请在顶部栏换一个模型。”
(`callErrorEmptyReplyFreeTalk`), with no link, its notice with no Options
action; tutor levels keep their sentence and its link (owner, 2026-11-27,
REG-314.1 A). The reply is asked for as Chat asks: the
agent's instructions and skills (`AgentComposer`), then Call's spoken-reply
rules, as the one system message; reasoning and temperature where the model
takes them; web search and page reading and the MCP servers' tools
(`mcpTurnTools`) for a model with Tool calls, run by Chat's tool loop in
`LlmService` while the call shows Thinking, with Chat's approval card
(`McpApprovalCard`) in the reply when a call needs it; Keep context's history
(all of it, or the latest turn). Each reply keeps what it took in, the web
or a third-party tool's output (`CallTurn.evidence`, saved in its grammar
state), as a chat's reply keeps its tool steps, so a call opened from History
asks before a page read only where a reply really took in MCP output; a reply
saved before 2026-11-25 counts as untrusted only, so risky MCP tools ask and
page reads don't (owner, 2026-11-25, REG-312.3 A).
`ChatTurnRequest.readAloud` swaps the search tool's and its results' `[n]`
citation rule for naming a source aloud; a source number or a tone tag written
again after a tool round is dropped from the transcript, and the read-aloud
path's cleanup (`sanitizeForSpeech`) stays the second line of defence. A level
change across Free talk starts a new call of that kind, as a Language change
does, so every call is one kind (FREE-2 A). A call with no turns is the kind
its level starts until it is live (`callIsFreeTalk`), so a Free talk call shows
its own bar from its first frame (at launch too: the saved level is read
before the app draws, with the other launch preferences, so Free talk's bar
is never preceded by the tutor's; REG-312 line 11; so are Call's language,
which a new call starts in and the tutor's bar names, and Free talk's own
options, its model among them, so none shows its default first; CALL-50 line
4; and Tips, so with Tips off the
tutor's bulb is never lit, not even for a frame), and a
level change across Free talk while it starts starts it again as the new kind
(owner, 2026-11-25, REG-312.2 A);
opening one from History sets the
level to match (Free talk, or the last tutor level). History marks a Free talk
call with `AppIcons.callFreeTalk` (a speech bubble), known from its turns'
mark, so no column was added. Why: the owner asked for free speech with a
model, no tutor, all of Chat's options in a two-line bar, the checks and tips
gone, Redo greyed, and output that fits being read aloud.

### Add-resource row

A `SettingsCard` containing one `ListTile` is the sole entry point for adding a
provider. Its label names the resource directly, such as “Add cloud
provider”.

Language models has its own Add provider row below its provider cards. Avoid a
page-wide floating action that could be mistaken for adding a speech provider.

### Forms

Use `FormDialog`, `MenuPickerField`, and standard `TextField` controls. Required
identity and connection fields come first. Every provider dialog, adding or
editing, of any provider kind, shows its connection fields through
`ProviderConnectionFields`: **Display name**, **Base URL**, **API key**, in that
order, below the kind or vendor picker when there is one. Every model dialog in
Providers & models (language and cloud speech, adding or editing)
starts **Model type** (where the dialog has one), **Display name**, **API
name**, in that order; the field is always labelled "API name" (`modelApiName`,
zh "API 名称"), never "Model API name". Display name carries no hint in any
model dialog; its required-name error and the API name hint remain (owner,
2026-11-06, SET-24.3). Provider-specific model settings are
shown only when the adapter supports them. Low-level transport, audio format,
raw headers, prompts, and tool configuration remain internal.
Add and Edit provider forms keep an `AppSpacing.sm` gap above Test connection.
Where its label wraps (a 320 px phone at OS text ×2), each line is centred in
the label ('Test' over the middle of 'connection') and the button keeps its
width (owner, 2026-11-11, SET-33.2, recommended option).
Edit provider of an OpenAI-compatible provider that has a key slot shows a
text button under the API key field, end-aligned: **Remove key**; once tapped
the field's placeholder reads "Not set" and the button **Keep key** (an undo).
The key is deleted only on Save and kept on Cancel; the provider is then saved
as one added key-less. Other kinds, and a key-less provider (no slot), show no
button (owner, 2026-11-30, REMOVE-KEY A). The slot needs no saved key: a
provider a restore without keys brought back has a slot with no key, its field
reading "Not set", and Remove key then Save makes it key-less too (owner,
2026-11-30, SET-57.10 A).
Deepgram tests authenticate the key, not merely fetch its public model list;
scope refusals say authenticated but limited rather than invalid key.
Provider credentials never follow HTTP redirects or WebSocket
handshake redirects. A redirected provider request explains the refusal and
names only the destination origin; URL credentials are never shown. Missing
or malformed Base URLs fail at use with the provider-edit remedy, not a generic
model-settings error. Security refusal alone keeps Add/Edit forms open, with
one exception: a cloud speech model whose Add or Edit fails to save keeps its
dialog open with everything typed, under the same error toast ("Could not add
the model." / "Could not update the model."), so the user can retry. The row
and its staged voices are written in one transaction, so a failed save leaves
nothing half-added (owner, 2026-11-06, SET-22).
Search keeps its engine fallback after a redirect refusal, but reports one
engine-deduplicated warning even if a later engine succeeds; the warning names
the engine's Endpoint override, not a Base URL, and mentions the API key only
when the refused request carried one. Explicit key rechecks show the same
redirect remedy. Draw can restore or select a model
whose saved address is now refused without failing its capability load;
Generate still enforces the endpoint rule and shows its localized explanation.


All text inputs, searches, multiline editors and dialog fields use the same
`AppRadius.sm` rounded rectangle as Chat history search. The theme owns the
outline; avoid local default `OutlineInputBorder` overrides. Borderless inputs
inside a shell and read-only text areas retain the same corner radius. A
read-only text area (the OCR tool's text, Translate's text sheet) copies a
selection across its lines with their line breaks, a blank line as a blank
line (review, 2026-11-23): Flutter joins selected Text widgets with nothing
between them.

`FormDialog` insets its body by `AppSpacing.sm` at the top so the first outlined
field's floating label, which sits on its top border, is never clipped. Stacked
fields keep an `AppSpacing.sm` gap, as in the model dialogs' Display name, API
name, Context window and Max output tokens. An inline action beside a field,
such as the tags dialog's Add next to New tag name, ends on the dialog's
content edge, so its right edge lines up with Save below; the tags dialog's
Add is also Save's size (`FormDialog.submitMinWidth`, set by the wider label).
At large system text Material draws a dialog's title and body sides smaller
(a third at ×2) but not its actions'; `FormDialog` scales its scrollbar
gutter and its actions' padding by the same factor, so at ×2 the title, the
fields and Save all end 8 px in and Add stays above Save; ×1 is unchanged
(owner, 2026-11-11, XC-50.7, recommended option).
Where the room above the keyboard is too short for a `FormDialog`'s title and
actions together, such as a 360 px tall phone on its side with a tall keyboard,
the whole dialog scrolls, title and actions with the body (SET-46). It does so
too where the room holds them but not the field being typed in (its whole box
and the body's paddings, the inset above the first field included), such as a
phone on its side with the keyboard up, and the field then shows whole above
the keyboard (owner, 2026-11-19, SET-46.3 A). Everywhere else only its body
scrolls, and once the dialog has followed the keyboard up, or stopped
scrolling whole, the body shows the field whole too.
Manage tags on Providers & models is a `FormDialog` too: a fixed title, a
scrolling body in two parts (owner, 2026-11-21, TAGS-1 B): a small-capitals
Tags heading with the pencil that opens Edit tags over the dialog at its
end, the tags plain under it across the body's width, a line, then a New tag
heading over the name and the colours; with the scrollbar gutter,
and Close and Add tag as its actions. On a phone with the keyboard up the field
stays above the keyboard and the colours are a scroll away (owner, 2026-11-06,
SET-23); where the room can't hold the title, the actions and the whole field,
as on a 320×568 phone at text size 2.0 under a 270 px keyboard, the whole
dialog scrolls instead (owner, 2026-11-19, SET-46.3 A).
A `FormDialog` may ask for a least body width (`minBodyWidth`) for a row that
mustn't wrap: where the usual 40 px side insets leave the body narrower, they
narrow just as far as it needs, and only when no less than the page's 16 px
margin is enough; otherwise they stay and the row wraps. Manage tags asks for
its six colours' width (6 × 48 px), so they keep one line from a 368 px
window up (27 px insets at 390) and wrap below it, as the owner accepted
(owner, 2026-11-21); a model's Tags dialog asks the same for its six colours
(owner, 2026-11-24, SET-47 line 6 A); every other form keeps its insets.
A form that adds a key (Add provider, Add cloud speech provider, Web access's
Add key) keeps its Add greyed out until the key field holds more than spaces,
and Enter in a blank field does nothing (SET-09; owner, 2026-11-24, SET-47
line 7 A). So does every other form with a required field: Weather's Add a
city, Rename (whose title must also differ from the current one), Manage
tags' Add tag, a model's Tags dialog's Add, the speaker form's Save (a name
and a voice ID) and an MCP server's key dialog (Add key, Replace key, Replace
URL); before, each kept its action live over a blank field, and pressing it
did nothing and said nothing (owner, 2026-11-25, XC-70.5 A).
The Delete all data confirmation is a scrollable `AlertDialog`; once the
keyboard inset has held still for 150 ms it scrolls its field into view above
the buttons, so on a 360 dp phone the warning scrolls away while typing. The
explicit scroll is needed because the dialog animates its keyboard padding
after the field already has focus (owner, 2026-11-06, DATA-37).

Saved-content search is local: Chat and Workshop reuse the message FTS index;
it holds every version of a reply, so a word in any version finds its session,
which opens on the version last chosen, perhaps without that word (the
in-conversation Search looks only at what is shown; owner, 2026-11-16,
UNC-334);
Draw history includes every saved prompt, and Call history every saved
transcript turn. Translate text/image, Scribe and Saved words offer a simple
text filter over the already loaded card/word list. These lists, and the others
filtered as the user types, find an item by one rule: every word typed is in
it, in any order, ignoring case and Latin accents (“red apple” finds “The apple
is red”, “cafe” finds “Café”), each word in any of the item's fields (a call's
title or any turn, a Draw session's title or any prompt), through one matcher,
`ListSearch` (lib/core/list_search.dart, folding as the pickers fold): Draw's
and Call's History, Translate's, Scribe's and OCR's cards, Saved words, the
Agents and Skills pages, the backup history picker, the agent editor's skill
picker, a chat's Skills sheet (beside its fuzzy match of a name), the
Workshop's Attach a session (its Draw sessions), Browse models and Browse
voices, and the Workshop helper's own lookup with its `agents_list` and
`skills_list` tools, by name and description, as the Agents and Skills pages
(owner, 2026-12-01, HELPER-LISTS A). Words are what spaces separate, so
Chinese typed without them is one word, found as typed. Chat's and the
Workshop's History keep their FTS index,
which takes the words in any order too but needs them in one message or all in
the title, and matches accents exactly; the model, font, currency and unit
pickers and the MCP server lists keep their fuzzy ranking (`fuzzyScore`;
Settings › MCP servers by the owner's choice of 2026-11-14) (owner, 2026-11-30,
XC-73.6 A). Their shared fold (`foldForSearch`, lib/core/fuzzy.dart) reads every
accented Latin letter as its base letter, as Unicode breaks it apart (“nǚ” reads
“nu”, “Phở” “pho”), from one table in Buddy's code, and drops an accent mark
written on its own after a Latin letter (“e” and a separate acute read “e”);
Greek, Cyrillic and other scripts keep their accents, and English and Chinese
are only lowercased, so a keystroke costs what it did (owner, 2026-12-01,
XC-73.15 A). Filtering never removes stored content or makes provider requests.
Translate, the OCR tool, Scribe, Saved words and the Chat, Draw, Call and
Workshop History drawers share one search field (`HistorySearchField`), the
app's one search box (§4's One search box: 36 px tall at the default text size;
it grows with larger text, keeping 4 px above and below the line, rather than
cutting the line off, owner, 2026-11-08, XC-40). Translate, Scribe and Saved
words show theirs only after Search, a magnifier at the top bar's end as in Chat
and Draw (`HistorySearchToggle`), is pressed: the field opens focused above the
list, and Search pressed again, or Escape in it, hides it and clears the search;
with nothing to search the button is dimmed (owner, 2026-11-22), and Saved
words' is left out with its view switch (owner, 2026-12-01). There, as in the
OCR tool, Search is a layer between the top bar (or Translate's language
bar) and the cards, 8 px under it and 16 px above the first card, staying
above the cards as they scroll; on a list shorter than 360 px it heads the
list instead (the layer rule's Search line, DESIGN.md §4).
Chat's, Draw's, the Workshop's and Call's Search
(`FollowingListSearchButton`) is dimmed the same way before there is
anything to search, and also disabled, looking the same, while no
conversation list is built for it to open in (an empty Chat, Draw or
Workshop, Call with its opening topics above the list): a screen reader
hears it disabled, Tab skips it and a tap does nothing. It works again as
soon as a list is built; in Call with the topics in the list, the dimmed
Search still opens an empty bar (owner, 2026-11-25, XC-70.17 A).

Translate source and Scribe main input keep Enter as a newline on every
platform. Ctrl/Cmd+Enter has no run action, and neither field shows a run
shortcut hint; run only by tapping the appropriate action button. Translate
keeps “Type or tap mic…” / “输入或点麦克风…” as its input hint.
Why: these fields hold long, multi-paragraph text, not messages; Scribe's three
Rewrite actions also make a single run shortcut ambiguous. Only message
composers (Chat, Draw and Workshop) use the conversational Send
key preference and its modifier shortcut, retaining IME-composition protection.

Scribe's instruction field reads **Extra instructions (optional)** /
**额外指示（可选）**, a hint short enough for one line on a phone, and the field
is as tall as the typed instruction rather than its hint, so the bulb and ×
sit on the instruction's lines; with the field empty the hint shows whole,
wrapped at large text, never cut (owner, 2026-11-11, recommended option,
TOOLS-38.8).

Scribe's Search shows the notes whose title, text or shown result holds what
is typed, and, whatever its text, the note the focus is in (its fields and its
own buttons, so Tab reaches them) until the focus has left it and no press is
down on the list, and a note while it runs, with its Stop: a Format or Rewrite
run replaces what Search matched from its first words, and when the run ends
the note leaves only if its new result doesn't match (owner, 2026-11-28,
TOOLS-51.2 A, Translate's rule of TR-44.9 A, TR-47.6 A and TR-47.7 A, and the
OCR tool's of TR-44.6 A). A note keeps its place in the list when a note above
it leaves or joins, so its field keeps the focus.

Scribe keeps transport JSON private. If a cutoff Summarize cannot parse a useful
summary, or any mode receives no visible output, retain the previous result and
show the existing actionable warning above it. Copy, Save and persistence keep
that retained content; the failed attempt's finish reason is not attached to it.
Useful structured summaries and visible Format/Rewrite partial Markdown may
replace the result with the cutoff warning. Scribe Save uses `SaveToFileButton`:
a temporary green check and Saved tooltip, no success toast; native save/share,
cancellation and failure reporting are unchanged. Its result row is Copy, Read,
Save and Report; Read is Translate's `TranslateReadAloud` (detected language,
its own Stop, the shared English-only warning) and appears once the result
stops streaming, since each new part would end it, and Report, as under a chat
reply, once the result is complete.
Why: a failed retry must not erase useful writing or expose private JSON.

Translate language pills size to their longest localized option, including menu
padding and checkmark gutters, so both the trigger and dropdown stay single-line;
the gutters sit right beside the option, with no gap between them and it, and
Swap's 48 px target sits against the pills with no gap outside it, its circle
keeping 7 px each side: the English pair is 310 px at the default text, so a
360 dp phone keeps one row in English and Chinese (owner, 2026-11-11,
XC-45.19).
Both pills then take the wider one's width (`MenuPickerField.optionsWidth`):
in one row Swap sits on the page's centre, and where the pair takes two rows
the target's row keeps Swap's 48 px on its end side, so the pills stack on one
line with Swap beside the source and the bar no taller; where equal pills
wouldn't fit one row but their own widths would, they keep their own widths
and the row (owner, 2026-11-11, recommended option, REG-247.18 + TR-30.1).
Where the bar would leave the list less than a card's top bar and one line
(96 px), as at 568×320 with OS text ×2 and Text size 20, it heads the list
instead, above Search, and scrolls away with the cards: the names stay full
size and Swap's 48 px target stays, the list takes the whole body and nothing
overflows, and its pills and Swap are controls Scroll to bottom keeps clear
of. Where the bar goes is decided as the body is laid out, the bar first and
then the list in the same pass, so no frame shows the bar cut over an empty
list, on opening or on turning the phone (owner, 2026-11-11, recommended
option, REG-242 follow-up); while it heads the list the bar is still laid out
out of sight at its own width, and goes back above the list when it fits again
(640×360 at the same text keeps it there); an input method's window never
moves it (owner, 2026-11-11, recommended option, REG-242).
Other pill pickers retain their explicit sizing. An empty language uses the
pill's own error border with the same `AppRadius.sm` corners, never a second
outline. Each menu disables and greys the other side's concrete language;
Auto-detect is source-only. Swaps reverse both values atomically; Auto-detect
becomes an empty destination. A legacy equal-language pair becomes an empty
destination on restore or swap. The layer rule (DESIGN.md §4) places the bar
and Search: the bar keeps 6 px above and below its pills, the room Swap's
48 px target takes beside them at the default text, at every text size, so
the gaps are measured from the pills: 8 px from the top bar to them and from
them to Search, 16 px from them, or from Search, to the first card, and 16 px
between cards. Search is a layer between the bar and the cards, staying above
them as they scroll; on a list shorter than 360 px
(`HistorySearchField.pinnedMinHeight`, the OCR tool's rule) it heads the list,
under the bar when the bar heads it too (owner, 2026-11-24, the layer rule's
Search line, DESIGN.md §4); an input method's window never moves it, as it
never moves the bar (owner, 2026-11-29, HIST-SEARCH-IME A). No matches is
part of Search's layer, still 8 px under the field (REG-303.26 A), the first
card 16 px under it.

Translate keeps text and image translations in one list; there are no Text and
Image modes. The list's scroll position and Search are kept in its controller,
so Translate opened again from Tools looks as it was left, as the tab does
(owner, 2026-11-08, TR-27.5); a Search kept this way filters the list on open.
Each card's source toolbar shows Choose image and, on Android/iOS,
Take photo beside the microphone, Clear and Copy, all in 48 px slots. Their
gaps shrink from 16 px to a 4 px minimum to fit the pane; below that, one **+**
(Chat's add-attachment glyph, turning 45° when open) holds every source action
and opens to show them under it, with dictation's Stop taking the + slot while
folded. While OCR readiness is checking, Choose image and Take photo show a
centered spinner labelled “Checking OCR…” / “正在检查 OCR…”. It dismisses when
the check finishes: ready continues to the requested picker; other readiness
states show the existing notice and remedy, and check failures show an error.
A picture the missing model stopped keeps that notice only until the model is
ready: downloaded from its card's own button or in Settings, the notice goes
and the picture waits to be translated again; while the card's download runs,
its notice shows the download's progress (owner, 2026-11-22).
Text is typed or pasted, never attached as a
file. Every card, text or image, has a top bar and a bottom bar, and its panes
render between them: the bars draw no line, but their space is the card's own.
The two bars are the same one 48 px row (`kTranslateCardBarHeight`), the same
small inset from the card's top and bottom edges and the same gap from the
panes, so they mirror each other. A top bar too narrow for its actions folds
them into a +; the translation's Read stays out of it, so its Stop stays in
view.
A text card's top bar holds the source actions, the translate arrow and the
translation's Read, Clear and Copy. A Copy with nothing to copy (no text, or
only spaces) is greyed and does nothing, as Read and Delete beside it are, so
it never empties the clipboard; the rule is the shared `CopyButton`'s, so it
holds for every Copy, Chat's under a reply with no text too (owner,
2026-11-25, XC-70.4 A). Save beside a Copy follows the same rule, in the
shared `SaveToFileButton`: with no text, or only spaces, it is greyed with
Copy's disabled look and offers no file, as in an empty code block's header
(owner, 2026-11-27, XC-71.2 A). Each pane's Clear (✕) is greyed while the pane
is empty and nothing runs in it: the source's while it has no text and the
card isn't dictated into, which it would stop; the translation's only while
it shows nothing at all (no words, no red line, no “Stopped”) and isn't being
translated, which it would stop: a tap removes a red line or “Stopped” alike
(owner, 2026-11-27, XC-71.5 A; XC71.5-ERROR C). The translation's Read is
greyed and does nothing while the card is translated, a run that keeps the
earlier translation until its first words included, since the next words
would end its reading; it reads once the run is over, and keeps its place
meanwhile, so the bar doesn't move, as Copy keeps its place on an empty pane
(owner, 2026-11-30, XC-73.5 A). While a text card is translated its arrow is
the spinning Stop, the run's only sign: its translation pane shows no spinner
of its own while it waits for the first words (owner, 2026-11-27, TR-47.6 A's
note). Until then it shows the translation it had, its marks (Stopped, a
cut-off line) waiting, and the first words (words, not spaces) replace it; a
run that fails, finds no model, is stopped or is cut off by the app's end
before them leaves the translation as it was, and saved so: a failure's red
line above it, a Stop leaving no Stopped mark, and an ending at the output
limit or the safety filter its cut-off line above it (owner, 2026-11-28,
TR-01 A). A reply that ends as it should with no words at all failed:
Translate's own line, “Translation failed.” / “翻译失败。”, stands above the
translation kept, or alone on a first run, as a failure's line does, and the
card is saved as it was before the run (owner, 2026-11-30, TR-54.9 A). That cut-off line shows as a failure's does, until Buddy is left:
the card is saved as it was before the run, so after a restart it shows its
translation alone; a card that had no translation saves its line, which a
restart brings back (owner, 2026-11-29, TR01-READINGS B). The cut-off line
keeps the language it appeared in when the app's language is switched while
it shows, as a failure's line does (owner, 2026-11-30, TR01-LANGUAGE A). An
image card's top bar holds, centred, the batch
progress and Stop while working, then View full screen, Save to device,
Translated text and Retry, which translates the image again into the current
target language. A model or languages chosen apply to the next run: a run
takes its model and languages as it starts, so a card translated, or being
translated, keeps its own until it is run again (owner, 2026-11-25, TR-44.5
A: "translate should do the same"). A batch count that wraps (320 px at OS text ×2) ends each
line beside the Stop (TR-30.3), and while an image is saved Save's own icon
becomes the spinner, Save disabled, as in the full-screen viewer, so no
button moves (TR-30.4; owner, 2026-11-11, recommended options). Save draws a
picture shown smaller again at its own size; when that drawing fails (a
picture past the device's graphics limit, low memory) or gives none, on the
card or in the viewer, nothing is saved and an error toast, kept in
Notifications, says "Could not draw the translated picture at full size, so it
was not saved." (owner, 2026-11-25, TR-44.4 B). Every picture Save (this one,
Draw's and every full-screen viewer's) on a full phone, or to a full disk on a
computer, says "Not enough storage space. Free some space and try again."; a
file that cannot be written for any other reason keeps "Could not save the
image. Check storage permissions and try again." (owner, 2026-11-30, DRAW-50.2
A).
The bottom bar holds the shared red delete, centred
(`TranslateCardBottomBar`); the centre divider ends above it. Each image is its
own card laid out like a text card: the source on the left and the translated
overlay on the right, two equal panes scaled to fit (`BoxFit.contain`, at most
480 px tall). Both panes always stay side by side with the divider and grip
between them: a pane whose image cannot be shown (the file is gone, or that
pane's decode failed) shows a broken-image icon and "This image is no longer
available." while the other pane still shows its image; a gone file adds the
reason once under the panes (owner, 2026-11-06, REG-196.10). A pane that
cannot show its image sets the pair's height to its notice, at least the 120 px
image box, with the divider and grip between the panes and the delete below, so
the sentence never runs over the delete or the next card; a pane still showing
its image keeps its image box (owner, 2026-11-08, REG-227). View, Save and
Retry need the translated pane; without it they keep their slots but are
disabled. Stored Translated text and the bottom bar's delete remain available.
Both panes decode to fit the pane's box × DPR (capped at 1600 px a side),
keeping the image's shape, so an image whose shape is not known yet is never
decoded larger than the pane (REG-196.13). While a window's width keeps
changing, both panes keep their previous decode, drawn scaled, and decode for
the new width once it has held for 250 ms (TR-35 line 3).
Translate's **Scroll to bottom** (滚动到底部), the list's floating arrow, sits
centred 16 px above the list's foot unless it would cover a card's control
(its delete, translate arrow, reorder handle or a bar's action): then it takes
the free place on that row nearest the list's end side, 16 px in, or, where
that row has none (a stacked card's top bar), rises just above its controls
(TR-28). At rest it moves there in 200 ms. While a drag, a fling or the list's
own animated scroll moves the list it isn't drawn, tappable or read by a screen
reader; as the list stops it shows at its place at once, so it never jumps
between places (owner, 2026-11-11, TR-28.2). A wheel step leaves it shown,
drawn at its place at once. Where the list's size changes (the window turns,
or the language bar goes into or out of the list), and wherever its 200 ms
move would cross a control, it is drawn at its new place at once too, so no
frame draws it over a pill, Swap or a card's control (owner, 2026-11-11,
TR-28.2 option B, follow-up). The OCR tool's card list has the same arrow
(`CardListScrollToBottom`, shared with Translate, fed by `CardListArrowFeed`;
owner, 2026-11-24, XC-69.7 A): shown once the list is more than 50 px from
its end, clear of the cards' bar actions and Delete, and a press scrolls back
to the newest card and the add card, held there as Translate's is while the
cards there settle (`settleAtBottom`). Scribe's notes have it too (owner,
2026-11-27, TOOLS-50.3 A): shown while the list is more than 50 px from its
end (Scribe opens at its top, so a long list shows it at once), clear of a
note's Rename and Delete, its mode, Add instructions and the instruction's ×,
its action buttons or Stop, Retry, Show and the result's Copy, Read, Save and
Report, and of the +; a press scrolls to the newest note and the +, held
there in the same way.
Switching between the original and
the translation belongs to the full-screen viewer. A working image is scanned
(IMG-13 A, owner, 2026-11-22): a light sweeps down the translated pane while
OCR reads, each line found is outlined, and each batch's translations fade in
as they arrive (`TranslateScanLayer`). With the system's Reduce motion the pane
dims under a 0.60 surface scrim instead, and an opaque surface label in
onSurface says the stage, "Reading text" then "Translating", with no spinner.
Only a unit the model marks as a heading is drawn bold (IMG-12 B, owner,
2026-11-22). Its translated-text sheet has Copy and
whole-result Read aloud, reusing text Translate's owned speech control and
saved target voice. Playback is explicit, cancellable on Stop/close and uses
shared temporary missing-voice feedback.

Cards keep their creation order: a new text or image card goes to the bottom,
above the blank card, and only a drag or an explicit screen-reader Move action
moves a card, with one exception: a text card left with no text becomes the
blank card at the bottom again, or goes away when a blank card already exists,
so there is never more than one (`settleEmptiedCard`). Dictation keeps a
card's text until it hears a word, which then replaces it; a dictation that
hears nothing leaves the card as it was (owner, 2026-11-27, TR-46 A). One
card is dictated into at a time: while one listens, another card's
microphone ends that dictation and listens into the card tapped (owner,
2026-11-28, TR-49.6 A), at once: the first dictation is cancelled, its final
decode or upload with it, so its last words are lost; its card keeps what it
shows, which may not be the text its final decode would have given, and no
late result of it lands in either card (owner, 2026-11-29, TR496-WAIT B).
Clearing a pane with ✕, or dictation into an empty card that ends empty,
settles it at once. Text deleted by hand settles
it only once its field loses focus, and then only while no card field has
focus, no press is down and no card is lifted: moving a card rebuilds the
cards below it, which would drop a field's focus, and would point the reorder
list's held indexes at other cards. Each card's centre divider
is cut around a `TranslateDragHandle` (a 48 px target over a 20 px grip) with a
4 px gap on each side; the lifted card casts its shadow from its own surface.
The blank card is always last and a card emptied of text cannot move; both
grey their handle and offer no screen-reader Move actions. The placed card just
above the blank card offers only Move up and Move to the start, so every Move
a screen reader lists moves the card (REG-196.11). The blank card
takes its place with its first text, where
it already is, so typing never moves it. Each card stores its position
(`order`); history saved before positions sorts by the creation time in its
id. A moved card lands just after the visible card above the drop, or, dropped
at the top, just before the visible card below. Those neighbours come from the
full list, cards hidden by Search and cards waiting for Undo included, so the
card never shares their position and stays where it was dropped when they show
again. It takes the midpoint of that gap (one step past an end), which must lie
strictly between its neighbours; only a gap with no precision left spreads every
card a whole step apart again, cards waiting for Undo included.
At window widths up to `kShellCompactBreakpoint` (600 px) a text card stacks:
the side-by-side card turned a quarter. The source bar is its top bar and the
translation's bar its bottom bar; the horizontal divider row between the panes
carries translate (pointing down) at the left, the handle in the middle and
delete at the right, each in a 48 px slot. Both texts are inset to start at
the translate circle's left edge and end at the delete circle's right edge,
with the same `AppSpacing.md` gap above and below the divider row. An empty
translation keeps one line of room, measured in the style the translation is
drawn with, so a blank card's two halves match (owner, 2026-11-11,
recommended option, TR-30.5). Image cards stay side by side at every width.

Draw refusals are a narrow shared-error exception: localized primary text,
accurate moderation/access/size remedies, plus optional collapsed Provider
details. Details require separately identified prose from a non-empty, non-HTML
HTTP response body; app and transport diagnostics never acquire provider
provenance. Redact configured API keys, credential-bearing header values (even
short ones), and credential patterns before retention; routing/debug values
are not secrets: `x-portkey-provider`, `X-Debug` and Portkey's listed routing
headers (Azure model name, API version, resource name and deployment ID; AWS
and Vertex region; Vertex project ID; trace ID). Any other header whose name
contains a credential word stays redacted, so an unlisted Portkey header fails
closed. Never dump JSON or interpret
details as markup, links or instructions. The disclosure header is a dense
48 px target without decorative divider lines. Why: optional diagnostics should
stay quiet without shrinking the accessible hit target or misattributing errors.
Gemini ESCALATION is safety; PUP_LIMITED_DISABLED is a neutral provider-settings
block, not evidence that account verification fixes it. Only `model_not_found`
identifies an unavailable image model; other HTTP 404s use a neutral request
remedy. Unreadable output is distinct from no image or a text reply, and valid
sibling images survive. For OpenAI-compatible Images generation Buddy asks
`grok-2-image` and `grok-imagine-image` (and their dated or hyphenated
variants) for inline picture bytes (`response_format: b64_json`); GPT Image
and other families are sent no response format, and Buddy never downloads a
returned picture URL, so a reply with only a URL is unreadable output (owner,
2026-11-18, DRAW-34 A). An xAI picture model (a name with “grok” and “image”)
is guessed with xAI's own shapes, Aspect ratio's Auto, 9:20, 9:19.5, 1:2, 9:16,
2:3, 3:4, 1:1, 4:3, 3:2, 16:9, 2:1, 19.5:9, 20:9, 21:9 and 5:2, sent as a
top-level `aspect_ratio` (`ImageParamStyle.aspectRatio`), with no Size, Quality
or Resolution and native `n`, so Variations go in one request; a saved model's
image options are re-guessed only while every one of them is still Buddy's
guess from the name, and the edit form sends the shape as `aspect_ratio` too.
Retry leaves out a card's saved options its model no longer lists, as the
prompt box does, reading them from the model's saved settings, so an older
card's 5:4 or 4:5 is not sent to xAI (owner, 2026-11-18, DRAW-38 A; Retry's
rule covers every model's cards, at the coordinator's direction). Chinese
names this feature 画图 throughout, including Agents, history and
notifications; unrelated chart plotting terms stay intact.

Settings › Agents and Settings › Skills (two rows, above MCP servers and Web
access; owner, 2026-11-14) share one page layout (`LibraryPage`): the title, the search
row over the list and one round + (`SpeedDialButton`; owner, 2026-11-21)
whose ways pop out around it as small round buttons: Import from file
(owner, 2026-11-24; was "Import from a file"), Create in the Workshop,
Create from scratch. The + and its ways are flat,
plain colours with no shadow (the + the accent fill, its ways the accent
at 15% on the surface), and each way's tooltip sits on its side away from
the +, above the one straight up and beside the others, so it covers no
other way and not the × (owner, 2026-11-22). The +'s own tooltip (New …,
Close once open) sits above it, clear of its circle (Material's sat 24 px
from the centre, over the circle's edge): closed 4 px above it; open
centred between the × and the way straight up, which leave it 32 px, so
it is at least 24 px tall with 8 px sides on every platform (4 px each
side then; a taller one, from larger text, never comes within 2 px of the
×). The ways' tooltips take the same least height and sides, on a phone
too, so every tooltip of the dial is one size, a little smaller than other
phone tooltips (owner, 2026-11-24, XC-69 line 3 A). Every one of them keeps
the +'s 16 px margin from the window's edges, unless that would put it over
its own button (owner, 2026-11-24). While the ways are open the focus stays
in them, as in a menu: opened from the keyboard the first way has it, Tab
and Shift+Tab go round the three ways and the × only, never to the dimmed
page under them, and Escape, Back, a tap outside, the × or a way closes
them and gives it back to the + (a `FocusScope`, not a modal barrier, so a
screen reader still reaches the ways; owner, 2026-11-25, APP-30.2 A).
Settings ›
MCP servers is the same page, its Import a shared server file (owner,
2026-11-16, request 29; § MCP servers). Each
list ends with the room the button takes, so its last row scrolls clear of
it, and where the page's search row would leave no row's room above the
button (a phone on its side at OS text ×2) the row scrolls with the list as
one page (AGT-33.7). The search field is inset 16 px at the sides, in line
with the rows, as the skill picker's (AGT-38.12), 8 px under the top bar,
and the first row starts 16 px under it: the search row's own 8 px and 8 at
the list's top, which scroll with the rows (the layer rule, DESIGN.md §4;
it was 8). The field is the app's one search box (§4), 36 px, so the row is
52 px: the owner chose the Agents row's 48 px box for the three pages over
the then 36 px `HistorySearchField` (UNC-292 B), then 36 px for every box,
the row shrinking with it (owner, 2026-12-01, BD-SEARCH-HEIGHT C). A page
in place
of rows sits its message above the button: where the search row, the message
and the button don't fit (a phone on its side at OS text ×2), the page opens
scrolled to its end, or short of it where the end would take the message's
first line under the toolbar, the search row a swipe down away, but not while
the search field has the focus (AGT-38.5). A search that finds no agent or
skill says "No matches" (没有匹配结果), as the Workshop's history does
(AGT-38.14).
An agent or skill's avatar letter or emoji follows the OS text size, drawn
smaller where it would outgrow the circle, so it stays centred and whole
inside a 15 % margin at OS text ×2, where it sat 5-7 px low and 翻 was cut
(AGT-37). The agent picker's empty note starts at the rows' 16 px edge
(AGT-38.11). (Owner, 2026-11-11, recommended options.)
Imported agent/skill files and Workshop proposals accept one trimmed grapheme
as an avatar, or none; `file:` image references remain reserved. Invalid avatars
show “Avatar: One emoji or character, or none.” and block Import. Existing saved
text remains intact for editor saves and version restores; avatars and import
titles draw only its first grapheme at the usual full size (AGT-47.1 A).
An import preview draws at most the first 100 skills (names and inline
instructions) and the first 100 problems. A line directly under each heading
gives the exact number not shown (“150 more skills not shown.” / “还有 150 个
技能未显示。”); the import still takes every skill, and every conflict still
asks (AGT-49.1 A, owner 2026-11-18).
A name, typed, imported or proposed by the Workshop's helper, can't hold a
line break, a tab, another control character or one of the invisible marks
that change text direction (U+202A–U+202E, U+2066–U+2069), which turned the
words after a name backwards in the sentences showing it: one message for all
of them, “Name: A name cannot contain line breaks, tabs or invisible control
characters.” (名称：名称不能包含换行、制表符或不可见的控制字符。). A name taken
from a file name has them as spaces; names saved before keep theirs (owner,
2026-11-18, AGT-51.1 A). Import and the Workshop refuse instructions or a Draw
agent's prompt prefix holding a character too complex to display safely
(over 64 UTF-16 units): “Instructions: Contains a character too complex to
display safely.” (指令：包含过于复杂、无法安全显示的字符。), under the field that
holds it, so a hand-made Draw file's prompt prefix written apart from its
instructions reads “Document: …” (文档：…), the checker's label for that field
(owner, 2026-11-18, AGT-48 A). Every way in now refuses such a character in a
name, description, avatar, instructions or prompt prefix, with that message
under the field's name (a name or description holding one said “At most 60
characters, please.” before): import, the Workshop, the agent and skill
editors' Save (“Couldn't save: Instructions: …”) and Duplicate (each
message followed by “Instructions: Contains …”), and History's Restore (the
Workshop's Undo, which reverted by itself until 2026-11-20, now asks the
helper, whose proposals pass the same check; owner, UNDO-AI A2);
leading whitespace doesn't hide one. A backup's Replace or Merge restores
everything else and leaves out each agent or skill holding one. An agent's
link to a skill left out is dropped, as for a missing skill, except in a Merge,
where it goes to this device's skill of that name, as before, or, in the
multi-part backup format, to its skill of that id. Its result lists each: “Not restored:
Tutor… (Name: Contains a character too complex to display safely.)”
(未恢复：Tutor…（名称：包含过于复杂、无法安全显示的字符。）), the name cut at that
character; one this device already has as it is goes unsaid (owner,
2026-11-19, too-complex characters: reject at every way in). Each list of
changes (an import's conflicts, the Workshop's
Changes, History, a backup's skill conflicts) shows at most 1,000 rows, then
the “…” it shows past 50,000 characters, so a file of thousands of blank lines
no longer freezes the preview it opens (owner, 2026-11-18, AGT-50 A).


Agent and skill editor Save actions start with the shared checkmark
`AppIcons.statusCheck` (commit this editor, not export a file). Skills use one
Markdown Instructions source with an optional Preview/Source action; Source is
initial. History (a saved skill's) and Import sit beside Preview in the
Instructions row, in its style and 48 px target (owner, 2026-11-16, request
30; Import was "Import from file…" under the source, History at the page's
foot; "Import…" until 2026-11-20, when the owner dropped the ellipsis); where
the row can't hold the label and the buttons they go below the label, and
below one another where one line can't. The agent editor's History (a saved
agent's) and Test sit the same way in its Instructions row (Prompt prefix
for a Draw agent), after the label and its token count, in the same style
(owner, 2026-11-20; they were at the page's foot, Test named "Test this
agent"). Used by lists the skill's
agents as pills (`ActionChip`), each opening that agent's editor; Back returns
to the skill, read again in case it changed.
The preview uses the same rounded input outline and themed Markdown renderer.
Preview uses `AppIcons.markdownPreview` (preview document), distinct from the
model-details eye; Source uses the code glyph.
Skills cannot grant tools; that responsibility is visible in agent settings,
so the skill editor carries no import, tools or Web-access help text under
its Instructions.

An agent's Name and Description and a skill's Name and Description are one
line each: Ctrl+V / ⌘V and the text menu Flutter draws (a computer's
right-click menu, Android's) paste each line break as a space
(`OneLinePaste`; owner, 2026-11-16, AGT-44.2; 2026-11-28, AGT-57.2 A). On
iOS the system menu keeps the system's own Paste in these four fields too,
which iOS never asks about, where a Paste of Buddy's own reads the clipboard
and can bring iOS's question whether Buddy may paste from another app; two
lines pasted there join with nothing between (“First lineSecond line”), as
a keyboard's clipboard suggestion's do, and the user fixes the name by hand
(owner, 2026-11-29, IOS-ALLOW-PASTE B). That holds on iOS 16 and later; an
iPad's hardware ⌘V, which Flutter handles in Dart, and iOS 15, whose menu
Flutter draws, keep Buddy's own paste, which joins the lines with a space
(“First line Second line”), and iOS may ask its question for ⌘V (owner,
2026-11-30, IPAD-CMDV A).

An already-saved skill description with an oversized character is kept off its
editor field. A localized notice and **Replace description** open an empty
replacement draft; the original remains stored until an explicit validated
Save. Opening, replacing and discarding write nothing. Save stays disabled
while that unsafe description remains (AGT-48.legacy A, owner 2026-11-18).
The agent editor does the same for a saved name (“This saved name is too
complex to display safely. The original stays saved until you save a
replacement.” and **Replace name**;
已保存的名称过于复杂，无法安全显示。原名称会保留，直到你保存替换后的名称。 / 替换名称) and a saved description (the skill's notice and **Replace
description**), each centred under the fields as the skill editor's is
(owner, 2026-11-19, AGT-52.4 B), with Save and Save
changes?'s Save unavailable until the replacement; its avatar picker opens
empty for such an avatar. Settings › Agents and Skills and Chat's agent row
draw such a name up to that character, then “…”, as an import preview does.
Nothing saved changes until a replacement is saved (owner, 2026-11-18, AGT-48
A).
Agent and skill pickers distinguish loading (spinner), failure (errorGeneral),
and successful empty results; their loaded choices, search, exclusions,
creation and No agent actions remain unchanged (AGT-49.3 A). Add from
library shows the same spinner while the server list loads and “Something went
wrong.” where it can't be read (owner, 2026-11-18, AGT-51.2 A).
Draw agent settings show only the model's supported size family and quality,
with Keep current / Model default / explicit inheritance. Unsupported stored
values stay visible with an explanation and are not sent. Multiple image billing
is explicit. All editor controls, explanations and actions use theme roles.
A removed pinned Draw model reads **Removed model**, with replacement help;
never rewrite the pin automatically. The Agents list, the Draw agent picker and
History name a Draw agent's pin alike (`agentModelPinLabel`): no pin is **Any
model**, an empty pin **Model default**, an unresolved one **Removed model**;
Chat rows keep **Any model** for an unresolved pin. Both Chat and Draw agent
editors expose labelled **Edit with AI**, and every agent row has a **Share** button;
**Test** is in both, opening a new chat or Draw canvas with the
agent (AGENT_DESIGN §5.4). History and Workshop settings diffs use the editor's
localized label/value lines inside the existing added/removed highlights, not
raw JSON, and read a saved effort as the agent's pinned model runs it.
A Chat agent's editor lists the MCP servers it names in a section of their
own right after Skills, drawn like Skills (owner, 2026-11-16, REQ-32): a row
per server with its icon, its name, “On in chats with this agent” / “Off in
chats with this agent” (在使用此智能体的对话中开启 / 关闭) and a switch (in its
place, as Chat's MCP servers sheet: Needs its address, greyed with the switch
off and locked and the agent's choice kept; Needs a key; Error), then
**Edit server** (编辑服务器: the server's page in Settings › MCP servers) and
**Remove from this agent** (从此智能体移除); **Add from library**
(从服务器库添加) at its foot opens a searchable picker of the servers in
Settings that the agent doesn't have (owner, 2026-11-21). Where Edit server and Remove from
this agent beside the switch would leave a row's text less than about 14
characters (14 of 14 px at the text scale, past the row's padding, icon and
gaps, the switch counted as Material's 52 px and the two 48 px buttons:
every phone held upright), they go under the text at the row's end, and
the switch stays at the row's end; the line under the
name wraps, never cut, and wider rows keep them beside it. At larger text, a
narrow tablet window follows the phone layout when the text would get under
about 14 characters; at ×1.0 every window wider than 600 px, a phone on its
side included, keeps them beside it. Either
way a screen reader and Tab reach the switch, then Edit server, then Remove
from this agent (owner, 2026-11-19, REG-275 A). A server the agent names that
isn't set up on this device is greyed as Needs its address is, under the name
it had when its delete was committed here (after its Undo), else “MCP server ·
7d10” (the last 4 characters of its id), and a kept name another server
also has gets “ · 7d10” too; under it “Not added” (未添加), its switch greyed
but showing the agent's saved On or Off, Edit server greyed, and Remove from
this agent working in an enabled row's colour (owner, 2026-11-18,
REG-276.2). Buddy keeps each deleted server's name as one setting
(`mcp.deletedServerName.<id>`), and a Replace restore that removes a server
keeps its name too: a restart keeps it, a backup's settings carry it with
the agents that name the server, and a server set up again with that id
shows its own title. History's and the Workshop's settings diffs name it
the same way, and leave the servers out until their names have loaded;
History still counts a version whose servers differ as changed in its
settings, with Restore, rather than the same (AGT-52 line 1). A
Workshop proposal that turns on a server deleted from this device since
leaves it out: no row in Changes, Apply doesn't turn it on, and when it
was the proposal's only change Apply (0) stays grey; an Undo of the delete
brings the row back (owner, 2026-11-18, REG-276.23 A). The
checker's warning keeps “This MCP server isn't set up on this device. Chats
ignore it.”, though no screen shows it now (agent files never carry MCP
servers). The Settings card's Web access keeps
Leave as is / On / Off with no server rows under it (AGENT_DESIGN §5.2).
Workshop session timestamps reuse the shared relative-time family (minutes,
hours, days below seven days; YYYY-MM-DD thereafter).

Workshop proposal choices guide the helper without locking fields: send explicit
unticks/discards as structured context and review each fresh proposal normally.
Include the rejected proposal's own values as well as section identifiers, so
discarded inline skills can still be identified after a later proposal replaces them.
Pending context contains only the proposal's own document keys for the
sections still ticked, never the stale full merge; an unticked section reaches
the helper once, as rejected, and its skill list reads as Apply would leave it
(owner, 2026-11-08, AGT-31.4). A hidden reply's proposal is out of that context
until Show, so Changes greys out its **Retry** under "The reply with this
proposal is hidden. Show it to retry." (owner, 2026-11-08, REG-233.3; Retry,
owner, 2026-11-15). Compare earlier same-target proposal snapshots
through the current review chain, even after a fresh read; name affected manual
fields beside the diff and untick their sections by default. Users may
explicitly accept reverts.
Applying ends the review chain; other manual fields remain unchanged.
A proposal whose agent or skill was deleted claims no fields changed on both
sides: Changes reads "This proposal no longer applies: Target deleted", as
Apply's refusal does, in place of the conflict warning (AGT-31.12). Nothing
there can be ticked or applied: its ticks show greyed and ticked, Apply is
greyed, and **Retry** shows under that line from the start; Open in
editor takes the whole proposal, including its new skills, to make the item
again. Opening and canceling create nothing; Save creates the agent and its
selected new skills together, or neither if it fails. New skills can be removed
before Save and edited afterwards; their subtitle reads "New skill · created
when you save" / "新技能 · 保存时创建". Other agent proposals retain their selected
new skills in the editor too (owner, 2026-11-10, AGT-33.4).
The Conversation's line for a deleted target reads "Proposal: Target deleted",
not "Ready to apply" (owner, 2026-11-10, AGT-33.3).
An MCP server the helper suggests (owner, 2026-11-16, request 35) is a card
in its reply under the proposal lines, in the approval card's `SettingsCard`:
the server's icon and name, then “host · Built into Buddy” / “Official ·
run by notion.com” / “官方 · 由 notion.com 运营” (the domain Buddy checked,
never the publisher the helper wrote; owner, 2026-11-18, IMP-28 A) in
secondary ink, or in `colorScheme.error` “Said to be official · not
confirmed” / “据称是官方的 · 未确认” when the helper calls it official but
Buddy can't confirm it (owner, 2026-11-18, REG-276.25 A), else “Third-party
server”; the helper's one-line why; “Authentication: API key or token”
(身份验证：…) with the helper's key note under it; for a third-party server
the warning in error ink on a faint error box with `AppIcons.statusWarning`
on its first line, whose first sentence, for one said to be official, reads
“Buddy hasn't reviewed this server and couldn't confirm that Sentry runs
it.” / “Buddy 未审核此服务器，也无法确认它由 Sentry 运营。” (REG-276.25 A);
then **Set up** / **去设置** (tonal) and **Where it's listed** (text,
`AppIcons.externalLink`). Set up pushes Settings › MCP servers' add page
filled in; once a server at that address is saved the button gives way to
“✓ Added to MCP servers”. Buddy confirms Official by the Public Suffix List,
which the Workshop reads as it opens, and its own lists for platforms the
list lacks (owner, 2026-11-18, REG-272.psl A; MCP_PLAN's Workshop entry); a
card shown before the list is read waits for it. Working on a Chat agent, a
server saved there joins the latest open proposal for that agent, turned on,
even when a skill or new-agent proposal came after it, or is filed as a new
one, “Turn on Notion for this agent”; neither supersedes anything: a skill or
new-agent proposal stays Ready to apply beside it, and Changes shows the later
of them in the conversation, then the other once that one is applied or
discarded (owner, 2026-11-18, REG-276.1 A). Changes words such a Turn on's Why
line as it shows it, from the servers it turns on now (its rows) by their
names now, in the app's language now: “Turn on Notion and GitHub for this
agent” / “为此智能体开启 Notion 和 GitHub” once a second server joined it, the
others joined by the list separator (“Notion, GitHub and Slack”); nothing
stored changes, and Retry still names the servers by id to the helper (owner,
2026-11-27, AGT-56.3 A).
Workshop Retry and Undo (owner, 2026-11-15): the last reply, once finished, has
Chat's Retry (↻) and Undo beside it, nowhere else. Retry of a reply cut off
before it proposed or called an MCP server restarts it in place, with no
switcher; Retry of any other (one that made an MCP call, stopped, finished or
declined, keeps that call's rows in its version: the server may already have
acted; REG-267 line 8 B, owner, 2026-11-16)
adds a version with its own text, tool lines, sources and proposal, and Chat's
‹ 1/2 › switcher, Changes following the version shown. A request sent after
it greys that switcher (the shared `VersionPager`'s `locked`: both chevrons
disabled, the count in secondary ink, and a screen reader hears “Locked: you
sent a request after this reply” / “已锁定：此回复之后你又发送了请求” after the
count, which every switcher reads as “Version 1 of 2” / “第 1 个版本，共 2 个”
while it draws “1/2”; XC-57) and keeps the version shown; the others
and their proposals stay saved. When the shown proposal no longer applies,
Retry sends the helper its summary and the check's reasons (REG-32) with the
request, for that turn only; no request bubble is shown or kept. Changes'
**Retry** is that same Retry, offered only while its proposal's reply is the
last one; otherwise Changes only says the proposal no longer applies.
Undo (owner, 2026-11-20, UNDO-AI A2, with UNDO-AI.2 A and UNDO-AI.3 A):
Buddy reverts nothing itself. Under a reply whose round applied something
(Apply, or a save from Open in editor, of a proposal in it) Undo asks
nothing; it is offered while a model is chosen, as Retry is, and waits for
an Apply still being saved. It adds a status line to the conversation, not
a request bubble, so it never reads as words to type and never names Buddy:
centred, in a small rounded box tinted with the theme's tertiary tone (the
tone MCP's Changed badge and a rate-limited search key use; 12 % fill as the
theme tints its containers), words and icon in that tone (#705574, 5.5:1, in
light; #DDBCE0, 10:1, in dark); a spinner and “Preparing to undo the last
reply's changes…” / “正在准备撤销上一条回复的更改…” while the helper answers,
then the Undo icon and “Undo requested for the last reply's changes to
“Essay coach”” / “已请求撤销上一条回复对“作文教练”的更改” (each name in quotes,
joined by “, ” / “、”; past three, the first two and “and 2 more” /
“及另外 2 项”); no Copy, no Outline landmark, and screen readers hear it
change. A request nothing answers (Buddy ended before the reply's first
save, or a Stop while it was saved) shows no spinner, and the conversation
ending with it has, centred under the line, Retry (with a model, as a
reply's Retry), which sends the same request to the helper again, and
Cancel with an × icon, never the word Undo, which takes the request out of
the conversation and the session, nothing back in the box, so the reply
above has its Retry and Undo again (owner, 2026-11-24, REG-309 line 8).
The box keeps its text and attached chat. The helper is sent, in
the status line's place and as a user turn starting “[App]”, the app's
instruction (`WorkshopHelper.undoRequest`, English) with its records of the
round: per agent or skill, the version the round's first Apply replaced
(“earlier”, as document_propose takes it, every MCP server it has a choice
for on or off), the fields changed after its last Apply (“changedSince”,
“usedBy” among them when the agents linking a skill differ from those
after the Apply; “unknown” for a round applied before 2026-11-18 09:18,
which kept no content), what that Apply left when something changed, and
a skill's agents now; a `<` or `>` in them is written as its JSON escape,
so nothing in them can fake the `<undo>` tags. Its rules: act only on
those items, read each first, propose an unchanged edited item's earlier
version copied exactly, propose deleting one the round created, propose
nothing for one changed since and ask, one proposal per item in one reply,
ask rather than guess, at most three sentences. The helper's fixed
instructions add that a message starting “[App]” is the app's, written when
the user tapped a button. Nothing the helper is sent names the app (owner,
2026-11-26: "just refer as an app"): its instructions and built-in skills
say “a personal AI app” and “the app”, its tools are `workshop__…`, and it
reads and writes documents whose `format` is `agent/2`, `skill/2` or
`delete/1`, named in full again (`buddy.agent/2`…) before anything is
checked or filed; files keep the full names. The records are kept with the status line and the
instruction rebuilt from them on every later turn, so Retry, a reopened
session and “Undo it anyway” keep it. A skill an agent the round created
brought along, unchanged and linked by no other agent, goes with the agent's
deletion. Proposals the helper makes for different items stay open beside
each other, one creating an item beside one for an existing item included
(the coordinator's ruling, 2026-11-20), in one reply and across replies: a
proposal supersedes only open ones for its own item (owner, 2026-11-24,
REG-307 A), so answering Undo's question before applying the other item's
restore leaves that restore open. Changes shows the latest reply's first,
then the next once it is applied or discarded, then an earlier reply's (two
for one item supersede as before; two creating supersede only when they
create the same kind, two new agents or two new skills, as one item proposed
again, so a new skill and a new agent stay open beside each other and both
can be applied (owner, 2026-11-25, AGT-54.1 A); a Turn on still shows
first). A deletion
proposal shows in Changes as “Delete the agent “{name}”” / “删除智能体“{name}””, or
“Delete the skill “{name}”” / “删除技能“{name}””, with “Also deletes the skills it
brought: {names}” / “同时删除它带来的技能：{names}” for an agent's brought skills, Apply
(1), Discard and no Open in editor; Apply deletes as Settings' Delete does,
hidden at once with the eight-second Undo (the agent and its brought skills
under one Undo, whose Undo opens the proposal again), and keeps no record:
that Undo is how a deletion is taken back. Buddy compares each proposal made
after the request with the earlier version it kept (ids, the version and the
model left out; MCP servers by on or off) and, above Why, in the conflict
warning's look, marks one that differs, one the request's own reply makes for
an item it didn't list, or one deleting an item it didn't list as created, in
that reply and in the reply to the user's next message, until one for the item
was applied: “This doesn't exactly restore the earlier version. Check the
changes before you apply them.” / “这并未完全恢复之前的版本。应用前请检查这些更改。” It never blocks
Apply. Undo under the helper's undo reply asks it to undo that in turn. What
each Apply changed is kept with its proposal (`ProposalPart.applied`: the
version it replaced, the skills its agent brought, what it saved, the agents
linking those skills), survives restarts and backups (a restore moves its
skill ids, and the status line's records', to the skills a merge kept, never a
skill the Apply created, and leaves a deletion's id as it is); records older
builds wrote for Buddy's own revert still open, restore and export, their
extra fields unread. A round applied before Buddy kept any record reads as one
that applied nothing.
AGT-49.5 A: failed document checks say “Could not complete: Draft check” /
“未能完成：草稿检查”; successful checks retain their result and problem count.
Under a round that applied nothing, Undo asks first in `confirmDestructive`
("Undo this round?" / “撤销这一轮？”, action Undo / 撤销; Cancel changes nothing;
the body names the message box), then takes the last request and its reply
(every version) out of the conversation and the session and puts the
request back in the message box, ahead of any text typed since, with its
photos, files and attached chat (unless another is attached by then); when
the request is Undo's own, the body reads “The undo request and the
helper's reply, with every version, are removed.” / “撤销请求及助手的回复（含所有版本）将被移除。”
and nothing goes back. What the round superseded is open again, exactly
those proposals, as each proposal keeps which ones its filing superseded,
also when a skill and a Turn on were open together (owner, 2026-11-18,
REG-276.1 A; a round filed before then reopens its latest earlier proposal
only, as before). Retry reopens the same ones, and switching a reply's
versions shows what the version shown superseded as Superseded and what
only its other versions superseded open, whichever version was shown
before, when every version of the reply keeps its record; a reply with a
version saved before then, or a damaged record, follows the rule from
before. The
Workshop's approval card says session where Chat's says chat (“This session
has read outside content…” / “此会话已读取外部内容…”, “This session uses an MCP
server…” / “此会话使用了 MCP 服务器…”; AGT-44 line 3 A, owner, 2026-11-16).

URL fields preserve trimmed text, including incomplete or unusual addresses;
do not show syntax errors or disable Save because of URL format. Empty text
clears an override. Connection failures are reported when used through the
existing toast or inline status. Endpoint security protections remain separate
from syntax checks. A search engine's Endpoint override is a draft saved on
blur, refused nowhere while it is typed: a key added to an engine whose
plain-HTTP local override then fails the rule is caught at the first search,
in the engine's health check and on restore (owner, 2026-11-30,
LAN-OVERRIDE-CHECK A). A restore never fails over one: a backup's override
the rule refuses comes back as it is with its switch off, so nothing is
sent to it, and, when the backup had it on, the result's line under the
summary names it: “Exa's Endpoint override was turned off: it needs
HTTPS.” / “Exa 的“自定义接口地址”已关闭：它需要 HTTPS。”, or for an address
with a username or password “…: it has a username or password in it.” /
“…：其中含有用户名或密码。” (owner, 2026-11-30, DATA-66 A). The address
review shows it off too.

Plain HTTP and the local network (owner, 2026-11-29, LAN-HTTP C). Every
address Buddy sends a key or the user's words to (a provider, cloud speech,
an MCP server, a search engine's Endpoint override) needs HTTPS, with two
exceptions for plain `http://` and `ws://`: this device (`localhost`,
`127.0.0.1`, `::1`) always, and a local network address while no key goes
with the request, that is while no API key is set for that provider, MCP
server or search engine (a provider's API key; an MCP server's token, header
value or key in the URL; any of the engine's keys). A local network address
is a private IPv4 address (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16), a
link-local one (169.254.0.0/16, fe80::/10), an IPv6 unique-local one
(fc00::/7) or one of these IPv4 addresses written as IPv6
(`::ffff:192.168.1.10`), or a name ending in `.local` (a device announcing
itself on the network, mDNS; the phone resolves it, so on a shared network it
can reach another machine, and Android's support for it varies; owner,
2026-11-30, LAN-LOCAL-DEFAULTS A). An IPv4 address written as numbers in another
form (`192.168.1`, `3232235786`, `0xc0.0xa8.1.10`) counts as the address it
writes, read as the page reader reads it (LLM-53; `lib/core/host_address.dart`).
Every other name (`nas`, a public name that resolves to a private address),
carrier-grade NAT (100.64.0.0/10), other loopback addresses and every public
address need HTTPS. Setting a key on such a server asks for HTTPS again. The
key is checked where the address is saved (Add and Edit provider and their
Test, MCP Connect, Save and Add key, an MCP server's restore; a restored
provider or engine whose key the same part of the backup carries) and again
where it is used (every request, with the key it carries then: the check a
restore can't make, its keys coming after its rows, is made there), so a key
never crosses the network unencrypted. What a key-less server there is sent
is not encrypted, and a phone on another Wi-Fi sends it to whatever answers
at that address; it goes to the server directly, never through a proxy (owner,
2026-11-30, DATA-67 A). The refusal names the forms that count (owner,
2026-11-30, SET-57.16 A): “Remote servers need HTTPS. HTTP works only for
localhost, and, with no API key, for a local network IP address (such as
192.168.1.10) or a name ending in .local.” / “远程服务器需使用 HTTPS。HTTP 仅限
localhost，以及未设置 API 密钥的局域网 IP 地址（如 192.168.1.10）或以 .local 结尾的名称。”, as before
wherever a refusal is said; an MCP key's dialog for a server at such an
address says it under the field, as for a URL key. An
OpenAI-compatible provider (Ollama and LM Studio need no key unless one is
turned on in them) may be added with API key left empty: it is saved with no
key slot (`Provider.keyless`), its requests carry no Authorization header,
the missing-key banner leaves it out, and a backup marks it `keyless`, so a
restore brings it back the same; a provider whose key a restore left out
still asks for it. When its server wants a key after all (a hosted service
added with the key left empty), a 401 or 403 to a request that carried no key
says the key is missing, “Add an API key for this provider in Settings →
Providers & models.” / “请在“设置 → 服务商与模型”中为此服务商添加 API 密钥。”, in Chat, Test
connection, Auto-detect and Draw alike, never that a key was rejected (owner,
2026-11-30, SET-57.9 A). A restore keeps this device's key for a provider or
MCP server it already has, and then its address too when the backup's is one a
key may not go to, even with that change approved, as when it is declined; one
with no key here takes it (c92f6aa5 for MCP servers; owner, 2026-11-30,
REG-321.2 B, for providers). A vendor's own kind (OpenAI, Anthropic, Google
GenAI) and a cloud speech provider still need a key. The page reader's refusal
of private addresses (LLM-53, through the proxy too) is a separate rule and
stays. Platforms: Buddy's requests are dart:io sockets. Flutter's plain-HTTP
hook lets them reach any host (`may_insecurely_connect_to_all_domains` is set
on iOS, and Android's embedder passes no `--disallow-insecure-connections`),
iOS's App Transport Security binds URLSession and WebKit, not sockets, and
Android's cleartext policy binds its Java HTTP stacks and WebView, not
sockets; so the rule above is the whole of it. iOS and macOS declare
`NSAllowsLocalNetworking` (ATS's local-resources exception, which Apple
suggests as a statement of intent) and nothing wider, and their Local Network
prompt already names Ollama and LM Studio. Android declares nothing: its
network security config names hosts, not address ranges, and permitting
cleartext app-wide would allow every internet host (owner, 2026-11-30,
LAN-LOCAL-DEFAULTS A).

### Toggles

Every on/off control is an `AppSwitch`: a fixed compact Material 3 visual with
an accessible 48-pixel target. Text size changes only its label, not the switch
or other icons. Never use a bare `Switch`.

Chat, Workshop and agent editors expose one Web capability
for searching and reading public pages. Their state/defaults use one flag;
agent documents use `web`, expanded only at the model-tool boundary. An
agent preset sets the default; the visible user toggle overrides
that preset. Skills cannot grant tools.

The Workshop uses Chat's turn shape: right-aligned, 12% accent user
bubbles (maximum width 560, with Chat's padding: 16 px sides, 10 px top and
bottom; owner, 2026-11-11, XC-50.1, recommended option) and full-width
assistant text on the page, with
Copy and Report plus its proposal controls. It reuses
Chat's Show reasoning interaction and expandable Thinking widget, with its
own off-by-default state for the open screen, independent of Chat's preference.
Only readable reasoning deltas enter that widget, never encrypted data.
Turning Show reasoning on or off shows or hides the Thinking block of the
replies already on screen at once, in the Workshop too (owner, 2026-11-11,
recommended option, AGT-34). The narrow
Workshop's new-proposal dot sits after the word Changes, 4 px from it and
centred on its line, its room kept while hidden so the tabs keep their size
(AGT-38.10), and an equal invisible 12 px before the word keeps the word in
its tab's middle, the dot shown or not (owner, 2026-11-12, REG-249.1); with no
proposal, the wide Workshop's Changes note scrolls in a pane too short for it,
as the narrow one's does (AGT-38.16). (Owner, 2026-11-11, recommended
options.) A file waiting in the Workshop's box has the 16 px file icon on its
chip, as in Chat's (owner,
2026-11-12, AGT-39.1). A message sent in the Workshop shows its
pictures and files as Chat's does, with the same widget: each kind in a row
that wraps, 4 px apart, the files as Chat's small chips, a long name ending in
“…” on one line; the chip waiting in the footer keeps its size (owner,
2026-11-13, AGT-40.3 and AGT-40.4, recommended options). The last row sits
4 px above what follows it in the bubble (text, an error, the waiting
indicator, a retry or stop line, the Workshop's proposals) and ends the
bubble's content when nothing does, so a prompt of only pictures or files has
the bubble's 10 px above and below it (owner, 2026-11-14, CHAT-36.1 A,
recommended option).
Workshop takes photos as Chat does (`normalizeChatImage`). A rejected send keeps
its composer text and staged files; an attachment-refused reply retains evidence
but excludes that turn's media from later Workshop requests.

Message action rows (`MessageActions` with an `edge`) line the outer button's
highlight box up with the content above: the last box with a prompt bubble's
right edge, the first with a reply's left edge, in Chat, Draw and Workshop,
which all use the boxed `CopyButton`, and under Lookup's AI and
saved answers, Scribe's result, Sentence of the day and Forms & synonyms
(owner, 2026-11-11, TOOLS-38.6), and under a tool call's Markdown output and
its Input table (owner, 2026-11-27, XC-71.13 A). Call's Report flag lines its box up with the
text above where it stands alone: under a line Redo struck through and at the
foot of the Pronunciation and Grammar panels (owner, 2026-11-11, REG-247.4).
The 48 px targets reach past that edge. A row too narrow for its buttons
continues on a second line, every button keeping its 48 px target: a cut-off
reply's Copy, Retry, Continue, Read aloud, Share and Report on a 320 px phone
put Report under Copy, in Chat and Draw alike (owner, 2026-11-11, REG-247.33,
recommended option). Call's bordered chips align by their
border. Every chip (Copy, Retry, Read, Share, Save, Stop) is announced as a
button, its tooltip the name ("Retry, button" / “重试，按钮”; wording varies
by screen reader), like
the icon buttons beside it. A chip's grey focus square shows only in keyboard
highlight mode, as an image's outline does: a touch hides it while the chip
keeps focus, and the next key brings it back (XC-41.14, REG-233.15). So do the
Sources footer's link border and Call options' tab tint (XC-45.5).

Chat, Workshop and Call replies, Draw picture cards, Scribe results
and Lookup's AI answer end their action row with **Report** (a flag; one more
`MessageActionButton`, so it shares the chips' semantics and focus). Its dialog
names the model and the provider the user added, says that asingingbird neither
creates nor receives what models return, and links to that provider's own
report form or address when one is confirmed on the provider's own pages (a
host table in `content_report.dart`, sources dated); any other provider gets
"Buddy doesn't know how… takes reports". A model since removed from a provider
still there is said so in a sentence of its own ("…by a model you have since
removed from OpenAI, a provider you added."), with that provider's link or
"doesn't know" line; a removed provider reads "…by a model on a provider you
have since removed." with no line under it, since there is no provider left to
report to (REG-231, owner, 2026-11-08). A reply or result saved before it
recorded its model (older Chat replies, Scribe results and Lookup answers saved
before Report came to them) reads "Buddy didn't record which model wrote this
reply." (or result), and adds that reports go to the provider, so if the user
knows which one it was, they can report it on its website; no line follows,
and Hide stays (REG-234.5, owner, 2026-11-09). Draw images always store their
model and Call offers no Report without one, so neither has this sentence.
When no app opens the channel, the error (kept in Notifications, like other
failures) says "No app is set up to open that." for a form, as About, Help
and the first-run notice's Privacy policy do (the notice stays open; owner,
2026-11-27, APP-32.6 A), and names an address: "No email app is set up. Write to support@x.ai
instead.", so the report can still go from any mail account (REG-233.14,
owner, 2026-11-08). A link in a reply (its source badges too), on a Sources
line or the Air quality sheet's Get a free token button that no app opens
says the same: "No app is set up to open that.", or for an email link "No
email app is set up. Write to someone@example.com instead." with its own
address (owner, 2026-11-28, XC-72.4 A).
Nothing goes to asingingbird. **Hide** replaces the reply, or the card's pictures
with every version, by "You hid this… on this device." and **Show** (a
start-aligned row: the hidden-content icon is a `FirstLineIcon` and the text's
first line is centred on Show's 48 px target, so a wrapped text keeps both on
its first line; REG-233.16); the
prompt stays. A copy of a hidden picture used as a reference image is covered
too, told by its content (Use as reference adds the picture's own bytes, which
`saveReference` stores as the same file; Draw compares their `contentHash`): in
a later card's prompt and in the prompt box it becomes a plain tile with the
hidden-content icon, "You hid this image on this device." as its tooltip and
spoken label, and no viewer; in the prompt box it keeps only its remove (×)
button, no markup. Share leaves it out of that prompt, and Show on the hidden
card brings every copy back. Retry and Generate still send it: a reference is
the user's own input, and an edit without it would be a plain generation
(DRAW-27.1). The cover holds in the hidden card's conversation; a copy carried
in the prompt box to another conversation shows there. A hidden reply stays
stored but leaves the conversation: later
turns, a Retry of an earlier reply and Continue with a summary skip it as they
skip an empty or failed reply (the OpenAI-compatible, Anthropic and Google GenAI
adapters merge the two prompts that then meet), Improve from this chat and the
Workshop's Attach a session… attach the chat to the Workshop without it, a
Workshop proposal it carries stays in Changes but
stops steering the helper, and in-chat Search counts only what is shown; Show
puts it back. No automatic Chat or Workshop title is made from a hidden reply.
Hiding a Chat reply stops its read-aloud, but a read of another reply continues.
Hide and Show update replies already stored before Incognito was turned on;
replies written in Incognito remain unsaved.
History's search still finds the chat by the hidden reply's words (its index
has no hidden flag). Backups carry the flag (a
reply's `hidden` column, schema v3, Workshop replies included; an image's
`hidden` key in its stored request), and a restore never shows a reply or an
image hidden in the file or on the device: a Hide alone neither copies a chat
nor counts as a duplicate, and a Draw card hidden on either side hides every
picture on it, a retry version from the other side included. Share leaves
hidden content out and Draw History's thumbnail skips
it. Why: both stores' AI-content rules ask
chat and image apps for an in-app way to report generated content; Buddy points
the user to the provider that made it. The Workshop is a chat
with the same models, and a hidden reply that kept shaping later answers, or an
agent improved from the chat, would defeat the reason to hide it (owner,
2026-11-07).

Call's tutor lines, Scribe results and Lookup's AI answer get the same Report
(XC-41.12, owner, 2026-11-08). In Call the flag sits beside Hear again on every
line a model wrote (a reply, or a picked topic's opener; the canned greeting
has none), and alone, its box on the line's edge, under such a line Redo
struck through, which stays in the call and in History (REG-237.5). The row
under a tutor line is at least 48 px tall, its buttons centred in it, so Hear
again sits as far under the greeting's words as under a reply's; where Report
goes under Hear again the row is taller already and stays as it was (owner,
2026-11-12, CALL-40.1). It opens
the reply dialog with bodies of
its own (`ReportedContent.callReply`), which end "Hiding removes the reply from
this call on this device." / “隐藏后，本设备上的这次通话将不再显示此回复。” where
Chat's and the Workshop's say "from this chat" (CALL-32.5, owner,
2026-11-08): a hidden line leaves the call as a hidden reply leaves the chat.
Scribe and Lookup open a result dialog
("This result was written by…", **Hide result**, "You hid this result on this
device."). Each keeps its model and its Hide: a Call line in `call_turns`
(`model_ref`, `hidden`, schema v4, added by the onUpgrade step), a Scribe card
in `scribe.history` (`modelRef`, `hidden`), a Lookup answer in Lookup's state
and, saved with its word, in the saved word's `{aiMarkdown, modelRef, hidden}`.
A hidden Call line shows "You hid this reply on this device." with Show, is
never replayed, stops the voice and takes its tips along when it is the line
being read, and is left out of later replies, tips, the call's title and
grammar checks; Search counts nothing there, while History's search still
finds the call by its words. A hidden Scribe result loses Copy, Read and Save,
no title is written from it (nor when it is hidden while the title is out),
and the card's Search no longer matches it; the next run shows its own result,
and a Show or Hide given while the card runs again holds when that run fails
and puts the old result back (REG-237.7).
A hidden Lookup answer takes its Copy, Read, searches and sources off the
screen, and the same answer saved with the word is hidden with it, as Hide or
Show on that saved answer in Saved words reaches Lookup's page while it shows
the same word, direction and answer, and the same answer on Lookup's back-stack,
which its back arrow shows as set (REG-237.8); a star saves it hidden, Saved
words has Lookup's row under a saved answer too, and the next lookup shows its
own answer. Backups carry each model and Hide, and a restore
never shows a line, card or saved answer hidden in the file or on the device,
whichever copy it keeps.

Lookup's Sentence of the day and Forms & synonyms, and the pronunciation and
grammar feedback under a learner's turn in Call, get the result dialog too
(XC-45.14, owner, 2026-11-10, B). The flag sits under the sentence and its
source, under the Forms & synonyms block, and at the foot of the open
Pronunciation or Grammar panel. Each keeps the model that wrote it and a Hide
of its own: the sentence in `dictionary.dailySentence` (`modelRef`, `hidden`;
the next sentence shows), the block with its entry in the dictionary cache and,
for a starred word, on the saved word (`modelRef`, `hidden`; a star saves the
block shown with the word, Hide included, and a lookup that finds no block in
the cache, as after a restore, shows the saved one as saved instead of asking
for a new one (REG-247.30); Ask the model
again shows the new one), and Call's two in the turn's stored critique and
grammar state (`modelRef`, `hidden`; the grammar model the check ran on, not
the tutor's). The Hide shows "You hid this result on this device." with Show in
the card, or in the open panel, whose chip and score stay. Saved words shows a
starred word's Forms & synonyms without a flag, but a block hidden in Lookup is
hidden there too, and Show there reaches Lookup's page and its back-stack
(REG-237.8). Backups carry each Hide
as above: a restore never shows a block or feedback hidden in the file or on
the device, nor the same Sentence of the day hidden here. Call's topic pills
and tips, and the Forms & synonyms in Saved words, have no flag (the owner's
choice).

### Tabbed lists

Tab rows highlight the selected tab with a rounded-rect accent fill, never
Material's underline, at the controls radius `AppRadius.sm` (as segmented
buttons), whatever the tab height. The style lives in the theme's
`tabBarTheme`; a `TabBar` only sets its layout (padding, tab height). Custom
tab strips use the same radius token and neutral readable selected ink,
including Call's option strip. The accent fill remains; resting, hover, focus
and press pairs must reach 4.5:1 in both appearances.

A tab's search field and actions live inside that tab's page, so they move with
it during a tab switch instead of changing after the slide ends.

### Tool options panels

Chat, Draw and Workshop use grouped cards rather than a flat list of divided
rows: identity and selection first, then generation controls, then switches.
Options switches use `PanelSwitchRow`: the option's bar icon (20 px, muted) in
the agent row's icon column, then the label, then the switch. Every icon of
the panel sits in that one 24 px column: No agent's, Reasoning effort's, Size's
or Aspect ratio's and Temperature's (20 px, its value and slider after it); an
agent's 28 px picture is centred on it, 2 px past each side, its name in line
with the switch labels, and a dropdown's value sits on its card's centre
(owner, 2026-11-11, REG-247.9, recommended option). With no model,
Chat's bar holds only the agent and a tap opens the agent picker, so it is
named for that: the narrow folded button's tooltip reads “Choose agent”
(选择智能体) and the wide bar is read as the agent's name (“No agent”,
不使用智能体) with the hint “Choose agent”; the icon stays, so the bar keeps
its shape when a model loads (owner, 2026-11-11, REG-247.37, recommended
option).

Chat and the Workshop add **MCP servers** (MCP 服务器; not
“Tools”, the nav bar's tab), also before any MCP server is added, so the user
finds them, as the agent row is always there (owner, 2026-11-16; MCP_PLAN
§6.2): in Chat and the Workshop a bar cell with the servers icon and the
count of servers on (0 with none), right after the Skills cell, and in the
agent's card, under the Skills row (and the agent row's Reset to agent;
Chat's tool warning follows the card), a
dense row (“N on” / Off, then a chevron; for a model without tools only
its name, greyed, with “MCP servers (this model can't use tools)” in a
tooltip, as Chat's Web access row
(C67-7 A, owner, 2026-11-15))
that opens the MCP servers sheet; they sit with the agent, not among the
Options switches, as what an agent brings with it (owner, 2026-11-14, r53).
The sheet is an app picker as tall as the model picker, with its search
field (“Search”: a server's name, or its address's host,
matched as the model picker matches a name; “No matching servers” when none
is), a hint and,
in Incognito, a note that servers start off there (both left out while a
query is typed, so the matches start under the field at 320 px and OS text
×2 too; ChkChatUi58), then one card of switch
rows, one per server added in Settings (name; host · the tools a message would
offer now, “N tools on”, changed ones left out, or Needs a key / Error), and
a header with + (Add server: a custom server's setup, over the screen the
sheet was opened on, which it returns to once a server is saved, that server
then turned on for the conversation, as New skill turns its skill on; leaving
the setup unsaved changes nothing, and the tools' approval stays Settings') and
a button to Settings › MCP servers (owner, 2026-11-16). With no server to
list, the search field is left out (it comes back with the first); with no
server added, the rows give way to “No MCP servers yet. Add one under
Settings → MCP servers.” (还没有 MCP 服务器。可在“设置 → MCP 服务器”中添加。).
On and off is the conversation's alone: Settings has no server switch
(owner, 2026-11-16, request 29). Per-tool choices live in Settings
only. A message offers at most 40 tools (`mcpMaxToolsPerTurn`); when the
servers turned on offer more, Chat and the Workshop show a warning, which
says how many were left out (“1 was left out” for one, “N were left out” for
more; CHAT-47.2 A, owner, 2026-11-18): Chat's says “This chat's MCP servers
…” / “此对话的 MCP 服务器……”, the Workshop's “This session's MCP servers …” /
“此会话的 MCP 服务器……”, as its approval card says this session (owner,
2026-11-28, DOC-AA15.14 B). In a reply, a call waiting for the user shows the approval card in
place of the waiting animation (a `SettingsCard`: “Allow **server** to run
**tool**?”, an error-tinted “May change or delete data” label when the server
says so, the arguments as key/value rows (each cut to six drawn lines, and,
when any is cut, a text button under them, “Show all (N more lines)”, that
shows every line in place and then reads “Show less”; C67-2 B, owner,
2026-11-15), “Waiting for your approval” as a
live region (its spinner centred in a 20 px box, the title icon's, so its
text starts where the title's does; C67-3 A, owner, 2026-11-15), then Allow
once (filled), Allow for this reply (outlined) and
Deny (text); an Ask when risky tool asked after outside content (a web
page, a search result, a tool's output, or a document or picture the user
attached to the message or to one the chat sends; owner, 2026-11-25, SET-48
A), or from the
turn's start while a Custom server other than its own is on (UNC-321 B,
owner, 2026-11-16), adds the outside-content line saying why above the
waiting row,
and keeps all three); the calls made sit
in a collapsible “MCP tools · N calls” | “MCP 工具 · N 次调用” card beside
the Web access and thinking cards, drawn as the Web access card is (owner,
2026-11-20, REPLY-1 A; it was “N tool calls”, with 48 px rows): its own
icon in the header, and a row per call, one 24 px line of a status icon
(✓, ✗, Declined's mark, or a grey square for a call the user stopped while
it ran, which keeps the card's icon grey as Declined does; C67-1 A, owner,
2026-11-15), the tool, then at the row's end the server in the column the
Web access card's engines use, a declined or stopped call saying so first
(“Declined · GitHub”, “Stopped · GitHub”; owner, 2026-11-20), at least 8 px
from the tool, on its first line's baseline, in the secondary grey
(`appSecondaryText`, as the sources card's trailing label; CHAT-38 line 1 A,
REG-267 line 12 A, owner, 2026-11-16), and a chevron, whose slot a web row
keeps empty so the two cards' sources line up (`ReplyCardRow`); the whole
row, one button node a screen reader activates, is the target) whose
tap opens its details in a sheet (owner, 2026-11-20, TOOL-1 B): the tool as
the title, its server and a badge for how it ended (`McpBadge`: Done green,
Failed red, Declined and Stopped grey) under it, then an Input · N | Output
switch (`SegmentedButton`), opening on Output. The switch's drawn outline
stands 8 px under the status line, and every tab's first content (Markdown,
code, the Input table, No output, a picture, a notice) 16 px under it, so
switching tabs never moves the content (owner, 2026-11-27, XC-71.12 A).
Input is a table, each name
beside its value, the names' column as wide as the widest name and at most
a third of the row, a value cut to six lines until Show all, as on the
approval card, and under it Copy and Save, as under the Output
(`CopyButton`, `SaveToFileButton`, a message action's 15 px each, Copy
first), both for the input as indented JSON, a value's line breaks
written as `\n` escapes; Save offers it stamped as `code.json`, as a JSON
output's Save (owner, 2026-11-26, CHAT-54.3 B). Output, cut to 4,000
characters, is shown formatted only, with no Formatted | Raw switch
(owner, 2026-11-25, CHAT-54.3 A, note: “remove this "formatted" /
"raw" tabs, just render formatted”): every output is Markdown, drawn by
`AppMarkdown` as a Chat
reply is, with Copy and Save under it, which copy and write the text
exactly as the server sent it (owner, 2026-11-26, CHAT-54.3: “if the
output is markdown, we can use our markdown renderer like in chat model
reply card, with copy and save button”); Save is `SaveToFileButton`, stamped
`code.md` (the stamp a code block's Save gives, as `code.json`, `code.yaml`).
Only code is drawn as a code block, as a reply's code is, with its language
label and its own Copy and Save (owner, 2026-11-26: “only that if the response
is code like json/yaml/python/shell/etc. we use markdown code blocks, like
what's in chat reply card”), but never folded here, where a reply folds one
past 10 lines (the coordinator's ruling, 2026-11-20, round 88, TOOL-1): JSON
laid out, and, where `toolOutputCodeLanguage` finds it, YAML, Python, shell,
XML or HTML. It is conservative: JSON must parse whole as an object or array;
the others need a shebang, `<?xml`, `<!doctype html` or `<html` at the start,
a `$ ` prompt on every line, or code's own shape: Python an opening `def`,
`class`, `async def`, `import`, `from … import` or a decorator and at least
70% of its lines Python's; YAML `---`, three keys, or two with one nested,
with every line a key, an item or indented under one; prose, a list, a table,
a heading or an output with a fence of its own stays Markdown. Whether an
output is JSON is decided on the whole of it before the cut
(`ToolStep.outputJson`), so a cut JSON stays in the JSON block and a cut
Markdown answer that opens with “[” or “{” is Markdown; a step saved
before that was kept is JSON only when its cut text could be the start of
JSON (`ToolStep.couldStartJson`; owner, 2026-11-25, CHAT-54.3 A). The
sheet takes the reply's Text size, not the call
row's, as the approval card does: at the default 14 the Input's names are
12 px and its values 13 px, each name on its value's first baseline, and the
Output is 13 px with its code 12 px (owner, 2026-11-24, XC-69 line 2 A).
The images follow. A call keeps at most four of its images; when it sent more, or one
was too large, the sheet says how many weren't kept: “too large or past the
four-image limit” (“太大或超出四张图片的限制”; CHAT-47.1 A, owner,
2026-11-18). A call Buddy couldn't run (a refused key, an HTTP error, a timeout,
an unreadable reply, no key saved) keeps the reason as a code
(`ToolStep.failure`, `mcpErrorCode`), and its sheet says “Server couldn't run
Tool.” and Settings' sentence for it in the app's language (an unreadable
answer says “The server sent a reply Buddy couldn't read.”, not Settings'
check-the-address sentence; coordinator, 2026-11-15), while the model
gets Buddy's English (C67-8 A, owner, 2026-11-15); a call that failed in a
way Buddy has no name for says “Something went wrong.” there (REG-263 line
31). A call the server answers by asking for input Buddy can't collect yet
(`input_required`) keeps that reason as a code too: its sheet says “Tickets
couldn't run create_ticket.” then “This tool needs input Buddy can't collect
yet.” / “此工具需要 Buddy 暂时无法收集的输入。” (owner, 2026-11-18,
REG-263.31 A). A stopped call's sheet says the server already had it and may
have carried it out. A call refused because its server was deleted, or saved
again with another key or address, while the reply ran could not reach the
server: no one pressed Stop (REG-303 line 8). Retry or Continue pressed
right after Stop starts at once, as before; its request waits a moment for
the stopped call to end, so the call's row stays with the attempt that made
it (CHAT-40). A stopped call and a declined page count as nothing taken in
from outside (REG-267 line 7); a summary that starts a new chat carries what
its source chat took in, so the new chat starts as the source's next message
would (UNC-326).

Chat, the Workshop and Draw add **Skills** (技能), also while the skill library
is empty, as the agent row is always there (owner, 2026-11-16; “Off”, 0 in
the bar) (AGENT_DESIGN §4.1): a bar cell with the skill (graduation cap) icon and the
count of skills on, right after the agent cell and before the MCP servers
cell, and a dense row like MCP servers' in the agent's card, under the agent
row and above MCP servers' (agent → Skills → MCP servers, in the card and in
the bar; owner, 2026-11-16)
(“N on” / Off; the agent mark while the agent has skills still in the
library, as the sheet's “Skills from <agent>” lists them, the same in all
three: a skill deleted while its Undo is offered no longer counts, and Undo
brings the mark back (owner, 2026-11-16, UNC-348); a chevron; never
disabled: skills are text) that opens the Skills sheet, the same app picker
as tall as the model picker, with its search field (“Search”:
a skill's name as the model picker matches a name, or its
description containing the words; both sections stay, each filtered, and
“No matching skills” when neither has one): a
hint and, in Incognito, a note that the choice ends with the chat (left out
while a query is typed, as in the MCP servers sheet), then the
agent's skills under “Skills from <agent>” (the agent's name in its own case;
each switch row with the agent mark; the label alone, Reset to agent being
the header's reset icon button, before + and Settings, while one is off, so
the section never moves; owner, 2026-11-15, REG-263.7), “Other
skills” for the rest of the library, each row avatar · name ·
“description · ~N tok” (the description cut to “…” so the count always
shows, a screen reader still hearing all of it; REG-265), then the size box
the agent editor uses (“Sent with every message: ~N tokens”, “Instructions
plus the skills that are on”, the
model's context window), and a header with + (New skill: the skill editor
over the sheet, the skill it saves turned on in the sheet, as the agent
picker's New agent selects the agent it makes) and a button to Settings ›
Skills (owner, 2026-11-16). With an empty library, the search field is left
out (it comes back with the first skill) and the rows and the size box give
way to “Your skill library is empty. Add a skill under Settings → Skills.”
(技能库还是空的。可在“设置 → 技能”中添加技能。). That is for a library read empty:
while the library loads the sheet shows a spinner under its hint, and where it
can't be read “Something went wrong.” (出了点问题。), as the skill picker does
(owner, 2026-11-18, AGT-51.4 A).
Draw's has no MCP servers after it, its own hint (“added to every image
prompt in Draw, after the agent's prompt prefix”; the choice is Draw's one,
app-wide, as its agent is), its own size box in Draw's words (“Added to every
image prompt: ~N tokens”, “The agent's prompt prefix plus the skills that are
on”; 每次生成图片都会加入：约 N 个 Token, 智能体的提示词前缀加已开启的技能;
owner, 2026-11-16, DRAW-30.1) and no context-window line: image models state
none. A Draw agent's editor says the same in its size box (“Added to every
image prompt: ~N tokens”, “Prompt prefix plus all skills”; 提示词前缀加全部技能);
a Chat agent's keeps “Sent with every message”. The editor's context-window
line (“<model> holds N tokens”) follows the pinned model on either surface,
so a Draw agent shows it only when its image model's settings give a context
window.

Draw follows Chat's structure: each setting has its section label above its own
card. Aspect ratio and pixel size use `PanelDropdown`; resolution, quality and
variations stay one-tap segmented buttons in a card led by the setting's icon.
Variations offers 1, 2, 3 and 4, matching saved agent counts without changing
billing. While the model's capabilities are unresolved (no saved key, an
unusable address, or while they load), the bar and the folded button open the
same dropdown with only the settings that don't depend on the model, Agent
(with its Skills) and Variations (DRAW-26.2). Buddy doesn't guess that a known
text-to-image family takes reference images (DALL·E 3, Imagen,
stable-diffusion and SDXL, FLUX.1 Schnell, FLUX Pro 1.1 and xAI's Grok image
models; newer FLUX edit families and Kontext are guessed to), and changes a
saved guess only while it is still its own guess from the model's name, never
a manual, detected, runtime-learned or unattributed value (owner, 2026-11-18,
LLM-46.1 A). When Auto-detect's edit probe gets any answer that is neither
a clear yes (a 2xx accept) nor a clear no (a rejection of the model, or a
missing edits route: 404, 405, 415, which means no editing for any model,
LLM-47 line 3) — a 400 or 422 that names no model problem, an auth, rate
limit or server error, or no answer at all — those families (Stable
Diffusion and SDXL, FLUX.1 Schnell, FLUX Pro 1.1, Grok image) keep that
guess: Image editing stays unticked, while every other model still takes the
generation result there (owner, 2026-11-18, LLM-47.3 A). Grid and lightbox
Use as reference actions are disabled
when the current model cannot accept reference images, with a localized
capability explanation in the tooltip and semantics rather than a
reference-limit warning. While capabilities are unresolved they are disabled
with their ordinary label, as the composer's **+** is (REG-196.14).
References already in the draft stay when the user switches to a model that
takes none (configured models take none or four): Generate is disabled with the
same capability text as its tooltip, a one-line note above the composer says to
remove them or choose another model, and switching back restores the edit.
A painted mask stays the same way when the user switches to a model that
takes no mask (owner, 2026-11-25, DRAW-41.2 A): its Mask chip stays,
Generate is disabled, and the note above the composer says "This model
doesn't take a mask. Remove it or choose another model." / "此模型不支持蒙版。
请移除蒙版或选择其他模型。", which is also Generate's tooltip while the mask is
what holds it (owner, 2026-11-26, DRAW-41.2 B) (on a model that takes neither, the references'
note and tooltip, as removing the references removes their mask); switching back to a
model that takes a mask restores the masked edit. Before, the switch
dropped the mask, and the next Generate edited the whole picture.
While the new model's capabilities load, Generate also waits if references are
attached. The request builder and `ImageService` refuse over-limit references
too, so no billed request goes out. A Retry whose model was deleted refuses the
same way when its replacement takes fewer reference images than the card has:
an error toast with the same capability text, no request and no version, and
the replacement stays selected, so choosing an editing model and retrying
keeps the edit (DRAW-27.2). It refuses the same way when the card has a
mask and the replacement takes none ("This model can't use this edit's
mask. Choose a model that takes a mask, then retry."): no request, the
replacement stays selected, as Generate waits for a kept mask (DRAW-41.2,
line 4). The card's own model, still there, isn't sent the edit when its
settings changed since the edit in Providers & models so that it takes
fewer reference images than the card has, or no mask while the card has
one (its Image endpoint set to Chat) (owner, 2026-11-28, DRAW-45.4 A;
before, the edit went to it unchecked, and a route that drops the mask
edited the whole picture, a billed picture). Retry then uses the prompt
box's model, as for a deleted model, with the prompt box's options, and the
new version comes from it, so the words' advice works as written: choose a
model that takes a mask, then retry. When that model can't take the edit
either, or is the card's own, Retry refuses the same way, with the same
words, the references first: no request and no failed version, and the
model stays selected (owner, 2026-11-29, DRAW-RETRY-OWNMODEL B; before,
Retry kept the card's own model while it existed, refused, and choosing
another changed nothing). These refusals, as a lost picture's, come before
Retry's dialog opens, so nothing typed there is lost with them (owner,
2026-11-29, DRAW-RETRY-OWNMODEL B); that check covers an edit whose own model
was deleted too, so its note under the prompt box shows when Retry is tapped,
not after the dialog, and on the share screen a lost reference picture is the
missing-picture tile, spoken as “This image is no longer available.” /
“该图片已不可用。” without saying the turn holds an image (owner, 2026-11-30,
DRAW-RETRY-FOLLOWUPS A). A lost picture or mask is named before
either. Generate stays available when a model's
capabilities can't be read at all, so Draw reports that model's own failure.
A reopened edit whose reference picture's file is gone keeps that picture's
place in its prompt bubble as the missing-picture tile results use
(`DrawMissingPicture`, at the references' 56 px, icon only), and its Retry
refuses the same way, as does one whose mask file is gone: an error toast,
kept in the notification centre, that names what is gone, no request and no
version (owner, 2026-11-24, DRAW-39 C), and says how to put it back: "This
edit's reference image is no longer available. Tap the missing picture to add
it again, then tap Retry."; for the mask, which has no tile, "This edit's mask
is no longer available. Tap Insert under the prompt, add the picture with +,
paint the mask, then tap Generate." These replace DRAW-39 C's "Add it again,
then send the prompt." and "Paint it again, then send the prompt.", which
didn't say how (owner, 2026-11-27, DRAW-42 A, note: "we should tell user how
to add it, like "tap to add it again", not just "add it again", user doesn't
know how"). An edit whose reference picture and mask are both gone gets a
third sentence that names both, with the mask's steps, which rebuild the
whole edit: "This edit's reference image and mask are no longer available.
Tap Insert under the prompt, add the picture with +, paint the mask, then
tap Generate." ("reference images" and "add the pictures with +" for several,
owner, 2026-11-29, DRAW-PLURAL B) / "这次编辑的参考图片和蒙版已不可用。
请点击提示词下方的“插入”，用 + 添加图片并绘制蒙版，再点击“生成”。" (owner, 2026-11-28,
DRAW-45.1 B). So the picture's sentence is for an edit whose mask is there
or that has none, the mask's for one whose reference pictures are all
there, and the third for both; before, the picture's alone came first, and
the Retry it asked for refused again for the mask. Retry on such an edit
refuses at once, before its dialog ("Anything to change? (optional)" /
"想改点什么？（可选）") opens: the refusal comes first, as for any refused
action, and nothing typed there is lost with it; a card whose pictures are
all there still opens the dialog (owner, 2026-11-28, DRAW-45.3 A), unless
neither its model nor the prompt box's can take it (DRAW-RETRY-OWNMODEL B,
above). The
missing tile is a button, Add again /
重新添加: it opens Photo at once, the photo library on a phone and a file on
a computer, or takes a picture dropped on the tile on a computer, and puts
it in that place, so Retry sends the edit with it, the same prompt, other
references and mask. What is added stays on the card until Retry, whose new
version stores it (owner, 2026-11-27, DRAW-REREF A). In a masked edit's
first place, the picture the mask was painted on, Add again takes only a
picture of the mask's pixel size, measured as Buddy shows it (turned by its
EXIF orientation, as the mask was painted on it), since OpenAI's edit needs
the mask and the picture the same size: one of another size (another copy,
such as a phone's smaller one) isn't taken, the tile stays, and a passing
warning says "This picture isn't the size the mask was painted on. Add the
same picture at its original size." / "这张图片的尺寸与绘制蒙版时的图片不同。
请按原始尺寸添加同一张图片。" (owner, 2026-11-28, DRAW-45.5 A). Its other
places, and the first of an edit whose mask is lost, take any size. A phone
gets no Photo / Camera sheet there; Add reference keeps Camera (owner, 2026-11-27,
REREF-SHEET B). The refusal's pop-up keeps only ✕, as every saved notice's
does; a lost mask, which has no tile, is painted again as before: Insert the
prompt, add the picture, paint the mask, Generate (owner, 2026-11-27,
REREF-TOAST B). A reference picture or mask that could not
be stored when the edit was generated (a nearly full disk, a failed write)
is recorded as such in the saved edit, its place kept, so the reopened
edit shows and refuses the same way (owner, 2026-11-25, DRAW-41.1 A); in
the session that generated it the card still holds the picture, and Retry
sends it. A backup keeps those places too: a Text only entry records each
reference picture and the mask as not stored, and a restore records so each
reference picture the backup has no file for (one already lost when the
backup was made), so the restored edit shows and refuses the same way, and
nothing is sent or billed (owner, 2026-11-27, DRAW-42 A).

A reference picture in Draw's prompt box, and a pending image in Chat's box,
has its × and pencil as 32 px discs centred on its
top-right and bottom-right corners, their 48 px targets hanging outside the
picture; the strip holds room for that overhang (24 px above and below the
pictures, which sit 24 px apart), so a tap on
the picture opens it everywhere but those two corners,
and a covered tile moves with its × (owner, 2026-11-11, REG-238, recommended
option). Why: placed for the old 24 px buttons,
the targets covered most of the picture: of 256 points on it 96 opened it, 60
removed it (no Undo) and 100 opened Markup, its centre included; now 184 open
it, its centre too. A photo still being read for the box, in Chat, the
Workshop and Draw, shows as a tile of a picture's size with a turning ring
after the pictures already there, in the same room, named "Adding image n…"
for a screen reader, and Send (Draw's Generate) is greyed, Enter too, until
it is added or refused: a Send meanwhile left the photo out, and it landed in
the empty box for the next message. On an iPhone the runner says how many
were picked as its sheet closes (`picked` on `chat_photo_originals`), so
their tiles show while it copies them (owner, 2026-11-30, CHAT-62 A).
Android's picker says nothing until it has copied every photo picked, so
there one tile shows from the moment Photo opens it (seen once it closes)
until Buddy has the photos, then one tile each, or none when none was
picked; Draw's Photo on a computer shows a tile for each file chosen from
the moment its dialog closes while it reads them, as a drop does. Draw's
Add again keeps no tile: it fills its card, and Retry refuses while the
picture is still lost (owner, 2026-12-01, BD-CHAT-62 B). The
mask chip's × reads **Remove mask** / **移除蒙版**, its
own sentence-case string
rather than the chip's capitalised label after "Remove" (owner, 2026-11-11,
REG-247.36, recommended option). Markup's colour dots start every row at the
panel's left, one 48 px target apart, so a short last row ends early rather
than spreading its dots (63 px apart at 390×844, 174 px on a phone on its
side; owner, 2026-11-11, REG-247.7, recommended option).
Markup's filled Apply pill ends 16 px from the visible right edge, matching
the icon-button circles; Undo moves with it (owner, 2026-11-17, DRAW-33.5 A).
Draw's notes and empty page match their siblings (owner, 2026-11-11, recommended options): the
note that the saved image model is unavailable has the references note's
16 px sides, centred lines and small grey style, rather than body text from
the screen's left edge (REG-247.6); the greeting "What would you like to
create?" has the no-model message's 32 px margins and centred lines, as Chat's
greeting (DRAW-29.2); and a prompt bubble's text and pictures start 16 px
inside its left edge, as in Chat's bubble, the bubble staying at the screen's
right (DRAW-29.1).

In Chat's and Free talk's options each value the agent set carries the agent
mark (tooltip “From the agent”) while it is applied: Skills (while the agent
has skills still in the library) and MCP servers in the agent's card,
Reasoning effort in its field before the arrow (the value keeping the card's
centre, as much room kept before it), Temperature after its value, and Web
access before its switch. A mark stays after the user changes the value,
Reset to agent then showing (owner, 2026-11-28, CHAT-57.6 A). A screen
reader hears each mark with its row, in the row's own item after its name
and value: “Reasoning effort, High, From the agent” (“思考强度，高，来自智能体”),
“Temperature, 0.2, From the agent”, “Web access, on, From the agent”, and
Skills, MCP servers and an agent's skill in the Skills sheet (in Chat, Free
talk, the Workshop and Draw) the same way. The mark is no item of its own:
its tooltip is for the eye and the pointer, so “From the agent” is never
read alone or twice (`OptionMark`; owner, 2026-11-29, AGENT-MARK-SR A). The
words are the row's hint, so its name stays as it was; a VoiceOver user who
turned Speak Hints off does not hear them (owner, 2026-11-30,
AGENT-MARK-HINT A).
Each option row is read once: a switch row's switch reads its name, so the
label beside it is no item of its own, nor is a tooltip that only repeats
it (one saying more, “Web access (this model can't use tools)”, is still
read); Temperature's slider reads the value, so the readout before it is
no item of its own (review 23, WEBACCESS-SR-TWICE and TEMP-SR-TWICE).

The agent picker header's management action opens Settings › Agents; there is no
direct Edit action for the selected agent in Chat. In Chat the picker's header
also has Improve from this chat (the Workshop icon, beside New agent and
Agents) for the selected agent once the chat has messages and is not
incognito, and Reset to agent is an icon button at the end of the options'
agent row, before its chevron, while an option differs from the agent's; the
name ellipsizes before it. Both remain Chat-only actions, not Draw or Workshop
controls; the Workshop's + panel has Attach a session… instead (any saved
chat or Draw session, either a session in its name (owner, 2026-11-17), from a
sheet titled Attach a session / 附加会话 with Chats and Draw sessions
tabs, an untitled chat listed as Chat / 聊天 as its chip names it (owner,
2026-11-16, AGT-44 line 5), all its turns or the ones the user checks on the
share screen's turn list; owner request 28, 2026-11-16); its two tabs sit
16 px in, between its search box's edges (owner, 2026-11-18, REG-276.3 A),
the search box 8 px under the tabs and the first session 16 px under it (the
layer rule, DESIGN.md §4; it was 8).
What it attaches is a chip among the box's attachments, the documents'
height and, as a document chip, as wide as the box allows, with a
document's circled ✕ (owner, 2026-11-18, REG-276.14 A; round 75 stopped
its label at 200 px): the kind's icon, then the title and its turn count,
the title (an untitled one called Chat or Draw) cut with … to leave room
for "· N turns", which is never cut, the whole title in its tooltip and
spoken label; a Draw session counts its prompts in Chinese as "1 轮", a
chat as "1 轮对话" (owner, 2026-11-18, REG-276.17 A). A tap previews the
attached turns read-only under the name and "Chat · N turns", a Draw
card's line of pictures, model and settings worded in the app's language
from its parts, while the helper reads it in English (owner, 2026-11-18,
REG-276.21 A). Like a file, the chip alone is something to send: Send is on
with only it, and the request goes with no words of its own (owner,
2026-11-18, AGT-45.5 A). The sent request shows the same chip after its
pictures and files, where the box has it (owner, round 75; owner,
2026-11-18, REG-276.22 A). An untitled one, already named
by its kind, doesn't say it twice: its preview reads Chat over "2 turns" (聊天
over 2 轮对话) and its tooltip and spoken label "Chat, 2 turns" (AGT-44 line 6
A); a Draw session's likewise ("Draw" over "2 turns", 画图 over 2 轮).
This Chat-only restriction does not apply to the agent editor's **Edit with AI**
or the agents list's **Share**, which are available for both agent surfaces.

All app sliders inherit `AppTheme.sliderTheme`: a round thumb with 10 px
radius, round hover/focus/pressed overlay with 16 px radius and rounded 4 px
base track. This preserves the temperature handle rather than introducing a
second slider look. Temperature, speed and annotation use the same thumb,
overlay and track height; local themes may change colours, not redefine handle
geometry.
The named sliders (temperature, speed, Text size and brush width) expose their
visible setting name and their actual value, with units rather than normalized
percentages. `NamedSlider` preserves the value bubble and native platform/division
increments, with increase/decrease and start/end callbacks. Auto temperature
announces Auto while adjustment previews use numeric values. Why: Slider's bubble
label also becomes its spoken name, so simply adding an outer label duplicates
nodes/names. The spoken name is always the visible label (Chinese temperature
announces 随机度), so voice-control users can say what they see.
A button that acts on one of several like items names that item in its
tooltip, and so in its spoken name: History's Open (Chat and Call), Rename
and Delete (Chat, Draw and Call) name the row's title (“Delete Spanish
verbs”, 删除 西班牙语动词; an untitled row its “Untitled”), and a pending
image's Annotate names its place (“Annotate image 2”, 标注图片 2), as Remove
does (“Remove image 2”) (owner, 2026-11-11, XC-50.13, recommended option).
Draw's per-picture Save and Use as reference also name their place in the
result card (“Save image 2 to device”, “Use image 2 as reference”; 将图片 2
保存到设备、将图片 2 作为参考使用). Its single-picture viewer keeps its ordinary
labels (owner, 2026-11-17, DRAW-33.4 A). A card's pictures sit four to a
row, each a quarter of the card's width (80 to 240 px), while that leaves
each at least two 48 px touch targets wide; narrower, as on a phone, they
sit two to a row (about 160 px at 360 px, 175 px at 390 px), so each
picture's Save and Use as reference stay side by side under it and four
variations make a 2 × 2 grid (owner, 2026-11-30, DRAW-50.3 A). The viewer
follows its card by id:
a picture that arrives while it is open (a model without native batches
brings Variations one by one) shows there too, the counter and Next
appearing and the picture shown staying in place; a card gone meanwhile
leaves the viewer as it was opened (owner, 2026-11-27, DRAW-44.1 A).
The action rows under messages in Chat, Call and Translate, Draw prompt/card
MessageActions, Workshop message MessageActions and Scribe result MessageActions
are the exception: their buttons keep their short tooltip names (Copy, Read,
Report; 复制), which a screen reader reaches right after the content they sit
under, as the XC-39 record keeps the tooltip as their name (owner, 2026-11-12,
UNC-222; extended 2026-11-18, DOC-V11 A). Draw's per-picture numbered Save and
Use as reference buttons are not included in this exception.
The model buttons are an exception for their drawn tooltips only: Providers &
models' Tags, Edit model and Remove model and the cloud speech rows' Edit
model and Remove model keep one tooltip on every row, as the owner's removal
labels have them: Remove model takes a model off the list and Delete model
deletes its files (REG-196.18, below) (owner, 2026-11-13, XC-54.2, option B).
A screen reader hears each name its model: “Tags for {name}”, “Edit {name}”
and “Remove {name}” ({name} 的标签, 编辑 {name}, 移除 {name}, spaced as every
Chinese button name is, XC-68.5 A; owner, 2026-11-18, XC-68.4 A). The
on-device model cards' Download, Delete model, View details, Discard partial
download and Download again keep those drawn tooltips on every card too, and
a screen reader hears each name its model (“Download {name}”, “Delete
{name}”; the model-row rule in §4; owner, 2026-11-18, IMP-42 A).
Settings pills similarly expose one name/value/button in a semantics node of
their own (“Theme, System, button”); the row's visible title, the tooltip and the
value text do not repeat in semantics. XC-27/XC-36.6 (owner seventh review,
2026-11-06): General's Modifier key pill is named by its row label the same way,
and Translate's language pills read Source language / Target language with the
chosen language (源语言 / 目标语言). Draw's Aspect ratio and Size announce their name
and ratio or pixel dimensions. Loaded viewer images expose a named button:
Open image viewer; Translate distinguishes Open original/translated image, and
Draw's pending references are named by their place, as their × is: **Open
image 1** / **打开图片 1** (XC-50.13).
Unloaded image placeholders have no viewer button role. Every tappable image
that opens a viewer (Chat and Workshop message images, Draw's results and
references, Translate's panes, OCR's image) is an `ImageViewerButton`: a
keyboard stop that Enter or Space opens, with the 2 px `primary` foreground
outline that PanelDropdown uses while focused in keyboard highlight mode (a
touch hides it, the next key brings it back; REG-233.15), and no hover tint
(XC-36.5). A linked picture in a reply, once loaded, stays visible while the
window is resized: it is decoded at `ceil(window width × DPR)` rounded up to
a 256 physical-pixel step (DPR clamped to 1–8), so a small resize reuses the
decoded copy, and while another step decodes the old bitmap stays (gapless
playback); the fit policy, the minimum-width guard and the pixel-limit check
apply at every width (owner, 2026-11-18, REG-291.4 A). A picture narrower
than its step decodes at its own width, so every step shares that one decode
(IMP-50). One that fails to load after Load image (an error from the site,
no answer, a refused address, not a picture, over the pixel limit, or a
file the engine can't decode) comes back as a chip with the broken-picture
icon the other viewers use (`AppIcons.pictureMissing`), “Couldn't load
image: chart (host)” / “无法加载图片：chart（host）”, whose tap fetches it
again; with no alt text the chips read “Load image (host)” and “Couldn't
load image (host)”, with no double space. This replaces the bare alt text
CHAT-43's fix showed for a picture over the pixel limit (owner,
2026-11-25, CHAT-54.5 A).
Each link and citation badge in formatted text (`AppMarkdown`: Chat and
Workshop replies, the reasoning panel, Lookup's AI answer, an agent's Test, a
tool's output) is a keyboard stop: Tab reaches them in reading order, with
the controls around them, and Enter or Space opens one as a tap does, with
the same question for an unusual address. While the keyboard is used, the
focused one draws `LinkedText`'s ring, 2 px in `primary` with 4 px corners,
around each line of the link's text or around the badge; a touch hides it.
The reply's own selection is no longer an invisible stop before them; text
and copy are unchanged, and a screen reader still reads the link in the
text (owner, 2026-11-25, XC-70.14 A). The Share screen's reply previews are
the exception: a preview is a thing to pick, cut at 150 px, and its row's
own stop picks it, so its links and badges take no keyboard focus, a hidden
one under the cut included; a click or tap on one still opens it (owner,
2026-11-27, CHAT-56.6 A).


Chat and Workshop use `PanelDropdown`, shared with Draw's size and aspect ratio,
for reasoning effort. Offer Auto first, followed only by the model's supported
levels in order; unsupported levels are not listed. Show the effective supported
effort without an extra fallback badge, preserving the saved preference. Auto
sends no effort, so the provider default applies. Unsupported models show a
disabled dropdown with the not-available wording. Keep the effort icon and section
label. The card trigger and selectable option rows have 48 px targets, with ink
matching their painted bounds. Enter/Space opens, arrows move between options,
Enter/Space selects. Page Down and Page Up move the highlight by as many
options as the open list shows, Home and End to the first and last option,
the list scrolling to keep it in view; nothing is chosen until Enter or Space
(owner, 2026-11-18, APP-27.1 A). While the list is open neither these keys
nor Tab reach the panel under it (APP-27 line 1, APP-26 line 1). Escape or an outside tap closes only the list, keeping the
config panel open; that outside tap is absorbed rather than activating a control
underneath. Selecting an option also keeps the panel open. The root overlay paints
above the panel and may extend beyond it, without changing the panel's height.
Show every available option (up to seven effort choices) at full height. Position
the list at the trigger's width with a 4 px gap, inside the window's 8 px margins.
Only scroll, with a visible scrollbar, when the window is too short for the full
list; then use all the room on the side with more space, flipping upward if needed.

Every picker that offers Auto lists it first, and only once. When the model's
own values include `auto` (OpenAI image size and quality), that value is the
Auto entry, moved to the top; Buddy adds its own Auto only when the model has
none (`autoFirstImageOptions`). In Draw agent settings, Keep current stays
first and the Model default entry, which Draw applies as Auto, is shown as Auto
for such models instead of listing the model's `auto` a second time.

`PanelTemperatureRow` shows the value, a 0–2 slider and Auto. Its readout says
Auto, never the slider's resting 1.0, and reserves the wider of Auto and a
value so the slider does not jump. Auto paints to its natural scaled label plus
10 px side padding and 2 px vertical padding. The Auto pill has a 28 px painted
minimum and labelMedium text; compact horizontal density keeps it small without
reducing the padded 48 px vertical target. Row geometry reserves the larger of
its painted width and 48 px target. When the slider would fall below 120 px,
the value and Auto take one row and the slider the next. For a model that
takes no temperature the row is greyed, and Chat's panel (so Free talk's)
and the Workshop's say why under it, centred in its card:
“Temperature (not supported by this model)” / “随机度（当前模型不支持）”
(`PanelTemperatureNote`; owner, 2026-11-25, XC-70.3 A). The reason is in
sight there, as Reasoning effort's “(not supported by this model)” is in its
label; switch rows keep theirs in a tooltip (C67-7 A).

Workshop's options popup is centered on its pill and clamped at least 8 px
inside the viewport edges. It, Chat's and Draw's options popups open 8 px
under their bar (or the folded options button) and are only as tall as the
room down to 8 px above the window's bottom bar, or its foot when there is
none, read from the window's own padding (`MediaQueryData.fromView`), since
the shell has already taken that bar out of the page's; in a window under
600 px, 8 px above the app's bottom navigation bar on that bar, where the
page's overlay ends. Both are read as they stand with no keyboard up (the
keyboard shrinks the overlay, and tapping the button usually closes it).
Taller rows scroll inside them (at least 120 px; all three use
`optionsDropdownMaxHeight`). So on a phone on its side, and in a narrow
window above the navigation bar (430×390 split screen, 568×320), none slides
up over its bar or its folded button, and scrolled to the end its last row and
rounded bottom edge show in full; with less than 120 px of room (a window as
short as 844×220) it keeps 120 px and stays on screen inside the window's bars
and above the navigation bar; where they fit, as on a desktop window or a
phone held upright, they are unchanged (owner, 2026-11-16, AGT-44.1 A, and
for Chat and Draw their "yes" the same day, CHAT-39 and DRAW-31; under 600 px
CHAT-41 line 2; `test/r75_workshop_dropdown_test.dart`,
`test/r75_chat_dropdown_test.dart`, `test/r75_draw_dropdown_test.dart`,
`test/r76_narrow_dropdown_test.dart`). The
Workshop's grouped cards expose Show reasoning using the screen's
nonpersisted, off-by-default state. Workshop has no Keep context row or
compact-bar context cell; the conversation remains contextual.

### Choosing from options

For one value from a short list hardcoded and known at build time, use the
in-place `MenuPickerField` dropdown: normally up to five options, or about
eight when the open list fits without scrolling. Keep segmented buttons and
chip rows that expose two to five options inline. Data-dependent or long lists
(models, voices, currencies, agents, history) and choices needing search,
sections, previews or add/edit actions use `showAppPickerSheet` instead.
A pill puts as much space before its value as its chevron takes after it, so
the value sits on the pill's centre, where the open menu draws it between
equal check-mark gutters: it stays in place when the menu opens. The field
style's menu rows start 16 px in, where its value does (owner, 2026-11-11,
XC-50.4, recommended option). The chevron's own 4 px gap goes, so the
balanced space fits XC-45.19's pill width (the longest option and the
menu's gutters) and its label room still holds the longest option.
General's Modifier key pill keeps 112 px as its least width and grows to its
longest option (Ctrl, Shift, Alt) at the current text size, as Translate's
language pills do, so Shift is whole on the pill and in its menu (owner,
2026-11-12, REG-249.10, recommended option).
An open list keeps 8 px from the status bar, the navigation or gesture bar
and the window's edges, as the options lists do (XC-65 A), and also from
the app's bottom bar and an open keyboard, and scrolls inside where it
would reach them: its room is measured from the window's bars and keyboard
and the page it opens over, not from the field's own MediaQuery, whose bars
and keyboard an app bar, a dialog or the shell may already have taken out.
Whether the whole list fits below is judged up to the bar, keyboard or edge
itself, not 8 px short of it: the 8 px only caps the list, which then
scrolls a little, and never sends it to the other side, so a list changes
side only where it would otherwise cross one. This holds for Settings'
lists, Translate's languages and dictation's language list alike; a list
that comes no nearer than 8 px to any of them, as on an upright phone, is
unchanged (owner, 2026-11-18, IMP-57 A, with XC-59 and XC-67).

An agent row on Settings › Agents, a skill row on Settings › Skills and a
server row on Settings › MCP servers end with one ⋮ (`MoreActionsMenu`, 48 px
target, 32 px highlight) named for its row, “More actions for Travel planner”
(“Travel planner 的更多操作”). Its menu holds the row's actions in the order
their buttons had, each after that button's icon: an agent's Duplicate
(`AppIcons.copy`; 复制), Share (分享) and Delete (删除), a skill's and a
server's Share and Delete. Share has no ellipsis. Delete is red
(`colorScheme.error`), icon and word, as the on-device model rows' delete,
and asks first as before. The ⋮ leaves the name and description the room
the buttons took (96 px on an agent row, 48 px on a skill or server row);
only where even the ⋮ would leave an agent's name under about five em (a
320 px phone at double text) does it go under the row's text. Edit with AI is
the agent editor's, not the row's (owner, 2026-11-19, MENU-1 A and its note;
three and two icon buttons from requests 33 and 29, 2026-11-16, until then).
An agent's name on its row wraps between words, as a skill's does
(`WholeWordsText`: a word too wide for the row is drawn smaller, never
split), and its small Chat or Draw mark (14 px, 4 px after the name) follows
its last word, centred on that word's line (`NameWithMark`); a long name
makes the row taller. The name wraps in the row's room less the mark's, as
it did beside the mark on one line, so the mark always fits after the last
line (owner, 2026-11-30, AGT-59.4 A; one line cut with “…” inside a word
until then, REQ-33 A).

A Workshop session's ⋮ actions in its history (Pin, or Unpin, Rename and
Delete, each after its icon: the pin, filled for Unpin, the pencil and the
bin; Delete red, as in each ⋮ menu, its Undo kept; owner,
2026-11-19, MENU-2 A and its note) are a `MoreActionsMenu`: a
`MenuAnchor` of `MenuItemButton`s in the look of the open Language list in
General (`MenuPickerField`): the theme's menu panel (`menuTheme`: the list's
10 px corners and 4 px inside them, and its lift, elevation 8, so it casts
the same shadow; owner, 2026-11-16, UNC-349 A; the options panels of Chat,
Draw and the Workshop keep their own flat 0 with a thin border), each item
lit as a 10 px rounded rectangle (`menuButtonTheme`) and as tall as the
list's rows: 10 px above and below its label and 2 px between rows. Its
words are the list's regular 14 px in the app's ink, after the item's icon
(20 px, in the secondary text's tone); a delete's icon and words are red
(`colorScheme.error`) (owner, 2026-11-19, MENU-2 A; the corners were 16 px
from R4 A until then). Back closes it first (`MenuBackEntry`) and a tap
outside only closes it. No Material `PopupMenuButton` is left, so the theme
sets no popup menu style (owner, 2026-11-15, R4 A and its note).

The keyboard goes into and out of a menu opened from a button as it did on
the popup the ⋮ menus replaced, for the ⋮ menus and for the options
dropdowns of Chat, Draw and the Workshop (their options bar, or its folded
button on a narrow screen) alike (`MenuKeyboardFocus`; owner, 2026-11-15).
Enter or Space on the button opens the menu with focus on its first control;
↓ and ↑ step to the next and previous control in reading order, as Tab and
Shift+Tab do, and stay in the menu (a control that takes the arrows itself,
an options dropdown or a slider, keeps them); Esc, or an item that closes
the menu, gives focus back to the button that opened it (the button is the
anchor's `childFocusNode`). A tap or click opens it with no control focused
and gives back the focus the anchor takes on opening (it focuses the button
on every open), so neither the button nor its row shows a focus mark. After
a tap, and in a menu reopened after a sheet raised from it, the focus stays
where the press left it: in the app, any press outside a text field first
takes the focus from wherever it was, a field being typed in (closing the
on-screen keyboard) or a button that had the keyboard focus
(`MobileKeyboardDismissScope`, `lib/app/app.dart`), and the menu gives
neither back. Only a press on text selected in a reply (any selection area
that holds the focus) leaves it there, so the selection stays for its
right-click menu and Shift+click (APP-31). After a
mouse click the menu itself then takes the focus, so it still has the
keyboard, as the popup had: Esc closes it, ↓ or Tab goes to its first
control and ↑ or Shift+Tab to its last, then they step through it as in a
menu opened from the keyboard (REG-267 line 4). Closing a menu opened by a
tap or click, by Esc, an item or a click, gives the button nothing: focus
goes back to where it was before the open (ChkUi70 recheck).

Settings choices share `SettingsPickerRow`: icon and title on the left, the
current value in a `MenuPickerField.pill` on the right. Only the pill opens
the menu. Measure its width against every localized option; wrap it below
the title on narrow screens or at large text sizes rather than clipping.
Optional help sits below the title and pill and runs to the row's end. Where
the pill fits beside the title the help starts under the title (40 px in,
past the 24 px icon and its 16 px gap); where the pill wraps below the title
the help starts at the pill's edge, the icon's, and spans the full row under
it (owner, 2026-11-11, XC-50.8). Show Automatic's
download detail only while selected.
Mic dictation uses the same menu above its globe button, pausing capture while
open and resuming on dismissal unless capture was already paused. Its Stop,
among the three buttons over the mic while it listens, is Translate's
voice-input Stop: the small square in a spinning red ring
(`CircleStopButton.forIcon`), in the mic's own larger highlight; the mic's
tooltip is “Voice input” | “语音输入” (owner, 2026-11-22). A Stop takes the
style of the buttons beside it (owner, 2026-11-23): in that row it sits on
the grey, hairline-ringed disc Pause and Language have; on Translate's card,
among bare icon buttons, it has none.

`ModelPickerSheet` may put fixed choices that are not saved models
(`fixedOptions`) before every model in its main list, the user's pinned
models included, and in unscoped search, never inside By provider, By tag or
Recently added; they have no pin. Lookup's is **Dictionary only**, its
default: Lookup then uses the dictionaries only, makes no model request and
hides its AI-only cards.
Explore's list (the Recently looked up card, its word pills and Sentence of
the day), Saved words' list card
and its card deck start on the page's 16 px edge, the search field's, as
Lookup's results do (owner, 2026-11-11, recommended option, TOOLS-38.2).
Saved words' list view draws its words as the chat's Skills and MCP tools
sheets draw theirs (owner, 2026-12-01: "the list view of saved words should
use similiar UI as the chat config bar skill/mcp servers list"): rows stacked
in one card (`SliverStackedRowsCard`, `StackedRowsCard`'s fill, hairline,
16 px corners and full-width dividers, built as they scroll into view), the
card on the page's 16 px edges, the word in their title style
(`bodyMedium`) and the direction and when it was saved in their grey line
(`bodySmall`), its star at the end; the first and last rows' highlight
follows the card's corners. A row is 72 px, as theirs. A word has no
picture, so its row takes the theme's 16 px row inset, as Settings' and the
Agents and Skills pages' rows do, not the sheets' 8 px, which stands beside
their pictures: the word and its grey line start 16 px into the card (32 px
from the page's edge) and the star's target ends 16 px before the card's
end (owner, 2026-12-01, BD-SAVED-ROW-INSET B: "16 px for a row without a
picture"; it was 8).
A word opened from Saved words' list shows the deck's card 16 px under the
top bar and from the sides and the bottom, as the layer rule asks (owner,
2026-11-25, TOOLS-48 line 5 A; it was 24 px).
Lookup's field sits 8 px under the top bar, and the Recently looked up card,
the Sentence of the day card or a result's first card 16 px under the field
(the layer rule, §4). Recently looked up is drawn by `RecentlyCard`, the card
Weather's Recently used has (owner, 2026-11-24: "add a bounding box for the
"recent" in lookup, like "recently used" in weather"), with Lookup's word
pills in it, drawn as Weather's grey ones (`RecentlyPill`: its fill,
outline, 10 px corners, insets, label style and pin mark; owner,
2026-11-25, the follow-up to TOOLS-48 line 4 A: "make Lookup's pills match
Weather's grey ones"); cards stand 16 px apart. In both cards the pills
stand 8 px apart on their outlines, the wrapped rows too, their 48 px
targets overlapping between the rows (the overlapping-target exception,
§2; owner, 2026-11-24, ROWS-1 B).
Saved words' search field shows only after Search, a magnifier in the top
bar before the list/card view switch, is pressed, as Translate's and
Scribe's (`HistorySearchToggle`; owner, 2026-12-01: "in lookup->saved
words, let's also add a search button in the top bar, next to the view
switch, only show the search box when user clicked the search button, like
what's in chat"): it opens focused, 8 px under the top bar, with the first
word or card 16 px under it, and Search again, or Escape in the field,
closes it and clears the search, every word listed again. Closed, the list
card or the deck's card stands 16 px under the top bar (the layer rule,
DESIGN.md §4). Search and the view switch are left out while there is no
saved word, and an open Search closes when the last word goes.
Where card view would leave its card less than 223 px, the headword with its
star, the pronunciation and the first meaning with the 16 px under it, as on a
phone on its side, the deck is compact: the “1 / 3” line folds and the card
keeps 8 px above and below (its sides the page's 16), ending 8 px above the
gesture bar beside the rail. With Search open there the page scrolls as one:
a swipe up on the card moves the search field off first, then scrolls the
card, and a swipe down at the card's top brings the field back; the field
stands 8 px above the card too, so the card is 16 px under the field, and 8
under the top bar once the field is off or Search is closed: 72 px at
568×320 under the 36 px field, 124 once it is off or closed; 188 and 240 at
640×360 (60 and 176 under the 48 px field the search box was for a day,
2026-12-01; 56 and 172 while it kept 16 px around it). Taller windows, the
list and Previous/Next are unchanged (owner, 2026-11-12, recommended option,
TOOLS-38.15; `test/r27_saved_words_short_window_test.dart`). Why: there the
deck left its card a 6 px strip. A mouse wheel moves the field as a finger
does, a card that fits (a hidden saved answer, one loading or one that
couldn't load) still takes the swipe for the field, and a deck left with no
card (“No matches”) shows the field and its query (REG-248;
`test/r30_saved_words_field_test.dart`).
The word card, in Lookup's result, Saved words' card view and a word opened
from Saved words' list (one `YoudaoResultCard`, so the three can't differ),
spaces its sections by one rule, measured on what is drawn: a box's
outline, a pill's outline, an example's rule, a row's highlight, a line of
text (owner, 2026-12-01: "the padding between each section is not
consistent, some too large some too small, we need to rearrange that"; "in
lookup->saved words, "Forms & synonyms" should keep a proper padding with
"Sources""). Its sections (the headword with its pronunciation, the English
and Chinese meanings boxes, Phrases, Examples, Forms & synonyms, and Sources
after the card) stand 16 px apart (`YoudaoResultCard.sectionGap`): the
layer rule's 16 px between content items and Lookup's 16 px between cards.
A heading stands 8 px over its content (`headingGap`: a meanings box's
title over its first meaning, “Phrases” over the pills' outlines,
“Examples” over the first example's rule, “Forms” and “Synonyms” over their
first word's highlight), and items in a section stand 8 px apart
(`itemGap`: meanings, pills and their wrapped rows, examples, word forms and
synonyms), the layer rule's 8 px between stacked layers and the pills' 8
(ROWS-1 B). No item keeps room under itself that would add to the gap after
it, so a meanings box keeps its 16 px inside its outline on every side and
the open Forms & synonyms card 16 px over its first word and under its last
(the card keeps 8 under its content for Lookup's Report row, which sits
under the block as under an AI answer). Inside a section the Forms and
Synonyms parts stand 16 px apart, the divider between them. It was 24 px
under the headword and between the meanings boxes, 32 to 48 px between the
later sections, and Sources stood straight under Forms & synonyms in Saved
words (16 in Lookup); headings stood 8 to 18 px over their content and items
4 to 18 px apart. A saved AI answer keeps its 16 px under the headword and
its Copy, Read and Report row under it, as Lookup's AI card. Lookup's and
Saved words' error panel, after a failed Forms & synonyms refresh, keeps
its own 24 px around it (the shared `SharedErrorPanel`).
Lookup's search hint is **Word or phrase** / **单词或短语**; both input languages
remain supported. AI cards keep the headword title and remove only an exact
standalone leading paragraph repeating that headword, including saved answers.
Definitions and ordinary word uses remain. Why: do not display the title twice.
Saved words' deck gives a saved AI answer Lookup's AI-card header, the shared
`HeadwordHeader` with its `SaveWordStar`, as dictionary cards have (REG-177),
and Lookup's row beneath it (XC-41.2, owner, 2026-11-08); a hidden saved answer
has neither row nor answer, and a saved dictionary entry has no such row.
Why: the card names its word once, can be unstarred from card view and is
copied, read and reported as in Lookup.
The headword never breaks inside a word: it sits beside the card's star (and
Lookup's refresh) while its longest word fits there, else takes the row with
them under it at the row's end, as History's title does (CHAT-31.5), and a word
wider than the whole row is drawn smaller to fit it (TOOLS-34.3). Beside the
word, the star and refresh are centred on its first line once that line is
taller than the 48 px buttons (large text); at the default size they keep the
row's top, within 1 px of the line's centre (owner, 2026-11-11, recommended
option, TOOLS-38.5). The UK and US buttons under it keep to the room beside
the star: each button's IPA and
speaker go under its flag badge when they don't fit beside it, and an IPA
wider than the room is drawn smaller on its one line, so a tap on the speaker
never reaches the star (REG-237.3).
A complete AI answer has Copy, Read (`TranslateReadAloud`, detected language)
and Report beneath it, like a chat reply, in one row (`LookupAnswerActions`)
that Lookup and Saved words share. Copy and Read take the visible answer with
`[[word]]` suggestions as their words and without its own citation numbers, as
Chat's Copy does (`chatClipboardText`, which leaves no space before the ASCII
or Chinese punctuation that followed a number, nor, where the space was the
number's, before a closing bracket or quote or an ellipsis, or at a line's
end: CHAT-32.2). A saved answer keeps the source numbers it had (not their
pages: the `sources` of its stored JSON), so Saved words draws, copies and
reads its markers as the live answer did: a bracketed number that names
none of them (“values[1]” with no source 1) stays, and one that does
(“October 2025[4]”) goes (owner, 2026-11-30, REG-321.1 B); an answer saved
before they were kept loses every citation number from 1, as it always did
(XC-41.16). Only Lookup's
own results (its AI answer and the answer saved with a word) read the
`[[word]]` marker; every other reply (Chat, the Workshop, Scribe, MCP output,
the reasoning panel) draws `[[…]]` as typed, and `[[1]](url)` as a link
whose text is [1] (owner, 2026-11-28, CHAT-57.9 A). The
dictionary card's UK/US buttons stay recorded audio. Sentence of the day
has Copy (its English line and its Chinese one) and Read (its English line,
with its own Stop) before its Report, as the AI answer on the same page has
(owner, 2026-11-25, XC-70.9 A); Forms & synonyms keeps Report alone.
OCR pins **PP-OCRv6 · On-device** above its vision-input models; one centred
model bar, as in Lookup, replaces OCR's engine tabs. A pinned choice may carry
tags like a saved model. OCR keeps each picture it reads as a card, as
Translate's image cards (owner, 2026-11-23). A picture it can't save (storage
full, a store error) is read and shown all the same, but its card isn't kept
after Buddy closes, and a warning kept in Notifications says so: “This
picture couldn't be saved, so its card won't be kept after Buddy closes.” /
“这张图片无法保存，因此 Buddy 关闭后不会保留它的卡片。”, one for pictures that fail
together (owner, 2026-11-30, TR-54.4 A). The cards are a list of up to 50, read down as
Translate's is, oldest first and the newest at the bottom above the add card
(Choose image, Take photo), so a short list sits under the top bar, its first
card 16 px below it (the layer rule, DESIGN.md §4; owner, 2026-11-24: the
list built from its bottom left a few cards at the window's foot), and once it
has cards its app bar holds only Search (`HistorySearchToggle`), which shows
the cards whose text holds what is typed, and a card while it is read,
whatever its text, with its sweep and its Stop, which leaves the list when
the read ends if its new text doesn't match (owner, 2026-11-25, TR-44.6 A):
a layer 8 px under the top bar and
16 px above the first card, above the cards as they scroll, heading them on a
list shorter than 360 px; an input method's window never moves it. Each
card has its own top bar: once the picture has text, Detected text, Read,
Copy all, Save, then Run again (its text goes to Translate by Copy and paste:
the card's Translate this text went, as a picture's text holds names and the
like nobody needs translated; owner, 2026-11-24), each a circle icon button
as on Translate's picture bar: Read the compact Read, its Stop the circle
Stop, and Copy all a compact Copy whose
tooltip says Copy all, then Copied, with a green check (owner, 2026-11-24,
XC-69.4 A). Save's icon is 20 px, as the bar's other circles', while Copy
all keeps a message action's 15 px (owner, 2026-11-25, XC-70.2 A, their
note). The bar's 48 px targets sit side by side with no gap, so it is
one row from a 304 px window (owner, 2026-11-24, TR-41 line 7 A). While the
picture is read, the bar holds only the shared circle Stop. Under the
bar, any warning, then the picture across the card, its height following its
shape between 120 and 640 px: Translate's scan while it is read, then each
line outlined with its text laid over it, to select and copy in reading order
(owner, 2026-11-24); a tap where nothing is selected opens the full-screen
viewer. Detected text opens a sheet with the text found, Copy and Read aloud:
each paragraph or list item as one paragraph, and a column of short labels
(a block more than half of whose lines are under 70 % of its longest) one a
line, as Copy all, Save and a copy from the picture give it (owner,
2026-11-24, TR-38 C). A card on-device OCR found no text on offers Try with
‹model› when a vision model is set: it reads that picture alone with it, and
the tool's choice (`ocr.engine`) stays, so later pictures are read on the
device (owner, 2026-11-24, TR-41 line 5 A). A model chosen at the top reads
the next picture: it reads no card again, so no request is spent and no
reading replaced unasked; Run again (or Try with) reads a card with it
(owner, 2026-11-25, TR-44.5 A). Choosing PP-OCRv6 or a vision model clears
"Pick a vision model or PP-OCRv6 from the model picker above." from every
card that has it, reading nothing: the card waits with its Run again, kept
as stopped, or keeps the text it had (owner, 2026-11-27, TR-47.4 A).
Choosing a vision model likewise clears "On-device text recognition needs
macOS 15.5 or later — this Mac runs 14.6. Choose a vision model from the
model picker above to use OCR anyway." (the version as the Mac runs it),
which a card read with PP-OCRv6 on a Mac older than macOS 15.5 shows;
choosing PP-OCRv6, which that Mac can't run, leaves it (owner, 2026-11-28,
DOC-AA15.15 B). A screen reader hears when a picture has
been read (Found 3 lines, or No text found in the image.) and, when its read
fails, the card's red sentence (owner, 2026-11-25, TR-44.7 A); when a vision
read ends early, at the provider's safety filter or the output limit, the red
sentence the card shows above the picture, after "Found N lines" when it
found some, instead of "No text found" (`ocrFinishText`, which both use;
owner, 2026-11-27, TR-47.3 A). Delete is under the picture, as
on Translate's cards. The picture keeps its 640 px, and the list opens on its
newest card, from its top bar when the card is taller than the list, as right
after a pick, held there as its picture's shape comes in until a scroll of
the user's (`WorkingCardFollow.hold`; owner, 2026-11-24, TR-41 line 6 C); the
add card is then a scroll below. It opens on its end in the frame it is first
laid out in, before that frame is drawn, so it never shows its oldest cards
first and then jumps. Detected text comes first in the bar (owner,
2026-11-28, DOC-AA15.6 A). A card whose picture file is
gone shows Translate's missing notice and, under it, its own sentence: it
can't be shown or read again (owner, 2026-11-24, TR-41 line 8 A); its text,
Read, Copy all and Save still work, and Run again is greyed. A backup can't
carry the lost file, so a restore keeps the card, its text and its picture's
place, and it shows the same way on the device it is restored to, as does a
Translate picture card in that state (owner, 2026-11-28, DATA-63 A). A
picture that can't be decoded shows the same notice in its place, with nothing to open,
Run again and Delete kept (owner, 2026-11-24, XC-69.6 A). A failed card
keeps the kind of failure and a thrown error's cause (`storeError`), never a
sentence, and words it when shown, so it reads in the language of the moment
after a restart, a change of language or a restore (XC-69.5, XC-19's rule;
`ocrErrorText`). There is no Clear, no heading over the text and no text box: they went with
the one-picture layout of 2026-11-08 (TR-27.4).
Empty model bars use the shared **Select model** / **选择模型** label, including
Scribe and OCR's empty vision-model branch, except Draw's, which reads
**Select image model** / **选择图像模型** (`drawSelectModel`); Lookup's bar is
never empty: with no model it names its default, **Dictionary only** /
**仅词典**. The on-device **PP-OCRv6** name stays.
Screen readers hear a model bar's name, then the hint **Select model** (选择模型):
"Fake Slow, Select model, button"; Draw's bar says its picker's title instead,
**Select image model** (选择图像模型). The hint is left out when the name already
is that text (no model chosen), so nothing is said twice. The bars of Chat,
Draw, the Workshop, Translate, OCR, Lookup and Scribe share this (owner,
2026-11-11, XC-45.31).
A model saved with **Image generation** is an image model, whatever its kind:
Draw lists it, and every text-model picker and default leaves it out
(`isChatModel`): Chat's model, its session restore and agent pins, the agent
editor, the Workshop, Call's Reply and Grammar models, Translate,
Lookup, Scribe, OCR and General's Title model, so it never becomes Chat's
default; Call's Pronunciation model is picked by Audio input alone
(coordinator, 2026-11-11, CHAT-32.14; the owner may overrule: Browse saves an
image model such as GPT Image 1 with the chat kind, so it was listed in every
text-model picker and, once Draw had used it, became Chat's default).
While Draw has no model and an image model is added (its Providers & models
button on the first run, or Settings), Draw picks one by itself, as Chat's
model row picks a chat model: its Draw agent's own model when that is one of
them, else the most recently used, else the first; a model the user chose is
never replaced (owner, 2026-11-30, DRAW-49 A).

Tags form two vocabularies that share only **Local** (`kLocalTagId`, 本地).
Language models use the language-model tags (Local and the user's own).
Voice models use the voice tags, all predefined and app-owned: Local, **STT**,
**TTS**, **Live** (实时) and **Batch** (批处理). Voice tags are never
assigned by hand: `withAutoTags` gives every on-device model Local, every STT
or TTS model STT or TTS, and an STT model Live or Batch by the
modes it supports (an on-device model by whether it streams, a cloud model by
its vendor's reported mode). Voice model rows therefore have no Tags button.
Startup performs a one-time prune of obsolete hand-made `vseed_` tags and their
stored model references, retaining predefined automatic tags and user model tags.
Restores skip the same tags and model references, so a backup made before the
prune cannot bring them back.
On-device models belong to the **On-device** provider, shown in the app
language; PP-OCRv6's pinned OCR choice carries Local.

Voice & speech's Dictation, Live STT and Read-aloud rows open
`ModelPickerSheet` with `voice: true`: one list of installed on-device and
cloud models, each with its provider and voice tags, and no On-device/Cloud
tabs. Live pins **Same as dictation**; Read-aloud pins the installed on-device
engine, **Kokoro · On-device** (Local, TTS), above the cloud models. Kokoro
reads English only; every other language needs a cloud read-aloud model
(owner, 2026-11-05: on-device read-aloud is American English only).
Dictation offers cloud models tagged Batch, Live STT those tagged Live, and
both offer a model tagged neither. On-device models are named by the speech
catalog (SenseVoice, Qwen3 ASR, Qwen3 ASR 1.7B, Kokoro), which owns their name
even on rows saved earlier; what each is good for is its translated summary,
not part of the name.
A read-aloud choice whose cloud model was deleted is no cloud choice: like
read-aloud itself, the Read-aloud model row shows On-device and the Voice row is
the on-device voice row (**Choose a voice**, opening the on-device voices) when
Kokoro is installed, otherwise no row (owner, 2026-11-06, SET-25).
All user-facing selected model values use **Model · Provider**, not the reverse
order or a colon: **Nova 3 · Deepgram**, **SenseVoice · On-device** (本地),
the provider named as its Providers & models row is. Call's Reply, Grammar-check and
Pronunciation model rows do the same, also inside the follow line (**Follow chat
model · GPT-4.1 · OpenAI**), with an on-device model's provider as On-device
(本地), as the model picker names it (XC-36, owner 2026-11-07). So do the agent
editor's Model row, the Draw agent editor's Image model row and General's Title
model row (**GPT-4.1 · OpenAI**). The toolbar model bars are the exception:
compact chrome, the bars of Chat, Draw, the Workshop, Translate, OCR, Lookup and
Scribe show the model's name alone (**GPT-4.1**), and the picker the bar opens
names each model's provider; two models with the same name from different
providers look the same on the bar (owner, 2026-11-10, XC-45.13).
A long value reads in full: Call's model rows and the Draw agent editor's Image
model row show it as a subtitle under the label, at the row's full width and
with no line limit; the editor's other rows keep their short value at the end
of the label's line, right-aligned in at most 45 % of the row, and grow with it
rather than cutting it (REG-228, owner, 2026-11-08).
Chat, Draw and Workshop use the same filled **Providers & models** setup action
when no suitable model is configured.
Voice-detail help uses the same readable display name; raw API IDs belong only
in technical model settings.

Menus share the theme's popup surface: the light surface is unchanged, and
dark menus use `surfaceContainerHigh` to stand apart from the canvas.
Selectable menu rows expose selection to semantics and mark the current value.

Every bottom sheet opens through `showAppPickerSheet`: a drag handle, 520 wide,
61.8% of the window and clear of the bottom nav bar. An on-screen keyboard
covers the bar, so the sheet then counts it as room; a hardware keyboard's IME
strip doesn't, so a picker keeps its height when its search field takes the
focus (owner, 2026-11-11, REG-247.23, recommended option; AGT-30's rule).
Compact forms can pass
`fitContent` to size to their contents. The sheet's first row is
`AppPickerHeader`: the title in `titleMedium`, fixed above scrolling content
(save in a model picker too short for it, below), with no divider under it.
Back and icon actions share the title's centre line: their glyphs' centre is
the title line's, with no offset, and the code panel's Search, Copy and Save
chips sit on it too (owner, 2026-11-11, XC-50.3, recommended option).
The header has no close button; use the sheet's modal dismissal gestures.
A selectable sheet row marks the choice with a trailing `AppIcons.statusCheck`
in the primary color and sets `selected` for semantics; Call's Options do on
every tab, in a light app too (CALL-32.1). There the tick alone marks it: the
Language and Level rows, the voice picker's cloud-voice rows (Call's Voice
tab and Settings → Voice & speech), the model picker's rows, Chat's and
Draw's agent picker, the Workshop's "Choose what to work on" (its New agent +
in an avatar-wide slot, so every name starts at 68 px; owner, 2026-11-15,
REG-263.8) and Convert's category and unit sheets keep their text
colours, where a selected `ListTile` would draw them in the primary blue,
below 4.5:1 on the light sheet (owner, 2026-11-08, REG-232; XC-41.13,
XC-41.19, XC-45.4). Every such row ends its ✓, and every list row its chevron,
at the theme's 16 px from the sheet's edge: the voice picker and Call's
Language and Level tabs too, as Call's Models tab beside them (owner,
2026-11-11, UNC-214, CALL-39.10). A model picker row ends its pin there, its
✓ before it (owner, 2026-12-01).

Model picker rows show “Name · Provider” (the provider muted) on one line, with
the tags below, at least 48 px with 8 px vertical padding and no tooltip. When
name and provider do not fit on one line, the provider moves to its own line
under the name, without the dot. The API name lives in Providers & models;
search still matches it.
The model picker's group chips (Recently added, By provider, By tag) sit
8 px under its search field and 16 px over the first model, the divider just
above it, placed by their outlines rather than their 48 px touch areas, so
larger text keeps both gaps; its other views and its results start 16 px
under the field (the layer rule, DESIGN.md §4; they were 19, 12 and 8).
Recently added lists the picker's own models (Draw's image models, Call's
audio models...), newest first, up to 20, and a search inside it looks among
them; on-device models sort last. It took the 20 newest of every kind and
filtered them after, so 20 chat models added later left a filtered picker's
view empty (owner, 2026-11-25, XC-70.10 A).
Its lists show the models used first, most recent first, then every model not
used yet in the order Providers & models lists them, in the main list, By
provider, By tag, Recently added (among models of no known age) and among
equal search scores (`stableSorted`; owner, 2026-11-30, XC-73.9 A): Dart's
sort moved some of them past 33 models.
Every saved model's row ends in a pin, as a currency row does: `AppIcons.pin`,
`AppIcons.pinned` in the accent once pinned, tooltip “Pin {model}” / “Unpin
{model}” (“置顶 {model}” / “取消置顶 {model}”), a 48 px button beside the
row's tap, so pinning or unpinning never chooses the model or closes the
sheet; its glyph ends at the theme's 16 px from the sheet's edge, the ✓
before it, and a fixed choice keeps its room so every ✓ lines up. An unpin
says Unpinned with Undo (XC-22). The pins are one list for every model
picker, saved in settings (`providers.pinnedModels`) in the order they were
pinned: each picker's main list shows, after its fixed choices, the pins its
filter keeps (Draw only its image models) under **Pinned** (已置顶), in that
order, then its other models under **All models** (全部模型), in the order
above, each model once; without pins it has no headings. Search, By provider,
By tag and Recently added keep every row's pin and have no Pinned group, as
the currency picker's search has none. A pin of a model that is gone is
dropped as it is read, so it never chooses anything, nor comes back with a
model added later under its id. Backups carry the pins as a setting: Replace
restores the backup's list, and a Merge keeps both, this device's first, then
the backup's others in their order (owner, 2026-12-01: "in the model picker,
we should also able to pin a model to the top of the list, like
convert->currency"). Convert's currency pins (inside `convert.prefs`) and
the tag pins set in Manage tags (`providers.pinnedTags`) merge the same way;
the rest of Convert's choices are the backup's, as with any setting a Merge
restores (owner, 2026-12-01, BD-MODEL-PINS B).
The model picker keeps its title, search field and group chips (Recently
added, By provider, By tag, with the divider under them) above its list while
the list keeps the room of one row with a line of tags. Where the chips would
leave it less, they and the divider scroll with the list below the title and
field; where even the title and field leave less, as on a phone on its side
at OS text ×2 or with the keyboard up, everything below the drag handle
scrolls as one page, and the focused search field keeps itself in view as its
results change (XC-41.18). Why: at 568×320 and OS text ×2 the chips
overflowed the sheet by 45 px, and the title and field left the list 72 px,
less than its 83 px row.
A search box's hint wraps between words onto a second line where one can't
hold it, the field growing with it, and once typing starts the field is one
line again; the compact field a keyboard folds keeps one line, as the
message box's folded hint does (owner, 2026-11-11, XC-50.14, recommended
option, by XC-45.12's rule; owner, 2026-11-30, XC-73.1 A, for the find bar
of Call, Chat, Draw, the Workshop and a code panel, its step arrows centred
on the field). The shared search box keeps that, though its hint is now the
one word “Search” / “搜索”, which fits one line (owner, 2026-12-01; it was
“Search models, providers,” / “tags…” at OS text ×1.3 on a 320 or 360 px
phone and “Search this / conversation” in Call under about 401 px); Lookup's
“Word or phrase” can still wrap. Where the hint can't fit beside Browse
models' Show all on its two lines, broken only between words, Show all moves
to a row of its own under the field, at its end, measured with the wider of
its two labels so a tap never moves it (owner, 2026-11-15, BROWSE-1 A).
In the field it is drawn as tall as its label and padding, the box's 36 px,
its 48 px target reaching past the box into the gaps (§4's One search box;
owner, 2026-12-01, BD-SEARCH-HEIGHT C); on its own row it keeps its padded
target in that row.
The currency and skill pickers, and Chat's and the Workshop's Skills and MCP
servers sheets (at the model picker's height, owner, 2026-11-14, r53), share
this layout (the shared `SearchBox`, `AppPickerSheet.searchPadding` and
`fillOrScroll`): the field 16 px in,
8 px under a title without buttons (a header with buttons is their 48 px
row) and 16 px over the first row or line of the list, as the MCP server,
font and Workshop session pickers' (the layer rule, DESIGN.md §4; it was 8);
while a short on-screen keyboard is up
their title (and the skill picker's New skill) folds and the search is drawn
compact at the sheet's top, restored when it closes; and where title, search
and a row can't fit, everything below the drag handle scrolls as one page.
With a 235 dp keyboard on a 640×360 phone the first result still shows only
in part, but its name can be read and the results scrolled (owner,
2026-11-11, XC-50.9, recommended option).

Currency rows reserve a 32 px identity column, 8 px gap, stacked code/name
and region (two visible lines each, full metadata in search and semantics),
a 24 px check slot and a separate 48 px pin action. Rows grow from 64 px.
From/To triggers retain their full ISO codes and content identities. Measure
their body-medium text with the active app/OS scale, trigger content insets and
the actual InputDecoration/theme's content padding and outline gapPadding.
Stack around the 48 px Swap action only when the whole decorated pair no longer
fits; never shrink or clip currency codes. Why: decorator consumption is part
of the field width, not a universal fixed margin. Units' From/To triggers
follow the same rule with their two selected unit symbols, measured the same
way, so at OS text ×2 on a 320 px phone “nm” and “mm” show whole above and
below Swap rather than “n…” and an empty To; wider windows keep the row
(owner, 2026-11-11, TOOLS-36 A, recommended option).
Explicit insertion-ordered pins are shared by From/To and settings backups;
they precede the unfiltered A–Z list without duplicates. Search covers all
currencies, including pins; pinning never chooses or closes the sheet.
Pin/unpin use the registered `AppIcons.pin`/`pinned` glyphs (also a Workshop
session's ⋮ Pin/Unpin and a model picker row's pin).

### Backup flows

Backup & restore is a hub with separate Back up and Restore pages. Every backup
page uses the full available width with horizontal `AppSpacing.lg` and vertical
`AppSpacing.md` padding; this overrides general page and state-panel width caps.
At available width >=680, export setup and restore review use full-width two-column
layouts (content flex 6, passphrase / restore mode flex 5, `AppSpacing.lg` gap).
Narrow layouts stack and scroll. Never promise every control fits above the fold.
Working, done and error use full-width `SettingsCard`s with centred contents,
not capped floating panels; short windows scroll without losing actions.
The canvas-coloured sticky action bar has a hairline top border and the same
horizontal page padding. At >=520 its summary and compact actions share a row,
and actions that wrap there end together at the bar's end (owner, 2026-11-11,
DATA-46.5, recommended option); below 520 they stack with full-width primary
actions. Hub footer actions at >=420
share the wider button's natural width and align their right edges across cards;
below 420, or when the wider label needs more than half the content width, actions stack at full width.
Every section label sits `AppSpacing.lg` (24 px) below the card above it,
Restore's HISTORY included (owner, 2026-11-11, REG-247.3, recommended option).
At large text, where a word wouldn't fit its place, these rows rearrange
rather than split it, each measuring its longest word with
`WholeWordsText.longestWord`: the passphrase rules take one column, a restore
summary row puts its value under its label, a History row drops the word
Choose (the chevron stays and the whole row still opens the picker), and a
picker row puts Text only under its title; at the default text nothing
changes (owner, 2026-11-11, DATA-45, recommended option), except for the
restore summary rows. There a value whose lines don't each fit on one line
beside its label goes under it, at the card's width, in English as in
Chinese: Chinese's rule (DATA-51 line 2) for both languages (owner,
2026-12-01, SE3-SKIPPED-KEYS-LENGTH C). This changes DATA-45 A, which kept
every English row side by side at the default text size: on a 390 px phone
the skipped-keys line (“Skipped — enter them again in Providers & models,
…”) read as a 10-line column beside API keys and now reads in 4 lines under
it (2 on a 1280 px window), and Providers & models' “2 providers restored”
goes under its label too; a short value such as “12 chats restored” stays
beside its label. By the same rule it goes under its label once it no longer
fits on one line beside it, at every text size: on a 390 px phone from Text
size 16, on a 412 px phone from 17, on a 360 px phone at the default 14
too, never on a 1280 px window (owner, 2026-12-01, SE4-CHATS-UNDER-LABEL
A). A stacked row takes the card's width,
so its label and value start at the card's edge, where the side-by-side
rows' labels do (owner, 2026-11-18, REG-303.31 A). The Chinese skipped-keys
line keeps each place it names whole, “服务商与模型”, “联网访问”, “MCP
服务器”, “网络”, “天气” and “空气质量”卡片, and the token's name, WAQI 令牌:
word joiners between their characters, a no-break space for a space, and a
zero-width space between two quoted places, so the line breaks between
places, never inside one, as the app keeps other Chinese terms whole (found
2026-12-01 by the page writer: at 390 px it broke “联网访 / 问”).

Group configuration and history separately in `SettingsCard`s with
`SettingsSectionLabel`s. History rows show selected counts and size; the leading
tri-state checkbox toggles all / none, while the Choose label, row and chevron open
the searchable `showAppPickerSheet`. The rows' boxes and titles line up with the
Include card's tiles above: the box centred 36 px in, the title 72 px in
(owner, 2026-11-11, DATA-46.2, recommended option). Empty histories are
disabled. The picker
retains its 520 width cap and 61.8% height; its header and footer stay fixed
around the scrolling body, and a sheet under 360 px times the text scale (a
keyboard up, or OS text ×2 on a phone up to 720 px tall) scrolls them with
the rows as one list, Apply reached by scrolling; at ×1 nothing changes, and
at ×2 a 390×844 phone's header and footer scroll away too (owner, 2026-11-11,
DATA-44, recommended option). The picker's Select all row starts 5 px further
in than its header, so its circle centres on the items' circles and the
search icon; Share's `SelectAllButton` is unchanged (owner, 2026-11-11,
DATA-46.6, recommended option). Text only for all's outline sits 8 px under
the search field and 16 px over the first item's title highlight, placed by
its outline rather than its 48 px touch area (the layer rule, DESIGN.md §4;
they were 5 and 15); with no attachment to leave out, Select all's row keeps
its touch area under the field. Separate items with
dividers. Show Text only
only for selected entries with attachments, plus a bulk Text only for all action;
mark omitted attachments in the size subtitle and show selected/total/size below.
Both Select all and per-item checks inside the backup picker use `RoundCheck`,
matching Share and retaining accessible checked state and 48 px tap targets.
An item's title and size highlight as a 10 px rounded rectangle with 12 px
inside it on each side, the menus' and text buttons' padding, so the text
never touches its edge; a title whose longest word wouldn't fit with that
padding beside Text only puts Text only under it (owner, 2026-11-15). The
History rows on Back up and Restore keep their highlight.
Cancel discards picker changes; Apply commits them. In Chat history an
untitled chat reads “Untitled chat” / “未命名对话” and an untitled Workshop
session “New session” / “新会话”, as the Workshop names it, and the search
finds it by that name. Back up marks a Workshop session's entry in the
backup's list (`sessionKind: workshop`, written only for Workshop sessions),
so Restore of a backup made since names it the same; a backup made before has
no mark and keeps “Untitled chat”, and older Buddy versions ignore the field
(owner, 2026-11-12, DATA-47.1, recommended option).

Passphrase fields share one outlined decoration and labelled visibility actions.
Explain authenticated encryption and the exact passphrase needed for restore.
Policy checks use a compact two-column grid where space permits, with icon, text
and semantics for satisfied state; an untouched passphrase satisfies no rules.
API keys require Providers & models and a distinct localized consequence warning.
Its description says that without it a backup also leaves out an MCP server
address that may hold a secret (DATA-50 A).
The file identity card offers Change file during unlock and review. From the
tap on Choose backup file…, Change file… or Choose another file… until the
picked file opens (on Android, Buddy's copy of it, which may take minutes for
a large or cloud backup) or the dialog is cancelled, the hub's Restore card and
the Restore page's file card show a spinner and “Opening the file…” /
“正在打开文件…”, on every platform, a computer's file dialog and the iPhone's
picker included (owner, 2026-11-12, UNC-221, recommended option: REG-239's
Reading becomes the owner's), and Set up backup, Choose backup file…, Change
file…, Unlock backup, Restore and the error card's Choose another file… and
Try again wait until it lands or fails; there is no Cancel, as the runner can't
stop the copy. While Restore's error card shows, a pick started from its
Choose another file… puts the spinner and the line centred under its buttons
instead of in the file card, so the reason is next to the buttons that wait
(owner, 2026-11-12, REG-249.2, recommended option), and one started from the
file card's Change file… keeps them in the file card, under the file name,
beside the greyed Change file… on a card 420 px or wider and above it on a
narrower one (a phone upright), where the tap was (owner, 2026-11-13,
REG-249.14, recommended option): one line on the page, never two. A copy that
lands after the hub was covered, or after an unlock or a restore started, is
dropped and its copy deleted, and the derived key is cleared only when no
unlock or restore reads it (owner, 2026-11-11, REG-239, recommended option). A
passphrase typed while the file opens is for that file and is kept when it
lands; one typed before Change file… is cleared (REG-249.3). Restore mode
uses `ChoiceCard`s with Merge recommended and a destructive Replace badge/action;
retain scoped replacement and content-based conversation matching semantics.

Working shows a local encryption/archive icon, determinate bar, title-weight
localized status, percentage and Cancel. Show completed/total bytes only when
the measured total matches setup content size; hide repeated preparation work
and unknown totals. No section checklist or time estimate belongs below it.
After checking, destination consent is a dedicated security checkpoint (its
heading's warning icon a `FirstLineIcon` on the heading's first line; owner,
2026-11-11, DATA-46.4, recommended option) with
unchecked new-provider / changed-URL badges, structured current/backup addresses
(address only for new providers), search override details and live approved/total
summary. Keep local destinations by default; skipped keys and declined new
providers retain the existing security semantics.

Done owns a structured receipt and next action: Show in folder / Share backup for
export. Show in folder uses the app's one reveal (`revealInFileManager`, as
About's Debug log does): Explorer opens once with the backup selected, whatever
it exits with, and the folder opens on its own only when the reveal fails, as
in the macOS sandbox (owner, 2026-11-25, DATA-58.1 A). On a phone the done
card shows as soon as the file is written, with Share backup held while a share sheet opens and until it answers, and Done
available meanwhile; a sheet that fails to open puts “Couldn’t open the share
sheet. The backup is saved; tap Share backup to try again.” / “无法打开分享面板。
备份已保存，点击“分享备份”可重试。” under the title (owner, 2026-11-11,
REG-247.20 C, recommended option). After restore, **Done** reloads Buddy in
place (described as a reload, not
a restart: the app never quits), with accurate plural counts and image/session
units and, when any were, the duplicate conversations skipped: like every
count there, the line is left out at 0, never “0 duplicate conversations
skipped” (found 2026-12-01 by the page writer). A conversation Merge keeps as a copy
is titled “{title} (imported)”, an untitled one as its list names it: a chat
“Untitled (imported)” / “未命名（导入）”, a Workshop session “New session
(imported)” / “新会话（导入）” (owner, 2026-11-11, DATA-46.9, recommended
option). Preserve global missing-key banners;
do not suppress them. Last backup is a device-local hub receipt, not portable
settings. The redesign does not change BDY3, PBKDF2-HMAC-SHA256 or AES-GCM.

Back up and Restore start only while nothing else writes data a backup carries
(owner, 2026-11-07; owner's note, 2026-11-08, DATA-42.4). Work that saves
something registers in one process-wide activity registry
(`core/activity_registry.dart`) while it runs, and only work that writes the
backed-up data counts here (`Activity.backedUp`, `ActivityRegistry.blockingBackup`):
Chat, Draw and Workshop replies (background sessions too) with their titles and
summaries, a Call in progress (a paused call is saved and doesn't count until
it resumes), Scribe, Translate (text, image, OCR), the OCR tool's reads
until their card is saved (DOC-X03 A), word lookups, enrichment and
the daily sentence, Weather, open Undo windows and their commits, settings
writes, the startup attachment recount and the data wipe. Work that writes
nothing a backup carries still registers, so quitting asks about it, but
leaves Back up and Restore available: a model download (model files and their
download rows are not backed up; speech downloads also register the model at
the start, creating the On-device provider and Local tag if needed, and the
providers section carries these rows. Disk reconciliation restores ready
models' rows after a restore. A paused download normally ends its transfer and
holds nothing; after a quit or restore it shows Interrupted with Resume and keeps
its bytes. REG-284.6b A and SPEECH-39.4 A supersede DATA-42.4 for verification,
extraction and installation: these steps remain registered after Pause, finish and install,
then the row becomes Installed with the usual completion notice; a check with more of
the model's files still to download keeps its file, and the attempt ends before the
next file's transfer (REG-298)), currency rates and
history (caches), notification writes,
the dictionary-cache prune, a write of a
setting no backup carries (`SettingsRepo.isBackedUp`: caches, retired keys,
the device's backup receipt, the remembered save and open folders
(`files.lastSaveFolder`, `files.lastOpenFolder`), the Incognito list,
chat-summary recovery, the notification list) and the Undo
window of a notification or a downloaded model package. While any of it is
registered, the hub's Set up backup
and Choose backup file…, the export's Save backup… / Back up and the restore's
Restore are disabled, and one line names what runs
(“Available when nothing else is running. Running now: Chat, Lookup.” /
“没有其他任务运行时才能使用。正在运行：聊天、词典。”): the hub's neutral
`BackupNotice` at the top of its list, and on the export and restore pages a
warning `BackupNotice` at the top of the scrolling page, highlighted because
an opened backup reaches the restore page while work runs (owner's note,
2026-11-08, REG-209). Their sticky bar keeps its own line (what the export
still needs, “Buddy reloads afterwards”), so it is never taller than with
nothing running (owner, 2026-11-08, REG-229).
Back up and Restore exclude each other: each holds
the registry's one exclusive token, the export from its save dialog to the
written file and the restore from staging through provider-address review to
the commit, and `ConfigService` export and import share one lock. While either
runs, automatic work (titles, Undo commits, startup sweeps, settings and
notification writes) waits and then runs; nothing is dropped. A file opened in Buddy waits only for a backup, restore or wipe, and
files open one at a time (owner, 2026-11-08, REG-209): an OS-opened `.bbk`
opens its Restore page while other work runs, where Restore enables by itself
once that work ends, and an agent or skill opened after it waits until the user
leaves Backup & restore, the hub the `.bbk` opened under its Restore page: Back
from Restore shows the hub first, and the next file opens only once the hub's
route closes (`app.dart`). Why: data written while a
backup reads is missing from the file the user trusts, and a restore racing a
writer can lose either side.

Speech uploads retain at most ten minutes of speech PCM (silence is dropped),
bounding memory rather than timing out a microphone. A permanent upload refusal
after heard text commits that text and ends dictation with the existing error;
Call stops without answering that turn. A batch phrase whose upload fails
otherwise (a 5xx, a throttle, a time-out, a dropped connection) is uploaded once
more after a short wait (1 s, or a 429's Retry-After up to 5 s;
`sendSpeechRequestOnceMore`), and a second failure ends dictation the same way
with the error for its cause, so no phrase is dropped in silence (owner,
2026-11-30, SPEECH-53 A). Starting dictation (Chat's, Draw's and a Translate
card's microphone, not Call's live listening) first ends a read-aloud in
progress, on any screen, as its Stop does, its control back to Read, and the
voice's player stops before capture opens: Buddy never listens while it
speaks, Call's rule (owner, 2026-11-30, SPEECH-54 A). Both ways: while that
dictation is open (paused too), until its microphone closes, a read that
would start (a Read tapped, a Chat read whose voice check ends then) ends at
once instead, as its Stop ends it (`TtsCancelled`), its control back to Read,
with no message (`SpeechService._dictating`; owner, 2026-12-01, BD-SPEECH-54
B). A cloud read-aloud
sentence whose request fails is asked for once more the same way (a Stop never
is); a sentence still missing, or an on-device sentence that made no sound, is
counted (`TtsCompleted.skipped`), and Chat, Translate (with OCR, Scribe and
Lookup) and Call show one warning after the read, kept in Notifications:
“Some sentences couldn't be read aloud.” / “有些句子未能朗读。” (owner,
2026-11-30, SPEECH-56 A). On Android both read-aloud players play each clip with
short focus that lets other audio duck (`gainTransientMayDuck`,
`readAloudAudioContext`), so music dips during a read and comes back; iOS's
one audio session, shared with the recorder, is left as it is. The audio
package tells Dart nothing when another app takes the focus and pauses the
player, so a clip whose position stands still for 2 s while Buddy waits for its
end ends the read as Stop does (`ReadAloudHaltWatch`, `TtsPlaybackHalted`)
(owner, 2026-11-30, SPEECH-57.3 A). A Deepgram dictation the service ends
by itself (not Stop) keeps the words heard and shows the voice-input error
(“Voice input error: Network error. Check your connection.”); Call sends the
turn as it is (owner, 2026-11-18, SPEECH-40 A). Read-aloud script routing uses
speakable text, not removed code. A formula Chat draws as math is left out, as
code and tables are, and a "$" escaped with a backslash stays text, as Chat
shows it (owner, 2026-11-18, SPEECH-41.1 A). Every mark escaped with a
backslash is read as Chat shows it, the mark without its backslash and never
as markup: "5 \* 3" reads as "5 * 3" does, "snake\_case" as "snake_case"
(SPEECH-45 line 1). A link is read by its label however long its address;
the cap that drops a token of over 200 characters with no spaces (an address,
base64, a hash), unless most of it is a script written without spaces, is
applied once links and addresses are left out (SPEECH-44). Triple and nested
paired emphasis is stripped repeatedly, as is bold that closes inside a word
("**API**s") or wraps dropped code or a link; a * or _ that no pair took is
dropped unless it is
inside a word, where a * stays as before ("a*b", "2*x") and a _ reads as a
space, in every script (owner, 2026-11-18, SPEECH-41.3 A); and multiplication
reads "times" in English ("×" otherwise): a * between numbers (any spacing), or
before a signed number, an amount or a bracket when spaced on both sides or on
neither, and a × between digits ("2×4"; owner, 2026-11-18, SPEECH-41.2 A).
German dictation pins Qwen3 to German. Model sizes match all published manifest
files.
Qwen3 ASR 1.7B's summary, details and size line all say about 2.2 GB using
the size counter's binary units; its >2.5 GB RAM requirement is unchanged.
Qwen3 ASR (0.6B) is offered on phones (Android and iOS) as on computers, and
its card and the On-device guide no longer say computers only; Qwen3 ASR 1.7B
stays computers-only (owner, 2026-11-30, QWEN3-PHONES B).
Every size Buddy writes is KB, MB or GB (Backup's also B under 1 KB and TB
from 1024 GB), still counted in 1024s, from one
formatter (`formatByteSize`), the same in Chinese, each place keeping its
precision: Backup one decimal ("12.0 MB"; it wrote KiB, MiB and GiB), the
model pages whole MB below 1 GB and one decimal from it ("840 MB",
"2.2 GB") on a card, a download's progress ("1.2 GB / 2.2 GB") and an
Unused models on disk card alike, Share whole KB below 1 MB (owner,
2026-11-25, XC-70.7 A). On the model pages a size above 0 and under 1 MB
reads "<1 MB", so a small leftover folder never reads as empty beside its
Delete, and an empty one "0 MB" (owner, 2026-11-30, XC-73.7 A). A figure is
rounded before its unit is chosen, so a size just under a unit reads 1.0 of
it ("1.0 MB", "1.0 GB"), never 1024 of the one below ("1024.0 KB",
"1024 MB"; XC-73 line 7).
SenseVoice uses FunASR Model License v1.1. Full/read-only storage and damaged downloads have
specific localized recovery messages without local paths. A damaged download's
copy kept in Notifications says “Failed to download <model>: The download was
damaged. Try again, or choose another mirror in Settings → General → Model
downloads.”, its “Settings → General” a link to the page; its toast says the
short “… The download was damaged. Try again.” wherever the whole takes more
than the toast's two lines (at 390 px in both languages; a 1280 px window's
Chinese toast holds the whole). A download error's short text goes to the
toast, its whole one to Notifications (owner, 2026-12-01, BD-SPEECH-57.1 C).

Quitting asks first while work that saves something is registered (owner,
2026-11-07, DATA-41; 2026-11-08, DATA-42.5), whether or not a backup carries
it: a running model download asks, OCR in a Translate image card asks
(“Running now: Translate”), and a picture the OCR tool is reading, which
saves its card, asks under its own name (“Running now: OCR.” / OCR;
`Activity.ocr`, held until the card is saved; owner, 2026-11-24, DOC-X03 A)
and holds Back up and Restore; work that saves nothing, such as a connection
test or read-aloud, quits at once. On desktop, closing
the window, ⌘Q or the Dock's Quit on macOS and
Alt+F4 go through `AppExitGuard`: a running backup or restore asks its own
“Cancel this operation?” and cleans up before quitting, and a running wipe
refuses. Otherwise, while any other work is registered, one `AlertDialog`
asks “Quit Buddy?” / “退出 Buddy？” and names it with the busy line's names
(“Running now: Chat, Lookup. Quitting stops this work before it finishes.” /
“正在运行：聊天、词典。退出会中断未完成的任务。”). **Keep running** (继续运行) is
the autofocused default, as are Escape and a tap outside; **Quit** (退出) has
the backup question's destructive `error` fill and lets the work stop with the
app, as quitting always did. In a short window the question's title and text
scroll while the answers stay, and the focused Keep running keeps its focus
tint but draws its label in `appAccentText` (#005A9E on #E5F1FC, 6.20:1;
#8ECBFF on #1A2735, 8.76:1) (owner, 2026-11-08, REG-230). An open Undo
window is never asked about: quitting
closes it and stores its removal first, then quits, or asks about the other
work (owner, 2026-11-08, REG-213). Nor is a save that waits for typing to
pause (Scribe's note and instructions are written half a second after the
last key): it holds Back up like any write, and a quit that goes ahead
writes it first (REG-303 line 24).
One quit shows one question: a confirmed backup
cancel quits without asking about other work, and another quit request while
the question is open neither stacks a second one nor quits. Its text is fixed
when it opens, so work that ends meanwhile leaves the answer to the user.
On a Mac the window's close button asks before the window goes, as ⌘Q does,
and the window stays while the question is open; once the close goes ahead,
Buddy quits without asking again, and work that starts meanwhile stops with
it (device check 967, UNC-114). Buddy never stays running without its window.
Nothing registered quits at once, as does a quit before the app's navigator
exists (startup, database recovery, “already running”; device check 954).
The database recovery screen offers Open data folder only on a computer,
whose file manager reaches Buddy's data folder; on Android and iOS, where
that folder is Buddy's own, out of the Files app's reach, it shows the
error, the hint, the path and Retry (and Quit on Android), so no button
fails there and asks to open the path by hand (owner, 2026-11-30, APP-34.1
A).
Phones have no quit path. On Android, Back at Chat's main screen sends Buddy
to the background on every version, as Home does: Back never closes Buddy,
nothing it runs stops (a reply, a call, a download, a drawing), and Buddy
opens again as it was left. Android 16 did so already; Android 15 and older
closed Buddy and stopped that work (owner, 2026-11-30, APP-33 A). The
runner answers the framework's `SystemNavigator.pop` with `moveTaskToBack`
(`MainActivity.popSystemNavigator`), so Android 16, which sends Buddy to the
background before Flutter hears of Back, is unchanged; Quit on the start-up
screens closes Buddy through the runner's `buddy/app` `quit`. Why: quitting
stops that work midway, so the user decides; a removal is a deliberate act,
so it always completes.

### Long-running work and speech

Stop is reserved for AI or other long or costly operations. Plain data fetches
(Weather, Currency rates/history and dictionary entries, including Saved words
card loads) show progress only: they are bounded by an 8 s timeout and
cancelled by a new request. Leaving a tool's page does not cancel them: the
result is there when the tool is opened again (owner, 2026-11-07); a Saved
words card load still ends with its card. All operations use
`OperationOwner` (or its keyed form when independent entries run concurrently).
Weather refresh keeps the previous report undimmed and replaces Refresh's 24 px
glyph with a 24 px inward-painted spinner in the same icon-button slot, disabling
duplicate taps until completion. Why: progress belongs beside its originating
action without making cached weather harder to read.
The spinner keeps the button's name, “Refresh” / “刷新”, and carries
`commonLoading` (“Loading…” / “加载中…”) as its semantics value (TOOLS-33);
meanwhile its tooltip stays out of semantics, so the name is said once
(TOOLS-34). Why: a stable name for screen-reader navigation, with the state as
its value.

A Stop takes the place of the action that started the work and gives it back
when the work ends; there is no separate Stop row. It matches its neighbours:

- An icon action (Send, Generate, Translate's arrow, microphones, read-aloud,
  Recheck, Import top voices, a loading spinner, a card's refresh, About's
  Check for updates spinner) becomes
  `CircleStopButton`: an `error` ring around a small square on a light
  `errorContainer` fill. One size rule holds everywhere: at rest the Stop
  looks the size the button it replaces looked, so it is never bigger than
  that button or its neighbours.
  - A filled button keeps its disc: 40 px (`kPrimaryActionSize`) for Send and
    Generate, 34 px for Translate's arrow. An image card's working Stop is the
    delete's 34 px disc, centred in the top bar; its batch count sits beside
    it only when there is more than one batch, and a single batch spins.
  - A bare icon, whether an icon button or a message-action chip, gives the
    Stop its icon size for the ring and fill, and its own highlight: the
    Stop hovers and presses in exactly the highlight of the button that
    started the work, same shape, size and colour. An icon button's Stop
    (`CircleStopButton.forIcon`) highlights in its circle; a message-action
    chip's Stop (`MessageActionStop`) is the same chip, in its rounded square
    with its border. Read under a Chat reply, in Translate's text sheet, under
    Scribe's result and under Lookup's AI answer:
    15 px in the chip's 31 px rounded square (`kMessageActionIconSize`,
    `kMessageActionSize`); the Chat top bar's read-aloud 22 px in 32; the
    composer microphone 24 px in 32; a model download's Stop 24 px in 32,
    beside its Pause (`localModelActionIconSize`, `localModelActionSlot`);
    Translate's microphone and text-card Read 20 px in 32; Import top
    voices 20 px in 32; Web access Recheck 18 px in 32; a card's refresh
    (Lookup's Forms & synonyms, AI answer and Sentence of the day, Saved
    words) 20 px in 28. The icon sizes are constants shared with the buttons
    they stand in for.
  - Beside visible discs (the dictation panel's Pause and Language) the Stop
    is a full 32 px disc like them; a loading sheet's Stop is 40 px.
  A button placed in a larger slot is centred so its highlight keeps its own
  size. The hit target stays at least 48 px without enlarging the circle.
  The ring, its fill and the square are painted as one shape on the device's
  pixel grid: a whole, even number of device pixels across, rounded down, and
  the fill stops under the ring, so the Stop is as crisp as the icons beside
  it at any pixel ratio. The square's corners are rounded by about 22% of its
  side, at least one device pixel, so the 15 px Stop's 4 px square stays a
  square rather than a dot (a fixed 2 px radius made it a record symbol).
  The ring spins while work is pending and stays still for ongoing capture
  (dictation); a model download's ring fills with the download (spinning
  while its size is unknown, still while paused). A disc Stop and a
  labelled Stop show an `error` tint on hover and focus (16%) and when
  pressed (24%), so they read as clickable on their light red fill; an
  icon's Stop uses its button's highlight, as above.
  `LabeledStop` alone has an owner-accepted contrast exception for 16% hover/focus
  and 24% press ink, including native compounded highlight/splash ink. This is
  not an accessibility fix: measured held-state examples reach 2.49:1 light and
  3.27:1 dark for focus-plus-press (3.01:1 / 4.16:1 pressed). Resting labels must
  still meet 4.5:1, and the named Stop, square icon, outline and focus affordance
  remain available. Why: these states provide interaction feedback rather than
  new diagnostic content; the stable resting label identifies the action before
  activation. Focus can persist until moved, so this deliberately accepts that
  limitation too. Do not extend the exception to errors, ordinary actions, status
  text or other controls, or increase the specified ink percentages.
- A labelled action (Scribe's actions, Test connection, MCP setup's Connect,
  Auto-detect with its percentage, Call's Read and Replay pills) keeps its
  own button type, shape and size and becomes an outlined
  `error`-on-`surface` Stop with the stop icon (`LabeledStop`). Test
  connection's Stop fills exactly the button's box. MCP setup's Connect
  keeps one slot for both, as wide as the wider (owner, 2026-11-27,
  SET-52.5 A). A server page's Refresh tools row is no Stop: it is greyed
  while it runs, and its Stop spins in the Tools card ("MCP servers" in §5;
  owner, 2026-11-27, MCP-REFRESH note).
  Call's Read/Replay Stops use Call's dark surface and dark error ink even in
  a light app. Their local clipped Material paints the shared error interaction
  overlay above the pill fill. Why: an opaque child hides InkWell feedback,
  and global light-theme roles do not belong on Call's dark canvas.
  Auto-detect is sized once for its widest Stop label ("Stop 100%") and keeps
  that box idle and busy, so neither it nor the Capabilities heading moves.
  Its percentage has a slot for "100%" after "Stop", in tabular figures, so
  "Stop" keeps its place from 9% to 10% to 100%.
  Scribe's Rewrite row is replaced by one full-width Stop, like Format and
  Summarize.
- Lookup's page-flip book shows progress only and is never a button; its card's
  refresh button becomes the Stop.

Keyboard focus moves with the swap: `StopFocusHandoff` wraps the slot an
action shares with its Stop, so when the focused action becomes its Stop the
Stop has the focus, and when the Stop gives way the action gets it back (in a
row of actions sharing one Stop, the one that started the work). Focus that
is elsewhere is never moved. Why: the action and its Stop are different
widgets, so the focus used to fall back to the control focused before, and a
second Enter under a reply ran Retry while Read went on.

Translate's arrow is grey and disabled with no source text, blue with text, the
circle Stop while translating, and blue again after Stop or completion so a
finished translation can be retried. While the speech recognizer prepares, the
composer microphone slot shows a 32 px accent spinning circle with a hover and
long-press tooltip and the semantic status **Warming up…** / **正在预热…**,
read once when focused: the tooltip is excluded from semantics. The status is
no live region, so a screen reader doesn't announce it by itself: the
microphone already records while it shows, and the announcement would be
transcribed into the dictation or the call (owner, 2026-11-30, CALL-59.2 A;
it was a live status, spoken once). The label stays (SPEECH-25.2 B). Capture
is buffered; the wave appears only at the listening event (frozen while
paused). The on-device recognizer and the read-aloud voice (Kokoro) unload after 3 idle
minutes, as OCR's worker does (TR-17 A), never while a call is on; a paused
call holds them for those 3 minutes only (owner, 2026-11-26, SPEECH-50.3 B).
The next use, a resumed call's first turn included, loads them again under
that Warming up, its capture kept (owner, 2026-11-25, SPEECH-50 line 3 A): the
call's circle shows the same spinner (the size and 3 px stroke of Thinking's)
with the tooltip and status **Warming up…** (no live region, CALL-59.2 A) in
place of the equalizer, until the listening event (built in `5b804851`; kept
by the owner, 2026-11-26, open decisions, SPEECH-50.3 A). One dictation kept Qwen3 ASR
1.7B (more than 2.5 GB), or a phone's SenseVoice and Kokoro, loaded until
Buddy quit. Existing
Pause, Language and Stop controls remain available during warming. Pause and Language sit
in the recording panel as accent icon buttons with their 32 px highlight circle
always shown (a hairline-ringed surface disc), beside a still-ringed 32 px Stop,
all in 48 px slots at the pitch of the composer's + and microphone below, so
Pause and Language line up over them. A model download in Settings (Providers
& models' on-device OCR and speech rows) shows Pause/Resume, keeping the
partial file, and a Stop that discards the partial after the existing
confirmation above 5%, built like read aloud's controls (owner, 2026-11-16):
Pause/Resume is an icon button like the row's Download and View details (24 px
icon, 32 px highlight, 48 px target, the row's icon colour), and the Stop is
that icon's Stop (24 px ring in the same highlight), its ring showing the
download's progress. Why: the 32 px pause ring and disc Stop were bigger than
the buttons beside them, and the ring's 17.6 px pause glyph at a 15.2 px
offset was blurred at every pixel ratio. A screen reader reads Pause and Stop
by their labels only, not the ring's value. The percentage comes from the row:
a speech row's bar reads it once (its progress text gives the sizes), while an
OCR row reads it twice, as its bar's value and in its progress text
(“Downloading… 42 MB / 138 MB (30%)”, “正在下载… 42 MB / 138 MB（30%）”).
In Chinese the OCR row names each step as the speech rows do: 正在下载…,
正在验证…, 正在解压… and 正在安装…, words the OCR tool's and Translate's model
notices share (owner, 2026-11-18, SET-45.3 A).
The Stop confirmation's dismiss action is **Cancel** / **取消**, running or
paused; dismissal changes neither transfer state nor retained bytes.
A persisted speech downloading/extracting row without this run's coordinator
attempt is interrupted, not busy: show Resume and Discard while retaining bytes.
Live attempts and the post-install catalog refresh stay guarded as busy.
Why: an app exit cannot leave a recovery action behind a perpetual spinner.
Every refused microphone request uses the same full settings remedy:
“Voice input needs microphone permission. Enable it in system settings.” /
“语音输入需要麦克风权限。请在系统设置中开启。”
Draw publishes these same controls into its composer panel: the wave stays
beside the input, the prompt retains its idle width (including at 360 px), and
the attachment panel remains available when dictation is idle.
OCR never manages downloads: its notice opens Settings and shows
read-only progress, its bar, percentage and Open settings wrapping centred
under the centred message, Open settings' label centred on its lines (owner,
2026-11-11, recommended option, TR-30.2; OCR's page, a Translate image card
and Translate's OCR sheet share it). While an OCR card's picture is read,
its top bar holds only the shared circle Stop, which cancels but keeps the card
and its picture; the card then says Stopped under the picture, and Run again on
its bar reads the picture again. Delete under the card removes it, with Undo.
Call's End,
Mute, Redo and the interrupt circle keep their distinct purposes.
Replay retains pause/resume transport behaviour: its visible Stop is outlined,
but assistive technology announces Pause replay while playing and Resume replay
while paused. Progress is rendered only while its operation is actually pending;
idle controls must not acquire a progress animation merely to fill space.
Stop reaches the transport and rejects late errors/progress. Draw deliberately
retains a billed image delivered after Stop while the same operation still owns
its drawing, including its history entry; deleting that drawing and the
controller's disposal invalidate that ownership; New canvas, History and
leaving the Draw page do not (owner, 2026-11-30, DRAW-47 A). Other stopped
work rejects late results.
A Chat or Workshop reply cut off without an error shows "Stopped"
/ “已停止” under it, whoever cut it off: the user, or the app or the OS
(background time ran out, a crash, a stream that ended early), since the
reply's state is the same; one that failed shows its error alone, and the
output-limit and safety notes stay as they are (CHAT-32). A connection that
closes in the middle of an answer, a stream that closes before its finish
event (GPT-6's last event, an OpenAI-compatible server's finish reason or
[DONE], Claude's message_stop, Gemini's finish reason) and a reply Gemini
ends early with no error (OTHER, LANGUAGE, MALFORMED_RESPONSE and the like)
count so only for these replies; everywhere else (Translate, Scribe, OCR,
Lookup, Call, titles, a summary) each is the error it is, shown as that tool
shows any failure, with no sentence of its own: an early close is the network
error, Gemini's early end the provider's server error, so Translate shows it
above the words that came, Scribe keeps its earlier result (TOOLS-13 A), Call
says its reply failed and a title stays the provisional name. A finish
reason Buddy doesn't know (some local servers' own) stays a finished reply
(REG-296; owner, 2026-11-30, TR-51 A). Translate, Scribe, Lookup and OCR stopped from
outside their Stop (removing their model or provider cancels its requests
at once; deleting PP-OCRv6 ends an on-device read, TR-41) show what their
own Stop leaves (XC-68 line 1). An OCR card read again keeps its text until
the new reading is in, as a Translate picture keeps its translation: a run
that fails or is stopped leaves it under its error or Stopped (TR-39), and
a card the missing model stopped loses its notice, unsaved, once the model
is ready (TR-41). In Saved words a ↻
of a word's block so stopped leaves the block, as Stop does (TOOLS-46). A
Forms & synonyms request stopped by its Stop, by removing its model or
provider, or by a phrase looked up while it runs (Back then shows the word,
TOOLS-46), before it gives a block, on Lookup or in Saved words, leaves
Stopped / 已停止 where the card says No forms or synonyms available. /
没有可用的形态或近义词。 for a reply that really had none, in the same place
and style (owner, 2026-11-18, TOOLS-44.1 A). A Workshop reply still
arriving is saved as cut off and its last save clears that, so one Buddy was
ended during reopens marked; it has no Continue: you ask in the box (owner,
2026-11-11, AGT-33.8). As
Chat's, it is saved as it arrives, at most once a second, on every platform,
and also when it proposes a change and at once when Buddy goes to the
background on a phone, so quitting Buddy or a crash keeps all but its last
second, reopened marked Stopped with Copy and Report; the cost is a small
database write each second per running reply (owner, 2026-11-11, AGT-38.2).
Failures use `describeError` through the existing inline error state or
top toast `Report.*`; automatic titles keep the provisional name and only log
failure, without creating a notification. What a provider's failure says is
that one mapping, the same in Chat, Test connection, Translate, the Workshop,
Call, the tools and a Draw card's fallback: a 401 says the key was rejected
(`errorAuth`), and a 403 that the request was refused, “The provider refused
this request (HTTP 403). Your key may lack access to this model, or the
provider may not serve your region.” / “服务商拒绝了此请求（HTTP 403）。你的密钥
可能无权使用此模型，或服务商不在你所在的地区提供服务。”, true whether the key
lacks access, the provider doesn't serve the user's region (OpenAI's 403) or
a gateway's block page answered (owner, 2026-11-30, LLM-58.3 A); a Draw card
keeps its own access sentence for a 403 (REG-107). A 400 or 403 that names
organization or account verification (OpenAI's “Your organization must be
verified to …”, for a reasoning summary, streaming or a model) says Draw's
sentence for it, “This model requires additional access or account
verification. Check your provider account.” / “此模型需要额外的访问权限或账户
验证。请检查服务商账户。”, everywhere, pointing at the provider account rather
than the key or the model's settings (owner, 2026-11-30, LLM-55 A). A server
whose certificate this device doesn't trust (a self-signed server on the local
network, a network or antivirus that inspects https, a portal answering on
443; a TLS handshake that fails with CERTIFICATE_VERIFY_FAILED) says “The
server's security certificate isn't trusted on this device.” / “此设备不信任
服务器的安全证书。” everywhere, a Draw card, a speech provider's Browse, MCP's
Settings row and a server's saved status included, where it said “Something
went wrong.” or that the server couldn't be reached; any other TLS failure
keeps its sentence, and MCP's model still reads MCP's own “The server's
certificate isn't valid.” A web search that meets one tells the model
“The server's certificate isn't trusted on this device.”, where it said
“Network error: the connection failed.”, and doesn't try that key again
(owner, 2026-12-01, BD-LLM-MAPPING B). An image translation stops its
other batches at it, as at a bad address (REG-277) (owner, 2026-11-30,
LLM-58.1 A). A provider
address that answers 2xx with a web page (its content type text/html or
application/xhtml+xml: a self-hosted chat UI's page, a site that answers
every path with its page) says, in Test connection and as the reply's error,
“This address answered with a web page, not the provider's API. Check the
Base URL.” / “此地址返回的是网页，而不是服务商的 API。请检查基础 URL。”, on
every provider kind, where it said “Something went wrong.” or left an empty
reply marked Stopped; the page itself is never read, and an image
translation stops its other batches at it (owner, 2026-11-30, LLM-58.2 A).
A Draw card says it too, on every route a picture is asked on, where it
said “Network error. Check your connection.”: a Draw request reads its
answer's content type before its JSON, and a refusal's own page keeps its
status's sentence, as in Chat (owner, 2026-12-01, LLM-58.14 A). Any other
2xx answer a Draw request can't read as a JSON object (plain text such as
“OK”, a JSON list) says “Something went wrong.” / “出了点问题。”, as Test
connection says for it, with what the server sent under Provider details
by the details' usual rule (keys removed, never a JSON dump), where it
said “Network error. Check your connection.” (owner, 2026-12-01,
BD2-LLM-58.14 B).

Chat's earlier-reply Retry and Continue keep the reader's position while the
new version streams in place; Send and the last reply's Retry/Continue still
follow the end (owner, 2026-11-17, CHAT-42 A). During a Chat reply, earlier
replies keep Copy, Read aloud, Share and Report but hide Retry, Continue and
Continue in a new chat with a summary. Draw likewise hides earlier pictures'
Retry while generating; these actions return on completion or Stop (XC-62 A).
A reply with no prompt before it (the summary a chat continued from a summary
opens with) has nothing to ask again: it draws no Retry, and its row keeps no
room for one, so it is the same idle and busy (owner, 2026-11-28, CHAT-57.5
A). Under a card with pictures, Share and Report move left into Retry's place
while Draw is busy and back when it finishes, as Chat's replies' buttons do;
the row keeps its idle footprint, so a pager or the cards below never move
(owner, 2026-11-18, REG-303.19 A). Only a failed card with no pictures, whose
only action is Retry, keeps Retry's space, so its row stays and the cards
below don't move; the hidden Retry isn't painted, reachable or read (owner,
2026-11-18, REG-291.15 A).
History Delete stops the selected chat's reply and title immediately, whether
open or in the background. The eight-second deferred deletion stays; Undo
restores its partial reply marked Stopped with Continue, not a restarted turn
(CHAT-44.2 A). The auto-read tooltip calls new model outputs "replies", matching
the app's terminology; Chinese remains 新回复 (CHAT-44.3 A).

OCR Vision, like Chat, the Workshop and Draw's references, sends the picture
as it was picked, every detail in it included (owner, 2026-11-27, as Chat's
attachments above; the type sent is the bytes' own format, REG-300). The
exception is a GIF, which Gemini doesn't take and OpenAI takes only still:
it goes as a PNG of its first frame, the frame on-device OCR reads, decoded
alone (not every frame), carrying its pixels and colour profile only
(`pixelsOnly`; the profile read from its ICCRGBG1012 extension, which the
image package skips), as every picture Buddy makes again, and fitted as a
PNG is below (owner, 2026-11-28, TR-49.3 A; Chat and the Workshop make a
GIF a JPEG, above). A GIF the image package can't read goes as picked.
Only a picture over the limits
is fitted (`fitVisionImage`): sides over 8000 px are scaled to an 8000 px
longest side, and inputs over 3.75 MB (5 MB of base64) are re-encoded, a PNG
as a PNG while that fits and otherwise at high-quality JPEG, then reduced
only until they fit (TR-32.2 A). A fitted
picture is decoded and re-encoded by the image package as its pixels only
(`pixelsOnly`): its orientation is turned into them, and nothing of the
original goes with it but its colour profile, no EXIF, XMP, IPTC, comment,
PNG text or other chunk (owner, 2026-11-27: "we should not copy anything to
that photo", as Chat's remade photos above; COLOUR-PROFILE B keeps the
profile, a PNG's as its iCCP chunk). On Android
and iOS, OCR's camera and photo-library picks ask the picker for at most
4096 px wide (ocr_screen.dart, image_picking.dart), so a wider phone photo
arrives at 4096 px before this fit (DOC-W17 A, 2026-11-19). OCR keeps that
copy rather than taking the original as Chat does, and its Vision sends it to
the vision model, which reads text in it as well as in the original (owner,
2026-11-27, OCR-VISION-PHONE A). On-device OCR, which sends nothing, is
unchanged. A picture sent as picked keeps its own orientation tag, which the
provider's decoder applies as it reads it. Buddy shows a picture as Flutter
does, turned only by an orientation stored as one SHORT, as cameras store it,
and a card's size (`imageDimensions`) and on-device OCR's frame
(`decodeOcrImage`) follow that (TR-36); a provider that applies EXIF
orientation turns such a picture the same way. An orientation stored another
way (a LONG, or two SHORTs), which Flutter leaves unapplied, may be applied
by a provider, which then sees that rare picture turned where Buddy shows it
unturned; a fitted picture is turned by the image package, which reads either
form. A Chat or Workshop photo sent as chosen keeps its own tag, as an OCR
picture does; a remade one has its turn in its pixels and no tag.
Vision's output-limit and safety cut-offs show the existing
red warning above the OCR card's picture, keeping the partial text with Read
and Copy.
An explicitly reported thinking-used-output-limit selects the existing
`chatThinkingUsedOutputLimit` explanation, even with empty text; otherwise
the limit/safety warnings are unchanged. A new reading of the card resets the
transient flag (TR-34.1-thinking A, 2026-11-18). Partial image-translation request failures name the last
request's cause on a second centred red line after the failed-section count;
malformed responses keep the count alone. That cause is transient, unlike the
saved count and output-limit flag (REG-277 A). One section reads “1 section
could not be translated and still shows the original text.”; two or more keep
“show”, and the Chinese is unchanged (owner, 2026-11-18, TR-32.6 A).

Text Translate Stop, and ✕ on the original while its translation is still
coming in (owner, 2026-11-18, TR-35.2 A), mark only a working run
`stopped: true`, retaining its partial words; ✕ before any word has come
leaves the card's translation as it was before the run, unmarked (owner,
2026-11-28, TR-01 A), and ✕ on a card not translating marks nothing. History
and backups preserve the mark; old rows default false.
A card still being translated when the history is saved is saved as its
Stop leaves it, its words so far marked Stopped, so a run the app's end cut
(a quit, a phone's background kill, a crash) comes back looking cut (owner,
2026-11-25, TR-44.8 A); one with no words yet is saved as it was before the
run (TR-01 A), and a run that ends in an error is saved as it ended.
The target pane shows neutral bodyMedium Stopped / 已停止 above the words,
and another translation's first words clear it (TR-34.2 A, 2026-11-18), as
Clear does, with any cut-off reason (REG-303 line 22, TR-35 line 2). A text
card whose run ended at the output limit while the model was still thinking,
before any answer (`StreamDone.thinkingUsedOutputLimit`), shows
`chatThinkingUsedOutputLimit` as the OCR tool, Chat and the Workshop do, in
place of `chatReplyLimit`, and saves that it was thinking (`thinkingLimit`),
so the sentence stays after a restart; one helper (`cutOffReplyText`) picks
the cut-off line for the OCR tool's cards and Translate's text cards (owner,
2026-11-28, TR-49.5 A), and for Lookup's AI answer, which shows it under its
card in bodyMedium in the theme's error colour, where Stop puts Stopped, and,
with no words, as the error in the answer's place (TR-51). That restart rule holds only for a card that had no
translation before the run: over a translation kept from before it (TR-01
A), a run cut with no words shows its cut-off line as a failure's line (the
entry's transient `error`), until Buddy is left, and saves the card as it
was before the run, so a restart shows the translation alone (owner,
2026-11-29, TR01-READINGS B, narrowing TR-49.5 A's "keeps it after a
restart" to cards with no earlier translation). Over a translation kept with its cut-off reason, a
failed run's line shows in place of the cut-off line, which a restart brings
back: one red line, the newest. Translate and Scribe
show centered No matches / 没有匹配结果 under Search only for a nonempty
normalized query with no matching placed cards/notes (XC-66.4 A), 8 px under
the search field in both (owner, 2026-11-18, REG-303.26 A). Both use
`toolErrorNoModel`: Choose a model in the top bar first. / 请先在顶部栏选择一个模型。
Their Select model buttons stay unchanged; old per-tool keys are removed
(XC-66.6 A). Translate text/image/batch causes, Scribe, Lookup, OCR and Call's
grammar check (one turn's text; owner, 2026-11-18, XC-68.2 A) and failed
Pronunciation chip's tooltip (one turn; owner, 2026-11-19, CALL-50.2 A)
explicitly use `ErrorContext.tool`: This text is too long for the current
model. Choose a model that handles longer text. / 当前模型放不下这么长的文字。请换用能处理更长文字的模型。
Chat retains conversation-specific advice (XC-66.2 A). Call's reply and the
Workshop have no new chat, only their New session (新建会话), and DESIGN keeps
会话 for their sessions: they use `ErrorContext.session`: This session is too
long for the current model. Start a new session, or choose a model that
handles longer sessions. / 当前模型放不下这么长的会话。请新建一个会话，或换用能处理更长会话的模型。
(owner, 2026-11-18, XC-68.2 A). So does Call's notice when its topic
suggestions fail (owner, 2026-11-19, CALL-50.2 A). No place gets Chat's advice
by default: every place that turns an error into words names Chat, a session
or a tool, and `test/r86_error_place_test.dart` lists them (owner,
2026-11-19, FAMILY-ADVICE A). Only Chat's own places (its replies, notices
and history) and the Workshop's chat picker, which shows a Chat
conversation's turn, name Chat; Call's reply, topics and call list and the
rest of the Workshop name a session; everything else names a tool and gives
the tools' sentence: Draw's error lines, dictation and voices (in Call too:
they read one turn or one reply, as Call's checks do), Settings, model
downloads and sharing.
Translate's empty input card alone counts as nothing matched, so a search
with only it says No matches too, as Scribe, Saved words and History do
(owner, 2026-11-18, REG-303.23 A).

Tool work belongs to the tool's controller, not its screen: model/network work
keeps running when another tab or route is shown or a tool page pushed over
Tools is left, and publishes to whichever screen shows that tool next.
Disposing the controller cancels its requests. Chat replies belong to each chat
and continue independently. A Workshop reply belongs to its session the same
way: closing the Workshop or starting a new session leaves the reply, its tool
calls, any proposal it makes (filed in the stored session when no screen shows
it) and the session's title running and registered until they finish, and
reopening the session shows the reply finished or still arriving, with Stop.
Each Workshop screen keeps its own controller, so a nested Edit with AI still
leaves the conversation below it alone; deleting the session stops the reply
(owner, 2026-11-08, AGT-31.5). A Draw generation belongs to its drawing the
same way: opening another drawing from History, New canvas or a Draw agent's
Test leaves it running, its pictures saved to the drawing it was made for
(which History lists from its first picture) and its title made from that
drawing's prompts; reopening the drawing shows its cards as they stand, the
card still generating with Stop, or finished, one that failed meanwhile with
its error and Retry. Only Stop and deleting the drawing stop it, so each
drawing runs at most one generation (owner, 2026-11-30, DRAW-47 A). A
drawing History doesn't list (a new canvas with no picture yet) has nothing
to reopen: a picture that fails there meanwhile raises one error notice
naming its prompt (on one line, at most 60 characters) and the reason its
card had, "Draw couldn't make “a red dragon”: Blocked by the provider's
safety filter." / “画图未能生成“a red dragon”：已被服务商的安全过滤器拦截。”,
and nothing is kept; a failure seen on the canvas isn't said again (owner,
2026-12-01, BD-DRAW-47 C). A picture there that the phone's background
time stops raises the same notice with the card's word for a stopped
picture, "Draw couldn't make “a red dragon”: Interrupted" / “画图未能生成“a
red dragon”：已中断”, saved to Notifications like any error, so it is there
with the dot on Settings when Buddy comes back from the background; a
picture billed before the stop that still arrives keeps its drawing and
raises none (owner, 2026-12-01, BD2-DRAW-47 C). On a
phone a Workshop reply also keeps Buddy running in the background as a Chat
reply does: Workshop replies count with Chat's in Android's notification and
in iOS background time, going to the background saves each as it stands, and
when that time runs out each is saved and stopped (owner, 2026-11-10,
AGT-33.2). A running Draw generation, in any drawing, and a Translate image
being translated count with them too, and when that time runs out each stops
as its Stop leaves it: a Draw picture that has arrived is kept and the card
offers Retry; a Translate image keeps the translation it had. Scribe, OCR's
Vision reading and Lookup's AI answers, short and cheap to retry, don't
count. The notification names both: "Buddy is still
working" / “Buddy 仍在工作”, "Finishing %d replies or pictures. Tap to return to
Buddy." (one: "Finishing 1 reply or picture. …") / “正在完成 %d 个回复或图片。
点击返回 Buddy。”, in the channel "Finishing replies and pictures" /
“正在完成回复和图片” (owner, 2026-11-30, DRAW-48 A), which Android's page
for it describes as "Lets Buddy finish replies and pictures while it is in
the background." / “Buddy 在后台时继续完成正在生成的回复和图片。” (owner,
2026-12-01, BD-DRAW-48 B).
Model downloads belong to the app coordinator
rather than their initiating page. Call retains its existing pause-on-hide
behaviour: leaving the Call tab or a pushed Call page pauses the call, and
showing Call again resumes it. A call that hiding Buddy paused stays paused
until a tap, on the tab and on a Call page opened again alike, and so does one
that leaving its page had paused when Buddy is hidden before the page opens
again: the call itself sees and keeps the hide, not the screen, so the
microphone never opens by itself after a hide (owner, 2026-11-08, CALL-32.2;
CALL-32.3). On Android and iOS a live call that isn't paused keeps the screen
on (`ScreenAwake`: the window's `FLAG_KEEP_SCREEN_ON`, the idle timer off), so
the phone's auto-lock doesn't pause a hands-free call mid-conversation; the
screen may sleep again as soon as the call pauses or ends or Call is left,
and a computer's screen is unchanged (owner, 2026-11-30, CALL-57 A). A
Language change in Options on such a call starts its new session
paused too, and the tap starts it with its greeting; until then its empty page
shows the hint an idle new call shows, "Tap the circle to start the call 👋",
where the conversation will be (owner, 2026-11-12, IMP-13 A). Pausing runs
End's save, and the title once three learner turns
make one due; the paused call then counts as running work no more until it
resumes, so Back up and Restore are available and quitting doesn't ask about it
(owner, 2026-11-08, REG-215). A save of a call that fails (its snapshot, a
turn's recording or its ref, a pronunciation result) raises one notice per
call, as Chat's failed save does: the call goes on and later saves keep
trying. On a full disk (SQLite's "database or disk is full", or a write
Buddy tags as into its own storage, `StorageWriteFailure`, finding no room)
it reads **Not enough storage space. Free some space and try again.** /
**存储空间不足。请释放空间后重试。**, else **Something went wrong.**; Chat's
notice for a reply it couldn't save, and the reply's red line, read the
same, as does every save the error describer words; a file of the user's
that can't be read keeps the general message (owner, 2026-11-30, CALL-58
B). Speech input is
deliberately different: hiding, covering or disposing its screen ends that
listening session, and stale session controls cannot stop or change a
replacement session.

A tool's Read (`TranslateReadAloud`: Translate, OCR, Scribe and Lookup's AI
answer) stops whenever its tool is hidden, as dictation ends: Back, a tab
switch or a page over the tool, so its Stop is never out of view while
something reads (owner, 2026-11-08, XC-41.9). A menu or dialog over the tool
leaves it reading; Chat's Read keeps its own app-wide owner.
Call's Read and Hear again also stop whenever Call is hidden; Replay pauses
and resumes on its next tap, and pronunciation word recordings stop. Menus
and dialogs leave these playbacks running (owner, 2026-11-17, CALL-45.4 A).

### Messages

Every pop-up message uses one centred toast below the app bar, never a SnackBar.
It is centred on the page under that bar: beside the side rail the page starts
right of the rail, so the toast sits over the page only, centred on it (at
640×360 the whole 520 px card, x 98.5-618.5 on the page's 77-640), narrower
only where the page is narrower than the card and its 16 px margins, and never
covers the rail's buttons (owner, 2026-11-11, APP-20, recommended option;
531 px there under the old 560 px cap). With the keyboard up a page whose
toolbar folds keeps that centre (APP-20, eleventh review).
Only one toast is on screen at a time, app-wide, whichever overlay raised it: a
new toast, even the same message again (Read tapped twice quickly), removes the
current one at once and appears fresh with its own eight seconds; toasts never
stack or queue. Replacing a toast leaves the notification centre unchanged; a
replaced Undo toast counts as closed without Undo, so its removal commits then
(owner, 2026-11-06, REG-195). Saving a skill under the name of one whose
removal waits on its Undo (in the skill editor or by a Workshop Apply) closes
that skill's Undo toast the same way, so its removal commits then and Undo
can't bring back a second skill of that name (AGT-31.6).
The toast stays at the top when the keyboard or bottom navigation changes. Every
toast is one quiet card: `surfaceContainerLow` in light, `surfaceContainerHigh` in
dark, framework elevation 3, an `outlineVariant` hairline, 16 px corners
(`AppRadius.md`), at most 520 px wide, with the level in a 28 px badge (info,
warning, error; `NoticeBadge`, as in the centre) centred on the whole message.
Rejected actions and limits may be warnings without being saved. Errors and
persistent warnings are saved in the notification centre; their toasts show
only the message and Dismiss (✕), with no View, Download or other remedy
button, Draw's lost-picture refusal's too (owner, 2026-11-27,
REREF-TOAST B): tapping or clicking one opens Settings › Notifications and
dismisses it; on a computer it shows the hand cursor, and a screen reader
hears the tap's hint “Open notifications” / “打开通知”. A passing toast has no
remedy button either, only ✕, or Undo and ✕ after a removal (in code only
Undo's own call, `NotificationService.flashUndo`, puts a button on one;
`flash` and `Report.info` take none, owner, 2026-11-29, XC723-320 C): a
locked MCP server's says where its key goes, “GitHub needs a key before it
can be turned on. Add it in Settings → MCP servers.” /
“GitHub 需要密钥才能开启。请在“设置 → MCP 服务器”中添加。”, its path kept
whole, with no Add key (owner, 2026-11-28, XC-72.3 A). A passing toast's
tap does
nothing, nor does a tap on an Undo toast's body (both keep the arrow);
a toast's text isn't selectable, on a computer either (the centre's is).
Swiping a toast up with a finger or pen dismisses it on a phone or tablet, an
Undo toast too, whose removal then commits as when its ✕ is tapped (owner,
2026-11-14, UNC-266 A); let go short of 24 px and 200 px/s, it glides back
from where the finger left it over 180 ms, fast at first, fading back in, and
a finger coming down again catches it there (owner, 2026-11-14, REG-254.3 A).
A toast slides down a quarter of its height and fades in over 240 ms, and
fades out as it leaves; with iOS's Reduce Motion or Android's Remove
animations on it is whole in its place on its first visible frame, goes at
once on ✕ or after its eight seconds and is home at once after a short swipe,
while a swipe still follows the finger and fades as it rises (owner,
2026-11-14, XC-55.4 A). A
long notice can be shorter in its toast: where its whole message would take
more than two lines there and the notice has a short text (`summary`), the
toast shows the short text, and the centre keeps the whole message (owner,
2026-11-13, TOAST-2 A). A notice's text is concise and clear: it says what
happened and what to do, leaves out what the user doesn't need or wouldn't
understand, and is never vague; a short text says what its message says.
Fitting two lines is a means to that, not a requirement (owner, 2026-11-14,
owner requests item 2), so a short text is kept only where the whole message
holds a long detail the toast can do without (an address, a file name, a model
and its parameter, the page to choose a cloud model or another font on):
`endpointCredentialsRefused`, `endpointRedirectRefused`, read-aloud's
`speechRemedyDownloadModel`, `voiceReadAloudEnglishOnly`,
`modelLearnedOverride`, web search's two redirects and two disabled keys,
`chatSummaryDocumentTooLarge`,
`aboutDeleteAllPartial` and the font resets, `fontResetChinese` and
`fontResetEnglish` (“AR PL UKai CN can't show English; Buddy uses the system
font.” / “Noto Serif 无法显示中文，已改用系统字体。”, whose messages end “To pick
another, open Settings → General.” / “如需另选，请前往“设置 → 通用”。”; owner,
2026-11-15, REG-263.22 B); every other saved notice's toast shows its whole
message, the missing attachment's `chatSummaryAttachmentMissing` included: it
names the file and says the chat is unchanged (owner, 2026-11-15, REG-263.34
B). In a 320 px window at OS text ×1 (at larger text more) a short text
takes at most two lines, but in English Kokoro's, a learned override's, web
search's redirects and refused username or password after the engine's name
and the font resets take three, as `fontResetChinese`'s does with a family
name of 16 characters or more such as Noto Sans Devanagari. Of the saved
notices without one, 47 take three lines or more
there in English and 29 in Chinese (the fit test in
`test/toast_tap_swipe_undo_test.dart` names each, with the causes it puts in
the wrappers, and lays each out as the toast draws it, its Settings paths
kept whole where they fit (REG-263.22 B), on the card's whole row when one
can't fit beside ✕, which then takes a row of its own (XC-58 line 3 A), so a
whole “设置 → 服务商与模型” on the next line can take a line more than the
plain sentence did;
`mcpSettingsSaveFailed` and `mcpSettingsDeleteFailed` take two
lines in English and one in Chinese, at 320 px and at 390 px; owner, 2026-11-15,
UNC-311 A); three lines are accepted (XC-55.2 B), and these take four or
more: in English `chatToolRoundLimit`, `chatSummaryAttachmentMissing`,
`voiceAutoDetectUnsupported`, `speechRemedyVoiceInputDownloadModel`,
`voiceMicPermissionDenied`, `incomingFileOpenFailed`, `callErrorEmptyReply`,
`drawRetryReferenceUnsupported`, `drawTitleModelWarning` and
`providerBaseUrlWebPage` (four; the owner's words for a web page answering,
2026-11-30, LLM-58.2 A), `errorQuota`, `errorForbidden` (a 403's, owner,
2026-11-30, LLM-58.3 A), `drawAccessDenied` (Chat's and the tools' too,
LLM-55 A), `voiceInputError`, `modelDownloadFailed`,
`speechRemedyUnsupportedOs`, `speechRemedyVoiceInputUnsupportedOs`,
`endpointInsecureRefused` and `searchEngineNotice(insecure)` (five; the last
two name the local network, owner, 2026-11-29, LAN-HTTP C),
`chatErrorContextTooLong` (six) and Linux's key-store notices, which
name Settings → MCP servers too (owner, 2026-11-15, REG-263-15 A) and
Settings → Network, for the proxy's password (owner, 2026-11-28, DATA-64.1 A),
and Weather's Air quality card, for the WAQI token (owner, 2026-12-01,
WEATHER-TOKEN.1 A) (`keyStoreReenterKey` seven, its four paths whole on the
card's row, `keyStoreKeyringLocked` six and `keyStoreHardwareChanged` ten); in Chinese `errorAuthMissing`, `errorAuth`,
`providerBaseUrlInvalid`, `speechRemedyAddCloudKey`,
`speechRemedyVoiceInputAddCloudKey`, `voiceInputError`,
`modelDownloadFailed`, `speechRemedyVoiceInputDownloadModel`,
`speechRemedyUnsupportedOs`, `speechRemedyVoiceInputUnsupportedOs`,
`endpointInsecureRefused` and `searchEngineNotice(insecure)` (four),
`keyStoreKeyringLocked` and `errorForbidden` (five), `keyStoreReenterKey`
(eight) and `keyStoreHardwareChanged` (ten). Transient messages
expire after eight seconds globally, with or without an action. Undo uses the
same eight-second window; no history exception remains (REG-120, owner fifth
review, 2026-11-01). Actions run before dismissal; all toasts have a localized
Dismiss action and a live region, whose label is the message. A saved
notice's starts with the title its row in the centre reads first (Error,
Warning, Info, or Voice input for a missing voice-input model; 错误, 警告,
信息, 语音输入; `noticeTitle`), and a passing error's or warning's with its level
(XC-55 line 3). A toast keeps the place it took when it
appeared: opening a page with a taller header over it (for example the Workshop
or an agent editor from Agents) does not move it, so it may cover the bottom of
that header until the user dismisses it or it expires. Why: like a phone
notification, the message belongs to the moment it was raised, not to the page;
Dismiss is always one tap away (owner, 2026-11-04, APP-16.2).
A toast is as tall as the window's safe area below its place allows (status
bar, gesture bar and an on-screen keyboard left out); a longer message
scrolls inside it so Dismiss and Undo always show, and where that
room can't hold one line and them (a phone on its side with the
keyboard up) the toast rises over the bar and Dismiss moves to a row of its
own, with Undo (APP-19.5). In that layout the message still keeps one whole line, so the
toast rises as far as the room allows to show it (568×320, OS text ×2, a
160 dp keyboard: the first line whole above ✕); where no
layout holds a line, it rises to the top as before (owner, 2026-11-11,
APP-21.3, recommended option).

Saved notices keep the exact language in which they were raised, as a historical
diagnostic record. Switching the app language does not translate or migrate old
notices; the notification centre may therefore contain mixed-language entries.
New notices use the language active when raised.

The notification centre (Settings › Notifications) lists the saved notices in
one card, under a section header that counts them, “Recent
alerts (7)” / “最近的提醒（7）”, with **Clear all** (全部清除, a trash glyph,
accent text) at the header's end, not in the app bar. Each notice opens with
a borderless top row, every item centred on one line: the level's 28 px badge
(`NoticeBadge`, the toast's: an 18 px icon on a tint of the level's colour; a
light warning's icon in ink, as orange alone reads 1.89:1 on the card), 10 px,
the title (Error, Warning, Info, or Voice input for the missing-model
warning), 8 px, the relative time, then Copy and Clear (✕; its tooltip and
spoken name “Clear” / “清除”), each a 48 px
target. Where the title and time don't fit beside Copy and Clear, the time
goes under the title and the badge and buttons centre on the two (320 px:
“Voice input 4m ago” at ×1, “语音输入 4分钟前” at OS text ×2; “警告 刚刚”
stays on one line). Under the row the full message (never the toast's short
text) starts at the badge's edge, selectable and whole, however long: the
page scrolls, not the message, so its phrase is never out of sight (the
centre's check, 2026-11-14). No notice has a remedy button:
the phrase of its message that names where to fix it is underlined accent
text (w600), and a tap on it opens that page — “Download a free on-device
model” / “下载免费的本地模型” the speech models in Providers & models,
“Settings → Voice & speech” / “设置 → 语音” Voice & speech, and likewise Web
access, Providers & models and General, in either language whatever the app
language. A notice with a destination underlines the phrase naming it, or its
whole message where none does; one without, the first such phrase; a plain
diagnostic error has none. Tab reaches the phrase, which then shows a 2 px
accent ring, and Enter or Space opens its page; a screen reader reads it as
a link, “Settings → Web access, opens Web access” / “设置 → 联网访问，打开
“联网访问””, and reads each notice as one unit: its title and time, its
message with the link, then Copy and Clear. A double-tap on the link opens
its page. The underlined phrase, whatever it names, is kept whole on one
line where it fits, as a Settings path is (below): where it would
otherwise wrap it moves whole to the next line, “No voice-input model
installed.” / “Download a free on-device model to start.” at a phone's
width, so its screen-reader stop holds the whole phrase, for a double-tap
and for exploring by touch; only a phrase longer than a line, at a very
large text size, still wraps (owner, 2026-11-29, REMEDY-ONE-LINE B). A
phrase that is part of a longer path, “设置 → 通用” of “设置 → 通用 →
模型下载”, goes whole with that path, and only the phrase is underlined and
linked, at every width (found 2026-12-01: at 320 px the whole path was). The
link's box for a screen reader is the phrase's line, its widest line where
the phrase still wraps, so a reader that activates it by a touch at the
box's centre lands on the phrase: `LinkedText` gives the reader its stops
itself (the words before, the link, the words after), as the paragraph's
own box for a phrase over two lines, “Download a free / on-device model” at
a phone's width, was centred on plain words, and with TalkBack the phrase
opened nothing (device check 466, 2026-11-28). Touched while exploring, the
other line of a phrase that still wraps isn't the link; Call's error line
links the same way. The underline is drawn at one
height under the whole phrase, arrow included: a decoration took each font's
own underline position, and the → (which Roboto lacks) came from Noto Sans
CJK SC, 0.7 px lower at 14 px, so the line stepped down under it;
`LinkedText` strokes each line of the phrase once at one offset below that
line's baseline (owner, 2026-11-13, NOTIF-2 A, with their change 2): Roboto's
underline offset, or, in a phrase with Chinese or Japanese in it, a line
whose top is 0.18 em below the baseline, under the ideographs' lowest strokes
(0.146 em) so it never runs into 置, 型 or 设 (the centre's check,
2026-11-14). Every Settings path in a notice (“Settings → Web access”, “设置 →
通用”, a deeper “Settings → General → Font” too), the underlined one and the
others, in the centre and in its pop-up (its whole text or its short one),
is kept whole where it fits a line (`fitSettingsPaths`,
lib/ui/widgets/settings_paths.dart), drawn as the first of these that keeps
it on one line: joined (a no-break space for each space, a word joiner,
U+2060, between its characters, as the history line's dot is joined) with the
quote or bracket that opens it and the closing quotes and punctuation after
it, so no line ends after its arrow, between two Chinese letters or with “,
and none starts with ” or 。 beside it, a zero-width space outside them
letting the line break there; for a Chinese path a line can hold alone but
not with its quotes, joined alone; else, where a path is wider than the line
(at OS text ×2; in a pop-up, ✕ moves to a row of its own under the message
where a path can't fit a line beside it, so at ×1 every path is whole, XC-58
line 3 A), as written,
breaking at its spaces, never inside a word
(an English path that doesn't fit with its stop breaks at a space rather than
leave a lone “.”); where moving a path down would leave one English word
alone on the line above (“or” between two paths), that word goes down with
it where that line holds both; where it can't, the words of its clause
(from the last stop, comma, colon or mark before it) go down together to a
line of their own, no-break spaces between them, where that line holds
them and leaves no word alone above it: at 320 px in English “GitHub needs
a key before it can be turned on.” / “Add it in” / “Settings → MCP
servers.”, still four lines; else the word stays alone, the path whole
(owner, 2026-11-29, XC723-320 C; the two guards, 2026-11-30, XC723-CLAUSE A). A pop-up's text is laid out the same way
at its own width, and its plain sentence stays its text to a screen
reader. Only the first path a notice names is underlined, as before; the
underline covers it as drawn, a screen reader hears the text as written,
and text selected and copied from the centre carries the invisible
joiners, a joined underlined phrase's too (Copy copies the message as
written) (owner, 2026-11-15, REG-263.22
B, and their answer the same day: “every Settings path in every notice, pop-ups
included, with the same large-text fallback”). A screen's own sentences that
name a path keep it whole the same way (`SettingsPathText`): Call's Voice tab
(“…in Settings → Voice & speech.”), the voice list with no imported voices,
the empty Skills sheet, Chat with no provider and Draw with no model, so a
sentence reads the same on the page as in a pop-up; a screen reader and a
finder read it as written (owner, 2026-11-16, UNC-341 A). An import
preview's line naming an agent's missing model keeps the model's name whole
the same way, so “gpt-image-2” never breaks at its hyphen; a name wider than
the line wraps between its parts, as before. With nothing
saved the card shows a 40 px success badge, “No notifications” and “Errors
and warnings will stay here until you clear them.” / “出现的错误和警告会保存
在这里，直到你清除。”, and the Settings row that opens it, second in Settings
under General so its count is on screen on every phone (owner, 2026-11-15,
REG-263.21 B), reads “Review recent
errors and warnings” / “查看近期的错误和警告”: every saved notice is an error
or a warning, from anywhere in the app (owner, 2026-11-14, UNC-267 B). While
any notice is saved, that row shows their count in accent text (`labelLarge`,
`appAccentText`) 4 px before its chevron, “3 alerts” / “3 条提醒”, read with
the row, and the Settings button of the bottom bar and the side rail carries
the app's 8 px red dot (the Workshop's Changes dot, Material's
`Badge(smallSize: 8)`, AGT-38.10) on its icon's top end corner, on every tab;
a screen reader hears it as “Settings, 3 alerts” / “设置，3 条提醒”. Both go
when the list is empty: a notice in its Undo window is out of the list, so
neither counts it. With no read state the dot stays, through restarts, until
every notice is cleared, and it is red for a warning too. The Navigation
editor's bar preview draws no dot (owner, 2026-11-14, SET-37 B).

XC-22 (owner fifth review, 2026-11-01): every user removal from a durable list
offers this shared Undo: saved words; Translate text/image cards; Scribe notes;
agents and skills; MCP servers; providers, model rows and tags; web-search API keys; saved
Weather cities/country cards, recent cities and their pins; currency pins;
model picker pins;
notifications (including Clear all); Workshop sessions and pins; installed
speech/OCR packages, partial downloads and unused speech and OCR packages. A Translate
card or Scribe note removed while it runs comes back from Undo as its Stop
leaves it: Translate's words so far under Stopped; a Format or Rewrite with
its result so far, marked Stopped; a run with nothing of its own yet (a
summary shows only once whole) puts back the result it had, as it was, so an
earlier finished result is never marked Stopped (owner, 2026-11-18, XC-68.3 A;
Chat's Undo: CHAT-44.2 A). Detach the
item and cancel its owned work immediately. Keep its stored row, credentials,
links and media until the toast closes without Undo; intervening saves retain
pending rows in their original order. Undo restores data/order, never resumes
cancelled work. The removal always happens (owner, 2026-11-08, REG-213): the
toast closes after its eight seconds whether or not Buddy is visible (it
reports closed as its fade-out starts, which needs no frame), a phone sending
Buddy to the background (Home, another app, the lock screen) closes every open
Undo window at once (`NotificationService.closeUndoWindows`), so Undo is gone
on return, and quitting on desktop stores open removals before it quits. Only
an exit Buddy can't see coming (a crash, a force quit) abandons the deletion,
so the stored item returns on restart. Serialized removal commits recheck the owner
before starting queued destructive work; disposed scopes cannot start writes.
Each removal owns an attempt-specific ticket, taken when the item is removed
(`PendingListRemovals.detach` returns it): re-adding cancels that attempt, and
its toast's Undo and commit act on that ticket only, so they cannot undo or
commit a subsequent removal of the same item (XC-35). Queued list commits
recheck that ticket inside the queue, and only retire the same attempt after
saving. A replacement pending row remains in
intervening saves even while the old attempt is persisting. Looking up a removed
Weather recent city re-adds it unpinned; neither its old removal toast nor a
restart restores the retired pin (REG-164 / REG-168).
Provider/model/tag removals survive a live controller rebuild. Storage failure
restores the complete item (including provider models and search-key slots).
Saved words keeps its loaded deck/list during removal settlement: the current
word stays selected when retained, or its neighbour replaces it; settlement
does not reset the page or scroll offset. Deck pages are keyed by word with a
`findChildIndexCallback`, so a removal or Undo before the current card moves
the later cards with their loaded content instead of reloading them (TOOLS-32).
Delete all data retains its separate confirmation
and wipe barrier. Unsaved attachments/editor drafts (including a model dialog's
speaker removals, which its Save commits and its Cancel undoes), automatic
retention caps, and navigation moves between the bar and Tools are not
saved-item deletions.
The wipe barrier shows a square 32 px spinner with one localized activity line beneath it, “Deleting all data…” / “正在删除所有数据…”; the indicator uses the same semantic label. No cancel action is offered. Why: a large wipe needs an accessible activity name but cannot safely be interrupted.
The wipe is a registered, non-cancellable data operation until scope replacement:
orderly quit is refused, OS-opened backups/agents/skills stay queued, and toast
actions are hidden. Queued opens remain process-owned until an importer takes
them, so an import or wipe reload cannot discard a waiting file.
On Android and iOS, cache cleanup preserves the native `incoming` inbox: these
externally opened files belong to the next importer, not the erased profile.
This includes native copies still streaming or awaiting delivery to Dart.
Speech reconciliation also refreshes the shared provider/model snapshot when
it registers an installed model, so a picker loaded before a Replace-restore
repair cannot hide that recognizer from Dictation or Live STT.

Buddy share files (owner, 2026-11-21): an agent, a skill and an MCP server
are all shared as `.bs`, the same JSON document as before, whose first key,
`format` (`buddy.agent/…`, `buddy.skill/…`, `buddy.mcpServer/…`), says what
it holds; Buddy owns the type on every platform (`io.github.asingingbird.buddy.share`,
`application/x-buddy-share`). Import on any of the three library pages, a
dropped file and Open with read that key and send the file to the import it
belongs to. A skill's Share asks first: Buddy file (`.bs`, everything, its
avatar too) or Markdown (`.md`, for other apps, no avatar). A `.bs` that
holds none of the three is refused: “This file isn't a Buddy agent, skill or
MCP server.” / “此文件不是 Buddy 智能体、技能或 MCP 服务器。”. Buddy was never
released with another name for these files, so the earlier `.buddyagent`,
`.buddyskill` and `.buddymcp` are read and registered nowhere (owner,
2026-11-21).

DATA-40 (owner, 2026-11-07): every platform opens the same kinds in Buddy:
`.bbk`, `.bs`, `.json`, and Markdown or text skills (`.md`, `.markdown`,
`.txt`), which get Agents → Import's checks; a `.bs` holding a shared MCP
server opens Settings › MCP servers' setup page filled in, as its Import
does (owner, 2026-11-18, IMP-27 A; 2026-11-21). A `.json`
goes to Import's preview whatever it holds, as from Import's own picker, so
anything but a Buddy agent or skill gets “This file isn't a Buddy agent or
skill.” / “此文件不是 Buddy 智能体或技能。” (owner, 2026-11-08, DATA-42.3). A file
named otherwise that starts like a backup (`BDY`, any container version) opens
Restore: Android's runner checks those bytes as it copies the file, and a
computer reads them in place (owner, 2026-11-08, PLAT-21.2), so a backup a
browser or chat app saved without `.bbk`, which the Linux MIME rule still
types as a Buddy backup, opens; iOS offers Buddy only for the named types.
Android offers Buddy for JSON (`application/json`) and Markdown
(`text/markdown`, `text/x-markdown`) in Open with and Share, and for
`text/plain` in Open with only: apps share links and text snippets as
`text/plain`, so Buddy would join every text share sheet and receive shares
with no file. A `.txt` shared with a generic type still reaches the name check.
iOS lists Markdown (`net.daringfireball.markdown`, imported, as Apple declares
it only from iOS 27), `public.plain-text` and `public.json` as Alternate-rank
document types, since Buddy doesn't own them. Computers list Buddy as an extra
choice in Open with, never as the default app (owner, 2026-11-10, PLAT-22.3):
macOS declares the same three as one Alternate-rank document type, importing
Markdown as iOS does, and Windows adds Buddy's ProgIDs to the `OpenWithProgids`
of `.md`, `.markdown`, `.txt` and `.json` without touching their default.
Windows ships as a Microsoft Store package only, for now (owner, 2026-11-27,
PLAT-33.1 B), which runs no install script, so its manifest
(`windows/packaging/msix/AppxManifest.xml`) declares the same: `.bbk` and `.bs`
as Buddy's own, and the four in Open with, where a packaged app can't make
itself the default; `windows/register_file_types.ps1` is for a direct
installer, once there is one.
Linux lists only Buddy's own two kinds (`.bbk` and `.bs`): a launcher's
MimeType has no
Alternate rank, and GNOME opens a file with an app that lists its exact type
before the default app of the parent type, so `text/markdown` or
`application/json` would make Buddy the app that opens every Markdown or JSON
file no other app claims, as on a stock Ubuntu 24.04. There a Markdown, text
or JSON skill or agent opens through Agents → Import or the file manager's
Open With → Other Application. A phone's copy of a Markdown or text skill keeps
its file name, in a folder of its own that goes with the copy, because a skill
without a front-matter name is named after its file; a name that can't name a
file (a path separator, a control character, over 255 bytes, nothing before
the last dot) gets a generated one. A name taken from the file is cut to the
skill name's 64-character limit at a whole character, with line breaks, tabs,
other control characters and the marks that change text direction as spaces
(REG-303 line 2; AGT-51.1 A) and spaces trimmed
from both ends, so a long file name doesn't block Import; a front-matter name
is checked as written (owner, 2026-11-08, AGT-31.2; 64 rather than 60, owner,
2026-11-15). A skill's description allows 65,536
characters, counted once folded to one line (owner, 2026-11-15): the editor's
field stops there, and a longer one in a file, a paste or a Workshop proposal is
refused with the length message. An agent's description is folded as a skill's
is: wherever an agent is saved (a Workshop proposal, an import, a restore, the
editor), its line breaks and runs of whitespace become one space, and its 160
characters are counted once folded (owner, 2026-11-28, AGT-57.1 A).
A phone's copy of a backup handed over as `.bbk`, or picked in Android's Back
up & restore, keeps the user's file name the same way, so Restore shows it
(DATA-43.9, DATA-46.7). Android hands a launch's file over once: when Recents
reopens a task that Open with or Share started, that file isn't opened again
(REG-237.6), and when Android recreates an activity it ended in the
background, the file is handed over again only if Dart hadn't taken it yet:
its copy still running or waiting (REG-247.24), waiting in Dart's queue
behind a file Buddy shows (PLAT-25.1), or its Import confirmation or Restore
page still open, unanswered. Dart tells Android it has a file only when that
confirmation or page ends (imported, cancelled or closed; a Restore page also
as soon as its restore is written, before **Done**, or as soon as **Change
file…** has read another backup in), never when it opens, so
reopening Buddy shows the same confirmation again with the same file, and a
file the user answered is never brought back; Android ending Buddy in the
moment an import is being written shows its confirmation once more (owner,
2026-11-29, SHARE-KILLED B; owner, 2026-11-30, SHARED-BACKUP-CHANGE A).
This holds for every kind Open with and Share hand over: an agent, a skill, an MCP server file (its add page, or the
question before it, is its confirmation) and a backup. Every file Open with
or Share brought while Buddy ran that Dart hadn't taken is handed over again
the same way; one Buddy can no longer read then is told as an incoming file it
couldn't open (REG-249.13).
What the activity saves for this stays far under Android's limit on saved
state: a handoff whose URI is over 8,192 characters is told at once as a file
Buddy couldn't open, and owed files past the 63rd, or any that would take the
saved URIs past 65,536 characters, are told together after the re-creation as
one file Buddy couldn't open rather than dropped (REG-250.2). A new Open with or
Share while Buddy runs arrives as usual. An agent or skill copy stops one byte
past the 20 MB import limit, which Import then refuses, so
a stream that never ends can't fill the storage; a backup is copied whole. Open
with's and Share's copies run one at a time; each picked file (a backup, a Chat
document, an agent or skill to import) is copied on a thread of its own into
`cache/incoming/picked`, so a stalled handoff holds no pick back
(REG-247.25). Each start of the activity first empties `cache/incoming` of
earlier handoff copies, before this launch's copy is made (DATA-43.4); the
picked folder is left alone there. Each picker deletes its copy once it has
read it (Restore when its page closes or another file replaces it), the
process's first activity empties the folder of earlier processes' copies (a
pick waits for that), and Delete all data empties it too (REG-249.5).
The share sheets Buddy opens
leave Buddy out of their list, since Android never answers a share Buddy
sends to itself (DATA-43.3). A file
opened in Buddy that it doesn't take (any other kind, by name and first bytes)
leaves the queue with an
unsaved warning naming its extension, lowercased with its dot, and every
kind Buddy opens, MCP servers included (owner, 2026-11-28, DATA-64.2 A):
“Buddy can't open .pdf files. It opens Buddy agents, skills, MCP servers and
backups.” /
“Buddy 无法打开 .pdf 文件，只能打开 Buddy 智能体、技能、MCP 服务器和备份。”. A name without
one (no dot, a leading or trailing dot, or a space after the dot), or whose
extension isn't 1–10 letters or digits (the sender chooses the name), says
“this file” / “此文件” instead. A file Android or iOS can't read (a provider error,
permission lost mid-share, a failed copy) shows the unsaved warning “Couldn't
open that file. Check that it still exists and that Buddy can read it.”,
the message desktop saves for a file it can't open.

Every save dialog on a computer (a picture saved, a reply or code saved to a
file, a conversation, agent, skill or MCP server shared, a backup) opens in
the folder the last one saved to, kept across launches; backing out keeps
it, and a folder gone since opens where the system would (owner,
2026-11-22; `chooseSaveLocation`), as does one that doesn't answer within
a second (a network share that is gone), looked at off the UI thread so
Buddy never stops drawing for it (`rememberedFolder`). It is a path on
this device, so no backup carries it and a restore never brings one in.
Phones and tablets share or save to the photo library instead, with no
folder to choose.
Every open dialog on a computer keeps its own folder the same way (owner,
2026-11-25; `chooseOpenFiles`): a picture or file attached in Chat or the
Workshop, a picture for OCR, Translate or a Draw reference, an agent,
skill, skill text or MCP server imported, and a backup chosen to restore
or merge open in the folder the last pick came from, kept across
launches. Backing out keeps it, a folder gone since (or not answering)
opens where the system would, and the first open dialog opens where the
system would, not in the save folder: opening and saving each remember
their own. Like the save folder, it is a path on this device that no
backup carries. The
iPhone and iPad's Files picker takes no starting folder and hands over
copies in Buddy's temporary folder, so nothing is kept there; Android's
document picker and both phones' photo libraries choose where they open.
A name offered the same for every save of its kind carries the save's date
and time to the second before its extension (`stampedFileName`): Translate's
pictures from the card and the viewer ("buddy_translate_20261124-153012.png",
the original "…_original.jpg"), OCR's text ("buddy_ocr_….txt") and any
full-screen viewer's picture ("buddy_ocr_…", "buddy_image_…"), Scribe's
note ("scribe-note_….md"), a reply's code block ("code_….py"), a tool
call's Output and Input ("code_….md", "code_….json") and a backup
("buddy_….bbk"; owner, 2026-11-25, XC-70.6 A). Two saves into one folder never share a name, so
none replaces another without a question (Linux's dialog asks none), and they
sort by time; Draw's pictures keep their file ids (owner, 2026-11-24, TR-41
line 11 B).

REG-156 (owner sixth review, 2026-11-04): each removal caller supplies localized
success and delayed-failure copy matching its action. Keep “Item deleted” for
deletions; use “Removed” for removals, “Unpinned” for pins, and “Partial download
discarded” for resumable downloads. Notification clearing names the actual count
with ICU pluralization. Confirmation bodies explain the eight-second Undo window
before any permanent loss. Commit failures restore the row and report the specific
failed action, with technical details only in the log. A provider, model or tag
whose list reload fails after the delete was written is removed, not a failed
commit, so that is only logged; one whose reload after Undo fails says “Could not
load models. Please try again.” and shows at the next reload, which also comes
when the lists are next shown, as when Providers & models is reopened
(REG-237.9; SET-33 line 15). Why:
sharing recovery must not change the action's verb, claim one item for a batch, or
imply immediate loss.
The labels follow the toast: a model row's trash in Providers & models and Cloud
speech is **Remove model** (移除模型) and Weather's country-card
trash **Remove card** (移除卡片), both toasting “Removed”; deleting a downloaded
model's files stays **Delete model** with “Item deleted” (owner, 2026-11-06,
REG-196.18).
A tag's × in Edit tags deletes the tag from every model after its
“Delete Work?” dialog, so it is named **Delete Work** (删除 Work,
`deleteNamed`, spaced like the dialog's title); the × that only take an item
out of a list (speakers, cities, images) keep **Remove** (owner, 2026-11-11,
REG-247.35, recommended option). In Chinese a space parts the verb from the
name in every such button name, Chinese or Latin: 删除 {name}, 移除 {name},
and History's 打开 {title}, 重命名 {title} and 删除 {title} (删除 Spanish verbs,
删除 周末去杭州), as in the three confirmation titles (owner, 2026-11-12,
UNC-225, recommended option). The on-device model buttons' spoken names
follow it too: 下载 {name}, 查看 {name} 详情, 删除 {name}, 继续下载 {name},
放弃 {name} 的部分下载, 暂停下载 {name}, 停止下载 {name} and 重新下载 {name}
(删除 PP-OCRv6, 查看 Kokoro 详情; owner, 2026-11-18, XC-68.5 A). A partial
download's Discard is 放弃 in its spoken name too, the words of its dialog's
title without the ？, as its tooltip, dialog and pop-up say (owner,
2026-11-28, XC-72.12 A). Settings › Navigation bar's spoken Add and Remove
names space the tool's name too: 将 {tool} 添加到导航栏 and 从导航栏移除
{tool} (将 OCR 添加到导航栏; owner, 2026-11-28, XC-72.11 note).

Undo toasts use the same rounded rectangle and radius: the tonal Undo button
(a rounded rectangle at the controls radius, not a pill, so the pill padding
rule of §2 doesn't apply to it) and ✕ sit on the right where the message fits
on one line beside them, and on a row of their own under it, with a 10 px
foot, where it wraps; the badge and, beside the message, the ✕ are centred on
the whole message at every text size (owner, 2026-11-13, TOAST-2 A, replacing
REG-244 C's first-line alignment). A notice without Undo puts its ✕ on that
row too, with the same foot, where a Settings path in its message can't fit a
line beside ✕ but fits the card's whole row (owner, 2026-11-16, XC-58 line 3
A). Undo and ✕ keep compact painted
shapes and at least 48 px hit/semantic targets. Missing voice-input models share
one saved warning across Chat, Draw, Translate and Call; its stable
Download destination is Providers & models → speech. Only that page starts the
transfer, and Call does not duplicate this remedy as an inline error.
Read-aloud of text the on-device voice cannot read (Kokoro reads English only)
raises one saved warning per language across Chat, Translate, OCR, Scribe,
Lookup and Call; its stable **Voice & speech** destination is where a cloud
read-aloud model is chosen. Every tap shows it again; the notification centre
keeps one copy. XC-36.13 (owner seventh review, 2026-11-06) gave both remedy
actions their destination's glyph; since NOTIF-2 A and TOAST-2 A (owner,
2026-11-13) neither surface has a remedy button: a toast carries no remedy
action (tapping a saved one opens the notification centre), and in the centre
the message's own phrase (“Download a free on-device model”, “Settings →
Voice & speech”) is the underlined link to that destination.
REG-195 (owner seventh review, 2026-11-06): Chat's auto-read repeats the warning
like a tap, once for each finished reply it reads. CALL-30 (owner seventh review,
2026-11-06): Call's Read and Hear again warn on every tap; a live call warns at
the first sentence its greeting, topic opener or spoken replies skip, once per
call. Call skips only the sentences Kokoro cannot read, so a mixed turn still
reads its English sentences.
XC-33 (owner seventh review, 2026-11-06): every other read-aloud failure in Chat,
Translate and OCR is worded by `speechRemedyMessage`, as Call's already was: a
missing cloud API key, an unsupported device and a missing voice each name their
own fix. Call's start check raised the English-only warning above instead of an
inline error; since CALL-52 line 2 A (owner, 2026-11-24) it pops up once in an
app run and the error line under the conversation says it too (below).
Read keeps the warning on every tap.
XC-41.4 (owner eighth review, 2026-11-08): voice input has its own sentences for
a missing cloud API key, a missing model and a too-old macOS, naming its cloud
model rather than a voice (“Voice input's cloud model has no API key. Add it in
Settings → Providers & models.”), since a cloud voice is a read-aloud
setting; the read-aloud sentences are unchanged.
XC-41.10 (owner, 2026-11-08): in Chinese the three read-aloud sentences call a
cloud voice 云端声音, as Kokoro's note and the voice picker do; voice input's
keep 云端语音.
REG-196.8 (owner seventh review, 2026-11-06): Call's Language tab follows the
read-aloud model. With Kokoro it offers English alone; with a cloud read-aloud
model (chosen, even before its API key is added) it offers
**Auto-detect** (自动检测) first, then English, 中文, Español, Français, Deutsch,
Italiano, Português, 日本語 and 한국어, each named in its own language, without
checking which ones the chosen models support: the learner finds out at start.
Auto-detect pins no recognition language (SenseVoice, Qwen3 or the cloud model
detects it; Deepgram gets its multilingual mode), opens with the greeting and
topics in the app language, then replies in the language of the learner's
latest turn. Deepgram's mode is `language=multi`: 55 languages on nova-3,
English and Spanish on nova-2; an older model without it (`base`,
`enhanced-general`) refuses the stream when it opens, and Call ends (owner,
2026-11-08, REG-210). Every other Auto does the same: Translate's Auto-detect
source sends Call's `auto`, and a mic whose Recognition language is Auto
(detect), with no language saved on its cloud model, asks the vendor to detect
it, so Deepgram gets `multi` rather than hearing English; Translate's Spanish,
French and German sources name their language as Call's do (owner, 2026-11-09,
CALL-32.6). That refusal of `multi` alone, in place of “Something went wrong.”,
reads “This speech model can't detect the language on its own. Pick a
language, or a newer model.” / “此语音模型无法自行识别语言。请选择一种语言，或换用较新的模型。”
as Call's error line, in Translate's toast and after dictation's “Voice input
error:”; any other failure, a refused fixed language included, keeps its line
(owner, 2026-11-09, REG-234.4). When the call's
language has no on-device voice and no cloud read-aloud model, the Voice tab
shows the English-only sentence and a **Voice & speech** button instead of the
voices.
Toast colour roles follow the visible page's canvas appearance, skipping retained
or covered pages; Call therefore uses dark toast roles even in a light app.
An inline Call error that names Options → Models (no reply model, an empty
reply at a tutor level; Free talk's names its top bar instead, REG-314.1 A)
underlines that phrase as the notification centre does, and it opens
the Options sheet on its Models tab, as the Options button does (owner,
2026-11-24); the error is measured as drawn, the semibold phrase kept whole on
a line where it fits, as in every notice and the error's copy in
Notifications (owner, 2026-11-29, CALL-ERR-PHRASE A). Every phrase,
“Download a free on-device model” too, moves whole, and its balanced lines are
never so narrow they split it (owner, 2026-11-29, REMEDY-ONE-LINE B), so at
320 px in English the third line is the short “to start.” (owner, 2026-11-30,
REMEDY-BALANCE A). Call's “No model is set to reply” is a notification only
the first time in an app run (`oncePerRun`, held by the notification sink,
which outlives Call), while the error line repeats it at every start (owner,
2026-11-24); raised again after a restart, it replaces the copy saved in the
last run, so the centre keeps one (owner, 2026-11-24, SET-47 line 3 A). A reply model chosen while the line shows (in Options, through
its link, or Chat's model that Call follows) takes the error away, and the
idle call waits for a tap as ever (CALL-52). Call's two other start
refusals follow the same rule (owner, 2026-11-24, CALL-52 line 2 A,
superseding XC-33 A's “no inline duplicate” for Call's start): no voice-input
model (“No voice-input model installed. Download a free on-device model to
start.”) and Kokoro in a call in another language (Kokoro's English-only
sentence) pop up once in an app run each (the latter once per language,
`onceKey`), and their whole sentence is the error line, in place of the
tap-to-start hint, whenever the call can't start, its “Download a free
on-device model” opening Providers & models at the speech models and its
“Settings → Voice & speech” opening Voice & speech, as the centre's links do.
The line keeps Call's red error icon where the toast is an amber warning.
An inline Call error takes its own height under the conversation, counted
when the body is fitted, but never so much that the strip falls under one
line or, with the circle beside it, under the circle's 48 px; the rest of a
long error scrolls in its row (owner, 2026-11-11, UNC-172: at 568×320 under a
24 px status bar the error shows whole at ×1 and the circle moves beside an
88 px strip; at OS text ×2 there, and in a 360×300 split, strip and circle
are 48 px);
large text must not push the phase circle or its controls off-screen. The
circle is 72 px across at every window and text size: a target past the 48 px
minimum whose accent icon reads 5.4:1 on its fill, as it did at 132 px (owner,
2026-11-08, CALL-31). The topics sit above it and the four controls keep their
captions while the transcript still has room for three lines of text.
Captioned, each control is as wide as its widest caption (Mute's or
Unmute's, so muting moves nothing), their squares evenly spaced with the
closest two captions 24 px apart, and the row centred on the circle; where
even spacing is wider than the window (412 px at OS text ×2) the captions
close from 24 px down to 8, the row still centred, and only where even that
has no room do they wrap (owner, 2026-11-11, CALL-39.2, recommended option).
Otherwise the topics join the transcript and the tips as one scrolling list,
and when that is not enough either, the controls drop their captions and sit
in one row of 48 px targets, their 24 px gaps closing to 8 px when 24 would
wrap them (owner, 2026-11-11, CALL-36 line 6): each keeps its name as its
tooltip and for screen readers, and Mute's tooltip and hint still say what it
does. When the transcript still has less than three lines, the 24 px under
the circle and the 32 px under the controls give way, down to none, before
anything else; the circle and the controls keep their size, so a 568×320
window under a status bar keeps a 44 px strip of the conversation, which
scrolls (owner, 2026-11-10, CALL-34). A strip too short for the latest turn's
last line and what follows it (Hear again, Report, the list's padding)
follows that line instead, at its top, so it shows the latest words; what
follows is a scroll down, and the strip stays there as the call goes on. When,
with the gaps gone, the strip would still be shorter than one line (Android's
bars in a split screen or a small phone on its side, or OS text ×2 in a
360×300 window), the circle moves to the conversation's right, 8 px from its
text and 24 px from the edge, and the conversation runs down to the controls,
which stay one row at the bottom with nothing under them: the strip grows to
79–88 px, or as far as the window allows (66 px in a 320×278 split), and
shows the latest line whole with its Hear again row under it. Where Report
doesn't fit beside Hear again it goes under it, and where one line is too
narrow Hear again's label wraps between its words at full size (“Hear” /
“again”, 再听 / 一次); a word wider than the pill on its own (“again” at OS
text ×2 in a 295×320 split) is drawn smaller (§7), so the label is whole in
every window (owner, 2026-11-11, CALL-36.6). Call's Replay and Read pills
share that label. At OS text ×2 in the narrower windows the taller row falls
below the strip, a scroll down; at 568×320 it stays whole in the strip. The
circle keeps its 72 px
there unless the strip is shorter, when it is drawn at the strip's height
(66 px in a 320×278 split); there is still no scrolling page (owner,
2026-11-11, CALL-36 line 6).


### What requests say about the app

No request to a model or a service names the app (owner, 2026-11-26: "also,
besides user info, we should not send model / api the app's name (buddy), if
model / api needs to know the sender, just refer as an app."): every client
that sets a User-Agent sends `neutralUserAgent` ("Mozilla/5.0 (compatible)",
`lib/core/user_agent.dart`), the page reader (web_fetch, Scribe, pictures),
MCP servers and the update check; the others (the model providers,
Open-Meteo and WAQI, currency rates, the dictionary and its recordings,
search, speech, image and the model mirrors) send dart:io's own,
`Dart/<version> (dart:io)`, which names no app either; and prompts say "the
app". The one exception is
Weather's city search on Photon (photon.komoot.io), which asks apps to identify
themselves and refuses some generic agents: it gets
"Buddy/1.0 (+https://asingingbird.github.io/buddy/)" (owner, 2026-11-26, Photon
agent B), and the privacy pages say so. Requests to Buddy's own website, to
Buddy's own model repository (`bcsoft/buddy-models` on ModelScope, where the
on-device speech and OCR models are downloaded from) and Apple's lookup by
bundle id
identify the app by their address only: Buddy's own services may name it
(owner, 2026-11-27: "and for buddy's app name not sent to model/api: the api
we host is ok, like checking for update, downloading a on-device model, the
buddy's website, etc."). An App
Store build's lookup also names the country of the device's App Store
storefront (`&country=jp`, StoreKit's `Storefront.current` read through the
runner's `buddy/app_store_storefront` channel when Check for updates is
tapped), so Apple answers for the store Buddy was downloaded from: the one
request that carries something about the user, to Apple alone, by the
owner's word (owner, 2026-11-27, SET-51.14 C, note: "check the app store
that this app is downloaded. such as if the app is downloaded from jp app
store, check update from jp app store"). With no storefront to read, it
asks without a country, which Apple answers for its US store. The privacy
pages and the settings guides say so.
An attachment is what the user explicitly provides, which that rule allows:
it goes as the user chose it, every detail in it included (owner,
2026-11-27, §5's attachments).

## 6. Interaction

- Preserve native Material press, focus, hover, keyboard, and accessibility
  behavior.
- AppSwitch has one keyboard stop: compact InkWell owns focus and the inner
  Switch is excluded. A row whose tap toggles its switch or checkbox (the
  Skills and MCP servers sheets' rows, Providers' capability rows) is one
  stop instead, as a `SwitchListTile`: the row takes focus and Space toggles,
  the control only takes a tap, and a screen reader hears the row once with
  the control's state (XC-56, UNC-347). REG-192 (owner seventh review,
  2026-11-06): focus marks are for keyboard use. A settings menu opened from
  the keyboard returns focus
  to its trigger after close or selection; a tap or click leaves no focus on the
  pill. Dictation's language menu hands focus back to what held it unless that
  was a text field, so a phone keyboard stays down after a pick (XC-38). Menus
  still dismiss a text keyboard on open. PanelDropdown paints a 2 px primary
  foreground outline while its outer FocusNode has focus in keyboard highlight
  mode, not after a pointer open until a key is used; layout, value colours and
  menu stay unchanged. Why: keyboard users must retain their place and see which
  generation setting is focused, while on a touch screen the ring reads as a
  selection or error.
- Convert, Weather, Lookup and Saved words put the shared unboxed
  `SourcesSection` last: a secondary-text Sources label (0.85×, w600), then
  naturally wrapped underlined accent provider links (0.9×). Deduplicate
  providers; known CC licences stay attached to their provider as an unbreakable
  unit. Separate items with a muted `·` centred between them, 8 px after the
  item before it and the 8 px item spacing before the next; it stays with the
  item before it, so a wrapped line never starts with it (owner, 2026-11-28,
  TOOLS-51.1 A). Show only required/useful attribution:
  Open-Meteo + CC BY, OSM contributors, WAQI project credit, dictionary CC BY-SA,
  actual visible rate/history providers and numbered AI citations. Links show
  the provider's short name (WAQI, Collins; a citation's site, such as
  example.org) with no tooltip; OSM keeps its © OpenStreetMap contributors
  credit. No terms,
  contribution, dataset/version/date rows or open icons. Source-footer links
  use WCAG 2.5.8's inline exception to the app's 48 px target rule: each
  keeps a ≥24 px target into the line gaps, 8 px item spacing and visible
  keyboard focus/link semantics, with normal line spacing. Other controls
  retain the 48 px rule, apart from the compact-target exceptions listed in
  §2. HTTPS links and heading ink meet 4.5:1 contrast on
  light/dark canvas. Preserve cached attribution. Currency reference dates stay
  beside results and history end dates near charts; hidden charts add no source.
  Sources does not show weather timestamps or invent unknown licences.
- Convert writes results, Copy figures, exchange-rate lines and history labels
  with the device region's decimal separator, as its amount fields read them;
  result digits and rounding are unchanged and results do not group digits
  (owner, 2026-11-17, TOOLS-41 A). The region decides even where the
  device's language writes another decimal separator, as the decimal keyboard
  types the region's: an English or Chinese phone set to Germany reads and
  writes 1,5 (CHK-23 step 1); a language written in its own digits (Persian
  in Iran) keeps its own separators. While a rate or its history loads, its
  screen-reader name is Loading… / 加载中…, not the stale figures (TOOLS-42.4 A).
- Convert history keeps every date centred on its own data point, drawn
  whole at its own width: a 40 px box cut "10/19" to "10/1" from about 117%
  text. Dates read month/day; on Last year, when the chart spans two calendar
  years, the first date carries its two-digit year in the order the language
  writes a short date (11/25/25, zh 25/11/25), as its two ends are often the
  same day a year apart, and its width counts in the spacing below, so a
  390 px phone shows four dates there (owner, 2026-11-25, TOOLS-48 line 3
  A). The plot's right inset is 20 px (half that 40 px box, which narrowed
  the plotting range by 12 px), or half the last date where that date is
  wider than 40 px at a larger text size, so the last date ends at or before
  the card's 16 px content inset; the plot narrows only then, without
  changing the rate values, line styling, points, vertical labels or
  tooltip. Likewise the first date starts at or after that inset: where it
  would cross it (one-digit rate labels with larger text), the plot starts
  half that date in and the rate labels move right with it, keeping their
  6 px gap, unless the first date is hidden. Where that room would leave the
  plot no width, which fl_chart can't lay out (rate labels of ten digits or
  more at large app and system text on narrow phones), the first date's room
  goes, then the last date's beyond 20 px, as on main; there the last date
  can pass the card's edge (main cut it to its 40 px box there). It shows
  seven dates, or four (the first, two between and the last, each still
  under its point) when the seven would come closer than 6 px to each other,
  as a month's do on 360 and 390 px phones; the first and the last when even
  four would; and the last alone when even those two would, as with a large
  app Text size and large system text on a 320 px phone. Wider screens keep
  seven once they have the room. The dates may hang into the card's 16 px
  padding below the chart; where a date's digits or "/" could reach past the
  card's edge (the dates' baseline plus 0.19 em: as deep as they reach in
  the default fonts measured, Roboto, Ubuntu, DejaVu Sans, Liberation Sans,
  Noto Sans and Noto Sans CJK; SF Pro, Segoe UI and the Apple and Windows
  Chinese fonts were not measured), the date row grows, so the card grows
  and the plot keeps its height. A font chosen in Settings that draws them
  deeper (some Indic and serif fonts) can still be cut at the bottom at the
  largest sizes. At the default app Text size the row and the card stay as
  they were with Roboto at every system text size; with Ubuntu at 200% the
  row grows by 0.6 px (owner, 2026-11-18, TOOLS-43.1 B + note; REG-303.25 A;
  2026-11-19).
- Rate history's dashed rate lines stand on round rates: a step of 1, 2 or
  5 times a power of ten, the finest that gives three to five lines inside
  the range (within a hundredth of the range past either end), each labelled
  with its rate in the step's digits, so equal gaps carry equal steps: a
  month between 0.90 and 0.94 reads 0.90, 0.91, 0.92, 0.93, 0.94, 7.10 to
  7.30 reads 7.10, 7.15 … 7.30, and 150 to 160 reads 150, 155, 160. The
  lowest and highest rates still show in the tooltip, with one digit more
  than a third of the range needs, and at the line's own ends (owner,
  2026-11-27, TOOLS-50.5 A; the four lines at the lowest rate, a third, two
  thirds and the highest stepped unevenly once rounded, 0.90, 0.91, 0.93,
  0.94). The figures stay grouped and whole (TOOLS-11). Where no 1, 2 or 5
  step gives three to five lines, a step of 2.5 times a power of ten does,
  labelled with one digit more than its power needs: 297.25 to 307.94 reads
  297.5, 300.0, 302.5, 305.0, 307.5, so every chart has three to five lines
  (2.5 steps are common round values on chart scales; 1, 2 and 5 alone
  left about one range in seventeen with two). A flat series (a pegged
  pair, the same rate every day) gets one line, at its rate, labelled in
  the rate's own digits, at least two and at most the tooltip's: 3.6725,
  1.00 (owner, 2026-11-28, TOOLS-51.5 A; fl_chart drew three lines at rates
  the pair never had, 3.62250, 3.67250, 3.72250).
- Weather's last Daily forecast row has no bottom row padding: its card's
  lower inset matches the title's 17 px inset (TOOLS-42.14 A). Lookup's
  finished visible AI answer ends with the action row, without another 16 px
  of card padding; pending, empty and hidden answers keep that padding
  (TOOLS-42.15 A). Scribe's Rename and Delete name the note as its folded
  header names it (XC-61.10 A; owner, 2026-11-17).
- Library rows clear side system bars in addition to their own 16 px inset
  (XC-61.3 A). Agents, Skills and the agent editor's MCP rows keep a minimum
  72 px row, their text centred, even when ListTile's wrapped subtitle takes
  its compact branch (XC-61.4 A; extended to Skills by XC-66.1 A, owner
  2026-11-18). Their press, hover and focus highlight fills the whole 72 px
  row, as MCP servers' rows' does (`FilledMinRow` unmerged: the row takes
  the tap, and a row's ⋮, switch and buttons stay controls of their own),
  so the first Agents or Skills row's highlight stands 16 px under the
  search field, as the layer rule gives (owner, 2026-11-28, XC-72.1 A,
  replacing XC-61.4 A's 62 px highlight centred in the slot). Options-bar status labels share a forced line box so Chinese
  自动 and neighbouring digits share a baseline (XC-61.6 A, owner 2026-11-17).
- Convert flags mean an unambiguous issuer, not a sampled usage territory.
  Spot rates try Frankfurter v2 then ExchangeRate-API only; Sources shows
  the actual responder.
  The history request starts a year and a week before today's UTC date,
  counted in calendar days: the local date would tell Frankfurter the
  device's UTC offset near midnight, and local days across a DST change its
  zone's rules (owner, 2026-11-26, PA-api-3). The chart and its cache keep
  local days.
- Convert lists only the currencies it draws with the flag of their country
  or region, and the three it draws with their official marks, BTC, BCH and
  LTC (owner, 2026-11-26: "in convert currency, let's remove those without a
  flag or official marker, like ADA / ANG / etc."), with one exception: the
  five currencies in daily use that several countries or territories share,
  so that no one flag is theirs, are listed with a regional mark of Buddy's
  own (owner, 2026-11-26, Everyday currencies B; `regionalCurrencies`): the
  West and Central African CFA francs (XOF, XAF), the East Caribbean dollar
  (XCD), the CFP franc (XPF) and the Caribbean guilder of Curaçao and Sint
  Maarten (XCG). One rule (`convertListsCurrency` in
  `lib/features/convert/currency_info.dart`) holds for the built-in list,
  so the picker, its search, the pins, the From and To fields and the
  loading marquee show no other code. Removed (checked 2026-11-26): from
  the built-in list ANG, CMD, ETH, XAG, XAU, XDR, XPD, XPT and XRP, which
  leaves it 168 codes; the other digital assets Frankfurter v2 lists (ADA,
  APT, ARB, AXS, CHZ, CRV, DOT, ENA, ETC, FIL, ICP, POL, SNX, SOL, SUI,
  UNI, XLM, XTZ and ZEC); and ZWL (below). The five keep their names and
  territories, by which search finds them, and their rows' second line
  names their union
  or territories (en "West African monetary union", zh 西非货币联盟; XCG
  "Curaçao, Sint Maarten").
  A saved From or To of a removed code is read as the currency a fresh
  install starts with (From USD, To EUR), even where that makes both the
  same, and a pin of one is dropped, so a removed code is never converted
  with; the saved prefs lose it at their next save (ZWL's rule, which the
  builder applied to every removed code and the owner kept, 2026-11-27,
  CH-31 A).
- The marks are vector discs, the same size and rim as a flag's ink box,
  readable at 16-48 px and in both themes (owner, 2026-11-26: "if an
  official mark is available, we should use it, if not we should create an
  icon but make it look good and fits in the flags and official marks").
  Official marks, traced as paths and not copied: BTC (the Bitcoin logo,
  public domain), BCH (the Bitcoin Cash logo, CC0) and LTC (the Litecoin
  logo, MIT, Litecoin Foundation), credited in THIRD_PARTY_NOTICES.md and
  on the Open-source licenses screen. Regional marks, Buddy's own: XAF a
  globe with its equator on green, XOF a sunrise on orange, XCD a sun over
  the sea on blue, XPF the Southern Cross on indigo and XCG an arc of
  islands over a wave on purple.
- A currency no longer legal tender that the rate sources still list stays
  in the currency picker and its search, keeps its flag and converts as
  before, but is marked withdrawn (owner, 2026-11-26, ANG B; and HRK, SLL
  and BGN). Its row's second line, where the territory shows, says the year
  it stopped being legal tender and what replaced it (en "Withdrawn in
  2023, replaced by EUR", zh 已于 2023 年停用，由 EUR 取代), and a screen
  reader reads it with the row; search still finds it by its name and
  territories, not by those words. Listed (`withdrawnCurrencies` in
  `lib/features/convert/currency_info.dart`): HRK (legal tender until 14
  January 2023, replaced by EUR), SLL (the old leone, legal tender until 1
  January 2024, replaced by SLE in 2022) and BGN (the Bulgarian lev,
  replaced by EUR on 1 January 2026, its cash usable beside the euro until
  31 January 2026); of the rate sources only open.er-api.com still lists
  those three (checked 2026-11-26). ANG, withdrawn on 1 July 2025 and
  replaced by XCG, had no flag and is no longer listed.
- ZWL, the Zimbabwean dollar that ZWG replaced (legal tender until 30 April
  2024), is left out of the built-in list, so it has no flag there and the
  rule above leaves it out: open.er-api.com, the one source still listing
  it, quotes it at ZWG's
  rate, though the official conversion was 2,498.7242 ZWL per ZWG, so a ZWL
  conversion was about 2,500 times wrong (owner, 2026-11-26). ZWG stays.
- Convert's currency list is built in (`currenciesByName`, from
  `lib/services/convert/currency_metadata.dart`): the rate sources are no
  longer asked for their currency lists (owner, 2026-11-26, Currency list
  refresh B), as under the rule above they could add no currency the
  built-in list lacks. The picker is whole offline and from the first
  launch; rates keep their own requests and cache. A list an earlier run
  saved (`convert.fx.currencies` and its `.updatedAt`) is a retired setting
  (`SettingsRepo.retiredKeys`): never read or backed up, and removed from
  the device as the app's settings load.
- Convert's result cards, Currency's and Units', keep their first line
  (“123456789 JPY =”) clear of the Copy button pinned at the card's top end:
  the line ends before Copy's icon, so at large text its “=” takes a line of
  its own (TOOLS-38.9). The converted figure is a `WholeWordsText` (§7): its
  number stays on one line, drawn smaller only where it is wider than the
  card, and the code or unit symbol may go to the next line (TOOLS-38.13).
  With no amount, Units' empty result keeps the result card's outline
  (TOOLS-38.10). Owner, 2026-11-11, recommended options. Both cards are laid
  out alike: Copy 15 px from the card's edge (its icon 32.5 px from the top
  and right), the first line ending 24 px before the text's end, and with no
  amount Units shows its first line (“nm =”) and a dash at the figure's size,
  as Currency's placeholder, so the card keeps its height while typing where
  the figure takes one line (owner, 2026-11-12, recommended options,
  TOOLS-39.2, TOOLS-39.3). Why: at OS text ×2 on a 320 px phone the first
  line ran under Copy and lost its “=”, “12874950500.1219 IDR” split inside
  its number over three lines, and the empty box, the light page's colour,
  showed only a floating “—”; Copy then sat 9 px further in on Units, and its
  empty card was 70 px against 120.
- Web excerpts are up to 100,000 characters per fetch whatever the model's
  window: a page too big for the window ends the reply with the context-limit
  error, so the user can switch to a larger model, rather than being shrunk to
  fit. Versioned official cloud metadata fills recognized unset windows and
  records source/model versions. Saved positive/manual-cleared limits are
  preserved; unknown/local/gateway IDs are not guessed. Some local servers,
  such as Ollama, cut a page that doesn't fit without an error, so the
  providers guide says to raise the server's context size or choose a model
  with a larger context (owner, 2026-11-08).
- Release preflight validates placeholders, pubspec/build-info version
  alignment, Flatpak metainfo `<releases>`, and bundled Public Suffix List
  freshness. Flathub verifies `io.github.asingingbird.buddy` directly via
  GitHub.
- Expansion reveals model management without navigation.
- Pickers and dialogs use the existing modal presentation and dismissal rules.
- Do not add decorative animation. Motion communicates expansion, selection,
  loading, or dismissal only.
- With Android's Remove animations or iOS's Reduce Motion on, a looping
  waiting sign stands still (`ReducedMotionLoop`), since the system shortens
  one-off animations but not a repeat: Chat's thinking dots rest in a row at
  full opacity, Draw's two generating dots stand apart side by side,
  Lookup's book stays open with no page turning, Convert's flags stop while
  a rate loads, Weather's loading view shows its sun at full strength and
  size instead of fading through its seven icons (owner, 2026-11-27,
  TOOLS-49 A), and the mic button's bars stop bouncing but still rise and
  fall with the voice's level. They move again when the setting is turned
  off. The Stop button's spinner stands for progress, as the system's own
  spinner does, and keeps turning (owner, 2026-11-25, XC-70.16 A).
- Every return slides like Settings → General (owner, 2026-11-07). A tool
  opened from Tools while it is not on the nav bar is a page pushed in the
  Tools branch (`/tools/<id>`), with the bar still shown and Tools selected. It
  uses the Settings sub-pages' page builder: the Cupertino transition with an
  interactive edge swipe on iOS (it follows the finger and a short drop slides
  it back), predictive Back on supported Android devices, no transition on
  desktop. Its “Back to Tools” arrow, Android Back and the swipe all pop it with
  the route's animation. On Android every pushed page opens and closes at the
  speed of Flutter's Android transition, 450 ms at Flutter 3.50: the wrapper
  that keeps hidden tabs off Back passes on its length as well as its
  animation (owner, 2026-11-28, REG-315.6 A). The arrow is the bar's first button, 8 px from the
  edge like every top bar's (its 32 px shape 16 px in), on Chat's and Draw's
  pages too, whose bar already insets its buttons (owner, 2026-11-11,
  REG-247.10, recommended option). One exception: on a Lookup page, once a word or phrase
  in a result has been followed, the arrow is Lookup's own Back to the previous
  word (`dictionary_screen.dart`), while Android Back and the swipe still pop
  the page. A tool on the bar opens from Tools as its tab, without a back
  arrow. Only pinning or a link moves an open page to its tab (owner,
  2026-11-08, REG-212): one pinned while its page is open becomes its tab and
  Tools reopens on the hub, and a `/tools/<id>` link to a tool on the bar opens
  its tab. A link to a tool off the bar opens its page over Tools: the
  notification centre's Call Options → Models,
  which Call's own tab passes on to that page when only the bar's width keeps
  Call off it (REG-309). Before it goes there, that link closes the pages
  over the shell (the centre, and those it was opened over) one by one as
  Back would, each asking its own question: an edited agent or skill “Save
  changes?”, Network “Discard your changes?”, an MCP server's setup after
  Connect “Discard this server?”, a running backup or restore “Cancel this
  operation?” (cancelled, its page closes once it has stopped). Where the
  user stays, they stay on that page and Call doesn't open; a finished
  restore keeps its Done page; a shared file's import ends as its page
  closes (`EditorBack.toFirstRoute`; owner, 2026-11-30, REG-320 A). A bar that only gains room (a turned phone, a larger window) leaves
  the page a page, with its back arrow, Search and scroll, and Back returns to
  Tools; its tool can then show on the bar, unlit, and that button continues
  the page as the tab, as a link does. Tools stays on the bar, lit, while the
  Tools page or a page opened from it shows, even when every tool then fits
  (one more button), and leaves it once another tab shows (owner, 2026-11-10,
  REG-237.1). Each tool has one copy: the shell closes
  a hidden branch that would hold another (the tab of a tool whose page is
  open or that was taken off the bar, and Tools once its page moved), and a
  closed branch starts afresh when it is shown. On a pushed page the left-edge
  swipe goes back and a History drawer opens from its button; on a tab root
  the drawer keeps its edge drag, except on Android where the system takes
  that edge for its Back gesture (a back-gesture inset, as with gesture
  navigation): there Back wins and History opens from its button, since a
  quick Back swipe reached the drawer first, opened it and then only closed
  it (owner, 2026-11-11, APP-19.4 and APP-19.8; iOS, desktop and 3-button
  navigation keep the drag). Beside the side rail (a tablet, a phone on its
  side) the page's edge is away from the screen's: the shell tells the page
  its start edge has no back-gesture inset, so the drag opens History there
  too, while a swipe from the screen's edge, over the rail, still goes back;
  with the bottom bar the drag stays off (owner, 2026-11-11, APP-19.8).
  Away from the edge, content drag recognizers
  keep their drags. Do not hand-roll branch gestures or install a screen-wide
  drag overlay. Desktop gestures are unchanged.
- Annotate (Chat's and the Workshop's photo, Draw's reference) opens as a
  full-screen dialog: on an iPhone or iPad it rises from the bottom and has
  no edge swipe, so a stroke that starts at the screen's edge draws instead
  of closing the editor and losing its marks, and on a Mac a mouse stroke
  from the edge draws too. Once open it looks the same, and its × and
  Android's Back still cancel it (owner, 2026-11-27, DRAW-43 A).
- On a computer a page a feature pushes itself (an agent's or skill's
  editor, Saved words, Share, the picture viewer, Licences) keeps the
  platform's transition, a zoom on Linux and Windows and a slide on macOS,
  while Settings and tool pages show with none. The Mac's slide has no edge
  drag: a mouse drag from the page's left edge never pulls it away or closes
  it, as content drags never act as an edge-back gesture on desktop (owner,
  2026-11-27, APP-32.4 B).
- Back closes an open `MenuAnchor` dropdown (Chat's, Draw's and the
  Workshop's Model settings, and a row's ⋮ `MoreActionsMenu`, owner,
  2026-11-15, R4 A) and a `PanelDropdown` list in it, innermost
  first, and nothing else: each holds a local history entry on its page's
  route while open (`MenuBackEntry`; APP-19.6).
- The macOS app menu's Settings… / 设置… (⌘,) presses the bar's Settings
  button over the `app/menu` channel: the shell switches to the Settings tab
  while it is the top route, and nothing happens while a page or dialog covers
  it, as the covered bar can't be pressed (owner, 2026-11-08, XC-41.7). The
  item is named as macOS names it since macOS 13 and as the app names the page.
  Why: ⌘, is the shortcut every Mac user tries for settings, and a branch
  switch drops the pages pushed over the shell without asking, an editor's
  unsaved changes or a running backup's page included.

## 7. Responsive and accessibility constraints

- The rules below hold as built in the tenth-review round. After that round,
  layout at large text on a small screen is accepted debt and gets no more
  work (owner, 2026-11-11; §8).
- Buddy's smallest window (owner, 2026-11-19, MINSIZE-1 A): its own area,
  the window less the system bars and not counting an on-screen keyboard, is
  at least 320 px wide, and at least 400 px tall in a window up to 600 px wide
  (the bottom bar, whose 263 px of top bar, message box and bar leave Chat,
  Draw and the Workshop no reply text below that) or 296 px tall beside the
  side rail. A whole phone on its side (a window at least 1.6 times as wide as
  it is tall, such as a 568×320 iPhone 5 or SE) is held to 296 too, since the
  option refuses no phone held either way. Below it `MinimumSizeGate` covers
  the app with a full-screen view: an icon, “This window is too small for
  Buddy” | “窗口太小，无法显示 Buddy”, and on phones and tablets “Buddy needs
  more room than this window has. Drag the split-screen divider, or open
  Buddy full screen. A reply, a call or a download already running keeps
  going.”, on a computer “… Make the window larger to continue. …” (owner,
  2026-11-22), with the call's End while a call runs. The app stays mounted under it, laid out at
  the least size and hidden (not painted, hit or read, its animations paused,
  its focus excluded, so the keyboard closes): replies, calls, downloads,
  drafts and open forms go on, and the field that had the focus gets it back
  when the window grows. Back meanwhile does nothing, on every Android
  version, and never reaches the hidden pages (coordinator, 2026-11-19): the
  gate answers Back itself, and the platform is told the app takes it, so
  Android doesn't send Buddy to the background, as Back at Chat's main
  screen does (APP-33 A), where a call would lose its microphone. Nobody is trapped: Home, Recents, the split-screen divider
  and the other pane still work. Desktop runners keep their 360×480 minimum
  (owner, 2026-11-19) as Buddy's own area, so resizing a window stops there
  instead of showing the view (owner, 2026-11-22); on Linux it is the view's
  size request, as GTK counts the header bar and the window's shadows in its
  size hints. A computer shows the view only when a window starts smaller or
  a window manager ignores the minimum, and a quit question, a backup's own
  included, then opens over the view;
  Android's manifest keeps freeform windows at 320×400 dp and iPadOS keeps
  Stage Manager windows at 320×400 pt.
- Validate provider cards, action footers and dialogs at phone, tablet, and
  desktop widths.
- English and Chinese labels must wrap naturally without clipping, overflow, or
  detached punctuation.
- Translate's language bar grows to the names' natural height and puts the
  target language on another row only when the pair does not fit. The source
  and Swap stay together; a phone gives the bar more height and its translation
  list less. Chat, Draw and Workshop options are never drawn smaller as a
  whole: they keep their sideways scroll or narrow-screen options button.
  An individual label whose word cannot fit follows the same `WholeWordsText`
  rule; bars that already fit stay unchanged (owner, 2026-11-10, XC-45.19).
  Swap and the pills keep no spacing beyond their targets and menu gutters,
  so a 360 dp phone at the default text keeps one row in English and Chinese,
  and a 320 dp one in Chinese; English at 320 dp and larger text (360 dp
  ×1.3) still take two rows (owner, 2026-11-11, XC-45.19 B).
- One rule for text wider than its room (owner, 2026-11-10, XC-45.12): it
  wraps between words at its full size rather than split or cut a word, and
  a phrase whose words all fit is never drawn smaller. When one word of a
  label can't fit its row, the whole label is drawn at the size that word
  needs, one size throughout: on a 320 px phone at OS text ×2 Chat History's
  “Museum visit” is drawn at 0.71 of its size and the message box's hint
  “Describe an image…” smaller as a whole (owner, 2026-11-11, XC-44 A). A
  hyphen is a place text may wrap, as in English print: Translate's language
  pill reads “Auto-” / “detect” at full size where the word can't fit, while
  Call's one-line title (CALL-36.2) and History's line (below) keep their own
  rules (owner, 2026-11-11, XC-45.12 A), and so does a command to copy,
  which breaks only at spaces, so an option a user may type stays whole
  (Check for updates; owner, 2026-12-01, SE-SET-57.14 C). Chinese, which
  may break between any two characters, keeps its size. `WholeWordsText` draws a label
  so: the History drawers' titles (“Conversations” at OS text ×2 on a 320 px
  phone) and their rows' titles and English lines (XC-45.2, CALL-32.7),
  Scribe's mode buttons, the Workshop's Conversation and Changes, a Workshop
  reply's proposal chip, which takes more lines rather than fading its end,
  Call's score chips (XC-44) and its pronunciation advice (CALL-33), and the
  message box's hint in Chat, Draw and the Workshop (`GrowingInputField`),
  Convert's converted figure in both result cards (owner, 2026-11-11,
  TOOLS-38.13 A, recommended option), Weather's city pills, country titles
  and Edit cities' names (owner, 2026-11-11, TOOLS-38.11, TOOLS-38.14,
  recommended option) and its Recently used chips (owner, 2026-11-12,
  UNC-224), which Lookup's Recently looked up words are drawn as (owner,
  2026-11-25, TOOLS-48 line 4 A and its follow-up), and so are the Phrases
  under a Lookup entry, short ones in the same pill and a long one on more
  lines in a taller pill, never faded at a chip's edge (owner, 2026-11-30,
  TOOLS-54.1 A), Weather's report's place name
  and detail tiles' readings (owner, 2026-11-25, TOOLS-48 lines 9 and 10
  A), and every tag's pill (`TagPill`: Manage tags with its pin mark, a
  model's Tags dialog with its check, the small pill on a model's row;
  owner, 2026-11-24, SET-47 line 5 A) and a cloud voice model's speakers
  in Edit model, the selected one filled and checked, a pinned one marked,
  the tooltip kept (owner, 2026-11-25, SET-49 line 7 A), as Lookup's
  headword (TOOLS-34.3). A label of two styles is one label too
  (`WholeWordsRichText`): an on-device voice's name and its grey note in
  Call's Voice tab and Settings' voice list, so at Text size 20 with the
  system's text at ×2 in a computer window “Heart · Recommended” is drawn
  at about half size rather than read “Recom” / “mended” (owner,
  2026-11-30, CALL-59.1 A).
  Flutter's chip keeps one line's height, so the tags are Buddy's own pill:
  a short name looks as the chip drew it (8 px corners, the name 17 px in,
  38 px tall in a 48 px row, 30 px on a model's row), and a long one takes
  more lines and a taller pill, so pills in one row can differ in height.
  Why: at OS text ×2 on a 320 px phone
  “Summarize”,
  “Conversation” and “Museum” are wider than their rooms, and a split word
  (“Summ” / “arize”) or a cut one (“Pron…”) reads as another; one size per
  label keeps it reading as one label, though its other words then lose the
  OS text size (APP-06). Field hints and resting labels follow the rule too,
  the field growing with them, where one line can't hold them: Web access's
  Endpoint override shows the engine's official address whole, breaking
  after a “/” (two lines for Brave's at 360 and 390 px, three on a 320 px
  phone), a model's Tags dialog's New tag name wraps (“New tag” / “name” at
  320 px), and Back up's Passphrase (required) and Repeat passphrase, and
  Restore's Passphrase, wrap at rest (an 800 dp tablet at OS text ×2), the
  field as much taller, one line once the label floats (owner, 2026-11-30,
  SET-57.4 A). Add model's Max output tokens hint stays one line (SET-42.16
  C).
  A reply's Markdown table keeps its words whole at their full size too:
  its columns share the reply's width equally, a column whose widest word
  needs more taking that word's width and the others the rest; when the
  words can't all fit the reply, each column is as wide as its content, at
  least its widest word and at most 60% of the reply (a longer cell wraps
  between words), and the table scrolls sideways in its own box as a code
  block does, the reply's other blocks unmoved and a copy still putting a
  tab between cells (owner, 2026-11-30, CHAT-59 A). It split words on every
  phone before: a 4-column comparison broke 8 of its 16 cells at 390 px.
- Centred messages and button labels centre every line once they wrap, as
  the OCR buttons and Chat's greeting already do: the red Discard partial
  download, Providers & models, Choose backup file…, Get model, Choose
  another file…, Continue and the skill-conflict dialog's buttons and
  segments (owner, 2026-11-11, XC-47, recommended option); Lookup's hint and
  status notes, the speech catalog failure and
  the OCR and Unused models catalog failures (owner, 2026-11-13, SET-36.1,
  recommended option), the
  Workshop's pick-a-model note (centred at every width) and options note, a
  failed display formula, Weather's loading line, Convert's rate-history
  note, Translate's image-card status line and Call's topics label (owner,
  2026-11-11, XC-49, recommended option). Settings › General's Enter key
  segments and Notifications' empty title follow the one rule above (“Send /
  message”, “No / notifications”); that title is start-aligned beside its
  40 px badge, not centred (owner, 2026-11-13, NOTIF-2 A), and the segments
  keep 4 px above and below
  a wrapped label at OS text ×2. Why: at 320 px and OS text ×2 the Discard
  label's lines ran from the pill's left padding onto its rounded ends.
- A reply's or picture card's ‹ 1/N › version pager sits at the end of its
  footer, opposite the actions: on their line where both fit, otherwise on a
  line of its own under them, still at the end, its › where it ends on one
  line (`ActionsPagerFooter`; owner, 2026-11-11, REG-247.8, recommended
  option). A `Wrap` started that line under the first action.
- A system bar or cutout at the side of a phone on its side is kept clear of
  on every page, as the top bars already keep it: the pages' bodies (the
  agent and skill editors, agent History, the Agents search row, the
  Workshop, Translate, Backup & restore (hub and flows) and Share; Settings ›
  General, Voice & speech, Providers & models, Web access, Notifications and
  About; Lookup, Convert, Scribe, the Tools page and the Annotate editor), and
  the conversation list of Chat, Draw and the Workshop, with
  their page before the first message (the greeting and the setup), take
  its width as padding on that side, so nothing runs under
  it and centred rows centre under the title; in Providers & models every
  model card's details button stays 16 px inside its card, in one column.
  Beside the side rail the rail keeps that inset and the page doesn't add it
  again
  (owner, 2026-11-11, XC-46, recommended option; APP-04; the six Settings
  pages, the four tool pages and the Annotate editor: owner, 2026-11-12,
  XC-51, recommended option; `test/r33_side_test.dart`). Draw's picture
  viewer does the same, its picture as well as its ‹ › arrows, so › ends 16 px
  before the bar and the picture centres under the “2 / 3” counter (owner,
  2026-11-12, XC-46.1, recommended option;
  `test/r27_draw_lightbox_side_test.dart`), and so does the shared picture
  viewer (`ImageViewerPage`), which opens the pictures in Chat's and the
  Workshop's messages, Draw's references in the prompt box
  (Annotate too) and in its prompt bubbles, and OCR's photo: its picture, and
  its pinch-zoom with it, stays in the visible area and centres on it (owner,
  2026-11-12, UNC-220, recommended option). The library pages' sentences in
  place of their rows (Agents', Skills' and MCP servers' empty sentences and
  “No matches”) centre under the search field and wrap within its span, and
  the MCP servers intro box spans exactly the search field, its info icon in
  view (owner, 2026-11-16, XC-58 line 1 A; REG-267 line 1;
  `test/r75_mcp_settings_texts_test.dart`). What floats over a tab's page (an
  options dropdown, a tooltip, a dropdown's list) is told there are no side
  bars and kept inside the page beside them, so the options dropdown of
  Chat, Draw and the Workshop lines its agent card's rows up with the rows
  below and centres on the page you can see, while the page's background
  runs on under the bar and takes the touches there (`ShellPageOverlay`):
  beside the side rail, with the bar at the far side (owner, 2026-11-15,
  CHAT-37 line 1 A), and beside the bottom bar, in a window narrower than
  600 px, with a bar at either side (owner, 2026-11-16, CHAT-38 line 2 A;
  `test/r70_side_bar_dropdown_test.dart`,
  `test/r75_narrow_side_bar_test.dart`).
- Beside the side rail a page reaches the window's bottom, so the gesture bar
  or home indicator below it is its bottom padding (the narrow layout's bottom
  bar takes it instead): fixed controls end above it and lists scroll their
  end clear of it. So do the pages that open over the app (the agent and
  skill editors, agent and skill History, Backup & restore and its flows, and
  Settings › General, Voice & speech, Providers & models, Web access,
  Notifications and About) wherever a navigation bar or home indicator is
  below them: their list adds it to its end padding, so the last row ends as
  far above it as above a window's foot without one: 16 px (General,
  Notifications and Web access keep their end space and end 48 px above it,
  Providers & models its 160 px),
  and Restore scrolls to its end when “Opening the file…” shows under its
  error card and isn't wholly in view above the navigation bar; an
  already-visible line stays where it is; a computer, a page above the app's
  bottom bar or its own bar of buttons, and a keyboard over the bar add
  nothing (owner, 2026-11-13,
  AGT-40.2, REG-250.5 and DATA-48, recommended option; `withSystemBarBelow`,
  `test/r37_bottom_test.dart`). Where Saved words' card deck shows its “1 / 3”
  line, the line sits above the bar, the bar standing in for the 16 px under
  the line where it is taller, so the card is only that much shorter; in a
  window short enough for TOOLS-38.15's one-page layout the line folds and
  the card ends 8 px
  above the bar (found building the tenth-review decisions, 2026-11-12;
  `test/r26_fix_gesture_bar_test.dart`). Why: on a phone on its side with
  gesture navigation “1 / 3” ran into the bar.
- A History row's line under its title (Chat's time, Draw's “image count ·
  time”, Call's “language · time”; `HistoryDetailLine`) is one line where it
  fits. A Chinese line that doesn't fit puts each part on a line of its own,
  the dot after the part before it, and each part stays whole on its line,
  drawn smaller when wider than the row (自动检测 ·, 1 张图片 ·, 2小时前, 刚刚,
  a date), in Chat, Draw and Call alike (REG-234.2, CHAT-32.10). Call's and
  Draw's English lines do the same, the language or image count with its dot
  above the time: “Auto-detect ·” and a date stay whole, drawn smaller when
  wider than the row, and “12 images ·” and an English time wrap between their
  words at full size, “just” / “now”, only a word wider than the row drawn
  smaller (XC-45.12; Draw: owner, 2026-11-11, REG-247.34, recommended option);
  Chat's English line follows the one rule above. The dot is joined to its
  part by a no-break space, so it ends that part's line and never opens one
  (REG-247.34). Agents/Skills list descriptions and Chat's Skills sheet use
  this same no-break dot separator while keeping their trailing counts whole
  (AGT-47.12 A) where each fits a line; a part wider than the row's text
  column (a long model name on a 360 px phone) wraps between its words, as
  before round 80 (a single word wider than the row still breaks inside it;
  REG-303 line 1). Where an agent's model and skill count would leave its
  Settings › Agents row's description no room, the description's first words
  keep the first line, ending “… ·”, and the model is drawn smaller, down to
  0.6 of its size, beside the count (“Finds and summ… ·” / “Claude Sonnet 5.5
  · 1 skill”); where even 0.6 doesn't fit there, the model takes the second
  line, smaller where wider than it, and the count a third, so such a row is
  three lines tall. A model wider than its line even at 0.6 wraps between its
  words at 0.6; where not even the description's first word fits a line with
  “… ·”, the model and count are drawn alone, as before (owner, 2026-11-18,
  REG-303.30 C). XC-45.12's named
  exceptions (the language with its dot, a
  date, a Chinese time) don't list Draw's image count, which is drawn smaller
  the same way. A part is drawn smaller only down to 0.6 of its size: one that
  would need less is drawn at 0.6 and wraps, Chinese between its characters
  (“3 张图” / “片 ·”) and a date or “Auto-detect” after its dashes (“2026-” /
  “10-02”), and in Chat's and Draw's English lines such a date takes a line
  of its own; rows grow taller at the largest text, so fewer fit on screen.
  An English word has no such place and keeps the one rule above (owner,
  2026-11-11, UNC-187). The line is measured in the weight it is drawn in,
  the OS Bold Text one too (CALL-36.1). Why: the row's column on a 320 px
  phone is 80 px, narrower than “自动检测 · 刚刚” at the default text, and a
  Chinese time split between its characters (“2小时” / “前”) reads as two;
  with no smallest size, OS text ×2 and Text size 20 drew Draw's “12 张图片 ·”
  and a date at 0.37 and 0.36 of their size, about 13 px under 36-40 px text.
  Draw's English line ran as one line: on a 320 px phone “· 5m ago” opened a
  line, and at OS text ×2 a too-wide “images” drew the whole line, its time
  too, at 0.79 (0.55 with Text size 20); now only “12 images ·” is drawn
  smaller, and at the default text that row takes three lines (“12” /
  “images ·” / “5m ago”) where it took two.
- The one rule above also reaches History's message in Chat and Draw (“No
  conversations yet”, “No drawings yet”, no matches, loading), which the
  drawer page pads 32 px from each side and centres, as Call's was, for all
  three drawers and their error messages (owner, 2026-11-11, XC-50.15,
  recommended option); OCR's readiness message, also in Translate's image
  cards (“Downloading…” stays whole at
  Text size 20 and OS text ×2 on a 320 px phone; owner, 2026-11-11,
  XC-50.21, recommended option); and Search's count: where “No matches”
  doesn't fit beside what was typed it shows 0/0, the shape the count has
  while stepping (“1/11”), and a screen reader still hears “No matches”
  (owner, 2026-11-11, XC-50.2, recommended option). The words show while
  they and the typed text both fit the text's room, the field less the 52 px
  its search icon starts the text at, the 16 px after the count and the
  caret's 3 px (owner, 2026-11-12, REG-249.9, recommended option): at the
  default text a short query keeps “No matches” on every phone and a long
  one on a 320 px phone gets 0/0, so the count can change as you type; a
  320-360 px phone at OS text ×2 shows 0/0.
- A centred top-bar title (Call's language, “Workshop”) is one word on its
  one line: drawn smaller when the bar leaves it too little room, never cut
  short (CALL-36.2). When the bar leaves it less than one button's width, as
  on Call's page opened from Tools on a 320 px phone, where Back, History,
  New, Tips, Search and Outline fill the bar, the title moves to a row of its
  own under the buttons (coordinator, 2026-11-11, CALL-36.3; the owner may
  overrule). The bar's width is counted without a cutout or a side
  navigation bar, which its buttons stay clear of: a 316 px Call tab beside a
  48 px side bar, or a 320 px one beside a 32 px cutout, gives the title its
  own row at full size rather than none or a third of it (owner, 2026-11-11,
  CALL-39.8, recommended option). Why: on a 320 px phone Call's tab title
  gets about 52 px between its buttons, but the page's title got none and
  disappeared. The share screen's “1 selected” follows the same rule beside
  Back and Select all: drawn smaller at OS text ×2 on a 320 px phone, on its
  own row under them with Text size 20 (owner, 2026-11-11, CHAT-33.5,
  recommended option). The agent and skill editors' title (New agent, Edit
  agent, Edit skill) beside the labelled Edit with AI and Save follows it
  too, the room measured in the bar's title slot (`MeasuredTopBarTitle`):
  on its own row at 320 px (the bar 24 px taller, 49 px at OS text ×2),
  drawn smaller at 360 px and OS text ×1.3 (owner, 2026-11-11, recommended
  option, AGT-35).
- In Call's Pronunciation panel a flagged word's tag, advice and buttons (US
  and UK, or Read for its phrase) sit side by side while the advice keeps its
  longest word's width there, US and UK one above the other in a column at
  least 84 px wide that lines up down the panel (CALL-31). Otherwise the
  buttons go under that word's advice, side by side at the row's end, and if
  the advice is still narrower than its longest word the tag goes above the
  word too (owner, 2026-11-10, CALL-33). Why: at OS text ×2 on a 320 px phone
  the advice beside them was under 45 px wide, so “visited” took four lines.
  Beside the advice the tags take one column, the panel's widest tag's, so
  every word's advice starts at one place, and each tag sits on its word's
  baseline (owner, 2026-11-11, CALL-39.4, recommended option); a word with a
  short tag gets up to 7 px less room beside it, so on the narrowest phones
  its tag goes above the advice a little sooner.
- Text side by side sits on one baseline; icons beside it stay centred. A
  Chinese line takes the Chinese font's taller ascent and descent, so two
  texts each centred on their own put a Chinese label under the Latin text
  beside it: 发音 1.2 px under its 82/100 on Call's chip, 2.4 px at OS text
  ×2 (owner, 2026-11-14). A row puts the texts in an inner baseline-aligned
  `Row` (Call's Pronunciation and Grammar chips, also where the label is drawn
  smaller to fit; Convert's Rate history header; a voice's row); where an
  icon sits between them, a `Wrap` holds them or one may be empty, the texts
  share one forced strut, so their centred line boxes are alike (Weather's
  feels-like line and daily rows; the notification centre's title and time;
  a running test's Stop and percent). `test/cjk_baseline_pairs_test.dart`
  measures each. Shared baselines change some Chinese rows' height by a
  pixel or two: a baseline `Row` grows by the old offset (Call's chip 2.4 px
  at OS text ×2, a voice row 1.7 px), and a forced strut can shrink a row
  (Weather's feels-like line 1 to 3 px, a notice in the centre up to 2 px).
- Every icon-only action has a localized tooltip.
- Selection is exposed through semantics, not color alone.
- A fold-out header that isn't an `ExpansionTile` is a button with its
  expanded state, says Material's Collapsed / Expanded (已收起 / 已展开) as its
  hint, as Providers & models' provider rows do, and speaks its new state
  after a tap without moving the reader's focus (`foldOutStateHint` and
  `FoldOutStateAnnouncer`, `lib/ui/widgets/fold_out_state_hint.dart`; owner,
  2026-11-13, SET-35.1 B, recommended option): Web access's API keys and
  Endpoint override headers, Call's Pronunciation and Grammar chips,
  Convert's Rate history header, Lookup's fold cards (`FoldCard`: Forms &
  synonyms, Sentence of the day) and Scribe's note cards, whose refresh,
  switch, Rename and Delete stay stops of their own (XC-55 line 1). A chip
  whose tap does something else (Call's failed Grammar check, which retries
  it) has no expanded state: while it can retry it ends in ↻
  (`AppIcons.retry`) in the ▾'s 24 px slot and is heard with the hint Retry
  / 重试, and out of retries it has neither (owner, 2026-11-14, CALL-42.1 A,
  recommended option).
  Web access's two headers (`_FoldOutHeader`) are at least 48 px tall with
  their row centred, and larger text still grows them (owner, 2026-11-13,
  SET-35.2 A, recommended option); so is Convert's Rate history header, about
  14 px above and below its row at the default text size (13.85 px in
  Chinese; owner, 2026-11-14, TOOLS-40.1 A, recommended option).
- A screen reader's focus stays with what the user acted on instead of
  falling back to the top of the screen. After a Move (Translate's cards,
  the Agents list, Web access's engines and an engine's keys) it goes to the
  moved row's Move node, and with a screen reader on the row is scrolled into
  view (in Translate and the Agents list one moved past what the list has
  built is brought in first); the request
  lapses 10 drawn frames after it is made (`ReaderFocus.frames`, Translate's
  `_ReaderFocus`), counted as frames are drawn rather than on the clock, so a
  slow frame doesn't lose it and a row built later doesn't take the focus
  then (`lib/ui/widgets/reader_focus.dart`; TR-27 line 6). As Scroll to
  latest message arrives (Chat, Draw, the Workshop and Call) the
  focus goes to the latest message, or to Call's latest words
  (`FollowingListView._focusLatest`), and as Translate's Scroll to bottom
  arrives, to the blank card's field or else the last card (TR-28 line 4);
  either leaves the focus alone when the reader took the list elsewhere on
  the way (XC-50 line 11).
- Destructive actions use the existing confirmation and color conventions.

## 8. Accepted debt

- Buddy ships no product font of its own: by default it uses Material's
  platform typography, to preserve native readability across desktop, mobile
  and CJK locales, and General → Font lets the user pick any installed family
  instead (§3). A chosen font's metrics are not reviewed: a font that sets
  wider or taller than the platform's may wrap or clip where the platform's
  font fits, as a larger Text size does; text not shown at all (missing
  glyphs, boxes) still counts.
- Large text on a small screen (owner, 2026-11-11): beyond what the
  tenth-review round and its decision page build, layouts that only go wrong
  when the OS text size or Buddy's Text size is above its default, on a phone,
  in a split screen or Slide Over window or in any window narrower than 600 dp
  or shorter than 480 dp, are accepted as they are: overflow, clipping, cut,
  split or shrunk words, crowding and alignment there are not reviewed or
  fixed. A crash, data loss, a security problem, anything that also shows at
  the default text size in that window, text not shown at all (missing glyphs,
  boxes, an empty label) and anything a screen reader says or can't reach
  still count.
- Japanese recognized as Chinese (owner, 2026-11-11): the rules that tell
  Japanese text from Chinese (letter shapes, language tags, the colon-label
  rule, kana-free Japanese, 是 and the frozen Traditional letters, mixed
  documents) stay as built after the same round; a span shaped or guessed the
  wrong way is accepted. A crash, data loss, a security problem, text not
  shown at all (missing glyphs, boxes, an empty label) and anything a screen
  reader says or can't reach still count.
- Unusual text read aloud (owner, 2026-11-19, families page, FAMILY-SPEECH A):
  how read-aloud cleans up text no model writes in normal use (long runs of
  `*`, `_`, `$` or backslashes, letters carrying many marks, emoji joined to
  marks, unbalanced or deeply nested emphasis, crafted repetition), and how
  fast it cleans such text, are accepted as they are: they are not reviewed or
  fixed. A crash or a read-aloud that never ends; headings, lists, bold and
  italic, code, links, tables, formulas, numbers, prices, abbreviations and
  dates as models write them, in the languages Buddy speaks; the SPEECH-41
  rules (§5); Call's sentence timing; and anything a screen reader says still
  count.
- Text the Markdown package fails on (owner, 2026-11-19, families page,
  FAMILY-MARKDOWN A): now that a reply the package throws on is shown,
  searched and shared as typed, as is a paragraph, heading or table cell too
  full of marks to format in time (§4), each new text the package fails on
  where it shows as typed is accepted as it is: it is not reviewed, filed or
  worked around. Anything drawn wrongly in an ordinary reply, and a failure
  that doesn't end in the text shown as typed (Flutter's error box, a freeze,
  a search or Share that fails), still count.
- Workshop Undo of older rounds and hand-made records (owner, 2026-11-20,
  families page, FAMILY-UNDO A): Undo of a round applied by a build before
  2026-11-18 13:02 (the three older kinds of Apply record), including what it
  tells the helper and how it marks the helper's proposals, and Workshop
  records (Apply records, proposals, versions) written by hand or by a crafted
  backup, are accepted as they are: they are not filed, re-measured or put on
  a decision page. A crash, a security problem, data loss and Undo of every
  round applied from 2026-11-18 13:02 on, in full, still count.
- Row text fitting (owner, 2026-11-20, families page, FAMILY-ROWS A): on an
  Agents, Skills or MCP server row, or a row of Chat's Skills sheet, where the
  description and details break, how much of the description shows, how small
  the model is drawn and at which width the row's ⋮ or buttons move under its
  text are accepted as they are: they are not reviewed or fixed. A crash, a
  word cut inside at the default text size, text not shown at all, a button or
  the ⋮ that can't be reached, and anything a screen reader says or can't
  reach still count.
- Characters too complex to display (owner, 2026-11-20, families page,
  FAMILY-GIANT A): the places that draw a saved name, description, avatar or
  instructions holding a character too complex to display safely (every way in
  now refuses one, §5), and how long such text takes, are accepted as they
  are: they are not reviewed or fixed. A crash, data loss, a security problem,
  any new way for such a character to get in other than a backup restore
  (import, sharing, the Workshop, the editors), text not shown at all and
  anything a screen reader says still count.
- Deep nesting (owner, 2026-11-26: "do not chase the depth issue any further,
  apply a simple rule for the corner cases"): the depth rules stand as built
  (the 6-em point for lists and quotes, each overlapping marker drawn once, the
  shared pages' 8 levels); a reply nested more than 20 levels deep is shown as
  typed (`maxReplyNesting`, CHAT-51 line 7). Nothing further about depth is
  measured, put to the owner or fixed.
