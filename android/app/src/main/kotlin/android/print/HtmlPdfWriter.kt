package android.print

import android.annotation.TargetApi
import android.content.Context
import android.graphics.pdf.PdfRenderer
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.net.URI
import java.util.concurrent.atomic.AtomicReference

/**
 * Prints a web page to an A4 PDF with the system WebView, for the share
 * screen's PDF (lib/features/share/html_pdf.dart). The WebView lays the page
 * out with its print styles, and its print adapter writes the pages straight
 * to a file, with no print dialog.
 *
 * The page and the PDF are files Dart names, never channel bytes (PLAT-38):
 * a share with many pictures is a page of a hundred MB or more, which as a
 * channel argument (and the PDF as a reply) Flutter's codec copied whole into
 * the Java heap, and its OutOfMemoryError ended Buddy. The WebView reads the
 * page as a stream, answered for its own address ([PAGE_URL]), and the print
 * adapter writes the PDF to its file, which Dart reads.
 *
 * In package android.print because the adapter's layout and write callbacks
 * can only be made from inside it.
 */
class HtmlPdfWriter(private val context: Context) {
    /** Called once, on the main thread, with the PDF's page count, or why there is none. */
    fun interface Done {
        fun done(pages: Int, error: String?)
    }

    /** Prints [page], a UTF-8 web page, to [pdf]. */
    fun print(page: File, pdf: File, done: Done) {
        val stream = AtomicReference<InputStream?>(
            try {
                FileInputStream(page)
            } catch (e: Exception) {
                done.done(0, e.message ?: "The page could not be read.")
                return
            },
        )
        val webView = WebView(context)
        running.add(webView)
        var finished = false
        val finish = Done { pages, error ->
            if (finished) return@Done
            finished = true
            running.remove(webView)
            runCatching { stream.getAndSet(null)?.close() }
            webView.destroy()
            done.done(pages, error)
        }
        // Only to ask whether its fonts have loaded: the page has no script.
        webView.settings.javaScriptEnabled = true
        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView,
                request: WebResourceRequest,
            ): WebResourceResponse? = when (pageRequest(request.url.toString())) {
                PageRequest.PAGE -> stream.getAndSet(null)
                    ?.let { WebResourceResponse("text/html", "utf-8", it) }
                    ?: notFound()
                PageRequest.NOT_FOUND -> notFound()
                PageRequest.WEBVIEW -> null
            }

            override fun onPageFinished(view: WebView, url: String?) {
                whenFontsLoaded(view, FONT_CHECKS) { write(view, pdf, finish) }
            }

