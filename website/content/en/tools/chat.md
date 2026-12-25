# Chat

Chat is where you talk to a model. Replies stream in as they're written.

## Start a conversation

1. Choose the model name at the top and pick a model.
2. Type in **Ask anything…** and use the send shortcut shown in Settings → General,
   or tap Send. Enter and your selected modifier follow that setting.

If no model is configured, **Providers & models** opens Settings → Providers & models.
The setup instructions scroll if the keyboard leaves too little room.

When the window leaves less than three lines of the conversation above the
message box (a phone on its side, large text or an open keyboard), the
conversation and the message box scroll together as one page. It opens at the
message box; scroll up to read. Search, Outline and **Scroll to latest message**
work as usual. A chat not started yet shows its greeting (or, with no model, the
**Providers & models** button) just above the message box in that page.

The top bar shows History, New chat, Incognito, Read, Search and Outline.
In narrow windows, Incognito moves below History and Read below Outline, with
the model picker between them.
In a short window such as a phone on its side, the model picker's row and, if
needed, the top bar fold away while the keyboard is open, or while an open
Search leaves no room for a line of the conversation, and return when the
keyboard or Search closes; with the top bar folded, Search has its own Close.
Before a chat starts, while there is no model, the model picker's row also
folds where the room above the message box can't show the setup's
**Providers & models** button whole, so the button sits just above the box;
the row returns once a model is added or the window has room.

**New chat** starts a fresh conversation. **History** lists your past ones;
open one to continue it where you left off. Each row's Open, Rename and
Delete name the conversation they act on (“Delete Spanish verbs”), as a
screen reader reads them.
The wider panel leaves a strip of the conversation visible; tap outside the
panel to dismiss it.
Chinese History titles keep your chosen text size and show every character,
using more lines when needed. English titles still stop at two lines, and the
line underneath keeps its rules; fewer items fit and short windows need scrolling.

History search finds text inside messages as well as titles, in every version
of a reply: a word only in a version you aren't showing still finds the chat,
which opens on the version you last chose. Deleting a history
row offers **Undo** for eight seconds; after that the conversation and its
unshared images, files and recordings are permanently removed.
This is the same eight-second window used by all action toasts, not a shorter
History-only timeout.
Pending deletions stay hidden even if you close and reopen History.
Delete stops that chat's running reply and title request immediately, including
when it is replying in the background. **Undo** restores the chat with its
partial reply marked **Stopped**; **Continue** resumes it.

## Reply actions and versions

Use the actions below a reply to copy it, read it aloud or share it. On a narrow
phone, buttons that don't fit on one line continue on a second line.
**Copy** on a reply that was cut short copies the line the chat shows under
it too, after a blank line: **Stopped**, or the reply's own error line (the
token-limit or safety-filter note, or whatever error ended it), so whoever
gets the text can tell it is unfinished.
**Retry** asks for another reply to the same prompt. A reply that ends with
nothing in it says *The model returned no reply.* in red; it is kept, so its
**Retry** is still there after a restart. The version arrows let you
switch between saved replies; the selected version is used when you continue.
While replying, Send becomes a red circular **Stop** in the same slot. **Stop**
ends only the reply in the open chat and keeps its partial text; Send returns afterwards.
**Continue** on an incomplete reply requests the missing continuation without
resending your prompt or adding a duplicate reply.
Continue appears only when there is visible partial text, and uses a distinct resume icon.
Retry or Continue under an earlier reply keeps your reading position while the
new version streams in place. Sending, and retrying or continuing the last reply,
still follow the end. While this chat is replying, earlier replies keep Copy,
Read, Share and Report, but Retry, Continue and **Continue in a new chat
with a summary** hide until the reply finishes or is stopped.

