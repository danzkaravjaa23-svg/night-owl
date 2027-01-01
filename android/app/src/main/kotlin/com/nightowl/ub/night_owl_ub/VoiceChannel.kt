package com.nightowl.ub.night_owl_ub

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.math.log10

/**
 * Records a voice message (channel "night_owl/voice"), the Android side of
 * NightOwlVoice in ios/Runner/NightOwlChatMedia.swift.
 *
 * - start: asks for the microphone the first time and begins a small AAC file
 *   (.m4a) in the app's cache. The errors are "denied" and "failed".
 * - level: how loud it is now, 0 to 1; null once something else has ended it.
 * - stop: ends it and answers {path, ms}, or null when there is nothing.
 * - cancel: throws the recording away.
 *
 * Other sound on the phone pauses while it records. When something takes the
 * sound over, like a phone call that rings, the recording ends there and keeps
 * its length.
 */
class VoiceChannel(private val activity: Activity) {
    private class Recording(val recorder: MediaRecorder, val file: File) {
        val startedAt = SystemClock.elapsedRealtime()
        var ended = false
        var ms = 0L

        /** Whether the file can be played. */
        var whole = false
    }

    private val audio = activity.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val folder = File(activity.cacheDir, "voice")
    private var recording: Recording? = null
    private var asking: MethodChannel.Result? = null
    private var focus: AudioFocusRequest? = null
    private val onFocus = AudioManager.OnAudioFocusChangeListener { change ->
        if (change == AudioManager.AUDIOFOCUS_LOSS ||
            change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
        ) end()
    }

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> start(result)
                "level" -> result.success(level())
                "stop" -> result.success(stop())
                "cancel" -> {
                    cancel()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** The answer to the microphone question; false when it was not ours. */
    fun onPermissionsResult(requestCode: Int): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val result = asking ?: return true
        asking = null
        if (allowed()) begin(result) else denied(result)
        return true
    }

    fun close() {
        asking = null
        cancel()
    }

    private fun allowed() =
        activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun denied(result: MethodChannel.Result) =
        result.error("denied", "No microphone permission", null)

    private fun start(result: MethodChannel.Result) {
        if (allowed()) {
            begin(result)
            return
        }
        asking?.let(::denied)
        asking = result
        activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST_CODE)
    }

    private fun begin(result: MethodChannel.Result) {
        cancel()
        var recorder: MediaRecorder? = null
        try {
            folder.mkdirs()
            sweep()
            val file = File(folder, "night_owl_voice_${UUID.randomUUID()}.m4a")
            @Suppress("DEPRECATION")
            recorder = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(activity) else MediaRecorder()
            // One channel of AAC: about 0.5 MB a minute, played by every phone.
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setAudioChannels(1)
            recorder.setAudioSamplingRate(44100)
            recorder.setAudioEncodingBitRate(64000)
            recorder.setOutputFile(file.path)
            recorder.setOnErrorListener { _, _, _ -> end() }
            recorder.prepare()
            quiet()
            recorder.start()
            recording = Recording(recorder, file)
            result.success(true)
        } catch (_: Exception) {
            recorder?.release()
            loud()
            result.error("failed", "Could not record", null)
        }
    }

    private fun level(): Double? {
        val now = recording
        if (now == null || now.ended) return null
        val loudest = try {
            now.recorder.maxAmplitude
        } catch (_: Exception) {
            0
        }
        if (loudest <= 0) return 0.0
        // -50 dB and quieter is silence, 0 dB as loud as it gets. This is the
        // loudest moment since the last question; the iPhone side shows the
        // average, which for speech is about 10 dB lower.
        val power = 20 * log10(loudest / 32767.0) - 10
        return ((power + 50) / 50).coerceIn(0.0, 1.0)
    }

    private fun stop(): Map<String, Any>? {
        end()
        val now = recording ?: return null
        recording = null
        if (!now.whole) {
            now.file.delete()
            // Stopped before the first sound was written: only too short.
            return if (now.ms < 1000) mapOf("path" to now.file.path, "ms" to 0L) else null
        }
        return mapOf("path" to now.file.path, "ms" to now.ms)
    }

    private fun cancel() {
        end()
        recording?.file?.delete()
        recording = null
    }

    /** Ends the recording but keeps it for [stop]. */
    private fun end() {
        val now = recording ?: return
        if (now.ended) return
        now.ended = true
        now.ms = SystemClock.elapsedRealtime() - now.startedAt
        now.whole = try {
            now.recorder.stop()
            true
        } catch (_: RuntimeException) {
            false
        }
        now.recorder.release()
        loud()
    }

    // ── Other sound on the phone ──

    private fun quiet() {
        if (Build.VERSION.SDK_INT >= 26) {
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setOnAudioFocusChangeListener(onFocus, Handler(Looper.getMainLooper()))
                .build()
            focus = request
            audio.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            audio.requestAudioFocus(
                onFocus, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE,
            )
        }
    }

    private fun loud() {
        if (Build.VERSION.SDK_INT >= 26) {
            focus?.let(audio::abandonAudioFocusRequest)
            focus = null
        } else {
            @Suppress("DEPRECATION")
            audio.abandonAudioFocus(onFocus)
        }
    }

    /** Messages that were sent, or given up, an earlier day. */
    private fun sweep() {
        val dayAgo = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(1)
        folder.listFiles()?.forEach { if (it.lastModified() < dayAgo) it.delete() }
    }

    companion object {
        const val CHANNEL = "night_owl/voice"
        private const val REQUEST_CODE = 0x4E56
    }
}
