import Flutter
import UIKit

/// Handles files opened INTO Buddy from other apps (Files, iCloud Drive, Mail,
/// AirDrop, the share sheet) via "Open in Buddy". iOS delivers these URLs to
/// the scene delegate; we copy the (security-scoped) file into a temp location
/// the Dart side can read, then hand the path to Flutter over a MethodChannel.
/// A file Buddy doesn't take, or one it can't copy, is reported instead.
class SceneDelegate: FlutterSceneDelegate {
  /// Channel name must match the Dart incoming-file service.
  private static let channelName = "incoming_file"

  /// Copies of files delivered before the Flutter engine/channel is ready
  /// (a cold launch). Kept until Dart requests them with getPendingFile.
  private var pendingFiles = [String]()
  /// Refused or uncopyable files before Dart's first pull, told at that pull.
  private var noticesBeforeDart = [DartMessage]()
  private var dartReady = false
  private var inboxChannel: FlutterMethodChannel?

  /// An `incoming_file` call: `openFile` with a copy's path, `fileRefused`
  /// with the name of a file Buddy doesn't take, or `fileOpenFailed`.
  private typealias DartMessage = (method: String, argument: String?)

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    // The least window Stage Manager keeps on iPadOS (owner, 2026-11-19,
    // MINSIZE-1 A); below it Buddy covers itself with a "Make the window
    // larger" view (minimum_size_gate.dart). Slide Over and Split View keep
    // their own widths, all at least 320 pt.
    (scene as? UIWindowScene)?.sizeRestrictions?.minimumSize =
      CGSize(width: 320, height: 400)
    // Every file of a cold start, as while running (PLAT-44 line 3): opening
    // several at once (AirDrop, Files) brings them all here, as an unordered
    // set; taking the first dropped the others without a word.
    let files = connectionOptions.urlContexts.map(\.url).filter(\.isFileURL)
    for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
      enqueue(url)
    }
    flushPending()
  }

  override func scene(
    _ scene: UIScene,
    openURLContexts URLContexts: Set<UIOpenURLContext>
  ) {
    // File URLs are NOT forwarded to super. FlutterSceneDelegate hands URLs to
    // the Dart router as deep links, so opening a "…/backup.json" in Buddy
    // navigated to it and GoRouter failed with "no routes for location
    // backup.json". Ours arrive over the MethodChannel instead.
    let fileURLs = URLContexts.filter { $0.url.isFileURL }
    let others = URLContexts.subtracting(fileURLs)
    if !others.isEmpty {
      super.scene(scene, openURLContexts: others)
    }
    for ctx in fileURLs {
      enqueue(ctx.url)
    }
  }

  private func enqueue(_ url: URL) {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self else { return }
      let message = self.receive(url)
      DispatchQueue.main.async {
        self.send(message)
      }
    }
  }

  /// Security access and document-provider hydration both cover the full copy.
  private func receive(_ url: URL) -> DartMessage {
    // Any .json or .bs goes to Agents → Import, which decides what it holds
    // (a .bs holding a server goes on to MCP servers).
    let kept = ["bbk", "bs", "json"]
      + IncomingFileCopy.namedExtensions
    // As on desktop, a name whose only dot comes first (".md") has no extension.
    let name = url.lastPathComponent
    let hasStem = (name.lastIndex(of: ".") ?? name.startIndex) > name.startIndex
    guard hasStem, kept.contains(url.pathExtension.lowercased()) else {
      return ("fileRefused", url.lastPathComponent)
    }
    let tmpDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("incoming", isDirectory: true)
    do {
      return try ("openFile", IncomingFileCopy.copy(url, into: tmpDir).path)
    } catch {
      // The domain and code only: a Cocoa file error's description names the
      // file, and release builds keep NSLog in the device log (DATA-40).
      let failure = error as NSError
      NSLog("[incoming_file] copy failed: %@ %ld", failure.domain, failure.code)
      return ("fileOpenFailed", nil)
    }
  }

  /// Sends a message to the Dart side over the MethodChannel. If the Flutter
  /// engine/channel isn't available yet (cold launch), stashes it.
  private func send(_ message: DartMessage) {
    guard dartReady, let channel = inboxChannel else {
      if message.method == "openFile", let path = message.argument {
        pendingFiles.append(path)
      } else {
        noticesBeforeDart.append(message)
      }
      return
    }
    channel.invokeMethod(message.method, arguments: message.argument)
  }

  /// Installs the getPendingFile pull handler, retrying until the launch engine
  /// is available. Each Dart request drains one queued path and marks Dart ready.
  private func flushPending() {
    guard let messenger = flutterRootViewController()?.binaryMessenger else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
        self?.flushPending()
      }
      return
    }
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    inboxChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "getPendingFile", let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.dartReady = true
      let path = self.pendingFiles.isEmpty ? nil : self.pendingFiles.removeFirst()
      result(path)
      let notices = self.noticesBeforeDart
      self.noticesBeforeDart.removeAll()
      for notice in notices {
        self.inboxChannel?.invokeMethod(notice.method, arguments: notice.argument)
      }
    }
  }

  /// The Flutter root view controller for this scene's window.
  private func flutterRootViewController() -> FlutterViewController? {
    let windows = (UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene })
      .flatMap { $0.windows }
    for w in windows {
      if let vc = w.rootViewController as? FlutterViewController {
        return vc
      }
    }
    return nil
  }
}

