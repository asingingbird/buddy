import CoreText
import Flutter
import ImageIO
import PhotosUI
import Security
import StoreKit
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var streamBackgroundExecution: BuddyStreamBackgroundExecution?
  private var chatPhotoOriginals: ChatPhotoOriginals?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    do {
      try BuddyPrivateStorage.prepareDataDirectories()
    } catch {
      // Dart preparation retries and blocks opening user data if this failed.
      NSLog("[private_storage] backup exclusion failed: \(error.localizedDescription)")
    }
    do {
      try BuddyPrivateStorage.migrateKeys()
    } catch {
      // No delete/re-add: all not-yet-migrated keys remain intact for a retry.
      NSLog("[private_storage] key migration failed: \(error.localizedDescription)")
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BuddyStreamBackgroundExecution") {
      // Release an old engine's handler before installing the replacement.
      streamBackgroundExecution = nil
      streamBackgroundExecution = BuddyStreamBackgroundExecution(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BuddyPrivateStorage") {
      let channel = FlutterMethodChannel(name: "buddy_private_storage", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        do {
          switch call.method {
          case "prepareDataDirectories": try BuddyPrivateStorage.prepareDataDirectories()
          case "migrateKeys": try BuddyPrivateStorage.migrateKeys()
          default:
            result(FlutterMethodNotImplemented)
            return
          }
          result(nil)
        } catch {
          result(FlutterError(code: "private_storage_failed", message: error.localizedDescription, details: nil))
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ChatImageThumbnail") {
      let channel = FlutterMethodChannel(name: "chat_image_thumbnail", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "decode",
              let args = call.arguments as? [String: Any],
              let path = args["path"] as? String,
              let dimension = args["maxDimension"] as? Int, (1...2048).contains(dimension),
              let quality = args["quality"] as? Int, (0...100).contains(quality) else {
          result(FlutterMethodNotImplemented)
          return
        }
        DispatchQueue.global(qos: .userInitiated).async {
          let bytes: Data? = autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                    [kCGImageSourceShouldCache: false] as CFDictionary),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: dimension,
                    kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary),
                  let opaque = laidOnWhite(thumbnail) else { return nil }
            return UIImage(cgImage: opaque).jpegData(compressionQuality: Double(quality) / 100)
          }
          DispatchQueue.main.async {
            if let bytes = bytes {
              result(FlutterStandardTypedData(bytes: bytes))
            } else {
              result(FlutterError(code: "unsupported_image", message: "Unsupported image", details: nil))
            }
          }
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ChatPhotoOriginals") {
      chatPhotoOriginals = ChatPhotoOriginals(registrar: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "HtmlPdfPrinter") {
      HtmlPdfPrinter.register(with: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BuddyAppStoreStorefront") {
      let channel = FlutterMethodChannel(name: "buddy/app_store_storefront", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "countryCode" else {
          result(FlutterMethodNotImplemented)
          return
        }
        appStoreCountryCode(result)
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BuddySystemFonts") {
      let channel = FlutterMethodChannel(name: "buddy/system_fonts", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "families" else {
          result(FlutterMethodNotImplemented)
          return
        }
        DispatchQueue.global(qos: .userInitiated).async {
          let families = systemFontFamilies(UIFont.familyNames)
          DispatchQueue.main.async { result(families) }
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BuddyScreenAwake") {
      // A live call keeps the screen on, so the auto-lock doesn't pause it
      // mid-conversation; it may sleep again once the call pauses or ends
      // (owner, 2026-11-30, CALL-57 A; lib/services/screen_awake.dart). iOS
      // honours it only while Buddy is in the foreground.
      let channel = FlutterMethodChannel(name: "buddy/screen_awake", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "keepOn", let on = call.arguments as? Bool else {
          result(FlutterMethodNotImplemented)
          return
        }
        UIApplication.shared.isIdleTimerDisabled = on
        result(nil)
      }
    }
  }
}

/// The `buddy/app_store_storefront` answer
/// (lib/services/update/app_store_storefront.dart): the country of the App
/// Store storefront this device's account uses, ISO 3166-1 alpha-3 ("JPN"),
/// or nil when StoreKit has none. An App Store build's Check for updates asks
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
/// in its character set) and Chinese (CoreText's languages for it). Called
/// off the main thread: CoreText is thread-safe, and Apple documents UIFont
/// as safe to use from any thread.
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

/// Chat's, the Workshop's and Draw's **Photo** on iPhone and iPad: the photos
/// the user picks as the library holds them (HEIC, JPEG, PNG and the rest),
/// every detail in them (owner, 2026-11-27, ORIG-PICKER C; Draw's,
/// DRAW-PHONE-ORIG A), copied into the app's tmp folder as `chat_photo_*`
/// for Dart to read, which deletes each copy once read (`deletePhotoCopies`,
/// lib/ui/file_picking.dart; DATA-64 line 6), with how many it couldn't
/// load, which Dart reports (CHAT-65.6 A). As many as
/// the user picks, or at most the call's `limit` (Draw's Add again asks for
/// one). image_picker hands over a JPEG or PNG it makes
/// again of each photo instead. PHPicker runs outside the app, so it needs no
/// photo library access. Dart turns a picture it can't read (a HEIC) into a
/// JPEG through `chat_image_thumbnail` and sends it as ImageIO made it,
/// nothing of the original copied into it (owner, 2026-11-27;
/// lib/features/chat/chat_image_picker.dart).
private final class ChatPhotoOriginals: NSObject, PHPickerViewControllerDelegate,
  UIAdaptivePresentationControllerDelegate {
  private let registrar: FlutterPluginRegistrar
  private let channel: FlutterMethodChannel
  private var pending: FlutterResult?

  init(registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
    channel = FlutterMethodChannel(name: "chat_photo_originals", binaryMessenger: registrar.messenger())
    super.init()
    channel
      .setMethodCallHandler { [weak self] call, result in
        guard call.method == "pick", let self else {
          result(FlutterMethodNotImplemented)
          return
        }
        // 0 is PHPicker's "no limit".
        let limit = (call.arguments as? [String: Any])?["limit"] as? Int ?? 0
        self.pick(limit: max(0, limit), result)
      }
  }

  private func pick(limit: Int, _ result: @escaping FlutterResult) {
    // A second tap while the picker is open picks nothing; the first goes on.
    guard pending == nil else {
      result(Self.picked([], notLoaded: 0))
      return
    }
    var top = registrar.viewController
    while let shown = top?.presentedViewController { top = shown }
    guard let top else {
      result(FlutterError(code: "no_window", message: "No window to show the photo picker in", details: nil))
      return
    }
    var configuration = PHPickerConfiguration()
    configuration.filter = .images
    configuration.selectionLimit = limit
    // The photo as it is stored, not one made more compatible (a JPEG).
    configuration.preferredAssetRepresentationMode = .current
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    pending = result
    top.present(picker, animated: true)
    // Swiped away: nothing picked, and the next tap opens it again.
    picker.presentationController?.delegate = self
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    pending?(Self.picked([], notLoaded: 0))
    pending = nil
  }

  /// The answer to `pick`: the copies' paths, and how many picked photos
  /// couldn't be loaded (no picture type, an iCloud-only photo with no
  /// network, a failed copy), which Dart reports (owner, 2026-11-30,
  /// CHAT-65.6 A).
  private static func picked(_ paths: [String], notLoaded: Int) -> [String: Any] {
    ["paths": paths, "notLoaded": notLoaded]
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard let result = pending else { return }
    pending = nil
    // How many were picked, before they are copied: Dart shows a tile for
    // each in the message box, and Send waits for them (owner, 2026-11-30,
    // CHAT-62 A).
    if !results.isEmpty {
      channel.invokeMethod("picked", arguments: results.count)
    }
    let lock = NSLock()
    var paths = [String?](repeating: nil, count: results.count)
    let group = DispatchGroup()
    for (index, item) in results.enumerated() {
      let provider = item.itemProvider
      // The photo's own type: the first the library offers that is a picture
      // file (a Live Photo's bundle is not one; its still is).
      guard let type = provider.registeredTypeIdentifiers.first(where: {
        $0 != UTType.livePhoto.identifier && UTType($0)?.conforms(to: .image) == true
      }) else { continue }
      group.enter()
      provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
        defer { group.leave() }
        // The file is removed once this returns, so it is copied here.
        guard let url else { return }
        let copy = FileManager.default.temporaryDirectory
          .appendingPathComponent("chat_photo_\(UUID().uuidString)")
          .appendingPathExtension(url.pathExtension)
        guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return }
        lock.lock()
        paths[index] = copy.path
        lock.unlock()
      }
    }
    // In the order picked; one that couldn't be read is left out and
    // counted.
    group.notify(queue: .main) {
      let loaded = paths.compactMap { $0 }
      result(Self.picked(loaded, notLoaded: results.count - loaded.count))
    }
  }
}

/// The `chat_image_thumbnail` picture laid on white before it becomes a JPEG,
/// which keeps no alpha: as it is, its transparent areas would come out black
/// and soft edges dark (UNC-33). The Dart path lays a smaller picture on white
/// the same way (normalizeChatImage's JPEG encoder: each channel c at alpha a
/// becomes c·a + 255·(1 − a)), which is Core Graphics' normal blend of the
/// picture over an opaque white context in the picture's own colour space. An
/// opaque picture is returned as it is.
private func laidOnWhite(_ image: CGImage) -> CGImage? {
  switch image.alphaInfo {
  case .none, .noneSkipFirst, .noneSkipLast:
    return image
  default:
    break
  }
  let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
  // Its own RGB colour space keeps its colours as they are; a grey or indexed
  // picture, or one whose space takes no 8-bit context, is drawn into sRGB.
  let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
  for space in [own, CGColorSpace(name: CGColorSpace.sRGB)].compactMap({ $0 }) {
    guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let white = CGColor(colorSpace: space, components: [1, 1, 1, 1]) else { continue }
    context.setFillColor(white)
    context.fill(rect)
    context.draw(image, in: rect)
    return context.makeImage()
  }
  return nil
}

/// A finite UIKit execution allowance, not a perpetual background mode. The
/// Flutter controller checkpoints on pause and saves/interrupts on expiration.
private final class BuddyStreamBackgroundExecution {
  private let channel: FlutterMethodChannel
  private var task: UIBackgroundTaskIdentifier = .invalid
  private var activeStreams = 0
  private var exhausted = false
  private var foregroundObserver: NSObjectProtocol?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "buddy/stream_background", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "updateActiveStreams" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let self else {
        result(FlutterError(code: "stream_background_disposed", message: "Runner disposed", details: nil))
        return
      }
      guard let args = call.arguments as? [String: Any],
            let count = args["activeStreams"] as? Int, count >= 0 else {
        result(FlutterError(code: "invalid_stream_count", message: "Expected a nonnegative stream count", details: nil))
        return
      }
      self.activeStreams = count
      if count == 0 {
        self.endTask()
      } else {
        if UIApplication.shared.applicationState == .active { self.exhausted = false }
        guard !self.exhausted else {
          result(FlutterError(code: "stream_background_expired", message: "iOS background allowance exhausted", details: nil))
          return
        }
        guard self.beginTask() else {
          result(FlutterError(code: "stream_background_unavailable", message: "iOS did not grant background execution", details: nil))
          return
        }
      }
      result(nil)
    }
    foregroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      self.exhausted = false
      if self.activeStreams > 0 && !self.beginTask() { self.expire() }
    }
  }

  private func beginTask() -> Bool {
    if task != .invalid { return true }
    task = UIApplication.shared.beginBackgroundTask(withName: "Finishing replies and pictures") { [weak self] in
      self?.expire()
    }
    return task != .invalid
  }

  private func expire() {
    exhausted = true
    channel.invokeMethod("expired", arguments: nil)
    // UIKit requires prompt release. Pause-time checkpointing is essential:
    // asynchronous Dart work is not guaranteed to finish after this callback.
    endTask()
  }

  private func endTask() {
    guard task != .invalid else { return }
    let identifier = task
    task = .invalid
    UIApplication.shared.endBackgroundTask(identifier)
  }

  deinit {
    channel.setMethodCallHandler(nil)
    if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
    endTask()
  }
}

