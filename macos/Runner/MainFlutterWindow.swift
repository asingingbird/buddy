import Cocoa
import Darwin
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var shutdownChannel: FlutterMethodChannel?
  private var isTerminating = false
  private var isAskingToTerminate = false
  private var isAskingToClose = false
  /// Dart allowed the close (or gave no answer in time): the window closes.
  private var isCloseAllowed = false
  /// NSWindow.delegate is weak: the window keeps its delegate.
  private let closeDelegate = MainWindowDelegate()

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // Channel used by applicationShouldTerminate to drive an orderly Dart/DB
    // shutdown before hard-exiting the process.
    shutdownChannel = FlutterMethodChannel(
      name: "app/lifecycle",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    shutdownChannel?.setMethodCallHandler { call, result in
      guard call.method == "exitAfterBackup" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
      DispatchQueue.main.async { NSApplication.shared.terminate(nil) }
    }

    RegisterGeneratedPlugins(registry: flutterViewController)
    HtmlPdfPrinter.register(with: flutterViewController.engine.binaryMessenger)

    // APP-10's 360×480 minimum is Buddy's own area, as the Windows runner
    // reads it (client size); `minSize` would count the title bar
    // (APP-21 line 1).
    self.contentMinSize = NSSize(width: 360, height: 480)

    // The close button asks the delegate's windowShouldClose(_:) and, on
    // macOS 27, never sends performClose(_:) to the window (device check
    // 967), so the close is asked about here.
    self.delegate = closeDelegate

    super.awakeFromNib()

    // Autosave persists the WINDOWED frame (not fullscreen) across launches.
    self.setFrameAutosaveName("BuddyMainWindow")
  }

  /// A scripted or accessibility close (and the close button where it sends
  /// this). Asked here, not by AppKit's performClose(_:), which sounds the
  /// alert when windowShouldClose(_:) answers false.
  override func performClose(_ sender: Any?) {
    if !isCloseAllowed { askToClose() }
  }

  /// The delegate's windowShouldClose(_:), which AppKit asks for every user
  /// close: false until Dart has allowed it.
  fileprivate func allowsClose() -> Bool {
    if isCloseAllowed { return true }
    askToClose()
    return false
  }

  /// Asks Dart as ⌘Q's quit does, keeping the window, and any "Quit Buddy?"
  /// Dart opens in it, until Dart allows the close.
  private func askToClose() {
    guard !isAskingToClose else { return }
    isAskingToClose = true
    askCanShutdown { [weak self] allowed in
      guard let self else { return }
      self.isAskingToClose = false
      guard allowed else { return }
      self.isCloseAllowed = true
      self.close()
    }
  }

  /// The delegate's windowWillClose(_:). Closing Buddy's only window is its
  /// quit, already asked about: the process ends from here, without asking
  /// again (UNC-114) and without waiting for AppKit's last-window terminate,
  /// which then finds this shutdown running.
  fileprivate func quitOnClose() {
    performOrderlyShutdown { _exit(0) }
  }

  /// Only Dart's answer can veto exit: a running backup, restore or wipe, or
  /// other registered work it asks the user about. Startup/recovery and an
  /// unresponsive Dart isolate must not trap the user in an uncloseable
  /// window. Once a shutdown runs (the window's close starts one), a request
  /// is left unanswered: that shutdown ends the process.
  func requestOrderlyShutdown(then completion: @escaping (Bool) -> Void) {
    guard !isTerminating && !isAskingToTerminate else { return }
    isAskingToTerminate = true
    askCanShutdown { [weak self] allowed in
      guard let self else { return }
      self.isAskingToTerminate = false
      guard allowed else {
        completion(false)
        return
      }
      self.performOrderlyShutdown { completion(true) }
    }
  }

  private func askCanShutdown(_ completion: @escaping (Bool) -> Void) {
    var answered = false
    let finishOnce: (Bool) -> Void = { allowed in
      guard !answered else { return }
      answered = true
      completion(allowed)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
      finishOnce(true)
    }
    guard let channel = shutdownChannel else {
      finishOnce(true)
      return
    }
    channel.invokeMethod("canShutdown", arguments: nil) { result in
      // nil, FlutterError and FlutterMethodNotImplemented all fail open.
      finishOnce((result as? Bool) != false)
    }
  }

  private func performOrderlyShutdown(then completion: @escaping () -> Void) {
    guard !isTerminating else { return }
    isTerminating = true

    var didComplete = false
    let finishOnce = {
      guard !didComplete else { return }
      didComplete = true
      completion()
    }

    // Watchdog: never let a stuck Dart/native shutdown block quitting.
    DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
      finishOnce()
    }

    guard let channel = shutdownChannel else {
      finishOnce()
      return
    }

    channel.invokeMethod("performShutdown", arguments: nil) { _ in
      // Any reply (success, error, notImplemented) means Dart is done.
      finishOnce()
    }
  }
}

/// The main window's delegate. AppKit asks windowShouldClose(_:) when the
/// user closes the window, by the close button too, as Flutter's own windows
/// rely on (FlutterWindowController.mm); it posts windowWillClose(_:) for
/// every close.
private final class MainWindowDelegate: NSObject, NSWindowDelegate {
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    (sender as? MainFlutterWindow)?.allowsClose() ?? true
  }

  func windowWillClose(_ notification: Notification) {
    (notification.object as? MainFlutterWindow)?.quitOnClose()
  }
}

