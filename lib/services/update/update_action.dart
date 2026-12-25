import '../../core/dist_channel.dart';
import '../../core/semver.dart';
import '../../core/support_config.dart' show MsStoreProductId;
import 'update_checker.dart';

/// Which way a newer version is got: it names the action's words.
enum UpdateRoute {
  /// The App Store page from Apple's lookup.
  appStore,

  /// The new version's download from Buddy's website (the `.apk`, `.dmg`
  /// and a Windows installer once there is one).
  download,

  /// The new `.flatpak` bundle's download, then its install command.
  flatpakBundle,

  /// The software center or apt, from Buddy's apt repository.
  apt,
}

/// How the user gets [UpdateAvailable.version] on a channel Buddy asked:
/// Buddy itself downloads and installs nothing.
class UpdateAction {
  const UpdateAction(
    this.route, {
    this.open = const [],
    this.notes,
    this.command,
    this.apks = const {},
  });

  final UpdateRoute route;

  /// The page the action's button opens, then its fallbacks in order; empty
  /// when there is no button (apt).
  final List<Uri> open;

  /// The release's notes, from Buddy's website; null for the App Store,
  /// whose page has them.
  final Uri? notes;

  /// A command that updates or installs Buddy, shown to copy; null when a
  /// page does it.
  final String? command;

  /// The `.apk` build's choice of APKs, by ABI: when there are any, the
  /// button asks which one first, and opens that one rather than [open]
  /// (owner, 2026-11-27, CH-10).
  final Map<String, Uri> apks;
}

/// The command that updates the `.deb` from Buddy's apt repository, and
/// nothing else apt has, as the install guide says
/// (website/content/en/install/linux.md): `sudo apt upgrade` would upgrade
/// every package (owner, 2026-11-30, SET-57.14 A, note: "the update command
/// should only upgrade buddy"). The package is `buddy`
/// (linux/packaging/debian/control.in).
const aptUpgradeCommand =
    'sudo apt update && sudo apt install --only-upgrade buddy';

/// The `.flatpak` bundle's file name for [version], as each release uploads
/// it (linux/packaging/build_flatpak.sh): named for its version, so a new
/// download never lands beside an older bundle of the same name, and the
/// install command names the file just downloaded (owner, 2026-11-27,
/// SET-51.10 A).
String flatpakBundleName(SemVer version) =>
    'io.github.asingingbird.buddy-$version.flatpak';

/// The command that installs [version]'s downloaded `.flatpak` bundle, in
/// the folder it was saved to, as the install guide says.
String flatpakInstallCommand(SemVer version) =>
    'flatpak install --user ${flatpakBundleName(version)}';

/// The way to get [update] on [channel], one of the channels Buddy asks
/// ([UpdateSource.asks]); the stores that update Buddy themselves have
/// [storePage] instead.
UpdateAction updateActionFor(DistChannel channel, UpdateAvailable update) =>
    switch (channel) {
      DistChannel.appstore || DistChannel.macappstore => UpdateAction(
        UpdateRoute.appStore,
        open: [update.page],
      ),
      DistChannel.apk => UpdateAction(
        UpdateRoute.download,
        open: [update.page],
        notes: update.notes,
        apks: update.apks,
      ),
      DistChannel.dmg || DistChannel.windows => UpdateAction(
        UpdateRoute.download,
        open: [update.page],
        notes: update.notes,
      ),
      DistChannel.flatpak => UpdateAction(
        UpdateRoute.flatpakBundle,
        open: [update.page],
        notes: update.notes,
        command: flatpakInstallCommand(update.version),
      ),
      DistChannel.deb => UpdateAction(
        UpdateRoute.apt,
        notes: update.notes,
        command: aptUpgradeCommand,
      ),
      DistChannel.play || DistChannel.msstore || DistChannel.flathub =>
        throw ArgumentError.value(channel, 'channel', 'updated by its store'),
    };

/// Where a build updated by its store opens: the store's app, then its web
/// page. Null for every other channel, and for a Microsoft Store build
/// without its product id (the row is hidden then).
List<Uri>? storePage(
  DistChannel channel, {
  MsStoreProductId? msStore,
}) => switch (channel.source) {
  UpdateSource.googlePlay => [
    Uri.parse('market://details?id=io.github.asingingbird.buddy'),
    Uri.parse(
      'https://play.google.com/store/apps/details?id=io.github.asingingbird.buddy',
    ),
  ],
  UpdateSource.microsoftStore when msStore != null => [
    Uri.parse('ms-windows-store://pdp/?productid=${msStore.value}'),
    Uri.parse('https://apps.microsoft.com/detail/${msStore.value}'),
  ],
  // The software center's page for Buddy (appstream://), else
  // Flathub's web page.
  UpdateSource.flathub => [
    Uri.parse('appstream://io.github.asingingbird.buddy'),
    Uri.parse('https://flathub.org/apps/io.github.asingingbird.buddy'),
  ],
  _ => null,
};
