/// Build identifiers displayed in About and licenses. `make bump` synchronizes
/// these constants with pubspec.yaml; the release-metadata gate verifies them.
library;

/// The app's own semver name, as shipped in `pubspec.yaml`'s `version:` field.
const String appVersionName = '1.0.0';

/// The monotonically increasing build number from the same `version:` field.
const int appBuildNumber = 1;

/// `1.0.0 (1)` — the one rendering of [appVersionName]/[appBuildNumber] every
/// surface that shows a build identifier uses.
String get appVersionLabel => '$appVersionName ($appBuildNumber)';
