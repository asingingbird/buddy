import 'dart:async';

import 'package:flutter/services.dart';

import 'iso_3166_alpha.dart';

/// The iOS and macOS runners' channel that reads the App Store storefront
/// (ios/Runner/AppDelegate.swift, macos/Runner/AppDelegate.swift).
const appStoreStorefrontChannel = MethodChannel('buddy/app_store_storefront');

/// The country of the App Store storefront this device's App Store account
/// uses, as Apple's lookup takes it (`jp`), or null when there is none to
/// read: no runner answers, StoreKit has no storefront, or it gives a code
/// that is no ISO 3166-1 country.
///
/// Check for updates in an App Store build asks Apple for the version in
/// the store Buddy was downloaded from: one downloaded from the Japanese
/// App Store asks the Japanese one (owner, 2026-11-27, SET-51.14 C, note:
/// "check the app store that this app is downloaded. such as if the app is
/// downloaded from jp app store, check update from jp app store"). That
/// sends the storefront's country to Apple's own lookup, by the owner's
/// word an exception to sending nothing about the user (DESIGN.md, What
/// requests say about the app). It is read only then, when the user taps
/// the row; a read that fails or takes longer than [timeout] gives null,
/// and the check asks without a country, as before.
Future<String?> appStoreCountry({
  MethodChannel channel = appStoreStorefrontChannel,
  Duration timeout = const Duration(seconds: 2),
}) async {
  try {
    final code = await channel
        .invokeMethod<String>('countryCode')
        .timeout(timeout);
    return storefrontCountry(code);
  } on Exception {
    // MissingPluginException, PlatformException or TimeoutException: no
    // storefront to name.
    return null;
  }
}

/// StoreKit's storefront [countryCode], ISO 3166-1 alpha-3 (`JPN`), as the
/// lowercase alpha-2 code Apple's lookup takes (`jp`); null for anything
/// else.
String? storefrontCountry(String? countryCode) {
  final alpha3 = countryCode?.trim().toUpperCase();
  return iso3166Alpha3ToAlpha2[alpha3]?.toLowerCase();
}
