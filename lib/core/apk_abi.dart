/// The Android ABIs of the release's per-ABI APKs (`flutter build apk
/// --split-per-abi`), among which an `.apk` build's Check for updates lets
/// the user choose the newer version's APK, marking the one best for the
/// device (owner, 2026-11-27, CH-10 note: "show a dialog before
/// downloading, let uer choose"; [bestApkAbi]).
///
/// The device's own list of ABIs, best first, comes from Android
/// (`Build.SUPPORTED_ABIS`); without it, the RUNNING binary's ABI
/// ([Abi.current]: what this build's Dart code was compiled for) is the one
/// known to run here.
library;

import 'dart:ffi' show Abi;

/// The ABIs the release builds an APK for, as their files name them.
const apkAbis = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];

/// The APK ABI of a process running as [abi], or null off Android and for
/// an Android ABI no APK is built for (32-bit x86, RISC-V).
String? apkAbiOf(Abi abi) => _apkAbis[abi];

/// The ABI among [offered] best for this device: the first of [supported]
/// (the device's ABIs, best first, as Android lists them) the release
/// offers that can replace the running build ([apkInstallsOver]), so a
/// 64-bit ARM phone gets arm64-v8a even where a 32-bit APK was installed;
/// without that list, [running], the ABI this build runs as. Null when none
/// of them is offered.
String? bestApkAbi(
  Iterable<String> offered, {
  List<String>? supported,
  String? running,
}) {
  final offers = offered.toSet();
  if (supported == null) return offers.contains(running) ? running : null;
  for (final abi in supported) {
    if (offers.contains(abi) && apkInstallsOver(abi, running)) return abi;
  }
  return null;
}

/// Whether an APK for [abi] runs on a device that runs [supported] (its
/// ABIs as Android lists them); true when that list is unknown.
bool apkRunsOn(String abi, List<String>? supported) =>
    supported == null || supported.contains(abi);

/// Whether Android installs the APK for [abi] over the build running as
/// [running], as an update; true when either is unknown.
///
/// Flutter gives each `--split-per-abi` APK the versionCode of its ABI's
/// code × 1000 + the build number ([_apkAbiCodes]), and Android refuses an
/// update whose versionCode is lower than the installed one's, so the next
/// release's APK for a lower ABI than the running build's can't replace it
/// (installing it would mean uninstalling Buddy, which deletes its data);
/// Choose the APK greys it out (owner, 2026-11-28, SET-54.14 A).
bool apkInstallsOver(String abi, String? running) {
  final code = _apkAbiCodes[abi];
  final installed = _apkAbiCodes[running];
  return code == null || installed == null || code >= installed;
}

/// Each APK ABI's versionCode tier, as Flutter's Gradle plugin numbers them
/// (`FlutterPluginConstants.ABI_VERSION`; 3 was 32-bit x86's).
const _apkAbiCodes = {'armeabi-v7a': 1, 'arm64-v8a': 2, 'x86_64': 4};

const _apkAbis = {
  Abi.androidArm64: 'arm64-v8a',
  Abi.androidArm: 'armeabi-v7a',
  Abi.androidX64: 'x86_64',
};
