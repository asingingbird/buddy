#!/usr/bin/env bash
# Builds buddy_<version>_amd64.deb from a `flutter build linux --release` bundle.
#
#   linux/packaging/build_deb.sh <version> [bundle-dir] [out-dir]
#
#   version     pubspec's build-name (e.g. 1.4.0, or 1.0.0-rc.1 for a
#               rehearsal), made the Debian version by deb_version.sh
#               (1.0.0-rc.1 -> 1.0.0~rc.1).
#   bundle-dir  defaults to build/linux/x64/release/bundle
#   out-dir     defaults to build/linux/deb
#
# Runs on the SAME Ubuntu release the bundle was built on (24.04). The package
# dependencies are computed from the bundle's binaries by dpkg-shlibdeps against
# that host's packages, so a newer or older host would compute different names.
#
# Layout installed by the package:
#   /usr/lib/buddy/                   the bundle, prepared by prepare_bundle.sh
#   /usr/bin/buddy                    symlink to /usr/lib/buddy/buddy
#   /usr/share/applications/…desktop  launcher entry
#   /usr/share/icons/hicolor/…/…png   launcher icon
#   /usr/share/doc/buddy/copyright, LICENSE, THIRD_PARTY_NOTICES.md
#
# The Flutter binary resolves its libraries through RUNPATH=$ORIGIN/lib, which
# the kernel reports as the symlink's TARGET directory, so /usr/bin/buddy finds
# /usr/lib/buddy/lib without a wrapper script.
set -euo pipefail

readonly APP_ID="io.github.asingingbird.buddy"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
readonly HERE ROOT

version="${1:?usage: build_deb.sh <version> [bundle-dir] [out-dir]}"
bundle="${2:-$ROOT/build/linux/x64/release/bundle}"
out="${3:-$ROOT/build/linux/deb}"

# A pre-release's "-" becomes Debian's "~" (1.0.0-rc.1 -> 1.0.0~rc.1), which
# apt orders before the release; build metadata ('+'), which a pubspec
# build-name never carries, is refused rather than silently produce a version
# apt would order unexpectedly (deb_version.sh).
# shellcheck source=deb_version.sh
source "$HERE/deb_version.sh"
version="$(deb_version "$version")"
if [[ ! -x "$bundle/buddy" ]]; then
  echo "error: no release bundle at $bundle (run: flutter build linux --release)" >&2
  exit 1
fi
for tool in dpkg-deb dpkg-shlibdeps patchelf; do
  command -v "$tool" >/dev/null || { echo "error: $tool not found (apt install dpkg-dev patchelf)" >&2; exit 1; }
done

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
pkg="$stage/pkg"
install -d "$pkg/DEBIAN" "$pkg/usr/lib/buddy" "$pkg/usr/bin" \
  "$pkg/usr/share/applications" "$pkg/usr/share/icons/hicolor/512x512/apps" \
  "$pkg/usr/share/doc/buddy"

"$HERE/prepare_bundle.sh" "$bundle" "$pkg/usr/lib/buddy"

ln -s ../lib/buddy/buddy "$pkg/usr/bin/buddy"
install -m 0644 "$ROOT/linux/runner/resources/$APP_ID.desktop" "$pkg/usr/share/applications/"
install -d "$pkg/usr/share/mime/packages"
install -m 0644 "$ROOT/linux/runner/resources/$APP_ID.xml" "$pkg/usr/share/mime/packages/"
install -m 0644 "$ROOT/linux/runner/resources/app_icon.png" \
  "$pkg/usr/share/icons/hicolor/512x512/apps/$APP_ID.png"
install -m 0644 "$HERE/debian/copyright" "$pkg/usr/share/doc/buddy/copyright"
install -m 0644 "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$pkg/usr/share/doc/buddy/"

# Normalise modes: the bundle is copied from a build tree whose umask varies.
find "$pkg/usr" -type d -exec chmod 0755 {} +
find "$pkg/usr/lib/buddy" -type f -exec chmod 0644 {} +
chmod 0755 "$pkg/usr/lib/buddy/buddy"
find "$pkg/usr/lib/buddy/lib" -type f -name '*.so*' -exec chmod 0755 {} +

# ---- Dependencies ----------------------------------------------------------
# Computed from what the binaries actually link, so a new plugin that links a
# new system library cannot ship without its package.
mapfile -t elves < <(
  find "$pkg/usr/lib/buddy" -type f \( -name buddy -o -name '*.so*' \) \
    | sort
)
# dpkg-shlibdeps reads ./debian/control for the package it is computing; it
# never ends up in the .deb, which is built from $pkg alone.
install -d "$stage/debian"
printf 'Source: buddy\n\nPackage: buddy\nArchitecture: amd64\n' > "$stage/debian/control"
shlibdeps_log="$stage/shlibdeps.log"
if ! depends="$(
  cd "$stage" &&
  dpkg-shlibdeps -O --ignore-missing-info -lpkg/usr/lib/buddy/lib \
    "${elves[@]/#$stage\//}" 2>"$shlibdeps_log" |
  sed -n 's/^shlibs:Depends=//p'
)"; then
  cat "$shlibdeps_log" >&2
  exit 1
fi
[[ -n "$depends" ]] || { echo "error: dpkg-shlibdeps found no dependencies" >&2; exit 1; }
bash "$HERE/check_glibc.sh" --depends "$depends"
# Runtime-only needs that no ELF links (they are dlopen()ed), so the scan
# cannot see them. Found by installing into a clean container and launching:
#   libegl1, libgles2, libgl1  the Flutter engine opens libEGL.so.1,
#                              libGLESv2.so.2 and libGL.so.1 to render; without
#                              them the app aborts at start
#   gstreamer1.0-plugins-base  audioplayers' playbin, audio conversion and
#                              resampling
#   gstreamer1.0-plugins-good  every sound Buddy plays: wavparse (WAV: on-device
#                              voices, Call's turns, cloud read-aloud),
#                              mpg123audiodec (MP3), autoaudiosink and
#                              pulsesink; without it nothing plays
#   ca-certificates            TLS to every provider
#   hicolor-icon-theme         owner of the icon directory used above
depends="$depends, libegl1, libgles2, libgl1, gstreamer1.0-plugins-base, gstreamer1.0-plugins-good, ca-certificates, hicolor-icon-theme"

installed_kb="$(du -sk "$pkg/usr" | cut -f1)"
sed -e "s|@VERSION@|$version|" \
    -e "s|@DEPENDS@|$depends|" \
    -e "s|@INSTALLED_SIZE@|$installed_kb|" \
    "$HERE/debian/control.in" > "$pkg/DEBIAN/control"

# Refresh the icon and desktop caches so the launcher shows Buddy straight away.
for script in postinst postrm; do
  install -m 0755 "$HERE/debian/$script" "$pkg/DEBIAN/$script"
done

install -d "$out"
deb="$out/buddy_${version}_amd64.deb"
dpkg-deb --root-owner-group -Zxz --build "$pkg" "$deb" >/dev/null
echo "$deb"
