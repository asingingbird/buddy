# Lookup

Lookup is an English–Chinese dictionary. It is under **Tools**; you can move it
onto the main bar in
[Settings → Navigation bar](../settings/index.md#navigation-bar).
In **Saved words**, tap Search in the top bar, next to the list or card view
button, to show a search field that filters the saved word text in either
view. Tap Search again, or press Escape in the field, to hide it and show all
saved words; filtering never unstars a word.

Type a word or phrase in either language, then tap **Look up**, the filled round
button beside the field. Dictionary
results include English and Chinese meanings, **Examples** and **Phrases**, with
UK and US pronunciation. Select a phrase under **Phrases** to look it up; one
too long for a line wraps between words instead of being cut.
AI-fallback entries use **Meaning** and **Etymology**.
The short search hint is **Word or phrase**; English and Chinese both work.
AI answers keep the headword in the card title and omit only an identical,
standalone opening paragraph, including previously saved answers. Definitions
and ordinary uses of the word are not removed.
If a lookup fails, its message and **Retry** sit in the middle of the page; in
a window too short for them, such as a phone on its side, they scroll into
view, as does the "Looking up" line. So do a Saved words card's message and
**Retry** when the card can't load.
If the model cannot fit the request, Lookup says *"This text is too long for the
current model. Choose a model that handles longer text."* Choose a model with
a larger input capacity.

Before you type, the **Recently looked up** card lists your last 12 dictionary
lookups, the words the dictionary found (a word only the Lookup model could
answer isn't listed); select one to look it up again. A phrase wider than
the card wraps between words instead of being cut. With a Lookup model
chosen, that can still ask the model: for the word's **Forms & synonyms** when
none are kept for it, and for the whole entry, with web search, when the
dictionary can't be reached and the word is no longer cached. The card's
pencil (**Edit recently looked up**) opens them in a sheet: drag a word to
reorder it, pin it to keep it first, or remove it. A
pinned word carries a small pin in its corner and is never pushed out by newer
lookups. Removing or unpinning shows **Undo**.

The model picker in the top bar defaults to **Dictionary only**. This option is always first
in the main model list, above any models you pinned, but is not included in **By provider**, **By tag** or
**Recently added**. Selecting it clears the saved Lookup model choice. In this
mode, Lookup uses only cached entries and the dictionary services (Youdao / Free
Dictionary); a missing entry shows a plain not-found message. It makes no model
requests, hides **Forms & synonyms** and **Sentence of the day**, and disables
AI enrichment in **Saved words**. Previously saved content is not deleted.

Choose a chat model to enable AI again. For rarer words without a dictionary
entry, Lookup asks that model with web search. Each new dictionary word can
also be sent to it for **Forms & synonyms**. This uses the provider's network
service and may incur charges; a cached result avoids another request.
**Sentence of the day** has its own on/off switch and requires a Lookup model.

During Forms & synonyms, Sentence of the day or Saved words enrichment, the
card header's refresh icon becomes a same-sized red circular **Stop** and returns
when the request ends. After **Stop**, the Forms & synonyms card says
**Stopped**. AI fallback answers have the same refresh/Stop slot in
their headword header; refresh retries the lookup. The page-flip book shows
progress only and is not clickable; when your system is set to reduce motion,
the book stays open with no page turning. Dictionary entry fetches, including
Saved words card loads, show progress only and are canceled by a new request;
leaving Lookup doesn't cancel an entry fetch, though closing a Saved words card
ends its load. The main **Look up** button remains available for your next word.
An AI answer that stopped at the model's output limit, or that the provider's
safety filter blocked, says so in red under its card, as Translate, Scribe and
OCR do; with no words at all, that line is all it shows.

Once an AI answer is complete, **Copy** and **Read** sit beneath it. Copy
copies the answer without its citation numbers. Read reads it aloud in the
language Buddy detects and becomes **Stop** while it reads. The on-device voice
reads English only; for Chinese and other languages choose a cloud read-aloud
model in [Voice and speech](../settings/voice.md). Dictionary entries' **UK**
and **US** buttons play the dictionary's recorded pronunciation instead.
**Report** (the flag) beside them says which model and provider wrote the
answer, as under a Chat reply, and **Hide result** puts *"You hid this result
on this device."* in its place, without the answer's searches and sources;
**Show** brings it back. If the word is saved with that answer, the saved
answer is hidden too, and starring a hidden answer saves it hidden. Your next
lookup shows its own answer.

**Sentence of the day** and **Forms & synonyms** have a Report too, under the
sentence and under the block: it says which model wrote them, and **Hide
result** puts *"You hid this result on this device."* in their place, with
**Show**. A hidden sentence stays hidden for the day and after a restart; a
new sentence shows. A hidden Forms & synonyms block stays hidden the next time
you look the word up, and in Saved words if the word is starred, until you
tap Show or ask the model again. After a backup is restored, a hidden sentence
stays hidden, and so does the block saved with a starred word, on another
device too. A word you only looked up keeps its hidden block on this device
alone: restored on another device, its next lookup asks for a new block,
which shows.
Under the sentence, **Copy** and **Read** come before its Report: Copy copies
the English line and its Chinese translation, and Read reads the English line
and becomes **Stop** while it reads.

Star a word to keep it in **Saved words**.
Saved timestamps, like History and Notifications, show relative time for less
than seven days, then the date as YYYY-MM-DD.
Removing a saved word keeps the list's scroll position. In card view, a retained
word stays selected; removing the current word shows its neighbor. Closing the
Undo pop-up does not reset the deck or list. Undo puts the word back without
reloading the cards after it that you have already opened.
In a short window, such as a phone on its side, the "1 / 3" count in card view
is hidden; the arrows still turn the cards. With Search open there, card view
scrolls as one page: swipe up on the card to move the search field out of the
way first, then the card scrolls; swipe down at the card's top to bring the
field back.
In card view, a saved AI answer is titled with its word and star, as in Lookup;
tap the star to unstar it. Its sources' links are not saved with it, so it
is shown without its citation numbers, as Lookup's Copy takes it; a number in
brackets that isn't one of its sources, such as the 1 in values[1], stays, as
it did in Lookup. **Copy**, **Read** and **Report** sit under a
saved answer too, as under Lookup's: Copy copies it as shown, and Read reads it
in the language Buddy detects. A hidden one shows *"You hid this result
on this device."* with **Show** instead; it stays hidden after a backup is
restored. Hiding or showing it there does the same to that answer on Lookup's
page if Lookup still shows it or its back arrow returns to it. A saved word's
**Forms & synonyms** has no Report in Saved words; a block you hid in Lookup
shows the same line there, and **Show** there shows it in Lookup too.

The final **Sources** section identifies the dictionary providers actually used:
Youdao, Collins learner senses via Youdao, or Free Dictionary API supplements.
Entry source pages and licenses are kept with cached and saved structured words.
AI replies retain their in-context citation anchors and list the actual cited
pages last, without claiming the model is a data source or that its generation
time is data freshness. Unknown dictionary dates/licenses are not invented.
Sources are deduplicated underlined provider/citation links, with known
licenses attached to their provider as one unit, not contribution or date rows.
AI cards show the headword and retain numbered citation links. Each opens in
your browser; Saved words uses the same footer last.
The idle quotation keeps its original, explicitly unverified attribution.
