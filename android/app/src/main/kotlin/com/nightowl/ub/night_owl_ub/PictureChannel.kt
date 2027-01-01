package com.nightowl.ub.night_owl_ub

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Makes a chosen photo smaller (channel "night_owl/picture"). The photo picker
 * could do it, but its Android side opens every photo whole (200 megapixels
 * are 800 MB of memory) and leaves pixels out instead of mixing them, so hair
 * and letters come out jagged. An iPhone's picker does it well.
 *
 * - smaller {path, maxWidth?, maxHeight?, quality}: the path of a JPEG in the
 *   app's cache that stands upright, fits into the size and says nothing of the
 *   camera or the place. Null when this is no picture the phone can read.
 */
class PictureChannel(context: Context) {
    private val cache = context.cacheDir
    private val folder = File(cache, "pictures")
    private val main = Handler(Looper.getMainLooper())

    /** One after the other: ten chosen photos must not be open at once. */
    private val work = Executors.newSingleThreadExecutor()

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            val path = call.argument<String>("path")
            if (call.method != "smaller" || path == null) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val width = call.argument<Number>("maxWidth")?.toFloat() ?: Float.MAX_VALUE
            val height = call.argument<Number>("maxHeight")?.toFloat() ?: Float.MAX_VALUE
            val quality = call.argument<Number>("quality")?.toInt() ?: 92
            work.execute {
                val made = try {
                    smaller(path, width, height, quality.coerceIn(1, 100))
                } catch (_: Exception) {
                    null
                } catch (_: OutOfMemoryError) {
                    null
                }
                main.post { result.success(made) }
            }
        }
    }

    fun close() {
        work.shutdownNow()
    }

    private fun smaller(path: String, maxWidth: Float, maxHeight: Float, quality: Int): String {
        var picture = if (Build.VERSION.SDK_INT >= 28) opened(path, maxWidth, maxHeight)
        else openedBefore28(path, maxWidth, maxHeight)
        if (picture.hasAlpha()) picture = onWhite(picture)
        // The brighter copy for HDR screens would only make the file larger.
        if (Build.VERSION.SDK_INT >= 34) picture.gainmap = null
        folder.mkdirs()
        sweep()
        val file = File(folder, "${UUID.randomUUID()}.jpg")
        try {
            file.outputStream().use { picture.compress(Bitmap.CompressFormat.JPEG, quality, it) }
        } catch (error: Exception) {
            file.delete() // A full phone: no half pictures.
            throw error
        }
        // The picker's own copy, in a folder of its own, is not needed any more.
        val original = File(path)
        if (original.startsWith(cache) && original.delete()) {
            original.parentFile?.takeIf { it != cache }?.delete() // Only when empty.
        }
        return file.path
    }

    /** How much smaller a picture of this size has to become; never larger. */
    private fun scale(width: Int, height: Int, maxWidth: Float, maxHeight: Float) =
        min(1f, min(maxWidth / width, maxHeight / height))

    private fun side(length: Int, scale: Float) = (length * scale).roundToInt().coerceAtLeast(1)

    /**
     * How many pixels may become one already while the file is read (1, 2, 4,
     * ...). It saves the memory of very large photos and leaves enough for
     * [mixed] to do the last step well.
     */
    private fun step(from: Int, to: Int): Int {
        var step = 1
        while (from / (step * 2) >= to * 1.5f) step *= 2
        return step
    }

    /** ImageDecoder turns the picture upright itself. */
    @RequiresApi(28)
    private fun opened(path: String, maxWidth: Float, maxHeight: Float): Bitmap {
        var width = 0
        var height = 0
        val large = ImageDecoder.decodeBitmap(ImageDecoder.createSource(File(path))) { decoder, info, _ ->
            val scale = scale(info.size.width, info.size.height, maxWidth, maxHeight)
            width = side(info.size.width, scale)
            height = side(info.size.height, scale)
            decoder.setTargetSampleSize(step(info.size.width, width))
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
        }
        return mixed(large, width, height)
    }

    private fun openedBefore28(path: String, maxWidth: Float, maxHeight: Float): Bitmap {
        val turn = ExifInterface(path)
            .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        val lies = turn >= ExifInterface.ORIENTATION_TRANSPOSE
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, options)
        require(options.outWidth > 0 && options.outHeight > 0) { "Not a picture" }
        val scale = scale(
            options.outWidth, options.outHeight,
            if (lies) maxHeight else maxWidth, if (lies) maxWidth else maxHeight,
        )
        val width = side(options.outWidth, scale)
        val height = side(options.outHeight, scale)
        options.inJustDecodeBounds = false
        options.inSampleSize = step(options.outWidth, width)
        val large = BitmapFactory.decodeFile(path, options) ?: throw IllegalStateException("Unreadable")
        val small = mixed(large, width, height)
        val upright = Matrix()
        when (turn) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> upright.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> upright.postRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> upright.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> upright.apply { postRotate(90f); postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_ROTATE_90 -> upright.postRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> upright.apply { postRotate(270f); postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_ROTATE_270 -> upright.postRotate(270f)
            else -> return small
        }
        return Bitmap.createBitmap(small, 0, 0, small.width, small.height, upright, true)
    }

    /** Halves it while it is more than twice too large, so that no pixel is skipped. */
    private fun mixed(picture: Bitmap, width: Int, height: Int): Bitmap {
        var now = picture
        while (now.width > width || now.height > height) {
            val next = Bitmap.createScaledBitmap(
                now, max(width, (now.width + 1) / 2), max(height, (now.height + 1) / 2), true,
            )
            if (next !== now) now.recycle()
            now = next
        }
        return now
    }

    /** A JPEG has no see-through parts; they would become black. */
    private fun onWhite(picture: Bitmap): Bitmap {
        val ground = Bitmap.createBitmap(picture.width, picture.height, Bitmap.Config.ARGB_8888)
        Canvas(ground).apply {
            drawColor(Color.WHITE)
            drawBitmap(picture, 0f, 0f, null)
        }
        picture.recycle()
        return ground
    }

    /** Photos that were sent, or given up, an earlier day. */
    private fun sweep() {
        val dayAgo = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(1)
        folder.listFiles()?.forEach { if (it.lastModified() < dayAgo) it.delete() }
    }

    companion object {
        const val CHANNEL = "night_owl/picture"
    }
}
