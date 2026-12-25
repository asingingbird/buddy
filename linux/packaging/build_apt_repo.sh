#!/usr/bin/env bash
# Builds a signed, flat apt repository from one or more buddy .deb files.
#
#   linux/packaging/build_apt_repo.sh <out-dir> <deb>...
#
# Signing: exports of the repository key are read from the environment, so the
# private key never touches the repo or the command line.
#   APT_SIGNING_KEY         ASCII-armoured private key (gpg --armor --export-secret-keys)
#   APT_SIGNING_PASSPHRASE  its passphrase (may be empty for an unprotected key)
#
# Output layout (upload the whole directory as-is):
#   <out-dir>/buddy_<version>_amd64.deb
#   <out-dir>/Packages, Packages.gz
#   <out-dir>/Release, Release.gpg, InRelease
#   <out-dir>/buddy-archive-keyring.gpg   binary public key, for signed-by=
#   <out-dir>/buddy.sources               deb822 source file users install
#
# A FLAT repository (no dists/ tree) because Buddy ships one architecture and
# one suite; users point apt at the directory with `Suites: ./`.
#
# The public URL the repository will be served from goes into buddy.sources:
#   APT_REPO_URL  e.g. https://asingingbird.github.io/buddy/apt
set -euo pipefail

out="${1:?usage: build_apt_repo.sh <out-dir> <deb>...}"
shift
(( $# > 0 )) || { echo "error: no .deb given" >&2; exit 1; }
: "${APT_SIGNING_KEY:?APT_SIGNING_KEY is not set}"
: "${APT_REPO_URL:?APT_REPO_URL is not set}"
for tool in apt-ftparchive gpg; do
  command -v "$tool" >/dev/null || { echo "error: $tool not found" >&2; exit 1; }
done

install -d "$out"
for deb in "$@"; do
  cp "$deb" "$out/"
done

# A throwaway keyring: signing must never read or write the runner's (or a
# developer's) own ~/.gnupg.
GNUPGHOME="$(mktemp -d)"
export GNUPGHOME
trap 'gpgconf --kill all >/dev/null 2>&1 || true; rm -rf "$GNUPGHOME"' EXIT
chmod 700 "$GNUPGHOME"
printf '%s\n' "$APT_SIGNING_KEY" | gpg --batch --quiet --import
fingerprint="$(gpg --batch --with-colons --list-secret-keys | awk -F: '/^fpr:/ {print $10; exit}')"
[[ -n "$fingerprint" ]] || { echo "error: APT_SIGNING_KEY holds no secret key" >&2; exit 1; }

gpg_sign=(gpg --batch --yes --pinentry-mode loopback
  --passphrase-fd 3 --local-user "$fingerprint")

(
  cd "$out"
  apt-ftparchive packages . > Packages
  gzip -9 -n -k -f Packages
  apt-ftparchive \
    -o APT::FTPArchive::Release::Origin="Buddy" \
    -o APT::FTPArchive::Release::Label="Buddy" \
    -o APT::FTPArchive::Release::Suite="stable" \
    -o APT::FTPArchive::Release::Architectures="amd64" \
    -o APT::FTPArchive::Release::Description="Buddy apt repository" \
    release . > Release
  "${gpg_sign[@]}" --armor --detach-sign --output Release.gpg Release 3<<<"${APT_SIGNING_PASSPHRASE:-}"
  "${gpg_sign[@]}" --clearsign --output InRelease Release 3<<<"${APT_SIGNING_PASSPHRASE:-}"
)

gpg --batch --export "$fingerprint" > "$out/buddy-archive-keyring.gpg"

cat > "$out/buddy.sources" <<EOF
Types: deb
URIs: $APT_REPO_URL
Suites: ./
Signed-By: /usr/share/keyrings/buddy-archive-keyring.gpg
EOF

# Fail here rather than on a user's machine: verify the published signatures
# against the published public key alone.
verify_home="$(mktemp -d)"
gpg --homedir "$verify_home" --batch --quiet --import "$out/buddy-archive-keyring.gpg"
gpg --homedir "$verify_home" --batch --quiet --verify "$out/InRelease" 2>/dev/null
gpg --homedir "$verify_home" --batch --quiet --verify "$out/Release.gpg" "$out/Release" 2>/dev/null
rm -rf "$verify_home"

echo "apt repository ready in $out (key $fingerprint)"
