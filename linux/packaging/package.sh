#!/usr/bin/env bash
# Builds every Linux release package for the version in pubspec.yaml and
# collects them in dist/linux/<version>/.
#
#   linux/packaging/package.sh [deb] [flatpak] [apt] [--no-build]
#
# With no package names, builds all three into a fresh folder. Otherwise it
# replaces only what was named, and keeps the rest. Steps:
#   1. flutter build linux --release        (skipped with --no-build), as
#      docs/RELEASE.md §4.2 builds it: obfuscated, DIST_CHANNEL=deb (a
#      Flatpak run reads as the .flatpak). SUPPORT_EMAIL,
#      PRIVACY_POLICY_URL and HELP_URL override the compiled-in published
#      values when set in the environment
#   2. deb      build_deb.sh
#   3. flatpak  build_flatpak.sh
#   4. apt      build_apt_repo.sh, signing the .deb into a repository.
#               Runs whenever the .deb does, since it lists the .deb's checksum.
#
# The .deb and Flatpak need tools a desktop rarely has (patchelf, the .deb's
# runtime libraries, flatpak-builder). Each step runs natively when its tools
# are installed, and otherwise inside an Ubuntu 24.04 container through Docker,
# the same release the CI runner uses.
#
# apt signing reads the key from, in order:
#   APT_SIGNING_KEY         ASCII-armoured private key
#   APT_SIGNING_KEY_ID      fingerprint of a key in your own gpg keyring
# and APT_SIGNING_PASSPHRASE for its passphrase. With neither key set, the apt
# step is skipped with a note. APT_REPO_URL defaults to the published URL.
set -euo pipefail

readonly APP_ID="io.github.asingingbird.buddy"
readonly UBUNTU_IMAGE="ubuntu:24.04"
readonly FLATPAK_CACHE_VOLUME="buddy-flatpak-cache"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
readonly HERE ROOT

# Libraries the .deb's dependency scan must find installed: everything the
# bundle links. Kept here so native and container runs install the same set.
readonly DEB_BUILD_PACKAGES="dpkg-dev patchelf libgtk-3-0t64 libsecret-1-0 \
libgstreamer1.0-0 libgstreamer-plugins-base1.0-0 libpulse0 libvulkan1 libgbm1 \
libepoxy0 libgomp1 libxcomposite1 libxdamage1 libxrandr2"

want_deb=0 want_flatpak=0 want_apt=0 build_bundle=1 building_all=0
for arg in "$@"; do
  case "$arg" in
    deb) want_deb=1 ;;
    flatpak) want_flatpak=1 ;;
    apt) want_apt=1 ;;
    --no-build) build_bundle=0 ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 0 ;;
    *) echo "error: unknown argument '$arg' (deb, flatpak, apt, --no-build)" >&2; exit 2 ;;
  esac
done
if (( want_deb + want_flatpak + want_apt == 0 )); then
  want_deb=1 want_flatpak=1 want_apt=1 building_all=1
fi
# The repository is built from the .deb, so asking for apt means building it.
(( want_apt )) && want_deb=1
# The reverse also holds: the repository lists the .deb's checksum, so a new
# .deb makes the old repository stale. Rebuild it alongside whenever a key is
# available, rather than leave a repository that apt would reject.
(( want_deb )) && want_apt=1

version="$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml" | head -1)"
build_name="${version%%+*}"
[[ -n "$build_name" ]] || { echo "error: no version in pubspec.yaml" >&2; exit 1; }
# The .deb's own version: a pre-release's "-" is Debian's "~" there
# (1.0.0-rc.1 -> buddy_1.0.0~rc.1_amd64.deb), as build_deb.sh names it.
# shellcheck source=deb_version.sh
source "$HERE/deb_version.sh"
deb_name="$(deb_version "$build_name")"
out="$ROOT/dist/linux/$build_name"
bundle="$ROOT/build/linux/x64/release/bundle"

