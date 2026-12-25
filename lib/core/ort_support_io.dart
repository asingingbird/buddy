import 'dart:io';

abstract final class OrtSupport {
  static const minMacOs = (major: 15, minor: 5);
  static bool? _cached;
  static bool get isAvailable => _cached ??= _detect();
  static String? _macOsVersionOverride;
  static String? get currentMacOsVersion {
    if (_macOsVersionOverride case final version?) return version;
    if (!Platform.isMacOS) return null;
    final v = parseMacOsVersion(Platform.operatingSystemVersion);
    return v == null ? null : '${v.major}.${v.minor}';
  }

  static String get requiredMacOsVersion =>
      '${minMacOs.major}.${minMacOs.minor}';
  static bool _detect() =>
      !Platform.isMacOS ||
      supportsMacOsVersion(Platform.operatingSystemVersion);
  static bool supportsMacOsVersion(String osVersion) {
    final v = parseMacOsVersion(osVersion);
    if (v == null) return true;
    if (v.major != minMacOs.major) return v.major > minMacOs.major;
    return v.minor >= minMacOs.minor;
  }

  static ({int major, int minor})? parseMacOsVersion(String osVersion) {
    final m = RegExp(r'(\d+)\.(\d+)').firstMatch(osVersion);
    if (m == null) return null;
    final major = int.tryParse(m.group(1)!);
    final minor = int.tryParse(m.group(2)!);
    if (major == null || minor == null) return null;
    return (major: major, minor: minor);
  }

  static void debugOverride(bool? value) => _cached = value;

  /// Tests: report [version] as this Mac's macOS; null restores the host's.
  static void debugOverrideMacOsVersion(String? version) =>
      _macOsVersionOverride = version;
}
