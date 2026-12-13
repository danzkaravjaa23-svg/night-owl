package com.nightowl.ub.night_owl_ub

import android.content.Context
import android.content.res.AssetFileDescriptor
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * What a call sounds like inside the app (channel "night_owl/call_sound"),
 * the Android side of NightOwlCallSound in ios/Runner/AppDelegate.swift.
 *
 * - ringback: the tone the caller hears while the other phone rings, looped
 *   through the call's own audio (earpiece or speaker).
 * - ring: Night Owl's ringtone for the in-app ringing screen, looped at the
 *   ringer volume, with the phone vibrating. res/raw/night_owl_ring.ogg is the
 *   same tune as ios/Runner/night_owl_ring.caf. Silent mode plays nothing and
 *   vibrate mode only vibrates.
 * - stop: ends both.
 *
 * A sound that cannot play never breaks a call: every method answers null.
 */
class CallSound(private val context: Context) {
    private var player: MediaPlayer? = null
    private var vibrating = false

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "ringback" -> {
                    stop()
                    startRingback()
                    result.success(null)
                }
                "ring" -> {
                    stop()
                    startRing()
                    result.success(null)
                }
                "stop" -> {
                    stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun stop() {
        player?.let {
            try {
                it.stop()
            } catch (_: Exception) {
            }
            try {
                it.release()
            } catch (_: Exception) {
            }
        }
        player = null
        if (vibrating) {
            try {
                vibrator()?.cancel()
            } catch (_: Exception) {
            }
            vibrating = false
        }
    }

    private fun startRingback() {
        val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(RINGBACK_ASSET)
        play(
            open = { context.assets.openFd(key) },
            usage = AudioAttributes.USAGE_VOICE_COMMUNICATION_SIGNALLING,
            volume = 0.7f,
        )
    }

    private fun startRing() {
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        val mode = audio?.ringerMode ?: AudioManager.RINGER_MODE_NORMAL
        if (mode == AudioManager.RINGER_MODE_SILENT) return
        if (mode == AudioManager.RINGER_MODE_NORMAL) {
            play(
                open = { context.resources.openRawResourceFd(R.raw.night_owl_ring) },
                usage = AudioAttributes.USAGE_NOTIFICATION_RINGTONE,
                volume = 1f,
            )
        }
        vibrate()
    }

    private fun play(open: () -> AssetFileDescriptor, usage: Int, volume: Float) {
        val p = MediaPlayer()
        try {
            p.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(usage)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
            )
            open().use { fd -> p.setDataSource(fd.fileDescriptor, fd.startOffset, fd.length) }
            p.isLooping = true
            p.setVolume(volume, volume)
            p.prepare()
            p.start()
            player = p
        } catch (_: Exception) {
            try {
                p.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun vibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= 31) {
            (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)
                ?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }

    /** Buzz, then rest, about every 2.5 s, like the iPhone ringing screen. */
    private fun vibrate() {
        val v = vibrator() ?: return
        if (!v.hasVibrator()) return
        val pattern = longArrayOf(0, 800, 1700)
        try {
            if (Build.VERSION.SDK_INT >= 33) {
                v.vibrate(
                    VibrationEffect.createWaveform(pattern, 0),
                    VibrationAttributes.createForUsage(VibrationAttributes.USAGE_RINGTONE),
                )
            } else {
                val attributes = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                if (Build.VERSION.SDK_INT >= 26) {
                    @Suppress("DEPRECATION")
                    v.vibrate(VibrationEffect.createWaveform(pattern, 0), attributes)
                } else {
                    @Suppress("DEPRECATION")
                    v.vibrate(pattern, 0, attributes)
                }
            }
            vibrating = true
        } catch (_: Exception) {
        }
    }

    companion object {
        const val CHANNEL = "night_owl/call_sound"
        const val RINGBACK_ASSET = "assets/sounds/night_owl_ringback.wav"
    }
}