enum BuddyPrivateStorage {
  static func prepareDataDirectories() throws {
    let manager = FileManager.default
    let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
      appropriateFor: nil, create: false)
    let cache = try manager.url(for: .cachesDirectory, in: .userDomainMask,
      appropriateFor: nil, create: false)
    // These app-owned containers cover history, attachments, recordings, model
    // downloads and staging, including descendants added after launch.
    try excludeContainers([support, cache])
  }

  static func excludeContainers(_ directories: [URL]) throws {
    for var directory in directories {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try directory.setResourceValues(values)
    }
  }

  static func migrateKeys() throws {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "flutter_secure_storage_service",
      kSecAttrSynchronizable as String: false,
      kSecReturnAttributes as String: true,
      kSecReturnData as String: true,
      kSecReturnPersistentRef as String: true,
      kSecMatchLimit as String: kSecMatchLimitAll,
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return }
    guard status == errSecSuccess else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    guard let items = result as? [[String: Any]] else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
    }
    try migrateKeys(in: items)
  }

  static func migrateKeys(
    in items: [[String: Any]],
    update: (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate
  ) throws {
    for item in items {
      guard let account = item[kSecAttrAccount as String] as? String,
        account.hasPrefix("buddy.secret.") else { continue }
      if let accessibility = item[kSecAttrAccessible as String] as? String,
        accessibility == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String) { continue }
      guard let reference = item[kSecValuePersistentRef as String] as? Data,
        let value = item[kSecValueData as String] as? Data else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
      }
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecValuePersistentRef as String: reference,
      ]
      let attributes: [String: Any] = [
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        kSecValueData as String: value,
      ]
      // SecItemUpdate atomically re-saves the same secret with the new policy.
      // Never delete first: a failure or termination leaves the old key usable.
      let status = update(query as CFDictionary, attributes as CFDictionary)
      guard status == errSecSuccess else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
      }
    }
  }
}
