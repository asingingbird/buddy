import 'dart:convert';
import 'dart:ffi' show Abi;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart'
    show kDebugMode, kProfileMode, visibleForTesting;

import '../../core/apk_abi.dart';
import '../../core/app_build_info.dart';
import '../../core/dist_channel.dart';
import '../../core/semver.dart';
import '../../core/user_agent.dart';
import '../weather/tool_service_failure.dart' show toolBaseOptions;
import 'app_store_storefront.dart';

/// What Check for updates found.
sealed class UpdateCheckResult {
  const UpdateCheckResult();
}

/// No newer version: the running one is the latest, or newer than it, or,
/// in a debug or profile build, the website has no `latest.json`
/// ([UpdateChecker.missingIsUpToDate]).
final class UpToDate extends UpdateCheckResult {
  const UpToDate();
}

/// [version] is newer than the running one. [page] gets it on the channel
/// that asked: its download on Buddy's website or the release page, or its
/// App Store page. [notes] is the release's notes, from the website.
final class UpdateAvailable extends UpdateCheckResult {
  const UpdateAvailable({
    required this.version,
    required this.page,
    this.notes,
    this.apks = const {},
  });

  final SemVer version;
  final Uri page;
  final Uri? notes;

  /// For an `.apk` build, every APK the release lists, by ABI in [apkAbis]
  /// order, for the user to choose from (CH-10); empty for every other
  /// build, and when the release lists none.
  final Map<String, Uri> apks;
}

/// Asks, when the user taps Check for updates and never otherwise, which
/// version is the latest, of the one source the build was installed from
/// ([DistChannel.source]).
///
/// The App Store builds ask Apple's public lookup, as what they update to is
/// what the store offers, in the storefront of the device's App Store account
/// ([appStoreCountry]): the one Buddy was downloaded from. The downloads (the
/// `.apk`, `.dmg`, `.deb`, `.flatpak`, and a Windows installer once there is
/// one) ask Buddy's website, which publishes them and the apt repository:
/// `latest.json`, written by the Docs workflow when a release is published
/// (docs/RELEASE.md §6.2). Google Play, the Microsoft Store and Flathub update
/// Buddy themselves, so they are never asked. No request carries the running
/// version, anything about the user or the app's name beyond what its address
/// says (no cookies, no identifiers): the versions are compared on the device.
/// The one exception, at the owner's word, is the App Store storefront's
/// country in Apple's lookup (SET-51.14 C). Each has the tool clients' 8 s
/// bounds ([toolBaseOptions]), as a plain data fetch does (DESIGN.md,
/// Long-running work).
class UpdateChecker {
  /// [adapter] serves a test's answers through the real client, its
  /// timeouts and headers included; [abi] runs it as a binary of that ABI;
  /// [storefront] reads the App Store's country in place of the runner;
  /// [missingIsUpToDate] runs it as a release build (false) or not (true).
  UpdateChecker({
    @visibleForTesting HttpClientAdapter? adapter,
    this.running = appVersionName,
    @visibleForTesting Abi? abi,
    @visibleForTesting Future<String?> Function()? storefront,
    @visibleForTesting this.missingIsUpToDate = _nonReleaseBuild,
  }) : _dio = Dio(toolBaseOptions()),
       _storefront = storefront ?? appStoreCountry,
       apkAbi = apkAbiOf(abi ?? runningAbi()) {
    if (adapter != null) _dio.httpClientAdapter = adapter;
  }

  /// The ABI the running binary was built for; a test sets it to run every
  /// checker made after as a binary of that ABI.
  @visibleForTesting
  static Abi Function() runningAbi = Abi.current;

  final Dio _dio;

  /// The App Store storefront's country, `jp`, or null ([appStoreCountry]).
  final Future<String?> Function() _storefront;

  /// The version compared with the latest: this build's.
  final String running;

