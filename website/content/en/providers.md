# Providers and models

A **provider** connects Buddy to an AI service you choose. A **model** is one of
that provider's models, such as a chat model or an image model. Buddy needs at
least one of each. A local server counts too: add it as an OpenAI-compatible
provider (see [Getting started](getting-started.md)).

Everything here lives in **Settings → Providers & models**.

## Add a provider

1. Choose **Add provider**.
2. Fill in the form:

    | Field | What to enter |
    | --- | --- |
    | **Kind** | The provider's type (see below). |
    | **Display name** | Any label you'll recognize, such as *Work models*. |
    | **Base URL** | Leave blank to use the provider's standard address. |
    | **API key** | The key from your provider's website. An **OpenAI-compatible** server that needs none, such as Ollama or LM Studio, can be added with it empty. |

    Every provider form in Buddy, including cloud speech providers, lists
    **Display name**, **Base URL** and **API key** in this
    order. An empty **Base URL** shows the standard address in gray. When
    editing, **API key** shows the first and last four characters for keys of
    16 or more characters (including exactly 16), only the last four after •••• for 8–15 characters,
    and •••• alone for shorter keys. A gray *Not set* means no key;
    leave it blank to keep the saved key. Web access uses the same mask. For an **OpenAI-compatible** server, **Remove key** under the field turns it to *Not set*, and the key is deleted when you save (**Keep key** undoes it; **Cancel** keeps the key): the provider then works as if added without a key, so Buddy can reach its server over plain HTTP when that server is on your local network. **Remove key** is there too for a provider restored from a backup without its key, whose field reads *Not set*.

3. Choose **Test connection**. A successful model-list request shows
   *Connected · N models*; it does not prove permission to run those models.
   Deepgram instead checks the key with its authenticated token endpoint.
   A rejected key shows the invalid-key remedy, and an **OpenAI-compatible**
   provider added without a key whose server wants one is told to add a key.
   A refused request (HTTP 403) says your key may lack access to the model or
   the provider may not serve your region, as Chat does. A server whose
   security certificate this device doesn't trust (a self-signed server on your
   network, or a network or antivirus that inspects https) is named as such,
   in Chat too. A restricted key says
   *Authenticated, but this key has limited permissions.* It does not prove
   permission to run a particular speech model. Custom relay hosts remain the
   test destination.
   During a test, **Test connection** becomes an outlined red **Stop** of the
   same size in its place; choose **Stop** to cancel only that test.
   Cloud-speech Add forms also test the unsaved connection. Moving
   the cursor does not cancel a test; changing the key or address does.
4. Choose **Add**.

!!! note
    A provider is only saved when you enter an API key, except an
    **OpenAI-compatible** one, which can go without.

### Provider kinds

| Kind | Use it for | Standard address |
| --- | --- | --- |
| **OpenAI** | OpenAI | `https://api.openai.com` |
| **Anthropic** | Anthropic (Claude) | `https://api.anthropic.com` |
| **Google GenAI** | Google Gemini | `https://generativelanguage.googleapis.com` |
| **OpenAI-compatible** | Any service with an OpenAI-style API, such as a self-hosted server or another cloud | none: enter its **Base URL** |

