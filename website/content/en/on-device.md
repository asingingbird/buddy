# On-device models

On-device models for voice and OCR run on your own device.
They're free, need no API key and work without a network connection: nothing
you say or scan is sent anywhere. In exchange, they take up disk space and use
your device's memory and processor.

Chat itself always uses a model from a [provider](providers.md). To chat
without the internet, run a local server such as Ollama or LM Studio and add
it as an OpenAI-compatible provider.

Download, remove and manage on-device models in **Settings → Providers &
models**.
Every on-device model carries the built-in **Local** tag and belongs to the
**On-device** provider, so **By tag → Local** or **By provider → On-device** in
a model picker lists them together. PP-OCRv6 shows the same tag in OCR's model
picker.

## Available models

### Voice input (speech-to-text) { #voice-input }

| Model | Download | Notes |
| --- | --- | --- |
| **SenseVoice** | 155 MB | Recommended default. Fast, with automatic detection of English, Chinese, Cantonese, Japanese and Korean. Push-to-talk only. FunASR Model License v1.1. |
| **Qwen3 ASR 0.6B** | about 840 MB | Accurate dictation in 30 languages and 22 Chinese dialects, including mixed speech. A little slower. |
| **Qwen3 ASR 1.7B** | 2.2 GB | Highest accuracy, in the same languages. Desktop only; needs more than 2.5 GB of memory. |

German voice input pins Qwen3 to German.

### Read-aloud (text-to-speech)

| Model | Download | Notes |
| --- | --- | --- |
| **Kokoro** | about 333 MB | Natural American English voices. American English only in Buddy; other languages need a cloud voice. |

Read-aloud skips code and formulas before deciding which language/script can
be spoken. It removes bold italics and nested emphasis marks before sending
words to a voice, and drops a lone `*` or `_` left over; a `*` inside a word,
as in `a*b`, stays.
English multiplication reads "times", also before a negative number, an amount
or a bracket (`5 * -2`, `3 * $4.50`, `2 * (3 + 4)`) and in `2×4`; identifiers
such as `file_name` read with a space.


### OCR { #ocr }

**PP-OCRv6** reads text from images for [OCR](tools/ocr.md) and image
translation, Korean included. It's about 43 MB. Download it under **Settings → Providers &
models → OCR models**; the OCR screen's download reminder opens that section.
Its eye-shaped **View details** button shows the name, size, license
(Apache-2.0), notes, package files and, when recorded, its storage path
(relative to the user data folder) and download source.
The row shows **Installed** once the model is ready.
An OCR package Buddy no longer offers, such as the PP-OCRv6 medium package
older versions downloaded, is listed below it under **Unused models on disk** as
**Replaced by PP-OCRv6**; Buddy no longer reads it and never deletes it for you.

## Downloads

Choose **Download** on a model. If a download stops, choose **Resume** to
continue where it stopped when the server supports it (otherwise it restarts
automatically), or **Discard partial download** to remove
the partial file. A model that fails its integrity check is marked as damaged;
choose **Download again** to repair it.
After reopening Buddy, an interrupted speech or OCR download offers these same
Resume and Discard actions, rather than staying busy. Retained bytes are kept
until you explicitly resume or discard them.

Click **Pause** to keep partial files, then **Resume** to continue. The red
circle **Stop** beside it fills as the model downloads and discards the partial
download; it asks for confirmation above 5%.
**Cancel** dismisses that confirmation without resuming a paused download or
stopping a running one.
If Pause is pressed during verification, unpacking or installation, that work finishes and
installs the model; the paused row becomes Installed and shows the usual notice.
If more of the model's files are still to download, the checked file is kept
and nothing more downloads until you click **Resume**.
Quitting still asks while that work runs; **Stop** still discards.
Full storage, an unwritable storage folder and a damaged download each show a
specific error with a way to retry, without displaying a local file path. A
download is damaged when its bytes or its size aren't the published ones, as
when a network answers with a sign-in page of its own: “The download was
damaged. Try again.” The copy kept in **Settings → Notifications** also says
you can choose another mirror in **Settings → General → Model downloads**;
its underlined “Settings → General” opens that page.


After downloading, every model shows **Installed**. Choose which speech models
to use in **Voice & speech**, not in the downloads list.

Models come from Buddy's mirrors. **Settings → General → Model downloads**
picks the faster one automatically; choose a mirror there if only one is
reachable from your network, or if a download from one keeps failing as
damaged.

Models are stored in your user data folder, not inside the app, so they
survive updates. Choose **Delete** on a model to free the space.

Models no longer in the catalog appear
under **Unused models on disk** with a **Delete** action. They are not used or
automatically removed.
The heading disappears when no unused rows remain, including while the last
deletion can be undone; Undo brings it back.
Deleting installed or unused models, and discarding partial downloads, offers
**Undo** for eight seconds. Owned work stops immediately; files and download
records remain intact until the pop-up closes without Undo. Undo does not start
another download or restart recognition.
The confirmation explains this window. Deletion says **Item deleted**; discarding
an interrupted download says **Partial download discarded**. A delayed failure
names the failed deletion or discard and restores the row for retry.
Installed and unused model deletion both ask with the model's name, such as
**Delete SenseVoice?**, explain the eight-second Undo window and later deletion
of downloaded files, and use **Delete**.
Screen-reader action labels name each model without changing visible labels:
for example **Download SenseVoice** or **Stop SenseVoice download**.

## Choose which models are used

- **Voice input and read-aloud**: in **Settings → Voice & speech**, open a
  model row and choose an installed model, listed with the cloud models.
  Choose STT models separately for Dictation and Live STT; read-aloud uses
  **Kokoro**. See [Voice and speech](settings/voice.md).
- **OCR**: tap the model name at the top of [OCR](tools/ocr.md). Choose
  **PP-OCRv6 · On-device** for private, offline recognition, or a configured
  vision model to send the image to its provider. This choice is remembered.
