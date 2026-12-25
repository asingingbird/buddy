# Workshop

The Workshop is where a built-in helper writes and improves your
[agents](agents.md) and skills with you. Describe what you want; the helper
proposes the changes, and nothing is saved until you choose **Apply**. It
isn't for everyday questions or chats: use [Chat](chat.md) for those. The
first time you open it, the Workshop says so in a short note; **Got it**
closes it.

It is a tool of its own, like Chat and Draw. It starts under **Tools**;
**Settings → Navigation bar** adds it to your bar, where it keeps its place
like any other tool.

## Open it

| From | It opens on |
| --- | --- |
| The **Workshop** button (bar or Tools) | What it showed last: its last session, or the agent you last chose |
| **Working on ▾** above the message box | The agent you pick, or **New agent**, in a new session; picking the one already ticked just closes the list and keeps the session, what you typed and an attached chat |
| **History** (☰) in the Workshop | A saved session; **+** there or **New session** (+) at the left of the top bar starts a new one |
| **+** → **Create in the Workshop** in **Settings → Agents**, **Skills** or **MCP servers** | A new session |
| Chat's **Choose agent** header → **Improve from this chat** | The chat's agent, with the conversation attached as evidence |
| **Edit with AI** in the agent or skill editor | That agent or skill, with your unsaved edits |

Opening it from **Settings → Agents** or from Chat switches to the Workshop
and starts there afresh. If an editor a proposal opened is still open over
the Workshop, it closes first; one with unsaved changes asks **Save changes?**
and stays until you answer. From **Settings → Agents**, Back (the back arrow,
or on an iPhone or iPad a swipe from the left edge) returns to **Settings →
Agents**; from Chat, Back returns to Chat, as from any tool. Choosing another
agent, a saved session or a new session ends that way back, and so does
opening the Workshop from **Tools**: there its back arrow is **Back to
Tools**. Switching to another tab and coming back finds the Workshop as you left
it, conversation and all. A message you typed but didn't send stays with its
session while Buddy runs: opening that session from **History** shows your
message again, and a new session starts with an empty box. A session not saved
yet (no message sent) isn't in History, so its text moves to the next session
that has none of its own.

**Edit with AI** in an editor opens the Workshop over the editor instead, with
your unsaved changes; Back returns to the editor and them. If an **Apply**
saved the agent meanwhile, the editor asks whether to reload the saved
version. There, **New session** starts again on the agent or skill you are
editing, with your unsaved changes, or on its saved version once an **Apply**,
or a save from **Open in editor**, has saved it.

## History

