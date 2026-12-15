package com.nightowl.ub.night_owl_ub

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.media.ThumbnailUtils
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.MediaStore
import android.provider.MediaStore.Files.FileColumns
import android.provider.Settings
import android.util.Size
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.InputStream
import java.util.concurrent.Executor
import java.util.concurrent.LinkedBlockingDeque
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The phone's photos and videos inside the app (channel "night_owl/gallery"),
 * newest first, for the new post, story and reel screens
 * (lib/core/services/device_gallery.dart).
 *
 * - access: "full", "limited" (Android 14+, only the photos the person let the
 *   app see) or "denied". Never shows a dialog.
 * - request: the same after the system's permission dialog, or "blocked" when
 *   Android no longer shows it. With "limited" it opens the photo choice again.
 * - settings: opens this app's page in the phone's settings.
 * - albums {kind}: [{id, name, count, cover: <item>}], latest first.
 * - items {kind, album, offset, limit}: [{id, video, mime, ms, bytes, modified}].
 * - thumbnail {id, video, width, height}: JPEG bytes filling that size.
 * - file {id, video, maxSide}: {path, video}, a copy in the app's cache. A
 *   photo becomes an upright JPEG no longer than maxSide without EXIF (so
 *   without the place it was taken); a video is copied as it is.
 *
 * kind is "all", "images" or "videos"; ids are strings. Nothing here leaves the
 * phone: only what the person chooses is copied, and only publishing uploads it.
 */
class GalleryChannel(private val activity: Activity) {
    private val resolver = activity.applicationContext.contentResolver
    private val copies = File(activity.cacheDir, "gallery")
    private val main = Handler(Looper.getMainLooper())
    private val reads = pool(1, newestFirst = false)

    // The tiles on screen come before the ones already scrolled past.
    private val thumbnails = pool(4, newestFirst = true)

    private var asking: MethodChannel.Result? = null
    private var askedAt = 0L
    private var swept = false

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "access" -> result.success(access())
                "request" -> request(result)
                "settings" -> {
                    openSettings()
                    result.success(null)
                }
                "albums" -> answer(reads, result) { albums(kind(call)) }
                "items" -> answer(reads, result) {
                    sweep()
                    items(
                        kind(call),
                        call.argument<String>("album"),
                        call.argument<Int>("offset") ?: 0,
                        call.argument<Int>("limit") ?: 100,
                    )
                }
                "thumbnail" -> answer(thumbnails, result) {
                    thumbnail(
                        id(call),
                        call.argument<Boolean>("video") == true,
                        (call.argument<Int>("width") ?: 240).coerceIn(48, 640),
                        (call.argument<Int>("height") ?: 240).coerceIn(48, 640),
                    )
                }
                "file" -> answer(reads, result) {
                    val video = call.argument<Boolean>("video") == true
                    val file = if (video) videoCopy(id(call))
                    else photoCopy(id(call), (call.argument<Int>("maxSide") ?: 1440).coerceIn(320, 4096))
                    mapOf("path" to file.path, "video" to video)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** The answer to [request]; false when the question was not ours. */
    fun onPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val result = asking ?: return true
        asking = null
        val access = access()
        // No dialog was on screen: Android answers at once after two refusals.
        // (An empty answer only means that another question was open.)
        val silent = SystemClock.elapsedRealtime() - askedAt < DIALOG_MS && grantResults.isNotEmpty()
        result.success(if (access == "denied" && silent) "blocked" else access)
        return true
    }

    fun close() {
        asking = null
        reads.shutdownNow()
        thumbnails.shutdownNow()
    }

    // ── Permission ──

    private fun granted(permission: String) =
        activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun access(): String = when {
        Build.VERSION.SDK_INT < 33 ->
            if (granted(Manifest.permission.READ_EXTERNAL_STORAGE)) "full" else "denied"
        granted(Manifest.permission.READ_MEDIA_IMAGES) ||
            granted(Manifest.permission.READ_MEDIA_VIDEO) -> "full"
        Build.VERSION.SDK_INT >= 34 &&
            granted(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) -> "limited"
        else -> "denied"
    }

    private fun request(result: MethodChannel.Result) {
        asking?.success(access())
        asking = result
        askedAt = SystemClock.elapsedRealtime()
        activity.requestPermissions(
            when {
                Build.VERSION.SDK_INT >= 34 -> arrayOf(
                    Manifest.permission.READ_MEDIA_IMAGES,
                    Manifest.permission.READ_MEDIA_VIDEO,
                    Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
                )
                Build.VERSION.SDK_INT >= 33 -> arrayOf(
                    Manifest.permission.READ_MEDIA_IMAGES,
                    Manifest.permission.READ_MEDIA_VIDEO,
                )
                else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
            },
            REQUEST_CODE,
        )
    }

