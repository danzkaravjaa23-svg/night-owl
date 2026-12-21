package com.nightowl.ub.night_owl_ub

import android.graphics.Matrix
import android.opengl.GLES20
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin
import com.cloudwebrtc.webrtc.utils.EglUtils
import com.cloudwebrtc.webrtc.video.LocalVideoTrack
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.webrtc.EglBase
import org.webrtc.GlRectDrawer
import org.webrtc.GlShader
import org.webrtc.GlTextureFrameBuffer
import org.webrtc.GlUtil
import org.webrtc.TextureBufferImpl
import org.webrtc.ThreadUtils
import org.webrtc.VideoFrame
import org.webrtc.VideoFrameDrawer
import org.webrtc.YuvConverter
import java.util.concurrent.CountDownLatch
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Filters for the own camera in a video call (channel
 * "night_owl/video_filter"), the Android side of
 * ios/Runner/NightOwlVideoFilter.m. The frames are changed before they are
 * shown or sent, so both people see the same picture.
 *
 * - set {trackId, filter}: puts a filter on the camera track, or takes it off
 *   when the name is empty or not known. False when the track is not there.
 * - nextFrame {trackId}: true once the camera track delivers its next frame
 *   (after a camera switch, the other camera's first), or after 1 s without
 *   one. False when the track is not there.
 */
class CallVideoFilter {
    /** The filter of each camera track, by track id. Main thread only. */
    private val painters = HashMap<String, FramePainter>()
    private val main = Handler(Looper.getMainLooper())

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            val trackId = call.argument<String>("trackId")
            if (trackId.isNullOrEmpty()) {
                result.notImplemented()
            } else when (call.method) {
                "set" -> result.success(set(trackId, call.argument<String>("filter").orEmpty()))
                "nextFrame" -> nextFrame(trackId, result)
                else -> result.notImplemented()
            }
        }
    }

    private fun nextFrame(trackId: String, result: MethodChannel.Result) {
        val track = track(trackId) ?: return result.success(false)
        val watcher = object : LocalVideoTrack.ExternalVideoFrameProcessing, Runnable {
            var answered = false

            // On the camera's thread, which goes through the list of processors
            // while it calls them: this one is taken off on the main thread.
            override fun onFrame(frame: VideoFrame): VideoFrame {
                main.post(this)
                return frame
            }

            override fun run() {
                if (answered) return
                answered = true
                track.removeProcessor(this)
                result.success(true)
            }
        }
        track.addProcessor(watcher)
        main.postDelayed(watcher, 1_000)
    }

    fun close() {
        painters.values.forEach(FramePainter::close)
        painters.clear()
    }

    private fun set(trackId: String, filter: String): Boolean {
        // Tracks that are gone (camera turned off, flipped, call over) take
        // their filters with them.
        painters.keys.filter { track(it) == null }.forEach { painters.remove(it)?.close() }
        val track = track(trackId) ?: return false
        val look = Look.named[filter]
        if (look == null) {
            painters.remove(trackId)?.let {
                track.removeProcessor(it)
                it.close()
            }
            return true
        }
        painters[trackId]?.let { it.look = look }
            ?: FramePainter(look).also {
                painters[trackId] = it
                track.addProcessor(it)
            }
        return true
    }

    private fun track(id: String): LocalVideoTrack? = try {
        FlutterWebRTCPlugin.sharedSingleton?.getLocalTrack(id) as? LocalVideoTrack
    } catch (_: RuntimeException) {
        null // flutter_webrtc is not running.
    }

    companion object {
        const val CHANNEL = "night_owl/video_filter"
    }
}

/**
 * One filter, with the numbers of the iPhone side. They work on the values
 * that are stored in a picture, like the photo filters (photo_filters.dart):
 * a call from a dark place keeps what can be seen in its shadows.
 */
internal class Look(
    saturation: Float = 1f,
    brightness: Float = 0f,
    contrast: Float = 1f,
    red: Float = 1f,
    green: Float = 1f,
    blue: Float = 1f,
    /** Mixes a blurred copy into the picture and lets bright areas glow. */
    val soft: Boolean = false,
    /** Old instant film: fewer colours, warm light, cool and faded shadows. */
    val film: Boolean = false,
) {
    /** What each colour becomes, column by column. */
    val mixer = FloatArray(9)

    /** What is added to each colour. */
    val lift = FloatArray(3)

    init {
        val gains = floatArrayOf(red, green, blue)
        val grey = floatArrayOf(0.2126f, 0.7152f, 0.0722f)
        for (to in 0..2) {
            for (from in 0..2) {
                val own = if (from == to) saturation else 0f
                mixer[from * 3 + to] =
                    gains[to] * contrast * (own + (1 - saturation) * grey[from])
            }
            lift[to] = gains[to] * (0.5f - 0.5f * contrast + brightness)
        }
    }

    companion object {
        val named = mapOf(
            "glam" to Look(1.06f, 0.02f, 1.02f, 1.04f, 1f, 0.96f, soft = true),
            "warm" to Look(1.1f, 0f, 1f, 1.07f, 1.01f, 0.92f),
            "cool" to Look(1.05f, 0f, 1f, 0.93f, 1f, 1.07f),
            "vivid" to Look(1.35f, 0f, 1.08f),
            "film" to Look(0.85f, film = true),
            "mono" to Look(0f, 0f, 1.1f),
        )
    }
}

