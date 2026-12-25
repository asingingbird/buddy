package io.github.asingingbird.buddy

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.util.concurrent.Executors
import javax.xml.parsers.DocumentBuilderFactory
import org.w3c.dom.Element

/**
 * `buddy/system_fonts`: the font families Flutter's engine can draw by name
 * here, the named families of the system's font configuration (the engine's
 * font manager reads the same /system/etc/fonts.xml), each with whether its
 * font has Latin and Chinese letters, read from the font file's own character
 * map. Listed on a worker thread (system_fonts.dart).
 */
object SystemFonts {
    private val worker = Executors.newSingleThreadExecutor()

    /** A, Z, a and z: a font with all four draws English text itself. */
    internal val latinProbe = intArrayOf(0x41, 0x5A, 0x61, 0x7A)

    /** 中, 文 and 的: a font with all three draws Chinese text itself. */
    internal val chineseProbe = intArrayOf(0x4E2D, 0x6587, 0x7684)

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "buddy/system_fonts").setMethodCallHandler { call, result ->
            if (call.method != "families") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            worker.execute {
                try {
                    val families = list()
                    Handler(Looper.getMainLooper()).post { result.success(families) }
                } catch (error: Exception) {
                    Handler(Looper.getMainLooper()).post {
                        result.error("unavailable", error.message, null)
                    }
                }
            }
        }
    }

    private fun list(): List<Map<String, Any>> {
        val config = listOf("/system/etc/fonts.xml", "/system/etc/font_fallback.xml")
            .map(::File)
            .firstOrNull { it.canRead() } ?: return emptyList()
        val families = config.inputStream().use(::parseFontsXml)
        val fonts = File("/system/fonts")
        val covered = HashMap<FontFile, Coverage>()
        return families.map { family ->
            val font = family.font
            val covers = if (font == null) Coverage(latin = false, chinese = false)
            else covered.getOrPut(font) {
                try {
                    coverage(File(fonts, font.name), font.index)
                } catch (error: Exception) {
                    Coverage(latin = false, chinese = false)
                }
            }
            mapOf(
                "family" to family.name,
                "hasLatin" to covers.latin,
                "hasChinese" to covers.chinese,
            )
        }
    }

    /** Which of the app's languages a font draws itself. */
    internal data class Coverage(val latin: Boolean, val chinese: Boolean)

    /** [Coverage] of the font at [index] of [file], read once. */
    internal fun coverage(file: File, index: Int): Coverage =
        RandomAccessFile(file, "r").use { raf ->
            val buffer = raf.channel.map(FileChannel.MapMode.READ_ONLY, 0, raf.length())
            Coverage(
                latin = hasCodePoints(buffer, index, latinProbe),
                chinese = hasCodePoints(buffer, index, chineseProbe),
            )
        }

    /** A font of a family: its file under /system/fonts, and its index in a collection. */
    internal data class FontFile(val name: String, val index: Int)

    /** A family the engine resolves by [name], and the font to read its coverage from. */
    internal data class Family(val name: String, val font: FontFile?)

    /**
     * The named families of a fonts.xml. A family's font is its first regular
     * (weight 400, upright) font, else its first. Unnamed families are the
     * system's fallback and are left out, and so are its aliases: other names
     * for a named family (arial, times) or for one weight of it
     * (sans-serif-thin), which would list the same font again (owner,
     * 2026-11-15, REG-263.17 A).
     */
    internal fun parseFontsXml(input: InputStream): List<Family> {
        val factory = DocumentBuilderFactory.newInstance()
        val root = factory.newDocumentBuilder().parse(input).documentElement
        val named = LinkedHashMap<String, FontFile?>()
        val families = root.getElementsByTagName("family")
        for (i in 0 until families.length) {
            val family = families.item(i) as Element
            val name = family.getAttribute("name").trim()
            if (name.isEmpty() || name in named) continue
            val fonts = family.getElementsByTagName("font")
            var first: FontFile? = null
            var regular: FontFile? = null
            for (j in 0 until fonts.length) {
                val font = fonts.item(j) as Element
                // The file name is the element's text; its <axis> children have none.
                val file = font.textContent.trim()
                if (file.isEmpty()) continue
                val entry = FontFile(file, font.getAttribute("index").toIntOrNull() ?: 0)
                if (first == null) first = entry
                val weight = font.getAttribute("weight").ifEmpty { "400" }
                val style = font.getAttribute("style").ifEmpty { "normal" }
                if (regular == null && weight == "400" && style == "normal") regular = entry
            }
            named[name] = regular ?: first
        }
        return named.map { (name, font) -> Family(name, font) }
    }

    /** Whether the font at [index] of [font]'s bytes (a font, or a collection) maps every one of [codePoints]. */
    internal fun hasCodePoints(font: ByteBuffer, index: Int, codePoints: IntArray): Boolean {
        var face = 0
        if (font.getInt(0) == TTCF) {
            if (index >= font.getInt(8)) return false
            face = font.getInt(12 + 4 * index)
        }
        val tables = u16(font, face + 4)
        var cmap = -1
        for (t in 0 until tables) {
            val record = face + 12 + 16 * t
            if (font.getInt(record) == CMAP) cmap = font.getInt(record + 8)
        }
        if (cmap < 0) return false
        val subtable = bestSubtable(font, cmap) ?: return false
        return codePoints.all { glyph(font, subtable, it) != 0 }
    }

    /** The Unicode subtable to read: a full-repertoire one (format 12) before a BMP one (format 4). */
    private fun bestSubtable(font: ByteBuffer, cmap: Int): Int? {
        var bmp: Int? = null
        for (i in 0 until u16(font, cmap + 2)) {
            val record = cmap + 4 + 8 * i
            val platform = u16(font, record)
            val encoding = u16(font, record + 2)
            val unicode = platform == 0 || (platform == 3 && (encoding == 1 || encoding == 10))
            if (!unicode) continue
            val offset = cmap + font.getInt(record + 4)
            when (u16(font, offset)) {
                12 -> return offset
                4 -> if (bmp == null) bmp = offset
            }
        }
        return bmp
    }

    /** The glyph [subtable] (format 4 or 12) maps [codePoint] to; 0 when none. */
    private fun glyph(font: ByteBuffer, subtable: Int, codePoint: Int): Int {
        if (u16(font, subtable) == 12) {
            val groups = font.getInt(subtable + 12)
            for (g in 0 until groups) {
                val group = subtable + 16 + 12 * g
                val start = font.getInt(group)
                if (codePoint in start..font.getInt(group + 4)) {
                    return font.getInt(group + 8) + codePoint - start
                }
            }
            return 0
        }
        if (codePoint > 0xFFFF) return 0
        val segments = u16(font, subtable + 6) / 2
        val ends = subtable + 14
        val starts = ends + 2 * segments + 2
        val deltas = starts + 2 * segments
        val ranges = deltas + 2 * segments
        for (s in 0 until segments) {
            if (codePoint > u16(font, ends + 2 * s)) continue
            if (codePoint < u16(font, starts + 2 * s)) return 0
            val delta = u16(font, deltas + 2 * s)
            val range = u16(font, ranges + 2 * s)
            if (range == 0) return (codePoint + delta) and 0xFFFF
            val at = ranges + 2 * s + range + 2 * (codePoint - u16(font, starts + 2 * s))
            val glyph = u16(font, at)
            return if (glyph == 0) 0 else (glyph + delta) and 0xFFFF
        }
        return 0
    }

    private fun u16(font: ByteBuffer, at: Int): Int = font.getShort(at).toInt() and 0xFFFF

    private const val TTCF = 0x74746366 // 'ttcf'
    private const val CMAP = 0x636D6170 // 'cmap'
}
