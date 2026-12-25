#!/usr/bin/env bash
# Builds Buddy's Flatpak from a `flutter build linux --release` bundle.
#
#   linux/packaging/build_flatpak.sh <version> [out-dir]
#
#   version     the release's version, normally pubspec's build-name (e.g.
#               1.4.0), which names the bundle
#   out-dir     defaults to build/linux/flatpak
#
# Produces, in out-dir:
#   repo/                            an OSTree repository (flatpak-builder output)
#   io.github.asingingbird.buddy-<version>.flatpak single-file bundle users can install directly
#
# The bundle is named for its version, so a user's browser saves each new
# one under its own name rather than beside an older io.github.asingingbird.buddy.flatpak
# as "io.github.asingingbird.buddy (1).flatpak", and the install command Buddy shows for a
# new version names exactly that file (lib/services/update/update_action.dart;
# owner, 2026-11-27, SET-51.10 A).
#
# Needs flatpak, flatpak-builder and patchelf, with the GNOME 50 runtime and SDK
# available from Flathub (installed on demand with --install-deps-from=flathub).
set -euo pipefail

readonly APP_ID="io.github.asingingbird.buddy"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
readonly HERE ROOT
version="${1:?usage: build_flatpak.sh <version> [out-dir]}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || {
  echo "error: version '$version' is not <major>.<minor>.<patch>[-pre-release]" >&2
  exit 2
}
out="${2:-$ROOT/build/linux/flatpak}"
bundle="$out/$APP_ID-$version.flatpak"

for tool in flatpak flatpak-builder; do
  command -v "$tool" >/dev/null || { echo "error: $tool not found" >&2; exit 1; }
done

# The manifest packages build/linux/flatpak-bundle, the same prepared copy of
# the release bundle the .deb ships.
"$HERE/prepare_bundle.sh" "$ROOT/build/linux/x64/release/bundle" "$ROOT/build/linux/flatpak-bundle"

flatpak remote-add --user --if-not-exists flathub \
  https://dl.flathub.org/repo/flathub.flatpakrepo

install -d "$out"
flatpak-builder --user --force-clean --disable-rofiles-fuse \
  --install-deps-from=flathub \
  --state-dir="$out/.flatpak-builder" \
  --repo="$out/repo" \
  "$out/build-dir" \
  "$HERE/flatpak/$APP_ID.yml"

flatpak build-bundle \
  --runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo \
  "$out/repo" "$bundle" "$APP_ID"

echo "$bundle"