step() { printf '\n==> %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

# Runs a shell snippet in a throwaway Ubuntu 24.04 container with the repo
# mounted at /src, then hands every file it wrote back to the invoking user.
in_container() {
  local extra_args=("${@:1:$#-1}") script="${!#}"
  have docker || { echo "error: this step needs Docker, or its tools installed natively" >&2; exit 1; }
  docker run --rm "${extra_args[@]}" -v "$ROOT:/src" -w /src "$UBUNTU_IMAGE" bash -euo pipefail -c "
    export DEBIAN_FRONTEND=noninteractive
    $script
    chown -R $(id -u):$(id -g) /src/build/linux 2>/dev/null || true
  "
}

echo "Buddy $version → $out"

if (( build_bundle )); then
  step "flutter build linux --release"
  # Without its channel the build has no Check for updates. The support values
  # are compiled in; one set in the environment overrides its default (a fork's).
  defines=(--dart-define=DIST_CHANNEL=deb)
  for name in SUPPORT_EMAIL PRIVACY_POLICY_URL HELP_URL; do
    if [[ -n "${!name:-}" ]]; then
      defines+=("--dart-define=$name=${!name}")
    else
      echo "note: $name is not set, so this build uses the published value (docs/RELEASE.md §4.2)" >&2
    fi
  done
  (cd "$ROOT" && flutter build linux --release --obfuscate \
    --split-debug-info=build/symbols/linux "${defines[@]}")
fi
[[ -x "$bundle/buddy" ]] || { echo "error: no release bundle at $bundle" >&2; exit 1; }

# A full build starts from an empty folder; building one package replaces only
# that package's files, so `make flatpak` after `make linux-release` keeps the
# .deb and apt repository beside it.
if (( building_all )); then
  rm -rf "$out"
fi
install -d "$out"

if (( want_deb )); then
  step "deb"
  rm -rf "$ROOT/build/linux/deb"
  if have patchelf && have dpkg-shlibdeps; then
    "$HERE/build_deb.sh" "$build_name"
  else
    echo "(patchelf or dpkg-dev missing: building in a $UBUNTU_IMAGE container)"
    in_container "
      apt-get update -qq >/dev/null
      apt-get install -y -qq $DEB_BUILD_PACKAGES >/dev/null
      linux/packaging/build_deb.sh '$build_name'
    "
  fi
  cp "$ROOT/build/linux/deb/buddy_${deb_name}_amd64.deb" "$out/"
fi

if (( want_flatpak )); then
  step "flatpak"
  rm -rf "$ROOT/build/linux/flatpak"
  if have flatpak && have flatpak-builder && have patchelf; then
    "$HERE/build_flatpak.sh" "$build_name"
  else
    echo "(flatpak-builder or patchelf missing: building in a $UBUNTU_IMAGE container;"
    echo " the GNOME runtime is cached in the Docker volume $FLATPAK_CACHE_VOLUME)"
    in_container --privileged -v "$FLATPAK_CACHE_VOLUME:/root/.local/share/flatpak" "
      apt-get update -qq >/dev/null
      apt-get install -y -qq flatpak flatpak-builder patchelf >/dev/null
      linux/packaging/build_flatpak.sh '$build_name'
    "
  fi
  # Named for its version, as the release uploads it.
  cp "$ROOT/build/linux/flatpak/$APP_ID-$build_name.flatpak" "$out/"
fi

if (( want_apt )); then
  step "apt repository"
  if [[ -z "${APT_SIGNING_KEY:-}" && -n "${APT_SIGNING_KEY_ID:-}" ]]; then
    APT_SIGNING_KEY="$(gpg --batch --armor --export-secret-keys "$APT_SIGNING_KEY_ID")"
    export APT_SIGNING_KEY
  fi
  if [[ -z "${APT_SIGNING_KEY:-}" ]]; then
    echo "skipped: set APT_SIGNING_KEY_ID (or APT_SIGNING_KEY) to sign the repository"
    if [[ -e "$out/apt" ]]; then
      echo "removed the previous apt repository: it no longer matches the new .deb"
      rm -rf "$out/apt" "$out/buddy-apt-repo-$build_name.tar.gz"
    fi
  else
    export APT_REPO_URL="${APT_REPO_URL:-https://asingingbird.github.io/buddy/apt}"
    rm -rf "$out/apt" "$out/buddy-apt-repo-$build_name.tar.gz"
    "$HERE/build_apt_repo.sh" "$out/apt" "$out/buddy_${deb_name}_amd64.deb"
    tar -czf "$out/buddy-apt-repo-$build_name.tar.gz" -C "$out/apt" .
  fi
fi

(
  cd "$out"
  mapfile -t files < <(find . -maxdepth 1 -type f ! -name SHA256SUMS -printf '%P\n' | sort)
  sha256sum "${files[@]}" > SHA256SUMS
)

step "done"
ls -lh "$out"
