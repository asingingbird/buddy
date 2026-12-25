package io.github.asingingbird.buddy

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * A JPEG keeps no alpha, so a picked picture still over 10 MiB is laid on
 * white before ChatImageThumbnail compresses it, as the Dart path's encoder
 * does (image 4's JpegEncoder: each straight channel c at alpha a becomes
 * round(c·a + 255·(1 − a)), a = alpha / 255; UNC-33). Each case is
 * ARGB in, the opaque ARGB out.
 */
class ChatImageThumbnailTest {
    private fun assertOnWhite(expected: Long, argb: Long) =
        assertEquals("%08X".format(expected), "%08X".format(onWhite(argb.toInt())))

    @Test
    fun aTransparentPixelComesOutWhiteNotBlack() {
        assertOnWhite(0xFFFFFFFF, 0x00000000)
        assertOnWhite(0xFFFFFFFF, 0x00FF0000)
        assertOnWhite(0xFFFFFFFF, 0x01FFFFFF)
    }

    @Test
    fun aSoftEdgeIsBlendedOntoWhiteAsTheDartPathDoes() {
        assertOnWhite(0xFFFF7F7F, 0x80FF0000)
        assertOnWhite(0xFFBFBFBF, 0x40000000)
        assertOnWhite(0xFFAAB2BA, 0x64253A4F)
        assertOnWhite(0xFF658CB2, 0xC0336699)
        assertOnWhite(0xFF010101, 0xFE000000)
    }

    @Test
    fun anOpaquePixelIsKeptAsItIs() {
        assertOnWhite(0xFF123456, 0xFF123456)
        assertOnWhite(0xFF000000, 0xFF000000)
    }
}
