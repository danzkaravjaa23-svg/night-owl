package com.nightowl.ub.night_owl_ub

import android.app.Activity
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import androidx.credentials.CredentialManager
import androidx.credentials.CredentialManagerCallback
import androidx.credentials.CustomCredential
import androidx.credentials.GetCredentialRequest
import androidx.credentials.GetCredentialResponse
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.NoCredentialException
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

/**
 * Sign in with Google inside the app (channel "night_owl/google_sign_in").
 * Credential Manager shows the phone's Google accounts over the app, so no
 * browser opens. Dart gets the chosen account's ID token and signs in to
 * Supabase with it (lib/features/auth/services/google_native_sign_in.dart).
 *
 * Google only answers when the Google Cloud project of the server client ID
 * (the web client that Supabase's Google provider uses) has an Android OAuth
 * client for this package name and signing certificate SHA-1. Until then the
 * answer is "unavailable" and Dart falls back to the browser sign-in.
 *
 * Answers {"status": "ok", "idToken": ...}, {"status": "cancelled"} or
 * {"status": "unavailable", "reason": ...}.
 */
class GoogleSignInChannel(private val activity: Activity) {
    private val main = Executor { Handler(Looper.getMainLooper()).post(it) }

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "signIn") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val clientId = call.argument<String>("serverClientId")
            if (clientId.isNullOrBlank()) {
                result.success(unavailable("no_client_id"))
            } else {
                signIn(clientId, call.argument<String>("nonce"), result)
            }
        }
    }

    private fun signIn(clientId: String, nonce: String?, reply: MethodChannel.Result) {
        val request = try {
            val option = GetSignInWithGoogleOption.Builder(clientId)
                .apply { if (!nonce.isNullOrEmpty()) setNonce(nonce) }
                .build()
            GetCredentialRequest.Builder().addCredentialOption(option).build()
        } catch (_: Exception) {
            reply.success(unavailable("bad_request"))
            return
        }
        CredentialManager.create(activity).getCredentialAsync(
            activity,
            request,
            CancellationSignal(),
            main,
            object : CredentialManagerCallback<GetCredentialResponse, GetCredentialException> {
                override fun onResult(result: GetCredentialResponse) = answer(idToken(result))

                override fun onError(e: GetCredentialException) = answerError(e)

                private fun answer(token: String?) {
                    reply.success(
                        if (token.isNullOrEmpty()) unavailable("no_token")
                        else mapOf("status" to "ok", "idToken" to token)
                    )
                }

                private fun answerError(e: GetCredentialException) {
                    reply.success(
                        when (e) {
                            is GetCredentialCancellationException -> mapOf("status" to "cancelled")
                            is NoCredentialException -> unavailable("no_credential")
                            else -> unavailable(e.type)
                        }
                    )
                }
            },
        )
    }

    private fun idToken(response: GetCredentialResponse): String? {
        val credential = response.credential
        if (credential !is CustomCredential ||
            credential.type != GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL
        ) return null
        return try {
            GoogleIdTokenCredential.createFrom(credential.data).idToken
        } catch (_: Exception) {
            null
        }
    }

    private fun unavailable(reason: String) = mapOf("status" to "unavailable", "reason" to reason)

    companion object {
        const val CHANNEL = "night_owl/google_sign_in"
    }
}
