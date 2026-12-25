# Install on macOS

!!! note "Coming soon"
    Buddy isn't released for this platform yet. When it is, this page will
    link to where to get it. Until then, the places this page names don't
    have Buddy yet.

Buddy for Mac is a download from this website: a `.dmg` disk image that
Apple has notarized, which macOS checks before it opens an app from the
internet.

## Requirements

- A Mac with Apple silicon. Macs with an Intel processor aren't supported.
- macOS 12 Monterey or newer.

## Get Buddy

1. Download the `.dmg` from the release page.
2. Open it and drag **Buddy** to your **Applications** folder.
3. Open Buddy from your Applications folder.

## First launch and permissions

Buddy asks for a permission the first time you use something that needs it,
not when it starts, and macOS shows Buddy's reason with each request:

- **Microphone**: the first time you dictate, or start a
  [Call](../tools/call.md): *Buddy uses the microphone for dictation, voice
  conversations and speaking practice.* If you refuse, Buddy says *Voice
  input needs microphone permission. Enable it in system settings.*
- **Local Network**: when Buddy first reaches a server or proxy you set up on
  your local network, such as Ollama or LM Studio on another computer:
  *Buddy connects to local AI servers and proxies you configure, such as
  Ollama, LM Studio or a proxy on another device.* Without it, Buddy can't
  reach that server; you can allow it later in System Settings → Privacy &
  Security → Local Network.

Buddy runs in Apple's App Sandbox, which gives it only what its features
need:

| Access | Used for |
| --- | --- |
| Network (outgoing only) | Reaching the providers and services you connect |
| Microphone, once you allow it | Voice input and calls |
| The files you choose | Attachments, imports, backups and saved files |
| Your keychain | Keeping your API keys |

Buddy sees only the files you pick in a file dialog, drop onto it or open in
it. A Mac has no **Camera** or **Take photo** in Buddy: add pictures from
files, by dropping them or by pasting them. Buddy's backups (`.bbk`) and
shared agents, skills and MCP servers (`.bs`) open in Buddy from the Finder,
and **Open With** lists Buddy for Markdown, text and JSON files, never as
their default app (see [Agents](../tools/agents.md)).

## Updates

**Check for updates** in Settings → About (*Asks Buddy's website whether
there is a newer version.*) asks this website, only when you tap it. When a
newer version is out, it says **Version 1.2.0 is available.**:
**Download version 1.2.0** opens the new `.dmg` in your browser, and
**Release notes** shows what changed. Quit Buddy, then install the new version
as before: drag it to your Applications folder and replace the old one. Your
chats and settings stay. See
[Check for updates](../settings/index.md#check-for-updates).

## Uninstall

Quit Buddy and move it from your Applications folder to the Trash. That
leaves Buddy's data on your Mac: to erase it, API keys included, use
**Settings → About → Delete all data** first, and see
[Data location and removal](other.md#data-location-and-removal) for the
folder that stays.

## After installing

Continue with [Getting started](../getting-started.md).
