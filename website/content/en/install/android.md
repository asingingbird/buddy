# Install on Android

!!! note "Coming soon"
    Buddy isn't released for this platform yet. When it is, this page will
    link to where to get it. Until then, the places this page names don't
    have Buddy yet.

Buddy for Android is available two ways. Pick one:

| | Google Play | APK from this website |
| --- | --- | --- |
| **Install** | From Google Play, like any app | Download the file and open it |
| **Updates** | Google Play installs them | You download each new version |

Both are the same Buddy, but one can't be installed over the other: see
[Switching between them](#switching).

## Requirements

- Android 7.0 or newer.

## Google Play

Install Buddy from Google Play, like any other app. Google Play keeps it up
to date.

## APK from this website { #apk }

Each release has one APK for each kind of processor:

| File | For |
| --- | --- |
| `app-arm64-v8a-release.apk` | 64-bit ARM (most phones) |
| `app-armeabi-v7a-release.apk` | 32-bit ARM (older phones) |
| `app-x86_64-release.apk` | 64-bit x86 (Chromebooks and emulators) |

1. Download the APK for your device from the release page.
2. Open the downloaded file. The first time, Android asks you to allow the
   app you opened it from, such as your browser or file manager, to install
   apps. Allow it, then install Buddy.

Keep to the same APK for later versions: Android won't install a 32-bit
APK over the 64-bit one, for example.

## Switching between them { #switching }

Buddy from Google Play and the APK from this website are signed with
different keys, so one can't be installed over the other. To switch, make a
backup in Settings → Backup & restore, uninstall Buddy, install it from the
other place and restore the backup.

Uninstalling removes Buddy's data from the device, so make the backup first.
A backup leaves out your API keys unless you turn on **API keys**: see
[Backup and restore](../settings/backup.md).

## First launch and permissions

Open Buddy from your apps. It asks for a permission the first time you use
something that needs it, not when it starts:

- **Microphone**: the first time you tap a microphone to dictate, or start a
  [Call](../tools/call.md), Android asks to let Buddy record audio. If you
  refuse, Buddy says *Voice input needs microphone permission. Enable it in
  system settings.*
- **Notifications** (Android 13 or newer): the first time a reply or a
  picture is being made, Android asks to let Buddy show notifications. While
  that work goes on with Buddy in the background, the notification
  *Buddy is still working* shows it; tap it to return to Buddy. You can
  refuse: the work goes on all the same.
- **Camera and photos**: Buddy doesn't ask. **Camera** and **Take photo** open
  your camera app, and **Photo** opens Android's photo picker; Buddy gets only
  the photo you take or choose.
- **Saving pictures**: **Save to device** saves a picture to your photos. On
  Android 9 or older, Android asks once for access to your device's storage
  the first time you save one; newer versions don't ask.

Android gives Buddy the rest without asking: internet access, to reach the
services you connect, and running in the background while it finishes a
reply or a picture.

You pick files in Android's file picker. Buddy is also offered under **Open
with** for its backups (`.bbk`), shared agents, skills and MCP servers
(`.bs`), and Markdown, text and JSON skills and agents, and under **Share**
for the same files except plain text (see [Agents](../tools/agents.md)).

## Updates

**Check for updates** in Settings → About asks only the place you got Buddy
from, and only when you tap it (see
[Check for updates](../settings/index.md#check-for-updates)).

- **Google Play** updates Buddy like your other apps. The row says *Google
  Play keeps Buddy up to date.* and opens Buddy's page in Google Play.
- **The APK**: the row asks this website. When a newer version is out, it
  says **Version 1.2.0 is available.**, and **Download version 1.2.0** asks
  which APK to download (**Choose the APK**). The one for your device is
  marked **Best for this device**; one your device can't run says
  **Doesn't run on this device**, and one Android won't install over the
  Buddy you have says **Can't replace this install**, both grayed out.
  Open the downloaded APK to install it over the old one; your chats and
  settings stay. **Release notes** shows what changed.

## Uninstall

Uninstall Buddy as any app: touch and hold its icon and choose Uninstall.
Uninstalling normally removes Buddy's data from the device too; to erase it,
API keys included, before that, use **Settings → About → Delete all data**.
See [Data location and removal](other.md#data-location-and-removal).

## After installing

Continue with [Getting started](../getting-started.md).
