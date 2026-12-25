# Install on Linux

!!! note "Coming soon"
    Buddy isn't released for this platform yet. When it is, this page will
    link to where to get it. Until then, the places this page names don't
    have Buddy yet.

Buddy for Linux is available two ways. Pick one:

| | apt (`.deb`) | Flatpak |
| --- | --- | --- |
| **Works on** | Ubuntu 24.04, Debian 13, Linux Mint 22 or newer, and distributions based on them | Almost every distribution, including older ones such as Ubuntu 22.04 and Debian 12 |
| **Updates** | With your normal system updates | Install the newer release file |
| **Sandboxed** | No | Yes |

If you use Ubuntu 24.04 or newer, apt is the simplest choice. On anything else,
use Flatpak.

!!! note "64-bit PCs only"
    Buddy for Linux runs on 64-bit Intel and AMD computers (x86-64). ARM
    computers such as the Raspberry Pi are not supported yet.

## apt (Ubuntu, Debian, Linux Mint)

Buddy has its own apt repository. You add it once, and from then on Buddy
installs and updates like any other package.

### 1. Add the Buddy repository

Open a terminal and run:

```bash
sudo curl -fsSLo /usr/share/keyrings/buddy-archive-keyring.gpg \
  https://asingingbird.github.io/buddy/apt/buddy-archive-keyring.gpg
sudo curl -fsSLo /etc/apt/sources.list.d/buddy.sources \
  https://asingingbird.github.io/buddy/apt/buddy.sources
```

The first command downloads the key that Buddy's packages are signed with; the
second tells apt where the repository is. apt refuses any package from this
repository that isn't signed with that key.

### 2. Install

```bash
sudo apt update
sudo apt install buddy
```

Buddy now appears in your applications menu. You can also start it from a
terminal with `buddy`.

### Data location

The database (`buddy.ba`), pre-upgrade copies (`buddy.ba.v<N>.bak`), and
other app data live in `$XDG_DATA_HOME/io.github.asingingbird.buddy`, normally
`~/.local/share/io.github.asingingbird.buddy`.
Cache uses `$XDG_CACHE_HOME/io.github.asingingbird.buddy`, normally
`~/.cache/io.github.asingingbird.buddy`; Flatpak uses its own XDG directories for both.
Buddy never adopts, changes or cleans a folder named `buddy`. Recover legacy
data through an explicit encrypted backup exported from a compatible older build.

This includes attachments, call recordings, speech/OCR models and
`secure_store.enc`. Transient speech files
use a private directory in the per-user app cache. See [Privacy](../privacy.md)
for safe pre-upgrade `.bak` recovery and files that uninstall does not remove.

Pre-upgrade recovery copies may still contain items you later delete. Buddy keeps each copy for 7 days after its upgrade succeeds, then removes it on the next successful database open; Delete all data removes them immediately.

### Update

Buddy updates with the rest of your system. To update only Buddy:

```bash
sudo apt update && sudo apt install --only-upgrade buddy
```

### Uninstall

```bash
sudo apt remove buddy
```

This removes the app but keeps your data. To delete your data as well, also
remove `~/.local/share/io.github.asingingbird.buddy`. To stop using the repository,
delete `/etc/apt/sources.list.d/buddy.sources` and
`/usr/share/keyrings/buddy-archive-keyring.gpg`.

User-created exports are not deleted by uninstalling.

!!! warning "\"Depends: libc6 (>= 2.39)\" when installing"
    Your distribution is older than Buddy's `.deb` supports (for example Ubuntu
    22.04 or Debian 12). apt stops rather than installing an app that could not
    start. Use [Flatpak](#flatpak) instead.

## Flatpak (any distribution) { #flatpak }

### 1. Set up Flatpak

Many distributions (Linux Mint, Fedora, Pop!_OS and others) come with Flatpak
already set up; skip to step 2.

On **Ubuntu**, Flatpak isn't installed by default. Set it up once:

```bash
sudo apt install flatpak
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
```

Then log out and back in, so apps you install appear in your menu. For other
distributions, see the [Flatpak setup guide](https://flatpak.org/setup/).

### 2. Install Buddy

Each release's bundle carries its version in its name, such as
`io.github.asingingbird.buddy-1.2.0.flatpak`. Download the one in the
[latest release](https://github.com/asingingbird/buddy/releases/latest), then
run, in the folder you saved it to, with its version in place of 1.2.0:

```bash
flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak
```

The first time, Flatpak also downloads the shared GNOME runtime Buddy runs on.

Start Buddy from your applications menu, or with:

```bash
flatpak run io.github.asingingbird.buddy
```

### Update and uninstall

To update, download the new version's `.flatpak` from the releases page and
install it the same way, with the new version in its name; **Check for
updates** in Settings → About opens that download in your browser and shows
that command. To uninstall:

```bash
flatpak uninstall io.github.asingingbird.buddy
```

Add `--delete-data` to remove your data too. Flatpak keeps it in
`~/.var/app/io.github.asingingbird.buddy`.

The live database and pre-upgrade copies persist under
`~/.var/app/io.github.asingingbird.buddy/data/io.github.asingingbird.buddy/`, not in the
sandbox's temporary Documents/home folder.

### What the Flatpak can access

Buddy's Flatpak runs in a sandbox and is only given what its features need:

| Access | Used for |
| --- | --- |
| Network | Reaching the providers you connect |
| Display and GPU | The window, and running on-device models |
| Microphone and speakers | Voice input, calls and read-aloud |

It has no access to your files or your location. When you attach or save a
file, you pick it in your system's file dialog, and Buddy sees only that file.

## After installing

Continue with [Getting started](../getting-started.md).