  /// Whether the website answering 404 for `latest.json` reads as "Buddy is
  /// up to date.": in a debug or profile build, as before the first release
  /// the website has none. A release build reads it as the error it is
  /// ("Couldn't check for updates: The server returned an error (HTTP 404).
  /// Try again later."): after the first release a 404 means the file or
  /// the site is lost, and an up-to-date answer would hide every new
  /// version from every download build (owner, 2026-11-30, PLAT-44.17 B,
  /// asked again after CH-23 A). A release build tried before the first
  /// release, such as a .dmg sent to testers, shows the error too.
  final bool missingIsUpToDate;

  /// Whether this is a debug or profile build, never a release. Tests run
  /// in debug mode, where this is true whatever it says, so
  /// update_check_test reads it in the source.
  static const _nonReleaseBuild = kDebugMode || kProfileMode;

  /// The ABI this binary runs as ([apkAbiOf]): the `.apk` build's
  /// [UpdateAvailable.page] among the per-ABI APKs, and the one marked best
  /// when Android's list of the device's ABIs can't be read; null off
  /// Android.
  final String? apkAbi;

  /// The latest release, as Buddy's website publishes it.
  ///
  /// A debug or profile build built with `--dart-define=UPDATE_URL=<address>`
  /// reads that address instead, so a developer can serve a test file; a
  /// release build ignores the define (owner, 2026-11-30, UPDATE-URL-BUILD A).
  /// The links inside the file keep the host rule of [_websiteHosts].
  static Uri get websiteLatest =>
      latestFor(_updateUrl, nonRelease: _readsUpdateUrl);

  static const _updateUrl = String.fromEnvironment('UPDATE_URL');

  /// Whether this build reads [_updateUrl]: a debug or profile one, never a
  /// release (UPDATE-URL-BUILD A). Tests run in debug mode, where this is
  /// true whatever it says, so update_check_test reads it in the source.
  static const _readsUpdateUrl = kDebugMode || kProfileMode;

  static final Uri _publishedLatest = Uri.parse(
    'https://asingingbird.github.io/buddy/latest.json',
  );

  /// The file to read: [define] when this is a [nonRelease] build and it is
  /// an absolute address, else the website's own.
  @visibleForTesting
  static Uri latestFor(String define, {required bool nonRelease}) {
    if (!nonRelease || define.isEmpty) return _publishedLatest;
    final uri = Uri.tryParse(define);
    return uri != null && uri.hasScheme && uri.host.isNotEmpty
        ? uri
        : _publishedLatest;
  }

  /// Where the latest release is shown, when the file's own address for it
  /// is missing or unusable.
  static final Uri releasesPage = Uri.parse(
    'https://github.com/asingingbird/buddy/releases/latest',
  );

  /// Apple's lookup of the App Store listing by bundle id.
  static final Uri appleLookup = Uri.parse(
    'https://itunes.apple.com/lookup?bundleId=io.github.asingingbird.Buddy',
  );

  /// [appleLookup] in the storefront of [country] (`jp`), or as it is
  /// without one, which Apple answers for its default store (the US).
  static Uri appleLookupIn(String? country) => country == null
      ? appleLookup
      : appleLookup.replace(
          queryParameters: {...appleLookup.queryParameters, 'country': country},
        );

  /// The hosts a page from the website's file may be on: the release page
  /// and its downloads on GitHub, and the website itself (the apt
  /// repository).
  static const _websiteHosts = {'github.com', 'asingingbird.github.io'};

  /// The shared agent that names no app and no version ([neutralUserAgent]):
  /// no request tells a server it comes from Buddy beyond what its address
  /// asks for (owner, 2026-11-26: "we should not send model / api the app's
  /// name (buddy) ... just refer as an app"). The running version is compared
  /// on the device, so it never needs to leave it.
  static const userAgent = neutralUserAgent;

  /// The latest version for [channel], against the running one. Throws a
  /// [DioException] when the request fails or [cancel] stops it, a
  /// [FormatException] when the answer can't be read, and an [ArgumentError]
  /// for a channel whose store updates Buddy itself, which is never asked.
  Future<UpdateCheckResult> check(
    DistChannel channel, {
    CancelToken? cancel,
  }) async => switch (channel.source) {
    UpdateSource.appleLookup => await _apple(cancel),
    UpdateSource.website => await _website(channel, cancel),
    UpdateSource.googlePlay ||
    UpdateSource.microsoftStore ||
    UpdateSource.flathub => throw ArgumentError.value(
      channel,
      'channel',
      'updated by its store; nothing to ask',
    ),
  };

