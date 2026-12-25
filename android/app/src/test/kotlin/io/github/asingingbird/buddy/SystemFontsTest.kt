package io.github.asingingbird.buddy

import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class SystemFontsTest {
    private val zhong = 0x4E2D
    private val wen = 0x6587

    @Test
    fun fontsXmlListsNamedFamiliesOnlyWithTheirRegularFont() {
        val xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <familyset version="23">
              <family name="sans-serif">
                <font weight="100" style="normal">Roboto-Regular.ttf
                  <axis tag="wght" stylevalue="100" />
                </font>
                <font weight="400" style="normal">Roboto-Regular.ttf
                  <axis tag="wght" stylevalue="400" />
                </font>
                <font weight="400" style="italic">Roboto-Italic.ttf</font>
              </family>
              <family name="serif">
                <font weight="700" style="normal">NotoSerif-Bold.ttf</font>
              </family>
              <family lang="zh-Hans">
                <font weight="400" style="normal" index="2">NotoSansCJK-Regular.ttc</font>
              </family>
              <family name="cjk-named">
                <font weight="400" style="normal" index="3">NotoSansCJK-Regular.ttc</font>
              </family>
              <alias name="sans-serif-thin" to="sans-serif" weight="100" />
              <alias name="times" to="serif" />
              <alias name="nowhere" to="missing-family" />
              <alias name="serif" to="sans-serif" />
            </familyset>
        """.trimIndent()
        val families = SystemFonts.parseFontsXml(xml.byteInputStream())
        // The aliases are other names of these (REG-263.17 A): not listed.
        assertEquals(
            listOf(
                SystemFonts.Family("sans-serif", SystemFonts.FontFile("Roboto-Regular.ttf", 0)),
                SystemFonts.Family("serif", SystemFonts.FontFile("NotoSerif-Bold.ttf", 0)),
                SystemFonts.Family("cjk-named", SystemFonts.FontFile("NotoSansCJK-Regular.ttc", 3)),
            ),
            families,
        )
    }

    @Test
    fun format4CmapFindsMappedLettersOnly() {
        // 中 (U+4E2D) through U+4E2F map to glyphs 5..7; 文 is not mapped.
        val font = ByteBuffer.wrap(face(0, cmap(3, 1, format4(0x4E2D, 0x4E2F, 5 - 0x4E2D))))
        assertTrue(SystemFonts.hasCodePoints(font, 0, intArrayOf(zhong)))
        assertFalse(SystemFonts.hasCodePoints(font, 0, intArrayOf(zhong, wen)))
        assertFalse(SystemFonts.hasCodePoints(font, 0, intArrayOf('A'.code)))
    }

    @Test
    fun format12CmapIsPreferredAndCoversBeyondTheBmp() {
        val groups = listOf(Triple(0x4E00, 0x9FFF, 10), Triple(0x20000, 0x2A6DF, 30000))
        val font = ByteBuffer.wrap(face(0, cmap(3, 10, format12(groups))))
        assertTrue(SystemFonts.hasCodePoints(font, 0, intArrayOf(zhong, wen, 0x20001)))
        assertFalse(SystemFonts.hasCodePoints(font, 0, intArrayOf('A'.code)))
        assertFalse(SystemFonts.hasCodePoints(font, 0, SystemFonts.latinProbe))
        assertTrue(SystemFonts.hasCodePoints(font, 0, SystemFonts.chineseProbe))
    }

    @Test
    fun theLatinProbeWantsUpperAndLowerCase() {
        val ascii = ByteBuffer.wrap(face(0, cmap(3, 1, format4(0x20, 0x7E, 3))))
        val capitals = ByteBuffer.wrap(face(0, cmap(3, 1, format4('A'.code, 'Z'.code, 3))))
        assertTrue(SystemFonts.hasCodePoints(ascii, 0, SystemFonts.latinProbe))
        assertFalse(SystemFonts.hasCodePoints(ascii, 0, SystemFonts.chineseProbe))
        assertFalse(SystemFonts.hasCodePoints(capitals, 0, SystemFonts.latinProbe))
    }

    @Test
    fun aCollectionIsReadAtTheFamilysIndex() {
        // 'ttcf', version, two faces; the second maps Chinese, the first doesn't.
        val header = 12 + 8
        val first = face(header, cmap(3, 1, format4('A'.code, 'Z'.code, 1)))
        val second = face(header + first.size, cmap(3, 1, format4(0x4E00, 0x9FFF, 1)))
        val ttc = ByteBuffer.allocate(header + first.size + second.size)
            .putInt(0x74746366).putInt(0x00010000).putInt(2)
            .putInt(header).putInt(header + first.size)
            .put(first).put(second)
            .array()
        val font = ByteBuffer.wrap(ttc)
        assertFalse(SystemFonts.hasCodePoints(font, 0, intArrayOf(zhong)))
        assertTrue(SystemFonts.hasCodePoints(font, 1, intArrayOf(zhong, wen)))
        assertFalse(SystemFonts.hasCodePoints(font, 2, intArrayOf(zhong)))
    }

    @Test
    fun realFontsOnThisMachineIfPresent() {
        val cjk = File("/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc")
        val latin = File("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")
        assumeTrue(cjk.canRead() && latin.canRead())
        assertEquals(SystemFonts.Coverage(latin = true, chinese = true), SystemFonts.coverage(cjk, 2))
        assertEquals(SystemFonts.Coverage(latin = true, chinese = false), SystemFonts.coverage(latin, 0))
    }

    /** One font whose only table, cmap, follows its directory; [base] is where it starts in the file. */
    private fun face(base: Int, cmap: ByteArray): ByteArray =
        ByteBuffer.allocate(28 + cmap.size)
            .putInt(0x00010000).putShort(1).putShort(16).putShort(0).putShort(0)
            .putInt(0x636D6170).putInt(0).putInt(base + 28).putInt(cmap.size)
            .put(cmap)
            .array()

    private fun cmap(platform: Int, encoding: Int, subtable: ByteArray): ByteArray =
        ByteBuffer.allocate(12 + subtable.size)
            .putShort(0).putShort(1)
            .putShort(platform.toShort()).putShort(encoding.toShort()).putInt(12)
            .put(subtable)
            .array()

    /** A format 4 subtable: [start]..[end] by [delta], then the closing 0xFFFF segment. */
    private fun format4(start: Int, end: Int, delta: Int): ByteArray {
        val out = ByteArrayOutputStream()
        fun u16(v: Int) { out.write((v shr 8) and 0xFF); out.write(v and 0xFF) }
        u16(4); u16(32); u16(0); u16(4); u16(4); u16(1); u16(0)
        u16(end); u16(0xFFFF); u16(0)
        u16(start); u16(0xFFFF)
        u16(delta and 0xFFFF); u16(1)
        u16(0); u16(0)
        return out.toByteArray()
    }

    private fun format12(groups: List<Triple<Int, Int, Int>>): ByteArray {
        val buffer = ByteBuffer.allocate(16 + 12 * groups.size)
            .putShort(12).putShort(0).putInt(16 + 12 * groups.size).putInt(0).putInt(groups.size)
        for ((start, end, glyph) in groups) buffer.putInt(start).putInt(end).putInt(glyph)
        return buffer.array()
    }
}
