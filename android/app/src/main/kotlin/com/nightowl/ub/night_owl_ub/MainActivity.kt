package com.nightowl.ub.night_owl_ub

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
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
 * video call or a live is open (in a call also CallService.kt with its notice
 * and the proximity sensor), and in their own files the sounds of a call
 * (CallSound.kt) and of a new message or notice (SystemSound.kt), the sound of
 * videos beside other apps (SoundFocus.kt), sign in with Google
 * (GoogleSignInChannel.kt), smaller photos (PictureChannel.kt), smaller and
 * filtered videos (VideoChannel.kt), voice messages (VoiceChannel.kt), files in
 * chats (FilesChannel.kt), filters in a video call (CallVideoFilter.kt) and a
 * friend out of the phone's contacts (ContactsChannel.kt).
 */
class MainActivity : FlutterActivity() {
    private var callSound: CallSound? = null
    private var systemSound: SystemSound? = null
    private var soundFocus: SoundFocus? = null
    private var video: VideoChannel? = null
    private var picture: PictureChannel? = null
    private var voice: VoiceChannel? = null
    private var files: FilesChannel? = null
    private var contacts: ContactsChannel? = null
    private var callFilter: CallVideoFilter? = null
    private var proximity: PowerManager.WakeLock? = null
    private var askingNotices: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Made anew, the activity still holds the sign-in link it was started
        // with. Its code was used up the first time, and the app would say that
        // the link is no good although somebody is signed in.
        if (savedInstanceState != null) intent?.data = null
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        callSound = CallSound(applicationContext).also { it.register(messenger) }
        systemSound = SystemSound(applicationContext).also { it.register(messenger) }
        soundFocus = SoundFocus(applicationContext).also { it.register(messenger) }
        GoogleSignInChannel(this).register(messenger)
        video = VideoChannel(applicationContext).also { it.register(messenger) }
        picture = PictureChannel(applicationContext).also { it.register(messenger) }
        voice = VoiceChannel(this).also { it.register(messenger) }
        files = FilesChannel(this).also { it.register(messenger) }
        contacts = ContactsChannel(this).also { it.register(messenger) }
        callFilter = CallVideoFilter().also { it.register(messenger) }
        MethodChannel(messenger, "night_owl/screen").setMethodCallHandler { call, result ->
            val on = call.arguments as? Boolean
            if (call.method == "notices") {
                askNotices(result)
            } else if (on == null) {
                result.notImplemented()
            } else when (call.method) {
                "keepAwake" -> {
                    if (on) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                    result.success(null)
                }
                "inCall" -> {
                    if (on) CallService.start(this) else CallService.stop(this)
                    result.success(null)
                }
                "proximity" -> {
                    setProximity(on)
                    result.success(null)
                }
                else -> result.notImplemented()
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
        systemSound?.stop()
        systemSound = null
        soundFocus?.close()
        soundFocus = null
        video?.close()
        video = null
        picture?.close()
        picture = null
        voice?.close()
        voice = null
        files?.close()
        files = null
        callFilter?.close()
        callFilter = null
        // The call went with the engine: nothing may keep running for it.
        setProximity(false)
        CallService.stop(this)
        super.onDestroy()
    }

    /**
     * Back on the first page puts the app in the background, as Android 12+ does
     * itself. Flutter would close the activity, and a call in the small window
     * would be cut with it.
     */
    override fun popSystemNavigator(): Boolean = moveTaskToBack(true)

    /** Darkens the screen at the ear while a voice call is on the earpiece. */
    private fun setProximity(on: Boolean) {
        if (!on) {
            proximity?.let { if (it.isHeld) it.release(PowerManager.RELEASE_FLAG_WAIT_FOR_NO_PROXIMITY) }
            proximity = null
            return
        }
        val power = getSystemService(POWER_SERVICE) as? PowerManager ?: return
        val level = PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK
        if (proximity != null || !power.isWakeLockLevelSupported(level)) return
        // No time limit: let go when the call ends or goes to the loudspeaker.
        // shortcut: also held while another app is in front during the call,
        // where a hand over the sensor darkens that app; let go in onStop if
        // testers notice.
        proximity = power.newWakeLock(level, "NightOwl:call").apply { acquire() }
    }

    /** Whether notices may be shown. Asks the person first, as Android 13+ wants. */
    private fun askNotices(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        askingNotices?.success(false)
        askingNotices = result
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTICES)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<String>, grantResults: IntArray,
    ) {
        if (voice?.onPermissionsResult(requestCode) == true) return
        if (requestCode == NOTICES) {
            askingNotices?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
            askingNotices = null
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (files?.onActivityResult(requestCode, resultCode, data) == true) return
        if (contacts?.onActivityResult(requestCode, data) == true) return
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

    private companion object {
        const val NOTICES = 0x4E4E
    }
}
