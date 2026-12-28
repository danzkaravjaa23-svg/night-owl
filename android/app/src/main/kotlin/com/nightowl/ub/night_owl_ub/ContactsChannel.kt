package com.nightowl.ub.night_owl_ub

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.ContactsContract.CommonDataKinds.Phone
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * An invitation by message (channel "night_owl/contacts"), the Android side of
 * NightOwlContacts in ios/Runner/AppDelegate.swift.
 *
 * - invite {text}: the friend is chosen in the phone's own list of contacts,
 *   which lends the app that one number: no permission, and nothing else is
 *   read. The phone's messages then open with the text written to it, and the
 *   person sends it there. Null when nobody was chosen, false when it failed.
 */
class ContactsChannel(private val activity: Activity) {
    private class Invitation(val text: String, val result: MethodChannel.Result)

    private var asking: Invitation? = null

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "night_owl/contacts").setMethodCallHandler { call, result ->
            when (call.method) {
                "invite" -> choose(Invitation(call.argument<String>("text").orEmpty(), result))
                else -> result.notImplemented()
            }
        }
    }

    private fun choose(invitation: Invitation) {
        asking?.result?.success(null)
        asking = invitation
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(
                Intent(Intent.ACTION_PICK).setType(Phone.CONTENT_TYPE), REQUEST_CODE,
            )
        } catch (_: Exception) {
            asking = null
            invitation.result.success(false)
        }
    }

    /** What the list of contacts answered; false when it was not ours. */
    fun onActivityResult(requestCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val invitation = asking ?: return true
        asking = null
        invitation.result.success(data?.data?.let { write(it, invitation.text) })
        return true
    }

    private fun write(friend: Uri, text: String): Boolean = try {
        val number = activity.contentResolver
            .query(friend, arrayOf(Phone.NUMBER), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
        if (number.isNullOrBlank()) {
            false
        } else {
            // SENDTO goes to the app the person keeps for messages; VIEW would
            // ask which one each time.
            activity.startActivity(
                Intent(Intent.ACTION_SENDTO, Uri.fromParts("smsto", number, null))
                    .putExtra("sms_body", text)
            )
            true
        }
    } catch (_: Exception) {
        false
    }

    private companion object {
        const val REQUEST_CODE = 0x4E43
    }
}
