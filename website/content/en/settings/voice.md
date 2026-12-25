# Voice and speech

Voice input turns what you say into text; read-aloud speaks replies. Both are
set up in **Settings → Voice & speech**, and each can use an on-device model or
a cloud provider.

Open any model row to choose from one list of the installed on-device models
and your cloud models. Each row shows the model's name, its provider
(**On-device** for downloaded models) and its tags, which Buddy assigns by
itself: **Local** for on-device models, **STT** or **TTS** for the
kind of model, and **Live** or **Batch** for the modes a speech-recognition
model supports. Search, **By provider** and **By tag** work as in every other
model picker. Download on-device models in **Settings → Providers & models**.
Installed models remain available after a Replace restore from a backup without
their local model rows.
Selected model values also use **Model · Provider**, for example **Nova 3 ·
Deepgram** or **SenseVoice · On-device**. Voice-detail help uses the model's
readable name; API identifiers appear only in technical model settings.

## Voice input (speech-to-text)

- **Dictation model**: turns a recording into text after you stop talking.
  Most accurate.
- **Live STT model**: shows text as you speak, for models that support
  streaming.
- **Recognition language**: the language you'll speak. Speech recognition
  can't always tell, so pick the one you use. SenseVoice can detect it
  automatically. With **Auto-detect**, a cloud model detects it too, and
  Deepgram uses its multilingual mode (55 languages on nova-3, English and
  Spanish on nova-2; older Deepgram models refuse it and say they can't detect
  the language on their own, so pick a language or a newer model there).
  Tap the current value's dropdown pill to choose from six recognition options.

