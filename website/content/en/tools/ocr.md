# OCR

OCR pulls the text out of a photo, screenshot or scanned page, so you can hear
it read aloud, copy it, save it or translate it. It keeps the pictures you read,
each with its text, so you can come back to them.

## Extract text

1. Tap the model name at the top to choose **PP-OCRv6 · On-device** or a vision
   model. The same picker contains both; Buddy remembers your choice.
2. **Choose image**, or **Take photo** on a device with a camera.
3. The picture gets a card at the bottom of the list, as Translate lists its
   images, the picture across the card. The list scrolls to it and stays on it
   while it is read; a card taller than the screen shows from its top. Scroll
   the list yourself and it stays where you put it; the next picture you add
   is followed again. When you open the tool again, it shows the newest card
   the same way, from its top when it is taller than the screen; the card
   that adds a picture is then below it. While the picture is read, a light
   sweeps down it, as in Translate; when your system is set to reduce motion,
   the picture dims and **Reading text** shows on it instead.
4. When it is read, each line found is outlined on the picture, and its text
   lies over the line, ready to select. Drag across the picture to select
   lines, in reading order (one column, then the next), or part of a line;
   double-click a word to select it. On a phone, press and hold a word, then
   drag the handles. **Ctrl+C** (**⌘C** on a Mac), or **Copy** in the menu that
   a right-click or a phone's selection shows, copies the selection: each
   paragraph as one paragraph, while a column of short labels keeps its lines.
   Tap the picture where nothing is selected to view it full screen.
5. **Detected text** (the page icon on top of the card) shows the text found,
   to read, select and copy: each paragraph or list item as one paragraph,
   blocks a blank line apart; a column of short labels, such as a menu or a
   sidebar, keeps its lines. The other round buttons act on the same text:
   **Read** reads it aloud, **Copy all** copies it and **Save** keeps it as a
   text file named with the date and time you save it. To translate it, copy
   what you need, all of it or a selection, and paste it into
   [Translate](translate.md). The on-device voice reads English only; for
   other languages choose a cloud read-aloud model in
   [Voice and speech](../settings/voice.md).
6. **Run again** on a card reads its picture again; **Delete** under it
   removes the card, with **Undo** for eight seconds.

A vision model reads the text but not where its lines are: its card shows the
picture without boxes, and the text under **Detected text**. Pictures read with
an older version of Buddy show their boxes after **Run again**.

If a card's picture file is gone, the card says *"This image is no longer
available."* Its text still opens, copies and saves, but the picture can't be
shown or read again, so **Run again** is grayed out. A picture Buddy can't
decode, such as a damaged download, shows the same notice in its place.

To read another picture, use **Choose image** (or **Take photo**) in the card
at the bottom of the list. Once you scroll up through older cards, the floating
**Scroll to bottom** arrow takes you back there, as in Translate: it sits
above the list's foot, moves aside when it would cover a card's
buttons, and hides while you drag or fling the list.

## History

