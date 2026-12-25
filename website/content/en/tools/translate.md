# Translate

Translate turns text, or the text inside an image, into another language. It
is under **Tools**; you can move it onto the main bar in
[Settings → Navigation bar](../settings/index.md#navigation-bar).

Pick a **Translation model** at the top first. Any chat model works. The
model and languages you choose apply to the next translation: cards already
translated, or still being translated, keep theirs until you translate them
again.
Text and image translations share one card list and saved history. **Search**
(the magnifier at the end of the top bar) opens a search field above the list,
ready to type, to filter source text, translations and text recognized inside
images; it is dimmed while no card has text or a picture. The field stays
above the cards while you scroll them; in a short window, such as a phone on
its side, it scrolls with them. Clear the field to show all cards, or press
Escape, or **Search** again, to close the field and clear the search;
filtering never removes or sends saved content. A card you are typing or
dictating into stays listed even when it no longer matches, also while you
Tab to its own buttons; Search filters it again once you leave the card or
dictation ends. A card being translated
stays listed too, with its **Stop**; when it is done, it stays only if its
new text matches. While Search hides the blank
card for new text, the round **+** under the cards closes Search and goes to
it.
When a nonempty search has no matching placed cards, **No matches** appears
just below the field. Clearing Search removes the message.
The list keeps its place and its Search when you leave Translate, so it looks as
you left it when you open it again from Tools.

## Translate text

1. Choose different source and target languages. Each menu grays out and disables
   the language selected on the other side. The source can be **Auto-detect**;
   **Swap** reverses the pair. The language bar keeps your text size and grows
   with the names; when the pair no longer fits, the target moves onto another
   row, leaving less height for the cards. Where the bar would leave the cards
   almost no room, such as on a
   small phone on its side at the largest text, it heads the list above Search
   and scrolls away with the cards. Names wrap between words if needed;
   only a word too wide for its pill is drawn smaller. Menu names stay on one line.
   Screen readers announce the pills as Source language and Target language
   buttons with the chosen language (for example, Target language, English).
2. Type or paste your text in **Type or tap mic…**, or tap the microphone and
   speak. Speech recognition listens for the source language; with
   **Auto-detect** it detects what you say, as in [Call](call.md) (Spanish,
   French and German on an on-device model need Qwen3). In a card that has
   text, what you say replaces it once Buddy hears your first word; if
   nothing is heard, the text stays.
3. Tap the **→** arrow between the panes to translate. It is gray while the
   source is empty and blue when text is present. During translation it becomes
   a red circular **Stop** in the same place. Stop keeps partial output; after
   stopping or completion the blue arrow returns so you can retry.
   The partial translation is marked **Stopped** in neutral text above it,
   including after restoring history; Copy and Read still use its words.
   A pane's **Copy** is gray while the pane has no text, so it never empties
   your clipboard; its **Clear** (✕) is gray while the pane is empty and
   nothing is running in it. The translation's **Read** is gray while the
   card is being translated and works once the translation is done.
   Translating a card again keeps its earlier translation until the new
   words arrive and replace it, with that mark. If the translation fails, or
   you stop it, before any new words arrive, the earlier translation stays
   as it was, with the error above it when it failed. If the model replies
   with no words at all, the earlier translation stays too, with
   *"Translation failed."* above it; on a card's first translation that line
   shows alone.

On a phone or a narrow window, the source sits above the translation. The
line between them holds the arrow, pointing down, at its left and Delete at its
right. Wider windows keep the two side by side, with Delete under the panes.

On a phone on its side, while the on-screen keyboard is up for a card or
Search, the language bar folds, and the top bar too if what you type still
doesn't show; both come back when the keyboard closes.

In the source field, **Enter** inserts a new line. **Ctrl+Enter** and **Cmd+Enter**
do not run translation on any platform; tap the translation arrow instead.
This long-text field has no run shortcut or shortcut footer and is independent
of Settings' message Send key preference.

Tap the speaker on a translation to hear it read aloud. Kokoro, the on-device
voice, reads English only: for any other target language Buddy doesn't read
it and its pop-up says, for example, "Kokoro can't read Chinese. Choose a cloud
read-aloud model." (**Settings → Notifications** keeps the full warning), so choose a cloud read-aloud
model in [Voice and speech](../settings/voice.md). While listening, the
source-header microphone becomes a red circular **Stop**; tap it to finish
dictation. Tapping another card's microphone listens into that card at once;
the first card keeps the words it shows, but the last words it was still
recognizing are lost. While reading aloud, the speaker becomes **Stop** in its own place;
tap it to cancel the utterance. The original icon returns when the work ends.
Tapping a microphone while Buddy reads aloud stops the read first, as **Stop**
does, and while a microphone listens, a speaker reads nothing until you stop
the microphone.
The first microphone tap requests microphone permission. After a grant, Buddy
rechecks the selected dictation model and credentials before listening.

Supported languages: English, Chinese, Japanese, Korean, Spanish, French and
German.

Swapping Auto-detect leaves the target empty. Choose its language before
translating; the pill's own border turns red. Swaps become the saved defaults.
An older saved pair with matching languages also leaves the target empty.
The source clear button keeps the card and its previous translation; pressed
while that translation is still coming in, it stops it, and the words so far
are marked **Stopped**, as Stop marks them. Delete removes the card.
Cards stay in the order you created them: new text and image cards go to the
bottom, just above the blank card for new text. To move a card, drag the grip
in the middle of the line between its panes, or use a screen reader's Move
actions. The blank card always stays last, and a card with no text cannot be
moved; their grips are gray and they have no Move actions.
A card left with no text goes back to the bottom as the blank card, or goes
away if the blank card is already there. When you delete its text by hand, it
moves once you leave the field, never while you type.
A card dropped next to cards hidden by Search, or next to a deleted card you
can still undo, lands right after the card above the drop (right before the
card below when dropped at the top) and stays there when they come back.
Deleting a text or image card offers **Undo** for eight seconds, restoring its
saved content, image and position. Its work stops immediately and is not resumed
by Undo: a card deleted while it translated comes back as **Stop** leaves it,
its words so far under **Stopped**. So does a card still translating when
Buddy quits, is closed by your phone in the background or crashes, the next
time you open Translate; a card translated again that had no new words yet
comes back with its earlier translation.
Partial text stopped by an output limit or safety filter keeps a warning in
its card and saved history. Raise the model's output limit or run **Auto-detect**
before retrying a limit-stopped translation. When the model's thinking used
the whole output limit before it could answer, the card says so and where to
raise the limit, as OCR and Chat do. If a card translated again stops at the
output limit or the safety filter before any new words arrive, its earlier
translation stays with the warning above it, which shows until you leave
Buddy, as an error does; after a restart the card shows the earlier
translation alone. A card with no earlier translation keeps its warning after
a restart.

## Translate an image

Tap **Choose image** in the source pane's toolbar; on iOS and Android **Take
photo** sits beside it. On a narrow screen the toolbar folds into one **+**: tap
it to show the image, microphone, Clear and Copy buttons. Choose one or several
images from your photo library on phones or an image-only file picker on
desktop. Documents such as PDF and TXT are not accepted: copy and paste their
text into the source pane instead.
Buddy finds each image's text and translates it automatically. Each image gets
a paired card in selection order: the original on the left and the translated
image on the right, with the translation painted in place, in the original
text's color (black or white instead where that color would be hard to read on
its background), and bold where the model marks it as a heading. Both panes fit
the whole image without cropping; tall images stay within the card's height
limit.
Tap either pane to view it full screen. There, **View original** and
**Show translation** switch views, and Save can export either view.
Screen readers identify the loaded panes as **Open original image** and
**Open translated image** buttons. A pane waiting for image bytes is not a button.
With a keyboard, Tab reaches each pane, a blue outline shows which one is
focused (a touch hides it until the next key), and Enter or Space opens it full
screen.
While translating, the right pane is scanned and the original remains visible on
the left: a light sweeps down it while on-device OCR reads, each line found is
outlined, and each batch's translations fade in as they arrive. When your
system is set to reduce motion, the right pane dims instead and shows
**Reading text**, then **Translating**.
The list scrolls to a new image's card and keeps it in view while it is
translated; a card taller than the screen shows from its top, with its Stop.
Scroll the list yourself and it stays where you put it; the next image you add
is followed again. When you add several images at once, the list follows the
first one still being translated, then the next; one you stop is left, and the
list goes on to the next.
Above the panes, a red circular **Stop** shows while translating; when the
image is translated in several batches,
the count (for example "1 of 3") shows beside it. Stop cancels that image's
translation without deleting the card. On a phone, an image being translated
keeps Buddy running when you switch to another app, as a Chat reply does
(Android's “Buddy is still working” notification, background time on iPhone
and iPad); when that time runs out, the image is stopped as **Stop** leaves
it. Afterwards the row offers **View full
screen**, **Save to
device**, **Translated text** and **Retry**, which translates the image again
into the current target language, for example after you change it. The red
Delete button sits under the panes; image cards keep this side-by-side
layout on narrow screens too.
Both panes always stay side by side. If an attachment file is missing, each
pane says the image is no longer available, the grip between them still moves
the card, and View, Save and Retry stay in their usual slots but are disabled.
Stored **Translated text** and **Delete** remain available.

