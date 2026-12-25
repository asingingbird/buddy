# MCP servers

**Settings → MCP servers** connects Buddy to remote MCP servers: services on
the web that give the AI tools, such as looking up library documentation or
reading your GitHub issues. Buddy connects to a server by its web address on
every platform: HTTPS, or plain HTTP for `localhost` and, with no key, for a
server on your local network (see below). It never runs servers on your
device.

A server's tools are used in a chat only after you turn the server on under
**MCP servers** in that chat's options; see [MCP servers in Chat](../tools/chat.md#mcp-tools)
for the approval card and the tool-call card. Call's
[Free talk](../tools/call.md#free-talk) turns servers on the same way, under
**MCP servers** in the options of its top bar, and asks with the same approval
card. Which tools are on, and how
each is approved, is chosen here only; a chat turns whole servers on or off.
An agent can turn servers on or off for its chats: see
[Agents](../tools/agents.md). The model needs **Tool calls** in its
[capabilities](../providers.md#capabilities).

## Built-in servers

Buddy comes with two servers, always at the top of the list, marked
**Built-in**. They are already there: you never add them, and they can't be
deleted. Turn one on in a chat's or an agent's **MCP servers**, as any other.

| Server | What it's for | Authentication | Requests go to |
| --- | --- | --- | --- |
| **Context7** | Up-to-date documentation and code examples for programming libraries | None, or an optional API key | mcp.context7.com, run by Upstash |
| **GitHub** | Your repositories, issues and pull requests | A personal access token | api.githubcopilot.com, run by GitHub |

Each one's page says what it's for and where its requests go.

### Context7

Context7 works without a key, so it reads **Ready to use** until it is first
used, and its page says its tools aren't listed yet. The first chat message
that uses it, or **Refresh tools** on its page,
lists its tools and turns each on: its two lookups, which Buddy reviewed as
read-only, as **Always allow**, any other as **Always ask**. Change them on
its page. If that first use fails (offline, say), Context7 reads **Error**
with the reason, and the next message that uses it, or **Refresh tools**,
tries again. A free API key from Context7 gives higher rate limits: open it and
choose **Add key**, and Buddy sends it as `Authorization: Bearer <key>`, as
Context7's docs describe. Its two lookups stay reviewed read-only either way.
With a key set, **Replace key** changes it and **Remove key** (after you
confirm) deletes it and goes back to keyless. Your tool choices stay as they
are. Restored from a backup made without keys, a Context7 that had a key
reads **Needs a key**: **Add key** opens its setup, where you can enter the
key, or choose **Connect** with the field empty to use it without one.

### GitHub

GitHub needs a personal access token. Until you add one it reads **Needs a
key**, and in a chat's or an agent's **MCP servers** its switch is grayed:
turning it on says it needs a key and that you add it here. **Add key** on its
page opens its setup: create a token with **Create a token on GitHub**,
and give it only the permissions you want the AI to use. **Read-only** (on by
default) uses GitHub's read-only endpoint: the AI can read your repositories
but not change them. Then choose **Connect**, pick its tools and **Save**, as
below. Its page then says **Read-only** or **Full access** under the token.
**Set up again** there opens the same setup, to switch **Read-only** (leave
the token field empty to keep the saved token), and **Remove key** deletes the
token from this device once you confirm: GitHub then needs a key again, and
keeps its tool choices.

## Add a server

Choose **+** (**Add server**) → **Create from scratch** here
(**Create in the Workshop** there
opens the Workshop, whose helper finds servers for an app), or **+** in the
**MCP servers** sheet of a
chat or the Workshop (once a server is saved there, you return to where you
were and it is turned on in that conversation, each tool keeping the
approval set here; leaving without saving changes nothing), or in the picker
of an agent's **Add from library** (a server saved there is added to the
agent; see [Agents](../tools/agents.md)). It adds a custom server: any other
remote MCP server. None, or an API key or token, signs in, sent the way the
server's docs say; requests go to the server you enter, and whoever runs it.

Fill in its fields (see [Custom server](#custom-server)), then choose
**Connect** (while it connects, **Stop** in its place ends it): Buddy
connects and lists the server's tools, each with its
description, an on/off switch and its approval. Under a tool's
description, **N inputs** opens its whole description and each input (name,
type, whether it's required, description and allowed values): what the AI is
sent. The approval is one of:

- **Always ask** (the default): the chat asks before each call, with
  **Allow once**, **Allow for this reply** (this tool, for the rest of that
  reply; nothing here changes) and **Deny**.
- **Ask when risky**: the tool runs without asking until the chat has taken
  in a web page, a search result or an MCP tool's output (in this reply or an
  earlier one it keeps), or holds a file or photo you attached (to this
  message or an earlier one it keeps), because that content could try to
  steer the AI: a document or a picture can carry hidden text. From
  then on it asks first, unless Buddy reviewed it as read-only. While a
  Custom server's tools are on, a tool of another server set to **Ask when
  risky** asks the same way from the first message, unless Buddy reviewed it
  as read-only, since the Custom server's tool descriptions are text Buddy
  didn't review.
- **Always allow**: the tool never asks, even after the chat has taken in
  outside content. Choose it only for a tool you trust with whatever the
  chat holds.

With **Ask when risky** or **Always allow** chosen, a line under the approval
says what it does. A tool you set to **Allow automatically** in an earlier
version of Buddy is now **Ask when risky**, which works the same way.

Once what is sent to the model holds an MCP tool's output, or while a Custom
server's tools are on (their descriptions are its own text, which Buddy
hasn't reviewed), Buddy also asks before opening a web page (**Allow once**
or **Deny**); with **Keep context** off, each message starts fresh. See
[MCP servers in Chat](../tools/chat.md#mcp-tools).

Tools Buddy reviewed as read-only (Context7's two lookups, GitHub's read
tools) start as **Always allow** and say so under their approval; set to
**Ask when risky**, that one line says they never ask. Then
read the notice on what is sent, and choose **Save**. If you go back after
**Connect** without saving, Buddy asks first: **Keep editing** stays, and
**Discard** leaves without adding the server.

### Custom server

Enter a **Name**, the server's **URL** and its **Authentication**. Pick the
choice that matches how the server's docs say to send the key; the line under
the choice says how Buddy sends it:

- **None**: nothing is sent to sign in.
- **API key or token**: sent as `Authorization: Bearer <key>`.
- **API key in a header**: sent in the header you name, `X-API-Key` unless you
  change it.
- **API key in the URL**: for servers whose address carries the key, such as
  `?apiKey=…`. Buddy keeps the whole URL with your keys; Settings shows only
  the server's host.

The address must use HTTPS. Plain HTTP works only for localhost, and for a
server on your local network (such as `http://192.168.1.20:8123/mcp` or a
name ending in `.local`) with **Authentication** set to **None**: a key never
goes over plain HTTP to another computer. An address
with a username or password in it is refused: choose **API key or token** or
**API key in a header** instead. An address with a query (`?…`) is accepted
only under **API key in the URL**, where it's kept with your keys; under the
other choices Connect says so, and **Use API key in the URL** switches to it,
keeping what you typed. A server that runs only on a computer (over
stdio) can be added as a Custom server if you serve it yourself with an MCP
bridge: at its `http://localhost` address on the computer that runs Buddy, at
a plain `http://` address on your local network with **Authentication** set to
**None**, or over HTTPS.

## The list

This page only lists the built-in servers and the ones you added: whether a
conversation uses a server is chosen in that conversation's **MCP servers**
option, not here.
Each server shows its host, its status and how many of its tools are on. The
search box above them finds a server by name or host as you type. The
status is what Buddy found the last time it asked the server, saved with it:
opening this list, a server's page or a chat's **MCP servers** sheet doesn't
contact any server.

- **Connected**: it listed its tools the last time Buddy asked.
- **Not checked yet**: Buddy hasn't asked it since it was restored from a
  backup or since this version; the next chat that needs its tools, or
  **Refresh tools**, asks.
- **Needs a key**: no API key or token is saved for it on this device: GitHub
  until you add its token or after **Remove key**, or a server restored from
  a backup without keys.
  Open it and choose **Add key**. Until then, its switch in a chat's or an
  agent's **MCP servers** is grayed, and turning it on says it needs a key
  and that you add it here.
- **Ready to use**: Context7, before it is first used (**Error**, with the
  reason, if that first use failed).
- **Needs its address**: a backup made without keys left its address out,
  as the address may hold a secret (a long id or token in its path or host
  name, as ModelScope's and Zapier's hosted addresses have). The row shows
  **No address**; until you enter it, no chat or agent can use the server,
  and Buddy never contacts it. Open it and choose **Enter address**: the
  custom server's page opens with its name and authentication filled in;
  enter the address (and its key), then **Connect**
  and **Save**. It stays the same server, keeping your choices for the tools
  it still lists unchanged.
- **Error**, with the reason, such as a refused key.
- **Connecting…**: **Refresh tools** is asking it now.

Buddy asks a server for its tools only when it needs them: when you tap
**Refresh tools**, when you connect, add a key or change it, when you
**Review** a changed tool, and when a chat message needs its tools. Buddy keeps
a server's list only while it runs, so the first message that needs a server's
tools after Buddy starts lists them; later messages reuse that list for as long
as the server says it stays current, or for 24 hours when it doesn't say, and
the first message after that lists them again. A message waits at most about
10 seconds for a server's tools: a server that hasn't answered by then offers
none for that message and reads **Error**, and the next message asks it again.
**Connect** and **Refresh tools** wait up to 30 seconds. A server whose
security certificate this device doesn't trust (a self-signed server, or a
network that inspects https) is named as such, not as unreachable.

Each row also ends with a **⋮** whose menu holds:

- **Share**: saves the server as a Buddy share file, `.bs` (on a phone, the share
  sheet opens) for another Buddy to import. If the server has an API key or
  token, Buddy first asks whether to include it: **Share without key** (the
  default) leaves it out, so whoever imports the file adds their own;
  **Include key** puts it in the file, and anyone who gets the file can use
  the server as you. If the server's address looks personal (a long id or
  token in its path or host name, as ModelScope's and Zapier's hosted
  addresses have), the address may be a secret too: with a key, **Share
  without key** leaves the address out as well. With no key saved, Buddy asks
  about the address alone: **Share without address** (the default) leaves it
  out, so whoever imports the file enters their own, and **Include address**
  puts it in. The file never holds your tool choices or approvals.
- **Delete** (red; not for a built-in server): after you confirm, the server
  disappears and **Item deleted**
  offers **Undo** for eight seconds. Undo restores the server and its key. Once
  the toast closes, Buddy deletes both and keeps only the server's name:
  agents that used it show it under that name, grayed, with **Not added**.

To add a server someone shared, choose **+** (**Add server**) → **Import from file**,
or drop a `.bs` file on the list on a computer, or open the file in
Buddy from another app (Files, Finder, a mail or chat app). Buddy opens the
add page filled in from the file (with its key, if the file has one); choose
**Connect**, pick the tools and their approval, and **Save**, as for any
server. If a server with the same address is already in your list, Buddy
says so first: **Open** opens that server, **Add a copy** opens the add page
as for a new one, and **Cancel** does neither. A shared Context7 or GitHub
file opens that built-in server's setup filled in instead; saving it changes
that server, never adds a second one. A file that isn't a Buddy MCP server is
refused with “This file isn't a Buddy MCP server.”, and a `.bs` that holds
no agent, skill or server with “This file isn't a Buddy agent, skill or MCP
server.” On Android, if your phone closes Buddy in the background while a page
or question opened from another app's file is still open, reopening Buddy
opens it again with the same file; once you have saved or left it, it doesn't
come back.

## A server's page

Tap a server to change its tools' switches and approval, or:

- **Refresh tools**: list them again now. While it runs, the row is grayed
  and a spinning **Stop** takes the tools' place above; tap it to end the
  refresh and leave the page as it was.
- **Replace key** (**Replace URL** for a key in the URL), or **Add key** while
  none is saved here (for GitHub, its setup). For a key in the URL, enter the
  server's whole URL with the key in it: **Save** stays grayed until the field
  holds one. Context7 also has **Add key**
  while it has none, and **Remove key** once it has one. GitHub with its
  token also has **Remove key** and **Set up again**.
- **Delete server** (not for a built-in server): the same eight-second
  **Undo** as the list. The server and its key remain on this device until
  the toast closes.

The tools show as you saved them (or as Buddy last listed them while the app
is open), with when Buddy last checked the server. Changes to switches and
approval save at once.

If a server changes a tool (its name, description, inputs or hints), the tool
shows **Changed** and chats stop offering it. **Review** asks the server for
the new version if Buddy doesn't have it yet, then shows what changed,
before and now: the name, the description, each input added, removed or
changed, the rest of the input schema (with its list of required inputs when
only their order changed, or one was named that the tool doesn't take, and
with an empty list of inputs added or dropped) and the server's hints. A
description whose only change is spaces or line breaks at its start or end
says so, and so does a name whose only change is a title the server now
sends, or no longer sends, that reads as the name. If nothing there shows
what changed, Review shows the tool's whole definition before and now.
**Accept**
offers it again, on as before but set back to **Always ask**, unless it's
a tool Buddy reviewed as read-only for that built-in server, which keeps its
approval. A tool the server added later shows **New** and stays off until you
turn it on.

## Privacy

Requests you allow, and whatever the AI puts in them (which can include parts
of your chat), go to the server and the company that runs it. API keys and
tokens stay in your device's key store and go only to their own server, unless
you include them in a backup or, with **Include key**, in a shared server file.
See [Privacy](../privacy.md).
