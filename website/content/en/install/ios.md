# Install on iPhone and iPad

!!! note "Coming soon"
    Buddy isn't released for this platform yet. When it is, this page will
    link to where to get it. Until then, the places this page names don't
    have Buddy yet.

Buddy for iPhone and iPad comes from the App Store.

## Requirements

- An iPhone or iPad with iOS or iPadOS 15.1 or newer.

## Get Buddy

Install Buddy from the App Store, like any other app. It's the same app on
iPhone and iPad.

## First launch and permissions

Open Buddy from your Home Screen. It asks for a permission the first time you
use something that needs it, not when it starts, and iOS shows Buddy's reason
with each request:

- **Microphone**: the first time you tap a microphone to dictate, or start a
  [Call](../tools/call.md): *Buddy uses the microphone for dictation, voice
  conversations and speaking practice.* If you refuse, Buddy says *Voice
  input needs microphone permission. Enable it in system settings.*
- **Camera**: the first time you take a photo (**Camera** in Chat and the
  Workshop, **Take photo** in OCR and Translate, **Camera** under Draw's
  **Add reference**): *Buddy uses the camera for chat and drawing
  attachments, OCR and image translation.*
- **Photos**: choosing a photo (**Photo**, **Choose image**) asks nothing:
  Buddy gets only the photos you pick. The first time you save a picture to
  Photos (**Save to device** in Draw, or a translated picture), iOS asks to
  let Buddy add to your photos: *Buddy saves generated images to your photo
  library.*
- **Local Network**: the first time Buddy reaches a server or proxy you set
  up on your local network, such as Ollama or LM Studio on another computer:
  *Buddy connects to local AI servers and proxies you configure, such as
  Ollama, LM Studio or a proxy on another device.* Without it, Buddy can't
  reach that server; you can allow it later in the iPhone's Settings →
  Privacy & Security → Local Network.

If you refused the camera, Buddy says *Allow photo or camera access in system
settings, then choose the image again.*; if Screen Time or device management
blocks the camera, Buddy says that instead. If you refused adding to Photos,
saving says *Could not save the image. Check storage permissions and try
again.*

Buddy doesn't ask to send notifications. When you switch away while a reply
or a picture is being made, iOS gives Buddy some background time, which iOS
decides; when that runs out, the work stops where it got to.

From the Files app or another app, you can open in Buddy its backups
(`.bbk`), shared agents, skills and MCP servers (`.bs`), and Markdown, text
and JSON skills and agents (see [Agents](../tools/agents.md)).

## Updates

You update Buddy in the App Store, as your other apps. **Check for updates**
in Settings → About (*Asks the App Store whether there is a newer version.*)
asks the App Store of your account's country or region, only when you tap
it, then says **Buddy is up to date.** or **Version 1.2.0 is available.**;
**Open the App Store** opens Buddy's page there, where it updates. See
[Check for updates](../settings/index.md#check-for-updates).

## Uninstall

Remove Buddy as any app: touch and hold its icon on the Home Screen and
choose Remove App. That normally removes Buddy's data from the device too;
to erase it, API keys included, before that, use **Settings → About →
Delete all data**. See
[Data location and removal](other.md#data-location-and-removal).

iCloud and Finder backups of your device leave out Buddy's data, and your API
keys stay on this device. To move Buddy to a new iPhone or iPad, make an
encrypted backup in **Settings → Backup & restore** and restore it there (see
[Backup and restore](../settings/backup.md) and [Privacy](../privacy.md)).

## After installing

Continue with [Getting started](../getting-started.md).