When only some sections fail, the card shows their count in red. If a request
was refused, its reason appears on a second red line; an unusable model
reply keeps the count alone. Other sections still translate. History keeps the
count, not the transient request reason, so after a restart only the count shows.

Android, iPhone and iPad keep the image and photo pickers; file drops are not offered there.

On macOS, Windows and Linux, dragging files over the Translate list scrolls it
to the blank input card at the bottom. Dragging leaves Search as it is: if
Search has text, the blank card shows below the matching cards while you drag,
and dropping on it clears Search, so every card shows again. Only the blank
card highlights. Drop PNG, JPEG, GIF or WebP images on it to create new paired
cards at the bottom in drop order; the list reveals them. Existing cards are
never replaced.
Dropping on another card or elsewhere cancels silently. Unsupported files and
folders produce one temporary warning, not a saved notification, while supported
images in the same drop are kept; genuine read/recognition failures stay errors.
Choosing and dropping require the on-device OCR models to be ready. Original
files are not modified or deleted.
On the same computers, **Ctrl+V** (**⌘V** on a Mac) pastes a screenshot or other
picture from the clipboard as a new card at the bottom, as a drop on the blank
card does: while no text field has focus, or in the blank card when the
clipboard holds no text. With only a picture on the clipboard, **Paste** in the
blank card's right-click menu does the same. In a card with text, and in
Search, it pastes text as usual. If on-device OCR isn't ready, its readiness
notice shows first. Image files you copied in your file manager paste the same
way, a card for each in order. Other copied files and folders make no card:
they are left out with one temporary warning, except in the blank card when no
picture was copied with them, where their names paste as text on a Mac and
Linux and nothing pastes on Windows.
If a check is still running when you choose an image or take a photo, a
**Checking OCR…** spinner dismisses when it finishes. Ready opens the requested
picker automatically; otherwise the readiness notice offers its remedy, or an
error explains that the check failed.

