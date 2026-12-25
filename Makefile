# Buddy — developer task runner.
# Usage: `make help` to list targets. Run targets launch the app on a platform,
# auto-starting the iOS Simulator / Android emulator when needed.
#
# Windows / no-make note: this Makefile needs GNU Make + Unix tools. On any OS
# without them (e.g. Windows), use the cross-platform Dart runner instead:
#   dart run tool/run.dart <task>   (analyze | test | gate | gen | l10n | run …)
#   dart run tool/run.dart help

.DEFAULT_GOAL := help

# On macOS, run every recipe through a shell that raises the open-file limit
# first: the default 256 is too few for pub's parallel package downloads
# ("Too many open files", errno 24). macOS's make 3.81 has no .SHELLFLAGS, so a
# wrapper shell is the portable way. Other systems keep their default shell.
ifeq ($(shell uname -s 2>/dev/null),Darwin)
SHELL := $(CURDIR)/tool/dev/make_shell_macos.sh
endif
.PHONY: help macos run-macos clean-apps ios android android-avd linux linux-desktop-entry windows run devices doctor \
        test analyze gate release-gate inspect-backup bump psl linux-release deb flatpak apt-repo docs docs-serve icons l10n gen clean reset upgrade upgrade-major outdated

# ---- Run targets ----------------------------------------------------------

macos: gen ## Run on macOS desktop
	flutter run -d macos

run-macos: gen ## Build + launch the single canonical macOS app bundle
	@# Real signing with your own Apple team, read from the untracked
	@# apple-signing.xcconfig (README, "Signing on your own Mac"). This uses
	@# the project's DebugProfile entitlements
	@# (App Sandbox ON + keychain-access-groups) so the Keychain /
	@# flutter_secure_storage works and app data stays in the container.
	@#
	@# Uses `flutter build macos` with the configured team and profile.
	@# Output is concise; a build failure aborts (never
	@# launch stale code) and a freshness guard double-checks the binary vs source.
	@echo "==> flutter build macos --debug"
	@# The log stays in this checkout's build folder: a fixed /tmp name is
	@# shared with every other checkout building at once, and another account
	@# can leave a link there that tee would write through.
	@mkdir -p build; LOG=build/macos_build.log; \
	flutter build macos --debug 2>&1 | sed '/^[[:space:]]*$$/d' | tee "$$LOG"; \
	if ! grep -q 'Built build/macos' "$$LOG"; then \
		echo "ERROR: build failed (see output above) — not launching (would be stale)"; exit 1; \
	fi
	@APP=build/macos/Build/Products/Debug/Buddy.app; \
	BIN="$$APP/Contents/MacOS/Buddy"; \
	if [ ! -f "$$BIN" ]; then echo "ERROR: build did not produce $$BIN"; exit 1; fi; \
	: 'Freshness guard: check the compiled DART payload, NOT Contents/MacOS/Buddy.'; \
	: 'That executable is the prebuilt Flutter engine host — it only relinks on'; \
	: 'native/plugin changes, so it stays frozen across pure-Dart edits and always'; \
	: 'looks stale. Dart compiles into the App.framework payload (kernel_blob.bin'; \
	: 'in debug, App in release), whose mtime tracks .dart edits.'; \
	: ''; \
	: 'Pick the NEWEST of the candidates, not the first that exists. The build'; \
	: 'directory is not cleaned between Flutter versions, so a kernel_blob.bin'; \
	: 'left by an older toolchain sits there forever while the current build'; \
	: 'writes Versions/A/App — and checking the stale one first made the guard'; \
	: 'reject every build, however fresh.'; \
	: 'ls -tL, not ls -t: App.framework/App is a SYMLINK to Versions/Current/App'; \
	: 'and ls sorts symlinks by the LINK mtime, which never changes. -L follows'; \
	: 'it to the real payload.'; \
	DART_PAYLOAD=$$(ls -tL \
		"$$APP/Contents/Frameworks/App.framework/Resources/flutter_assets/kernel_blob.bin" \
		"$$APP/Contents/Frameworks/App.framework/Versions/A/App" \
		2>/dev/null | head -1); \
	if [ -z "$$DART_PAYLOAD" ]; then echo "ERROR: build did not produce a Dart payload under App.framework"; exit 1; fi; \
	NEWEST_SRC=$$(find lib -type f -name '*.dart' -newer "$$DART_PAYLOAD" 2>/dev/null | head -1); \
	if [ -n "$$NEWEST_SRC" ]; then \
		echo "ERROR: compiled Dart payload is OLDER than $$NEWEST_SRC — build did not pick up edits; aborting to avoid stale code"; exit 1; \
	fi; \
	codesign --verify --deep "$$APP" >/dev/null 2>&1 && echo "signature: valid" || echo "signature: check skipped"; \
	pkill -x Buddy 2>/dev/null || true; \
	for i in 1 2 3 4 5 6 7 8 9 10; do \
		pgrep -x Buddy >/dev/null 2>&1 || break; \
		sleep 0.3; \
	done; \
	open "$$APP" && echo "Launched $$APP"