    private fun openSettings() {
        try {
            activity.startActivity(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", activity.packageName, null),
                )
            )
        } catch (_: Exception) {
            // No settings page on this phone: the system picker still works.
        }
    }

    // ── Lists ──

    private fun where(kind: String, album: String?): Pair<String, Array<String>?> {
        val types = when (kind) {
            "images" -> "${FileColumns.MEDIA_TYPE_IMAGE}"
            "videos" -> "${FileColumns.MEDIA_TYPE_VIDEO}"
            else -> "${FileColumns.MEDIA_TYPE_IMAGE},${FileColumns.MEDIA_TYPE_VIDEO}"
        }
        val media = "media_type IN ($types) AND _size>0"
        return if (album == null) media to null else "$media AND bucket_id=?" to arrayOf(album)
    }

    private fun items(kind: String, album: String?, offset: Int, limit: Int): List<Map<String, Any?>> {
        val (selection, args) = where(kind, album)
        val found = ArrayList<Map<String, Any?>>(limit)
        val rows = resolver.query(FILES, ITEM_COLUMNS, selection, args, NEWEST)
            ?: throw IllegalStateException("MediaStore gave no answer")
        rows.use {
            if (it.moveToPosition(offset)) {
                do {
                    found.add(
                        item(it.getLong(0), it.getInt(1), it.getString(2), it.getLong(3), it.getLong(4), it.getLong(5))
                    )
                } while (found.size < limit && it.moveToNext())
            }
        }
        return found
    }

    private fun item(id: Long, type: Int, mime: String?, ms: Long, bytes: Long, modified: Long) = mapOf(
        "id" to id.toString(),
        "video" to (type == FileColumns.MEDIA_TYPE_VIDEO),
        "mime" to mime.orEmpty(),
        "ms" to ms,
        "bytes" to bytes,
        "modified" to modified,
    )

    private fun albums(kind: String): List<Map<String, Any?>> {
        class Album(val name: String, val cover: Map<String, Any?>, var count: Int = 0)

        val (selection, args) = where(kind, null)
        val found = LinkedHashMap<String, Album>()
        val rows = resolver.query(
            FILES, ITEM_COLUMNS + arrayOf("bucket_id", "bucket_display_name"), selection, args, NEWEST,
        ) ?: throw IllegalStateException("MediaStore gave no answer")
        rows.use {
            while (it.moveToNext()) {
                val id = it.getString(6) ?: continue
                val album = found.getOrPut(id) {
                    Album(
                        it.getString(7).orEmpty(),
                        item(it.getLong(0), it.getInt(1), it.getString(2), it.getLong(3), it.getLong(4), it.getLong(5)),
                    )
                }
                album.count++
            }
        }
        return found.map { (id, album) ->
            mapOf("id" to id, "name" to album.name, "count" to album.count, "cover" to album.cover)
        }
    }

    // ── Pictures ──

    private fun uri(id: Long, video: Boolean): Uri = ContentUris.withAppendedId(
        if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        else MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
        id,
    )

    private fun thumbnail(id: Long, video: Boolean, width: Int, height: Int): ByteArray? {
        val loaded = if (Build.VERSION.SDK_INT >= 29) {
            resolver.loadThumbnail(uri(id, video), Size(width, height), null)
        } else {
            oldThumbnail(id, video) ?: return null
        }
        val tile = ThumbnailUtils.extractThumbnail(loaded, width, height)
        val out = ByteArrayOutputStream()
        tile.compress(Bitmap.CompressFormat.JPEG, 82, out)
        return out.toByteArray()
    }

    @Suppress("DEPRECATION")
    private fun oldThumbnail(id: Long, video: Boolean): Bitmap? {
        if (video) {
            return MediaStore.Video.Thumbnails.getThumbnail(
                resolver, id, MediaStore.Video.Thumbnails.MINI_KIND, null,
            )
        }
        val picture = MediaStore.Images.Thumbnails.getThumbnail(
            resolver, id, MediaStore.Images.Thumbnails.MINI_KIND, null,
        ) ?: return null
        val degrees = resolver.query(uri(id, false), arrayOf("orientation"), null, null, null)
            ?.use { if (it.moveToFirst()) it.getInt(0) else 0 } ?: 0
        return turned(picture, degrees, 1f)
    }

    private fun photoCopy(id: Long, maxSide: Int): File {
        val source = uri(id, false)
        var picture = if (Build.VERSION.SDK_INT >= 28) decode(source, maxSide)
        else oldDecode(source, maxSide)
        // An HDR photo's extra layer would only make the JPEG larger.
        if (Build.VERSION.SDK_INT >= 34 && picture.hasGainmap()) picture.gainmap = null
        if (picture.hasAlpha()) {
            // JPEG has no transparency: show white through it, not black.
            val flat = Bitmap.createBitmap(picture.width, picture.height, Bitmap.Config.ARGB_8888)
            Canvas(flat).apply {
                drawColor(Color.WHITE)
                drawBitmap(picture, 0f, 0f, null)
            }
            picture = flat
        }
        return copy(id, "jpg") { picture.compress(Bitmap.CompressFormat.JPEG, 90, it) }
    }

    @RequiresApi(28)
    private fun decode(source: Uri, maxSide: Int): Bitmap =
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(resolver, source)) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            // A cut-off file still shows the part that is there.
            decoder.setOnPartialImageListener { true }
            val longest = max(info.size.width, info.size.height)
            if (longest > maxSide) {
                val scale = maxSide.toFloat() / longest
                decoder.setTargetSize(
                    (info.size.width * scale).roundToInt().coerceAtLeast(1),
                    (info.size.height * scale).roundToInt().coerceAtLeast(1),
                )
            }
        }

    private fun oldDecode(source: Uri, maxSide: Int): Bitmap {
        val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        open(source).use { BitmapFactory.decodeStream(it, null, size) }
        var sample = 1
        while (max(size.outWidth, size.outHeight) / (sample * 2) >= maxSide) sample *= 2
        val picture = open(source).use {
            BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = sample })
        } ?: throw IllegalArgumentException("Not a picture")
        val orientation = open(source).use {
            ExifInterface(it)
                .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        }
        val degrees = when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> 90
            ExifInterface.ORIENTATION_ROTATE_180 -> 180
            ExifInterface.ORIENTATION_ROTATE_270 -> 270
            else -> 0
        }
        return turned(picture, degrees, min(1f, maxSide.toFloat() / max(picture.width, picture.height)))
    }

    private fun turned(picture: Bitmap, degrees: Int, scale: Float): Bitmap {
        if (degrees == 0 && scale == 1f) return picture
        val matrix = Matrix().apply {
            postScale(scale, scale)
            postRotate(degrees.toFloat())
        }
        return Bitmap.createBitmap(picture, 0, 0, picture.width, picture.height, matrix, true)
    }

    private fun videoCopy(id: Long): File {
        val source = uri(id, true)
        val extension = when (resolver.getType(source)) {
            "video/quicktime" -> "mov"
            "video/webm" -> "webm"
            "video/x-m4v" -> "m4v"
            "video/3gpp" -> "3gp"
            "video/x-matroska" -> "mkv"
            else -> "mp4"
        }
        return copy(id, extension) { out -> open(source).use { it.copyTo(out, 256 * 1024) } }
    }

    private fun open(source: Uri): InputStream =
        resolver.openInputStream(source) ?: throw FileNotFoundException(source.toString())

    private fun copy(id: Long, extension: String, write: (FileOutputStream) -> Unit): File {
        copies.mkdirs()
        val file = File(copies, "${id}_${SystemClock.elapsedRealtimeNanos()}.$extension")
        try {
            FileOutputStream(file).use(write)
        } catch (error: Throwable) {
            file.delete()
            throw error
        }
        return file
    }

    /** Copies from drafts of an earlier day are no longer needed. */
    private fun sweep() {
        if (swept) return
        swept = true
        val dayAgo = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(1)
        copies.listFiles()?.forEach { if (it.lastModified() < dayAgo) it.delete() }
    }

    // ── Channel ──

    private fun kind(call: MethodCall) = call.argument<String>("kind") ?: "all"

    private fun id(call: MethodCall): Long =
        call.argument<String>("id")?.toLongOrNull() ?: throw IllegalArgumentException("id")

    /** Runs [block] on [on] and answers on the main thread. */
    private fun answer(on: Executor, result: MethodChannel.Result, block: () -> Any?) {
        on.execute {
            val reply: () -> Unit = try {
                val value = block();
                { result.success(value) }
            } catch (error: Exception) {
                { result.error("gallery", error.javaClass.simpleName, null) }
            } catch (_: OutOfMemoryError) {
                { result.error("gallery", "OutOfMemoryError", null) }
            }
            main.post(reply)
        }
    }

    private fun pool(threads: Int, newestFirst: Boolean): ThreadPoolExecutor {
        val waiting = if (newestFirst) object : LinkedBlockingDeque<Runnable>() {
            override fun offer(e: Runnable) = offerFirst(e)
        } else LinkedBlockingDeque<Runnable>()
        return ThreadPoolExecutor(threads, threads, 20, TimeUnit.SECONDS, waiting)
            .apply { allowCoreThreadTimeOut(true) }
    }

    companion object {
        const val CHANNEL = "night_owl/gallery"
        private const val REQUEST_CODE = 0x4E47

        /** Faster than a person can read and answer the permission dialog. */
        private const val DIALOG_MS = 400L
        private const val NEWEST = "date_added DESC, _id DESC"
        private val FILES: Uri = MediaStore.Files.getContentUri("external")
        private val ITEM_COLUMNS =
            arrayOf("_id", "media_type", "mime_type", "duration", "_size", "date_modified")
    }
}
