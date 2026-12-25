/// Where this binary is distributed: the store or download the user got it
/// from, compiled in with `--dart-define=DIST_CHANNEL=<name>`.
///
/// About's Check for updates asks only the source Buddy was installed from
/// (owner, 2026-11-26: "it only check updates from the source it was
/// installed"), never another channel's ([UpdateSource]): Apple's lookup for
/// an App Store build, Buddy's website for a download (the `.apk`, `.dmg`,
/// `.deb` and `.flatpak` are published there, and a Windows installer once
/// there is one), and nothing for Google Play, the Microsoft Store and
/// Flathub, which keep Buddy up to date themselves. A build without the
/// define, such as a developer's, has nowhere to update from, so About shows
/// no Check for updates row. Unlike the support endpoints (`SupportConfig`),
/// the channel has no compiled-in default.
library;

/// One distribution channel, by its `DIST_CHANNEL` name.
enum DistChannel {
  /// Google Play.
  play,

  /// The Android `.apk` from the download page.
  apk,

  /// Apple's App Store (iOS).
  appstore,

  /// The Mac App Store.
  macappstore,

  /// The notarized macOS `.dmg` from the download page.
  dmg,

  /// The Microsoft Store (MSIX).
  msstore,

  /// A Windows installer from the download page, once there is one: Windows
  /// ships as a Microsoft Store MSIX only for now (owner, 2026-11-27,
  /// PLAT-33.1 B).
  windows,

  /// The Linux `.deb`, from Buddy's apt repository.
  deb,

  /// The Linux `.flatpak` bundle from the download page: the release's Linux
  /// binary run inside a Flatpak sandbox ([resolveDistChannel]).
  flatpak,

  /// The Flatpak Flathub builds from its own manifest, which passes
  /// `DIST_CHANNEL=flathub`: only that define makes a build this channel.
  flathub;

  /// The channel named [raw], or null for an unset or unknown name.
  ///
  /// Null rather than a guess: a channel decides where the app sends the
  /// user to update, so a typo in a build definition hides the row instead of
  /// sending the user to the wrong store.
  static DistChannel? tryParse(String? raw) {
    final name = raw?.trim() ?? '';
    for (final channel in values) {
      if (channel.name == name) return channel;
    }
    return null;
  }

  /// The one source this channel checks or updates from.
  UpdateSource get source => switch (this) {
    appstore || macappstore => UpdateSource.appleLookup,
    apk || dmg || windows || deb || flatpak => UpdateSource.website,
    play => UpdateSource.googlePlay,
    msstore => UpdateSource.microsoftStore,
    flathub => UpdateSource.flathub,
  };
}

/// Where a channel's newer versions come from.
enum UpdateSource {
  /// Apple's public lookup of the App Store listing.
  appleLookup,

  /// `latest.json` on Buddy's website, written when a release is published,
  /// with the downloads and the apt repository it publishes.
  website,

  /// Google Play, the Microsoft Store and Flathub update Buddy themselves:
  /// Buddy asks nothing and opens their page.
  googlePlay,
  microsoftStore,
  flathub;

  /// Whether Buddy asks this source for the latest version; the stores that
  /// update Buddy themselves are opened instead.
  bool get asks => this == appleLookup || this == website;
}

/// The channel this binary runs as, from the build's [define].
///
/// The release's Linux binary is packaged both as the `.deb` and as the
/// `.flatpak` bundle, so its define (`deb`) can't tell the two apart: on
/// Linux a `deb` or `flatpak` build is [DistChannel.flatpak] inside a Flatpak
/// sandbox ([runsInFlatpak]) and [DistChannel.deb] everywhere else. A Flatpak
/// run of such a build is the bundle, never Flathub's: only a `flathub`
/// define is [DistChannel.flathub]. Every other channel is taken as built.
DistChannel? resolveDistChannel(
  String define, {
  required bool linux,
  required Map<String, String> environment,
  required bool Function(String path) fileExists,
}) {
  final channel = DistChannel.tryParse(define);
  if (channel == null || !linux) return channel;
  if (channel != DistChannel.deb && channel != DistChannel.flatpak) {
    return channel;
  }
  return runsInFlatpak(environment: environment, fileExists: fileExists)
      ? DistChannel.flatpak
      : DistChannel.deb;
}

/// Whether this process runs in a Flatpak sandbox: Flatpak sets `FLATPAK_ID`
/// to the app's id in the app's environment and mounts `/.flatpak-info` in
/// every sandbox; either one is enough, as a command run from the app may
/// not keep its environment.
bool runsInFlatpak({
  required Map<String, String> environment,
  required bool Function(String path) fileExists,
}) =>
    (environment['FLATPAK_ID']?.trim().isNotEmpty ?? false) ||
    fileExists('/.flatpak-info');