For Dictation and Live STT, choose an installed on-device speech-recognition
model independently. The current on-device models process complete recordings,
so Live uses the chosen model after you stop talking rather than streaming
partial text. Without a Live choice, it falls back to the Dictation route.
Languages outside SenseVoice's range automatically use an installed Qwen3 model.
The free choices are listed under [On-device models](../on-device.md#voice-input).
Buddy asks for microphone access the first time.
German voice input pins an installed Qwen3 recognizer to German rather than
leaving it to automatic detection.


In Chat, Draw and the Workshop, the mic shows a spinning circle while the
recognizer loads or connects, labeled **Warming up…**, then a wave when ready.
An on-device recognizer or voice that hasn't been used for three minutes
unloads to free memory, never during a call; a call you paused (left the Call
tab without ending it) keeps them for three minutes only, so resuming it after
that shows **Warming up…** on the call's circle for a few seconds. The next use
loads it again under **Warming up…**, keeping what you say meanwhile.
Buddy starts capture as soon as microphone permission and the platform device
allow it, buffering early speech for both on-device and cloud recognition.
Speech before the OS supplies audio cannot be recovered. **Pause** and **Stop**
stay available during warming: Pause excludes new audio; Stop ends capture and
transcribes the buffered words.

Tapping voice input in Chat, Draw or Translate, or starting a call without
an installed input model, shows the same eight-second top warning. Tapping it
opens the notification center, where the one saved warning's underlined
“Download a free on-device model” opens speech models in Providers & models,
also after the toast is gone, without starting a transfer; choose and download
a model on that page.

## Read-aloud (text-to-speech)

- **Read-aloud model**: the voice engine.
- **Voice**: the speaker.
- **Speaking speed**: how fast it reads.

Paired bold/italic/strikethrough markers are not spoken, and neither is a lone
`*` or `_` left over, though a `*` inside a word, as in `a*b`, stays. Formulas
are skipped, as code and tables are.
Multiplication such as `12 * 4` reads as “12 times 4” in English and keeps “×”
in other languages, also before a negative number, an amount or a bracket
(`5 * -2`, `3 * $4.50`, `2 * (3 + 4)`) and in `2×4`.
An underscore within an identifier becomes a space: `file_name` reads “file name”.
A mark escaped with a backslash is read as the reply shows it, without the
backslash: `5 \* 3` reads “5 times 3” and `snake\_case` “snake case”.
A link is read by its text, however long its address.
Kokoro reads every digit written after a decimal point: `3.10` reads “three
point one zero”, not “three point one”.

If **Dictation model**, **Live STT model**, **Read-aloud model**, **Voice**
(here or on a call's **Voice** tab), **Speaking speed** or **Recognition
language** can't be saved, it stays on what Buddy has stored and *"Could not
save the setting."* appears; the message stays in **Notifications**.

If you delete the cloud read-aloud model you chose, read-aloud goes back to the
on-device voice: **Read-aloud model** shows **On-device**, and **Voice** offers
the on-device voices (without Kokoro installed, there is no **Voice** row).

Read-aloud detects the language of each message by itself. **Kokoro ·
On-device** reads English in American English voices.

The on-device voice reads only English. To hear other languages, such as
Chinese, German, Spanish or Japanese, choose a cloud read-aloud model. If you
ask Kokoro to read another language, or English text that contains another
script (Chinese characters, for example), Buddy doesn't read it. It says that
Kokoro reads English only; tapping the warning opens the notification center,
where its underlined link opens this page.
The warning appears again on every Read, and with auto-read on in Chat, for
every reply it reads aloud. In Call, Kokoro reads a turn's English sentences
and skips only the others: **Read** and **Hear again** warn on every tap, and
during a call the first skipped sentence warns once for that call.
The read-aloud model also decides Call's languages: with Kokoro, Call's
**Options → Language** offers English alone; with a cloud read-aloud model it
offers **Auto-detect** and other languages (see [Call](../tools/call.md)).

If a cloud voice can't fetch a sentence (a time-out, a dropped connection, a
busy or failing server), Buddy asks for it once more after a moment, so a
passing problem usually goes unnoticed. If the sentence is still missing, the
rest is read and then *"Some sentences couldn't be read aloud."* appears and
stays in **Notifications**; the text is still on screen. This holds in Chat,
Translate and Call, and for the rare sentence the on-device voice can't
produce.

On Android, music or a podcast that is playing gets quieter while Buddy reads
aloud and comes back after the read. If another app starts playing during a
read, the read ends, as **Stop** ends it.

How the language is detected: only what is read aloud counts, so code,
formulas, link addresses, markup and tables are skipped first. The writing
system then decides
(Chinese, Japanese, Korean, Hindi and so on). Text in the Latin alphabet is
compared with about 55 languages once it has at least 30 letters; English is
kept when it scores nearly as well as the best guess and the text has common
English words such as "the", "and" or "you", or, however it scores, when at
least two of its words are common English words and they make up most of the
words that count. A word Buddy doesn't know, such as a name, a dish, a brand or
a word of another language, counts for neither side, because Kokoro reads it
anyway (spelling it out if its dictionary doesn't have it). So an English menu,
sign or reply with a few such words ("Crème Brûlée / Chocolate Mousse / Lemon
Tart", "Airport Shuttles / Hotel Lounges / Taxi Rank", "Meet me at Schloss
Neuschwanstein, near Füssen.") is read as English. Only words known to be
another language's count against English: its small words ("le", "und",
"het", "och", "dengan") and common sign words ("Ausgang", "Piscina",
"Toilettes"). A text marked foreign only by its sign words or accented words,
with no small words ("Hotel Central / Restaurant / Tiefgarage", "Hola, ¿cómo
estás? Me alegra mucho verte hoy."), gives too little to tell which language it
is, so the notice says "Kokoro can't read this language". When the
comparison already names English, a foreign sentence is read as English (some
Vietnamese typed without accents, and now and then a short French, Swedish or
German sentence); so, now and then, is a short foreign sentence with few words
Buddy knows, even when the comparison doesn't name English ("Letzten Winter
lag hier viel Schnee."). English made mostly of rare or technical words,
or a short label or word list with fewer than two common English words
("Departures / Gates A1 - A20 / Passport Control", "Vocabulary: borrow, lend,
owe, refund, receipt"), can be taken for another language. The other way
round, a foreign sign made of words English shares and words Buddy doesn't
know ("Hotel Restaurant / Lounge / Fietsenstalling / Lift") is read as English:
Kokoro reads it with English pronunciation, with no notice.
A shorter message,
such as "¡Hola!", is too little to tell apart, so Kokoro reads it as English and
may mispronounce it. One exception: if a cloud voice last read a Chat reply
Buddy took for Spanish, French, Italian or Portuguese and you then switch to
Kokoro, short Latin-alphabet text keeps that language, so Kokoro declines it
with the English-only notice until it next reads a longer English reply in
Chat. A reply marked only by its sign words or accented words, such as the
"Hola" sentence above, names no language, so it leaves no exception.
Detection only matters for Kokoro: a cloud voice gets the text without it.

## Cloud speech (optional)

To use a cloud provider for either:

1. In **Settings → Providers & models**, choose **Add cloud provider**.
2. Pick the **Vendor**: OpenAI, ElevenLabs or Deepgram.
3. Enter a **Display name**, check the **Base URL** (change it for a compatible
   service), then enter your **API key**.
   Use **Test connection** before saving; it becomes an outlined red **Stop** in place to cancel only that test.
4. Add models to it with **Add speech model to…**, choosing **STT** or
   **TTS** as the model type. If the model can't be saved, the dialog stays
   open with everything you entered, under the error message, so you can try
   again.
5. Return to **Voice & speech**, open the desired model row and select the
   model. Dictation offers **Batch** models; Live offers **Live** models.
   Models with an unknown mode, tagged neither, remain available in both.

Each speaker shows its whole name, on more lines when it is long; the chosen
one is filled and checked.
When adding or editing a speaker, choose **Gender** from the in-place dropdown.
Save the speaker, then save the model to keep the change. **Edit speakers**
(the pencil) opens the speakers in a sheet: drag a speaker to reorder it, pin
it to keep it first, select its name to edit it, remove it, or add one. These
changes work the same way: **Save** on the model keeps them, **Cancel** leaves
the speakers as they were.

Leaving Base URL empty for a selected first-party speech vendor uses its official
address. A custom compatible provider without a selected speech vendor has no
default destination: an empty address fails when used, without sending its key
to another service. Setup failures end listening with an error instead of leaving
the session waiting.
OpenAI-compatible and ElevenLabs batch dictation upload speech in pieces at
pauses and retain at most ten minutes of speech audio; silence is dropped.
If a provider permanently refuses a piece after some words have been heard
(for example a revoked key or used-up quota), the microphone stops immediately:
Chat keeps those words and shows the usual error. Call shows the error and
stops without answering that incomplete turn. A piece that fails otherwise
(throttling, a server failure, a time-out or a dropped connection) is uploaded
once more after a short wait; if it fails again, the microphone stops the same
way, so no words you said are lost without a sign.


For read-aloud voices, **Import top voices** adds the provider's recommended
voices, or **Browse voices** lets you pick. With Deepgram, the voice is part
of the model, for example **Aura 2 Zeus**.

An OpenAI-compatible provider can serve both OpenAI TTS models and Gemini TTS
models, and each family rejects the other's voices. If you change a model's
**API name** from one family to the other, saving removes its speakers, its
chosen voice and its Call voice, including voices imported in that same dialog.
Open the model again to import voices for the new model.

While **Import top voices** is loading, its icon becomes a red circle **Stop**
in place. **Browse voices** shows a red circle **Stop** in its loading sheet; dismissing
that sheet also cancels its request. After **Stop** the sheet stays open with
**Stopped** and **Retry**; a list that fails to load shows the error with
**Retry**, and a filter that matches no voice shows **No matches**. Closing the
model editor cancels any pending voice fetch. Canceled work adds no speakers
and shows no failure notice.

## Unused speech models

**Settings → Providers & models** lists unused speech-model files when present.
Delete asks for confirmation with the shared red Delete button, then offers
**Undo** for eight seconds. The files remain until that pop-up closes without
Undo. If deletion fails, an error is reported and the row returns for retry.
