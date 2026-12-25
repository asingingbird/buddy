# Buddy

Buddy is a Flutter assistant for Chat, Draw, Translate, Call and everyday tools.
Connect your own model providers and credentials. Speech and OCR also offer
downloadable on-device models; Chat uses a configured provider endpoint.

## Develop

Use Flutter 3.50.1 or later; CI pins **3.50.1**. Install the native toolchain
for the target platform (for Android, JDK 17 or later; `android/` names the
Gradle, Android Gradle Plugin and Kotlin versions, which must be at least the
minimums of the Flutter in use), then from the repository root:

```sh
flutter pub get --enforce-lockfile
dart run build_runner build --delete-conflicting-outputs
flutter gen-l10n
```

Generated Drift and localization files are gitignored: generate them before
building or testing a fresh checkout. Use `make help` for supported workflows;
`tool/run.dart` is the shared command runner. For a direct development build,
use the appropriate `flutter build <target>` on that target's host OS.

### Running a checkout on Linux

`make linux` runs `make linux-desktop-entry` before launching Flutter. This
explicit step requires `desktop-file-utils` and installs or replaces
`$XDG_DATA_HOME/applications/io.github.asingingbird.buddy.desktop` (normally under
`~/.local/share`). Its executable and icon point to this checkout, so GNOME's
dock and app switcher recognize Buddy on both X11 and Wayland. The PNG is already
bundled; GNOME does not use the window pixbuf alone when no desktop entry matches.
No icon files are installed into your home icon theme.

Run `make linux-desktop-entry` again after moving the checkout. If you stop using
the checkout and want the packaged launcher instead, remove that user-level
desktop entry; `.deb` and Flatpak already install their own launcher and icon.

### Signing on your own Mac

Signing needs your Apple team, which the repository doesn't carry. Put it in
`apple-signing.xcconfig` at the repository root; git ignores that file, and
every iOS and macOS configuration reads it when it is there:

```
DEVELOPMENT_TEAM = <your team ID>
```

Without it, a build that signs (for an iPhone, or `make run-macos`) stops and
asks for a team. Builds that don't sign, such as `flutter build ios
--no-codesign` and the CI builds, don't need it.

## Tests

After generating code:

```sh
NO_PROXY=localhost,127.0.0.1,::1 no_proxy=localhost,127.0.0.1,::1 flutter test
```

Run one `flutter test` at a time in a checkout: each run rewrites the SQLite
library under `build/native_assets/` that every run in that checkout loads, so
a second run started alongside it (from another terminal or an IDE) can
replace the library under the first. Use another worktree for parallel runs.

CI analyzes and tests the local ONNX package. Release verification runs the same package check:

```sh
(cd packages/dart_onnx && dart pub get --enforce-lockfile && dart analyze && dart test --timeout 120s)
```

Both the app and package lockfiles must be tracked for a clean checkout. The
backup regression suite writes and restores a >128 MiB encrypted backup using
bounded buffers; allow temporary disk space for the source, export and staging.

Exclude localhost from HTTP(S) proxies: otherwise local test servers can hang.
Tests and analysis are not a substitute for microphone, signing and platform
device checks. See `docs/RELEASE.md` for release prerequisites and packaging.

## Documentation

- `website/content/en/` and `website/content/zh/`: bilingual user guide.
- `docs/`: architecture, design notes and release runbook.
- `DESIGN.md`: UI conventions; `debug_tools/README.md`: reusable diagnostics.
- `PRIVACY.md` and `THIRD_PARTY_NOTICES.md`: policy and component notices.

Historical plans are labeled with current clarifications; the implementation
and current user guide take precedence over unimplemented proposals.

## License

Licensed under the Apache License, Version 2.0. See `LICENSE` and `NOTICE`.
