# Buddy — Release Runbook

> Scope: how to cut, sign, distribute and roll back a Buddy release on every
> supported platform. Every command here is meant to be copy-pasted. Where a
> value is an account-level secret or a policy decision, this document names the
> **environment variable** the step reads and stops there; it never invents a
> credential, a team ID, or a public URL.

**Supported targets** (all six built by `.github/workflows/release.yml`; the
macOS app ships from §5.3's own Xcode archive, and the Windows package is
packed from §5.4's own Microsoft Store build):

| Target | Artifact | Distribution channel |
| --- | --- | --- |
| Android (store) | `.aab` App Bundle | Google Play |
| Android (direct) | per-ABI `.apk` | Direct download from the public release (§8), which Check for updates links |
| iOS | `.ipa` | App Store Connect / TestFlight |
| macOS | Developer ID `.app` (§5.3) → notarized `.dmg` (§6.1) | Direct download from the public release (§8), which Check for updates links |
| Windows | `.msix` packed from §5.4's `msstore` build | Microsoft Store, which signs it (the only Windows package for now, §5.4) |
| Linux | `build/linux/x64/release/bundle` → `.deb`, `.flatpak` | apt repository (§6.2), Flatpak (§6.3) |

---

## 1. Release at a glance

```text
  bump version ──► tag v<x.y.z> ──► CI builds all 6 ──► Apple + Store MSIX
       │                                                            │
       │                                                     internal testing
       │                                                            │
       └────────────── rollback (§9) ◄──── promote to production ◄──┘
```

Three properties hold at every step:

1. **`pubspec.yaml` supplies the release version.** Additional literals live in
   `lib/core/app_build_info.dart` and the Flatpak AppStream metainfo; keep them
   aligned when bumping (`make bump` updates all three, and the metadata gate
   checks `app_build_info.dart` and the metainfo's newest `<release>`). The release workflow passes
   `--build-name` / `--build-number` to every build, and a manual run may
   override the build number with an integer input; the CI workflow passes
   neither.
2. **Tagged Android builds are signed in CI.** Apple signing and
   notarization remain separate credentialed steps, and the Windows package
   is packed from its own Microsoft Store build, which the Store signs
   (§5-§6).
3. **The tag is immutable.** A broken build gets a new patch version, never a
   moved tag. Stores keep the build number they've already seen (§9).

---

## 2. Version and tag policy

`version:` in `pubspec.yaml` is `<build-name>+<build-number>`:

- **build-name** — the semver users see (`1.4.0`). Matches the git tag minus `v`.
- **build-number** — a monotonically increasing integer. **Never** reuse or
  decrease it: Play and App Store Connect both permanently reject a build number
  they have already accepted, even for a deleted build.

Complete the HTTPS setup (§3.1), bump both, then tag:

```bash
# 1. Check local metadata and the §3.1 HTTPS checks, then bump all version metadata.
make bump TO=minor          # or TO=patch, TO=major, TO=1.4.0

# 2. Refresh the bundled Public Suffix List and review its diff (§3).
make psl

# 3. Recheck hosting immediately before committing/tagging; no bypass.
make release-gate
# 4. Commit and tag only after the gate succeeds.
TZ=UTC git commit -am "[release] Buddy 1.4.0 (42)"
TZ=UTC git tag -a v1.4.0 -m "Buddy 1.4.0"
git push origin main --follow-tags
```

Commit, tag and merge with `TZ=UTC` in front, as here and in §9.3: a commit
or annotated tag otherwise records your time zone, and the pre-push check
refuses one that isn't in UTC (owner, 2026-11-26).

A release that ships a platform for the first time also marks it Available
on the website's install pages, in the commit you tag (§8): the site is
built from the tag. If that platform comes from a store, release its held
listing first, once the store has approved it, and publish the release
only once the listing's page shows (§8).

`make bump` (or `dart run tool/run.dart bump minor`) first checks local metadata
and the §3.1 HTTPS checks; a failed gate leaves version files unchanged.
It then adds 1 to the build number and updates About and Flatpak AppStream
metadata. It doesn't commit or tag.

Pushing the tag triggers `.github/workflows/release.yml`, which re-checks the
version and the §3.1 HTTPS checks before building. It rechecks them immediately
before creating/uploading a draft release. Manual dispatch uses the same gate.

**Version bump rules**

| Change | Bump |
| --- | --- |
| Breaking change to sync/backup format, or a data migration | major |
| New user-visible feature | minor |
| Fix only, no schema or API change | patch |
| Rebuild of an already-tagged version (e.g. a signing retry) | build-number only |

---

## 3. Preflight

Run these locally before tagging. Push/PR CI enforces formatting, release
metadata, analysis, tests and builds.

Push/PR: format check → local release-metadata checks → Analyze, with Test beside it (four jobs that split the files) → builds, which wait for both.
Release: release metadata check (placeholders, version alignment, Flatpak metainfo, Public Suffix List age) before version/tag/publish.

```bash
flutter pub get --enforce-lockfile
# CI's analyze job and release's verify job: locked pub get, format check,
# generation, §2.5 secret-boundary gate, local release metadata, analyze,
# then packages/dart_onnx's locked pub get, analyze and tests
dart run tool/verify.dart

make psl            # refresh the bundled Public Suffix List for this release
make release-gate   # placeholder + version + Public Suffix List age
make test
```

Checklist before you tag:

- [ ] `make release-gate` passes (metadata, version, and Public Suffix List age).
- [ ] `make psl` (or `dart run tool/run.dart psl`) refreshed
      `assets/security/public_suffix_list.dat` from
      <https://publicsuffix.org/list/public_suffix_list.dat>, unmodified, and
      its diff is reviewed and committed (owner, 2026-11-18, REG-272.psl A).
      The Workshop's MCP server card reads Official only when the list, with
      Buddy's own lists for platforms it lacks (`mcp_server_proposal.dart`),
      names neither the server's nor its page's domain a registry's or a
      platform's. The release-metadata gate fails while the bundled list is
      cut short, or more than 14 days older than the release `make bump`
      dated in the Flatpak metainfo (the first release too: see "Before the
      first tag").
- [ ] `pubspec.yaml` build-number is greater than the last shipped build number
      on **every** store you publish to.
- [ ] `CHANGELOG` / release notes drafted for the store listings.
- [ ] If this release marks a store platform Available for the first time
      (§8), hold its approved build in that store when you submit it; once
      each such store has approved it, release the held listings first,
      and publish the release only once each one's page shows.
- [ ] Bundled model + asset licences unchanged, or `THIRD_PARTY_NOTICES.md`,
      `assets/licenses/` and `lib/core/bundled_licenses.dart` updated.
- [ ] `TERMS.md` and `PRIVACY.md` have their "Last updated" dates set to the
      release date; both and `LICENSE` (Apache-2.0) still match what the app
      does, and the privacy policy is published at the compiled-in
      `PRIVACY_POLICY_URL` default (§5.1).
- [ ] A release-mode build runs on at least one physical device per mobile OS.
- [ ] If `ios/Podfile` or `macos/Podfile` changed, `ios/Podfile.lock` /
      `macos/Podfile.lock` were regenerated (`pod install`) and committed —
      both are tracked (not gitignored) so CI resolves the exact pod versions
      a reviewed PR built against, mirroring `pubspec.lock`.
- [ ] After a Flutter upgrade, Android's Gradle
      (`android/gradle/wrapper/gradle-wrapper.properties`), Android Gradle
      Plugin and Kotlin plugin (`android/settings.gradle.kts`) are at least
      that Flutter's minimums, which its Gradle plugin enforces on every
      Android build (`DependencyVersionChecker.kt` under
      `packages/flutter_tools/gradle/` in the SDK;
      `test/android_build_versions_test.dart` fails below them). A build that
      warns "support … will soon be dropped" names the next minimums. A newer
      Android Gradle Plugin may need a newer Gradle: build the APK to confirm.
- [ ] For a new Flutter plugin or dependency update, inspect its SDK floor,
      native dependencies, direct **and transitive** licences and Apple privacy
      manifest before shipping. A native binary that ships no manifest of its
      own (sherpa-onnx's iOS framework and macOS library, ONNX Runtime) is
      covered by the app's: list its imports (`llvm-nm -u`) against Apple's
      Required Reason APIs and declare any new category, with its reason, in
      both `PrivacyInfo.xcprivacy` files (`test/tool/privacy_manifest_test.dart`
      lists them). Check locked MPL/GPL/LGPL components for source
      availability notices in `THIRD_PARTY_NOTICES.md` and the licence screen.
      For native libraries (sherpa-onnx, ONNX Runtime from sherpa-onnx, from
      dart_onnx's hook and from iOS's `onnxruntime-c` pod in
      `ios/Podfile.lock`), compare the upstream notice files at the new versions
      (ONNX Runtime's `ThirdPartyNotices.txt` and `cmake/deps.txt`, sherpa-onnx's
      `cmake/*.cmake` pins) with `assets/licenses/onnxruntime-*.txt` and
      `sherpa-onnx-NOTICE.txt`; `test/bundled_licenses_test.dart` fails when the
      locked versions change without them.
      For the Android app's Java and Kotlin libraries, run Gradle's
      `:app:dependencies --configuration releaseRuntimeClasspath` and bring
      `assets/licenses/android-libraries-NOTICE.txt` and the Android libraries
      table in `THIRD_PARTY_NOTICES.md` to its versions;
      `test/bundled_licenses_test.dart` fails when a plugin asks for a library
      or a version the notice lacks.
      `desktop_drop` 0.8.4 is vendored (Apache-2.0, collected automatically)
      with the Windows long-path fix and Buddy's other changes in
      `packages/desktop_drop/NOTICE`; its unmodified `dbus` 0.7.15 dependency
      (MPL-2.0) has an exact-release source notice on the licence screen.
      0.9.x carries the same Windows fix, but needs cross_file 0.4, which
      file_selector, image_picker and share_plus don't accept yet. Buddy
      enables its existing GTK/AppKit/Windows drag APIs and web, with no new
      system-library install step and no Android drag listener. Its macOS
      privacy manifest adds no collected data or required-reason APIs; retain
      the app privacy gates.
      macOS keeps App Sandbox and `files.user-selected.read-write`: drops hold
      security-scoped bookmarks only while importing. No wider file entitlement
      is needed. Android and iOS/iPadOS retain their pickers: the vendored copy
      drops upstream's Android implementation, which accepted every drag and
      released content-URI permissions before Dart received the drop, and
      upstream has no iOS one. Keep it out when re-vendoring;
      `test/ready_drop_currency_test.dart` fails if a phone platform returns.
      The plugin's Swift package processes `PrivacyInfo.xcprivacy` as a resource.
      On an Apple host, resolve native dependencies through `flutter build macos`
      (`pod install` for a CocoaPods runner), then run the privacy-bundle gate;
      Linux alone cannot validate an Apple app bundle. `super_drag_and_drop`
      also supports iPadOS, but adds a Rust/prebuilt-native-binary pipeline and
      Android NDK requirement, so it is not the lightweight dependency selected
      for this change.

### 3.1 Flathub verification and first tag

Buddy's app ID is `io.github.asingingbird.buddy`, which Flathub verifies
directly through the `asingingbird/buddy` GitHub repository (no custom-domain
DNS setup or `FLATHUB_VERIFICATION_TOKEN` variable is required). Every release
keeps the strict Flatpak manifest lint and AppStream validation.

Before the first tag:

1. Date the first release: `make bump TO=1.0.0`. The Flatpak metainfo already
   lists 1.0.0 with a date written by hand, so while the build number is 1
   (nothing shipped) the bump dates that entry today instead of adding one;
   the version stays 1.0.0 (1). The Public Suffix List gate measures against
   that date, and Flathub shows it as 1.0.0's release date.
2. Then `make psl`, `make release-gate`, commit and tag, as in §2.

`dart run tool/check_release_metadata.dart` and `--release` validate
placeholders, version alignment, Flatpak metainfo `<releases>`, and bundled
Public Suffix List freshness.
See [Flathub's official verification format](https://docs.flathub.org/docs/for-app-authors/verification).


---

## 4. Building the candidate

### 4.1 In CI (the normal path)

Pushing a `v*` tag runs the full matrix. Manual dispatch rehearses Apple,
Windows, and Linux without requiring the Android upload key; signed Android
artifacts are produced only for tags.

Before the first release, or one that changes the release workflow,
rehearse with a pre-release tag: bump to `X.Y.Z-rc.N` with a new build
number, tag `vX.Y.Z-rc.N` and let the workflow run every step a real tag
runs (the signed Android builds, the apt signing, the draft release).
Publish its draft as a pre-release, which the Docs workflow keeps off the
website, check the artifacts, then bump to `X.Y.Z` and tag the real
version. The `.deb` turns `-rc.N` into `~rc.N` (`1.0.0~rc.1`), which apt
orders before `1.0.0` (owner, 2026-11-30, PLAT-44.6 A;
`linux/packaging/deb_version.sh`).

```bash
gh workflow run release.yml --ref main
gh run watch
gh run download --dir ./artifacts   # once it's green
```

The run produces one artifact per target, named
`<artifact>-<build-name>` (e.g. `buddy-android-aab-1.4.0`).

Every build also names where it is distributed, with
`--dart-define=DIST_CHANNEL=<channel>` (`lib/core/dist_channel.dart`).
Settings → About's **Check for updates** reads it, and asks only the source
the build was installed from, only when the user taps the row (owner,
2026-11-26): the App Store builds ask Apple's public lookup
(`https://itunes.apple.com/lookup?bundleId=io.github.asingingbird.Buddy`), with the
country of the device's App Store storefront (`&country=jp`) so it sees the
version each store offers, wherever Buddy is sold (owner, 2026-11-27,
SET-51.14 C; without a storefront, no country, which Apple answers for its
US store); the downloads
(the `.apk`, `.dmg`, a Windows installer once there is one, `.flatpak` and
the `.deb` from the apt repository) ask Buddy's website, `https://asingingbird.github.io/buddy/latest.json`,
which the Docs workflow writes when it publishes a release (§6.2); the
Google Play, Microsoft Store and Flathub builds ask nothing, as their store
updates them, and the row opens the store's page. A build without a channel
(a developer's) has no Check for updates row. The release workflow sets it
per build:

| Build | `DIST_CHANNEL` | Check for updates |
| --- | --- | --- |
| `flutter build appbundle` | `play` | asks nothing; opens Google Play (`market://details?id=io.github.asingingbird.buddy`, else its web page) |
| `flutter build apk` | `apk` | the website's `latest.json`; a newer version first asks which of the release's APKs to download (`arm64-v8a`, `armeabi-v7a`, `x86_64`, from `downloads.apk`), the one best for the device marked (the first of Android's `Build.SUPPORTED_ABIS` the release has, else the ABI the running build was compiled for; owner, 2026-11-27, CH-10), and opens the one chosen; with none listed, the release page |
| `flutter build ios`, and §5.2's `flutter build ipa` | `appstore` | Apple's lookup; a newer version opens its App Store page (`macappstore` is the same for a Mac App Store build, once one exists) |
| `flutter build macos`, and §5.3's archive | `dmg` | the website's `latest.json`; a newer version opens its `dmg` download |
| `flutter build windows` | `windows` | the website's `latest.json`; a newer version opens its `windows` download. That is a direct installer's channel, and there is none yet (§5.4): until one is added this build is a compilation check, and nothing ships it. The Microsoft Store MSIX is §5.4's own build, `msstore` with `MS_STORE_PRODUCT_ID`: it asks nothing and opens its Store page (`ms-windows-store://pdp/?productid=<id>`, else `https://apps.microsoft.com/detail/<id>`); without the id it has no row |
| `flutter build linux` | `deb` | the website's `latest.json`. Run from the `.deb`: the software center or `sudo apt update && sudo apt install --only-upgrade buddy`, which upgrades Buddy alone (owner, 2026-11-30, SET-57.14 A, note). Run in a Flatpak sandbox (`FLATPAK_ID` or `/.flatpak-info`), it is the `.flatpak` bundle (`flatpak`): a newer version opens its `flatpak` download, to install as before |

Flathub's build is its own channel, `flathub`, only from its define: the
Flathub submission's manifest builds with `--dart-define=DIST_CHANNEL=flathub`
(§6.3). It asks nothing and opens Buddy in the software center
(`appstream://io.github.asingingbird.buddy`), else its Flathub page. A Flatpak run of the
release's own Linux binary is always the bundle, never Flathub's.

Until a release is published, the website has no `latest.json` (404). A
debug or profile build reads that as up to date; a release build shows
"Couldn't check for updates" with HTTP 404, as it would if the file went
missing later (owner, 2026-11-30, PLAT-44.17 B).

`buddy-linux-x64-*`, `buddy-macos-*` and `buddy-ios-unsigned-*` contain `.tar` files
to preserve executable modes and framework symlinks. Extract the Linux tar into
a directory before running its executable; it is not a loose bundle or `.tar.gz`.
For example, after the all-artifacts download above (set `V` to the build name):

```bash
V=1.4.0
mkdir -p ./artifacts/linux
tar -xf "./artifacts/buddy-linux-x64-$V/linux.tar" -C ./artifacts/linux
```

The unsigned Apple CI artifacts are compilation checks. For distribution,
archive the exact release source in Xcode and export with the matching profile
as described in §5.2/§5.3. Do not manually re-sign an unsigned CI app for release.

### 4.2 Locally (reproducing a CI failure)

Pass the same version so a local artifact is comparable to CI's. The three
public values (`SUPPORT_EMAIL`, `PRIVACY_POLICY_URL` and `HELP_URL`, §5.1's
table) are compiled-in defaults in `lib/core/support_config.dart`, so no
build passes them: CI and a local build carry the same ones. A fork passes
its own with `--dart-define=NAME=value`, which overrides the default; an
explicit empty define (`--dart-define=HELP_URL=`) hides that row. Each
build also gets its §4.1 `DIST_CHANNEL`, without which it has no Check for
updates row.

```bash
V=1.4.0; B=42
# An array, so bash and zsh (the Mac's default shell) pass each flag on its own.
OBF=(--obfuscate --split-debug-info=build/symbols)

flutter build appbundle --release "${OBF[@]}" --dart-define=DIST_CHANNEL=play     --build-name=$V --build-number=$B
flutter build apk       --release "${OBF[@]}" --dart-define=DIST_CHANNEL=apk      --split-per-abi --build-name=$V --build-number=$B
flutter build ios       --release "${OBF[@]}" --dart-define=DIST_CHANNEL=appstore --no-codesign   --build-name=$V --build-number=$B
flutter build macos     --release "${OBF[@]}" --dart-define=DIST_CHANNEL=dmg      --build-name=$V --build-number=$B
flutter build windows   --release "${OBF[@]}" --dart-define=DIST_CHANNEL=windows  --build-name=$V --build-number=$B
flutter build linux     --release "${OBF[@]}" --dart-define=DIST_CHANNEL=deb      --build-name=$V --build-number=$B
```

Every release build is obfuscated and carries the three values and its channel. `--split-debug-info` writes the Dart symbols
to `build/symbols`; keep them privately for each release, because they are the
only way to read an obfuscated stack trace (`flutter symbolize -i <trace>
-d build/symbols/<file>.symbols`). CI uploads them as a workflow artifact
(`buddy-symbols-<target>-<version>`), never to the public release. Publish
builds made by CI where supported. Credentialed Apple source archives are the
explicit exception (§5.2/§5.3); audit their native libraries for local paths.
The Microsoft Store package is the other: §5.4 builds and packs it on a
Windows PC from the release tag. Build these three from a clone of the release
tag in a folder outside your home folder (for example `/tmp/buddy-release` on
the Mac, `C:\b\buddy` on the Windows PC): an obfuscated build still names the
folder it was built in (the generated plugin registrant's file URI in the Dart
snapshot). Before uploading them, look for a home folder in each package;
each command prints nothing when there is none:

```bash
# On the Mac: the iOS archive and the Developer ID export ($APP, §5.3)
grep -rlaE "/Users/[^/]+/" \
  build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app "$APP"

# On the Windows PC (Git Bash): the Microsoft Store package's layout
grep -rlaE "[A-Za-z]:[/\\]Users[/\\]" build/windows/msix/layout
```

Desktop and mobile builds must run on their own host OS: macOS/iOS need macOS,
Windows needs Windows, Linux needs Linux.

---

## 5. Signing

Tagged Android artifacts are signed in CI. Apple signing and notarization,
and the Windows Store package (§5.4), happen afterward. This document
contains no credentials, team IDs, or signing identities.

### 5.1 Android

The Gradle release build fails closed unless an upload key is configured.
Tagged workflow runs decode the key and provide these secrets:

| Variable | Meaning |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | base64 of the upload keystore (`.jks`) |
| `ANDROID_KEYSTORE_PASSWORD` | keystore password |
| `ANDROID_KEY_ALIAS` | upload key alias |
| `ANDROID_KEY_PASSWORD` | upload key password |

The three public values are compiled-in defaults of
`lib/core/support_config.dart`, not Actions variables (owner, 2026-11-30:
"do A"). `--dart-define=NAME=value` overrides one, as a fork does, and an
explicit empty define hides its row; no workflow step passes them. A test
pins the defaults to this table:

| Define | Compiled-in default |
| --- | --- |
| `SUPPORT_EMAIL` | `` |
| `PRIVACY_POLICY_URL` | `https://asingingbird.github.io/buddy/legal/privacy-policy/` |
| `HELP_URL` | `https://asingingbird.github.io/buddy/` |

Verify a signed bundle before upload:

```bash
# Confirms the bundle is signed and shows the signer certificate.
jarsigner -verify -verbose:summary build/app/outputs/bundle/release/app-release.aab

# Confirm versionCode/versionName match the tag.
bundletool dump manifest --bundle=build/app/outputs/bundle/release/app-release.aab \
  | grep -E 'versionCode|versionName'
```

Play App Signing re-signs the bundle with the app signing key; your upload key
only authenticates the upload. So a Play install and a website APK carry
different signatures, and Android won't install one over the other. A user
who moves between them makes a backup in Settings → Backup & restore,
uninstalls Buddy, installs it from the other source and restores the backup.

Google keeps the app signing key it generates, and the website APKs stay
signed with the upload key (owner, 2026-11-30, PLAT-44.5 B). The Android
install guide (`website/content/*/install/android.md`) says so:

- en: "Buddy from Google Play and the APK from this website are signed with
  different keys, so one can't be installed over the other. To switch, make
  a backup in Settings → Backup & restore, uninstall Buddy, install it from
  the other place and restore the backup."
- zh: "Google Play 版 Buddy 与本网站的 APK 使用不同的签名密钥，不能互相覆盖安装。要切换，请先在“设置 → 备份与恢复”中备份，卸载 Buddy，从另一处安装后再恢复备份。"

### 5.2 iOS

The shipped iOS IPA is built and signed on the owner's Mac. This is the explicit
exception to the CI-only build rule: CI checks compilation but does not sign iOS.
Use the exact release tag, committed lockfiles, and the same Flutter version as
CI, cloned outside your home folder (§4.2); record that tag and keep the
generated symbols with the release.

`flutter build ios --release --no-codesign` in CI produces an unsigned
`build/ios/iphoneos/Runner.app`. Signing and `.ipa` export need an Apple
Developer account and a distribution provisioning profile. The
`flutter build ipa` below rebuilds the exact tagged source; it does not consume
or manually re-sign the unsigned CI artifact. Use a distribution provisioning
profile and retain the exported IPA and symbols.

| Variable | Meaning |
| --- | --- |
| `APPLE_TEAM_ID` | Apple Developer team identifier; no command reads it: `ios/ExportOptions.plist` carries it |
| `APPLE_API_KEY_ID` | App Store Connect API key ID |
| `APPLE_API_ISSUER_ID` | App Store Connect API issuer ID |
| `APPLE_API_PRIVATE_KEY` | contents of the `.p8` API key; no command reads it: they read the key's `.p8` file |
| `IOS_DIST_CERT_BASE64` | base64 of the distribution certificate (`.p12`); no command reads it: the identity is already in the keychain |
| `IOS_DIST_CERT_PASSWORD` | password for that `.p12`; no command reads it |
| `IOS_PROVISIONING_PROFILE_BASE64` | base64 of the distribution profile; no command reads it |

Archive and export (run on macOS, signing identity already in the keychain,
the public values compiled in as in §4.2):

```bash
flutter build ipa --release --obfuscate --split-debug-info=build/symbols \
  --dart-define=DIST_CHANNEL=appstore \
  --build-name=$V --build-number=$B \
  --export-options-plist=ios/ExportOptions.plist
```

`ios/ExportOptions.plist` carries the team ID and export method. It is **not**
in this repo: it holds account-specific values and is provisioned alongside the
certificates. Output lands in `build/ios/ipa/*.ipa`.

**Export compliance:** before the first upload, the owner answers App Store
Connect's encryption questions once (Buddy encrypts backups with AES-GCM,
beyond HTTPS) and `ITSAppUsesNonExemptEncryption` is set in
`ios/Runner/Info.plist` (and `macos/Runner/Info.plist` for a Mac App Store
build) to match, so later uploads don't stop at Missing Compliance. Whether an
exemption applies is the owner's legal answer, not a builder's: the key is
`false` only if the owner confirms an exemption applies; if not, Apple's
process may ask for documents first. Until the owner has answered, neither
Info.plist has the key, and each uploaded build waits as Missing Compliance
until the questions are answered in App Store Connect.

Upload:

```bash
xcrun altool --upload-app --type ios --file build/ios/ipa/Buddy.ipa \
  --apiKey "$APPLE_API_KEY_ID" --apiIssuer "$APPLE_API_ISSUER_ID"
```

### 5.3 macOS

The app already declares a hardened set of entitlements
(`macos/Runner/Release.entitlements`: App Sandbox, network client, audio input,
user-selected files, keychain access group). Distribution outside the
Mac App Store additionally requires Developer ID signing **and** notarization.
Current macOS builds are arm64-only; Intel Macs are unsupported. The unsigned
CI app is a compilation check, not a distribution input. Archive the release
tag, cloned outside your home folder (§4.2), in Xcode and export the signed
Developer ID app to a directory you choose.

| Variable | Meaning |
| --- | --- |
| `APPLE_TEAM_ID` | Apple Developer team identifier; no command reads it: the identity is chosen in Xcode |
| `MACOS_SIGN_IDENTITY` | Developer ID Application identity name |
| `APPLE_API_KEY_ID` / `APPLE_API_ISSUER_ID` / `APPLE_API_PRIVATE_KEY` | notarytool credentials; the commands read the private key from its file, `AuthKey.p8`, not from `APPLE_API_PRIVATE_KEY` |

Xcode's archive runs Flutter's build phase with the Dart defines, obfuscation
and symbol folder that the last `flutter` command wrote to
`macos/Flutter/ephemeral/Flutter-Generated.xcconfig`, so build the tag with
them right before archiving (the public values are compiled in, §4.2). Run
no `flutter pub get` or other build in between: either can write the file
again without them.

```bash
# Writes the defines and obfuscation into Flutter-Generated.xcconfig.
flutter build macos --release --obfuscate --split-debug-info=build/symbols \
  --dart-define=DIST_CHANNEL=dmg \
  --build-name=$V --build-number=$B

# Set APP after Xcode export, to the exported Developer ID app (not build/Products).

# Do not sign using the source entitlements: they contain Xcode variables.
open macos/Runner.xcworkspace
```

In Xcode, select the Runner target, configure the Developer ID Application
identity and a matching Developer ID provisioning profile, then Product >
Archive > Distribute App > Developer ID. Enable Hardened Runtime for Release (`ENABLE_HARDENED_RUNTIME = YES`). Xcode expands
`$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)`, embeds the matching profile,
and signs frameworks and nested executables inside-out. Do not use `codesign
--deep` to sign the app. The unsigned CI artifact is a compilation check, not
a substitute for this credentialed archive.

Set `APP` to the actual export destination before any verification or notarization:

```bash
APP="/absolute/path/to/developer-id-export/Buddy.app"
```


Before notarization, inspect the exported app with `codesign -d --entitlements
:- "$APP"` and confirm there are no literal `$(` variables and the keychain group
matches the embedded profile. Inspect `codesign -dv --verbose=4 "$APP"` and confirm
the flags include `runtime`; do not infer it from export success. Run `codesign --verify --deep --strict
--verbose=2 "$APP"`. Launch the signed export, save an API key, quit and reopen,
and verify the key still works. **Needs first signed-build verification on Mac.**

### 5.4 Windows

Windows ships only as a Microsoft Store package (MSIX), for now (owner,
2026-11-27, PLAT-33.1 B). The Store signs the package it distributes and
updates Buddy itself, so no code-signing certificate or hardware token is
involved. The website offers no Windows download until a direct installer
is added: that installer is the `windows` channel (§4.1), and until then the
release workflow's `windows` build is a compilation check that nothing ships.

The MSIX is packed from its own build, the Store channel `msstore` with
`MS_STORE_PRODUCT_ID`, and is never packaged from the `windows` build (the CI
artifact or §4.2's local build): a Store install of that build would ask the
website for updates and offer the website's download, and Buddy asks only
the source it was installed from (owner, 2026-11-26). Like the Apple
archives, it is built on the owner's computer, here a Windows PC, from the
exact release tag cloned outside your home folder (§4.2), in Git Bash, with
`V` and `B` set and the five Microsoft Store values of §10 set (the three
public values are compiled in, §4.2):

```bash
flutter build windows --release --obfuscate --split-debug-info=build/symbols --dart-define=DIST_CHANNEL=msstore --dart-define=MS_STORE_PRODUCT_ID=$MS_STORE_PRODUCT_ID --build-name=$V --build-number=$B

# Lays the package out in build/windows/msix/layout and packs it into
# build/windows/msix/Buddy-$V.msix with the Windows SDK's makeappx.
dart run tool/release/pack_msix.dart --version=$V
```

`tool/release/pack_msix.dart` packs no other build: it reads the Dart defines
the last `flutter build windows` wrote
(`windows/flutter/ephemeral/generated_config.cmake`) and stops unless that
build is `msstore` with a product id, none of the three public values defined
empty (an empty define hides that row), obfuscation and the version `$V`, and
it packs only the folder that build makes
(`build/windows/x64/runner/Release`). Run it only after that build succeeds:
Flutter writes the config before it builds, so a failed build leaves the new
config beside the previous build's folder. It copies the build, the Visual C++
runtime a Flutter Windows build needs beside its `.exe` (`msvcp140.dll`,
`vcruntime140.dll` and `vcruntime140_1.dll`, from `C:\Windows\System32` unless
`--vc-runtime` names another folder), the logos and
`windows/packaging/msix/AppxManifest.xml`, with Partner Center's identity, the
Store name and the version `$V.0` filled in. It needs the Windows 10/11 SDK's
`makeappx`, found on `PATH` or in the SDK's folder (`--makeappx` names
another).

The Store name, the package's `DisplayName`, must be an app name reserved
for Buddy in Partner Center, or Partner Center refuses the package ("The
name found in the package is not one of your reserved app names"). Reserve
it before the first upload and set `MS_STORE_DISPLAY_NAME` to it exactly;
the name in Start stays "Buddy".

Upload `Buddy-$V.msix` to the submission in Partner Center (§7, §8)
unsigned: the Store signs it. Each package's version must be higher than
the last one the Store published, which a new release's `V` always is (§2);
the fourth part stays 0, as the Store requires. Run the Windows App
Certification Kit on the package before uploading it.

Partner Center asks why the package declares runFullTrust, a restricted
capability: on the submission's Submission options page, explain that Buddy
is a desktop app (Win32, built with Flutter) packaged as MSIX, and
runFullTrust lets it run as a full-trust desktop app; it declares no other
restricted capability.

An MSIX runs no install script, and registry writes from inside a package
are virtualized, so the package declares its file types in its manifest
instead of running `windows/register_file_types.ps1`: `.bbk` (a Buddy backup)
and `.bs` (a Buddy share file: an agent, a skill or an MCP server), each
opened in Buddy with its path, and `.md`, `.markdown`, `.txt` and `.json`,
where Buddy joins Open with; a packaged app can't make itself a type's
default app. Windows adds and removes them with the package.

Before the first upload, check the package on Windows: with Developer Mode
on, register the layout (in PowerShell, `Add-AppxPackage -Register
build\windows\msix\layout\AppxManifest.xml`), then check that opening a
`.bbk` and a `.bs` in Explorer opens Buddy's matching importer, that Open
with lists Buddy for `.md`, `.markdown`, `.txt` and `.json` without changing
their default app, that dictation can use the microphone, and that Settings →
About's Check for updates opens Buddy's Store page. Check where Buddy's data
lands too: Windows keeps a packaged app's new files under `%APPDATA%` in the
package's own folder, which uninstalling removes, so the install page's data
locations (`website/content/*/install/other.md`, `%APPDATA%\asingingbird\Buddy`)
may need the Store's. The start-up recovery screen already shows and opens
that folder, `%LOCALAPPDATA%\Packages\<package family>\LocalCache\Roaming\asingingbird\Buddy`,
when it exists (owner, 2026-11-30, PLAT-44.2 A): check that its Open data
folder shows `buddy.ba` in Explorer.

**Planned: a native ARM64 Windows package (owner, 2026-12-01,
WINDOWS-ARM64 A).** The package is x64 only, and `flutter build windows`
builds only for the PC it runs on. After the move to the public
repository, and not before, as GitHub's `windows-11-arm` runner is free
only on public repositories ("Use of the standard GitHub-hosted runners is
free and unlimited on public repositories", [GitHub-hosted runners
reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners);
a private repository pays for it by the minute):

1. `release.yml` gains a `windows-11-arm` job (4 CPUs, 16 GB there) that
   builds the Store channel for ARM64 and packs it.
2. `pack_msix.dart` takes the architecture: for ARM64 it packs
   `build/windows/arm64/runner/Release` with
   `ProcessorArchitecture="arm64"` and the ARM64 Visual C++ runtime beside
   `buddy.exe`; its test (`test/tool/msix_package_test.dart`, which pins
   x64) and this section, §7 and §8 follow.
3. Each release uploads the ARM64 `.msix` beside the x64 one, and the
   Store "will automatically provide each customer with the package that
   works best for their device" ([Upload MSIX app
   packages](https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/msix/upload-app-packages)),
   or one `.msixbundle` with both (one more `makeappx` step).
4. The Windows guide's Requirements name ARM PCs, in English and Chinese.
5. A check of the ARM64 package on a Windows 11 ARM PC: dictation, voices,
   OCR, the database, file types, paste and drop.

Windows 10 ARM PCs, which can't run the x64 package, could install it too.
Until then nothing of it is built: `release.yml`, `pack_msix.dart` and the
manifest stay x64, and the Windows guide keeps "x64" while the check of
the x64 package on a Windows 11 ARM PC (INSTALL-GAPS.4 C, a device check),
which still comes first, decides what it
says about ARM PCs. Not verified yet: CI's Flutter setup step
(`subosito/flutter-action`) on the `windows-11-arm` runner, and Flutter
3.50.1's Windows ARM64 engine (no download tried).

A direct installer, when one is added, is built as `windows` and needs its
own signing: a code-signing key now stays on a hardware token or a cloud
signing service, so it can't be an exported `.pfx` file. It must invoke
`windows/register_file_types.ps1` with its installed executable path
(per-user HKCU registration, no administrator access) to register `.bbk`
(ProgID `io.github.asingingbird.buddy.backup`) and `.bs` (a Buddy share file: an agent, a
skill or an MCP server, ProgID `io.github.asingingbird.buddy.share`). It also lists Buddy
in Open with for `.md`, `.markdown`, `.txt` and `.json` (the share ProgID)
through their `OpenWithProgids`, never as their default app. Registration
updates only Buddy's association/open command values and its
`OpenWithProgids` entries, and preserves existing extension metadata,
defaults and other apps' entries. Run
`tool/platform/check_windows_file_types.ps1` to test this under a disposable
registry root; it never modifies the real extension keys.

The runner waits for the first instance's HWND before forwarding WM_COPYDATA
and retains paths until Dart drains its inbox. From a Visual Studio Developer
PowerShell, `tool/platform/check_windows_incoming_files.ps1` checks the native
inbox and delayed-window/failed-startup cases without launching Buddy.
`tool/platform/check_linux_forwarded_paths.sh` covers sender-relative Linux
paths and queued early opens using two isolated GApplications.
Verify on Windows that opening each type in Explorer focuses Buddy and opens
the matching importer, including several opens during first-instance startup.
Native forwarding is best effort and the Windows mutex is session-scoped. The
authoritative boundary is the nonblocking exclusive `instance.lock` in the
private application-support directory, acquired before SQLite or API-key storage
and held for the process lifetime, including provider reloads and data wipes.
Across sessions, a launch that reaches Dart without ownership shows a localized
blocked screen with Quit and Try again; retry can proceed after the owner quits.
Delete all data must preserve the lock file and open handle. A hand check on a
release build covers it (CHK-2).

### 5.5 Linux

GApplication forwards activation and incoming files on a working session bus as
a best-effort desktop convenience. Missing or unreachable D-Bus falls back to
normal startup and the same application-support `instance.lock`; separate
sessions/buses must never create two data-owning processes for that directory.

Linux has no OS-level signing requirement, and nothing is signed by hand.
Linux ships as the `.deb` through Buddy's apt repository and as the
`.flatpak`, both attached to the tag's draft release by the release
workflow's `linux-publish` job. That job signs the apt repository with the
`APT_SIGNING_KEY` secret (`Release.gpg`, `InRelease`; §6.2) and attaches the
public key as `buddy-archive-keyring.gpg`, which apt checks every package
against. The `.flatpak` bundle is not signed; users install it from the
release page (§6.3).

---

## 6. Artifacts and packaging

Where each build lands, and what actually ships:

| Target | Build output | Shipped as |
| --- | --- | --- |
| Android (store) | `build/app/outputs/bundle/release/app-release.aab` | `.aab` uploaded to Play |
| Android (direct) | `build/app/outputs/flutter-apk/app-*-release.apk` | per-ABI `.apk` |
| iOS | `build/ios/ipa/*.ipa` | `.ipa` to App Store Connect |
| macOS | Developer ID app exported by Xcode Archive → Distribute App (not the unsigned `build/Products` app) | signed+notarized `.dmg` |
| Windows | `build/windows/msix/Buddy-<V>.msix`, packed by §5.4 from its `msstore` build (never from the `windows` build's `build/windows/x64/runner/Release/`) | `.msix` uploaded to Partner Center, unsigned; the Store signs it |
| Linux | `build/linux/x64/release/bundle/` | `.deb` in a signed apt repository (§6.2); `.flatpak` (§6.3) |

The Linux bundle doesn't embed the version in a binary, so it is stamped
externally by the package filenames.

### 6.1 macOS notarization

Notarization is required for any macOS build distributed outside the App Store.
Without it, Gatekeeper refuses to launch the app on another machine. Run it
**after** signing (§5.3) and package the notarized app.

```bash
# 1. Package the signed .app. Notarization takes an archive, not a bundle.
ditto -c -k --keepParent "$APP" Buddy.zip

# 2. Submit and block until Apple returns a verdict.
xcrun notarytool submit Buddy.zip \
  --key-id "$APPLE_API_KEY_ID" \
  --issuer "$APPLE_API_ISSUER_ID" \
  --key AuthKey.p8 \
  --wait

# 3. Staple the ticket so the app validates offline.
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

# 4. Build the .dmg from the stapled app, then sign and staple the .dmg too.
hdiutil create -volname Buddy -srcfolder "$APP" -ov -format UDZO Buddy-$V.dmg
codesign --force --sign "$MACOS_SIGN_IDENTITY" --timestamp Buddy-$V.dmg
xcrun notarytool submit Buddy-$V.dmg \
  --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER_ID" \
  --key AuthKey.p8 --wait
xcrun stapler staple Buddy-$V.dmg
```

If notarization is rejected, read the log before changing anything:

```bash
xcrun notarytool log <submission-id> \
  --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER_ID" --key AuthKey.p8
```

The usual causes are a missing hardened runtime (`--options runtime`), an
unsigned nested binary (the app bundles native libraries for ONNX and sherpa),
or a missing secure timestamp.

Final verification, ideally on a machine that has never seen the app:

```bash
spctl --assess --type execute --verbose=4 "$APP"   # expect: accepted
```

### 6.2 Linux apt repository

Users install Buddy with `apt` from a signed repository Buddy hosts itself.
**Supported: Ubuntu 24.04, Debian 13, Linux Mint 22 or newer** (glibc 2.39).
Older releases are refused by apt with a dependency error rather than getting
an app that cannot start; point them at the Flatpak instead.

The packaging lives in `linux/packaging/`:

| File | Role |
| --- | --- |
| `package.sh` | Builds every Linux package into `dist/linux/<version>/`; behind the `make` targets |
| `build_deb.sh` | Turns the release bundle into `buddy_<version>_amd64.deb` |
| `deb_version.sh` | The `.deb`'s version for a build-name: `1.4.0` as it is, a rehearsal's `1.0.0-rc.1` as `1.0.0~rc.1` (§4.1) |
| `build_apt_repo.sh` | Signs one or more `.deb`s into a flat apt repository |
| `debian/` | `control` template, `postinst`/`postrm`, `copyright` |

What `build_deb.sh` does to the bundle, and why:

- Installs it at `/usr/lib/buddy`, with `/usr/bin/buddy`, the `.desktop` entry
  and the icon at their system paths.
- Computes `Depends` with `dpkg-shlibdeps` from the binaries, plus the
  libraries Flutter loads at run time that no binary links (`libegl1`,
  `libgles2`, `libgl1`). Without those the app aborts on start. Likewise the
  GStreamer plugins every sound plays through (`gstreamer1.0-plugins-base`
  and `gstreamer1.0-plugins-good`); without them nothing plays.
- Resets every bundled library's `RUNPATH` to `$ORIGIN`. Flutter's plugin build
  bakes the build machine's absolute paths in, which resolve to nothing on a
  user's machine.
- Drops `libdartjni.so` (Android-only; it links `libjvm.so`).

It must run on **Ubuntu 24.04** with the bundle's runtime libraries installed,
which the release workflow's Linux leg does (it is pinned to `ubuntu-24.04`).

**Signing key.** One long-lived key signs the repository; users trust it once.
Create it offline and keep the private half out of the repo:

```bash
gpg --quick-gen-key "Buddy apt repository <you@example.com>" ed25519 sign 5y
gpg --armor --export-secret-keys <fingerprint>   # → APT_SIGNING_KEY secret
```

Store a backup of the private key somewhere other than GitHub. Losing it means
every user has to re-trust a new key by hand.

**Per release.** A `v*` tag builds the `.deb`, and the `linux-publish` job signs it
and attaches it to a **draft** GitHub Release, together with
`buddy-archive-keyring.gpg`, `buddy-apt-repo-<version>.tar.gz` (the whole signed
repository) and the Flatpak (§6.3). To publish, publish the draft release.
The Docs workflow (`.github/workflows/docs.yml`) runs on every published
release, writes `<site>/latest.json` for Check for updates (§4.1, §8:
`tool/release/latest_json.py`, from the public release's assets) and serves
that release's repository at `<site>/apt`, so set
`APT_REPO_URL` to `https://asingingbird.github.io/buddy/apt`. That URL is the
one the install page tells users to add; change both together. A release
without its `buddy-apt-repo-*` asset (one made by hand after `linux-publish`
failed) fails the Docs run before it publishes, because publishing replaces
the whole site and would take the live `/apt` away: attach the repository
and run the Docs workflow by hand with the tag.

The site is published from `asingingbird/buddy` to its `gh-pages` branch using
the workflow's `GITHUB_TOKEN` (`permissions: contents: write`), which GitHub
Pages serves. Only the built site is pushed to `gh-pages`, never source or
history.

The public site always matches the latest released version:

- A push to `main` or a pull request only builds the site, so a broken page or
  link fails early. Nothing is published.
- Publishing a stable release publishes the site, built from that release's
  tag, not from `main`.
- Publishing a pre-release leaves the site on the last stable release.
- To re-publish, for example after fixing a typo, run the Docs workflow by
  hand. It publishes the latest stable release of `asingingbird/buddy` (a
  release rolled back by §9.2 is a pre-release there), or the tag you enter.
  To get a documentation fix live without a new app release, tag the fix as a
  patch release.

Public downloads also live in `asingingbird/buddy`: upload the release assets
to the release there, because the install page links to
`github.com/asingingbird/buddy/releases/latest`. The `.deb` is not one of them:
users get it only from the apt repository, so every `.deb` updates through
apt, as Check for updates tells it to; a `.deb` downloaded from the release
page would add no apt source (owner, 2026-11-30, SET-57.14 A).

**Build locally.** One command builds every Linux package for the version in
`pubspec.yaml` into `dist/linux/<version>/` (gitignored):

```bash
APT_SIGNING_KEY_ID=<fingerprint> make linux-release
```

The bundle is built as §4.2 builds it: obfuscated (its Dart symbols in
`build/symbols/linux`), with `DIST_CHANNEL=deb` (the `.flatpak` reads as its
own at run time). `SUPPORT_EMAIL`, `PRIVACY_POLICY_URL` and `HELP_URL` are
compiled in (§4.2); one set in the environment overrides its default, as a
fork's build does, and the script says so for each one left unset.

| Target | Builds |
| --- | --- |
| `make linux-release` | the release bundle, `.deb`, `.flatpak`, signed apt repository and `SHA256SUMS` |
| `make deb` | the `.deb`, and the apt repository if a key is set |
| `make flatpak` | the `.flatpak` |
| `make apt-repo` | the `.deb` and the apt repository |

Each target first runs `make gen` (build_runner), as the run targets do, so a
fresh checkout or a pull never builds against missing or stale generated code.
Each step runs natively when its tools are installed, and otherwise inside an
Ubuntu 24.04 Docker container (the same release CI uses), so only Docker and
Flutter are required. The GNOME runtime for the Flatpak is cached in the
Docker volume `buddy-flatpak-cache` after the first build.

The signing key is read from your gpg keyring by fingerprint
(`APT_SIGNING_KEY_ID`), or from an exported key (`APT_SIGNING_KEY`), with
`APT_SIGNING_PASSPHRASE` for its passphrase. Without a key, the apt repository
is skipped. Rebuilding the `.deb` always rebuilds or removes the repository
beside it, since the repository lists the `.deb`'s checksum.

What users run (published on the install page):

```bash
sudo curl -fsSLo /usr/share/keyrings/buddy-archive-keyring.gpg <APT_REPO_URL>/buddy-archive-keyring.gpg
sudo curl -fsSLo /etc/apt/sources.list.d/buddy.sources <APT_REPO_URL>/buddy.sources
sudo apt update && sudo apt install buddy
```

apt then updates Buddy with the rest of the system. Check for updates and
the install page show the command that upgrades Buddy alone (owner,
2026-11-30, SET-57.14 A, note: "the update command should only upgrade
buddy"):

```bash
sudo apt update && sudo apt install --only-upgrade buddy
```

### 6.3 Linux Flatpak

The Flatpak covers every distribution the `.deb` cannot (Ubuntu 22.04, Debian
12, Fedora, Arch, openSUSE, …). It repackages the same release bundle on the
**GNOME 50 runtime**, which carries glibc 2.42 and every library the bundle
links, so nothing is rebuilt.

| File | Role |
| --- | --- |
| `linux/packaging/flatpak/io.github.asingingbird.buddy.yml` | Manifest: runtime, sandbox permissions, install layout |
| `linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml` | AppStream metadata (store listing, en + zh-CN) |
| `linux/packaging/build_flatpak.sh` | Builds the OSTree repo and the single-file `.flatpak` |

**Sandbox permissions**, each needed for a feature:

| Permission | Why |
| --- | --- |
| `--socket=wayland`, `--socket=fallback-x11`, `--share=ipc` | The window |
| `--device=dri` | GPU rendering, and Vulkan for on-device models |
| `--share=network` | Every provider is reached over the network |
| `--socket=pulseaudio` | Microphone and playback (voice input, calls, read-aloud) |

No filesystem access is granted: files reach the app only through the
file-chooser and file-transfer portals. There is no `--own-name` grant either: Flatpak already
lets an app own its own ID on the session bus for best-effort activation/file
forwarding, and Flathub's linter rejects the redundant grant. Data ownership is
enforced by `instance.lock` in the sandbox's private app-support directory, not
by D-Bus; launches sharing that directory cannot both open data, even across
session buses. Distinct data directories have independent ownership. API keys stay
readable inside the sandbox because the secure-key store derives its key from
`/etc/machine-id` and the uid, which Flatpak exposes unchanged.

**Per release.** The Linux leg validates the metainfo with
`appstreamcli validate --no-net` (the validator Flathub's lint runs), builds
`io.github.asingingbird.buddy-<version>.flatpak` and lints the manifest, and the
`linux-publish` job attaches the bundle to the same draft release. The bundle
is named for its version (`build_flatpak.sh <version>`), so a user who still
has an older bundle in their downloads saves the new one under its own name,
and the install command a `.flatpak` build's Check for updates shows names
exactly that file (owner, 2026-11-27, SET-51.10 A). Keep the name when
uploading it to the public release: `latest.json` links only
`io.github.asingingbird.buddy-<version>.flatpak` as the `.flatpak` download (§6.2). The
metainfo's `contact` URL is the user guide's Support page,
`https://asingingbird.github.io/buddy/support/`: AppStream rejects a `mailto:`
contact. Users install the bundle directly (Flathub must already be
configured, for the runtime):

```bash
flatpak install --user ./io.github.asingingbird.buddy-1.4.0.flatpak
```

**Flathub** is the channel for automatic updates, and needs a one-time
submission (a pull request to `flathub/flathub` with a manifest whose sources
point at public release artifacts instead of a local directory). The current
release publishes `.deb` and `.flatpak` packages, not a source tarball; preparing
the Flathub submission's public input is a separate release task.
Blockers before submitting:

- Buddy is licensed under the Apache License, Version 2.0 (`LICENSE`), which
  permits redistribution through Flathub and the apt repository in §6.2.
- Flathub requires screenshots in the metainfo.
- Flathub fetches its input from a public URL; publish the approved input and
  adapt the submission manifest to it. Do not assume a release tarball exists.
- The submission's build must pass `--dart-define=DIST_CHANNEL=flathub` (the
  three public values are compiled in, §4.2), so its Check for updates opens
  the software center rather than asking the website (§4.1). This manifest
  (`io.github.asingingbird.buddy.yml`) repackages the release's own Linux binary, built
  as `deb`, so it must not be the Flathub input as it is: that binary reads
  as the `.flatpak` bundle.
- Flathub verifies `io.github.asingingbird.buddy` via GitHub repository
  ownership (§3.1).
- Flathub's Generative AI policy: the submission manifest must be written
  by hand, with no AI-generated or AI-assisted content (disclosure doesn't
  exempt it); the submission pull request is opened by hand, not by an AI
  tool or agent; and the submission discloses the AI-generated code,
  documentation and packaging in Buddy, which reviewers weigh at their
  discretion and may reject.

Build and try it locally:

```bash
make flatpak
flatpak install --user dist/linux/<version>/io.github.asingingbird.buddy-<version>.flatpak
flatpak run io.github.asingingbird.buddy
```

### 6.4 User guide

The user guide in `website/` is hand-written Markdown, in English
(`website/content/en/`) and Chinese (`website/content/zh/`) with the same file
names in each. Update both when a release changes what users see: what a user
does and sees, in a user's words. Layout details (pixel sizes, gaps, insets,
centring, colour rules) belong in `DESIGN.md`, not the guides; limits a user
meets (window, file and picture sizes) stay in the guides (owner, 2026-11-27,
DOC-Z34 A; `test/r95_owner_docs_test.dart` checks the pixel sizes).

```bash
make docs-serve   # live preview at http://127.0.0.1:8000/buddy/
make docs         # strict build to build/website; fails on a broken link
```

Both install MkDocs into `build/docs-venv` on first use. The Docs workflow
builds the site on every change to `main`, and publishes it only from a
published stable release (see §6.2 for the full rules).

---

## 7. Internal testing

Ship to internal testers before production on every platform. Do not skip this
for a "small" fix: release-mode AOT builds behave differently from the debug
builds used during development.

| Platform | Channel | How |
| --- | --- | --- |
| Android | Play **Internal testing** | Upload the `.aab`; up to 100 testers, available within minutes |
| iOS | **TestFlight** internal | Upload the `.ipa`; internal testers need no Beta App Review |
| macOS | Direct `.dmg` | Send the notarized `.dmg` to testers |
| Windows | Microsoft Store **package flight** | Upload the `.msix` to a package flight in Partner Center for a group of known testers, who install it from the Store, signed as users get it |
| Linux | Draft GitHub release | Send the draft release's `.deb` and `.flatpak` (§6.2, §6.3), so testers run what users install: the prepared `.deb` bundle and the Flatpak sandbox |

**Android's first release on a new personal Play account.** Google requires a
personal developer account created after November 13, 2023 to run a
**closed test** before its first production release: at least 12 testers
opted in continuously for at least 14 days, then **Apply for production** on
the Play Console's Dashboard, a review that "usually takes seven days or
less" ([App testing requirements for new personal developer
accounts](https://support.google.com/googleplay/android-developer/answer/14151465)).
Play's Internal testing above is not a closed test. So for the first Android
release, start a closed testing track well before the tag, with an earlier
build if need be, and allow about three weeks before promote to production
can run (the Play Console account is still to be created). The
rule names personal accounts only, not an organization's.

Smoke test on every platform before promoting:

- [ ] Cold start reaches the main screen with no stored credentials.
- [ ] Add a provider key; it persists across a full restart (secure storage
      differs per platform: Apple Keychain, Android Keystore-backed storage,
      a machine/account-bound encrypted file on Linux, and a DPAPI-encrypted
      file on Windows).
- [ ] Send one chat message and receive a streamed reply.
- [ ] Voice input and TTS work (microphone permission prompt appears once).
- [ ] Image generation and on-device OCR run; downloaded models land in the
      per-user data directory, not inside the bundle.
- [ ] Backup export, then import into a fresh install, restores the data.
- [ ] iOS: run signed native storage tests and verify data/model folder backup
      exclusions on a real device, including upgrade with existing Keychain
      items and locked-device retry. Check disposable iCloud/Finder restores on
      the original and a different device: device-only keys must not migrate.
      This does not promise exclusion of every Keychain backup byte or erase
      historical OS backups. Transfer uses an encrypted `.bbk`; re-enter keys
      unless explicitly exported and imported. Recheck Android exclusions.
- [ ] Linux/Flatpak: data and cache use only the sandbox's or user's XDG
      `io.github.asingingbird.buddy` directories (`~/.local/share/io.github.asingingbird.buddy` and
      `~/.cache/io.github.asingingbird.buddy` by default outside Flatpak). Existing `buddy`
      directories must not be adopted, changed or cleaned; legacy recovery
      requires an explicit encrypted backup from a compatible older build.
- [ ] Locale switches correctly (en / zh) and CJK text renders without clipping.
- [ ] Upgrade path: install the **previous** release, then install this one over
      it; existing chats and settings survive.

Promote to production only after the internal build has been exercised for at
least one full day with no new crash reports.

---

## 8. Publishing

Use a **staged rollout** wherever the store supports one. A staged rollout is
the only cheap rollback on mobile (§9).

| Platform | Action | Staged? |
| --- | --- | --- |
| Android | Promote internal → production (the first release on a new personal account only once its closed test and production access are done, §7) | Yes, for updates — start at 10%, then 25/50/100; the first release reaches everyone and can't be halted |
| iOS | Submit for review, then release | Yes, for updates — phased release over 7 days; the first version reaches everyone |
| macOS | Publish the notarized `.dmg` | No — replace the download |
| Windows | Submit the `.msix` in Partner Center; after certification, publish it | Yes, for updates — a gradual package rollout; the first release reaches everyone |
| Linux | Publish the draft release in `asingingbird/buddy` (`.deb`, `.flatpak`, apt repository); the Docs workflow then serves `/apt` (§6.2). Attach download assets (`.apk`, `.dmg`, `.flatpak`), excluding the `.deb`, which users get only through apt (§6.2) | No — every apt client and every download gets it |

Google Play and the App Store stage only updates, so Buddy's first release
on each reaches everyone in the countries or regions it is offered in at
once: Play Console Help says "Rollout percentage options are unavailable
for a first release" and "If rolling out a first production release,
clicking Start rollout to production publishes your app to all Google Play
users in your selected countries or regions" ([Prepare and roll out a
release](https://support.google.com/googleplay/android-developer/answer/9859348)),
and "Staged rollouts can only be used for app updates, not when publishing
an app for the first time" ([Release app updates with staged
rollouts](https://support.google.com/googleplay/android-developer/answer/6346149));
Apple offers a phased release "When you release a version update of your
app" ([Release a version update in
phases](https://developer.apple.com/help/app-store-connect/update-your-app/release-a-version-update-in-phases/)).
Play's first release can't be halted either (§9.2). Before it, §7's closed
test is what tries the first Android build (owner, 2026-12-01,
SE3-PLAY-FIRST-ROLLOUT B).

Check for updates in the downloaded builds (§4.1) links each new version's
download from the website's `latest.json`, which the Docs workflow writes
from the assets of the matching public release in `asingingbird/buddy` (§6.2). So
for every version, not only the Linux packages, create that public release,
tagged `v<version>`, with its download assets (the `.apk`, `.dmg` and
`io.github.asingingbird.buddy-<version>.flatpak`; a Windows installer once one is added, §5.4; never
the `.deb`, which users get only through apt (§6.2), nor the Store's `.msix`),
before publishing the release here. While that release
can't be read (not made yet, or still a draft), the Docs workflow fails and
publishes no site, rather than point every download at a page that isn't there; if it comes later, run the Docs
workflow by hand with the tag afterwards. Keep the APKs' names as Flutter writes them
(`app-<abi>-release.apk`, one per ABI: `arm64-v8a`, `armeabi-v7a`,
`x86_64`; the release workflow checks all three are built): `latest.json`
lists them by the ABI their names carry, and an `.apk` build offers them to
choose from, the one best for the device marked (owner, 2026-11-27, CH-10).
Keep the bundle's name too, `io.github.asingingbird.buddy-<version>.flatpak`
(§6.3): it is the `.flatpak` download only under that name. An ABI, or another
channel, with no single asset (none uploaded, or two) links the release page
instead. The store builds never
read the file.

Until a platform's first release, its install guide
(`website/content/{en,zh}/install/`) opens with the same Coming soon note
(`!!! note "Coming soon"`, in Chinese `!!! note "即将推出"`), and its row
in the Platforms table (`install/other.md`) says Coming soon (即将推出).
The site is built from the release's tag (§6.2), so make this change in
the release commit, before tagging (§2), in both languages, for each
platform the release ships whose row still says Coming soon: set its row
to Available (已发布), keeping its guide's link, and replace its guide's
note with a link to where to get Buddy: its store listing, or the public
release page for a download. With the first platform released, also
replace the sentence over the table that says no platform is released
yet. `test/install_guides_test.dart` fails while a guide's note and its
row disagree, or while a guide marked Available names no link in its
note's place (owner, 2026-12-01, SITE-PLATFORMS A).

When a release marks a store platform Available for the first time, set
that store to hold the approved build (the App Store's "Manually release
this version", Google Play's managed publishing, Partner Center's "Don't
publish this submission until I select Publish now"). Once each such store
has approved it, release every held listing first (the App Store, Google
Play, the Microsoft Store), and publish the release, which puts up the
site and the downloads, once each one's page shows. One rule for all three
stores: the site never links a listing that isn't live. Cost: that one
release's site and downloads wait for the slowest store review, then for
the App Store's page, and a refused build holds the release until a fixed
one passes; later releases don't wait (owner, 2026-12-01,
BD2-SITE-PLATFORMS B and SE3-APPSTORE-DELAY C).

- The store platforms are iPhone and iPad (the App Store), Windows (the
  Microsoft Store) and Android (Google Play, beside its APK); Linux and
  macOS have no store: nothing holds them, and their downloads go up with
  the site when the release is published.
- Publishing the release means publishing the release in
  `asingingbird/buddy`, which carries the downloads and triggers the Docs
  workflow to publish the site.
- Release each held listing in its store: App Store Connect's **Release
  This Version**, Play Console's Publishing overview → **Publish
  changes**, Partner Center's **Publish now**. The wait is the App Store's:
  "After manually releasing your app version, it may take up to 24 hours
  for it to appear on the App Store" ([Select an App Store version release
  option](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/select-an-app-store-version-release-option/)).
  The other two are quick: Microsoft says "customers will be able to see
  the app's listing within 15 minutes", on average, depending on their
  location ([The app certification process for MSIX
  app](https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/msix/app-certification-process)),
  and Play publishes held changes "within a few minutes" (answer 9859654,
  below). So Google Play's and the Microsoft Store's pages go live minutes
  before the site, which links neither until then.
- Google Play offers managed publishing only for an app that is already
  available, not its first publication, and recommends a closed testing
  track first ([Control when app changes are reviewed and
  published](https://support.google.com/googleplay/android-developer/answer/9859654)):
  turn it on once §7's closed test has Buddy on Play. If Play still
  doesn't offer it, Buddy's first production release goes live on Play
  once approved, ahead of the site, which still links nothing that isn't
  live.

After publishing, move the "released" marker so the next release knows its
baseline:

```bash
git tag -f released v1.4.0 && git push -f origin released
```

---

## 9. Rollback

**You cannot un-ship a build.** Every rollback is either "stop the spread" or
"ship a higher version that fixes it". Never reuse or lower a build number.

### 9.1 Decide fast

| Symptom | Action |
| --- | --- |
| Crash on launch, or data loss | Halt rollout immediately, then hotfix |
| Broken feature, app still usable | Hold the rollout, hotfix on the normal cycle |
| Cosmetic only | Let it ride; fix in the next release |

### 9.2 Stop the spread (minutes)

- **Android** — Play Console → Release → **Halt rollout**. Testers already on the
  bad build keep it, but no new users receive it. Halt rollout can't stop a
  first release: "You cannot halt your first release on a track", as there is
  no earlier release to go back to ([Halting a fully rolled-out
  release](https://support.google.com/googleplay/android-developer/answer/16285429)),
  so a bad first release is fixed by a new version (§9.3). The `.apk` goes
  back with the other downloads (below).
- **iOS** — App Store Connect → **Pause Phased Release**, for up to 30 days in
  all. A pause holds back only automatic updates, as "apps and app updates in
  phased release can be manually downloaded from the App Store by anyone at
  any time". Pause Phased Release can't stop a first version: Apple offers a
  phased release "When you release a version update of your app" ([Release a
  version update in
  phases](https://developer.apple.com/help/app-store-connect/update-your-app/release-a-version-update-in-phases/)),
  so the first version reaches everyone at once (§8), and a bad one is fixed
  by a new version (§9.3). If the build is not yet live, **Remove from review**
  or **Reject this build**.
- **macOS** — the `.dmg` goes back with the other downloads (below). Leave the
  bad release's own `.dmg` as it is, so each version's link still downloads
  that version. Users who already installed keep the bad build until they
  update, so a hotfix is still required.
- **Windows** — Partner Center → the submission → **Halt rollout** while a
  gradual package rollout is still under way. The Store can't take back a
  package it published, so users who already have the bad build keep it until
  the hotfix's submission reaches them.
- **Linux** — the `.deb` (through `/apt`) and the `.flatpak` go back with the
  other downloads (below). Machines that already upgraded keep the bad build,
  so a hotfix is still required.
- **Downloads** (the `.apk`, `.dmg` and `.flatpak`, and the `.deb` through
  `/apt`), whichever platform
  the fault is on — run the Docs workflow by hand with the previous tag (§6.2),
  so the website's `latest.json` names the previous release again (§8) and
  `/apt` serves the previous build, and mark the bad **public** release in
  `asingingbird/buddy` as a pre-release, so the install page's "latest release"
  `.flatpak` is the previous one and a later Docs run with no tag (§6.2)
  publishes the previous release, not the bad one
  (`gh release edit <bad tag> --prerelease --repo asingingbird/buddy`). The
  Docs workflow refuses to publish a tag whose release is a pre-release. Check for updates offers only a version newer than the one
  running, so older builds are no longer offered the bad one, and the bad
  builds read up to date until the hotfix is published.

### 9.3 Hotfix forward (the real fix)

```bash
# Branch from the bad TAG, not from main, so unrelated work doesn't ship.
git checkout -b hotfix/1.4.1 v1.4.0

# Fix, then bump: new build-name, higher build-number. make bump writes all
# three places the version lives (it runs the §3.1 checks first):
make bump TO=1.4.1
#   pubspec.yaml: version: 1.4.1+43
#   lib/core/app_build_info.dart: appVersionName '1.4.1', appBuildNumber 43
#   linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml: a new first
#     <release version="1.4.1" date="…"/>, which Flathub and software centres read
# By hand, make the same three changes; the gate below fails if the metainfo is
# left behind.
# Refresh the bundled Public Suffix List too (§3); the gate below fails while
# it is more than 14 days older than this release.
make psl
dart run tool/check_release_metadata.dart --expect-version v1.4.1
TZ=UTC git commit -am "[release] Buddy 1.4.1 (43)"
TZ=UTC git tag -a v1.4.1 -m "Buddy 1.4.1 — hotfix for <issue>"
git push origin hotfix/1.4.1 --follow-tags
```

The release workflow rebuilds all six targets from the tag. Ship the hotfix at
100% rollout if the bug it fixes was severe enough to halt the previous one.

Finally, merge the hotfix back into `main` so the fix isn't lost:

```bash
git checkout main && TZ=UTC git merge --no-ff hotfix/1.4.1
```

### 9.4 Never do this

- **Retag.** Moving `v1.4.0` to a new commit makes the tag meaningless and CI's
  version gate will not catch it, because the tag still matches the pubspec.
- **Reuse a build number.** The store rejects the upload, mid-incident, when you
  can least afford the delay.
- **Hand-build a "quick fix" locally and upload it.** It skips every gate. Tag it
  and let CI build it, even under pressure.

---

## 10. Required environment variables

Complete list of what ownership, signing and publishing steps read, and of
five Apple values no step reads (`APPLE_TEAM_ID`, `APPLE_API_PRIVATE_KEY` and
the three `IOS_*`, kept for the keychain, `ios/ExportOptions.plist` and the
key's `.p8` file, as their rows say). Only `APT_REPO_URL` has a default, in
the local packaging step (`linux/packaging/package.sh`:
`https://asingingbird.github.io/buddy/apt`); the release workflow requires it set.
Account credentials are encrypted repository secrets; public values are
Actions variables. Ordinary push/PR CI uses none of them. Tagged Android
signing reads `ANDROID_*`, and linux-publish reads `APT_SIGNING_KEY`,
`APT_SIGNING_PASSPHRASE` and `APT_REPO_URL`. The five Microsoft Store values
are public too, but set only on the owner's Windows PC for §5.4; no workflow
reads them.

| Variable | Used by | Purpose |
| --- | --- | --- |
| `DIST_CHANNEL` (written in each build step, not a variable) | release build matrix, every platform, the local, Apple and Microsoft Store builds of §4.2, §5.2, §5.3 and §5.4, and the Flathub build (`flathub`, §6.3) (`--dart-define`) | where the build is distributed (§4.1); optional, the Check for updates row is hidden without it |
| `MS_STORE_PRODUCT_ID` (public) | §5.4's Microsoft Store build only (`--dart-define`, with `DIST_CHANNEL=msstore`), on the owner's Windows PC; no workflow reads it; required by §5.4's pack step | the Store's twelve-character product id, which its Check for updates row opens; the row is hidden without it |
| `MS_STORE_IDENTITY_NAME` (public) | §5.4's pack step (`tool/release/pack_msix.dart`) | the package's Identity Name that Partner Center reserved for Buddy (Product identity), which the manifest must carry |
| `MS_STORE_PUBLISHER` (public) | §5.4's pack step | the package's Publisher, `CN=…`, from Partner Center's Product identity |
| `MS_STORE_PUBLISHER_DISPLAY_NAME` (public) | §5.4's pack step | the Publisher display name from Partner Center's Product identity |
| `MS_STORE_DISPLAY_NAME` (public) | §5.4's pack step | the app name reserved for Buddy in Partner Center, exactly, which the package's `DisplayName` must be; the name in Start stays "Buddy" |
| `ANDROID_KEYSTORE_BASE64` | §5.1 | base64 upload keystore |
| `ANDROID_KEYSTORE_PASSWORD` | §5.1 | keystore password |
| `ANDROID_KEY_ALIAS` | §5.1 | upload key alias |
| `ANDROID_KEY_PASSWORD` | §5.1 | upload key password |
| `APPLE_TEAM_ID` | none: §5.2's `ios/ExportOptions.plist` carries it, and §5.3 chooses the identity in Xcode | Apple Developer team identifier |
| `APPLE_API_KEY_ID` | §5.2, §5.3, §6.1 | App Store Connect API key ID |
| `APPLE_API_ISSUER_ID` | §5.2, §5.3, §6.1 | App Store Connect API issuer ID |
| `APPLE_API_PRIVATE_KEY` | none: §5.2, §5.3 and §6.1 read the key from its `.p8` file (`AuthKey.p8`) | `.p8` API key contents |
| `IOS_DIST_CERT_BASE64` | none: §5.2 archives with the identity already in the keychain | base64 iOS distribution `.p12` |
| `IOS_DIST_CERT_PASSWORD` | none (§5.2) | password for that `.p12` |
| `IOS_PROVISIONING_PROFILE_BASE64` | none (§5.2) | base64 distribution profile |
| `MACOS_SIGN_IDENTITY` | §5.3, §6.1 | Developer ID Application identity |
| `APT_SIGNING_KEY` | §6.2 | ASCII-armoured private key that signs the apt repository |
| `APT_SIGNING_KEY_ID` | §6.2's local build only (`make linux-release`, `make apt-repo`) | fingerprint of a key in the builder's own gpg keyring, read when `APT_SIGNING_KEY` is unset |
| `APT_SIGNING_PASSPHRASE` | §6.2 | its passphrase (empty if the key has none) |
| `APT_REPO_URL` (variable) | §6.2 | public URL the apt repository is served from; the local packaging step defaults it to `https://asingingbird.github.io/buddy/apt` |

Two files referenced here are also account-specific and intentionally absent
from the repo: `ios/ExportOptions.plist` (§5.2) and the Android release signing
config (§5.1).

---

## 11. Supply-chain: third-party Actions and pod versions

Every third-party GitHub Action in `.github/workflows/*.yml` is pinned to a
full commit SHA, not a mutable tag (`@v4` can move to a different commit at
any time — a compromised or force-pushed tag would silently run different
code on the next build). Each pin carries a `# vX.Y.Z` comment naming the
release it currently resolves to, so `git blame`/review can see what changed.
Bump both together when upgrading:

```bash
# Find the commit an action's tag currently points at.
repo='<owner>/<repo>'
object=$(gh api "repos/$repo/git/ref/tags/v4")
while [ "$(jq -r .object.type <<< "$object")" = tag ]; do
  sha=$(jq -r .object.sha <<< "$object")
  object=$(gh api "repos/$repo/git/tags/$sha")
done
jq -r .object.sha <<< "$object"  # commit, including for annotated tags
```

The same reproducibility goal applies to CocoaPods: `ios/Podfile.lock` and
`macos/Podfile.lock` are committed (not gitignored) alongside `pubspec.lock`,
so `pod install` resolves the exact pod versions a reviewed PR built against
instead of whatever the pod trunk currently serves.

---

## 12. Related

- `.github/workflows/release.yml` — the release matrix described in §4.
- `.github/workflows/ci.yml` — the same gates, run per PR in release mode.
- `tool/check_release_metadata.dart` — the §3 metadata and version gate.
- `tool/check_secret_boundary.dart` — the §2.5 secret-boundary gate.
- `tool/verify_privacy_manifest.dart` — the built-bundle privacy-manifest gate (§4.1).
- `tool/release/pack_msix.dart` and `windows/packaging/msix/` — the Microsoft
  Store package's pack step and manifest (§5.4).
- `docs/ARCHITECTURE.md` — system design and the secret-boundary rules.