  Future<String?> _get(
    Uri uri, {
    CancelToken? cancel,
    bool missingIsNone = false,
  }) async {
    try {
      final response = await _dio.getUri<String>(
        uri,
        cancelToken: cancel,
        // Both answers are decoded here: Apple's JSON comes as
        // text/javascript.
        options: Options(
          responseType: ResponseType.plain,
          headers: const {'User-Agent': userAgent},
        ),
      );
      return response.data;
    } on DioException catch (e) {
      // No latest.json on the website ([missingIsUpToDate]).
      if (missingIsNone && e.response?.statusCode == 404) return null;
      rethrow;
    }
  }

  Future<UpdateCheckResult> _website(
    DistChannel channel,
    CancelToken? cancel,
  ) async {
    final body = await _get(
      websiteLatest,
      cancel: cancel,
      missingIsNone: missingIsUpToDate,
    );
    if (body == null) return const UpToDate();
    final latest = _jsonObject(body);
    final version = latest['version'];
    final semver = version is String ? SemVer.tryParse(version) : null;
    if (semver == null) throw FormatException('version $version');
    final notes = _https(latest['notes'], hosts: _websiteHosts);
    final downloads = latest['downloads'];
    final entry = downloads is Map ? downloads[channel.name] : null;
    // The APKs are listed by ABI, every one offered to choose from; the
    // page is this binary's own, else the release page.
    final apks = <String, Uri>{
      if (channel == DistChannel.apk && entry is Map)
        for (final abi in apkAbis)
          abi: ?_https(entry[abi], hosts: _websiteHosts),
    };
    final download = channel == DistChannel.apk
        ? apks[apkAbi]
        : _https(entry, hosts: _websiteHosts);
    return _against(
      semver,
      page: download ?? notes ?? releasesPage,
      notes: notes ?? releasesPage,
      apks: apks,
    );
  }

  Future<UpdateCheckResult> _apple(CancelToken? cancel) async {
    // The store Buddy was downloaded from, so a Buddy from the Japanese App
    // Store learns of the version the Japanese store offers.
    final lookup = appleLookupIn(await _storefront());
    final results = _jsonObject(await _get(lookup, cancel: cancel))['results'];
    if (results is! List) throw const FormatException('lookup without results');
    // Not listed yet, or not in this storefront: nothing to update to.
    if (results.isEmpty) return const UpToDate();
    final app = results.first;
    if (app is! Map) throw const FormatException('lookup result not an object');
    final version = app['version'];
    final latest = version is String ? SemVer.tryParse(version) : null;
    if (latest == null) throw FormatException('version $version');
    final page = _https(
      app['trackViewUrl'],
      hosts: const {'apps.apple.com', 'itunes.apple.com'},
    );
    if (page == null) {
      throw const FormatException('lookup without a store page');
    }
    return _against(latest, page: page);
  }

  UpdateCheckResult _against(
    SemVer latest, {
    required Uri page,
    Uri? notes,
    Map<String, Uri> apks = const {},
  }) {
    final current = SemVer.tryParse(running);
    if (current == null) throw FormatException('running version $running');
    // A build newer than the latest release (a release pulled back to the
    // previous one) has nothing to update to either.
    return latest > current
        ? UpdateAvailable(
            version: latest,
            page: page,
            notes: notes,
            apks: Map.unmodifiable(apks),
          )
        : const UpToDate();
  }

  static Map<Object?, Object?> _jsonObject(String? body) {
    final Object? decoded = jsonDecode(body ?? '');
    if (decoded is! Map) throw const FormatException('not a JSON object');
    return decoded;
  }

  /// [raw] as an `https` address on one of [hosts], or null. A page from an
  /// answer is opened in the browser or store, so it must be the page it
  /// claims to be.
  static Uri? _https(Object? raw, {required Set<String> hosts}) {
    if (raw is! String) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
      return null;
    }
    return hosts.contains(uri.host) ? uri : null;
  }
}
