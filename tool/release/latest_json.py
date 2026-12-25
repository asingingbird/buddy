#!/usr/bin/env python3
"""Writes latest.json, the file Buddy's Check for updates reads from the
website (https://asingingbird.github.io/buddy/latest.json) in every build that was
downloaded from the website or its release page or installed from its apt
repository (lib/services/update/update_checker.dart).

    latest_json.py --tag v1.4.0 [--asset NAME ...] [--apt] > latest.json

The Docs workflow runs it when it publishes the site for a release
(.github/workflows/docs.yml), with the names of the assets on the matching
public release in asingingbird/buddy, where users download them (docs/RELEASE.md
§8), and --apt when the site serves the apt repository. Each channel's
download is its asset there; a channel with no single matching asset (not
uploaded, or two) gets the release page, which lists them all.

The APKs are one per ABI (flutter build apk --split-per-abi:
app-arm64-v8a-release.apk, app-armeabi-v7a-release.apk,
app-x86_64-release.apk), so "apk" lists them by the ABI their names carry;
an .apk build offers them to choose from, the one best for the device marked
(lib/core/apk_abi.dart), and opens the release page when none is listed.

The .flatpak bundle is named for its version, io.github.asingingbird.buddy-1.4.0.flatpak
(linux/packaging/build_flatpak.sh), and a .flatpak build shows the command
that installs the file by that name (lib/services/update/update_action.dart),
so only that asset is its download; any other gets the release page.

    {
      "version": "1.4.0",
      "notes": "https://github.com/asingingbird/buddy/releases/tag/v1.4.0",
      "downloads": {"apk": {"arm64-v8a": ..., "armeabi-v7a": ...,
                            "x86_64": ...},
                    "dmg": ..., "windows": ..., "flatpak": ..., "deb": ...}
    }
"""
import argparse
import json
import re
import sys
import urllib.parse

PUBLIC = 'https://github.com/asingingbird/buddy'
APT = 'https://asingingbird.github.io/buddy/apt'
SEMVER = re.compile(
    r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)'
    r'(?:-((?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*)'
    r'(?:\.(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*))*))?'
    r'(?:\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$')

# The ABIs the release builds an APK for, as their file names carry them
# (lib/core/apk_abi.dart's apkAbis).
APK_ABIS = ['arm64-v8a', 'armeabi-v7a', 'x86_64']

# Each website channel's asset, by name and the release's version: exactly
# one must match.
CHANNELS = {
    'dmg': lambda n, v: n.endswith('.dmg'),
    # The Windows installer; a Microsoft Store package (.msix) is not one.
    'windows': lambda n, v: n.endswith('.exe') or n.endswith('.msi'),
    # The bundle named for this version, the file Buddy's command installs
    # (which names the version without build metadata, as SemVer prints it).
    'flatpak': lambda n, v: n == f"io.github.asingingbird.buddy-{v.split('+')[0]}.flatpak",
    'deb': lambda n, v: n.endswith('.deb'),
}


def latest(tag, assets, apt):
    version = tag[1:] if tag.startswith('v') else tag
    if not SEMVER.match(version):
        raise SystemExit(f'error: tag {tag} is not v<semantic version>')
    page = f'{PUBLIC}/releases/tag/{urllib.parse.quote(tag)}'
    names = sorted(set(assets))

    def download(name):
        return (f'{PUBLIC}/releases/download/{urllib.parse.quote(tag)}/'
                f'{urllib.parse.quote(name)}')

    # Each ABI's one APK, its ABI a whole word of the name (x86_64 is not
    # x86); an ABI with none, or with two, is left out.
    apks = {}
    for abi in APK_ABIS:
        word = re.compile(rf'(?<![A-Za-z0-9]){re.escape(abi)}(?![A-Za-z0-9])')
        found = [n for n in names if n.endswith('.apk') and word.search(n)]
        if len(found) == 1:
            apks[abi] = download(found[0])
    downloads = {'apk': apks}
    for channel, matches in CHANNELS.items():
        found = [n for n in names if matches(n, version)]
        downloads[channel] = download(found[0]) if len(found) == 1 else page
    # apt users update from the repository the website serves.
    if apt:
        downloads['deb'] = APT
    return {'version': version, 'notes': page, 'downloads': downloads}


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--tag', required=True)
    parser.add_argument('--asset', action='append', default=[])
    parser.add_argument('--apt', action='store_true')
    args = parser.parse_args(argv)
    json.dump(latest(args.tag, args.asset, args.apt), sys.stdout, indent=2)
    sys.stdout.write('\n')


if __name__ == '__main__':
    main(sys.argv[1:])
