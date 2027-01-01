package com.nightowl.ub.night_owl_ub

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.DefaultVideoFrameProcessor
import androidx.media3.effect.FrameDropEffect
import androidx.media3.effect.Presentation
import androidx.media3.effect.RgbMatrix
import androidx.media3.effect.SingleColorLut
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.InAppMp4Muxer
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Makes a chosen video smaller before it is uploaded (channel
 * "night_owl/video"), the Android side of NightOwlVideo in
 * ios/Runner/AppDelegate.swift.
 *
 * - compress {path, matrix?}: the path of a 720p H.264 MP4 of about 2.8 Mbps,
 *   or null when the original should be kept (it could not be read, or did not
 *   get smaller). With a matrix (a photo filter's 4x5 colour matrix, see
 *   lib/core/constants/photo_filters.dart) the colours are changed on the way.
 *   The original is then no substitute, so a failure is an error instead.
 *   Where it was filmed is always left out; such a video is written anew also
 *   when it is small enough.
 * - poster {path}: a small JPEG of an early frame, so grids never download the
 *   video, or null. The path may be an https address.
 */
@OptIn(UnstableApi::class)
class VideoChannel(private val context: Context) {
    private val folder = File(context.cacheDir, "video")
    private val main = Handler(Looper.getMainLooper())
    private val reads = Executors.newSingleThreadExecutor()

    /** Posters over the network: a slow one must not hold up an upload. */
    private val downloads = Executors.newSingleThreadExecutor()
    private val running = HashSet<Transformer>()

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            val path = call.argument<String>("path")
            when {
                path == null -> result.notImplemented()
                call.method == "poster" -> (if (remote(path)) downloads else reads).execute {
                    val jpeg = try {
                        poster(path)
                    } catch (_: Exception) {
                        null
                    }
                    main.post { result.success(jpeg) }
                }
                call.method == "compress" -> {
                    val matrix = call.argument<List<Number>>("matrix")
                    if (matrix != null && matrix.size != 20) {
                        result.error("matrix", "Not a 4x5 colour matrix", null)
                    } else {
                        compress(path, matrix?.map { it.toFloat() }, result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    fun close() {
        running.toList().forEach { it.cancel() }
        running.clear()
        reads.shutdownNow()
        downloads.shutdownNow()
    }

    // ── Smaller ──

    private fun compress(path: String, matrix: List<Float>?, result: MethodChannel.Result) {
        reads.execute {
            sweep()
            val video = try {
                Source(path)
            } catch (_: Exception) {
                null
            }
            main.post {
                if (video == null) failed(matrix, "Cannot read this video", result)
                else if (matrix == null && !video.worthIt) result.success(null)
                else export(video, matrix, result)
            }
        }
    }

    private fun failed(matrix: List<Float>?, message: String?, result: MethodChannel.Result) {
        if (matrix == null) result.success(null) else result.error("export", message, null)
    }

    /**
     * Main thread: Transformer works on the thread that made it. [copy] takes
     * picture and sound over as they are, only to leave out the place.
     */
    private fun export(
        video: Source, matrix: List<Float>?, result: MethodChannel.Result, copy: Boolean = false,
    ) {
        val output = File(folder, "nightowl-${UUID.randomUUID()}.mp4")
        var transformer: Transformer? = null
        var answered = false

        fun finish(message: String?) {
            if (answered) return
            answered = true
            main.removeCallbacksAndMessages(output)
            transformer?.let(running::remove)
            val after = output.length()
            // Without a filter the original stays when it is already as small.
            if (message == null && after > 0 &&
                (matrix != null || video.located || after < video.bytes)
            ) {
                result.success(output.path)
            } else {
                output.delete()
                if (video.located && matrix == null && !copy) {
                    export(video, null, result, copy = true)
                } else {
                    failed(matrix, message ?: "Nothing was written", result)
                }
            }
        }

        try {
            folder.mkdirs()
            val effects = ArrayList<Effect>()
            if (!copy) {
                if (video.frameRate > 45) {
                    effects.add(FrameDropEffect.createDefaultFrameDropEffect(30f))
                }
                video.smaller?.let { (width, height) ->
                    effects.add(
                        Presentation.createForWidthAndHeight(width, height, Presentation.LAYOUT_SCALE_TO_FIT)
                    )
                }
                video.hdr?.let { effects.add(brighter(it)) }
                if (matrix != null) effects.add(Colours(matrix))
            }
            val item = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(File(video.path))))
                .setEffects(Effects(emptyList(), effects))
                .build()
            val made = Transformer.Builder(context)
                .apply {
                    if (copy) return@apply
                    setVideoMimeType(MimeTypes.VIDEO_H264)
                    setAudioMimeType(MimeTypes.AUDIO_AAC)
                }
                .setEncoderFactory(
                    DefaultEncoderFactory.Builder(context)
                        .setRequestedVideoEncoderSettings(
                            VideoEncoderSettings.Builder().setBitrate(VIDEO_BITS).build()
                        )
                        .build()
                )
                // The colours of a filter are the ones Flutter shows in the
                // preview: worked out on the encoded values, not on light.
                .setVideoFrameProcessorFactory(
                    DefaultVideoFrameProcessor.Factory.Builder()
                        .setSdrWorkingColorSpace(DefaultVideoFrameProcessor.WORKING_COLOR_SPACE_ORIGINAL)
                        .build()
                )
                // Writes the index first, so a video starts before it is
                // downloaded whole. Not the place where it was filmed, which
                // would otherwise be taken over from the original.
                .setMuxerFactory(InAppMp4Muxer.Factory { it.clear() })
                .addListener(object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, exportResult: ExportResult) =
                        finish(null)

                    override fun onError(
                        composition: Composition,
                        exportResult: ExportResult,
                        exportException: ExportException,
                    ) = finish(exportException.errorCodeName)
                })
                .build()
            transformer = made
            running.add(made)
            made.start(
                Composition.Builder(EditedMediaItemSequence.Builder(video.tracks).addItem(item).build())
                    // An HDR recording is brought to ordinary colours.
                    .apply {
                        if (!copy) setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
                    }
                    .build(),
                output.path,
            )
            // A little before Dart stops waiting (video_compress.dart).
            main.postAtTime(
                {
                    if (!answered) {
                        made.cancel()
                        finish("Took too long")
                    }
                },
                output,
                android.os.SystemClock.uptimeMillis() +
                    TimeUnit.SECONDS.toMillis(if (matrix == null) 170 else 290),
            )
        } catch (error: Exception) {
            finish(error.javaClass.simpleName)
        }
    }

