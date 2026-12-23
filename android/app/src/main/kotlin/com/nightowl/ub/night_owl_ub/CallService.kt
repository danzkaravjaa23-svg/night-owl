package com.nightowl.ub.night_owl_ub

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * Keeps the microphone of a call working while the screen is off or another
 * app is in front: Android 11+ gives an app that is not seen silence instead
 * of the microphone, unless a foreground service of type microphone runs.
 * The call screen starts and stops it (channel "night_owl/screen", "inCall").
 * Its ongoing notification opens the app; without the notification permission
 * (Android 13+) the notification is hidden and the service still runs.
 */
class CallService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            if (Build.VERSION.SDK_INT >= 30) {
                startForeground(ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(ID, notification())
            }
        } catch (_: RuntimeException) {
            // Android 14 refuses it while the microphone is not allowed: the
            // call goes on as before, and the call screen asks again once the
            // microphone works.
        }
        return START_NOT_STICKY
    }

    private fun notification(): Notification {
        val open = PendingIntent.getActivity(
            this, 0,
            // What the launcher sends: the running app comes to the front.
            Intent.makeMainActivity(ComponentName(this, MainActivity::class.java))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).createNotificationChannel(
                NotificationChannel(CHANNEL, text("Дуудлага", "Calls"), NotificationManager.IMPORTANCE_LOW),
            )
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(R.mipmap.ic_launcher_monochrome)
            .setContentTitle(text("Дуудлага үргэлжилж байна", "Call in progress"))
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    /** In the language chosen in the app (language_provider.dart keeps it). */
    private fun text(mongolian: String, english: String): String {
        val kept = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
        return if (kept.getString("flutter.language", null) == "en") english else mongolian
    }

    companion object {
        private const val CHANNEL = "night_owl_call"
        private const val ID = 4201

        /** Only while the app is in front: Android refuses it from the background. */
        fun start(context: Context) {
            try {
                context.startService(Intent(context, CallService::class.java))
            } catch (_: IllegalStateException) {
                // Not in front after all: the call goes on without it.
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, CallService::class.java))
        }
    }
}
