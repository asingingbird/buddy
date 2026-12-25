# Troubleshooting

A long message's pop-up may show a shorter version of it; **Settings →
Notifications** keeps the full message.

## Installing on Linux

**apt says `Depends: libc6 (>= 2.39)`.**
Your distribution is older than the `.deb` supports (Ubuntu 22.04, Debian 12
and earlier). Install the [Flatpak](install/linux.md#flatpak)
instead.

**Buddy doesn't appear in the menu after installing the Flatpak.**
Log out and back in once. This is only needed the first time you use Flatpak.

**Buddy won't start after a system update.**
If you use an NVIDIA graphics card and just upgraded your drivers, restart your
computer. Until you do, the new driver files don't match the driver still
running, and no app can draw on screen.

## Providers and keys

**"API key not set, please re-enter".**
The provider has no saved key, for example after importing a backup without
keys. Enter the key in **Settings → Providers & models**.

**"This computer's hardware seems to have changed" or "A saved API key or token couldn't be read".**
On Linux, keys and tokens are tied to your computer and account. Re-enter
them in **Settings → Providers & models**, **Settings → Web access** and
**Settings → MCP servers**, your proxy's password in
**Settings → Network**, and your WAQI token in Weather's **Air quality**
card.

**A model isn't offered in a tool.**
Each tool only lists models that can do its job. Check the model's
[capabilities](providers.md#capabilities), or run **Auto-detect** on it.

**An option is grayed out.**
The current model doesn't support it, for example
*Temperature (not supported by this model)*.

## Voice

**"Voice input needs microphone permission".**
Allow microphone access for Buddy in your system settings.

**"No voice-input model", "Read-aloud needs a voice" or "Read-aloud: download a voice or pick a cloud one".**
Download a free model in **Settings → Providers & models** (see
[On-device models](on-device.md)), or add a cloud speech provider.

**"Kokoro can't read Spanish. Choose a cloud read-aloud model." or "Kokoro, the on-device voice, reads English only".**
The on-device voice can't read other languages. To hear them read aloud, choose
a cloud read-aloud model in [Voice and speech](settings/voice.md).

## Web access { #web-search }

**"…: a key at its limit was disabled" or "…: a key hit its usage limit and was disabled".**
The key reached its limit, and Web access marks it **Limit hit**. Wait for it
to reset, add another key, or rely on a
free engine. See [Web access](settings/web-search.md#key-problems).

## Saving and sharing

If saving code, a note, an agent or a skill fails, Buddy shows an error toast;
canceling the save dialog is silent. Choose Save or Share again to retry, and
check that the destination is writable. A failed note run keeps its input and
offers Retry in the result's error panel.

**"This image is no longer available." or "Image missing".**
The picture's file is missing from Buddy's data folder. If the database file
was moved, renamed or replaced, quit Buddy, put the right `buddy.ba` back and
start Buddy again: pictures nothing uses are kept in `attachments/.unused/`
for 30 days and come back as soon as the database uses them again (see
[Privacy](privacy.md)). Restoring a backup with **Merge** also brings back a
picture the backup has.

## Still stuck?

Report the issue on [GitHub Issues](https://github.com/asingingbird/buddy/issues) (see [Support](support.md)) and describe what happened. Include any error messages you saw. Issues are public, so don't post API keys, backups, or other secrets. Buddy has no in-app diagnostics
recorder or diagnostics export.