enum IncomingFileCopy {
  /// Markdown and text skills. One without a front-matter name is named after
  /// its file, so a copy keeps the sender's name in a folder of its own.
  static let namedExtensions = ["md", "markdown", "txt"]
  /// The copies that keep the sender's name: those skills, and a backup,
  /// whose name the Restore page shows (as Android's copies do, DATA-46 line 7).
  static let keptNameExtensions = namedExtensions + ["bbk"]

  static func copy(
    _ url: URL, into directory: URL,
    coordinator: NSFileCoordinator = NSFileCoordinator(filePresenter: nil)
  ) throws -> URL {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let ext = url.pathExtension.lowercased()
    let name = url.lastPathComponent
    let folder: URL? = keptNameExtensions.contains(ext) && isKeptName(name)
      ? directory.appendingPathComponent(UUID().uuidString, isDirectory: true) : nil
    try FileManager.default.createDirectory(
      at: folder ?? directory, withIntermediateDirectories: true)
    let destination = folder?.appendingPathComponent(name)
      ?? directory.appendingPathComponent(UUID().uuidString + "." + ext)
    // What this copy created: its own folder, or the file.
    let created = folder ?? destination
    var succeeded = false
    // An error after the accessor finishes must still discard its output.
    defer {
      if !succeeded {
        try? FileManager.default.removeItem(at: created)
      }
    }
    var coordinationError: NSError?
    var copyError: Error?
    var copied = false
    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
      do {
        // The provider may hydrate or redirect the URL inside this accessor.
        // Both streams must finish before relinquishing coordinated access.
        try stream(readable, to: destination)
        copied = true
      } catch {
        copyError = error
      }
    }
    if let error = coordinationError { copyError = error }
    if let error = copyError {
      throw error
    }
    guard copied else { throw CocoaError(.fileReadUnknown) }
    succeeded = true
    return destination
  }

  /// Whether a copy can keep `name`: one path component other than `..`,
  /// without control characters, within the 255-byte limit, with a stem before
  /// its last dot (Dart reads no extension in `.md`).
  private static func isKeptName(_ name: String) -> Bool {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name != ".." else {
      return false
    }
    return name.utf8.count <= 255
      && !name.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0.value < 0x20 || $0.value == 0x7f }
  }

  private static func stream(_ source: URL, to destination: URL) throws {
    guard let input = InputStream(url: source),
      let output = OutputStream(url: destination, append: false)
    else { throw CocoaError(.fileReadUnknown) }
    input.open()
    output.open()
    defer {
      input.close()
      output.close()
    }
    guard input.streamStatus == .open else {
      throw input.streamError ?? CocoaError(.fileReadUnknown)
    }
    guard output.streamStatus == .open else {
      throw output.streamError ?? CocoaError(.fileWriteUnknown)
    }
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64 * 1024)
    defer { buffer.deallocate() }
    while true {
      let count = input.read(buffer, maxLength: 64 * 1024)
      if count < 0 { throw input.streamError ?? CocoaError(.fileReadUnknown) }
      if count == 0 { break }
      var written = 0
      while written < count {
        let n = output.write(buffer.advanced(by: written), maxLength: count - written)
        if n <= 0 { throw output.streamError ?? CocoaError(.fileWriteUnknown) }
        written += n
      }
    }
  }
}
