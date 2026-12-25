import Cocoa
import FlutterMacOS
import WebKit

/// Prints a web page to an A4 PDF with WebKit, for the share screen's PDF
/// (lib/features/share/html_pdf.dart). WebKit lays the page out with its
/// print styles and splits it into pages. The print runs against an
/// offscreen window, so nothing shows, and asynchronously: run in place, it
/// would hold the main thread WebKit draws its pages on, and never finish.
/// The page and the PDF are files Dart names, never channel bytes (PLAT-38).
final class HtmlPdfPrinter: NSObject, WKNavigationDelegate {
  /// A4 in points, and the margin around every page.
  private static let paper = NSSize(width: 595.28, height: 841.89)
  private static let margin: CGFloat = 40

  /// Printers at work, kept alive until they finish.
  private static var running = Set<HtmlPdfPrinter>()

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "html_pdf", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "print",
        let arguments = call.arguments as? [String: Any],
        let page = arguments["page"] as? String,
        let pdf = arguments["pdf"] as? String
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      HtmlPdfPrinter.print(
        page: URL(fileURLWithPath: page), to: URL(fileURLWithPath: pdf)
      ) { outcome in
        switch outcome {
        case .success(let pages):
          result(["pages": pages])
        case .failure(let error):
          result(
            FlutterError(code: "not_printed", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  /// Prints the UTF-8 web page at `page` to `pdf`, with its page count.
  private static func print(
    page: URL, to pdf: URL, completion: @escaping (Result<Int, Error>) -> Void
  ) {
    let html: String
    do {
      html = try String(contentsOf: page, encoding: .utf8)
    } catch {
      completion(.failure(error))
      return
    }
    let printer = HtmlPdfPrinter(output: pdf)
    running.insert(printer)
    printer.completion = { outcome in
      running.remove(printer)
      completion(outcome)
    }
    printer.webView.loadHTMLString(html, baseURL: nil)
  }

  private let window: NSWindow
  private let webView: WKWebView
  private let output: URL
  private var completion: ((Result<Int, Error>) -> Void)?

  private init(output: URL) {
    let frame = NSRect(
      x: 0, y: 0, width: Self.paper.width - 2 * Self.margin, height: Self.paper.height)
    window = NSWindow(
      contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    webView = WKWebView(frame: frame)
    self.output = output
    super.init()
    window.contentView = webView
    webView.navigationDelegate = self
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    // Loaded means its pictures are in, not its fonts (the code font).
    webView.callAsyncJavaScript(
      "await document.fonts.ready", arguments: [:], in: nil, in: .page
    ) { [weak self] _ in self?.printPage() }
  }

  private func printPage() {
    guard completion != nil else { return }
    let info = NSPrintInfo()
    info.paperSize = Self.paper
    info.topMargin = Self.margin
    info.bottomMargin = Self.margin
    info.leftMargin = Self.margin
    info.rightMargin = Self.margin
    info.horizontalPagination = .fit
    info.verticalPagination = .automatic
    info.isHorizontallyCentered = false
    info.isVerticallyCentered = false
    info.jobDisposition = .save
    info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = output
    let operation = webView.printOperation(with: info)
    operation.showsPrintPanel = false
    operation.showsProgressPanel = false
    operation.view?.frame = webView.bounds
    operation.runModal(
      for: window, delegate: self,
      didRun: #selector(printed(_:success:contextInfo:)), contextInfo: nil)
  }

  func webView(
    _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error
  ) {
    finish(.failure(error))
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    finish(.failure(error))
  }

  // WebKit's content process ended (it crashed, or macOS ended it): no other
  // delegate call comes, so without this the PDF row waited for good.
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    finish(.failure(HtmlPdfError.stopped))
  }

  @objc private func printed(
    _ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?
  ) {
    guard success, let document = CGPDFDocument(output as CFURL), document.numberOfPages > 0
    else {
      finish(.failure(HtmlPdfError.notPrinted))
      return
    }
    finish(.success(document.numberOfPages))
  }

  private func finish(_ outcome: Result<Int, Error>) {
    guard let completion else { return }
    self.completion = nil
    completion(outcome)
  }
}

enum HtmlPdfError: LocalizedError {
  case notPrinted
  case stopped

  var errorDescription: String? {
    switch self {
    case .notPrinted: "WebKit did not print the page."
    case .stopped: "WebKit's web content process ended before the PDF was made."
    }
  }
}