**Report** (the flag) under a reply says which model and provider wrote it.
Buddy's developer neither creates nor receives what models return, so the
report goes to that provider: **Report to…** opens its own form or email when
Buddy knows one; otherwise check the provider's website. If you have since
removed the model, it says so and names its provider; if you removed the
provider, it says so, with nothing left to report to. If Buddy didn't record
which model wrote it (a reply from an older version of Buddy), it says so; if
you know which provider it was, report it on its website. If no app can open the
form, Buddy says *"No app is set up to open that."*; if no email app is set up,
it names the address instead, so you can write to it from any mail account
(the message stays in **Settings → Notifications**). **Hide reply** puts
*"You hid this reply on this device."* in its place; **Show** brings it back.
A hidden reply stays saved on this device, but Buddy treats it as gone from the
chat: later messages, **Retry** and **Continue in a new chat with a summary**
leave it out of what they send to the model, so the model no longer sees what
it said there, **Improve from this chat** and Workshop's **Attach a
session…** leave it out of the chat they bring to Workshop, and Search
doesn't count it.
After **Show**, they include it again
and Search counts it. A hidden reply is left out of Share and stays hidden after
a backup is restored. History's search still finds the chat by the hidden
reply's words.
Hiding a reply stops its read-aloud, but a read of another reply continues.
Hide and Show are saved for replies already stored before Incognito was turned
on; replies written in Incognito remain unsaved.

On a computer, Tab reaches each link and numbered source in a reply, in
reading order, and draws a ring around the one you are on; Enter or Space
opens it, as a click does.

If no app on your device can open a link in a reply, Buddy says *"No app is
set up to open that."*; for an email link it names the address instead, so
you can write to it from any mail account.

New saved failures follow the current interface language when reopened, copied
or shared. Older diagnostic sentences remain unchanged so their detail is not lost.

Chinese replies that mention a Japanese word keep Chinese paragraph glyphs, and
so does a Chinese reply that introduces a list of Japanese words, its Chinese
meanings included. Buddy uses document and local language evidence rather than
treating any kana as a Japanese reply. A Japanese reply keeps Japanese shaping
throughout, including kanji-only table cells, headings, labels, dates and short
lines (a short Chinese line inside it follows suit), across emphasis and search
highlights; mixed quotations and punctuation separate local language runs.
A colon introduction counts as Chinese when it has 是, 们 or 們, 这 or 這, 吗 or
嗎, 呢 or 吧, or a Simplified-only letter; 是 inside the Japanese words 是正,
是非, 是認 and 国是 doesn't count, so a Japanese label such as “是正勧告対応手順：”
keeps Japanese glyphs. Colon introductions also count Traditional forms that modern Japanese writes another way (說嗎產眾歷歲擊辦啟幫錄會學對實關來國點體當經與樣應讓聽參) and the word 日語, so “日語中常見的問候方式如下：” keeps its reply Chinese.
The same holds when the colon sits inside bold text or before a citation
number, as in “以下是常用的日語問候：[1]”.
This bounded list is not a complete language detector: a Traditional
introduction with none of these letters, such as “常見問候語整理：”, reads as
a label, and the reply that lists Japanese words under it takes Japanese glyphs throughout,
its Chinese meanings included, while a Japanese label in old forms
(“國學院大學…：”) reads as Chinese. Rare Japanese quotations can remain ambiguous too.

## Replies in the background

Opening History, New chat or another search result does not stop a saved chat's reply.
Several chats can reply at once; each complete reply is saved after its own
prompt. Reopen a chat to watch its reply live again. Changing agents affects
the next turn, not the reply already being generated.
Reopening History keeps your current global options and validates the saved model;
it does not restore stale options or turn incognito back on.

Desktop replies keep streaming when the window loses focus or is minimized.
Android uses a low-priority “Buddy is still working” foreground notification
while replies, or pictures in Draw and Translate, are being made. On iPhone
and iPad, Buddy requests background time, but iOS decides its duration and can
suspend a long reply. Partial text is
checkpointed and marked incomplete; return to the chat and tap **Continue**.
Incognito chats remain unsaved; leaving one for New chat or History stops its
reply because it cannot be reopened. A failed History load keeps the current
chat and its attachments. Force-quitting or losing the network cannot guarantee completion.
Whether a running reply is saved is fixed when its turn starts. Changing the
Incognito switch during that reply does not change whether leaving stops it.
A failed History load refreshes the current reply's progress and final text,
without reverting options changed during the load.