Finding the text uses the on-device **PP-OCRv6** models. **Download PP-OCRv6 model**
or **Download again** opens **Settings → Providers & models** at OCR; start the
download there. While installing, **Choose image** shows read-only progress and
**Open settings**, with no Stop button for the download. See
[On-device models](../on-device.md#ocr).

Only the recognized text goes to the translation model; the source image stays
on your device. Image translation asks the model to answer without reasoning,
or at its lowest reasoning level where it cannot turn reasoning off, so images
translate faster; typed text uses the model as usual. Text on-device OCR cannot
read with confidence keeps its original look: it is not translated or covered. Text history has no size
cap and remains until you delete each card individually.

On-device OCR reads Korean images too; with Korean as the source language it
reads them with its Korean recognizer first. Tall screenshots are processed in strips.
Image history keeps the newest 50 images; older cards and their unshared files
are removed. One pick, drop or paste adds at most 50 pictures: a phone's
picker lets you choose up to 50, and elsewhere the first 50 are added, with a
warning that says so. Previews use display-size images; Save preserves full resolution.
**Save to device** on the card exports its translated image at full resolution,
using the same download-arrow action as Draw and image viewers. The card and
the full-screen viewer name the file with the date and time you save it (for
example `buddy_translate_20261124-153012.png`, and `…_original.jpg` for the
original), so a second save never replaces the first.
If a translated image can't be drawn at full resolution (for example, one too
large for the phone's graphics), nothing is saved and *"Could not draw the
translated picture at full size, so it was not saved."* appears; it stays in
**Notifications**.
**Translated text** (text-sheet icon) opens the selectable translated text.
Beside **Copy**, **Read** reads the whole result in its saved target language
using your configured read-aloud voice. This is never automatic; a cloud voice
may incur its usual cost. The speaker becomes a circular **Stop** while speaking;
tap it, or close the sheet, to cancel that utterance.
Kokoro, the on-device voice, reads English only; for another target language
Buddy says so and points to a cloud read-aloud model in Voice and speech. If no
voice is installed for an English result, the shared temporary warning explains
how to select or download one. Mixed-language source text can sound awkward in the target voice.
The floating **Scroll to bottom** arrow returns to the end of the card list. It
sits above the list's foot, and moves aside, to the end of the row or
just above it, when it would cover a card's delete, translate arrow, grip or
another of its buttons. While you drag or fling the list it hides, and it comes
back in its place as the list stops. Image
history saved by older versions also opens here, alongside text translations.
Image history keeps translated content and partial-batch warnings, but not
whole-image readiness failures or no-text/nothing-needed status messages.
After reopening, retry the image to check the current model and OCR setup.

## If something goes wrong

- *"Choose a model in the top bar first."*: choose a model at the top.
- *"No text found in the image."*: try a closer, sharper photo.
- *"This text is too long for the current model. Choose a model that handles longer text."*: choose a model with a larger input capacity; this applies to text, image and failed image-section requests.