**History** (☰, or a swipe from the left edge where Back doesn't use it)
lists your saved Workshop sessions, pinned first, then newest first, each with
the agent it works on and when. The session shown is highlighted. Search also
finds saved request and reply text, not just titles, in every version of a
reply (the session opens on the version you last chose); a search that finds
nothing says **No matches**. Each row's **⋮** opens **Pin** (or **Unpin**),
**Rename** and the red **Delete**; deleting offers **Undo** for eight seconds.
Titles follow Chat's History rules: English uses up to two whole-word lines,
Chinese stays whole, and the target and time are never cut.

## Working with the helper

Choose the helper's model and options at the top, as in Chat, then
describe the change. The helper replies in the language you write in.
The helper's proposal shows under **Changes** (beside the
conversation on a wide window, as its own tab on a phone): tick the parts to
keep, then **Apply**, **Open in editor** or **Discard**. On a wide window, the
button before Search switches between **Split view** (Changes beside the
conversation) and **Unified view** (one at a time, with tabs, as on a phone);
Buddy remembers your choice. See
[Agents → Skills and the Workshop](agents.md#skills-and-the-workshop) for
proposals, attachments, **Attach a session…**, Search, Report and replies that
keep going while the Workshop is closed.

If a session grows longer than the helper's model can read, its reply says
*"This session is too long for the current model. Start a new session, or
choose a model that handles longer sessions."*: start one with **New session**,
or choose a model with a larger context.

Before it proposes, the helper checks its draft: that line in the
conversation reads **Checked draft: OK** or gives the number of problems
(**Checked draft: 2 problems**), or **Could not complete: Draft check** when
the check couldn't run.

**Copy** under a reply copies its text. On a reply that was cut short it
copies the line the conversation shows under it too, after a blank line:
**Stopped**, or the reply's own error, as Chat's **Copy** does, so whoever
gets the text can tell it is unfinished.

A reply that ends with nothing in it says *The model returned no reply.* in
red, as in Chat; it is kept, so it still says so when you open the session
again.

Under the helper's last reply, once it has finished, **Retry** (↻) asks
again and **Undo** takes back your last round:

- A reply that was stopped or cut off before it made a proposal or used an
  MCP server starts again in its place.
- Any other reply gets a new version beside it, with its own proposal:
  ‹ 1/2 › under it switches between them, and **Changes** shows the proposal
  of the version shown (one you applied stays applied). A reply that used an
  MCP server keeps its calls, even a stopped one, in its own version, as the
  server may already have acted. Once you send another
  message, the switcher is grayed out and the version shown stays; the others
  are kept.
- If the reply's proposal no longer applies, **Retry** also tells the helper
  why. **Changes** offers the same **Retry** while that reply is the last.
- **Undo** asks first (**Undo this round?**) when you applied nothing from
  that reply, then removes your last message and the reply to it (every
  version), and puts the message back in the message box with its photos,
  files and attached chat (unless you have attached another one since),
  which, like your text, stay with the session until you send it, so you can
  change it and send again. After an undo request whose proposals you didn't
  apply, the request and the reply go, and nothing comes back to the box.
- If you applied something from that reply, **Undo** instead asks the helper
  to undo it; Buddy changes nothing by itself. The conversation shows a status
  line, **Preparing to undo the last reply's changes…** while the helper
  works, then **Undo requested for the last reply's changes to “Essay
  coach”**. It is Buddy's note, not a message: typing the same words does
  nothing special. If Buddy closed, or you stopped it, before the helper
  answered, the line has **Retry** under it, which asks the helper again,
  and **Cancel** (×), which takes the request away; the reply above then has
  its **Retry** and **Undo** again. The helper proposes the version each agent or skill had
  before, or deleting one the reply created, as usual proposals you review in
  **Changes** and apply (one after another when there are several). If you
  changed one of them since, or linked such a skill to another agent, it
  asks you first and waits for your answer; the proposals it made already
  stay in **Changes** while you answer, so you can apply them before or
  after. If
  a proposal doesn't exactly restore the earlier version, **Changes** says so
  above **Why**; you can still apply it. Applying a deletion offers **Undo**
  for eight seconds. This Undo needs a model, as **Retry** does, and sends a
  request.

## Skills and MCP servers

Besides agents, the helper writes [skills](agents.md) with you: it asks what
the skill is for, keeps it short (every skill on is sent with every message),
proposes it like any other change, and suggests a few prompts to try it with
once you apply it. A skill it proposes beside a new agent, for that agent and
others to reuse, stays ready to apply beside the agent: **Changes** shows one,
then the other once you apply or discard it. A Buddy skill is instructions
sent with each message: nothing in it runs, so the helper won't write one
that reads or writes files on your device, runs scripts or uses commands
such as `npm` or `brew`.

It also finds [MCP servers](../settings/mcp-servers.md) for the apps you want
Buddy to reach. Turn on **Web access** in its options so it can look them up. Each
server it suggests is a card in its reply: who runs it, why, its authentication
and what key you need, and **Where it's listed**. The helper turns on
Buddy's built-in servers (Context7, GitHub) in an agent rather than suggesting
them, and prefers official servers run by the service itself. A server is
marked **Official** only when it and the page it was found on are both on the
service's own domain, which the card names; never on a hosting platform or a
tunnel where anyone can get an address, which Buddy tells by the Public Suffix
List and its own lists. One the helper calls official that Buddy can't confirm
is marked **Said to be official · not confirmed**, and any other is marked
**Third-party server**. Both come with a warning: Buddy hasn't reviewed it,
what the AI sends it goes to whoever runs it, and its tools could try to steer
the AI. **Set up** opens **Settings → MCP servers** with the
server filled in; you enter the key, connect, choose its tools and save
there. Nothing is added until you do, and the card then says **Added to MCP
servers**. Buddy connects only to servers over HTTPS, at an
`http://localhost` address, or, with **Authentication** set to **None**, at a
plain `http://` address on your local network, never to one it would have to
start on your device. For a server that only runs locally, the helper first suggests, when
Buddy runs on a computer, running it on that same computer behind a bridge
such as mcp-proxy and adding its `http://localhost` address as a Custom
server, with nothing exposed to the internet; or a hosted version, or running
it on a computer you control and exposing it over HTTPS (a remote host, or a
tunnel), then adding that address as a Custom server.

When the Workshop is working on a Chat agent, the helper can also turn
servers you have already added on or off for that agent: each shows in
**Changes** under the agent's skills, "On in chats with this agent", to tick
and apply like a skill. A server you save through a card's **Set up** while
working on an agent is added to the latest open proposal for it, turned on
(or to a new one, "Turn on *server* for this agent"; once you save a
second server it names both, "Turn on Notion and GitHub for this agent").
A skill or new agent
the helper proposed stays ready to apply beside it: **Changes** shows the
later of the two in the conversation, then the other once you apply or
discard it. A server you delete in
**Settings → MCP servers** before you apply leaves the proposal. Nothing
changes on the agent until you **Apply**, and each tool still asks before it
runs as you set it in **Settings → MCP servers**.
