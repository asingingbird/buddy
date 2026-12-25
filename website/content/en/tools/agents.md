# Agents

An agent is a saved instruction you can switch on in Chat, Draw or Call's
[Free talk](call.md#free-talk), so you don't retype the same setup every time.
For example, a *Grammar coach* agent in Chat, or a *soft watercolor* style in
Draw.

Manage agents in **Settings → Agents** and the skill library in
**Settings → Skills**, two rows of their own above **MCP servers**. The
[Workshop](workshop.md), where a built-in helper writes and improves agents
for you, is a tool of its own, like Chat and Draw.
Each page has a search box and a round **+** button at its foot (**New
agent** or **New skill**): tap it and three round buttons come out around
it: **Import from file**, **Create in the Workshop** (the Workshop's helper
makes one with you) and **Create from scratch** (the editor). Hover over or
long-press the **+** or one of them to see its name, which never covers a
round button. Tap the
page, the **×**, Escape or Back to put them away. While they are out, Tab and
Shift+Tab go round the three and the **×** only, never to the page behind
them. On a Mac, Windows or Linux computer you can also drop an
agent or skill file anywhere on the page below the search box: it's imported
as **Import from file** imports it, with the same preview. Search and editor fields
share Chat's rounded-rectangle style.
A search that finds no agent or skill says **No matches**, as the Workshop's
history does. On a phone on its side, while you type in a page's search, the
top bar folds away and the **+** button hides, so the field shows above the
keyboard; they come back when the keyboard closes.

An imported agent or skill's avatar must be one emoji or character, or empty.
An invalid avatar shows **Avatar: One emoji or character, or none.** and Import
is unavailable. Previously saved longer avatar text stays saved and can still
be edited or restored; the list and import preview draw only its first character.
A name, description, avatar, instructions or Draw prompt prefix holding a
character too complex to display safely shows, for example, **Instructions:
Contains a character too complex to display safely.** and Import is
unavailable; the Workshop refuses them too, and so do the agent and skill
editors when you save. A hand-made file whose prompt prefix is written apart
from its instructions shows **Document:** in place of **Instructions:**.
After a description, the model and counts remain whole where they fit a line;
a model name wider than the row wraps between its words. In **Agents**, where
the model and skill count would leave no room for the description, the
description's first words keep the first line and the model is drawn smaller
beside the count, or on a line of its own above it where even that doesn't
fit.
Agent and skill pickers, and the MCP servers' **Add from library**, show a
spinner while loading and the general-error sentence if loading fails. Empty-library
messages appear only after a successful empty result; creation and **No agent**
remain available.



## Create an agent

1. In **Settings → Agents**, choose **+** (**New agent**) →
   **Create from scratch**. (**Create in the Workshop** opens the
   [Workshop](workshop.md) on a new agent instead.)
2. Fill in the form:

    | Field | What it does |
    | --- | --- |
    | **Name** | How the agent appears in the picker. |
    | **Works in** | **Chat** or **Draw**. An agent works on one of them. |
    | **System prompt** (Chat) | The instruction the model follows for the whole conversation. |
    | **Prompt prefix** (Draw) | Text added in front of every image prompt you write. |
    | **Model** | Optional. A usable pinned model is selected when you choose the agent, in Chat and Draw. **Any model** leaves the current model alone. |

3. Choose **Save**.

!!! note "Why Draw uses a prefix"
    Image models don't accept a system prompt, so a Draw agent's text is added
    in front of each prompt instead.

If a Draw agent's pinned model was removed, the editor, its row in **Agents**
and the Draw agent picker show **Removed model**. In the list and the picker,
an agent set to **Model default** reads **Model default**, and one that keeps
the current model reads **Any model**. Open **Image model → Select image model**
to choose a replacement. The saved pin is not changed automatically.

## Use an agent

In Chat or Draw, tap the options bar at the top. The **Agents** row at the top
of the panel shows the current agent; tap it and pick one from
**Choose agent**. The panel stays open, so you can change other options
afterwards.

The robot icon at the start of the options bar has a green light while an
agent is on, and a gray one when it's off. To switch it off, pick
**No agent**.

To create an agent without leaving the tool, choose **+** in **Choose agent**.
The new agent is selected straight away.

In Chat, the agent is saved with the conversation, so reopening it from
**History** brings the agent back. In Draw, the agent stays selected until you
change it.

## Edit or delete

In **Settings → Agents**, choose an agent to edit it, drag the handle to
reorder the list, or open the **⋮** at the end of its row (**More actions
for Grammar coach**): **Duplicate**, **Share** and the red **Delete**.
Conversations that used a deleted agent keep their replies.
You can also open **Choose agent** from the tool's options panel and use the
picker header's management action to open **Settings → Agents**. Choose an
agent there to edit it; the Chat panel has no direct selected-agent Edit action.
Deleting an agent or skill first asks for confirmation with a red delete button.
For a linked skill, the confirmation names the agents that use it.
Agent, skill and Workshop session removals offer **Undo** for eight seconds.
Their saved content, order, skill links, revisions and attachments remain until
that pop-up closes without Undo. Canceled work does not automatically resume.

## Skills and the Workshop

Chat and Draw agents attach reusable skills from the skill library, in
**Settings → Skills**: choose **+** (**New skill**) → **Create from scratch**, or a
skill to edit it; each row
says how many agents use it, and its **⋮** holds **Share** and a red **Delete**. Each skill
has a name, description and **one Markdown Instructions body**. It opens in
**Source** view so you can paste Markdown directly; **Preview** renders the same
body without changing it. **Import**, beside **Preview**, safely imports
UTF-8 `.md`, `.markdown` or `.txt` content into Instructions; a saved skill's
**History** is there too. Under **Used by**, choose an agent to open it in its
editor; Back returns to the skill.

If an older saved description has a character too complex to display safely,
the editor shows a notice instead of attaching it to the field. **Replace
description** opens an empty replacement draft. The original stays saved until
you **Save** a replacement; replacing or leaving and discarding writes nothing.
Save is disabled while the unsafe description remains. The agent editor does
the same for an older saved name (**Replace name**) or description (**Replace
description**). The avatar picker opens empty for an avatar like that, and
**Agents**, **Skills** and Chat's agent row show such a name only up to that
character, followed by "…".

Skills copied from GitHub can include YAML front matter (`---`, `name`,
`description`, `---`). File import and paste fill the name and description only
when those fields are empty, and keep just the Markdown body in Instructions.
Without front matter, the entire text is the body. Unknown front-matter keys
are ignored and listed in the import message. A skill's **Share** asks first:
**Buddy file (.bs)**, for Buddy on this or another device, keeps everything,
its avatar too; **Markdown (.md)**, for other apps that read skills as
Markdown, is a UTF-8 `.md` file with name/description front matter followed
by the exact body, without the avatar.
Front matter is limited to 8,192 UTF-16 code units and 32 collection levels;
YAML anchors, aliases and complex keys are not accepted. Plain text such as
`Research & writing helper`, `Use *only* for SQL` and `Pourquoi ?` is accepted,
as are quoted and multiline descriptions. Invalid imports show an error;
invalid pasted headers remain editable. Markdown does not carry an avatar:
re-importing unchanged content reuses your skill, and replacing changed content
keeps its library avatar.

Editing a skill changes the next request of every linked agent, of every
chat that has it on and of Draw when it is on there. Instructions and
ordered linked skills are sent in full to the chosen provider; descriptions are
library metadata, not model instructions. Markdown is text, not executable tools.
The **Web access** toggle belongs to Chat agent settings and the Workshop, not skills. An agent
sets it to **Leave as is**, **On**, or **Off**, which turns it off explicitly. The visible
Chat toggle overrides the preset for that turn. Draw skills never enable
Chat tools.

A Chat agent's **MCP servers** section, right after **Skills**, lists the
[MCP servers](../settings/mcp-servers.md) the agent uses, the way **Skills**
lists its skills. Each row shows the server's icon and name, what picking the
agent does with it (**On in chats with this agent** or **Off in chats with
this agent**) and a switch to change that. As in a chat's MCP servers sheet, a
server without its address reads **Needs its address**, grayed with its switch
off and locked: use **Edit server** to enter the address, and the agent's
choice comes back. A server missing its key (GitHub, until you add its
token) reads **Needs a key**, its switch off and grayed: tapping its row says
it needs a key and that you add it in **Settings → MCP servers**, and once
the key is added the agent's choice comes back. One whose last check failed reads **Error**. **Edit server** opens the server's
page in **Settings → MCP servers**; Back returns to the editor with your edits
kept. **Remove from this agent** takes the server off the agent, so chats
with it keep their own choice for that server. On a phone held upright, and
in any window too narrow to keep them beside the text, **Edit server** and
**Remove from this agent** sit under the row's text, at its end, so the
line under the server's name shows in full; the switch stays at the end of
the row. Each skill and server is a row of its card, divided from the next
as in a chat's sheets: tapping a skill's row opens the skill, as **Edit skill**
does, and tapping a server's row turns it on or off, as its switch does.
**Add from library** under the servers lists, with a search, the built-in
servers and the ones you added in Settings that the agent doesn't have yet:
pick one to add it turned on, or choose **+** (**Add server**) to add a new
custom server, which is then added to the agent. With none, the section
reads *No MCP servers yet. Add the ones this agent's chats need, so it can use
their tools.* Draw agents have no MCP servers.

The chat's **MCP servers** option starts from the agent's servers, except in
Incognito, where every server starts off. The editor's size
box adds, for each server turned on, the tool definitions it sends with
every message: the tools a message offers, as a chat picks them (on in
Settings and not changed since you chose them, at most 40 across the
servers, in their order), from what Buddy saved when you chose them, so no
server is contacted. A server whose saved key isn't on this device (its status
reads **Needs a key**) sends no tools: the box counts none for it, and it
takes none of the 40. When the agent's model can't use tools, it sends none,
and the box counts none; a pinned model this device doesn't have counts as no
pin: the chat's model decides, so the tools count. An agent that names a
server this device doesn't have (one you deleted, or from a backup made
elsewhere) keeps it until you remove it, grayed as a server without its
address is. It shows the name the server had when you deleted it here (Buddy
keeps it once the delete's **Undo** is gone, or when a **Replace** restore
removes the server, through restarts and backups),
or **MCP server ·** and the last 4 characters of its id when Buddy has no
name for it (such as **MCP server · 7d10**); a name another server also has
gets those 4 characters too, so the two read apart, in the editor, History
and the Workshop. Under it, **Not added**; its switch is grayed but still
shows whether the agent has it on or off, **Edit server** is grayed, and
**Remove from this agent** works. The Workshop can propose
turning one of your servers on or off for the agent; only your **Apply**
changes it (see [Workshop](workshop.md#skills-and-mcp-servers)).

In a chat, an agent's skills are a starting point beside the skills you turn
on yourself with the chat's **Skills** option (see
[Chat › Skills](chat.md#skills)): picking the agent turns its skills on and
keeps yours; switching to another agent or **No agent** turns off only the
skills that came from it; **Reset to agent** turns its skills back on. A skill
on from both you and the agent is sent once. MCP servers instead follow the
agent's On or Off for each server it lists. The Workshop has the same
Skills option for its own conversation, after the helper's instructions; on an
agent with skills it starts from that agent's skills, and if that agent is
deleted, the skills that came from it turn off (yours stay on; **Undo** turns
the agent's back on). Draw has the same **Skills** option under its agent,
one choice for every drawing, with the same rules; the skills on are added to
each image prompt after the agent's prompt prefix, and with **No agent** your
own still are (see [Draw › Options](draw.md#options)).

Older Knowledge text is preserved once under `### Reference` in Instructions,
including imports, backups and restored history. Existing inherited Web access
grants move to linked Chat agents' settings, without replacing explicit Off or
current manual toggles. Importing an old skill alone does not grant Web access;
the notice says:
“Legacy skill tool grants were not imported. Set Web access explicitly in the
agent's settings if needed.”

### Draw defaults

Draw agents also offer **Keep current**, **Model default**, or a supported value
for image model, aspect ratio and resolution **or** concrete pixel size, quality
where supported, and image count (1–4). More images are billed separately, including
models that require one request per image. Presets apply locally when selecting
the agent and do not overwrite remembered canvas preferences. A saved value not
supported by the selected model stays visible with an explanation, but is never
sent as an invalid parameter. At startup a valid saved canvas model still wins
over the agent pin; explicitly selecting the agent applies its usable pin.


**Edit with AI** opens the [Workshop](workshop.md) for the current agent or
skill. In the editor it opens over the editor, with your unsaved changes, and
Back returns to them. It is in the agent editor, not on an agent's row in
**Settings → Agents**. Choose the
helper model and options and describe the changes you want. Review the
proposed changes and check the fields to keep, then choose **Apply** to save
them. Competing edits are flagged; a stale proposal must be read and proposed
again.
Both Chat and Draw agents offer **Edit with AI** in the editor, and **Share**
on their row.

**Test**, beside **History** above the instructions, opens a new
chat for a Chat agent, or a new Draw canvas for a Draw agent, with the agent
selected just as picking it in that tool's agent picker does: its model,
settings (temperature, reasoning, **Web access**, MCP servers) and skills
apply, and for Draw its image settings. The editor closes, and the chat or
canvas is an ordinary one, saved in your history and backed up, unless
**Incognito** is on in Chat: the new chat is then an Incognito one, not saved,
and the agent's MCP servers stay off. If the agent is new or has
unsaved changes, Buddy first asks **Save changes?**: **Save** saves and then
tests the saved agent; **Discard** tests the last saved version (for an agent
never saved, it just closes the editor); dismissing the question keeps you in
the editor. If you opened the editor from **Settings** over other pages, those
close too, each as Back closes it: an agent or skill editor there with unsaved
changes first asks its own **Save changes?** (**Save** saves it, **Discard**
drops its changes), and dismissing that question keeps you in that editor,
with nothing opened. In the Workshop tab, the pages under the editor stay open.

While the Workshop is replying, its Send button becomes a same-size
red circular **Stop** in place. Stop cancels the reply; Send returns when it ends.
Closing the Workshop, or choosing **New session**, while it replies doesn't stop
the reply: it goes on with its tool calls and any proposal it makes, and is
saved to the session, which is named after it as usual. Open the session again
to find the reply finished, or still arriving with **Stop**. Deleting the
session stops it. On a phone, a Workshop reply keeps going while Buddy is in
the background, as a Chat reply does: Android shows the “Buddy is still
working” notification, and iPhone and iPad give it the same background
time, which iOS decides; when that runs out, the reply stops where it got to.
What has arrived is saved as soon as Buddy goes to the background. A Workshop
reply that was cut off (you tapped Stop, that background time ran out, Buddy
was ended in the background, or the stream ended early) shows a gray
**Stopped** under it, as a Chat reply does; one that failed shows only its
error. Like a Chat reply, a reply still arriving is also saved as it arrives,
about once a second, on every device, so quitting Buddy on a computer or a
crash keeps all but its last second, and the session reopens with it marked
**Stopped**. To go on, ask in the box.

Workshop's pill opens an options popup. Grouped cards contain generation
controls and switches, including **Show reasoning**. Its effort dropdown offers
**Auto** followed only by supported levels; unsupported levels are not listed.
Selecting a level keeps the panel open. The displayed effort is the effective
supported tier, without an extra fallback badge. Workshop always keeps
conversation context, so there is no **Keep context** option or context cell in
its compact bar. **Reset to agent** (at the end of Chat's agent row) and
**Improve from this chat** (in Chat's **Choose agent** header) remain Chat-only
actions. An empty Workshop prompts: “Create or improve an agent”.

To bring all or part of a chat or a Draw session into a Workshop session, tap
**+** in the message box, then **Attach a session…** (the
speech-bubbles icon); a session here is a chat or a Draw session. The sheet,
**Attach a session**, has two tabs, **Chats** and **Draw sessions**, each
listing yours newest first with its own search, as their History lists do (or
saying there are none yet); a chat with no title is listed as "Chat", the name
its chip has. Pick one and its turns open with every one ticked:
keep them all or untick the ones to leave out, then tap **Attach** (Back
attaches nothing). A chat's turns are attached as **Improve from this chat**
attaches it, without replies you hid; a Draw session's as its prompts with the
pictures made, the model and the settings described (the pictures themselves
aren't sent). It then sits among the message box's attachments as a chip, like
an attached file and as wide as the box allows: Chat's or Draw's icon, the
title (shortened to fit; an untitled one is called "Chat" or "Draw") and how
many turns. Point at it or have it read aloud for the whole title; tap it to
see the attached turns as the helper gets them, with a Draw session's
pictures, model and settings described in the app's language; its ✕ removes it
before you send. Like a file, it can be sent on its own, with no words. Your
sent request shows the same chip after its photos and files, and tapping it
shows the same turns. Attaching another replaces it.

Unticked sections and discarded proposals are reported to the helper as your
choices, not locked fields. Review each fresh proposal normally: the helper may
suggest those changes again. Follow-up context includes only the pending
proposal's own keys for the sections you left ticked, not a stale full saved
document; a section you untick reaches the helper only as one of your choices.
Fields changed manually since an earlier proposal are named and their sections
start unticked, even after the helper re-reads the saved item. You may tick
them to accept a proposed revert; other manual edits remain unchanged.
Rejected proposal values, including skill names and instructions, accompany the
section identifiers so the helper can understand your choices later.
A proposal from a reply you hid stays in Changes, but the helper can't see it
until you choose **Show**; if it no longer applies, **Retry** stays
unavailable until then.
When a proposal no longer applies and its reply is the last one, Changes
offers **Retry**, the same as the reply's own: the helper gets the reasons
with your request, and nothing more appears in the conversation. Under an
earlier reply, Changes just says it no longer applies. If the agent or skill
it changes was deleted, Changes says so from the start, with **Retry** under
that: the sections stay ticked and can't be changed, **Apply** is
unavailable, and **Open in editor** takes the whole proposal, including its
new skills, to make it again.

**Open in editor** also keeps selected new skills from other agent proposals.
Opening or canceling creates nothing. **Save** creates the agent and its
selected new skills together; a failed save creates neither. A new skill reads
“New skill · created when you save”. You can remove it before Save, and edit it
in the skill editor once saved.

The Workshop uses Chat's turn layout, keeping proposal controls. **Show reasoning** starts
off on each screen, independently of Chat's preference; turning it on or off
shows or hides the **Thinking** block of replies already on screen at once.
Expand **Thinking** to
read available reasoning. Encrypted or non-displayable reasoning is never shown as text.
After a model switch, the Workshop still sends earlier text files to every
model, but sends earlier photos, PDFs and videos only to a model that reads them.
A turn containing only omitted attachments sends the model-facing text
`[Attachments omitted]`. If a provider refuses a turn for attachments and that
turn has no files of its own, later requests leave out the earlier files its
request carried.

**Report** (the flag) under a Workshop reply works as in Chat: it says
which model and provider wrote the reply, **Report to…** opens the provider's
own form or email when Buddy knows one, and **Hide reply** puts *"You hid this
reply on this device."* in its place until you choose **Show**. While hidden,
the reply is left out of what later messages send to the model, and Workshop
Search doesn't count it. The Workshop keeps it hidden when you reopen the
session.

On macOS, Windows and Linux, the Workshop also accepts photos and files
dropped onto its message input. Only the input highlights; dropping on a
request, reply or elsewhere cancels silently. Drops use the same model
capabilities, formats, size limits and attachment ownership as the pickers; a
photo, PDF or video the model can't take names the missing capability and asks
you to select a model with it, and text files go to any model as text. They
stage attachments without sending, also while a reply is streaming.
**Ctrl+V** (**⌘V** on a Mac) in its message input pastes a picture from the
clipboard the same way; text on the clipboard still pastes as text. With only a
picture on the clipboard, **Paste** in the input's right-click menu adds it too.
Files you copied in your file manager paste as if you had dropped them, not as
their names: images as photos and other files as attachments, with the drop's
formats and size limits; a folder, or a file a drop doesn't take, shows the
same warning as dropping it.

The Workshop keeps partial replies when the model reaches its output limit,
and shows a warning to raise the limit or run **Auto-detect** for that model.
A provider safety-filter stop is also marked, rather than looking complete.
Workshop activity uses readable tool names and item counts. Saved Workshop
failure messages follow the current app language; older stored diagnostics
are preserved in their original wording.

Workshop attachments follow Chat's limits: images and supported videos up to
10 MB, and PDF, text or JSON files up to 20 MB. Video needs a video-capable
helper model. Oversized or unsupported attachments are rejected before joining
the conversation; remove or replace a staged attachment if you switch models.
Photos go as in Chat: as you chose them (a JPEG, PNG or WebP of at most
2048 px and 3.75 MB), or made a JPEG of at most 2048 px without their
details, such as where and when they were taken. On Android, to send a photo with its location, which
Android's photo picker (**Photo**) removes, choose it with **File**: the
location goes only with a photo sent as it is, so not with a larger one, as
most camera photos are. If a send is refused after changing
models, the typed request and staged files stay in the composer. A reply that
refuses attachments keeps its evidence but those files are omitted from later
Workshop requests, including refusals of the combined payload size.
Previously saved attachments that exceed these limits or are incompatible with
the current helper are kept in history but omitted from subsequent requests,
so a plain follow-up can continue the session.
Web citation numbers in Workshop replies open their source links, also when
you reopen a saved session.

When you return from **Edit with AI**, an externally saved version can be
reloaded without creating a duplicate. Applying a skill after an agent (or an
agent after a skill) does not lose the editor's saved identity. An agent's name
allows 60 characters and its description 160; a skill's name allows 64 and its
description 65,536 (a longer one is refused with the length message). A
description, an agent's or a skill's, is one line: line breaks in one from the
Workshop, an import or a restore become spaces, and so does a line break you
paste into a name or a description. On an iPhone or iPad with iOS 16 or
later, **Paste** in the menu over the field is iOS's own, so iOS never asks
whether Buddy may paste; pasted lines join there with nothing between them,
as with the keyboard's clipboard suggestion, so add the space yourself.
Combined emoji count as one character. A name can't contain line breaks, tabs
or invisible control characters, such as the marks that change text direction:
**Name: A name cannot contain line breaks, tabs or invisible control
characters.** A name taken from a file name has them as spaces; names saved
before keep theirs.

Use **Search** beside Outline to find text in Workshop requests and replies,
then move between matches. Search follows the visible Markdown text in replies
and skips replies you hid.
With the keyboard open, the Workshop on a phone folds its model
button and its Conversation/Changes row (its options stay in the top bar, as
in Chat), until the keyboard closes. In a wide window, with Changes beside the
conversation, the Workshop folds its model button only where the window is
too short to keep it
above three lines of the conversation and the message box, as on a large
phone on its side; a tablet keeps it, and Changes stays beside the
conversation. Where the page still can't show the message box
whole, as on a phone on its side, the top bar folds too, and so does the
Workshop's while its Search, with the keyboard open, leaves no room for a line
of the conversation; Workshop Search then has its own Close.
In the Workshop, **Scroll to latest message** hides when the conversation
has no room for it and two lines at your current text size. It returns when
there is room again, for example after the keyboard
closes. You can still scroll to the end while it is hidden.
Import previews, change comparisons and History show capability names in your
language; an unknown historical capability remains a bracketed ID for diagnosis.
History and Workshop Changes show settings as localized label/value lines,
retaining the added/removed highlighting. Each list of changes shows at most
1,000 lines, then "…". Workshop session timestamps show
minutes, hours or days for less than seven days, then YYYY-MM-DD.

**History** lists saved revisions. **Restore** writes a revision immediately,
not just into an unsaved draft. **Duplicate** creates a separate copy.
**Share** exports an agent, or a skill, as a Buddy share file (`.bs`), or a
skill as Markdown; **Import from file** previews before saving. A `.bs` holds an agent,
a skill or an MCP server, and says which inside it: imported from any of the
three pages, Buddy sends it to the right one. A `.bs` that holds none of the
three gets *This file isn't a Buddy agent, skill or MCP server.*
A large file's preview lists its first 100 skills and first 100 problems,
each under a line counting the rest, such as *150 more skills not shown.*;
importing still takes every skill, and every skill that clashes with one of
yours still asks which to keep.
A shared agent file leaves out the agent's MCP servers, and importing
one ignores any it names; backups keep them.
Shared model pins use a portable API name and provider kind, not your credentials.
If a shared pin matches several local models, tap **Choose a model for this
agent** in the import preview. The model sheet offers only those matches and
identifies each option's provider, including in search results. The chosen
provider also appears in the preview; choose one before importing.
The required choice reads **Not chosen** until you select a matching model.
If none of your models matches the pin, the preview says so: a Chat agent then
uses the chat's model, and a Draw agent leaves Draw's image model as it is.

A file opened in Buddy from another app (**Open in Buddy**; on Android, Open
with or Share) gets the same preview. Phones take the same files as computers:
`.bs`, `.json`, and Markdown or text skills (`.md`, `.markdown`, `.txt`). As with **Import from file**, a `.json` that isn't a Buddy agent or
skill gets *This file isn't a Buddy agent or skill.* On Android, open a `.txt`
with Open with: Share doesn't list Buddy for plain text, which apps also use to
share links and snippets. On a Mac or a Windows PC, Open with lists Buddy for
these files as an extra choice, never as their default app. On Linux it lists
Buddy only for Buddy's own files, so that Buddy doesn't become the app that
opens every Markdown or JSON file; open another skill or agent with **Import from file**,
or pick Buddy under the file manager's Open With → Other Application.
On Android, if your phone closes Buddy in the background while that preview is
open, reopening Buddy shows the preview again with the same file; once you have
imported or canceled it, it doesn't come back.