For **OpenAI** providers, GPT-6 and later use the [Responses API](https://developers.openai.com/api/docs/guides/latest-model), which these models require for tool calls. Buddy sends conversation and tool results with each request using `store: false`; encrypted reasoning items are retained for stateless continuation. Older and specialty models keep Chat Completions, avoiding a protocol change for models that do not support Responses. **OpenAI-compatible** providers always keep Chat Completions, including GPT-6 gateway routes.
Assistant history uses output messages, preserving refusal content and message
phase; tool continuations retain the provider's output-item order.
If a tool turn is interrupted, history also includes the visible partial answer
after its completed native messages, so Continue and later turns can see it.

If a provider refuses a request because your organization or account must be
verified first (OpenAI asks a new organization to verify before some models
and features), Buddy says *This model requires additional access or account
verification. Check your provider account.* Verify it in your provider
account: no setting in Buddy changes it.

Buddy uses **Min / Low / Med / High / XHigh / Max** everywhere. Pickers show supported tiers when known, otherwise all six; **Auto** is the model default; automatic titles, image translation and the OCR tool's vision reading turn thinking off. Unsupported requests use a supported tier: **Min → Low** whenever minimal is unavailable (or the lowest higher tier if Low is unavailable too), including saved preferences and learned exclusions. On models with mandatory reasoning, turning thinking off requests their lowest tier. Sampling controls are sent only in modes that support them (often reasoning `none`). A rejected temperature is remembered for that effective reasoning mode, not for every request to the model.

### Network and Base URL rules

Buddy saves Base URL text with surrounding whitespace removed, without checking URL syntax. Partial or unusual addresses do not disable Save. Use **Test connection** or make a request to see connectivity errors.
Malformed OpenAI, Anthropic and Gemini Base URLs produce the same specific
localized message directing you to edit that provider, rather than an unexplained request error.
A Base URL that answers with a web page instead of the provider's API (a
self-hosted chat page's address, for example) says so in **Test connection**,
in the reply and in Draw: *This address answered with a web page, not the
provider's API. Check the Base URL.*

An OpenAI-compatible provider has no standard destination: clearing its Base URL
saves an unset address. Test connection and requests then fail without sending
its key to OpenAI or another vendor.

Security checks remain separate: credentials embedded in an address are refused, and plain `http://` or `ws://` works only for this device (`localhost`, `127.0.0.1` or `[::1]`) and, while the provider has no API key, for a server on your local network: an address such as `192.168.1.10`, `10.0.0.5` or `172.16.0.2`, or a name ending in `.local` such as `studio.local`. Every other address, and a server on your network once it has a key, needs HTTPS or a reverse proxy: your key never crosses the network unencrypted. What you send a key-less server over plain HTTP is not encrypted: anyone who can watch that Wi-Fi can read it, and on another Wi-Fi your phone sends it to whatever answers at that address there. On an iPhone, iPad or Mac, a server on your local network also needs Buddy's Local Network access: allow it when Buddy asks, or later in the iPhone's Settings → Privacy & Security → Local Network (on a Mac, System Settings → Privacy & Security → Local Network). Without it, Buddy can't reach the server.
On a security refusal, Add/Save keeps the provider form open with every typed
field intact and explains the rule. Test remains available for unusual drafts.
Key-bearing HTTP requests and WebSocket handshakes do not follow
redirects, even to the same host. A redirected provider request names the new
origin without showing URL credentials; check it and update the Base URL if
appropriate. A redirect never authorizes Buddy to forward your key.

### Where your key goes

Your API key is stored encrypted on your device and is sent only to that
provider, unless you include it in a backup. On Linux, the encryption is tied
to your computer and user account, so if your hardware changes, Buddy asks you
to enter your keys again.

Removing a provider asks for confirmation, then offers **Undo** for eight seconds.
Its stored API key and models remain intact until the pop-up closes without Undo.
Model and tag removals use the same recovery window. This does not close your
account with that provider.
The confirmation explains that window; the pop-up says **Removed**, not **Item
deleted**. If the delayed removal fails, the provider returns with **Could not
remove the provider.**
A realtime provider saved by an older Buddy (with **Add realtime provider**)
still lists here like any other provider, but Buddy no longer has realtime
calls, so its models fail when you choose them; remove it as above.

## On-device downloads

For speech and OCR models, click **Pause** to keep partial files, or **Resume**
to continue. The red circle **Stop** beside it fills as the model downloads and
discards partial files, confirming once more than 5% has downloaded.
**Discard partial download** asks separately, then offers the same eight-second
**Undo** before permanently deleting those files. After expiry they must be
downloaded again.
Its confirmation explains the Undo window, and its pop-up says **Partial download
discarded**. Files are retained during that window, not deleted immediately.

## Add models

Each provider card has four actions: **Edit**, **Browse**, **Model** and
**Remove**.

### Browse the provider's models

**Browse** lists the models the provider offers. Type in its **Search** field
to narrow the list and add the ones you want, then dismiss the picker. Each
added model gets a readable display name made from its ID, such as *Claude
Opus 5.5* for `anthropic/claude-opus-5.5`; it is only a starting point you can
change with **Edit**.

### Add a model by name

If the model you want isn't listed, choose **Model** and enter:

- **Display name**: how it appears in Buddy. Required in every Add/Edit model
  form, including cloud speech; blank names show **Enter a display
  name** and keep Add/Save disabled. Existing saved models are not renamed.
- **API name**: the exact model ID the provider uses, such as `gpt-4o`.
- **Context window (tokens, optional)**: the model or server's configured
  limit, available in Add and Edit. Buddy fills documented baseline limits for
  recognized IDs on official OpenAI, Anthropic and Google endpoints, including
  existing models with an unset limit. Saved positive limits and deliberately
  cleared limits are preserved. Metadata records the official source and model/
  catalog version; unknown IDs, local servers and gateways are not guessed.
  Web access reads up to 100,000 characters of each page, whatever this limit;
  a page too large for the model's window ends the reply with the context-limit
  message, so choose a model with a larger context. Some local servers, such
  as Ollama, cut a page that doesn't fit the model's window without an error,
  so the reply may miss part of it; raise the server's context size or choose
  a model with a larger context.
- **Max output tokens (optional)**: leave blank for Buddy's default: 8,192 when reasoning is enabled and the model declares reasoning levels or shows reasoning; 4,096 otherwise. A detected or entered model limit replaces that default; a request can lower but not exceed the configured limit.
For older Claude models that need a numeric thinking budget, Buddy reserves a
quarter of this shared limit (up to 2,048 tokens) for the answer. Every Claude
model receives its supported effort (Min → Low; XHigh → High), natively or
through a compatible gateway, so its picker offers Low, Med, High and Max, not
XHigh (older budgets would give XHigh the same budget as Max). A saved XHigh
preference displays as High without being overwritten, in History and Workshop
Changes too for the agent's pinned model. Other providers keep their supported
XHigh choices.

### Capabilities { #capabilities }

Each model has a set of **Capabilities**, which decide where Buddy offers it
and which options are available:

| Capability | Lets you… |
| --- | --- |
| **Vision (image input)** | attach images in Chat, use it for OCR |
| **Documents (PDF)** | attach PDFs; provider support varies. Text files need no document support: they go to every model as text |
| **Video input** | declare video support; with **Documents** on too, Chat's file attachment also accepts MP4, MOV and WebM |
| **Audio input (speech)** | use it for pronunciation feedback in Call |
| **Thinking levels** | choose the reasoning levels the model supports |
| **Shows reasoning** | read its thinking |
| **Temperature** | set how varied replies are |
| **Tool calls** | use **Web access** and [MCP servers](settings/mcp-servers.md) in Chat, the Workshop and Call's [Free talk](tools/call.md#free-talk) |
| **Image generation** | use it in Draw. A model with this box ticked is an image model: Chat, Translate, Lookup, Scribe, OCR, the Workshop, agents, Call's **Reply model** and **Grammar-check model** and Settings → General's **Title model** leave it out; only Call's **Pronunciation model**, which needs just **Audio input**, still lists it if it has that too |
| **Image editing** | edit images in Draw |

Claude Fable 5/5.1 and Mythos 5/5.1 infer image/PDF input and thinking support
when added by name or from Browse, just like the other current Claude families.

Buddy does not infer reference-image editing for stable-diffusion/SDXL,
FLUX.1 Schnell, FLUX Pro 1.1 or xAI Grok image-generation families; it does
for newer FLUX edit families and Kontext. Buddy updates a saved image-editing
guess only while it is still its own guess from the model's name: a box you
set, an **Auto-detect** result, something learned from the provider, or a
setting saved before Buddy recorded where it came from stays as it is.
When **Auto-detect** can't tell from the provider's answer whether one of
these families edits pictures, it keeps **Image editing** unticked; for any
other model it then follows **Image generation**.
References already in Draw's prompt box stay: remove them or select an
editing model before generating.

Buddy first guesses capabilities from the model's name. Choose
**Auto-detect** to test them against the provider instead, or tick the boxes
yourself.
While probing, **Auto-detect** becomes an outlined red **Stop** in place, retaining
the percentage when known. Model browsing shows a red circle **Stop**
instead of a loading spinner; clicking it cancels the catalog request.
Checking just one capability replaces its own icon with a red circle
**Stop**, not the header's Auto-detect control; it cancels only that check.

## Choose a model on a tool

Each tool has its own model, chosen from the model name at the top of the
screen. The picker lists only models that fit the tool (for example, Draw shows
only image models), and lets you search by model, provider or tag.

To keep a model at the top of the list, choose the pin at the end of its row
(**Pin** and the model's name). It moves under **Pinned**, above **All
models**, in the order you pin them; pinning doesn't choose the model or
close the picker. Your pins are shared by every tool's picker, and each shows
only the pinned models that fit it, so Draw shows your pinned image models.
Search, **By provider**, **By tag** and **Recently added** keep each row's
pin, without a Pinned group. Choose a filled pin (**Unpin** and the name) to
unpin a model; **Undo** pins it again. A tool's own choice, such as Lookup's
**Dictionary only**, stays above the pinned models and has no pin. Backups
keep your pins.

When the picker has no models that fit and no choices of its own,
**Providers & models** closes the picker and opens that settings page. Back
returns to the tool that opened the picker, without selecting or changing a
model. A search that matches none of the picker's models says **No matching
models**, without that button.

## Tags

Tags group models, for example *fast* or *work*. Buddy starts you off with
six: **Daily**, **Coding**, **Vision**, **Reasoning**, **Fast** and **Cheap**,
shown in Buddy's language; a tag you create keeps the name you type. Choose
**Manage tags** to create them, then add them to a model. The model picker can group models
**By tag**. Each row shows the model's display name and provider, then its
tags; a model's API name is listed in Providers & models. In Manage tags, the
pencil beside **Tags** (**Edit tags**) opens them in a sheet over the dialog:
drag a tag to reorder it, pin it to keep it first wherever tags are listed, or
choose its × (**Delete** and its name) to delete it from every model once you
confirm. A pinned tag carries a small pin in its corner.

Voice models (speech recognition and read-aloud) use their own tags, which
Buddy assigns by itself: **STT** or **TTS** for the kind of
model, **Live** and **Batch** for the modes a speech-recognition model supports,
and **Local** for on-device models. Local is the one tag both sets share; you
can also add it to a language model served by your own computer.