/**
 * Paints every frame of one camera, on a thread of its own: it needs the
 * graphics chip to itself, and the pictures outlive the camera that made them.
 * A frame that cannot be painted goes on as it was.
 */
internal class FramePainter(@Volatile var look: Look) :
    LocalVideoTrack.ExternalVideoFrameProcessing {
    private val thread = HandlerThread("NightOwlCallFilter").apply { start() }
    private val handler = Handler(thread.looper)

    // Only used on that thread.
    private var easel: Easel? = null
    private var lent = 0
    private var closed = false
    private var failed: Look? = null
    private val rest = Runnable {
        if (lent > 0) return@Runnable // The last one that comes back asks again.
        easel?.release()
        easel = null
        if (closed) thread.quitSafely()
    }

    /** Called on the camera's thread, which waits for the picture. */
    override fun onFrame(frame: VideoFrame): VideoFrame {
        var painted: VideoFrame? = null
        val done = CountDownLatch(1)
        val accepted = handler.post {
            try {
                painted = paint(frame)
            } finally {
                done.countDown()
            }
        }
        if (!accepted) return frame
        ThreadUtils.awaitUninterruptibly(done)
        return painted ?: frame
    }

    /** Lets go of everything once the last painted frame was shown and sent. */
    fun close() {
        handler.post {
            closed = true
            restIn(0)
        }
    }

    private fun restIn(milliseconds: Long) {
        handler.removeCallbacks(rest)
        handler.postDelayed(rest, milliseconds)
    }

    private fun paint(frame: VideoFrame): VideoFrame? {
        val look = look
        if (closed || look === failed) return null
        // A camera that stops says nothing here, so an idle painter tidies up.
        restIn(IDLE_MS)
        return try {
            val easel = easel ?: Easel().also { easel = it }
            val picture = easel.paint(frame.buffer, look)
            lent++
            val buffer = TextureBufferImpl(
                picture.width, picture.height, VideoFrame.TextureBuffer.Type.RGB,
                picture.textureId, Matrix(), handler, easel.yuv,
            ) {
                handler.post {
                    easel.giveBack(picture)
                    lent--
                    if (lent == 0) restIn(if (closed) 0 else IDLE_MS)
                }
            }
            VideoFrame(buffer, frame.rotation, frame.timestampNs)
        } catch (error: RuntimeException) {
            Log.w("NightOwl", "A call filter could not be drawn", error)
            failed = look // Not tried again until another filter is chosen.
            null
        }
    }

    private companion object {
        const val IDLE_MS = 5_000L
    }
}

/** The OpenGL tools of a [FramePainter]. Only used on its thread. */
private class Easel {
    private val egl: EglBase =
        EglBase.create(EglUtils.getRootEglBaseContext(), EglBase.CONFIG_PIXEL_BUFFER)

    init {
        try {
            egl.createDummyPbufferSurface()
            egl.makeCurrent()
        } catch (error: RuntimeException) {
            egl.release()
            throw error
        }
    }

    /** Turns a painted picture into what an encoder in software needs. */
    val yuv = YuvConverter()
    private val frames = VideoFrameDrawer()
    private val copier = GlRectDrawer()
    private val shaders = HashMap<String, GlShader>()
    private val sharp = GlTextureFrameBuffer(GLES20.GL_RGBA)
    private val small = GlTextureFrameBuffer(GLES20.GL_RGBA)
    private val blurred = GlTextureFrameBuffer(GLES20.GL_RGBA)
    private val free = ArrayList<GlTextureFrameBuffer>()

    /** [camera] seen through [look]; it must be given back after use. */
    fun paint(camera: VideoFrame.Buffer, look: Look): GlTextureFrameBuffer {
        val width = camera.width
        val height = camera.height
        // Every kind of camera picture becomes an ordinary texture.
        sharp.setSize(width, height)
        start(sharp)
        frames.drawFrame(VideoFrame(camera, 0, 0), copier, null, 0, 0, width, height)
        if (look.soft) blur(width, height)

        val picture = free.removeLastOrNull() ?: GlTextureFrameBuffer(GLES20.GL_RGBA)
        try {
            picture.setSize(width, height)
            draw(LOOK, sharp, picture) {
                GLES20.glUniformMatrix3fv(it.getUniformLocation("mixer"), 1, false, look.mixer, 0)
                GLES20.glUniform3fv(it.getUniformLocation("lift"), 1, look.lift, 0)
                GLES20.glUniform1f(it.getUniformLocation("soft"), if (look.soft) 1f else 0f)
                GLES20.glUniform1f(it.getUniformLocation("film"), if (look.film) 1f else 0f)
                GLES20.glUniform1i(it.getUniformLocation("blurred"), 1)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
                GLES20.glBindTexture(
                    GLES20.GL_TEXTURE_2D, if (look.soft) blurred.textureId else sharp.textureId,
                )
            }
            // The screen and the encoder read it from other threads: only a
            // finished picture may leave.
            GLES20.glFinish()
            GlUtil.checkNoGLES2Error("call filter")
        } catch (error: RuntimeException) {
            giveBack(picture)
            throw error
        }
        return picture
    }

