#!/usr/bin/env bash
# Prepares a copy of the `flutter build linux --release` bundle for packaging.
#
#   linux/packaging/prepare_bundle.sh <bundle-dir> <out-dir>
#
# Copies the bundle to out-dir and makes it relocatable, so every package
# (.deb, Flatpak) ships the same prepared files:
#
#   - Resets each bundled library's RUNPATH to $ORIGIN. Flutter's plugin build
#     bakes the BUILD machine's absolute paths into it (…/linux/flutter/
#     ephemeral), which resolve to nothing on a user's machine and leak the
#     builder's home directory.
#   - Drops libdartjni.so, from `jni`, a transitive dependency used only on
#     Android. Nothing on Linux loads it, yet it links libjvm.so, which a
#     desktop does not have.
#   - Drops the bundle's share/: packages install the desktop entry and icon at
#     their system paths instead.
#
# Needs patchelf.
set -euo pipefail

bundle="${1:?usage: prepare_bundle.sh <bundle-dir> <out-dir>}"
out="${2:?usage: prepare_bundle.sh <bundle-dir> <out-dir>}"

[[ -x "$bundle/buddy" ]] || { echo "error: no release bundle at $bundle" >&2; exit 1; }
command -v patchelf >/dev/null || { echo "error: patchelf not found (apt install patchelf)" >&2; exit 1; }

rm -rf "$out"
install -d "$out"
cp -a "$bundle/." "$out/"
rm -rf "$out/share"
rm -f "$out/lib/libdartjni.so"

# shellcheck disable=SC2016  # $ORIGIN is for the dynamic loader, not the shell
readonly LOADER_ORIGIN='$ORIGIN'
while IFS= read -r so; do
  patchelf --print-rpath "$so" 2>/dev/null | grep -q '/' || continue
  patchelf --set-rpath "$LOADER_ORIGIN" "$so"
  if [[ "$(patchelf --print-rpath "$so")" != "$LOADER_ORIGIN" ]]; then
    echo "error: could not reset the RUNPATH of $so" >&2
    exit 1
  fi
done < <(find "$out/lib" -type f -name '*.so*')
