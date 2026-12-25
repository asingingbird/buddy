package android.print

import android.print.HtmlPdfWriter.Companion.PAGE_URL
import android.print.HtmlPdfWriter.Companion.pageRequest
import android.print.HtmlPdfWriter.PageRequest
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * What the share PDF's WebView gets for each request it makes (PLAT-38): the
 * page, streamed from the file Dart wrote, for its own address; an empty 404
 * for any other address on that host, so a relative link in the page reaches
 * no server (loaded as data before, it resolved against nothing); and its own
 * handling for everything else, as before.
 */
class HtmlPdfPageRequestTest {
    @Test fun thePagesOwnAddressIsItsFile() {
        assertEquals(PageRequest.PAGE, pageRequest(PAGE_URL))
        assertEquals("https://appassets.androidplatform.net/buddy-share/page.html", PAGE_URL)
    }

    @Test fun anyOtherAddressOnItsHostIsNotFound() {
        for (url in listOf(
            "https://appassets.androidplatform.net/buddy-share/picture.png",
            "https://appassets.androidplatform.net/favicon.ico",
            "https://APPASSETS.androidplatform.net/buddy-share/page.html",
            "http://appassets.androidplatform.net/buddy-share/page.html",
            "https://appassets.androidplatform.net/buddy-share/page.html?again",
        )) {
            assertEquals(url, PageRequest.NOT_FOUND, pageRequest(url))
        }
    }

    @Test fun everythingElseIsTheWebViewsOwn() {
        for (url in listOf(
            "data:image/png;base64,iVBORw0KGgo=",
            "https://example.com/picture.png",
            "https://appassets.androidplatform.net.example.com/page.html",
            "about:blank",
            "not a url",
        )) {
            assertEquals(url, PageRequest.WEBVIEW, pageRequest(url))
        }
    }
}