Buddy keeps the 50 most recent pictures you read, with their text, the newest at
the bottom; when you read a 51st, the oldest goes, and its picture with it
unless something else uses it. If a picture can't be saved (for example,
when your storage is full), it is still read and shown, but its card won't
be kept after Buddy closes, and a warning in **Notifications** says so: copy
its text before you close Buddy. Backups carry this history and its pictures,
and Merge keeps your own cards first. **Search** (the magnifier at the top,
once you have read a picture) opens a search field above the cards and shows
only the cards whose text holds every word you type, in any order (see
[Getting started](../getting-started.md#searching-a-list)), and a card while
it is read, with its **Stop**: once read, it stays only if its new text
matches.
Reading a new picture clears the search. Press Escape, or **Search** again,
to close the field and clear the search. The field stays above the cards while
you scroll them; in a short window, such as a phone on its side, it scrolls
with them.

If on-device OCR finds no text and you have set a vision model for this
tool, **Try with ‹model›** reads this picture with it. The tool stays on
PP-OCRv6, so the next picture is read on your device; to read every picture
with the vision model, choose it at the top.

If on-device readiness is still being checked when you choose an image or take
a photo, a **Checking OCR…** spinner appears. It dismisses when done
and opens the requested picker if ready; otherwise Buddy shows the readiness
notice and remedy, or an error if the check failed.

Android, iPhone and iPad keep the image and photo pickers; file drops are not offered there.

On macOS, Windows and Linux, drag an image onto the **Choose image** area (the
card at the bottom of the list once you have read a picture) to read it in a
new card. Only that area highlights; dropping on a card or elsewhere cancels
silently. PNG, JPEG, GIF and WebP match the
picker. Buddy uses the first supported image from a multi-file drop. Unsupported
files and folders produce one temporary warning, not a saved notification;
real read/recognition failures remain errors. On-device recognition must be
ready before choosing or dropping. Your original file stays unchanged.

On the same computers, **Ctrl+V** (**⌘V** on a Mac) pastes a screenshot or
other picture from the clipboard, as if you had dropped it. In the Search box it
pastes text as usual. If the clipboard holds no picture, Buddy says so briefly.
An image file you copied in your file manager pastes as that file, as if you
had dropped it: of several, the first supported image is read, and other files
and folders are left out with one temporary warning.

## Choose a model

The model picker works like Lookup's. **PP-OCRv6 · On-device** comes
first, followed by your chat models that accept image input (not image-generation
models). The model you choose reads the next picture: no card is read again,
so nothing is sent and no reading is replaced. To read a card with it, use
**Run again** on that card.

| Model | How it works | Needs |
| --- | --- | --- |
| **PP-OCRv6 · On-device** | Reads the text on your device. Private and works offline. | The **PP-OCRv6** download (about 43 MB). Choose **Download PP-OCRv6 model** the first time. |
| **A vision model** | Sends the image to that model's provider. Often better with handwriting and unusual layouts. | A configured chat model with **Vision (image input)**. |

A vision model receives the picture with the details it holds, such as where
and when it was taken and with which camera; Buddy removes nothing, so check
what you send. On a computer, that is the picture exactly as you chose it. On a
phone, it is the copy the photo picker or camera makes, not the photo's own
file: the photo picker and camera scale a picture wider than 4096 px to
4096 px wide, and the copy may not keep every detail of the photo (on
Android, the photo picker removes its location). Buddy scales only pictures
over 8000 px on a side, to 8000 px on their longest side. Pictures over
3.75 MB (5 MB including base64) are re-encoded, a PNG as a PNG while that
fits and otherwise as high-quality JPEG, and reduced further only until they
fit; a picture Buddy fits goes without its details, such as where and when it
was taken. A GIF goes as a PNG of its first frame, since some models take no
GIF. On-device OCR sends nothing.

**Download PP-OCRv6 model** and **Download again** open **Settings → Providers &
models** at OCR; start the download there. During installation, this tool shows
read-only progress and **Open settings**, not a Stop button. Manage the download
in Settings.

## If something goes wrong

On-device PP-OCRv6 reads Korean with its own recognizer, but not Cyrillic,
Arabic, Thai, Devanagari or other scripts. For those images choose a vision
model from the model picker; this sends your image to that model's provider,
not to a local model. The on-device worker unloads after three minutes without
use.

Wide screenshots and tall pages are processed in overlapping sections, with
matching line boxes merged before reading the original image. You can also
choose a cropped sentence without splitting it into small pieces. While a
picture is read, its card's **Run again** becomes a circular **Stop**. It
cancels recognition and keeps the card, marked **Stopped**, with any text read
so far; **Run again** reads it again. A card read again keeps the text it had
until the new reading is in: if that reading fails or is stopped, the text
stays, with the error or **Stopped** above it. A screen reader says when a
picture has been read and, when its reading fails or a vision model stops
early, the red sentence above its picture. **Delete** cancels too and
removes the card. Reading another picture leaves the first to finish. Removing
the model also cancels active on-device recognition, as **Stop** does. A card
the missing model stopped loses its notice once the model is installed;
**Run again** reads it.

If a Vision result ends at the model's output limit or safety filter, a red line
above the card's picture says why. The partial text stays under **Detected
text**, with Read and Copy.
A new run clears the line; on-device OCR does not show it.
When the model explicitly reports that thinking used the output limit, this
line explains the thinking-limit case and directs you to **Settings → Providers
& models → Edit** for that model to raise its output token limit, even if no
text arrived.

- *"No text found in the image."*: try a sharper, closer photo; for a script
  on-device OCR cannot read, choose a vision model.
- If no vision model is selected, use the top model picker to choose a configured
  vision model or **PP-OCRv6 · On-device**: choose one, then **Run again**.
  Choosing one clears the card's instruction without reading the picture.
- On a Mac older than macOS 15.5, on-device OCR can't run, and a card read
  with **PP-OCRv6 · On-device** says so: use the top model picker to choose a
  configured vision model, then **Run again**. Choosing one clears the card's
  notice without reading the picture.
- If photo or camera access is denied, allow it for Buddy in your device's
  system settings and try again. The reminder is not saved as an error. If
  Screen Time or device management blocks the camera or the photo library on an
  iPhone or iPad, Buddy says so instead.
- *"This text is too long for the current model. Choose a model that handles longer text."*: select a model with a larger input capacity.
