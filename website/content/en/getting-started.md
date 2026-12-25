# Getting started

This guide takes you from a fresh install to your first reply in a few minutes.

## 1. Open Buddy

The first time you open Buddy, the **Chat** screen shows
*"Add a provider and model to get started"*. Buddy doesn't come with an AI
service of its own; you connect one.

The bar on the left (or at the bottom on a narrow window) lists the tools:
**Chat**, **Draw**, **Call**, **Tools** and **Settings**. More tools, Translate
among them, live under **Tools**; you can choose which appear on the bar in
[Settings → Navigation bar](settings/index.md#navigation-bar).

## 2. Connect a model

You have two options, and you can use both.

=== "A cloud provider (your API key)"

    Use a supported provider you choose and its API key. You can also connect
    any service with an OpenAI-compatible API.

    1. Open **Settings → Providers & models**.
    2. Choose **Add provider**, pick its **Kind**, and paste your **API key**.
    3. Choose **Test connection**, then **Add**.
    4. On the new provider, choose **Browse** and add the models you want.

    The full walkthrough is in [Providers and models](providers.md).

=== "A local server (free, offline)"

    Run a model on your own computer with a local server such as Ollama or
    LM Studio. There's no cost, and it works without a network connection.

    1. Start the server and load a model in it.
    2. In **Settings → Providers & models**, choose **Add provider** and pick
       **OpenAI-compatible**. Enter the server's address as the **Base URL**
       (for Ollama, `http://localhost:11434/v1`; for a server on another
       computer on your network, that computer's address, such as
       `http://192.168.1.10:11434/v1`, with the server set to accept
       connections from other devices) and leave **API key** empty: local
       servers don't need one. On an iPhone, iPad or Mac, a server on another
       computer also needs Buddy's Local Network access: allow it when Buddy
       asks, or later in the iPhone's Settings → Privacy & Security → Local
       Network (on a Mac, System Settings → Privacy & Security → Local
       Network). Without it, Buddy can't reach the server.
    3. On the new provider, choose **Browse** and add the model.

## 3. Send your first message

1. Go back to **Chat**.
2. Choose the model name at the top and select the model you just added.
3. Type in **Ask anything…** and press ++enter++.

The reply streams in as it's written.

While work runs, its originating action becomes **Stop** in the same place.
Icon actions use a red circle; labeled actions keep their button's shape and read **Stop**.
Downloads have a **Pause**/**Resume** button; the circle Stop beside it shows
the progress, discards partial files and may request confirmation. In Call, **End**
and **Mute** remain separate from stopping a pending reply or playback.

## Next

- Tune a reply with the options in the top bar: [Chat](tools/chat.md).
- Save instructions you reuse as an [agent](tools/agents.md).
- Turn on voice input and read-aloud in [Voice and speech](settings/voice.md).
- Keep a copy of your setup with [Backup and restore](settings/backup.md).

## Back and navigation

Back first closes an open dialog, picker, drawer or pushed page. A tool you open
from **Tools** while it isn't on the bar opens as a page over Tools, like a
Settings page, and Back returns to Tools; at a tab root other than Chat, Back
returns to Chat. On Android, Back at the Chat root sends Buddy to the
background, as Home does: what runs keeps running, and Buddy opens again as you
left it; Back never closes Buddy. A tool on the bar
opens as its own tab from Tools, without a back arrow. Turning the phone or
resizing the window leaves an open page as it is, with its back arrow; if its
tool now fits on the bar, its button there stays unlit, and tapping it turns
the page into the tool's tab. **Tools** stays on the bar, lit, while Tools or a
page opened from it shows, even when every tool fits. On a Lookup page, after
you tap a word or phrase in a result, the back arrow is Lookup's own **Back**
to the previous word; Android Back and the iPhone and iPad swipe still close
the page.

Every return slides the page away the same way, whether you tap the back arrow,
press Back or swipe. On iPhone and iPad, swipe right from the left edge: the
page follows your finger, and letting go early slides it back. On a page opened
from Tools, open a tool's history drawer with its button. Away from the edge,
horizontal content drags stay with their canvas, slider or scroller. On
Android, the system Back gesture or button follows the same order, with
predictive Back where the device supports it. Desktop has no swipe or slide.
Leaving a tool's page doesn't stop its work: a weather report, rate or reply
is there when you open the tool again. **Read** in Translate, OCR, Scribe or
Lookup stops when you leave the tool, by Back or by switching tabs, as voice
input does.

## Small windows

Buddy needs a window at least 320 px wide, and at least 400 px tall when its
bar is at the bottom (296 px when the bar is at the side, or on a phone on its
side), not counting the system bars or the keyboard. In a smaller split-screen
pane, Slide Over or freeform window, Buddy shows **This window is too small for
Buddy** until the window is larger again: drag the split-screen divider or open
Buddy full screen. Whatever was running keeps going, such as a reply, a call or
a download, and when the window grows back everything is as you left it, the
field you were typing in included. While a call runs, **End** hangs it up from
there. Back does nothing while the message shows, so nothing behind it closes;
Home, Recents and the split-screen divider work as usual. On a computer, Buddy's
window can't be made smaller than 360 × 480.

## Files and folders

On a computer, Buddy remembers where you last saved a file and where you
last opened one, each on its own. A save dialog (a picture, a reply or code
saved to a file, a shared conversation, agent, skill or MCP server, a
backup) opens in the folder you last saved to. An open dialog (a picture or
file attached in Chat or the Workshop, a picture for OCR, Translate or a
Draw reference, an agent, skill or MCP server to import, a backup to
restore) opens in the folder you last opened a file from. Both are kept
when you quit; backing out of a dialog changes neither, and a folder that
has been removed or renamed opens where your system chooses. They belong to
this device, so no backup carries them. On a phone or tablet, the photo
library and the system's file picker choose where they open.

## Searching a list { #searching-a-list }

A list's Search finds an item when every word you type is in it, in any
order: “red apple” finds “The apple is red”. Capitals and accents don't
matter, tone marks included, so “cafe” finds “Café”, “ni hao” finds
“nǐ hǎo” and “pho” finds “Phở”. Words are what spaces separate, so Chinese
typed without spaces is found as you typed it. This is how Draw's and Call's
History, the cards in Translate, Scribe and OCR, Saved words, the Agents and
Skills pages, a backup's history picker and the lists that narrow as you
type, such as a chat's Skills and **Browse** in Providers & models, search.
Chat's and the Workshop's History take your words in any order too, but
all of them in one message or all in the title, and there accents count.
The model and font pickers, Convert's unit and currency lists and the MCP
servers lists match more loosely, finding the letters you type in their
order: “gpt4o” finds “GPT-4o”.

## Quitting while work runs { #quitting-while-work-runs }

On a computer, closing Buddy's window or quitting it (++cmd+q++ or **Quit** in
the Dock on a Mac, ++alt+f4++ on Windows and Linux) while work that saves
something is still running asks first. That includes a reply still being
written, a call in progress (not a paused one), Scribe or Translate at work
(OCR in a Translate image card too), a picture being read in the OCR tool, a
word lookup, a Weather or currency load, a model download (not a paused one)
and a setting being saved. Work that saves nothing doesn't ask: a connection
test or reading aloud quits at once. The question names what is running, for
example *"Running now:
Chat. Quitting stops this work before it finishes."* **Keep running** (the
default; ++esc++ does the same) leaves Buddy open and the work going; **Quit**
quits now and the work stops. If the work ends while the question is open, it
stays open until you answer. An **Undo** message still showing is never asked
about: Buddy completes that removal, then quits. When nothing is running,
Buddy quits at once. During a
backup or restore you get only its own question instead (see
[Backup and restore](settings/backup.md)). Phones and tablets have no quit, so
they don't ask: on Android, Back at the Chat root sends Buddy to the background,
and the work goes on.
