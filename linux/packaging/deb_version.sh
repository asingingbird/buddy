#!/usr/bin/env bash
# The Debian version of a release's build-name (pubspec's version without its
# build number, or a tag without its "v").
#
#   linux/packaging/deb_version.sh <build-name>     prints the Debian version
#   source linux/packaging/deb_version.sh           defines deb_version
#
#   1.4.0        -> 1.4.0
#   1.0.0-rc.1   -> 1.0.0~rc.1
#
# A SemVer pre-release's "-" becomes Debian's "~", which apt orders before the
# release itself (1.0.0~rc.1 < 1.0.0), so a pre-release tag can rehearse the
# release (docs/RELEASE.md §4.1; owner, 2026-11-30, PLAT-44.6 A). Kept as "-",
# Debian would read "rc.1" as the package revision and order 1.0.0-rc.1 after
# 1.0.0. A version already in Debian's form (1.0.0~rc.1) is kept as it is.
#
# Anything else is refused rather than turned into a version apt would order
# unexpectedly: build metadata ("+5"), which a build-name never carries, and a
# "-" inside the pre-release (1.0.0-rc-1), which Debian would again read as a
# revision.

deb_version() {
  local version="${1:-}"
  if [[ "$version" =~ ^([0-9]+\.[0-9]+\.[0-9]+)-([0-9A-Za-z]+(\.[0-9A-Za-z]+)*)$ ]]; then
    printf '%s~%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
  elif [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([~.][0-9A-Za-z.]+)?$ ]]; then
    printf '%s\n' "$version"
  else
    echo "error: '$version' is not a plain x.y.z version or an x.y.z-pre.release one" >&2
    return 1
  fi
}

# Run, not sourced: print the Debian version of the argument.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  deb_version "${1:?usage: deb_version.sh <build-name>}"
fi