    /** What has to be known about a video before it is made smaller. */
    private class Source(val path: String) {
        val bytes = File(path).length()
        val tracks: Set<Int>
        val smaller: Pair<Int, Int>?
        val frameRate: Float
        val worthIt: Boolean

        /** Whether it says where it was filmed. */
        val located: Boolean

        /** The kind of HDR (C.COLOR_TRANSFER_...), null for an ordinary video. */
        val hdr: Int?

        init {
            val reader = MediaMetadataRetriever()
            try {
                reader.setDataSource(path)
                fun number(key: Int) = reader.extractMetadata(key)?.toLongOrNull() ?: 0L
                val sound = reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO)
                tracks = setOfNotNull(
                    C.TRACK_TYPE_VIDEO, if (sound == "yes") C.TRACK_TYPE_AUDIO else null,
                )
                var width = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH).toInt()
                var height = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT).toInt()
                require(width > 0 && height > 0) { "No picture" }
                val turned = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION) % 180 != 0L
                if (turned) width = height.also { height = width }
                val scale = min(1280f / max(width, height), 720f / min(width, height))
                smaller = if (scale < 1f) even(width * scale) to even(height * scale) else null
                val seconds = number(MediaMetadataRetriever.METADATA_KEY_DURATION) / 1000f
                val frames =
                    if (android.os.Build.VERSION.SDK_INT >= 28)
                        number(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)
                    else 0L
                frameRate = if (seconds > 0 && frames > 0) frames / seconds else 0f
                hdr = if (android.os.Build.VERSION.SDK_INT >= 30)
                    number(MediaMetadataRetriever.METADATA_KEY_COLOR_TRANSFER).toInt()
                        .takeIf { it == C.COLOR_TRANSFER_ST2084 || it == C.COLOR_TRANSFER_HLG }
                else null
                located = reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_LOCATION) != null
                // Otherwise already small enough for everyone who will watch it.
                worthIt = smaller != null || located || seconds <= 0 ||
                    bytes * 8 / seconds > VIDEO_BITS * 1.25f
            } finally {
                reader.release()
            }
        }

        private fun even(side: Float) = (side / 2).roundToInt().coerceAtLeast(1) * 2
    }

    /**
     * Media3 brings an HDR recording to ordinary colours so that its strongest
     * light still fits, which leaves white paper grey and the whole video dark.
     * This gives everything up to paper the brightness of an ordinary video
     * and presses only the lights above it together.
     */
    private fun brighter(hdr: Int): SingleColorLut {
        val hlg = hdr == C.COLOR_TRANSFER_HLG
        // Paper is 203 nits (ITU-R BT.2408). Media3 makes 500 nits of HDR10
        // full white; its HLG is drawn here as on a screen of 1000 nits.
        val scale = (if (hlg) 1000f else 500f) / 203f
        val press = scale.pow(SHOULDER) - 1
        val last = 32
        // Only the strongest of the three colours decides, so every hue stays.
        val gains = FloatArray(last + 1) {
            val light = (it / last.toFloat()).pow(2.2f)
            val shown = if (hlg) light.pow(1.1177f) else light
            val seen = scale * shown / (1 + press * shown.pow(SHOULDER)).pow(1 / SHOULDER)
            if (it == 0) 0f else 255f / last * (seen / light).pow(1 / 2.2f)
        }
        return SingleColorLut.createFromCube(
            Array(last + 1) { r ->
                Array(last + 1) { g ->
                    IntArray(last + 1) { b ->
                        val gain = gains[maxOf(r, g, b)]
                        Color.rgb(
                            (r * gain).roundToInt(), (g * gain).roundToInt(), (b * gain).roundToInt(),
                        )
                    }
                }
            }
        )
    }

    /** A photo filter; Flutter's last column counts in 0-255. */
    private class Colours(m: List<Float>) : RgbMatrix {
        private val matrix = FloatArray(16).also { to ->
            for (row in 0..2) {
                for (column in 0..2) to[column * 4 + row] = m[row * 5 + column]
                // A video is never see-through, so its alpha is always 1.
                to[12 + row] = m[row * 5 + 3] + m[row * 5 + 4] / 255f
            }
            to[15] = 1f
        }

        override fun getMatrix(presentationTimeUs: Long, useHdr: Boolean) = matrix
    }

    // ── Poster ──

    private fun remote(path: String) = path.startsWith("https://")

    private fun poster(path: String): ByteArray? {
        val reader = MediaMetadataRetriever()
        try {
            // An https address is read in parts, only as far as the frame.
            if (remote(path)) {
                reader.setDataSource(path, HashMap<String, String>())
            } else {
                reader.setDataSource(path)
            }
            val frame = reader.getFrameAtTime(POSTER_US, MediaMetadataRetriever.OPTION_CLOSEST)
                ?: reader.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: return null
            val scale = min(1f, POSTER_SIDE / max(frame.width, frame.height))
            val small = if (scale == 1f) frame else Bitmap.createScaledBitmap(
                frame,
                (frame.width * scale).roundToInt().coerceAtLeast(1),
                (frame.height * scale).roundToInt().coerceAtLeast(1),
                true,
            )
            val out = ByteArrayOutputStream()
            small.compress(Bitmap.CompressFormat.JPEG, 72, out)
            return out.toByteArray()
        } finally {
            reader.release()
        }
    }

    /** Videos that were uploaded, or given up, an earlier day. */
    private fun sweep() {
        val dayAgo = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(1)
        folder.listFiles()?.forEach { if (it.lastModified() < dayAgo) it.delete() }
    }

    companion object {
        const val CHANNEL = "night_owl/video"

        /** With the sound about 2.8 Mbps, what the iPhone side aims for. */
        private const val VIDEO_BITS = 2_600_000
        private const val POSTER_US = 300_000L
        private const val POSTER_SIDE = 480f

        /** How late, and then how firmly, the strong lights of HDR are pressed. */
        private const val SHOULDER = 3f
    }
}
