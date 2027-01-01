package com.nightowl.ub.night_owl_ub

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The sound of videos and songs beside the rest of the phone (channel
 * "night_owl/sound_focus", lib/core/services/sound_focus.dart). The players
 * themselves mix with everything, so that a silent video does not stop
 * somebody's music. Once one of them is heard, Dart asks here:
 *
 * - ask: other players pause. False when they may not be disturbed, such as a
 *   phone call.
 * - leave: what played before goes on, unless the next video begins at once.
 *
 * To Dart goes "silent": true when a call rings, another app begins to play or
 * the headphones are pulled out, false when the sound is ours again. An iPhone
 * sees to all of this itself.
 */
class SoundFocus(private val context: Context) {
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var request: AudioFocusRequest? = null
    private var held = false

    /** Somebody has the sound for a while: Android says when it is over. */
    private var lent = false

    private val onFocus = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                lent = false
                tell(false)
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                lent = true
                tell(true)
            }
            AudioManager.AUDIOFOCUS_LOSS -> {
                letGo()
                tell(true)
            }
        }
    }
    private val unplugged = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            letGo()
            tell(true)
        }
    }
    private val rest = Runnable { letGo() }

    fun register(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "ask" -> result.success(ask())
                    "leave" -> {
                        main.removeCallbacks(rest)
                        main.postDelayed(rest, NEXT_VIDEO_MS)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    fun close() {
        main.removeCallbacks(rest)
        letGo()
        channel = null
    }

    private fun tell(silent: Boolean) {
        channel?.invokeMethod("silent", silent)
    }

    private fun ask(): Boolean {
        main.removeCallbacks(rest)
        if (held) return !lent
        val answer = if (Build.VERSION.SDK_INT >= 26) {
            val asked = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                        .build()
                )
                .setOnAudioFocusChangeListener(onFocus, main)
                .build()
            request = asked
            audio.requestAudioFocus(asked)
        } else {
            @Suppress("DEPRECATION")
            audio.requestAudioFocus(
                onFocus, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT,
            )
        }
        if (answer != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return false
        held = true
        ContextCompat.registerReceiver(
            context, unplugged, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        return true
    }

    private fun letGo() {
        if (!held) return
        held = false
        lent = false
        context.unregisterReceiver(unplugged)
        if (Build.VERSION.SDK_INT >= 26) {
            request?.let(audio::abandonAudioFocusRequest)
            request = null
        } else {
            @Suppress("DEPRECATION")
            audio.abandonAudioFocus(onFocus)
        }
    }

    companion object {
        const val CHANNEL = "night_owl/sound_focus"

        /** Between two reels nobody's music should start and stop again. */
        private const val NEXT_VIDEO_MS = 800L
    }
}
