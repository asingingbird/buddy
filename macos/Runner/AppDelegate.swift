import Cocoa
import CoreText
import Darwin
import FlutterMacOS
import StoreKit

@main
class AppDelegate: FlutterAppDelegate {
  private var inboxChannel: FlutterMethodChannel?
  private var pendingFiles = [String]()
  private var inboxReady = false
  private var menuChannel: FlutterMethodChannel?

  /// No super call: FlutterAppDelegate implements only applicationWillFinishLaunching(_:),
  /// so super.applicationDidFinishLaunching(_:) raises an unrecognized-selector exception that
  /// AppKit swallows, and none of these channels would be created (PLAT-36).
  override func applicationDidFinishLaunching(_ notification: Notification) {
    guard let controller = mainFlutterWindow?.contentViewController as? FlutterViewController else { return }
    let channel = FlutterMethodChannel(name: "incoming_file", binaryMessenger: controller.engine.binaryMessenger)
    inboxChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "getPendingFile", let self else { result(FlutterMethodNotImplemented); return }
      self.inboxReady = true
      result(self.pendingFiles.isEmpty ? nil : self.pendingFiles.removeFirst())
      for file in self.pendingFiles { channel.invokeMethod("openFile", arguments: file) }
      self.pendingFiles.removeAll()
    }
    menuChannel = FlutterMethodChannel(name: "app/menu", binaryMessenger: controller.engine.binaryMessenger)
    let storefront = FlutterMethodChannel(name: "buddy/app_store_storefront", binaryMessenger: controller.engine.binaryMessenger)
    storefront.setMethodCallHandler { call, result in
      guard call.method == "countryCode" else { result(FlutterMethodNotImplemented); return }
      appStoreCountryCode(result)
    }
    let fonts = FlutterMethodChannel(name: "buddy/system_fonts", binaryMessenger: controller.engine.binaryMessenger)
    fonts.setMethodCallHandler { call, result in
      guard call.method == "families" else { result(FlutterMethodNotImplemented); return }
      DispatchQueue.global(qos: .userInitiated).async {
        let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        let families = systemFontFamilies(names)
        DispatchQueue.main.async { result(families) }
      }
    }
  }

  /// Buddy ▸ Settings… and ⌘, (MainMenu.xib). Dart switches to the Settings
  /// tab as the bar's button does (lib/app/shell.dart).
  @IBAction func openSettings(_ sender: Any?) {
    menuChannel?.invokeMethod("openSettings", arguments: nil)
  }

  /// Files opened from Finder, Open With and the Dock icon. AppKit calls this rather than
  /// application(_:openFiles:), as FlutterAppDelegate implements it (NSApplication.h);
  /// URLs that aren't files go on to Flutter's plugins.
  override func application(_ application: NSApplication, open urls: [URL]) {
    for url in urls where url.isFileURL {
      if inboxReady { inboxChannel?.invokeMethod("openFile", arguments: url.path) }
      else { pendingFiles.append(url.path) }
    }
    let others = urls.filter { !$0.isFileURL }
    if !others.isEmpty { super.application(application, open: others) }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  /// Own the quit sequence so the process ends via _exit(0) instead of libc
  /// exit(). exit() runs C++ static destructors of the native engines (this
  /// first bit with llama.cpp's Metal device, since removed; the speech and
  /// ONNX engines remain), which can abort a process mid-teardown. _exit(0)
  /// skips __cxa_finalize_ranges, so those destructors never run. We first
  /// drive an orderly Dart shutdown, then hard-exit. Routes ⌘Q, Dock→Quit,
  /// and Apple-menu→Quit.
  override func applicationShouldTerminate(
    _ sender: NSApplication
  ) -> NSApplication.TerminateReply {
    guard let window = mainFlutterWindow as? MainFlutterWindow else {
      _exit(0)
    }
    window.requestOrderlyShutdown { allowed in
      if allowed { _exit(0) }
      sender.reply(toApplicationShouldTerminate: false)
    }
    return .terminateLater
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}

/// The `buddy/app_store_storefront` answer
/// (lib/services/update/app_store_storefront.dart): the country of the App
/// Store storefront this Mac's account uses, ISO 3166-1 alpha-3 ("JPN"), or
/// nil when StoreKit has none. A Mac App Store build's Check for updates asks
/// it, only when tapped, so Apple's lookup answers for the store Buddy came
/// from (SET-51.14).
private func appStoreCountryCode(_ result: @escaping FlutterResult) {
  Task {
    let code = await Storefront.current?.countryCode
    await MainActor.run { result(code) }
  }
}

/// The `buddy/system_fonts` answer (lib/services/fonts/system_fonts.dart):
/// each family with whether its regular face draws English (A, Z, a and z
/// in its character set) and Chinese (its supported languages). Called off
/// the main thread: CoreText is thread-safe, NSFontManager isn't documented
/// to be, so the family names come from CTFontManager rather than
/// NSFontManager.availableFontFamilies (the same list).
private func systemFontFamilies(_ names: [String]) -> [[String: Any]] {
  names.map { name in
    let descriptor = CTFontDescriptorCreateWithAttributes(
      [kCTFontFamilyNameAttribute: name] as CFDictionary)
    let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
    let characters = CTFontCopyCharacterSet(font)
    let latin = "AZaz".unicodeScalars.allSatisfy {
      CFCharacterSetIsLongCharacterMember(characters, $0.value)
    }
    let languages = CTFontCopySupportedLanguages(font) as? [String] ?? []
    let chinese = languages.contains { $0 == "zh" || $0.hasPrefix("zh-") }
    return ["family": name, "hasLatin": latin, "hasChinese": chinese]
  }
}
