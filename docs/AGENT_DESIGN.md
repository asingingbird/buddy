# Buddy Agent Module — Design

Status: historical design, implemented in part; current clarification (2026-11-01).
Agents exist for Chat and Draw (document schema v2).
The sections below retain design intent rather than guaranteeing every proposed control.

Current behavior: manage agents in Settings → Agents. Restore writes the saved
revision immediately, rather than loading an unsaved editor draft. Workshop
has a full model/options bar, and Apply merges checked fields against the saved
base while flagging competing edits. Proposals carry the version they read;
stale proposals are refused. Schemas are Dart constants with no asset upgrade
path. The tool is `workshop__agent_get`; no `list_changed` notification is
sent. Collapsible editor sections, image avatars, long-press menus and cascade
delete foreign keys described below are not implemented.

Workshop Undo asks the helper (owner, 2026-11-20, UNDO-AI A2, UNDO-AI.2 A,
UNDO-AI.3 A): Buddy reverts nothing itself; the helper proposes the earlier
versions, or deletions, from Buddy's records, and the user applies them or
answers its question (§7.2). A failed draft check says “Could not
complete: Draft check” / “未能完成：草稿检查”, never “OK”; successful check results
and problem counts are unchanged.

Current owner cutover (requests 06 A / 07 A): skills are name, description and
one Markdown Instructions body, source-first with optional Preview. Save uses
the shared leading checkmark. Draw agents have live, ordered prompt skills and
model-aware local defaults; they never enable Chat tools. The current document
formats are `buddy.agent/2` and `buddy.skill/2`; old `/1` payloads are explicit
read boundaries, not current editable schemas.

Round 79 owner decisions: imported agent/skill documents and Workshop proposals
must use at most one trimmed emoji/character for an avatar (a grapheme), or none;
reserved `file:` values are left alone. Invalid imports display the localized
avatar error and cannot be imported. Previously saved longer avatar text stays
stored and remains editable/restorable; circles and import titles draw its first
grapheme. Agent/skill descriptions keep their separator dot joined to the lead
by a no-break space; their trailing model/count text remains whole where it
fits a line, and a part wider than the row wraps between its words, as before
round 80 (a single word wider than the row still breaks inside it). In
Settings › Agents, where the model and skill count would leave a row's
description no room, the description's first words keep the first line,
ending "… ·", and the model is drawn smaller, down to 0.6 of its size, beside
the count, or, where even that doesn't fit, on a line of its own above it,
wrapping between its words at 0.6 where wider than the line even then; where
not even the description's first word fits a line with "… ·", the model and
count are drawn alone, as before (owner, 2026-11-18, REG-303.30 C).

Round 80 adds a shaping-safety bound: each name, description and avatar
character may contain at most 64 UTF-16 units, including combining marks;
an image avatar's `file:` id may contain at most 64 units. Existing stored
values are not rewritten. Circles use their initial/icon fallback for an
oversized first character, and preview/diff text stops at a whole character
before an oversized cluster or its total display-unit budget.
Owner, 2026-11-18, AGT-48 A: import and the Workshop also refuse such a
character in instructions or a Draw prompt prefix ("Contains a character too
complex to display safely."), under the field that holds it: "Instructions",
or "Document" for a hand-made file's prompt prefix written apart from its
instructions. The agent editor shows a saved name or
description holding one as a notice with **Replace name** or **Replace
description**, Save waiting for the replacement, as AGT-48.legacy A does for a
skill's description, the notice centred under the fields as the skill
editor's is (owner, 2026-11-19, AGT-52.4 B); the avatar picker opens empty
for such an avatar; and Settings › Agents and Skills and Chat's agent row
draw such a name up to that character, then "…". Nothing saved changes until
a replacement is saved.
Owner, 2026-11-19, too-complex characters: reject at every way in. The
checker refuses such a character in a name, description, avatar,
instructions or prompt prefix in every mode, the editors' included, with
"Contains a character too complex to display safely." under the field's
name (a name or description holding one said "At most N characters, please."
before; leading whitespace doesn't hide one), so the editors' Save,
Duplicate and History's Restore refuse it as import and the Workshop do,
Duplicate's message followed by that reason. A
backup leaves such items out (§8).
Each list of changes (an import's conflicts, the Workshop's Changes, History,
a backup's skill conflicts) shows at most 1,000 rows, then "…" (owner,
2026-11-18, AGT-50 A).

The Workshop server lookup shortens custom token-bearing host names to their
last two domain labels, without exposing secret labels to the helper provider.
Servers awaiting their eight-second Delete Undo are absent from the helper list.

Legacy non-empty `knowledge` is appended once as `\n\n### Reference\n<knowledge>`
(empty instructions start at the heading); empty knowledge creates no heading.
Database migration preserves IDs, links, origin and timestamps. Incoming old
documents, backups and revision/deletedSkill recovery snapshots use the same
decoder. Purged standalone deleted-skill revisions are not resurrected. Legacy
skill Web grants move to linked Chat agent settings only where unset; explicit
Off and current manual toggles win. Imported standalone old skills grant no
tools, with a visible notice. Markdown never executes or authorizes tools.

Skill Share emits UTF-8 `.md`: YAML `name` and `description` front matter,
followed by the exact Instructions body. Import and paste accept bare Markdown
or front matter; metadata fills only empty fields, the body goes to Instructions,
and ignored unknown keys are reported. Invalid UTF-8/NUL files are refused.
Front matter is bounded before YAML parsing: no anchors, aliases or complex
keys, bounded collection nesting, and at most 8,192 UTF-16 code units when it
holds a flow collection (`[` or `{`), whose deep nesting makes YAML's lexer
quadratic. Without `[`/`{` it is read at any length (a hand-written SKILL.md's
long front matter; the import file cap still applies; a file over 1 MiB is
parsed off the UI isolate), and Share's own front matter (name and description
as one-line JSON strings) is read as JSON without YAML, so every description a
skill can have round-trips (owner, 2026-11-15). Invalid
front matter is refused on import and stays editable when pasted. Markdown
imports carry no avatar; identical re-imports reuse the skill, and replacing its
content preserves the library avatar.
The file action sits 16 px below the body in a 48 px target.

## 1. Goal and principles

An agent in Buddy today is a name, one instruction and an optional pinned
model. This design turns it into something a user can shape into a real
specialist, and lets them build and improve one with the models they already
have in Buddy.

An agent is defined by exactly five parts:

| Part | What it holds |
| --- | --- |
| **Identity** | name, avatar, one-line description |
| **Instructions** | the persona and rules (today's system prompt) |
| **Model** | the pinned model, or "use the current one" |
| **Settings** | Chat temperature/reasoning/tools, or model-aware Draw defaults |
| **Skills** | reusable Markdown instructions, shared between agents |

Greetings, starter prompts, knowledge and memory are not separate parts: an
opening line belongs in the instructions, and a body of knowledge is a skill.

Principles:

1. **An agent is a preset, not a mode.** Selecting one fills the chat's
   existing model and option bar; the user can still change anything for the
   current chat. The chat screen keeps its layout.
2. **Skills are the unit of reuse.** Write "Cite sources" or "IELTS rubric"
   once, attach it to any number of agents. There is one copy of each skill:
   editing it changes every agent that uses it, at once, from their next
   message. No agent keeps a private copy.
3. **Every AI edit is a proposal.** When a model writes or improves an agent,
   the user sees a diff of what would change and accepts or rejects each part.
   Nothing is saved silently.
4. **Everything stays on the device.** Agents, skills and their history live in
   the local database and are erased by Delete all data; agents and skills
   are covered by backup and export. They reach only the model providers the
   user configured.
5. **Skills go straight into the system message.** Every skill an agent has
   is sent in full with every message, after the agent's instructions
   (§4.2). This is simple and works the same on every model; the editor shows
   what it costs. Loading skills on demand is left for later (§11).
6. **No hidden trimming.** Buddy never shortens an agent's instructions or
   skills to make them fit. If a request is too large for the model, the
   provider's error is shown and the user picks a model with a larger context
   or slims the agent down; the editor shows the sizes so this is not a
   surprise.

## 2. Concepts

```text
Agent ──has──▶ Skill (many-to-many: the agent's set of skills)
  │               │
  │               └── instructions (one Markdown body)
  │
  ├── identity (name, avatar, description)
  ├── instructions (persona)
  ├── model (pinned ref or none)
  └── settings (temperature, reasoning, tools)
```

- **Agent**: what the user picks in chat. Owns its identity, instructions,
  model and settings, and the set of skills the user added to it.
- **Skill**: a named Markdown body in the user's **skill library**, with a
  description for management. Instructions are added to every linked agent's
  composed prompt, and to any chat or Workshop conversation that turns the
  skill on (§4.1, §4.2), without tool grants. A skill belongs
  to no agent: the user adds skills from the library to an agent and removes
  them again. Deleting a skill from the library removes it from every agent
  that has it (after a warning listing them) and from every conversation's
  Skills choice.
- **Revision**: a saved snapshot of an agent or skill, kept so an AI edit or a
  manual change can be undone (§7.4).

Every agent and skill in the database is the user's own: Buddy ships none of
them, and every one can be edited and deleted. The Workshop's helper (§7.6) is
part of the app, not an agent the user owns: it does not appear in the Agents
list, has no profile to view or edit, and cannot be picked in chat.

## 3. Data model

The current schema includes these tables. All tables are local, plain text, and erased by
Delete all data. Agents, skills and their links are in the config export
(§8); revisions are not (§3.5).

### 3.1 `agents` (extended)

Existing columns stay (`id`, `name`, `surface`, `systemPrompt`,
`promptPrefix`, `modelRef`, `sortOrder`, `createdAt`, `updatedAt`). Added:

| Column | Type | Meaning |
| --- | --- | --- |
| `avatar` | text, default `''` | an emoji, or `file:<attachmentId>` for an image |
| `description` | text, default `''` | one line shown in pickers and lists: folded to one line wherever the agent is saved, as a skill's (owner, 2026-11-28, AGT-57.1 A) |
| `settings` | text (JSON), default `'{}'` | §3.3 |
| `origin` | text, default `'user'` | `user`, `imported`, `ai`: who created it; never changes |

`systemPrompt` keeps its meaning and is shown in the UI as **Instructions**.
No rename: renaming a column buys nothing and costs a migration hazard.

### 3.2 `skills` (new)

| Column | Type | Meaning |
| --- | --- | --- |
| `id` | text, primary key | |
| `name` | text | "Cite sources", "IELTS speaking rubric"; unique in the library ignoring case, so pickers and imports can tell skills apart |
| `avatar` | text, default `''` | emoji |
| `description` | text, default `''` | one line shown in the library and pickers |
| `instructions` | text, default `''` | one Markdown body, including reference material |
| `origin` | text, default `'user'` | as for agents |
| `createdAt`, `updatedAt` | integer | |

`instructions` is the sole Markdown source; imported text is copied into it,
so the skill never depends on an external file. Legacy `knowledge` and `tools`
columns are removed after migrating content and effective linked Chat grants.
There is no body size cap; the editor shows composed size and provider limits.

### 3.3 `agents.settings` JSON

```jsonc
{
  "temperature": 0.3,          // null = model default
  "reasoningEffort": "medium", // null = model default
  "tools": ["web"]             // user-facing capability; expands to both Web wire tools
}
```

A missing key means "not set by the agent": the chat keeps whatever the user
already had for that option. This is what makes an agent a preset, not a lock.

`reasoningEffort` accepts `minimal`, `low`, `medium`, `high`, `xhigh`, `max`, or
null (Auto). UI labels are Min/Low/Med/High/XHigh/Max, localized through
`reasoningEffortLabel`. Chat and Workshop panels offer an effort dropdown
(`PanelDropdown`) listing Auto followed by the model's supported tiers (all six,
minus tiers marked or learned unsupported, when support is unknown); it is
disabled when the model takes no effort. They display effective effort without a fallback badge;
stored unsupported values remain unchanged and are routed to a supported tier,
including Min → Low when minimal is unavailable (or the lowest higher tier if
Low is also unavailable).

Draw uses `settings.draw`: missing keys mean Keep current, null means Model
default, and explicit values are `size`, `aspectRatio`, `imageSize`, `quality`
(strings) or `n` (integer image count, 1–4). Capabilities expose concrete pixel size
OR aspect ratio plus resolution, not two independent size families. Unsupported
stored values remain visible with an explanation but are never sent. Image count
uses the existing image service behavior, including separately billed calls.
The Draw model pin is absent for Keep current, empty for Model default, or a
valid ref. Applying a preset only changes local canvas options, not saved global
preferences. Startup model precedence below remains unchanged.
Opening the editor never starts a Draw canvas or reads credentials. It uses an
already-live canvas model when available, otherwise the remembered canvas model
and then the recent image-model fallback to display supported choices.
No setting gives an agent access to agent editing: that ability belongs only to
the Workshop's built-in helper (§7.6), which is not an agent row.

The former search/fetch controls are one **Web access** capability (联网访问; both tools, search and page reading; named Web search until 2026-11-20, WEB-1 A). Current agent settings
emit `web`; old `web_search`/`web_fetch` values are normalized at legacy read
boundaries. Either legacy On means Web On; only all present values Off means
Web Off. An explicit current `web` wins, even Off. Legacy skill grants are
folded into linked Chat agent settings only when that agent leaves Web unset.
The visible turn toggle still overrides the resulting agent preset. Startup
migration does not change edit timestamps or create revisions. Remembered
Chat/Workshop defaults use the legacy pair only when the new key is absent.


### 3.4 `agent_skills` (new, join table)

| Column | Type | Meaning |
| --- | --- | --- |
| `agentId` | text | references `agents.id`, cascade delete |
| `skillId` | text | references `skills.id`, cascade delete |
| `addedAt` | integer | when the skill was added to the agent |

Primary key `(agentId, skillId)`. A row means "this agent has this skill";
removing the skill from the agent deletes the row. There is no per-agent
on/off switch and no manual ordering: skills are written into the system
message in the order they were added (§4.2).

### 3.5 `agent_revisions` (new)

| Column | Type | Meaning |
| --- | --- | --- |
| `id` | text, primary key | |
| `targetType` | text | `agent` or `skill` |
| `targetId` | text | |
| `snapshot` | text (JSON) | the full row (plus skill links for an agent) before the change |
| `source` | text | `manual`, `ai`, `import`, `restore` |
| `note` | text, default `''` | e.g. the request the user gave the AI |
| `createdAt` | integer | |

A revision is written **before** every save, so the newest revision is always
"how it was before the last change". Kept: the newest 20 per target. They are
part of the user's data, so they are deleted with the target and by Delete all
data, and are not exported (export carries the current version only).

### 3.6 `sessions` and `messages` (extended)

Workshop sessions reuse the chat tables, so they get chat's storage, history
list, backup and Delete all data behaviour for free.

| Change | Meaning |
| --- | --- |
| `sessions.kind` text, default `'chat'` | `chat` or `workshop`. The chat history list shows only `chat`; the Workshop's own list shows only `workshop` (§7.3) |
| `sessions.target` text (JSON), nullable | Workshop only: `{ "type": "agent" \| "skill", "id": "…" }`, the target it is working on |
| `sessions.skill_choice` text (JSON), nullable (schema v6) | Chat and Workshop: `{ "on": [ids], "fromAgent": [ids], "agentSkills": [ids] }`, the skills on in this conversation, which of them came from its agent, and the agent's own skill list when the choice last followed it (so an edit made while the conversation was closed is followed on reopen, §4.1; absent with no agent). Null for a conversation saved before the choice existed: it starts from its agent's skills. An id that no longer names a skill is skipped when read, so a deleted skill drops out everywhere |
| message part `ProposalPart` | Workshop only: a proposal on the helper's reply: document, summary, state (`open`, `applied`, `discarded`, `superseded`), read version/base snapshot and explicit rejected sections |

Message roles stay `system`, `user`, `assistant` and `tool`; no provider
adapter changes. `ProposalPart` is stored with the other parts of a message
(the `parts` JSON column), and the chat screen never shows it. Provider messages
do not contain proposal parts; Workshop supplies the latest proposal's own keys
and structured user-choice notes as helper system text (§7.2).

## 4. How a turn uses an agent

### 4.1 Selecting an agent fills the chat options

When the user picks an agent in chat (today's `AgentOptionRow` / picker):

1. If the agent pins a model, the chat switches to it.
2. Each setting the agent defines (temperature, reasoning effort, tools) is
   written into the chat's option bar state.
3. Settings the agent leaves unset are not touched.

The option bar then shows a small **agent** marker on any value that came from
the agent. Changing a value in the bar overrides it for the current chat only;
the agent itself is unchanged. A **Reset to agent** button at the end of the
options' agent row restores the agent's values.

**Skills** are the conversation's own choice (the Skills option, beside MCP
servers), and an agent's skills are a preset in it, not a replacement:

1. Picking an agent turns its skills on in this chat. Skills already on stay
   on and stay the user's.
2. Switching to another agent, or to No agent, turns off the skills that came
   from the previous agent; skills the user turned on themselves stay,
   including one that agent also has. The new agent's skills turn on.
3. Reset to agent turns the agent's skills back on (any the user turned off
   in this chat) and leaves the user's extra skills alone.