            // Without this, a renderer that crashes or that Android ends for
            // memory (a very large page) takes Buddy down with it. Its
            // WebView can't be used again: finish destroys it.
            @TargetApi(Build.VERSION_CODES.O)
            override fun onRenderProcessGone(
                view: WebView,
                detail: RenderProcessGoneDetail,
            ): Boolean {
                finish.done(0, "The web engine stopped before the PDF was made.")
                return true
            }
        }
        webView.loadUrl(PAGE_URL)
    }

    /** Loaded means its pictures are in, not its fonts (the code font). */
    private fun whenFontsLoaded(view: WebView, checksLeft: Int, then: () -> Unit) {
        if (view !in running) return
        view.evaluateJavascript("document.fonts.status") { status ->
            if (status == "\"loaded\"" || checksLeft <= 0) {
                then()
            } else {
                Handler(Looper.getMainLooper()).postDelayed(
                    { whenFontsLoaded(view, checksLeft - 1, then) },
                    FONT_CHECK_MILLIS,
                )
            }
        }
    }

    private fun write(view: WebView, target: File, done: Done) {
        if (view !in running) return
        var output: ParcelFileDescriptor? = null
        var finished = false
        fun finish(result: Result<Int>) {
            if (finished) return
            finished = true
            val cleanup = runCatching { output?.close() }
            val outcome = cleanup.fold({ result }, { Result.failure(it) })
            outcome.fold(
                { count -> done.done(count, null) },
                { done.done(0, it.message ?: it.toString()) },
            )
        }
        runCatching {
            val adapter = view.createPrintDocumentAdapter("Buddy")
            val attributes = PrintAttributes.Builder()
                .setMediaSize(PrintAttributes.MediaSize.ISO_A4)
                .setResolution(PrintAttributes.Resolution("pdf", "pdf", DPI, DPI))
                .setMinMargins(PrintAttributes.Margins(MARGIN, MARGIN, MARGIN, MARGIN))
                .build()
            adapter.onLayout(
                null,
                attributes,
                null,
                object : PrintDocumentAdapter.LayoutResultCallback() {
                    override fun onLayoutFinished(info: PrintDocumentInfo, changed: Boolean) {
                        runCatching {
                            val descriptor = ParcelFileDescriptor.open(
                                target,
                                ParcelFileDescriptor.MODE_READ_WRITE or
                                    ParcelFileDescriptor.MODE_CREATE or
                                    ParcelFileDescriptor.MODE_TRUNCATE,
                            )
                            output = descriptor
                            adapter.onWrite(
                                arrayOf(PageRange.ALL_PAGES),
                                descriptor,
                                CancellationSignal(),
                                object : PrintDocumentAdapter.WriteResultCallback() {
                                    override fun onWriteFinished(pages: Array<PageRange>) {
                                        finish(runCatching { pageCount(target) })
                                    }

                                    override fun onWriteFailed(error: CharSequence?) {
                                        finish(Result.failure(IllegalStateException(
                                            error?.toString() ?: "The page was not written.",
                                        )))
                                    }

                                    override fun onWriteCancelled() {
                                        finish(Result.failure(IllegalStateException("Writing was cancelled.")))
                                    }
                                },
                            )
                        }.onFailure { finish(Result.failure(it)) }
                    }

                    override fun onLayoutFailed(error: CharSequence?) {
                        finish(Result.failure(IllegalStateException(
                            error?.toString() ?: "The page was not laid out.",
                        )))
                    }

                    override fun onLayoutCancelled() {
                        finish(Result.failure(IllegalStateException("Layout was cancelled.")))
                    }
                },
                null,
            )
        }.onFailure { finish(Result.failure(it)) }
    }

    private fun pageCount(file: File): Int =
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
            PdfRenderer(fd).use { it.pageCount }
        }

    /** An empty 404: what a request the page must not make gets. */
    private fun notFound() = WebResourceResponse(
        "text/plain",
        "utf-8",
        404,
        "Not Found",
        emptyMap(),
        ByteArrayInputStream(ByteArray(0)),
    )

    internal companion object {
        /**
         * The page's own address, answered from its file: an unused domain
         * Android reserves for an app to answer itself (WebViewAssetLoader's
         * default). Every request to it is answered here, so none leaves the
         * device.
         */
        const val PAGE_HOST = "appassets.androidplatform.net"
        const val PAGE_URL = "https://$PAGE_HOST/buddy-share/page.html"

        /**
         * What the WebView gets for a request to [url]: the page for its own
         * address, an empty 404 for any other on that host (a relative link
         * in the page, which before resolved against nothing), and its own
         * handling for the rest, as when the page was loaded as data (the
         * page's pictures and font are data: URLs, and a remote picture is a
         * link, never a request).
         */
        fun pageRequest(url: String): PageRequest = when {
            url == PAGE_URL -> PageRequest.PAGE
            runCatching { URI(url).host }.getOrNull().equals(PAGE_HOST, ignoreCase = true) ->
                PageRequest.NOT_FOUND
            else -> PageRequest.WEBVIEW
        }

        /**
         * The margin around every page: 40 points. The WebView reads margins
         * as dots at the print resolution rather than thousandths of an inch
         * (556 printed as 47 mm), so it is given in 300ths of an inch. A
         * higher resolution, where the two agree, never finished printing.
         */
        const val MARGIN = 167
        const val DPI = 300

        const val FONT_CHECKS = 40
        const val FONT_CHECK_MILLIS = 50L

        /** Web views at work, kept alive until they finish. */
        private val running = mutableSetOf<WebView>()
    }

    enum class PageRequest { PAGE, NOT_FOUND, WEBVIEW }
}
