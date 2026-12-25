# Platforms

Buddy runs on Linux, macOS, Windows, Android, iPhone and iPad. No platform is
released yet: each platform's guide says where to get Buddy once it is.

| Platform | Status | Runs on |
| --- | --- | --- |
| [Linux](linux.md) | Coming soon | 64-bit Intel and AMD PCs (x86-64) |
| [macOS](macos.md) | Coming soon | Macs with Apple silicon, macOS 12 Monterey or newer |
| [Windows](windows.md) | Coming soon | Windows 10 version 1809 or newer, 64-bit (x64) |
| [Android](android.md) | Coming soon | Android 7.0 or newer |
| [iPhone and iPad](ios.md) | Coming soon | iOS or iPadOS 15.1 or newer |

The guides on this site apply to every platform. Where a feature works
differently or isn't available on one, the guide says so.

## Data location and removal

The database, `buddy.ba`, and pre-upgrade copies named `buddy.ba.v<N>.bak`
live in application support, not Documents:

| Platform | Location |
| --- | --- |
| Windows | `%APPDATA%\asingingbird\Buddy` |
| macOS (sandboxed) | `~/Library/Containers/io.github.asingingbird.Buddy/Data/Library/Application Support/io.github.asingingbird.Buddy` |
| iOS | The app container's `Library/Application Support` |
| Android | The app's internal files directory (`/data/user/0/io.github.asingingbird.buddy/files` for the primary user) |

Use **Settings → About → Delete all data** before uninstalling to erase Buddy's
active data and credentials. Desktop uninstallers may leave the folders above;
remove them to remove retained app data. Mobile uninstall normally
removes the app container, subject to OS backup behavior. Exports you saved
elsewhere are yours to remove.

Pre-upgrade recovery copies may still contain items you later delete. Buddy keeps each copy for 7 days after its upgrade succeeds, then removes it on the next successful database open; Delete all data removes them immediately.

The support folder also contains attachments, call recordings and downloaded
speech/OCR models. See [Privacy](../privacy.md)
for credential storage, temporary files and safe pre-upgrade `.bak` recovery.