## Options bar

The row above the model name holds the options for the next reply. Tap it to
open grouped cards: the agent, with **Skills** and **MCP servers** under it in
its card, then generation controls and switches. In the row, their counts
follow the agent's light. With no
model chosen, the row holds only the agent and a tap opens **Choose agent**
directly; a screen reader reads the agent's name (such as "No agent") with the
hint "Choose agent". With a model, a screen reader reads the row, or on a
narrow screen the button it folds into, as "Model settings", collapsed, or
expanded while the options are open; Draw's and the Workshop's do the same.

| Option | What it does |
| --- | --- |
| **Agent** (robot icon) | Runs the chat under a saved instruction. Green light: an agent is on. See [Agents](agents.md). |
| **Skills** (graduation cap icon) | Which skills from your library are sent with every message in this chat; the bar shows how many are on. Under the agent, also while your library is empty (**Off**, 0 in the bar). Saved with the chat. See [Skills](#skills). |
| **MCP servers** | Which of your [MCP servers](../settings/mcp-servers.md) the model may use in this chat; the bar shows how many are on. Under Skills, also before you add a server (**Off**, 0 in the bar). Its default is remembered across chats. See [MCP servers](#mcp-tools). |
| **Keep context** | When on, the model sees the earlier messages. Turn it off to ask one-off questions. |
| **Reasoning effort** | How hard the model thinks before answering. The dropdown offers **Auto** for the provider default, followed only by the model's supported levels. Unsupported levels are not listed. |
| **Temperature** | How varied the replies are. Lower is more focused; higher is more creative. |
| **Web access** | Lets the model search the web and read public pages, including links you send and search results. Set up search engines in [Settings → Web access](../settings/web-search.md); reading pages needs no key. Its default is remembered across chats. |

An option the current model doesn't support is shown grayed out, for example
*Reasoning effort (not supported by this model)*. Which options a model supports
comes from its [capabilities](../providers.md#capabilities).
If a remembered effort is unsupported by the selected model, the bar and dropdown
show the supported tier used for the request, without an extra fallback badge;
the saved preference is unchanged.
**Min** routes to **Low** whenever minimal is unavailable, or to the lowest higher tier if Low is unavailable too. This also applies to saved agent settings and learned model restrictions.

To edit agents, open **Choose agent** and use its header's management action to
open **Settings → Agents**, then choose the agent to edit. There is no direct Edit
action for the selected agent in this panel. Once the chat has messages (and
isn't Incognito), the **Choose agent** header also has **Improve from this
chat** (the Workshop's handyman icon) beside New agent and Agents: it closes the panel and
switches to the [Workshop](workshop.md) on the selected agent with this
conversation as evidence; Back returns to Chat. After
you change an option the agent sets, a **Reset to agent** button (the circular
arrow) appears at the end of the agent's row; it restores the agent's preset.
These actions belong to Chat, not Draw or Workshop.

When a provider rejects an optional setting, Buddy's warning names your model
and the setting in the interface language. Run **Auto-detect** for that model
to clear the learned override and check its current support again.
**Auto** announces its selected state to screen readers. After scrolling back,
**Scroll to latest message** returns to the newest reply and resumes following.
It hides while the conversation has no room for it and two lines at your
current text size, and returns when there is room again. You can still scroll
to the end while it is hidden.


## Attachments

Choose **+** (**Add attachment**) to add:

- **Photo** or **Camera**: images, for models with vision support.
- **File**: text files (TXT, MD, CSV, JSON) for any model, sent as text; PDFs,
  for models with document support; and videos, for models with document and
  video support.

Android, iPhone and iPad keep the attachment pickers; file drops are not offered there.

On macOS, Windows and Linux, you can also drag one or several files from your
file manager onto the message input. Only the input box highlights; dropping
on a user/model message card or elsewhere cancels silently without adding files.
They become pending attachments, just like **+**; dropping does not send them.
While a reply is streaming you can still choose **+** or drop files, so the next
message is ready when the reply ends; with no model set up, the input takes no
drops.
On the same computers, **Ctrl+V** (**⌘V** on a Mac) in the message input pastes
a screenshot or other picture from the clipboard as a pending photo, as if you
had dropped it. Text on the clipboard still pastes as text. With only a picture
on the clipboard, **Paste** in the input's right-click menu adds it the same
way. Files you copied in your file manager paste as if you had dropped them,
with the keys or with **Paste** in that menu, each as a pending attachment, not
as its name: an image (PNG, JPEG, GIF or WebP) as a pending photo, and other
files with the same formats and size limits as a drop. A folder, or a file a
drop doesn't take, shows the same warning as dropping it.
A JPEG, PNG or WebP picture of at most 2048 px and 3.75 MB goes to the model
as you chose it. Any other picture (a larger one, as most camera photos are,
or a GIF) is resized to at most 2048 px and converted to JPEG (10 MB maximum after conversion; desktop
source files up to 32 MB), without its details, such as where and when it was
taken and with which camera; to send a photo with them, attach a JPEG, PNG or
WebP of at most 2048 px and 3.75 MB. A converted photo keeps only its color
profile, so its colors look as they did. On a phone, Buddy gets the
photo itself from the photo library or the camera, not a smaller copy, so one
within those limits goes with its details; a HEIC photo, as iPhones save them, becomes a JPEG the
same way, without its details. On Android, the photo picker (**Photo**) removes a photo's location
before Buddy gets it: to send a photo with its location, choose it with
**File**, which on Android lists pictures too and adds them as photos. The
location goes only with a photo sent as it is, within those limits, so not
with a larger one, as most camera photos are. Buddy sends what you attach as it is and removes nothing from it:
pictures, videos and PDFs go with the details they hold, such as where and
when a photo was taken or a video recorded and who wrote a document, so check
what you attach.
If a photo, PDF or video is refused because the model lacks image (vision),
document or video support, Buddy names that capability and asks you to select a
model with it before checking the file's size or content. Text files need no
document support: they go to every model as text.
PDF, TXT, MD, CSV and JSON files have a 20 MB limit. MP4, MOV and WebM video
needs video support and must fit 10 MB. Unsupported files show the same reminder
as the attachment picker, and so does a picture Buddy can't read, such as a HEIC
or a damaged picture, on a computer; on a phone, the phone makes a JPEG of it, as
it does of a HEIC, and the reminder shows only when the phone can't read it
either. The other files you picked with it are still added. On an iPhone or
iPad, a photo that can't be loaded, such as one kept only in iCloud while you
are offline, is left out, and once the others are added Buddy says how many:
*1 photo couldn't be loaded.* After you switch
models, earlier text files still go along; earlier photos, PDFs and videos go
only to a model that reads them. The
original files are not changed or removed.
A turn containing only omitted attachments sends the model-facing text
`[Attachments omitted]`. If a provider refuses a turn for its attachments,
including its combined payload size, later turns leave those files out. If the
refused turn has no files of its own, they leave out only the earlier files
that request carried. The original attachments stay in the conversation.
If photo or camera access is denied, allow it for Buddy in your device's system
settings and try again. The reminder is not saved as an error. If Screen Time or
device management blocks the camera or the photo library on an iPhone or iPad,
Buddy says so instead.

On Android, if your phone closes Buddy in the background while the camera or
the photo picker is open, the photo you take or pick is not lost: when Buddy
opens again, it goes where it was going, this chat's message box (in the
Workshop, Draw, OCR and Translate, theirs). If that place is gone, such as an
Incognito chat, which ends when Buddy closes, Buddy says *"A photo taken while
Android closed Buddy couldn't be added."*

While a photo is being added, the message box shows a tile with a turning ring
in its place, and **Send** waits until the photo is added (or refused), so the
message never goes without it. On Android the photo picker hands photos over
only once it has them all, so until then one tile stands for them, and then
there is one for each photo.

Before sending an image, you can **Annotate** it: draw on it to point at the
part you're asking about.

## Voice

While recording, a blue dancing wave stays in the microphone's slot. The panel
above the input has **Pause**, **Language** and a red circular **Stop**. Pause
freezes the wave and keeps the
transcript; Stop ends capture and finishes transcription. Before recording
starts or during final transcription, a circular Stop in the mic slot cancels
that pending work. While a reply is read aloud, its read-aloud action and the
top-bar voice action become small circular Stops; either ends playback and
restores the original action.

While dictating, the globe button opens a language menu above the controls.
Capture pauses while it is open; selecting saves the recognition language.
On-device dictation applies the choice to the current session; cloud dictation
keeps its starting language and uses the new choice on the next dictation
session. Closing resumes capture unless you had already paused. Choosing a
language does not put focus back in the message box, so a phone keyboard stays
down; when you opened the menu from the keyboard, focus returns to the globe
button. Leaving the screen ends dictation, even while the menu is open.

- **Voice input**: choose the microphone and speak; your words are typed into
  the message box. A reply being read aloud stops first, as its Stop does, so
  the microphone never hears Buddy. Until you stop the microphone nothing is
  read aloud: a reply's read-aloud action does nothing, and auto-read leaves
  a reply that finishes meanwhile unread.
- **Read-aloud**: read a reply aloud, or turn on auto-read so every new reply is
  read as it arrives.

Both use the models chosen in [Voice and speech](../settings/voice.md).
Kokoro, the on-device voice, reads English only: for a reply in another
language Buddy doesn't read it and its pop-up names the language, for example
"Kokoro can't read Chinese. Choose a cloud read-aloud model."; **Settings →
Notifications** keeps the full warning, which links to the page. To hear other
languages, choose a cloud read-aloud model in
Voice and speech.

## Reasoning

For models that show their thinking, **Show reasoning** expands it above the
reply.

Gemini reasoning models return thought summaries, not their private raw thoughts.
Buddy includes thinking tokens in completion usage. Unsupported effort tiers
use the nearest supported tier: for example, **Min** uses **Low** on Gemini 4
and Gemini 3.1 Pro. These models cannot fully turn thinking off, so automatic
titles use their lowest supported tier.

Gemini 2.5 Flash and Flash-Lite offer **Low**, **Med** and **High**: **High**
already asks for the most thinking they take. Gemini 2.5 Pro offers **Low**,
**Med**, **High** and **Max**. A saved **XHigh** or **Max** reads and runs as
**High** on 2.5 Flash and Flash-Lite, and a saved **XHigh** as **Max** on
2.5 Pro, without your saved choice being changed.

### OpenAI reasoning levels

OpenAI tiers differ by model; **XHigh** (`xhigh`) and **Max** are distinct
wire values, not aliases for **High**. For the standard model families:

| Model | Enabled reasoning tiers |
| --- | --- |
| GPT-5 / mini / nano | Min, Low, Med, High |
| GPT-5.1; o1 / o3 / o4-mini | Low, Med, High |
| GPT-5.2 / GPT-5.4 / GPT-5.5 | Low, Med, High, XHigh |
| GPT-5.6; GPT-6 Astra / Sol / Terra / Luna | Low, Med, High, XHigh, Max |

Pro and Codex variants can have narrower sets. Buddy applies the model's
documented tiers without overwriting manual or probed capability settings.
**Auto** does not mean reasoning is off: GPT-5 defaults to Med; GPT-5.1/5.2/5.4
default to `none`; GPT-5.5/5.6 and GPT-6 default to Med. GPT-6 Astra and GPT-6.1
Sol do not support `none` or Min. GPT-6.1 Terra, GPT-6 Sol and Luna support `none`.
On current OpenAI reasoning models, custom temperature is supported only with
effective effort `none`; selecting a reasoning tier suppresses that parameter.
OpenAI's hidden reasoning is not returned as raw thinking text.

Sources: [latest-model guide](https://developers.openai.com/api/docs/guides/latest-model),
[reasoning guide](https://developers.openai.com/api/docs/guides/reasoning),
[GPT-5](https://developers.openai.com/api/docs/models/gpt-5),
[GPT-5.1](https://developers.openai.com/api/docs/models/gpt-5.1),
[GPT-5.2](https://developers.openai.com/api/docs/models/gpt-5.2),
[GPT-5.4 parameter compatibility](https://developers.openai.com/api/docs/guides/latest-model/gpt-5.4.md).



## MCP servers { #mcp-tools }

**MCP servers**, under Skills in the options, opens a sheet with one switch
per server in [Settings → MCP servers](../settings/mcp-servers.md): the
built-in Context7 and GitHub, then the ones you added. In its header, **+**
(**Add server**) opens a new custom server's setup, and a server you save
there comes back turned on in this chat; the settings button opens that page.
The sheet is as tall as the model picker, and its search box finds a server
by name or by its address's host. Each server shows how many of its tools a
message would offer now: those you turned on, leaving out any the server
changed until you review them; **Ready to use** for Context7 before its first
use, which chooses its tools; or **Needs a key** or **Error** when it offers
none. A server without its key (GitHub, until you add its token) is off with
its switch grayed: turning it on says it needs a key and that you add it in
**Settings → MCP servers**. A
server whose address a backup left out shows **Needs its address**, off and
grayed out, until you enter the address in Settings.
That's what Buddy last learned from the server: opening the sheet doesn't
contact it. A message that uses a server lists its tools the first time
after Buddy starts, and again once that list is out of date (when the server
says, or after 24 hours). It waits at most about 10 seconds for a server: one
that doesn't answer by then offers no tools for that message, and the next
message asks it again.
Which tools are on, and their approval, are chosen per tool in Settings
only. The option is grayed out for a model without **Tool calls** in its
[capabilities](../providers.md#capabilities); touch and hold it, or point at
it, to see why. In **Incognito** every server
starts off, because tool requests still leave your device, and choices made
there aren't remembered. An agent can turn servers on or off for its chats
(not in Incognito). The Workshop has the same option.

Before a tool set to **Always ask** runs, the reply shows a card: “Allow
*server* to run *tool*?”, with the arguments and, when the server says the
tool may change or delete data, a warning. A long argument is cut to six
lines: **Show all** under the arguments says how many more there are and
shows every line, and **Show less** folds them again. Choose:

- **Allow once**: run this call.
- **Allow for this reply**: run it, and let this tool run without asking
  for the rest of this reply, **Continue** included. It covers only this
  tool of this server: the server's other tools, and a tool of the same
  name on another server, still ask as each is set in Settings. A
  **Retry**'s new version asks again. Nothing is saved, so the next message
  asks again, and so does a Continue after Buddy restarts; to be asked less,
  set the tool to **Ask when risky** or **Always allow** in Settings → MCP
  servers.
- **Deny**: don't run it; the model is told you declined. Stopping the reply
  while the card waits counts as Deny.

A tool set to **Always allow** never shows the card. Outside content could
try to steer the AI, so two more cases ask:

- Once the chat has taken in a web page, a search result or an MCP tool's
  output (in this reply, or in an earlier reply the chat keeps), or holds a
  file or photo you attached (to this message, or to an earlier one the chat
  keeps), a tool set to **Ask when risky** asks, unless Buddy reviewed it as
  read-only. While a
  Custom server's tools are on, the same happens from the first message for
  the other servers' tools set to **Ask when risky**, since its tool
  descriptions are text Buddy didn't review. That card says why, and offers
  the same three answers.
- Once what is sent to the model holds an MCP tool's output (this message's,
  or a kept earlier reply's), or while a Custom server's tools are on (their
  descriptions are its own text, which Buddy hasn't reviewed), Buddy asks
  before opening a web page: “Allow
  Buddy to open *host*?”, with **Allow once** and **Deny**. A page you deny
  stays in the reply's sources, marked **Declined**, apart from the pages
  read. Web access without MCP output asks nothing.

With **Keep context** off, each message starts fresh, so earlier replies
don't count.

The reply lists its tool calls in a card (“MCP tools · 2 calls”), one row per
call, such as “Query Documentation” with its server, “Context7”, at the end,
marked done, failed, declined (“Declined · Context7”) or stopped. A call still
running when you press **Stop** shows as **Stopped**: the server already had
it and may have carried it out. Tap a row to see what came back, under
**Output**: shown as Markdown, as a reply is, with its
pictures after (long output is shortened); code (JSON laid out, and YAML,
Python, shell, XML or HTML when the output is plainly that) is a code block
as in a reply; **Input** shows what was sent.
Each has **Copy** and **Save**. For an output they give the text as the tool
sent it (JSON laid out, its values unchanged), saved as `.md` for Markdown or
`.json`, `.yaml`, `.py` and so on for code; for the input they give what was
sent as JSON, saved as a `.json` file.
When Buddy couldn't run a call (a refused key, an error from the server, no
answer in time, a server asking for input Buddy can't collect yet), it says
why in the app's language. The card is saved with the reply. Buddy sends at
most 40 tools with a message; if your servers offer more, a message says how
many were left out.

## Skills { #skills }

**Skills**, under the agent in the options, opens a sheet with one switch per
skill in your library ([Settings → Skills](agents.md#skills-and-the-workshop);
the sheet's settings button opens it). In its header, **+** (**New skill**)
opens the skill editor, and the skill you save there is turned on in this
chat. With an empty library, the sheet says so and where to add one; while
the library loads it shows a spinner, and **Something went wrong.** if it
can't be read.
The sheet is as tall as the model picker, and once the library has a skill,
its search box finds a skill by
name or description, keeping the agent's skills and **Other skills** apart.
Turn on as
many as you like: each one is sent with every message in this chat, after
the agent's instructions, under its name. A skill is sent once even when
both you and the agent turned it on. The box at the end shows about how
many tokens the instructions and the skills on add to every message, next to
how many the current model holds; keep skills focused.

An agent's skills are a starting point, not a lock:

- Picking an agent turns its skills on; skills you had on stay on. They are
  listed first, under the agent's name, with the agent mark.
- Switching to another agent, or to **No agent**, turns off the skills that
  came from the previous agent and keeps the ones you turned on yourself.
- Turning an agent's skill off changes this chat only, never the agent.
  **Reset to agent** (the circular arrow at the top of the sheet, beside
  Manage skills, and the button at the end of the agent's row) turns
  its skills back on and leaves your extra skills alone.
- MCP servers work differently: an agent sets each server on, off or leaves
  it as it is, and servers it leaves alone keep your choice.

Each chat keeps its own skills: a new chat starts from the agent's skills,
and reopening a chat brings back the skills it had, following any change
made to the agent's skills meanwhile. If the chat's agent was deleted, the
skills that came from it are off. Incognito can use skills (they are text
sent with your messages; unlike MCP servers they call nothing themselves),
but its choice ends with the chat. Editing a skill in the library changes it
from the next message; deleting it takes it out of every chat. Skills are
text, so they work with every model, and they never let the AI use a tool.
The Workshop has the same option.

## Incognito

Turn on **Incognito** for a conversation that isn't saved to your history.
The softly highlighted notice above the message box stays visible while this
mode is on. Photos and files you send in it are deleted from the device when
you leave the chat, or the next time Buddy starts if it closed first.

## Outline

In a long conversation, **Outline** lists every prompt you sent, so you can
jump back to one.

## Search

**Search**, beside Outline, finds text anywhere in the conversation. Every
match is highlighted, and the count shows which match you are on out of all
of them in the conversation. The arrows (or Enter and Shift+Enter) move from
one match to the next and scroll to it. In a long code block, matches in the
first ten lines are highlighted like any others; matches further down, which
show only after **Show all**, count as one and highlight the whole block.
A reply you hid is not searched until you show it again. Press Escape, or
Search again, to close it.

## Code blocks

Code blocks show the language in a header above the code, with **Copy** and
**Save** actions. Save names the file with the language's file extension and
the save's date and time (for example `code_20261124-153012.py`).
Code still scrolls sideways, and **Show all** opens long blocks in a searchable panel.
A table whose words can't all fit the reply's width scrolls sideways in its
own box too, every word whole at its full size; a table that fits keeps the
reply's full width.
Selecting across a reply leaves the language name out: it is the header's
label, so it is neither highlighted nor copied with the code. A selection
copies each paragraph, table row and list item on a line of its own, a tab
between a row's cells and, when it spans more than one line, each list item
after its bullet or number, nested items indented by two spaces a level.
Shared web pages and PDFs retain the language header, without interactive buttons.

A paragraph, heading or table cell so long and so full of formatting marks
that formatting it would take seconds (its backticks, asterisks, underscores,
tildes, brackets and web addresses times its characters past 50 million) is
shown as typed, its marks visible, in the chat, the Workshop, search and
shared pages.

## Share

**Share** under a reply opens a screen with that turn checked: check any
others to share with it, or **Select all** at the top right to check them all.
Then choose a format:

- **Web page**: one file that opens in any browser, laid out like the chat,
  with pictures and sources included. It follows the reader's light or dark
  setting.
- **PDF**: the same page as A4 pages, for documents, email and printing,
  with text you can select and search. Offered on Android, iPhone, iPad and
  Mac; on Windows and Linux, share the web page and print it from a browser.

A reply that was cut short carries the line the chat shows under it:
**Stopped** in gray, or the reply's own error line (the token-limit or
safety-filter note, or whatever error ended it), on the list, the web page and
the PDF. A screen reader reads each turn in the order it is drawn: the prompt,
the reply, then the line under it and the model's name.

On a phone the file goes to the share sheet; on a computer you choose where
to save it. A shared file holds only the turns you checked — never your
settings or keys. Photos go in as they are stored, with the details they
hold, such as where and when a photo was taken and with which camera: Buddy
removes nothing, so whoever opens the file can read them; check the photos
before you share it. A picture whose file is gone, or that no browser can
show, is left out: the web page and the PDF show *Picture left out* in its
place.

## If something goes wrong

- *"Add a provider and model to get started"*: no model is connected yet. See
  [Providers and models](../providers.md).
- If the provider is rate-limited or overloaded, **Retrying…** appears during
  one automatic retry. Buddy honors `Retry-After` up to 30 seconds (otherwise
  waits one second), and never automatically retries after reply content arrives.
- If the chat exceeds the model’s context, choose **Continue in a new chat with
  a summary**. The same model summarizes bounded batches of consecutive messages,
  then opens a new chat seeded with the summary. The original stays untouched;
  nothing is silently trimmed. You can instead choose a larger-context model.
  Summary requests follow the same model capability rules: text files go to
  every model; earlier photos, PDFs and videos go only to a model that reads them.
  Text attachments are divided into bounded excerpts too. If a non-text
  document cannot be safely summarized within the model’s budget, Buddy names
  it instead of silently leaving it out. If summary generation is interrupted,
  return to the original chat and tap the same action to resume. A summary
  cut off at the model’s output limit or stopped by the provider’s safety
  filter opens no new chat: *Something went wrong.* shows and your chat stays
  as it was, so you can tap the action again or choose another model. Recovery
  checkpoints stay on this device, are not included in backups, and are removed
  when the original chat or all app data is deleted.
  Reopening the source chat restores the active summary progress immediately.
  A new summary chat keeps the options you changed while the summary ran.
  Progress shows completed sections: **Summarizing · 1 section completed**, then
  **Summarizing · 2 sections completed**. Attachments previously rejected by the
  provider are excluded from summary recovery; their prompt text remains.
  Replies you hid are not summarized. The summary the new chat opens with has
  no **Retry**: there is no prompt before it to ask again.

## Linked pictures and tool limits

Once you load a linked picture in a reply, it stays visible when you resize
the window.

If a linked picture can't be loaded (the site answers with an error or not
at all, or it isn't a picture or is too large), its button says **Couldn't
load image** with a broken-picture icon; tap it to try again.

Buddy keeps at most four pictures from an MCP tool call. If pictures are left
out, the details say they were too large or past the four-image limit. When
the MCP servers on offer more tools than Buddy sends, Chat, the Workshop and
Call's Free talk each warn in their own words (“This chat's MCP servers…”,
“This session's…”, “This call's…”) and say how many tools were left out
(“1 was left out” for one).