    fun giveBack(picture: GlTextureFrameBuffer) {
        free.add(picture)
    }

    fun release() {
        free.forEach(GlTextureFrameBuffer::release)
        listOf(sharp, small, blurred).forEach(GlTextureFrameBuffer::release)
        shaders.values.forEach(GlShader::release)
        copier.release()
        frames.release()
        yuv.release()
        egl.release()
    }

    /**
     * A blurred copy of [sharp]. It is made on a small picture, where it costs
     * next to nothing, and covers the same part of a small and a large frame.
     */
    private fun blur(width: Int, height: Int) {
        val scale = min(1f, BLUR_SIDE / min(width, height))
        val across = (width * scale).roundToInt().coerceAtLeast(1)
        val down = (height * scale).roundToInt().coerceAtLeast(1)
        small.setSize(across, down)
        blurred.setSize(across, down)
        draw(SHRINK, sharp, blurred) { step(it, 1f / width, 1f / height) }
        draw(BLUR, blurred, small) { step(it, 1f / across, 0f) }
        draw(BLUR, small, blurred) { step(it, 0f, 1f / down) }
    }

    private fun step(shader: GlShader, x: Float, y: Float) =
        GLES20.glUniform2f(shader.getUniformLocation("pixel"), x, y)

    private fun start(to: GlTextureFrameBuffer) {
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, to.frameBufferId)
        GLES20.glViewport(0, 0, to.width, to.height)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
    }

    private fun draw(
        source: String, from: GlTextureFrameBuffer, to: GlTextureFrameBuffer,
        settings: (GlShader) -> Unit,
    ) {
        val shader = shaders.getOrPut(source) { GlShader(CORNERS, PICTURE + source) }
        start(to)
        shader.useProgram()
        shader.setVertexAttribArray("corner", 2, SQUARE)
        GLES20.glUniform1i(shader.getUniformLocation("picture"), 0)
        settings(shader)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, from.textureId)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    }

    private companion object {
        /** The short side of the small picture that is blurred. */
        const val BLUR_SIDE = 180f

        val SQUARE: java.nio.FloatBuffer =
            GlUtil.createFloatBuffer(floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f))

        const val CORNERS = """
            attribute vec2 corner;
            varying vec2 at;
            void main() {
              at = corner * 0.5 + 0.5;
              gl_Position = vec4(corner, 0.0, 1.0);
            }"""

        /** The start of every shader below; positions need the high precision. */
        const val PICTURE = """
            #ifdef GL_FRAGMENT_PRECISION_HIGH
            precision highp float;
            #else
            precision mediump float;
            #endif
            varying vec2 at;
            uniform sampler2D picture;
            vec3 seen(vec2 spot) {
              return texture2D(picture, spot).rgb;
            }"""

        /** To a quarter of the size: the average of every 4x4 pixels. */
        const val SHRINK = """
            uniform vec2 pixel;
            void main() {
              vec2 turned = vec2(pixel.x, -pixel.y);
              gl_FragColor = vec4(0.25 * (seen(at + pixel) + seen(at - pixel)
                  + seen(at + turned) + seen(at - turned)), 1.0);
            }"""

        /** A Gaussian blur in one direction. */
        const val BLUR = """
            uniform vec2 pixel;
            vec3 pair(float far) {
              return seen(at + pixel * far) + seen(at - pixel * far);
            }
            void main() {
              gl_FragColor = vec4(0.2504 * seen(at) + 0.2060 * pair(1.0)
                  + 0.1147 * pair(2.0) + 0.0432 * pair(3.0) + 0.0110 * pair(4.0), 1.0);
            }"""

        /** The filter itself. */
        const val LOOK = """
            uniform sampler2D blurred;
            uniform mat3 mixer;
            uniform vec3 lift;
            uniform float soft;
            uniform float film;
            void main() {
              vec3 c = seen(at);
              if (soft > 0.5) {
                vec3 veil = texture2D(blurred, at).rgb;
                c = mix(c, veil, 0.4);
                c = mix(c, max(c, veil), 0.3);
              }
              c = mixer * c + lift;
              if (film > 0.5) {
                c = mix(c, c * c * (3.0 - 2.0 * c), 0.35);
                c = vec3(0.09, 0.10, 0.14) + c * vec3(0.88, 0.84, 0.70);
              }
              gl_FragColor = vec4(c, 1.0);
            }"""
    }
}