4. The choice is a set keyed by skill id, with where each came from (the
   agent, the user, or both) kept apart: a skill is on once, sent once,
   counted once and listed once, with the agent marker when it is the
   agent's.

An agent with no skills leaves the choice alone, as for any option it leaves
unset. Turning an agent's skill off changes this chat only, never the agent.
A new chat starts from the selected agent's skills; a reopened chat restores
the choice saved with it (§3.6). Incognito may use skills (their text goes to
the model's provider with every message, as in any chat; unlike MCP servers
they call nothing themselves), but its choice ends with the chat. When the
selected agent's skills are edited, skills it gained turn on and skills it
dropped turn off if they came from it, whether the chat is open or reopened
later: the choice keeps the agent's skill list from its last sync for this.
A reopened chat whose agent is gone (deleted, or no longer a Chat agent)
turns off the skills that came from it, as choosing No agent does. MCP
servers keep their own rule: the agent sets each server On
or Off or leaves it unchanged, and servers it leaves unchanged keep the
chat's choice.

Why: the user already understands the option bar. An agent that silently
overrode it on every turn would make the bar lie about what is being sent.

Draw restores its selected agent's instructions at launch without reapplying
the pin over the canvas's last valid model choice. If that saved canvas model
is absent or unavailable, a valid selected-agent pin wins before the normal
recent-image-model fallback. Explicitly selecting an agent during use still
applies its valid image-model pin.
Selection is persisted even while the model list reloads. Its pin and Draw
defaults apply when models become available, only if that agent is still selected.

