package com.nightowl.ub.night_owl_ub

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The short sound of a new message or notice while the app is open (channel
 * "night_owl/system_sound"), the Android side of NightOwlSystemSound in
 * ios/Runner/AppDelegate.swift. It is a notification sound: silent and vibrate
 * mode mute it, the notification volume decides how loud it is, and what plays
 * in the app or another one goes on.
 *
 * - play: one of the two sounds below; false when it could not.
 */
class SystemSound(private val context: Context) {
    /** Kept until the sound has ended: a player nobody holds may stop halfway. */
    private var player: MediaPlayer? = null

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            val asset = call.arguments as? String
            if (call.method == "play" && asset != null && asset in SOUNDS) {
                result.success(play(asset))
            } else {
                result.notImplemented()
            }
        }
    }

    fun stop() {
        player?.release()
        player = null
    }

    private fun play(asset: String): Boolean {
        stop()
        val p = MediaPlayer()
        player = p
        return try {
            p.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_EVENT)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
            )
            val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(asset)
            context.assets.openFd(key).use { fd ->
                p.setDataSource(fd.fileDescriptor, fd.startOffset, fd.length)
            }
            p.setOnCompletionListener { stop() }
            p.prepare()
            p.start()
            true
        } catch (_: Exception) {
            stop()
            false
        }
    }

    companion object {
        const val CHANNEL = "night_owl/system_sound"
        private val SOUNDS = setOf(
            "assets/sounds/night_owl_chime.wav",
            "assets/sounds/night_owl_pop.wav",
        )
    }
}