clean-apps: ## Remove stray Buddy.app copies + rebuild Launchpad/Spotlight index
	@rm -rf build/macos/Build/Products/Release/Buddy.app 2>/dev/null || true
	@rm -rf "$$HOME/Library/Developer/Xcode/DerivedData"/Runner-*/Build/Products/*/Buddy.app 2>/dev/null || true
	@rm -rf /Applications/Buddy.app 2>/dev/null || true
	@/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -kill -r -domain local -domain system -domain user >/dev/null 2>&1 || true
	@killall Dock Finder 2>/dev/null || true
	@echo "Cleaned stray app copies; only build/macos/.../Debug/Buddy.app remains."

linux: gen linux-desktop-entry ## Register the dev launcher and run on Linux desktop
	flutter run -d linux

linux-desktop-entry: ## Install this checkout's Buddy launcher for the current user
	@if command -v desktop-file-install >/dev/null; then \
		echo "==> Registering Buddy dev launcher in $${XDG_DATA_HOME:-$$HOME/.local/share}/applications"; \
		desktop-file-install \
			--dir="$${XDG_DATA_HOME:-$$HOME/.local/share}/applications" \
			--set-key=Exec --set-value='"$(CURDIR)/build/linux/x64/debug/bundle/buddy" %F' \
			--set-key=Icon --set-value='$(CURDIR)/linux/runner/resources/app_icon.png' \
			linux/runner/resources/io.github.asingingbird.buddy.desktop; \
	else \
		echo "Note: install desktop-file-utils so GNOME shows the Buddy icon for dev runs."; \
	fi

windows: gen ## Run on Windows desktop (Windows host only)
	flutter run -d windows

ios: gen ## Run on the iOS Simulator (boots it if needed)
	@open -a Simulator
	@printf 'Waiting for an iOS Simulator to boot'; \
	until xcrun simctl list devices booted | grep -q Booted; do printf '.'; sleep 1; done; \
	echo ' ready.'
	@UDID=$$(xcrun simctl list devices booted | grep -oE '[0-9A-F-]{36}' | head -1); \
	echo "Running on simulator $$UDID"; \
	flutter run -d "$$UDID"

android: gen ## Run on an Android emulator (launches the first AVD if none running)
	@if ! flutter devices 2>/dev/null | grep -qE '• android(-arm64)? •|android-arm'; then \
		EMU=$$(flutter emulators 2>/dev/null | awk -F'•' '$$4 ~ /android/ {gsub(/^[ \t]+|[ \t]+$$/,"",$$1); print $$1; exit}'); \
		if [ -z "$$EMU" ]; then \
			echo ""; \
			echo "No Android emulator (AVD) found. Create one first:"; \
			echo "  • Android Studio → More Actions → Virtual Device Manager → Create Device, or"; \
			echo "  • make android-avd   (creates a default Pixel AVD via the CLI)"; \
			exit 1; \
		fi; \
		echo "Launching Android emulator: $$EMU"; \
		flutter emulators --launch "$$EMU"; \
		printf 'Waiting for the emulator to come online'; \
		until flutter devices 2>/dev/null | grep -qE '• android'; do printf '.'; sleep 2; done; \
		echo ' ready.'; \
	fi
	@ID=$$(flutter devices 2>/dev/null | grep -oE 'emulator-[0-9]+' | head -1); \
	if [ -z "$$ID" ]; then ID=android; fi; \
	echo "Running on $$ID"; \
	flutter run -d "$$ID"

android-avd: ## Create a default Android emulator (Pixel, latest installed system image)
	@# The SDK from ANDROID_HOME, then ANDROID_SDK_ROOT, then the platform's
	@# default place; an image for the host's CPU, which the emulator can run,
	@# the newest API level installed (sorted by number: 9 before 10).
	@set -e; \
	SDK="$${ANDROID_HOME:-$${ANDROID_SDK_ROOT:-}}"; \
	if [ -z "$$SDK" ]; then \
		if [ "$$(uname -s)" = Darwin ]; then SDK="$$HOME/Library/Android/sdk"; else SDK="$$HOME/Android/Sdk"; fi; \
	fi; \
	BIN="$$SDK/cmdline-tools/latest/bin"; \
	for TOOL in sdkmanager avdmanager; do \
		if [ ! -x "$$BIN/$$TOOL" ]; then \
			echo "No $$TOOL in $$BIN: install the Android SDK command-line tools, or set ANDROID_HOME to the SDK." >&2; \
			exit 1; \
		fi; \
	done; \
	case "$$(uname -m)" in arm64|aarch64) ABI=arm64-v8a ;; *) ABI=x86_64 ;; esac; \
	IMG=$$("$$BIN/sdkmanager" --list_installed 2>/dev/null | grep -oE "system-images;android-[0-9]+;[^;]+;$$ABI" \
		| sed -E 's/^system-images;android-([0-9]+);/\1 &/' | sort -n | tail -1 | cut -d' ' -f2-); \
	if [ -z "$$IMG" ]; then \
		echo "No Android system image installed for $$ABI. Installing a default one…"; \
		IMG="system-images;android-35;google_apis;$$ABI"; \
		yes | "$$BIN/sdkmanager" "$$IMG"; \
	fi; \
	echo "Creating AVD 'buddy_pixel' from $$IMG"; \
	echo no | "$$BIN/avdmanager" create avd -n buddy_pixel -k "$$IMG" --device pixel --force; \
	echo "Done. Run: make android"

run: gen ## Run with interactive device picker (let Flutter prompt)
	flutter run

# ---- Inspection -----------------------------------------------------------

devices: ## List connected devices
	flutter devices

doctor: ## Run flutter doctor
	flutter doctor

# ---- Quality --------------------------------------------------------------

test: ## Run the test suite
	flutter test

analyze: ## Static analysis
	flutter analyze

gate: ## Run the §2.5 secret-boundary CI gate
	dart run tool/check_secret_boundary.dart

release-gate: ## Check release metadata, version alignment, Flatpak metainfo, and Public Suffix List freshness
	dart run tool/check_release_metadata.dart --release

inspect-backup: ## Report what a backup holds, no key values: make inspect-backup FILE=path.bbk
	@test -n "$(FILE)" || { echo "usage: make inspect-backup FILE=path/to/backup.bbk"; exit 2; }
	dart run tool/dev/inspect_backup.dart "$(FILE)"

# ---- Release: Linux packages and docs --------------------------------------
# Each package step runs natively when its tools are installed, otherwise in an
# Ubuntu 24.04 Docker container. Output: dist/linux/<version>/ (gitignored).

bump: ## Bump the version: make bump TO=patch|minor|major|x.y.z
	@test -n "$(TO)" || { echo "usage: make bump TO=patch|minor|major|x.y.z"; exit 2; }
	dart run tool/release/bump_version.dart $(TO)

psl: ## Refresh the bundled Public Suffix List from publicsuffix.org (each release)
	dart run tool/release/update_public_suffix_list.dart

linux-release: gen ## Build every Linux package (.deb, Flatpak, signed apt repo) into dist/
	linux/packaging/package.sh

deb: gen ## Build only the Linux .deb into dist/
	linux/packaging/package.sh deb

flatpak: gen ## Build only the Linux Flatpak into dist/
	linux/packaging/package.sh flatpak

apt-repo: gen ## Build the .deb and sign it into an apt repo (needs APT_SIGNING_KEY_ID)
	linux/packaging/package.sh apt

docs: ## Build the user guide site to build/website (strict)
	tool/release/docs.sh build

docs-serve: ## Preview the user guide with live reload at http://127.0.0.1:8000/buddy/
	tool/release/docs.sh serve

# ---- Codegen / assets -----------------------------------------------------

icons: ## Regenerate launcher icons from assets/icon masters
	dart run flutter_launcher_icons -f flutter_launcher_icons.yaml
	@# flutter_launcher_icons emits square icons from the square master; round the
	@# Linux/Windows/Android-legacy ones so they match the macOS rounded look.
	python3 tool/gen_rounded_icons.py
	@# It also sets every ASSETCATALOG setting of the iOS project's Debug and
	@# Release to the icon's name, the YES/NO
	@# ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS included:
	@# keep that one YES before committing (test/tool/xcode_settings_test.dart).

l10n: ## Regenerate AppLocalizations from ARB files
	flutter gen-l10n

gen: ## Run build_runner code generation (drift, etc.)
	dart run build_runner build

# ---- Housekeeping ---------------------------------------------------------

clean: ## flutter clean
	flutter clean

reset: clean ## clean + reinstall dependencies
	flutter pub get

# ---- Upgrading ------------------------------------------------------------

# The logic lives in tool/run.dart so it also works where make doesn't (Windows),
# and so the two entry points can't drift.
#
# `upgrade` bumps the SDK then the packages, regenerates code, and verifies with
# CI's gates (tool/verify.dart) and the tests. It stops after the SDK step when
# the SDK isn't the Flutter both workflows pin (FLUTTER_VERSION), saying what to
# change. The SDK step is install-method aware: `flutter upgrade` only works on
# a git checkout, so a Homebrew-cask SDK goes through brew instead.
#
# Package upgrades stay WITHIN the constraints in pubspec.yaml — anything needing
# a constraint bump is left to `upgrade-major`, so a routine upgrade can't
# silently jump a major version.
upgrade: ## Upgrade the Flutter SDK + deps (within pubspec constraints), then verify
	@dart run tool/run.dart upgrade

upgrade-major: ## Upgrade deps PAST pubspec constraints (edits pubspec.yaml — review the diff)
	@dart run tool/run.dart upgrade-major

outdated: ## Show packages behind their latest release
	@dart run tool/run.dart outdated

# ---- Help -----------------------------------------------------------------

help: ## Show this help (portable: no grep/awk, works on Windows)
	@dart run tool/run.dart help
	@echo "Run (make only):"
	@echo "  macos          Run on macOS desktop"
	@echo "  run-macos      Build + launch the signed macOS app bundle"
	@echo "  clean-apps     Remove stray Buddy.app copies + rebuild the Launchpad index"
	@echo "  ios            Run on the iOS Simulator (boots it if needed)"
	@echo "  android        Run on an Android emulator (launches the first AVD)"
	@echo "  android-avd    Create a default Pixel emulator"
	@echo "  linux          Run on Linux desktop (Linux host only)"
	@echo "  windows        Run on Windows desktop (Windows host only)"
	@echo "Release (make only):"
	@echo "  linux-release  Build every Linux package (.deb, Flatpak, apt repo) into dist/"
	@echo "  deb            Build only the .deb into dist/"
	@echo "  flatpak        Build only the Flatpak into dist/"
	@echo "  apt-repo       Build the .deb and sign it into an apt repo"
	@echo "  docs           Build the user guide site to build/website"
	@echo "  docs-serve     Preview the user guide with live reload"
