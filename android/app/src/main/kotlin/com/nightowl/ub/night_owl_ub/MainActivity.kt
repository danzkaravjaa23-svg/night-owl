package com.nightowl.ub.night_owl_ub

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

/**
 * Direct sharing to one app (Messenger, Facebook, Instagram, Telegram, ...).
 * share_plus always opens the system chooser, so the share sheet asks here
 * which of the allowed apps are installed (with their launcher icons) and
 * sends the text to the chosen package. The packages must also be listed in
 * <queries> in AndroidManifest.xml (package visibility, Android 11+).
 *
 * Also the Android side of the other channels, most of them made for iOS first
 * (ios/Runner): "night_owl/screen" here, which keeps the screen on while a
 * video call or a live is open, and in their own files the sounds of a call
 * (CallSound.kt), sign in with Google (GoogleSignInChannel.kt), the phone's
 * photos (GalleryChannel.kt), smaller and filtered videos (VideoChannel.kt),
 * voice messages (VoiceChannel.kt), files in chats (FilesChannel.kt) and
 * filters in a video call (CallVideoFilter.kt).
 */
class MainActivity : FlutterActivity() {
    private var callSound: CallSound? = null
    private var gallery: GalleryChannel? = null
    private var video: VideoChannel? = null
    private var voice: VoiceChannel? = null
    private var files: FilesChannel? = null
    private var callFilter: CallVideoFilter? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        callSound = CallSound(applicationContext).also { it.register(messenger) }
        GoogleSignInChannel(this).register(messenger)
        gallery = GalleryChannel(this).also { it.register(messenger) }
        video = VideoChannel(applicationContext).also { it.register(messenger) }
        voice = VoiceChannel(this).also { it.register(messenger) }
        files = FilesChannel(this).also { it.register(messenger) }
        callFilter = CallVideoFilter().also { it.register(messenger) }
        MethodChannel(messenger, "night_owl/screen").setMethodCallHandler { call, result ->
            val on = call.arguments as? Boolean
            if (call.method != "keepAwake" || on == null) {
                result.notImplemented()
            } else {
                if (on) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
                result.success(null)
            }
        }
        MethodChannel(messenger, "night_owl/share")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "installed" -> {
                        val packages = call.argument<List<String>>("packages") ?: emptyList()
                        val size = (call.argument<Int>("iconSize") ?: 96).coerceIn(24, 256)
                        // Icon loading and PNG encoding stay off the UI thread.
                        Thread {
                            val found = try {
                                installed(packages, size)
                            } catch (_: Exception) {
                                emptyMap<String, ByteArray?>()
                            }
                            runOnUiThread { result.success(found) }
                        }.start()
                    }
                    "send" -> {
                        val pkg = call.argument<String>("package")
                        val text = call.argument<String>("text")
                        if (pkg.isNullOrEmpty() || text.isNullOrEmpty()) {
                            result.success(false)
                        } else {
                            result.success(send(pkg, text, call.argument<String>("subject")))
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        callSound?.stop()
        callSound = null
        gallery?.close()
        gallery = null
        video?.close()
        video = null
        voice?.close()
        voice = null
        files?.close()
        files = null
        callFilter?.close()
        callFilter = null
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<String>, grantResults: IntArray,
    ) {
        if (gallery?.onPermissionsResult(requestCode, grantResults) == true) return
        if (voice?.onPermissionsResult(requestCode) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (files?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    /** Installed and enabled packages from [packages], each with its icon as PNG bytes. */
    private fun installed(packages: List<String>, size: Int): Map<String, ByteArray?> {
        val found = LinkedHashMap<String, ByteArray?>()
        for (pkg in packages) {
            try {
                val info = packageManager.getApplicationInfo(pkg, 0)
                if (!info.enabled) continue
                found[pkg] = try {
                    iconPng(packageManager.getApplicationIcon(info), size)
                } catch (_: Exception) {
                    null
                }
            } catch (_: PackageManager.NameNotFoundException) {
                // Not installed (or not visible): the sheet hides this app.
            }
        }
        return found
    }

    private fun iconPng(drawable: android.graphics.drawable.Drawable, size: Int): ByteArray {
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(canvas)
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        bitmap.recycle()
        return out.toByteArray()
    }

    /** Sends [text] to [pkg] with ACTION_SEND; false when the app cannot take it. */
    private fun send(pkg: String, text: String, subject: String?): Boolean {
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
            if (!subject.isNullOrEmpty()) putExtra(Intent.EXTRA_SUBJECT, subject)
            setPackage(pkg)
        }
        return try {
            startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }
}
