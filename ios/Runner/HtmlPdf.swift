import Flutter
import UIKit
import WebKit

/// Prints a web page to an A4 PDF with WebKit, for the share screen's PDF
/// (lib/features/share/html_pdf.dart). A hidden web view in the app's window
/// lays the page out (WebKit only renders a view that is in a window), and a
/// print renderer splits it into pages with the page's print styles. The
/// page and the PDF are files Dart names, never channel bytes (PLAT-38).
final class HtmlPdfPrinter: NSObject, WKNavigationDelegate {
  /// A4 in points, and the margin around every page.
  private static let paper = CGSize(width: 595.28, height: 841.89)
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
    let window = UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.keyWindow }
      .first
    guard let window else {
      completion(.failure(HtmlPdfError.noWindow))
      return
    }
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
    window.addSubview(printer.webView)
    printer.webView.loadHTMLString(html, baseURL: nil)
  }

  private let webView: WKWebView
  private let output: URL
  private var completion: ((Result<Int, Error>) -> Void)?

  private init(output: URL) {
    webView = WKWebView(
      frame: CGRect(
        x: 0, y: 0, width: Self.paper.width - 2 * Self.margin, height: Self.paper.height))
    webView.isHidden = true
    self.output = output
    super.init()
    webView.navigationDelegate = self
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    // Loaded means its pictures are in, not its fonts (the code font).
    webView.callAsyncJavaScript(
      "await document.fonts.ready", arguments: [:], in: nil, in: .page
    ) { [weak self] _ in self?.render() }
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

  // WebKit's content process ended (it crashed, or iOS ended it for memory
  // under a very large page): no other delegate call comes, so without this
  // the PDF row waited for good with the hidden web view left in the window.
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    finish(.failure(HtmlPdfError.stopped))
  }

  private func render() {
    guard completion != nil else { return }
    let renderer = UIPrintPageRenderer()
    renderer.addPrintFormatter(webView.viewPrintFormatter(), startingAtPageAt: 0)
    let paper = CGRect(origin: .zero, size: Self.paper)
    renderer.setValue(NSValue(cgRect: paper), forKey: "paperRect")
    renderer.setValue(
      NSValue(cgRect: paper.insetBy(dx: Self.margin, dy: Self.margin)), forKey: "printableRect")
    let pages = renderer.numberOfPages
    guard pages > 0 else {
      finish(.failure(HtmlPdfError.notPrinted))
      return
    }
    let data = NSMutableData()
    UIGraphicsBeginPDFContextToData(data, paper, nil)
    renderer.prepare(forDrawingPages: NSRange(location: 0, length: pages))
    for page in 0..<pages {
      UIGraphicsBeginPDFPage()
      renderer.drawPage(at: page, in: UIGraphicsGetPDFContextBounds())
    }
    UIGraphicsEndPDFContext()
    do {
      try (data as Data).write(to: output)
    } catch {
      finish(.failure(error))
      return
    }
    finish(.success(pages))
  }

  private func finish(_ outcome: Result<Int, Error>) {
    webView.removeFromSuperview()
    guard let completion else { return }
    self.completion = nil
    completion(outcome)
  }
}

enum HtmlPdfError: LocalizedError {
  case noWindow
  case notPrinted
  case stopped

  var errorDescription: String? {
    switch self {
    case .noWindow: "There is no window to lay the page out in."
    case .notPrinted: "WebKit did not print the page."
    case .stopped: "WebKit's web content process ended before the PDF was made."
    }
  }
}
