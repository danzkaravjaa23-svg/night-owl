# Credential Manager finds its Google Play services provider by class name
# (Sign in with Google, GoogleSignInChannel.kt), so R8 must keep it.
-if class androidx.credentials.CredentialManager
-keep class androidx.credentials.playservices.** {
  *;
}
