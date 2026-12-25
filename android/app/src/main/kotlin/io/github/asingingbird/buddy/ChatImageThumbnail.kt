package io.github.asingingbird.buddy

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

object ChatImageThumbnail {
    private val worker = Executors.newSingleThreadExecutor()

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "chat_image_thumbnail").setMethodCallHandler { call, result ->
            val path = call.argument<String>("path")
            val dimension = call.argument<Int>("maxDimension")
            val quality = call.argument<Int>("quality")
            if (call.method != "decode" || path == null || dimension == null ||
                dimension !in 1..2048 || quality == null || quality !in 0..100) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            worker.execute {
                try {
                    val bytes = decode(File(path), dimension, quality)
                    Handler(Looper.getMainLooper()).post { result.success(bytes) }
                } catch (error: Exception) {
                    Handler(Looper.getMainLooper()).post {
                        result.error("unsupported_image", error.message, null)
                    }
                }
            }
        }
    }

    private fun decode(file: File, dimension: Int, quality: Int): ByteArray {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        file.inputStream().use { BitmapFactory.decodeStream(it, null, bounds) }
        require(bounds.outWidth > 0 && bounds.outHeight > 0)
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / sample > dimension * 2) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val decoded = file.inputStream().use { BitmapFactory.decodeStream(it, null, options) }
            ?: throw IllegalArgumentException("Unsupported image")
        try {
            val scale = minOf(1f, dimension.toFloat() / max(decoded.width, decoded.height))
            val matrix = Matrix().apply { setScale(scale, scale) }
            when (ExifInterface(file.path).getAttributeInt(
                ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
                ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
                ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
                ExifInterface.ORIENTATION_TRANSPOSE -> {
                    matrix.postRotate(90f)
                    matrix.postScale(-1f, 1f)
                }
                ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
                ExifInterface.ORIENTATION_TRANSVERSE -> {
                    matrix.postRotate(270f)
                    matrix.postScale(-1f, 1f)
                }
                ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            }
            val resized = Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
            try {
                val opaque = laidOnWhite(resized)
                try {
                    return ByteArrayOutputStream().use { output ->
                        check(opaque.compress(Bitmap.CompressFormat.JPEG, quality, output))
                        output.toByteArray()
                    }
                } finally {
                    if (opaque !== resized) opaque.recycle()
                }
            } finally {
                if (resized !== decoded) resized.recycle()
            }
        } finally {
            decoded.recycle()
        }
    }

    /**
     * [bitmap] laid on white, since a JPEG keeps no alpha: compressed as it
     * is, its transparent areas would come out black and soft edges dark
     * (UNC-33). An opaque bitmap is returned as it is. Row by row, so only
     * the opaque copy is added to the memory the pick holds.
     */
    private fun laidOnWhite(bitmap: Bitmap): Bitmap {
        if (!bitmap.hasAlpha()) return bitmap
        val width = bitmap.width
        val opaque = Bitmap.createBitmap(width, bitmap.height, Bitmap.Config.ARGB_8888)
        val row = IntArray(width)
        for (y in 0 until bitmap.height) {
            // Straight (not premultiplied) sRGB colours, as onWhite(Int) takes.
            bitmap.getPixels(row, 0, width, 0, y, width, 1)
            for (x in row.indices) row[x] = onWhite(row[x])
            opaque.setPixels(row, 0, width, 0, y, width, 1)
        }
        opaque.setHasAlpha(false)
        return opaque
    }
}

/**
 * One straight ARGB colour laid on white as the Dart path lays a picture
 * under 10 MiB (lib/features/chat/chat_attachment_policy.dart,
 * normalizeChatImage, whose image 4 JpegEncoder blends onto white): each
 * channel c at alpha a becomes round(c·a + 255·(1 − a)), a = alpha / 255.
 */
internal fun onWhite(argb: Int): Int {
    val alpha = argb ushr 24
    if (alpha == 255) return argb
    val a = alpha / 255.0
    val inverse = 1.0 - a
    fun channel(shift: Int) =
        ((argb shr shift and 0xFF) * a + 255 * inverse).roundToInt().coerceIn(0, 255)
    return (0xFF shl 24) or (channel(16) shl 16) or (channel(8) shl 8) or channel(0)
}