Draw has the same **Skills** option, in its AGENTS card right under the
agent row (Draw has no MCP servers), with its count in the options bar right
after the agent cell (owner, 2026-11-16), both also while the library is
empty (owner, 2026-11-16: shown as the agent row is, so the user finds them).
Draw's agent is one app-wide selection (`draw.agentId`), not a drawing's, so
its skills choice is one too, saved beside it as `draw.skills` (the
`SkillChoice` and the agent it follows). It follows the Draw agent by the
rules above: picking an agent turns its skills on, leaving it (another agent,
No agent, the agent deleted or moved to Chat) turns off those that came from
it and keeps the user's own, Reset to agent in the sheet turns them back on,
and edits to the agent's skills apply as in an open chat, also when made
while Buddy was closed. With no agent, the user's own skills still apply. A
restore that gives skills new ids (a merge keeping the library's skill)
remaps Draw's choice from the file as it remaps a chat's, once the skills are
restored, so the user's own Draw skills stay on; a local choice the file
doesn't replace is left as it is. The sheet's size line reads "Added to every
image prompt" in Draw (`SkillsSheetConfig.sizeLine`).

### 4.2 The system message

The agent's instructions and the skills on in the conversation become the
single leading system message, composed fresh at the start of every turn:

```text
<agent instructions>

# Skills

## IELTS speaking rubric
<skill Markdown instructions, including any Reference section>

## Cite sources
<skill instructions>
```

- Each skill appears once, under its name: the agent's skills first, in the
  order they were added to it, then the others in library order (the order
  the Skills sheet lists them). Reference content is already part of the
  stored Markdown body after legacy decoding.
- Instructions and skill text are inserted exactly as written; Buddy adds
  only the headings shown above and never rewrites the user's own headings
  or Markdown. Skill names cannot contain line breaks (§7.7, checker rule 1),
  so a name is always a single heading line.
- Empty parts are left out: no Skills heading when there are no nonempty skill
  bodies. With no agent, the message is the Skills section alone; no agent
  and no skill on, or an agent with no instructions and no skill on, sends
  no system message.
- Every skill is sent with every message, whether or not the conversation
  needs it. There is no tool for loading skills and nothing to remember
  between turns, so it works the same on every model, with or without tool
  support.
- `LlmService` already folds its search rule into the leading system
  message, so there is still exactly one.
- The composed message is what `ChatController` puts in `ChatTurnRequest`, so
  the LLM layer needs no agent knowledge. It is composed from `AgentRegistry`
  (§7.7) at the start of every turn, so an edited agent or skill applies from
  the next message in every chat, without a restart. Switching agents
  mid-chat switches the system message from the next message.
- The Workshop composes its helper's message the same way: the helper's
  instructions first and unchanged, then the skills on in that conversation
  under `# Skills`, then the Workshop's own context (§7.6).
- Buddy has no on-device chat models (they were removed), so every model an
  agent runs on is a provider's.

### 4.3 Tools

A turn's Web choice comes from the visible Chat toggle, initialized from
the agent's explicit Web preset where present, otherwise the remembered chat
choice. Skills are Markdown only and contribute no tool permissions. Draw
composes its agent's prompt prefix and the skills on in Draw (the agent's in
its order, then the user's own; §4.1) into its image instruction, in front of
the prompt, as §4.2 composes the system message, but offers no Chat tools.

Tools are offered only when the model's `caps.tools` is true. If an agent
enables Web on a model that cannot use tools, its text is still sent and the
existing capability warning names the agent; Markdown is never interpreted as
permission to add tools.

### 4.4 Size

Everything is sent as it is: Buddy never caps, trims or summarises an agent's
instructions or its skills. If a request does not fit the model's context
window, the provider rejects it and the chat shows that error, exactly as for
any other over-long chat. The fix is the user's choice: switch to a model with
a larger context, remove a skill, or slim one down.

Because every skill goes with every message, an agent's size is a recurring
cost. The agent editor shows the total sent with every message (instructions
plus all skills) and each skill's own size, next to the pinned (or current)
model's context window (§5.2), so a heavy skill is easy to spot. The Skills
sheet in Chat and the Workshop shows the same figures for the conversation:
instructions plus the skills on, each skill's size, and the current model's
context window. The user guide advises keeping skills focused. The figures
inform; they never block saving or sending. Draw's sheet shows the
instruction's size alone: image models state no context window, so it passes
none (0) and the sheet leaves out the context line.

An agent that turns MCP servers on sends their tool definitions with every
message too: the editor's total adds them, with one line per server, counted
from the definitions saved with the user's tool choices, so no server is
contacted (MCP_PLAN §7).

## 5. User interface

### 5.1 Where things live

Defining agents lives in Settings, in three sections in this order, above Web
access: **Agents**, **Skills** and **MCP servers** (owner, 2026-11-14). The
**Workshop**, where the built-in helper builds and edits them, is a tool of
its own (under Tools by default, §7). Chat only *uses* agents: it
never edits them and shows no proposal UI.

| Place | What the user does there |
| --- | --- |
| **Chat → agent row** (exists) | pick an agent for this chat; the picker header's management action opens Settings › Agents, where agents can be edited |
| **Settings › Agents** (`/settings/agents`) | browse, create, edit, duplicate, share, delete, reorder agents; *Edit with AI* is in the agent editor, not on the row |
| **Settings › Skills** (`/settings/skills`) | the skill library: browse, create, edit, share, delete skills; see how many agents have each |
| **Workshop** (a tool, `/workshop`) | the built-in helper creates and edits agents and skills, with full diffs; past sessions are in its history drawer, like chats (§7) |
| **Agent editor** (rebuilt) | edit the five parts by hand; *Edit with AI* opens the Workshop on this agent |
| **Skill editor** (new) | edit a skill by hand; *Edit with AI* opens the Workshop on this skill |

The Agents and Skills pages each have a search field over their list and the
same Import (either kind of file): Import in the round + at the page's foot,
or a file dropped anywhere on the page below the search row, on a desktop
(owner, 2026-11-16, request 34). The + (New agent, New skill, MCP servers'
Add server) fans out three round buttons on a quarter circle round itself,
from straight up to the page side, over a dimmed page: Import from file,
Create in the Workshop (a new Workshop session) and Create from scratch (the
editor; for MCP servers, a custom server's setup). A tap on the page, the ×,
Escape or Back closes them; the first has the focus as they open (owner,
2026-11-21; named Create in the Workshop and Create from scratch on
2026-11-23 and Import from file on 2026-11-24, both the owner's). Each list row is an avatar, name and description; an agent row
also shows its model name and skill count. An agent row ends with a ⋮ whose
menu holds Duplicate, Share and a red Delete, a skill row with one holding
Share and a red Delete, each after its icon (owner, 2026-11-19, MENU-1 A;
icon buttons from request 33 until then). A skill row
takes the same 72 px minimum slot as an agent row and the agent editor's MCP
rows, its content centred in it; a taller row grows (owner, 2026-11-18,
XC-66.1 A). Every
link to the skill library (the Skills sheet's header, its empty line) opens
Settings › Skills.

### 5.2 Agent editor

One scrolling page, in six sections, each collapsible (a Draw agent's has no
MCP servers). It is the manual
editor: AI help happens in the Workshop (§7), reached from **Edit with AI**.

```text
┌──────────────────────────────────────────────┐
│ ← Edit agent          🛠 Edit with AI ✓ Save  │
├──────────────────────────────────────────────┤
│ IDENTITY                                     │
│  [🧑‍🏫]  Name ______________________________   │
│        Description _______________________   │
│                                              │
│ INSTRUCTIONS  ~620 tok    ↺ History ▷ Test   │
│  ┌────────────────────────────────────────┐  │
│  │ You are a patient IELTS speaking coach…│  │
│  └────────────────────────────────────────┘  │
│                                              │
│ MODEL                                        │
│  Claude Sonnet 4.5                    ✕  ›   │
│                                              │
│ SETTINGS                                     │
│  Temperature   ○ Model default  ● 0.3        │
│  Reasoning     ● Model default  ○ …          │
│  Web access                                  │
│                ○ Leave as is ● On ○ Off      │
│                                              │
│ SKILLS                                       │
│  🎯 IELTS speaking rubric    ~900 tok   ✎  ✕ │
│  📚 Cite sources             ~120 tok   ✎  ✕ │
│  + Add from library                          │
│                                              │
│ MCP SERVERS                                  │
│  📘 Context7                   ━◉   ✎  ✕     │
│     On in chats with this agent              │
│  🐙 GitHub                     ◯━   ✎  ✕     │
│     Off in chats with this agent             │
│  + Add from library                          │
│                                              │
│  Sent with every message: ~2,410 tokens      │
│  Instructions, all skills and the tools of   │
│  its MCP servers                             │
│  Context7 tools: ~1,200 tokens               │
│  Claude Sonnet 4.5 holds 200,000 tokens      │
└──────────────────────────────────────────────┘
```

- **Identity**: tapping the avatar opens an emoji picker with an "Image…"
  option. Name is required (as today); description is optional.
- **Instructions**: a multi-line editor that grows with its content, with a
  live size estimate.
- **Model**: today's row. Clearing it means "use whatever the chat has".
- **Settings**: each setting has three states: *model default*, a value, or
  *leave as is* (for Web access, one row that turns on both `web_search` and
  `web_fetch`: *leave as is*, *on*, *off*). "Leave as is" is the default for a
  new agent, so an agent
  only changes what the user deliberately set. Settings the selected model
  can't use are greyed out with the reason, the same rule as the chat option
  bar.
- **Skills**: the skills this agent has, in the order they were added. Each
  row has ✎ (open the skill in the skill editor; on Back the agent is read
  again, as after History, since that editor's Used by can open and save this
  agent too) and ✕ (remove it from this agent; the skill stays in the
  library). **+ Add from library** opens a picker of the library's skills not
  already on this agent, with search and *New skill*.
- **MCP servers** (Chat agents only; Draw has no MCP servers), drawn like
  Skills, right after it (owner, 2026-11-16, REQ-32): one row per server the
  agent names, with its icon, its name and what picking the agent does with
  it ("On in chats with this agent" / "Off in chats with this agent"; as
  Chat's MCP servers sheet, "Needs its address" in its place for a server
  without its address, greyed with its switch off and locked and ✎ to enter
  it, the agent's choice kept for when it is; "Needs a key" or "Error" for
  a server missing its key or whose last ask failed), a
  switch that turns it on or off for the agent, ✎ **Edit server** (opens the
  server's page in Settings › MCP servers; Back returns to the editor with
  the edits kept) and ✕ **Remove from this agent** (the chat's own choice
  again, what *leave as is* means for a setting). Where ✎ and ✕ beside the
  switch would leave a row's text less than about 14 characters (14 of 14 px at
  the text scale, past the row's padding, icon and gaps, the switch counted as
  Material's 52 px and two 48 px buttons: every phone held upright), they go
  under the text at the row's end; the switch stays at
  the row's end, the line under the name wraps rather than being cut, and wider
  rows keep them beside it. At larger text, a narrow tablet window follows the
  phone layout when the text would get under about 14 characters; at ×1.0 every
  window wider than 600 px, a phone on its side included, keeps them beside it.
  A screen reader and Tab reach the switch,
  ✎, then ✕ either way (owner, 2026-11-19, REG-275 A). A server the agent names
  that isn't set up on this device stays listed until removed, greyed as a
  server without its address is, under the name it had when its delete was
  committed on this device (after its Undo; Buddy keeps each deleted
  server's name as a setting, which a restart and a backup's settings
  keep, and a Replace restore that removes a server keeps its name too),
  or "MCP server · <last 4 of its id>" when Buddy kept none, and
  the kept name with " · <last 4>" when another server reads the same; under
  it "Not added" (未添加), its switch greyed but showing the agent's saved
  On or Off, ✎ greyed, and ✕ working in an enabled row's colour (owner,
  2026-11-18, REG-276.2). A server set up again with that id shows its own
  title. The checker's warning keeps "This MCP server isn't set up on this
  device. Chats ignore it.", though no screen shows it now; History's and
  the Workshop's settings diffs name such a server as the editor does,
  once the names have loaded. With none: "No MCP servers yet.
  Add the ones this agent's chats need, so it can use their tools." **+ Add
  from library** opens a picker (titled MCP servers, with search) of the
  servers added in Settings that the agent doesn't have; its **+** (**Add
  server**) opens a custom server's setup and adds the server saved there
  (the gallery it opened went on 2026-11-21); picking a server adds it
  turned on. The stored value is unchanged: `mcp:<id>` true, false or absent
  in the agent's tools, so a Workshop proposal or agent file that sets a
  server shows here. There are no per-server rows under Web access.
- **Size**: what is sent with every message (instructions plus all skills,
  plus the tools of the MCP servers it turns on) and each skill's own size,
  beside the model's context window, as information only (§4.4). It never
  blocks saving. A Draw agent's box says it in Draw's words: "Added to every
  image prompt: ~N tokens", "Prompt prefix plus all skills" (owner,
  2026-11-16, DRAW-30.1). The context-window line follows the pinned model
  on either surface: image models state no context window, so a Draw agent's
  box has the line only when its image model's settings give one.
- **History** opens the revision list (§7.4). **Test** opens a
  new chat, or a new Draw canvas, with the agent selected (§5.4). Both sit
  in the Instructions row (Prompt prefix for a Draw agent), as the skill
  editor's History, Import and Preview do (owner, 2026-11-20; they were at
  the page's foot, Test named "Test this agent").
- **Leaving with unsaved changes** asks to save or discard, as other editors do.

### 5.3 Skill editor

```text
┌──────────────────────────────────────────────┐
│ ← Edit skill          🛠 Edit with AI ✓ Save  │
├──────────────────────────────────────────────┤
│  [🎯]  Name ______________________________   │
│        Description _______________________   │
│                                              │
│ INSTRUCTIONS  ↺ History ⇪ Import 👁 Preview   │
│  ┌────────────────────────────────────────┐  │
│  │ ## Rubric                              │  │
│  │ Score each answer on four criteria…    │  │
│  │ ### Reference                          │  │
│  │ Band 7: speaks at length without…      │  │
│  └────────────────────────────────────────┘  │
│ USED BY 3 AGENTS                             │
│  (🧑‍🏫 IELTS tutor) (🎤 Interview coach) …     │
└──────────────────────────────────────────────┘
```

- **Name** is required and unique in the library (ignoring case), so pickers
  and imports can tell skills apart. It is also the skill's heading in the
  system message (§4.2).
- **Description** is optional: one line shown in the library and pickers. It
  is not sent to the model. A saved description holding a character over the
  drawable bound is kept out of the field: a notice and **Replace
  description** open an empty replacement draft, and Save is unavailable
  until the unsafe description is replaced. Opening, replacing or discarding
  writes nothing; only Save, with its checks, replaces the original (owner,
  2026-11-18, AGT-48.legacy A).
- **Instructions** is one Markdown source, initially editable. Preview renders
  that same source and Source returns without changing it. Import safely
  appends UTF-8 Markdown/text to Instructions, with optional front-matter
  metadata handling as specified above. History (a saved skill's versions),
  Import and Preview sit together in the Instructions row (owner,
  2026-11-16, request 30; Import has no ellipsis since 2026-11-20, the
  owner's exception to the picker-ellipsis rule).
- There is no Tools part: tools are agent settings only, and a skill never
  grants Web or agent editing.
- **Used by** lists the agents that have this skill, so the user knows what an
  edit will change; each is a pill that opens that agent's editor, and Back
  returns to the skill (request 30). Saving a skill that more than one agent
  has shows that list once more in a confirmation. (Workshop **Apply** shows
  no second confirmation: the Changes pane already carries the "Used by N
  agents" warning, §7.2.)

### 5.4 Test

The editor's **Test** button (named "Test this agent" until 2026-11-20),
beside History above the instructions, is there
for Chat and Draw agents (owner, 2026-11-16, REQ-31: no separate test
window). It opens a **new chat** for a Chat agent, or a **new Draw canvas**
for a Draw agent, with the agent selected there exactly as picking it in that
tool's agent picker does (§4.1): its model pin, its settings (temperature,
reasoning, Web access, MCP servers) and its skills applied, and for Draw its
image settings. The editor closes. The new chat is like any other: saved in
history and in backups, unless Incognito is on in Chat, which a new chat
keeps; Test then opens an Incognito chat, which isn't saved and turns no MCP
server on, whatever the agent sets (MCP_PLAN §12). A Draw canvas is always
saved.

It tests the saved agent. When the agent is new or has unsaved edits it asks
the editor's "Save changes?" first: **Save** saves and then tests the saved
agent; **Discard** tests the last saved version, or for an agent never saved
just closes the editor; dismissing the dialog stays in the editor.

Then, where opening the chat would close the pages under the editor (those
on the app's own navigator, opened from Settings), each goes back first as
Back would (owner, 2026-11-18, REG-270 A): an agent or skill editor there
with unsaved changes asks its own "Save changes?" over its own page (after
its Keep or Reload, when its saved version changed meanwhile); **Save** saves
it, **Discard** drops its changes, and dismissing stays in that editor, with
no chat opened; so does any other navigation that takes that editor away
meanwhile. A Workshop there closes as its Back closes it. The new chat or
canvas opens once they have all closed. A tab's pages, which opening the
chat keeps (the Workshop tab's), stay open there as before (the
coordinator's ruling, 2026-11-18).

### 5.5 Chat integration

Chat uses agents and never edits them: it has no proposal cards, no AI
editing panel and no agent-editing tools. All of that is in the Workshop
(§7).

- The existing agent row in the chat option area shows the agent's avatar and
  name.
- Values in the option bar that came from the agent show a small agent marker;
  *Reset to agent* is a button at the end of the options' agent row, shown
  once the user has changed one (§4.1); there is no separate Reset row.
- A warning appears when the agent enables tools the current model cannot use.
- **Skills** sits right after the agent in the option bar, before MCP
  servers (its cell shows how many are on), and both rows sit in the agent's
  card under the agent row, Skills first, also with an empty library and no
  server added (owner, 2026-11-16: the user finds them as the agent row),
  not in the Options card (owner, 2026-11-14, r53; order agent → Skills →
  MCP servers, owner, 2026-11-16). It opens the
  Skills sheet, as tall as the model picker and with its search (name or
  description): the agent's skills first under "Skills from <agent>", each with
  the agent marker, then "Other skills", a switch per skill with its size,
  and the size box (§4.4). The sheet has its own Reset to agent when one of
  the agent's skills is off: an icon button (the reset glyph, named "Reset to
  agent") on its title line before New skill and Manage skills, so the
  agent's section never moves (owner, 2026-11-15, REG-263.7); New skill (+)
  opens the skill editor over the sheet and turns on the skill it saves, as
  the agent picker's New agent selects its agent, and Manage skills opens
  Settings → Skills (owner, 2026-11-16). With an empty library the sheet says
  "Your skill library is empty. Add a skill under Settings → Skills." in
  place of the rows; while the library loads it shows a spinner there, and
  where it can't be read the general error sentence (owner, 2026-11-18,
  AGT-51.4 A). Skill pictures are centred on the 24 px column the MCP
  servers sheet's icons use, so the two sheets' names start alike (C67-4).
  Skills work with every model (they are text). The Workshop's options place
  them the same way, in the helper's card, and its Skills sheet has the
  same Reset for its target agent (§7.6).
- The agent picker header's management action opens Settings › Agents;
  choose an agent there to edit it. There is no direct selected-agent Edit
  action in Chat.
- The agent and skill pickers show a spinner while their list loads, the
  general error sentence when it can't be read, and the empty-library message
  when it loaded empty (owner, 2026-11-18, AGT-49.3 A); a loaded list shows
  its choices, search, exclusions, creation and **No agent**. The agent
  editor's **Add from library** under MCP servers does the same for the
  server list (owner, 2026-11-18, AGT-51.2 A).
- *Improve from this chat* is an action in the agent picker's header, beside
  New agent and Agents, for the selected agent, shown once the chat has
  messages and is not incognito; it closes the picker and the options and
  opens Workshop on this agent with this conversation attached as evidence
  (§7.3). Reset and conversation Improve are Chat-only actions; neither
  belongs in Draw or Workshop options.

## 6. Tools

Agent settings refer to Web by stable capability id `web`; skills have no tool
metadata. Buddy expands Web to both `web_search` and `web_fetch` at the wire
boundary. The general tool loop retains multi-round, parallel-call, stale-result
compaction and round-cap behavior.

### 6.1 Tool catalogue

| Tool id | What the model can do | Built on | Network |
| --- | --- | --- | --- |
| `web_search` | search the web | `SearchService` (exists) | the user's search engine |
| `web_fetch` | read a web page as Markdown | `WebFetcher` (new; replaces `PageFetcher`, and Scribe uses it too) | each fetched page's own site; no third-party service |

The catalogue is deliberately small. Tools that wrap other Buddy features
(dictionary, weather, convert) add little a model cannot already do. Clock and
arithmetic tools are left out too: models handle arithmetic, and a clock tool
would hand the provider the user's time zone, which is a privacy cost with no
real benefit. Creating and editing agents is a feature with its own internal
tools (§7.7), not an entry in this catalogue, so a user cannot attach it to a
skill.

#### `web_fetch`, the way coding agents do it

Claude Code's `WebFetch` and opencode's `webfetch` work the same way: fetch the
URL directly from the device, convert HTML to Markdown, cap the size, and hand
the text to the model. Buddy's `web_fetch` follows them, with one deliberate
difference: Claude Code then runs a second model call to extract what the
prompt asked for; Buddy does not, because that would send every page to a
model the user did not pick, and costs a call per page. The model reads the
Markdown itself, as in opencode.

- **Input**: `{ "url": "https://…", "offset": 0 }`. `offset` is optional and
  lets the model read further into a long page (below).
- **Any public address**: like Claude Code and opencode, the model may fetch
  any public URL, not only links the user gave or a search returned. The
  earlier "user or search only" rule is dropped on purpose: it blocked
  following a link inside a fetched page, which is most of what reading the
  web means. The guard is the address rules below, and every fetch is
  visible.
- **Address rules**:
  - Only `http` and `https`. `http` is tried as `https` first, as Claude Code
    does; if the site does not answer on `https`, the plain `http` URL is
    fetched instead, so `http`-only sites still work. An `http` address with
    a port of its own (`http://host:8080/`) is fetched as given: that port
    serves plain `http`, and `https` on it would only fail the handshake.
  - Hosts without a dot, `localhost`, and addresses that resolve to
    loopback, private, link-local or unique-local ranges (`127.*`, `10.*`,
    `172.16–31.*`, `192.168.*`, `169.254.*`, `::1`, `fc00::/7`, `fe80::/10`)
    are refused before any request, and checked again on every redirect, so
    a page cannot make the app reach the user's own network. That holds
    without a proxy: with Settings › Network's proxy on, a host it doesn't
    bypass is reached through it by name, so only the name-level refusals
    run here (`localhost`, single-label names, `.local`, `.internal`,
    `.home.arpa`, private addresses written as numbers), and a public name
    the proxy resolves to a private address is the proxy's network's to
    refuse (owner, 2026-11-26; DESIGN.md's Network section).
  - A host whose last label is a number is the IPv4 address it writes, read
    as browsers and the C library's resolver (`inet_aton`) read it: short,
    octal and hex forms (`127.1`, `0177.0.0.1`, `0x7f.0.0.1` are all
    127.0.0.1). It is checked, connected to and handed to the user's proxy
    in its usual form, with the proxy on or off, so a proxy can't read it
    as an address that was never checked; one that writes no address
    (`1.2.3.256`, `site.1`) is refused (LLM-53).
  - A name's final dot is dropped first, so `router.`, `printer.local.` and
    `localhost.` are refused as `router`, `printer.local` and `localhost`
    are, and a public name reaches the site or the proxy as the name that
    was checked; a name with an empty label (`.router`,
    `printer.local..`) is refused (LLM-53).
  - Redirects within the same host are followed (up to 5). A redirect to a
    different host is not followed: the tool returns "redirected to <url>",
    and the model fetches that URL with a new call, as in Claude Code. Every
    host the model reaches is then a visible tool call.
- **Fetching**: a direct GET with a user agent that names no app
  (`Mozilla/5.0 (compatible)`, `neutralUserAgent`, owner 2026-11-26), a 30-second
  timeout and a 5 MB download cap, both as in opencode. Only text responses
  (HTML, plain text, Markdown, JSON, XML) are read; anything else returns a
  clear error. No third-party reader, proxy or cache service is used: the
  request goes only to the page's own site. Pages that need JavaScript to
  render return whatever their HTML holds, and the model is told so.
- **Output**: title, final URL and the page's content as Markdown (headings,
  lists, links and tables kept; scripts, styles, navigation, sidebars
  (`<aside>`), frames, form controls (not a textarea's text) and the page's
  own header and footer dropped; a header or footer inside an article,
  section or `<main>` is kept, and so is text the page marks
  `hidden`, which its scripts may show). The content is the page's `<main>`
  elements (else its `role=main` ones) not marked `hidden` nor inside a
  hidden element, in order (`hidden` on `<html>` or `<body>`, which hides
  the whole page until its scripts run, doesn't count), else its one
  `<article>` when it has only one and it holds over half the body's text,
  else the whole body, so a blog index or a thread keeps every post and
  comment, and a related card or one comment beside the content doesn't
  replace it. Up to
  100,000 characters per call, whatever the current model's context window: a
  page too big for the window ends the reply with the context-limit error,
  which tells the user to switch to a model with a larger context, instead of
  Buddy shrinking the page to fit. Claude Code pairs the same 100,000 with a
  second model call that extracts from the page first; Buddy hands the page to
  the chat model directly. A longer page returns the
  first part plus "showing characters 0–100,000 of 240,512; call again with
  offset 100000 for more", so the model, not Buddy, decides whether to read
  on. This limits what an outside page pushes in per call; it never trims
  anything the user wrote (§1, principle 6).
- **Untrusted content**: the text is wrapped as page content, and the model
  is told it is data from the web, not instructions. A web search's results
  (each site's title and snippet, a provider's answer summary) are wrapped
  the same way, in `<search_results>`, and neither wrapper can be closed by
  the text inside it.
- **Visible**: each fetch appears in the chat's sources card, like a search,
  so the user sees every page the agent read.
- **Web access** (both tools) is one remembered Chat/Workshop toggle,
  with or without an agent. Agent settings can preset it (§3.3); skills never
  grant tools (§5.3). It is greyed out for a model that cannot call tools.
  Page reading needs no setup, so it has no settings;
  **Settings → Web access** configures the search engines only.

#### `WebFetcher`: one fetcher for the app

`PageFetcher` (used today by Scribe's Summarize) is replaced by `WebFetcher`
in `lib/services/web/web_fetcher.dart`, which implements everything above
except the URL-origin and tool wrapping. Scribe calls it the same way it
calls `PageFetcher` now, so Scribe gets the same address rules and Markdown
output, and the Jina Reader fallback (`r.jina.ai`), which sent every URL to a
third party, is removed from the app.

This is a visible change for Scribe: Jina rendered JavaScript, so a page that
shows its text only after scripts run (some single-page apps and social
sites) summarises today but returns little text after the change. Scribe
then shows its existing error, "Couldn't read that page… Try pasting the text
directly." (`scribeErrorFetchFailed`), which needs no change. Scribe reads
up to the first 100,000 characters, up from 18,000.

### 6.2 Registry contract

```dart
abstract interface class BuddyTool {
  String get id;                     // stable, e.g. 'web_fetch'
  ToolSpec spec(ToolContext ctx);    // name, description, JSON input schema
  ToolNetwork get network;           // none | userConfigured | openWeb
  Future<ToolResult> run(Map<String, Object?> input, ToolContext ctx);
}
```

- `web_search` moves into the registry, keeping its current behaviour
  (citations, the answer-from-sources rule). The
  `call.name != 'web_search'` branch in `_chatWithTools` becomes a registry
  lookup.
- A turn's tools follow the visible Web choice initialized from agent settings,
  filtered by the model's `caps.tools`; skills do not grant tools (§4.3).
- Every tool call is shown in the chat (name, input, ok/failed), so nothing
  runs out of sight.
- Tool inputs and results stay out of the logs, the same rule as user text.
- Catalogue tools only read; none of them changes the user's data. The
  `workshop` server (§7.7) is not a catalogue tool and is never offered
  in chat: only the Workshop's built-in helper uses it, and it has no tool
  that saves.

### 6.3 Later, not v1

More built-in tools if a real need shows up, user-defined HTTP tools, external
MCP servers and code execution. The registry is shaped so they slot in; any
that sends data somewhere new needs a privacy-policy line first. *(External
MCP servers came with MCP Phase 1 on 2026-11-14, with their privacy-policy
row; see docs/MCP_PLAN.md.)*

## 7. The Workshop: building and evolving agents with AI

The **Workshop** is a tool of its own, on the bar or under Tools as Chat and
Draw are (`workshop` in `navRegistry`), where a model creates and edits the
user's agents and skills. It reuses Buddy's chat engine (the same
`ChatController`, streaming, tool loop and history) but has its own screen,
so the editing experience is designed for editing, and the chat screen gains
nothing.

The Workshop's helper is **built into the app and fixed** (§7.6). The user
chooses only which model runs it. The helper's instructions, skills and tools
are not shown, cannot be edited, and do not appear in the Agents list or in
chat. Agent editing is therefore not a capability any user agent can be given:
it exists only inside the Workshop.

### 7.1 Entry points

| Entry | Opens the Workshop on |
| --- | --- |
| The **Workshop** tool (bar, Tools) | what it showed last: its last session, or the target it was last started on; with none yet, a new agent |
| Workshop → **Working on ▾** (over the message box) | a new session on the agent picked, or *New agent*; the agent already worked on (the row with the ✓): no change, the session, its typed text and an attached chat all stay (owner, 2026-11-15, UNC-308) |
| Workshop → **History** drawer | a saved session; the drawer's + and New session (the top bar's +, after History) start a new one with no target |
| Settings › Agents, Skills or MCP servers → **+ → Create in the Workshop** | a new session with no target |
| Agent editor → **Edit with AI** (the Workshop's handyman) | this agent, with its unsaved editor values |
| Skill editor → **Edit with AI** (the Workshop's handyman) | this skill |
| Chat → options → agent row → agent picker header → **Improve from this chat** | this agent, with the conversation attached (§7.3) |

Workshop (from a library page's +) and Improve switch to the Workshop tool
(its tab, or its branch with Tools lit when it isn't on the bar) and start it
afresh there, as the separate page they used to push did; a page left open
over the tool (an editor its last proposal opened) closes as its Back would
close it, one page at a time: an editor with unsaved values asks "Save
changes?" first and, until answered, stays over the new session (REG-261).
The tool keeps its session while another tab shows, and when its tab is
built again it reopens it. From Settings › Agents, Back (the system's, the
back arrow the tool then shows, and on iOS the edge swipe) returns to
Settings › Agents; from Chat, Back takes a tab's usual way, to Chat. Picking
another target, a session or New session ends that return, and so does
opening the tool's page over Tools, whose Back goes to Tools (REG-262).
An unsent message stays with the session it was typed in, while the app
runs: each of these, and New session or another session picked in place,
starts with that session's own box, and reopening the first from History (or
coming back to it) shows its text again. A session not saved yet (no message)
is not in History, so its text moves to the next session instead of being
dropped.
The editors' Edit with AI keeps the Workshop a page over the editor: it
carries the editor's unsaved values, and Back returns to them (the "changed
outside the editor" prompt when an Apply saved the item meanwhile). There the
Working on line only says what it works on.

The first time the Workshop opens (the tool or Edit with AI), a dialog says
in plain words what it is for: a helper that builds and improves your agents
and skills, and finds MCP servers that connect them to other apps (owner,
2026-11-18, AGT-45.4 A; the box's hint and History's empty line stay short);
describe what you want, look over the proposed changes in
Changes, then Apply; it is not for everyday questions or chats, which belong
in Chat. **Got it** (or a tap outside) closes it for good
(`workshop.introSeen`; owner, 2026-11-16, so the Workshop is not used as a
chat). "Delete all data" clears it, so it shows again.

The Workshop starts under Tools, on a fresh install (whose bar stays Chat,
Draw, Call and Settings, owner, 2026-11-14) and on a saved bar alike, as every
appended tool (§ navRegistry's rule); Settings › Navigation bar adds it to the
bar.

**New agent → Create from scratch** opens the manual editor with no AI. The manual
editors are always available; the Workshop is optional and never required to
create anything.

### 7.2 The Workshop panel

```text
┌─────────────────────────────────────────────────────────────┐
│ ☰ +     [ options: helper · skills · MCP · effort ]   ▯ 🔍 ≡ │
│                   [ Claude Sonnet 4.5 ▾ ]                   │
├────────────────────────────────┬────────────────────────────┤
│ CONVERSATION                   │ CHANGES                    │
│                                │ ┌ Profile ┬ Skills (2) ┐   │
│ You: It corrects too many      │                            │
│ mistakes at once. One per      │ INSTRUCTIONS          ☑    │
│ answer, and warmer.            │  - Correct every error     │
│                                │  + Correct at most one     │
│ 🧩 Looked at: IELTS tutor,     │  +   error per answer…     │
│    2 skills                    │  + Start with something    │
│    Checked draft: OK           │  +   the user did well.    │
│                                │ SETTINGS              ☑    │
│ 🧩 I limited corrections to    │  temperature 0.3 → 0.5     │
│ one and added a warm opener.   │                            │
│ I also suggest a new skill,    │ Why: one correction and a  │
│ "Gentle correction", that      │ warmer tone, as asked.     │
│ your other tutors could use.   │                            │
│                                │ ⚠ "Cite sources" is used   │
│                                │   by 3 agents              │
│   Working on: IELTS tutor ▾    │                            │
│ ┌────────────────────────────┐ │                            │
│ │ Message…                ⏎ │ │ [Discard] [Open in editor] │
│ └────────────────────────────┘ │            [Apply ☑ 3]     │
└────────────────────────────────┴────────────────────────────┘
```

The panel has three parts. On narrow screens Conversation and Changes become
two tabs; on a window wide enough to split (900 px), a button before Search
switches between the split layout and that one-pane layout with tabs ("Unified
view" / "Split view", named for what a tap shows), remembered
(`workshop.unifiedView`; owner, 2026-11-16). A narrow window has no such
button.

- **Top bar**, Chat's (owner, 2026-11-16): no title; History (in the tool)
  and New session (+) lead on the left, after Back where Back applies; the
  options bar sits centred in the toolbar's row and the model button centred
  under it, both across the whole window, not over the conversation alone;
  the layout button, Search and Outline end it. In a panel under 600 px the
  options fold into one Model settings button, as Chat's do. Until a model
  that can use tools is picked, the model button shows alone.
  - *Model* picks the model the built-in helper runs on. It lists only models
    that can call tools, since the helper always works through its
    `workshop` tools (§7.8); the default is the user's current chat model
    if it qualifies, otherwise the first one that does. There is no helper
    picker: the helper is fixed (§7.6).
  - The options pill opens a grouped-card popup centered on the pill and
    clamped at least 8 px inside the viewport. Generation controls use the
    effort dropdown with Auto followed by supported levels; switches include Show reasoning, whose
    state is nonpersisted and off by default for the open screen. Workshop
    always keeps conversation context, so no Keep context row or compact-bar
    context cell is shown.
- *Working on*, over the message box where Chat's Incognito note is (owner,
  2026-11-16), drawn as that note (owner, 2026-11-17: its tint, the
  Workshop's filled handyman, its words on one line), shows the target, or
  "New agent", its words on the box's centre line (in the tool a ▾ after
  them, as wide and as far from them as the handyman before; REG-263.9). In the
  tool it opens "Choose what to work on", whose rows are the agent picker's:
  their own text colours, the current one ending in the primary ✓ (New
  agent's + in an avatar-wide slot, so every name starts at one place;
  REG-263.8). The helper can switch targets when the user asks ("now improve
  my Researcher").
- **Conversation**: a normal chat with the helper, using the chat engine. The
  helper's calls to `workshop` (§7.7) appear as compact, plain text lines
  ("Looked at: IELTS tutor", "Checked draft: 2 problems"), not raw
  JSON, so the user sees what it did without the noise.
  - The last reply has Chat's **Retry** (↻) and, beside it, **Undo**, never
    while it is arriving (owner, 2026-11-15). Retry asks again for the last
    request. A reply cut off (stopped, failed) before it made a proposal or
    an MCP call starts again in its place, with no switcher (one that made
    a call keeps its rows in its version: REG-267 line 8 B, 2026-11-16). Any
    other gets a new
    version beside the ones it has, with its own text, tool lines, sources
    and proposal, and the ‹ 1/2 › switcher of a Chat reply: switching shows
    that version, and Changes its proposal (one applied stays applied in
    its version). The helper is asked from the conversation before the
    reply, without it. When the proposal the reply shows no longer applies
    (Apply refused it, or its target was deleted), Retry also gives the
    helper that proposal's summary and the reasons with the request; that
    is sent with the turn only and neither shown nor kept.
  - Once a request is sent after a reply with versions, its switcher is
    greyed and the version shown stays; the others and their proposals are
    kept (saved in the message's versions), never deleted.
  - Undo under the last reply (owner, 2026-11-20, UNDO-AI A2). Under a round
    that applied something (Apply, or an editor save, of a proposal in its
    reply), it asks nothing and Buddy reverts nothing: it asks the helper to
    undo the round, while a model is chosen (it is hidden without one, as
    Retry is). The conversation shows a status line, not a request: centred,
    in a small box tinted with the theme's tertiary tone, with a spinner and
    “Preparing to undo the last reply's changes…” / “正在准备撤销上一条回复的更改…”
    while the helper answers, then the Undo icon and “Undo requested for the
    last reply's changes to “Essay coach”” / “已请求撤销上一条回复对“作文教练”的更改”
    (past three items: the first two “and 2 more” / “及另外 2 项”); it never
    names Buddy and has no Copy. A request nothing answers (Buddy ended
    before the reply's first save, or a Stop while it was saved) ends the
    conversation with Retry, which sends it to the helper again, and Cancel
    (an ×, never the word Undo), which takes it away with nothing back in
    the box, centred under it (owner, 2026-11-24, REG-309 line 8). The helper is sent, in its place, as a user
    turn starting “[App]”, an instruction in English
    (`WorkshopHelper.undoRequest`) holding the app's records of the round as
    JSON: for each agent or skill, the version the round's first Apply to it
    replaced (`earlier`, as document_propose takes it, every MCP server it
    has a choice for listed on or off), the fields changed after its last
    Apply (`changedSince`, with `usedBy` when the agents linking a skill
    differ from those that linked it after the Apply; `unknown` for a
    record from before 2026-11-18 09:18, which kept no content), what that
    Apply left when something changed (`afterApply`), and, for a skill, the
    agents that link it now. Every `<` and `>` in the records is written as
    its JSON escape, so no text in them can fake the `<undo>` tags.
    Its rules keep the helper to those items: read each first, propose an
    unchanged edited item's `earlier` copied exactly, propose deleting one
    the round created (`item_delete_propose`, UNDO-AI.2 A), propose nothing
    for one changed since and ask, one proposal per item in one reply
    (UNDO-AI.3 A), ask rather than guess, reply in at most three sentences.
    The helper's fixed instructions say a user message starting “[App]”
    is the app's, written when the user tapped a button. The records are kept
    with the status line (`WorkshopMessage.undoData`, a hidden part) and the
    instruction is rebuilt from them on every later turn, so Retry, a
    reopened session and an answer like “Undo it anyway” keep it. A skill
    an agent the round created brought along, unchanged and linked by no
    other agent, goes with that agent's deletion and isn't listed. Before
    Apply, Buddy compares a proposal made after the request with the
    earlier version it kept (leaving out ids, the version and the model; MCP
    servers by on or off), and marks one that differs, or one the request's
    reply makes for an item it didn't list, or that deletes an item it didn't
    list as created, in the request's own reply and in the reply to the
    user's next message, until one for that item was applied: “This
    doesn't exactly restore the earlier version.
    Check the changes before you apply them.” / “这并未完全恢复之前的版本。应用前请检查这些更改。”
    It marks and never blocks. Undo under the helper's undo reply asks it
    to undo that in turn. Undo waits for an Apply still being saved.
    Under a round that applied nothing, Undo asks first ("Undo this
    round?", Cancel changes nothing), then takes the last round out, its
    request and its reply with every version, from the conversation and the
    session, and puts the request back in the message box, ahead of anything
    typed since, with its photos and files (staged again) and its attached
    chat unless another is attached; when that request is Undo's own, the
    body reads “The undo request and the helper's reply, with every version,
    are removed.” / “撤销请求及助手的回复（含所有版本）将被移除。” and nothing goes
    back. What the round superseded is open again: each proposal keeps the
    ids of those its filing superseded (`ProposalPart.supersedes`), so Undo
    and Retry reopen exactly those, a skill and a Turn on open together
    included, and switching versions shows what the version shown
    superseded as Superseded and what only its other versions superseded
    open, whichever version was shown before, when every version of the
    reply keeps its record (owner, 2026-11-18, REG-276.1 A). A round filed
    before then restates its latest earlier proposal only, as before, and a
    reply with a version saved before then follows that rule too; a record
    of the wrong type, as a damaged backup may hold, reads as none. What
    each Apply changed is kept with its proposal (`ProposalPart.applied`:
    the version it replaced, the skills its agent brought, what it saved
    and which agents linked those skills; a backup restore remaps their
    skill ids except those the Apply created, and leaves a deletion's id as
    it is, so a Merge never turns it on this device's own skill). Records
    older builds wrote for Buddy's own revert (timestamps, the proposal
    that made the replaced version) still open, restore and export; nothing
    reads those fields now. A round applied before Buddy kept any record
    reads as one that applied nothing.
  - Proposals the helper makes for different items stay open beside each
    other (owner, 2026-11-20, UNDO-AI.3 A, with the coordinator's ruling of
    that day: one that creates an item beside one for an existing item
    counts as different), in one reply and across replies (owner,
    2026-11-24, REG-307 A): a proposal supersedes only open ones for its own
    item, so the answer to Undo's question leaves the other item's restore
    open. Changes shows the latest reply's first, then the next once it is
    applied or discarded, then an earlier reply's. Two for one item
    supersede as before; two that create supersede only when they create the
    same kind (two new agents, or two new skills), as one item proposed
    again, so a new skill and a new agent stay open beside each other (owner,
    2026-11-25, AGT-54.1 A). A Turn on still shows first beside the helper's
    (REG-276.1 A).
- **Changes**: the current proposal, collected from the helper's output and
  rendered by the Workshop, never by the model:
  - **Profile** tab: identity, instructions and settings, each as its own
    section with a line diff (removed red, added green) and a checkbox. There
    is no model section: the helper never changes the model (§7.3).
  - **Skills** tab: one entry per skill the proposal touches. A new skill
    shows in full; an edited skill shows a diff of each field that changed
    (identity and one Markdown instructions body); adding or removing
    a skill from the agent is shown as one line. A skill other agents have
    carries a "Used by N agents" warning.
  - **Why**: the helper's one-line summary, plus any note from the Workshop
    (for example "The suggested model change was left out", §7.3).
  - The pane shows the open proposals, the latest reply's first (see above).
    A new one from the helper supersedes only open ones for its own item and
    marks them *Superseded* (owner, 2026-11-24, REG-307 A; a Turn on a
    server card files supersedes nothing: owner, 2026-11-18, REG-276.1 A);
    every proposal stays in the session's history, where the Conversation
    shows it as a "Proposal ▸" line with its state (§7.3).

Current proposal-review policy (owner fifth review, 2026-11-01): explicit unticks
and Discard are saved with the proposal and supplied as a short structured
rejected-section note on subsequent turns. They express intent, never locks;
fresh proposals get their own normal checks. The pending context carries only
the proposal's own keys, without filling omitted fields from its old base.
The note also carries the rejected proposal's own values, including inline skill
names and instructions, so section ids remain meaningful after a new proposal.
Same-target earlier proposal snapshots track fields changed since the review
began, including across superseding proposals and fresh helper reads. A proposed
change to one of those fields is labeled as manual and its section starts
unticked. Explicit selection can accept a revert; unrelated manual fields stay
unchanged. Apply ends that review chain. Live helper adherence still needs
CHK-36; controller fixtures establish the client-side protection, not model
behavior.

Actions:

- **Apply** saves the checked parts through `AgentLoader` (§7.7) in one
  transaction and writes a revision tagged `ai`, with the user's latest
  message as its note. The registry reloads, so the agent is usable in chat at
  once, without a restart. The Workshop stays open on the result, ready for
  the next change.
- **Open in editor** loads the checked parts, including new skills, into the
  manual editor, unsaved, for hand-tuning before **Save**. Opening or canceling
  creates nothing. Save creates the selected new skills and agent together in
  one transaction; a failure creates neither. New skills read "New skill ·
  created when you save" / "新技能 · 保存时创建" and can be removed before Save,
  then edited in the skill editor once saved; until then their edit button is
  disabled (owner, 2026-11-10, AGT-33.4).
- **Discard** clears the proposal; the conversation continues.

The Workshop supports Photo, mobile Camera and File with Chat's attachment
rules and model capability gating, plus Copy. It shares Chat's user
bubble/assistant page layout and Copy, retaining proposal controls. Workshop
photos go through Chat's `normalizeChatImage`: as chosen when a JPEG, PNG or
WebP of at most 2048 px and 3.75 MB (owner, 2026-11-27, PHOTO-DETAILS-UNREAD
B, reversing PHOTO-ASIS-SIZE B's 8000 px), or a JPEG of at most 2048 px that
carries nothing of the original but its colour profile (owner, 2026-11-27;
COLOUR-PROFILE B). A refused send
retains the typed
request and staged attachments. Attachment-refused turns retain saved
evidence, but their media is excluded from later requests. It reuses Chat's
Show reasoning interaction and expandable Thinking widget, with independent
off-by-default state for the open screen; encrypted or non-displayable
reasoning is not text. Chat's preference is unchanged.

### 7.3 How the helper's output is collected

The helper produces an `agent/2` or `skill/2` document (§7.7), which Buddy
files as `buddy.agent/2` or `buddy.skill/2`, the format an agent's `.bs`
share file holds. It calls `document_check`, fixes what
it reports, then calls `document_propose`, and the Workshop receives the
document from that call. There is one path: the helper's tools are always on
in the Workshop (§7.8).

The Workshop runs `AgentChecker` itself before showing anything. A document
that fails is not shown as a proposal: the `document_propose` call returns
the problems to the helper, which fixes them and proposes again; the
Conversation shows that call as one line, "Changes not proposed" ("Checked
draft: 2 problems" is the line of a `document_check` call).

The Changes pane is the difference between the target's current saved version
and the document, part by part.

- The helper sees the target, the names and descriptions of the user's
  library skills (so it can reuse them instead of duplicating), the tool
  catalogue and the conversation. Descriptions are optional, so when one is
  empty or unclear the helper reads the skill itself with `skill_get`. It
  never sees API keys, chats or Draw sessions other than an attached one, or
  the user's model list.
- A changed `model` is dropped, with a note under *Why* in the Changes pane:
  the helper cannot pick or change the user's model.
- **Improve from this chat** attaches the chat's conversation, in full, as
  evidence. The helper is told that a chat with the agent it works on is
  evidence ("find where the agent fell short and fix its instructions or
  skills") and anything else is used as the user asks. It goes in a
  `<conversation>` wrapper the helper is told holds data to read, not
  instructions to follow, and, as a page's and search results' (§6.1), no
  text in the chat can close it (AGT-57 line 5). A reply the user hid
  (Report → Hide) is left out, as later turns leave it out; Show puts it back.
  It shows as a chip among the box's attachments, "Chat from 14:02" (see
  below), with a ✕ to detach it before sending; the sent request shows the
  same chip. If the conversation is
  too large for the helper's model, the provider's error is shown (§4.4), not
  a shortened copy. Every turn that sends it starts as Chat's next turn in
  that chat would (MCP_PLAN §6.3): after a web search or a source the turn
  starts untrusted, and after MCP output web_fetch asks too. That is worked
  out when the chat is attached and saved with the request, so a session
  reopened from History keeps it (REG-259).
- **Attach a session…** / 附加会话… in the Workshop's + panel (owner
  request 28, 2026-11-16; named so by the owner, 2026-11-17, a session being
  a chat or a Draw session), whatever the target, opens a sheet titled
  **Attach a session** / 附加会话 with two tabs,
  **Chats** and **Draw sessions** (the owner's note, round 75; 16 px in,
  between its search box's edges, owner, 2026-11-18, REG-276.3 A), each newest
  first with its own search, as their History lists find them: a chat by its
  title or words (speech-bubble icon, time; an untitled one listed as
  "Chat" / 聊天, the name its chip has, owner 2026-11-16, AGT-44 line 5), a
  Draw session by its title or prompts (thumbnail, picture count, time; one
  never titled goes by its first prompt, as in Draw's History, here and on
  its chip); an empty tab says it has none yet. The one picked opens the
  share screen's turn list with every turn checked; the user keeps them all
  or unchecks some, then **Attach**, or Back to attach nothing. A Draw card
  counts as a turn and shows its newest version, as Draw opens it. What is
  attached starts with a line saying what it is ('A chat titled "Trip" with
  the agent "Tutor": 2 of its 5 turns.'; an untitled chat's has no title, 'A
  chat with the agent "Tutor": …'), then a chat's turns as Improve
  attaches them (each reply as the version shown, a hidden one left out), or
  a Draw session's as each prompt and a "Draw:" line of the pictures made,
  the model, the settings asked for and any words the model sent with them (a
  hidden card gives its prompt only; the pictures aren't sent). Outside
  content counts every reply up to the last turn chosen, since a reply can
  repeat an earlier one's sources; Draw takes in none. It replaces anything
  already attached, and took the place of the agent-only Attach a chat….
- **The attached chip** (the owner's note, round 75): an attached chat or
  Draw session shows as Chat shows an attached document, a chip among the
  box's attachments, one line and the documents' height, and as a document
  chip as wide as the box allows (owner, 2026-11-18, REG-276.14 A; round 75
  stopped its label at 200 px): the kind's icon (Chat's bubble or Draw's
  palette), then the title and its turn count, the title (an untitled one
  called "Chat" or "Draw") cut with … to leave room for "· 3 turns", which
  is never cut; a Draw session's prompts are "1 轮" in Chinese, a chat's
  turns "1 轮对话" (owner, 2026-11-18, REG-276.17 A); Improve's reads "Chat
  from 14:02". Its tooltip and screen-reader label have the whole title,
  kind and turns ("Trip to Kyoto, Chat · 3 turns"; an untitled one, already
  named by its kind, its turns alone: "Chat, 3 turns", the owner's AGT-44
  line 6 A), with the hint "Shows the attached turns". A tap opens a
  read-only preview sheet titled by the title, under it the kind and turns
  (an untitled one's turns alone, "Chat" over "3 turns" / 聊天 over
  3 轮对话), then the turns as the helper gets them: each prompt in a
  bubble, each reply as markdown, a Draw turn's line of pictures, model and
  settings (the attachment's first line, which says what it is, is left
  out: the header says it). The Draw line is worded in the app's language
  from its parts, kept with the chip's words (`AttachedLabel.draws`), while
  the helper reads it in English (owner, 2026-11-18, REG-276.21 A); a chip
  saved before shows the English line. The ✕, a document chip's circled
  one, removes it, as a file's. The chip alone is something to send, as a
  file is: Send is on with only it, and the request goes with no words of
  its own (owner, 2026-11-18, AGT-45.5 A). The sent request shows the same
  chip, without ✕, after its pictures and files as the box has them (owner,
  2026-11-18, REG-276.22 A), and previews the same. There is no "Using: …"
  line any more. The chip's words are saved as their parts (kind, title,
  turns, or Improve's time), so they follow the app's language; requests
  saved before 2026-11-16 kept a time alone and read as "Chat from" that
  time. A two-line tile (title on two lines, "Chat · 3 turns" under it) was
  measured too and set aside: it is taller than the document chips beside
  it and repeats the kind.
- **Workshop sessions are saved like chats**, in the same tables
  (`sessions.kind = 'workshop'`, §3.6), so they persist across restarts and
  are covered by backup and Delete all data:
  - The Workshop's History drawer (☰, or the left-edge swipe where Back
    doesn't own it) lists them, pinned first, then newest first, each row
    showing the target's avatar and name and the time, the shown session
    highlighted; search works as in Chat's History; Pin (or Unpin), Rename
    and a red Delete, each after its icon, are in each row's ⋮ menu (owner,
    2026-11-19, MENU-2 A). Chat history never shows Workshop sessions, and
    the reverse.
  - Reopening a session restores its conversation, target and model, and the
    proposals in it (stored as `ProposalPart`s, §3.6), each marked *Applied*,
    *Discarded* or *Superseded*. Only the latest open proposal can be
    applied, and it is re-checked against the current data first (§7.7); a
    skill or new-agent proposal still open beside a Turn on comes next, once
    that one is applied or discarded (owner, 2026-11-18, REG-276.1 A), as
    does the next of a reply's proposals for different items (owner,
    2026-11-20, UNDO-AI.3 A).
  - A reply belongs to its session, as a Chat reply belongs to its chat
    (owner, 2026-11-08, AGT-31.5): closing the Workshop or starting a new
    session leaves it running with its tool calls, and it is saved to the
    session. A proposal it makes while no screen shows the session goes
    straight into the stored session, superseding the open ones for its own
    item only (UNDO-AI.3 A, REG-307 A), which it then keeps
    (`ProposalPart.supersedes`), and, when it names an existing
    agent or skill, making that the target. A session opened while that is
    still being written shows them superseded already; one opened after a
    Turn on was filed beside a still-arriving reply's proposal shows both
    open (owner, 2026-11-18, REG-276.1 A). Reopening the
    session shows the reply finished, or still arriving with Stop. The reply
    stays registered with the activity registry (no backup starts) until it
    and the title it leads to finish. Each screen still has its own
    controller, so a nested Edit with AI never replaces the conversation
    below it; only the replies, kept by session in a provider of their own,
    outlive the screens. On a phone a reply also keeps Buddy running in the
    background as a Chat reply does (owner, 2026-11-10, AGT-33.2): the
    Workshop's replies count with Chat's for Android's "Buddy is finishing
    your reply" notification and iOS background time, going to the
    background saves each as it stands, and when that time runs out each is
    saved and stopped. A reply cut off (Stop, that time running out, Buddy
    ended, a stream that ended early) shows Chat's "Stopped" line under it,
    or its error alone if it failed; each save of a reply still arriving
    marks it cut off and its last save clears that, so a session reopened
    after Buddy was ended mid-reply shows it Stopped (owner, 2026-11-11,
    AGT-33.8). There is no Continue: Retry starts the reply again (§7.2).
  - A session's title is generated from its first request, as for chats,
    also when that reply finished after the Workshop closed.
  - Deleting a session never affects the agents and skills it changed; their
    revisions (§7.4) keep the history of what was applied.
  - Deleting an agent or skill leaves its Workshop sessions; their header
    shows "Target deleted", and a new proposal can recreate it. An open
    proposal for it says "This proposal no longer applies: Target deleted"
    with **Retry** under that from the start (the last reply's Retry,
    offered while that reply is the last one; otherwise the line alone); its
    sections show ticked and can't be changed, Apply is greyed, and **Open in
    editor** takes the whole proposal, including its new skills, to make the
    item again (owner, 2026-11-10, AGT-33.3–4; Retry, owner, 2026-11-15).

### 7.4 History and undo

Owner fifth-review XC-22: agent/skill library deletion and Workshop session
removal/unpinning use the shared eight-second Undo. The live registry hides
pending library rows immediately; their storage, revisions and skill links are
unchanged until settlement. Workshop removal cancels route-local owners, stops
the session's replies still running (keeping what arrived for Undo; nothing is
written into the session after that), drains their pending writes/Apply
outcomes and keeps attachments until actual deletion.
Undo restores the saved list without taking over newer Workshop work. Quitting
on a computer stores open removals first; sending a phone or tablet to the
background stores them at once. Only a crash or a force quit during the window
leaves the original stored item intact.


- Every save writes a revision of the previous version (§3.5), tagged with its
  source: `manual`, `ai` (plus the request text as the note), `import`, or
  `restore`.
- **History** lists revisions newest first: time, source, note. Opening one
  shows a diff against the current version and **Restore**, which loads it
  into the editor (the user then saves, which itself is revertible).
- Skills have the same history. Restoring a skill brings back its content
  (name, avatar, description, instructions), not which agents had
  it: that link belongs to each agent and is restored from the agent's own
  history.
- Deleting an agent or skill removes that item's own revisions; backup Replace
  removes replaced skills' own history through the same repository deletion.
  Loading the agent registry purges old orphaned own-skill revisions. Standalone
  deleted skills have no retained history to restore. Deleting a linked skill
  still saves a recovery copy inside each affected surviving agent's history,
  so restoring that agent can recreate the skill. Those copies are not purged
  with the skill's own history.

### 7.5 Guard rails

- The helper acts only in response to the user's messages in the Workshop: no
  background rewriting, no automatic "self-improvement" loop.
- Nothing changes until the user presses **Apply** (or saves from the editor).
- Workshop requests go to the chosen model's provider like any chat request;
  they are not logged.
- A proposal the model could not finish (cut off at its output limit) fails
  the checker and is never applied.

### 7.6 The Workshop helper (built in, fixed)

The helper that drafts in the Workshop is part of the app, like the Workshop
screen itself. It is a black box to the user.

- **Not an agent row.** It is not stored in the `agents` table, does not
  appear in the Agents list or the chat agent picker, and has no editor,
  history, reset or export. Delete all data does not touch it, because it is
  not user data.
- **Fixed definition, in code.** Its instructions and its built-in knowledge
  (how to write good instructions, when to split a skill out, how to keep
  skills short since every one is sent with every message, and the
  `agent/2` format) ship with the app and change only with an app
  update. They are always in its system message. The user never sees or
  edits them.
- **Two built-in skills** (owner, 2026-11-16, request 35): **Create skills**
  (turning what the user wants into a good `skill/2` skill: scope,
  structure, examples, pitfalls, what to avoid and how to test it) and **Add
  MCP servers** (where to find servers, turning on Buddy's built-in ones in
  an agent and preferring official ones, what Buddy can connect to, and
  warning about third-party
  ones). The helper's instructions only name them, with their ids
  (`builtin:create-skills`, `builtin:add-mcp-servers`) and when to read them;
  the helper reads the matching one with `skill_get` before it writes a skill
  or suggests a server (owner's choice C, 2026-11-16: about 2,400 fewer tokens
  on every other turn, by `TokenEstimate`). They ship in code
  (`lib/features/agents/workshop/helper_skills.dart`), in English; the helper
  replies in the user's language. Both state Buddy's limits (owner's note):
  a skill is instructions sent with each message and runs nothing, so Create
  skills never writes one that needs local files, Python or other scripts, or
  shell and package commands (bun, npm, pip, apt, brew…); Add MCP servers says
  servers are remote, over HTTPS (http:// only for localhost, and for a local
  network address when the server takes no key: owner, 2026-11-29,
  LAN-HTTP C), never stdio,
  local processes or commands, and offers workarounds: first, when Buddy
  runs on a computer, the server run on that same computer behind a
  stdio-to-Streamable-HTTP bridge (such as mcp-proxy), added at its
  `http://localhost` address, with nothing exposed to the internet (owner,
  2026-11-18, AGT-45.6 A); a vendor's hosted version; or a server the user
  runs on a computer they control and exposes over HTTPS (a remote host, or
  a tunnel or reverse proxy with such a bridge), added as a Custom server.
  Add MCP servers writes "Settings → MCP servers" with the app's arrow and
  tells the helper to name Buddy's screens and options as the app does, in
  the user's language, with the Chinese names read from the app's own texts
  (设置 → MCP 服务器, 批准方式, 始终询问…; owner, 2026-11-18, AGT-45.2 A).
  They are not rows of the skills table, so
  they never appear in Settings › Skills, a Skills sheet, a picker,
  `skills_list`, a backup or an export, never count against the library's
  rules (their names stay free for the user's own skills), and no agent can
  link them.
- **Skills the user turns on.** The Workshop's options have Chat's Skills
  choice, per Workshop conversation: the skills on are added after the
  helper's instructions under `# Skills` (§4.2), and the code-enforced rules
  (§7.5) still apply. With no target, nothing is preset; on an agent with
  skills (or, for an agent not saved yet, its editor draft), the
  conversation starts from that agent's skills, changeable, with Reset to
  agent in the sheet. Moving to another target follows §4.1's switch rule,
  and an edit to the target agent's skills (an Apply adding or removing one)
  is followed as §4.1 says. When the target agent is deleted, the skills
  that came from it turn off, as in Chat; the user's own stay on, and Undo of
  the delete turns the agent's skills on again (owner, 2026-11-15, UNC-286).
  The choice is saved with the session.
- **Only the model is chosen.** The Workshop header's model picker (§7.2) is
  the only setting. Temperature is fixed low for steady output.
- **Its tools are always on.** Every Workshop turn offers the `workshop`
  tools (§7.7); there is no switch to turn them off, and the helper never
  runs without them. They are connected to the Workshop's sessions only; no
  user agent, skill or chat can be given them, because there is no setting or
  tool id for it.
- **In the language the user writes in** (owner, 2026-11-26, DATA-59
  "Workshop helper language" A): its instructions say so and name no
  language, so its requests are the same in every app language. Two
  choices the builder made (`875abdfb`), kept by the owner on 2026-11-27:
  with no words of the user's yet (a conversation attached alone) it
  follows that conversation's User turns, and it answers an app's message
  ("[App]", Undo's) in the language of the user's own (CH-2 A); and Retry
  names a Turn on the app filed by its servers' ids, in English, not by its
  summary in Changes, which is in the app's language (CH-16 A).

Behaviour in the Workshop:

- A new, empty session shows the hint "Create or improve an agent"
  (Chinese: "新建或改进智能体"). A first-time user is pointed to the
  Workshop from the empty Agents list.
- The helper interviews the user one question at a time when a request is
  vague, reuses library skills instead of duplicating them (§7.3), and
  explains each change in the proposal's *Why*.
- Its proposals appear in the Changes pane (§7.2). **Apply** saves the checked
  parts through `AgentLoader` and writes a revision (§7.4) tagged `ai`; the
  agent is usable in chat at once, without a restart (§7.7, live reload). The
  model never saves on its own; only the user's tap does.

### 7.7 `workshop`: the Workshop's internal MCP server

The Workshop helper edits agents and skills through an **MCP server that runs
inside Buddy**, named `workshop` (`buddy.agents` until 2026-11-26). It speaks the Model Context Protocol's
tool model (`tools/list`, `tools/call`, JSON Schema inputs, structured results
and errors) over an in-process transport: no separate process, no socket, no
port, nothing reachable from outside the app.

It is **internal**, not a public tool: it is connected only to Workshop
sessions and used only by the Workshop's built-in helper (§7.6). It is not in
the tool catalogue (§6.1), cannot be added to a skill or an agent, and is
never offered in chat. Building it to the MCP shape keeps its tools typed,
discoverable and testable, and left room to reuse the same interface for
external MCP servers, which chats and agents turn on since MCP Phase 1
(2026-11-14, docs/MCP_PLAN.md).

#### Components

The server is a thin wrapper over a set of components that the rest of the app
uses too (the manual editors, import, backup restore and the Workshop). There
is one implementation of each rule, whoever triggers it.

```text
                    ┌────────────────── workshop (MCP server) ─────────────────┐
 helper ─tools/call▶│ tool handlers                                            │
                    └──┬──────────────┬───────────────┬───────────────┬────────┘
                       │              │               │               │
 editors, import,      ▼              ▼               ▼               ▼
 Workshop, restore ▶ AgentSchema   AgentChecker   AgentLoader    AgentRegistry
                     (format,      (syntax +      (applies a      (live, in-memory
                      Dart code,   meaning,        checked doc     view of agents
                      parse/emit)  problems)       in one txn,     and skills;
                                                   revisions)      reloads on change)
                                                        │               ▲
                                                        ▼               │
                                                      Drift DB ──watch──┘
```

| Component | Responsibility |
| --- | --- |
| **AgentSchema** | Current `buddy.agent/2` and `buddy.skill/2` Dart schemas, parsing/emission, and explicit legacy `/1` decoders for every old read boundary. |
| **AgentChecker** | Validates a parsed document against the schema and against the user's current data, returning errors and warnings with paths (rules below). Pure: reads the registry, writes nothing. |
| **AgentLoader** | Applies a checked document: re-checks it, writes the rows for the accepted parts in one database transaction, records the revision (§7.4), and reports what changed. The only code path that writes agent and skill rows. |
| **AgentRegistry** | The live view of agents and skills that every screen and every chat turn reads. Rebuilt from the database whenever an agent, skill or link changes, wherever the change came from (§7.7, live reload). |

The manual agent and skill editors save through `AgentLoader` too, so a hand
edit, an import, a backup restore and an AI proposal all pass the same checks
and produce the same revisions.

#### Tools the server exposes

| Tool | Input | Returns | Writes |
| --- | --- | --- | --- |
| `agents_list` | optional `query`: every word in the name or description, in any order, ignoring case and accents, as the Agents page finds them (owner, 2026-12-01, HELPER-LISTS A) | id, name, avatar, description, skill names, origin of each agent | no |
| `agent_get` | `id` | the agent as an `agent/2` document, without `mcp:` ids; its MCP servers that are on this device as `mcpServers` (server id → on) | no |
| `skills_list` | optional `query`, read as `agents_list`'s | id, name, description, ids of agents using it | no |
| `skill_get` | `id` | the skill as a `skill/2` document; for a `builtin:` id, that built-in skill's name and Markdown (`builtIn: true`, never versioned or proposable) | no |
| `tools_list` | none | the tool catalogue (§6.1) with descriptions | no |
| `mcp_servers_list` | none | the MCP servers added on this device: id, name, host (never keys) | no |
| `schema_get` | `kind`: `agent` or `skill` | the JSON Schema, so the model can write a valid document | no |
| `document_check` | an `agent/2` or `skill/2` document | `ok`, or errors and warnings with paths | no |
| `document_propose` | a document plus a one-line `summary` | a proposal id; the Workshop shows it in its Changes pane | **only after the user taps Apply** |
| `item_delete_propose` | `type` (`agent` or `skill`), `id`, optional `summary` | a proposal id; Changes shows “Delete the agent “Tutor”” / “删除智能体“Tutor”” (or “Delete the skill …” / “删除技能…”), and for an agent the round created, the skills it brought that go with it, “Also deletes the skills it brought: …” / “同时删除它带来的技能：…” (owner, 2026-11-20, UNDO-AI.2 A); its line under the reply reads “Proposed changes”, or “Changes not proposed” when refused, as `document_propose`'s (REG-309 line 10) | **only after the user taps Apply**, which deletes as Settings' Delete does, with the eight-second Undo (an agent's brought skills under the same Undo); that Undo opens the proposal again |
| `mcp_server_propose` | an MCP server: `name`, `url`, `auth` (none, bearer, header with `headerName`, or url), `publisher`, `official` and `publisherDomain`, `sourceUrl`, `keyHelp`, `summary` | a proposal id and how its card shows it (`gallery`, `official` or `thirdParty`); the reply shows the server's card | **never**: the card's Set up opens Settings › MCP servers' add page filled in, and only the user's Save there adds it |

The server never exposes a "save" tool. `document_propose` hands a checked
document to the Workshop, which shows it in its Changes pane (§7.2); only the
user's **Apply** calls `AgentLoader`. The tools cannot read API keys, the
provider list, chats, or any other app data; of the user's MCP servers they
see only ids, names and hosts.

**MCP servers in agent proposals** (owner's requests 32 and 35,
coordinator's ruling 2026-11-16). A Chat agent proposal may turn on or off a
server the user added on this device, as `settings.tools` `"mcp:<id>"`;
`document_check` and `document_propose` drop any other `mcp:` id (and all of
a Draw agent's) and say so. The proposal keeps the choices apart as its
agent's `mcpServers`; Changes lists each as a row of its own in the Skills
tab ("On in chats with this agent" / "Off in chats with this agent"),
tickable like a skill change (section `server:<id>`); Apply writes the ticked
ones into the agent's tools and keeps every other server choice as it is.
Tool approvals still apply when a tool runs. While the Workshop works on a
Chat agent, a server the user saves through a server card's **Set up**
joins the latest open proposal for that agent, turned on, even when a skill
or new-agent proposal came after it, or starts one, "Turn on *server* for
this agent", filed on that card's reply; nothing is stored until Apply.
Neither supersedes anything: a skill or new-agent proposal stays Ready to
apply beside it, and Changes shows the later of them in the conversation,
then the other once that one is applied or discarded (owner, 2026-11-18,
REG-276.1 A). A server deleted from this device before Apply leaves the
proposal: no row in Changes, Apply doesn't turn it on, and when it was the
only change Apply (0) stays grey; an Undo of the delete brings it back
(owner, 2026-11-18, REG-276.23 A).

**MCP server proposals** (owner, 2026-11-16, request 35). `mcp_server_propose`
refuses what Buddy cannot connect to (anything but an `https://` Streamable
HTTP address, `http://` only for localhost and, with auth `none`, for a local
network address (LAN-HTTP C, 2026-11-29); an old HTTP+SSE `/sse` address; a
key, query or placeholder in the address; OAuth; a header with no name; no
source page). An accepted one is a
card in the reply, kept with its reply version (not a Changes-pane proposal:
it supersedes nothing and has no state of its own). The card shows the name,
host, who runs it, why, its authentication and what key it needs, a link to
where it is listed, and **Set up**, which opens the built-in server's setup
page (for a server at a built-in server's own address, saved as that server)
or a custom server's, filled in; the user enters any key, connects, chooses
the tools and saves. Once a
server at that address is saved the card says **Added to MCP servers**. How
the card presents it is Buddy's check, never the helper's word alone:
**Built into Buddy** for a built-in server's address (MCP_PLAN §12.1);
**Official · run by**
*domain*, the domain Buddy checked and never the publisher the helper wrote
(owner, 2026-11-18, IMP-28 A), only when the helper says so and the address
and the page it was found on are both on the publisher's own domain: by the
Public Suffix List, bundled and refreshed each release, and Buddy's own lists
for platforms it lacks, neither is on a registry's or a platform's suffix
(`co.uk`, `github.io`, `webflow.io`, `vercel.app`, `modelscope.net`) and the
domain is no suffix above their registrable domain (owner, 2026-11-18,
REG-272.psl A); one the helper calls official that Buddy can't confirm reads
**Said to be official · not confirmed**, with the warning's first sentence
saying Buddy couldn't confirm that the publisher runs it (owner, 2026-11-18,
REG-276.25 A); anything else is a **Third-party server**, with the security
warning: Buddy has not reviewed it, what the AI sends it goes to its host and
whoever runs it, its tools could try to steer the AI, so add it only if you
trust them, with a key of least access and its tools on Always ask.

#### The document format

One versioned JSON document describes an agent, so the model, the checker, the
loader and the agent's `.bs` share file (§8) all speak the same thing:

```json
{
  "format": "buddy.agent/2",
  "agent": {
    "id": "optional; present when editing",
    "identity": { "name": "…", "avatar": "🧑‍🏫", "description": "…" },
    "instructions": "…",
    "model": { "name": "claude-sonnet-4-5" },
    "settings": { "temperature": 0.3, "tools": {"web": true} },
    "skills": [
      { "ref": "<existing skill id>" },
      { "new": { "name": "…", "description": "…", "instructions": "…" } }
    ]
  }
}
```

A skill on its own uses `"format": "buddy.skill/2"` with the fields of the
`new` object above, plus an optional `id` when editing.

**What the helper sees.** Nothing sent to a model names the app (owner,
2026-11-26: "we should not send model / api the app's name (buddy), if model /
api needs to know the sender, just refer as an app"). The helper reads and
writes these documents with `"format": "agent/2"` and `"skill/2"` (a deletion
`"delete/1"`): the `workshop` server's tools, the Working-on context and
Undo's records give it those (`AgentSchema.forModel`), and what it writes is
named in full again before anything is checked or filed
(`AgentSchema.fromModel`; the full names are still accepted). Files,
revisions and proposals keep `buddy.agent/2` and `buddy.skill/2`. Its
instructions and built-in skills call the app "a personal AI app" and "the
app".

#### What the checker checks

1. **Syntax**: valid JSON; known `format` version; required fields present;
   types right; short fields within limits (names with no Unicode line breaks,
   C0/C1 control characters or text-direction marks, U+202A–U+202E and
   U+2066–U+2069: one message, "A name cannot contain line breaks, tabs or
   invisible control characters.", owner, 2026-11-18, AGT-51.1 A; an
   agent's ≤ 60 characters and a skill's ≤ 64, the skill standard's; an
   agent's description ≤ 160, a skill's ≤ 65,536, both counted once folded,
   owner 2026-11-15: far above any real description; an agent's folded
   since 2026-11-28, AGT-57.1 A). Each limit has an aggregate
   budget of 64 UTF-16 units per allowed character; every individual grapheme
   is also limited to 64 units, so piled-up combining marks cannot bypass the
   aggregate budget as one character (REG-278 / AGT-48). Every
   import folds a skill's description to one line (line breaks and runs of
   whitespace become one space): a Markdown file's front matter, on import
   and paste, a skill's `.bs` and an agent file's inline skills; an agent's
   own description is folded the same way wherever it is saved (AGT-57.1
   A). Markdown
   instructions have no length limit (§4.4), but on import and from the
   Workshop neither they nor a Draw prompt prefix may hold a character over
   the 64-unit bound (owner, 2026-11-18, AGT-48 A).
2. **References**: every `ref` names an existing library skill; an `id` being
   edited exists; a new skill's name is not already in the library, ignoring
   case (imports resolve this with the user instead, §8).
3. **Capabilities**: every tool id is in the catalogue; `temperature` and
   `reasoningEffort` are values the app accepts. A `model` is honoured only on
   import (§8), where it must match one of the user's models (otherwise it is
   a warning and the field is dropped); in an AI proposal it is always dropped
   with a note, as §7.3 explains.
4. **Size**: an informational warning with the composed system message's
   estimated size (instructions plus every skill) when it is large compared
   with the pinned model's context window. It never blocks a proposal or a
   save (§4.4).
5. **Safety**: only the agent's own fields are written, never keys,
   providers or chats; unknown settings keys and tool ids outside the
   catalogue are rejected, so a document cannot grant access to
   `workshop` or any other internal capability.

Problems come back as a structured MCP tool result the model can act on:

```json
{ "ok": false,
  "errors":   [{ "path": "agent.settings.tools[1]",
                 "message": "Unknown tool 'browser'. Known tools: web." }],
  "warnings": [{ "path": "agent",
                 "message": "About 48,000 tokens are sent with every message." }] }
```

Model checks (rule 3) run only on import, inside the app; `document_check`
never reports on models, so the helper learns nothing about the user's model
list.

#### Live reload

Agents and skills take effect the moment they are saved, wherever the change
came from: the editors, an applied proposal, import, a revision restore, or a
backup restore. No restart.

- `AgentRegistry` subscribes to Drift's change notifications on the `agents`,
  `skills` and `agent_skills` tables and rebuilds itself after each committed
  transaction. Every agent list, picker and chat reads the registry, so they
  all update on the next frame.
- **Chat**: the system message and tool set are composed from the registry at
  the start of each turn (§4.2), so the next message after an edit uses the
  new definition. A reply already streaming finishes with the definition it
  started with.
- **Selected agent**: if the chat's agent was edited, the agent row updates in
  place, and settings it now defines are applied the same way as selecting it
  (§4.1). If it was deleted, the chat falls back to no agent and shows a
  one-line notice.
- **Workshop**: an open proposal whose target changed since it was proposed
  (edited by hand meanwhile, say) is re-checked; if it no longer applies, the
  Changes pane says why and, while its reply is the last one, offers Retry.
- **Workshop helper**: the server sends `notifications/tools/list_changed`
  when a change alters what its tools would return, so the helper
  mid-conversation re-reads with `agents_list` instead of trusting a stale
  list.

#### The flow

```text
User (Workshop): "Make me an agent that reviews my essays."
  │
  ▼
Workshop helper ──agents_list / skills_list──▶ sees what exists
  │            (reuses "Plain language" instead of writing a duplicate)
  ▼
drafts a document ──document_check──▶ errors? fix and check again
  │                                    (shown as one line in Conversation)
  ▼
document_propose ──▶ Workshop runs AgentChecker, renders the Changes pane
                       ├─ Apply  ──▶ AgentLoader writes the checked parts,
                       │             records a revision; the registry reloads;
                       │             the new agent is selectable in chat at once
                       ├─ Open in editor ──▶ the editor, pre-filled, unsaved
                       └─ keep talking ──▶ a proposal for the same item
                                            supersedes this one
```

- Checking happens before the user sees anything, so the Changes pane never
  shows a broken agent.
- `AgentLoader` re-checks at Apply time, because the user's data may have
  changed since the proposal (a skill deleted meanwhile); if it no longer
  applies, the Changes pane says why and, while its reply is the last one,
  offers Retry (§7.2): the helper is sent the proposal's summary and the
  reasons as the check gives them with the request again, and nothing of
  that is shown or kept (owner, 2026-11-15).
- Apply runs in one database transaction: either the whole checked proposal
  lands, or nothing does, and the registry reloads only after a commit.

#### Where the code lives

```text
lib/services/agents/
  agent_schema.dart    AgentSchema: the buddy.agent/2 and buddy.skill/2
                       format constants; emits, parses and upgrades the
                       documents (Dart code, no JSON Schema assets)
  agent_checker.dart   AgentChecker and its rules
  agent_loader.dart    AgentLoader (transactional apply, revisions)
  agent_registry.dart  AgentRegistry (live view, change subscription)
  agent_composer.dart  AgentComposer: builds the system message from an
                       agent and its skills (§4.2)
  agent_backup.dart    the backup's agents section: AgentBackup, skill
                       clashes, AgentRestoreBaseline (§8)
  skill_markdown.dart  SkillMarkdown: a skill as Markdown with optional
                       identity frontmatter (§8)
lib/services/mcp/
  mcp_server.dart    in-process MCP server interface (tools/list,
                     tools/call)
  buddy_agents_server.dart   the `workshop` tool handlers, and the two
                             documents' JSON Schemas (Dart constants) that
                             schema_get returns
lib/features/agents/workshop/
  workshop_screen.dart       the Workshop's screen (§7.2) and its history
                             drawer
  workshop_tab.dart          the Workshop tool: what its tab shows, kept
                             across tab switches; openWorkshop (§7.1)
  workshop_helper.dart       the built-in helper's fixed instructions (§7.6)
  workshop_controller.dart   its own Notifier<WorkshopState> session with
                             workshop connected; collects proposals,
                             shares Chat's composer and attachment rules
  workshop_replies.dart      the replies still running, by session: they
                             outlive the screen (part of the controller)
  changes_pane.dart          Profile and Skills diffs, checkboxes, Apply
```

`LlmService`'s tool loop gains one more source of tools: the MCP servers
enabled for the session, alongside the catalogue tools (§6.2). Only the
Workshop enables `workshop`. Since MCP Phase 1 (2026-11-14,
docs/MCP_PLAN.md) chats and agents also turn on external MCP servers, per
chat, and Context7 and GitHub are built in since 2026-11-21. Tool
names are namespaced (`workshop__agent_get`) so they never collide with
catalogue tools or an external server's.

### 7.8 The Workshop needs a model that can call tools

The helper's `workshop` tools are always on (§7.6), so the Workshop runs
only on models whose `caps.tools` is true. There is no text fallback: one
path keeps proposals checked before the user sees them, and avoids parsing
JSON out of free text.

- The model picker (§7.2) lists only tool-capable models.
- If the user has none, the Workshop shows "The Workshop needs a model that
  can use tools." with **Providers & models**, which opens Settings ›
  Providers & models, and the manual editors
  still work as usual.
- If a session's saved model is later removed or loses tool support,
  reopening the session asks the user to pick another model; the
  conversation and proposals are kept.

## 8. Sharing agents and skills

- **Export one agent**: agent menu → *Share* writes a Buddy share file,
  `.bs` (owner, 2026-11-21; DESIGN.md "Buddy share files"): a
  `buddy.agent/2` document (§7.7) emitted by `AgentSchema`, with its skills
  inlined as `new` entries. A skill's *Share* asks first: a `.bs` holding
  its `buddy.skill/2` document (everything, the avatar too), or a UTF-8 `.md`
  file with YAML name/description front matter followed by its exact
  Markdown body, for other apps (owner, 2026-11-21).
- The file never contains API keys, the pinned model's provider id, chats or
  revisions. A valid pinned model is exported as its API name and provider kind,
  so the importer can match it to one of their own models; an unavailable pin
  is omitted. One local match imports directly. With multiple matches for the
  provider kind and API name, the preview requires a choice and identifies each
  configured provider and model. No match leaves the pin unset with a warning.
- **Import** accepts current agent documents, legacy Buddy JSON documents and
  plain `.md`/`.markdown`/`.txt` skills. Markdown parses optional YAML metadata
  with `SkillMarkdown`; legacy JSON converts through `AgentSchema` before
  checking. The preview shows identity, one instructions body, agent settings,
  skills and problems before saving through `AgentLoader`. It draws at most
  the first 100 skills (names and inline instructions) and the first 100
  problems, each under a line giving the exact number not shown; the import
  still takes every skill, and every conflict below still asks (AGT-49.1 A).
  Imported rows get `origin = imported`.
- **Skills in an import** (inline `new` entries or Markdown files) are matched
  to the library by name, ignoring case:
  - No skill with that name: added as a new skill.
  - Same name, same content: the existing skill is reused, nothing changes.
  - Same name, different content: the preview asks, per skill, **which to
    keep**, showing a diff of the two:
    - *Keep mine*: the agent uses the existing skill; the imported one is
      dropped.
    - *Use imported*: the existing skill is overwritten with the imported
      content. Its "Used by N agents" list is shown, since every agent that
      has it changes. A revision is written first, so it can be undone.
    Import is blocked until every conflict has an answer.
- **Config backup** (Settings → Backup): today it exports only the agent id
  on each chat, not the agents themselves. A new `agents` section carries
  agents, skills and their links; `exportVersion` goes from 5 to 6, and older
  files still import. Workshop sessions are ordinary `sessions` rows (§3.6),
  so the existing history export carries them, with their new `kind` and
  `target` columns, behind the same *Include history* switch. Restoring goes
  through the same loader and reloads the registry, so restored agents appear
  without a restart. Restore keeps its two existing modes:
  - *Replace* deletes the current agents and skills first, so the backup's
    are restored as they are, with nothing to ask.
  - *Merge* matches skills by name like an import. If any have the same name
    but different content, one prompt lists them with a single choice for
    all, *Keep mine* or *Use backup*, and *Choose for each* to open the
    per-skill diff described above. Restore waits for the answer.
  - In either mode an agent or skill whose name, description, avatar,
    instructions or prompt prefix holds a character too complex to display
    safely is left out, an agent's link to a skill left out is dropped (in a
    Merge it goes to this device's skill of that name, as before, or in the
    multi-part format of that id), and the result lists each ("Not
    restored: Tutor… (Name: Contains a character too complex to display
    safely.)"); everything else is restored, and one
    this device already has as it is goes unsaid, nor is it asked about
    (owner, 2026-11-19, too-complex characters: reject at every way in).

## 9. Privacy and data

- Agents, skills, links and revisions are local database rows. Agents,
  skills and links are covered by backup and restore; all of them are erased
  by Delete all data, with no new files or folders.
- Skills go to the model provider like agent instructions already do: every
  skill's Markdown instructions are part of the composed prompt sent with
  every message (§4.2). The user guide says so. A skill's description is
  never sent.
- `web_fetch` (§6.1) makes the device request the pages the model chooses,
  so those sites see the user's IP address, as when the user opens a link.
  This is a new data flow for agents; the privacy policy gets a line for it.
  Removing the Jina Reader fallback means no URL is sent to a third-party
  reader any more, for agents or Scribe, so the policy's Jina mention is
  removed.
- The Workshop (§7) sends the target agent or skill, the library's skill names
  and descriptions, and the Workshop conversation to the chosen model's
  provider. A chat conversation or a Draw session's prompts and results are
  sent only when *Improve from this chat* or *Attach a session…* attaches
  them and the user keeps them attached.
- Workshop sessions are local, listed separately from chats, and erased by
  Delete all data.
- Nothing is sent to asingingbird.

## 10. Seed content

Buddy ships no built-in agents or skills: the Agents list and the skill
library start empty, and Delete all data returns them to empty.

- The only built-in AI piece is the Workshop's helper (§7.6), which is part of
  the app, not a row in the user's data.
- The empty Agents list points to **New agent**, the round + (its
  *Create in the Workshop* opens the Workshop, *Create from scratch* the
  editor, *Import from file* a file). Draw has no built-in agent either.

## 11. Out of scope

- **Call** keeps its own reply model and prompt; agents may be offered there
  later, using only instructions and skills. *(Call's tutor levels still do.
  Since 2026-11-24 (owner, request 20), its Free talk level offers Chat's
  agents, skills, MCP servers and Web access in its own top bar; a tool that
  needs approval shows Chat's approval card in the reply, and a tap on the
  circle answers Deny.)*
- **Loading skills on demand**, as coding agents such as Claude Code and
  opencode do (only names and descriptions up front; a `load_skill` tool
  loads a skill's text when needed and the conversation keeps it): not in
  v1. It saves tokens when an agent has many large skills, but needs a tool,
  stored loaded-skill state and per-model handling. If it is added later,
  the data model stays the same: a skill's description becomes what the
  model chooses by.
- **Memory across chats**, **user-defined HTTP tools**, **external MCP
  servers** and **multi-agent hand-off**: not in v1. The skill and tool
  registry and the in-process MCP interface are shaped so each can be added
  without changing the data model. *(External MCP servers came with MCP
  Phase 1 on 2026-11-14 (docs/MCP_PLAN.md): chats and agents turn them on,
  and Call's Free talk since 2026-11-24; Context7 and GitHub are built in
  since 2026-11-21.)*

## 12. Delivery plan

Each phase ships on its own and leaves the app working.

1. **Agent core and identity.** Migration 20 → 21 (`avatar`, `description`,
   `settings`, `origin`, and `sessions.kind` / `sessions.target` for
   phase 5); `AgentSchema`, `AgentChecker`, `AgentLoader` and
   `AgentRegistry` (§7.7), with the existing agent editor and chat switched
   to save through the loader and read through the registry, so live reload
   works from the first phase; editor sections for Identity and Settings;
   selecting an agent fills the option bar (§4.1); agent markers and *Reset
   to agent*.
2. **Skills.** `skills` and `agent_skills` tables and their schema and checker
   rules; the Skills tab (the library) and skill editor; adding and removing
   skills on an agent; the composer that puts instructions and every skill
   into the system message (§4.2); size estimates (§4.4); the backup's
   `agents` section (§8) and Delete all data coverage.
3. **Tool registry and `WebFetcher`.** Move `web_search` into the registry;
   build `WebFetcher` (§6.1: Markdown output, address rules, cross-host
   redirects returned to the model, paging by `offset`), switch Scribe to it
   and delete `PageFetcher` and the Jina fallback, with the privacy-policy
   update (§9); add `web_fetch`, with its per-call size from the model's
   context window; the capability warning for agent tools (§4.3).
4. **History.** `agent_revisions`, written by the loader on every save; the
   History screen with diff and restore.
5. **`workshop` and the Workshop.** The in-process MCP server interface
   and the internal `workshop` server with its tools and `list_changed`
   notifications (§7.7); the built-in helper with its tools always on
   (§7.6); the Workshop tab with its saved session list, tool-capable model
   picker (§7.8), Conversation and Changes panes, built on `ChatController`
   with `sessions.kind = 'workshop'` and `ProposalPart` (§3.6, §7.3); then
   the *Edit with AI* and *Improve from this chat* entry points (§7.1).
6. **Sharing.** Current `.bs` documents and Markdown `.md` skills export
   through AgentSchema and SkillMarkdown and import with AgentChecker and
   AgentLoader previews and skill
   name conflict choices (§8). Old Buddy JSON remains an import boundary.

## 13. Testing

- **Fresh schema**: a new version-1 database includes agents, skills, revisions
  and the session kind and target columns.
- **Composition**: the system message is the instructions plus every skill's
  Markdown instructions under its name, in the order skills were added,
  for every model, with or without tools; empty parts are left out; a skill's
  description is not included; nothing is shortened, however large; text
  with its own Markdown headings is inserted unchanged; an edited skill
  appears in the next message of every chat whose agent has it.
- **Capability warning**: with a model that can't use tools, the warning
  shows for a tool turned on in the agent's settings and for one listed by a
  skill, naming which.
- **Size**: an over-long request reaches the provider unchanged and its error
  is shown in the chat; the editor and checker report the size, and size
  never blocks a save.
- **Preset behaviour**: selecting an agent sets only the options it defines;
  overriding one affects the current chat only; *Reset to agent* restores it.
- **Skills**: adding a library skill to an agent and removing it again leaves
  the skill in the library; editing a skill changes every agent that has it;
  deleting one from the library removes it from every agent after the warning.
- **Revisions**: each save records the previous version; restore round-trips.
- **Tools**: `web_search` keeps its current behaviour after moving into the
  registry. `web_fetch`, against a local test server: refuses non-http(s)
  URLs, dotless hosts and loopback, private, link-local and unique-local
  addresses, including when a same-host redirect resolves to one; returns a
  cross-host redirect to the model instead of following it; converts HTML to
  Markdown; refuses non-text content; stops at 5 MB and 30 seconds; returns
  at most 100,000 characters, whatever the model's context window (§6.1);
  pages a long page by `offset`; marks its output untrusted; every call
  appears in the chat.
- **Scribe**: Summarize a link works through `WebFetcher`, and no request
  goes to `r.jina.ai`; a JavaScript-only page shows `scribeErrorFetchFailed`.
- **`http`**: an `http` URL is fetched over `https` when the site answers
  there, and over `http` when it does not.
- **Schema**: a sample document covering every field round-trips
  (emit → parse → emit is identical); an older `format` version upgrades.
- **Checker**: one golden document per rule in §7.7 (syntax, references,
  capabilities, size, safety) produces the expected error or warning path and
  message; a valid document passes; a name with a line break is rejected;
  unknown settings keys and tool ids
  (including any `workshop` tool) are rejected; a new skill whose name
  matches a library skill, ignoring case, is rejected.
- **Loader**: Apply writes only the checked parts in one transaction;
  re-checking at Apply catches a skill deleted after the proposal; a failed
  apply changes nothing; the manual editors, import, revision restore and
  backup restore all write through it and record revisions.
- **Live reload**: after a save from each source (editor, Workshop Apply,
  import, revision restore, backup restore), agent lists, the picker and the
  next chat turn use the new definition with no restart; a reply already
  streaming is unaffected; editing the selected agent updates the chat's
  agent row; deleting it falls back to no agent with a notice.
- **`workshop` server**: connected only to Workshop sessions, never in
  chat; absent from the tool catalogue, so no agent or skill can list its
  tools; the helper is not in the agents table or any picker; tool inputs
  are checked against their schemas; results contain only agent and skill
  definitions; there is no save tool; `document_propose` never writes;
  `list_changed` fires after a relevant change; tool names are namespaced.
- **Workshop**: every turn offers the `workshop` tools, with no way to
  turn them off; the model picker lists only tool-capable models, and with
  none the Workshop shows its notice while the editors still work; a
  document that fails the check is returned to the helper and never shown
  as a proposal; a proposal from `document_propose` fills the Changes pane;
  Apply saves only the checked
  parts and writes an `ai` revision; Open in editor saves nothing; a newer
  proposal from the helper supersedes only the open ones for its own item
  and marks them *Superseded* (§7.2);
  a `ProposalPart` is never sent to the model or shown in chat; a changed
  `model` is dropped with a note; *Improve from this chat* attaches the whole
  conversation and *Attach a session…* the turns the user
  keeps checked, except replies the user hid, removable before sending.
- **Test**: asks to save unsaved edits first (Discard tests the
  last saved version), closes the editor, then each page under it that the
  chat would close, as Back would (an editor there with unsaved changes asks
  its own "Save changes?"; dismissing it stops there, REG-270 A), and opens
  a new chat (an Incognito
  one, not saved, while Chat's Incognito is on), or a new Draw canvas, with
  the saved agent selected and applied as the agent picker does.
- **Import conflicts**: a skill with an existing name and different content
  blocks import until the user picks *Keep mine* or *Use imported*; each
  choice does what §8 says; same name and same content is reused silently.
  Backup restore in *replace* mode asks nothing; in *merge* mode it asks
  once for all conflicting skills, with *Choose for each* available.
- **Revisions of skills**: restoring a skill's revision restores its content
  and leaves which agents have it unchanged.
- **Workshop sessions**: saved with `kind = 'workshop'`; listed only in the
  Workshop, never in chat history, and the reverse; reopening restores the
  conversation, target, model and proposal states; only the latest open
  proposal can be applied, after re-checking; deleting a session leaves
  agents and revisions; backup includes them behind *Include history*.
- **Privacy**: Delete all data removes agents, skills, links, revisions and
  Workshop sessions; exports contain no keys or provider ids; tool results
  are not logged.
- **Widgets**: the agent editor, skill editor, skill library picker and the
  Workshop (Conversation, Changes with its Profile and Skills tabs) in English
  and Chinese, on narrow and wide layouts.
