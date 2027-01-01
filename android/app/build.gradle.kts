import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Which key signs a release: key.properties in this folder, or the file that
// the property signingProperties names. The upload key for Google Play is kept
// outside the project (tools/deployment/android_upload_key.ps1).
val signingProperties = project.findProperty("signingProperties") as String?
val releaseProperties = Properties()
val releasePropertiesFile =
    if (signingProperties != null) File(signingProperties) else rootProject.file("key.properties")
require(signingProperties == null || releasePropertiesFile.exists()) {
    "There is no signing file $signingProperties"
}
if (releasePropertiesFile.exists()) {
    releaseProperties.load(FileInputStream(releasePropertiesFile))
}

// A test copy that installs next to the real app ("Night Owl Test",
// id ...night_owl_ub.test), e.g. for the staging server:
//   flutter build apk --android-project-arg=nightowlTest=true ...
val nightowlTest = (project.findProperty("nightowlTest") as String?) == "true"

android {
    namespace = "com.nightowl.ub.night_owl_ub"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.nightowl.ub.night_owl_ub"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        if (nightowlTest) {
            applicationIdSuffix = ".test"
            // The test file is built for 64-bit phones only; the libraries for
            // other processors would make it a quarter larger for nothing.
            ndk {
                abiFilters.clear()
                abiFilters += "arm64-v8a"
            }
        }
        manifestPlaceholders["appLabel"] = if (nightowlTest) "Night Owl Test" else "Night Owl"
    }

    signingConfigs {
        if (releasePropertiesFile.exists()) {
            create("release") {
                keyAlias = releaseProperties.getProperty("keyAlias")
                keyPassword = releaseProperties.getProperty("keyPassword")
                storeFile = file(releaseProperties.getProperty("storeFile"))
                storePassword = releaseProperties.getProperty("storePassword")
            }
        }
    }
    buildTypes {
        release {
            // Missing credentials produce an unsigned artifact, never debug signing.
            if (releasePropertiesFile.exists()) signingConfig = signingConfigs.getByName("release")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // Smaller videos and video filters (VideoChannel.kt). Every media3 library
    // must be the version that video_player_android uses (its build.gradle.kts).
    val media3 = "1.9.2"
    implementation("androidx.media3:media3-transformer:$media3")
    implementation("androidx.media3:media3-effect:$media3")
    // Filters in a video call (CallVideoFilter.kt) change the frames of
    // flutter_webrtc, which brings this library into the app itself. Keep the
    // version of its build.gradle.
    compileOnly("io.github.webrtc-sdk:android:150.7871.09")
    // Sign in with Google inside the app (GoogleSignInChannel.kt).
    implementation("androidx.credentials:credentials:1.5.0")
    implementation("androidx.credentials:credentials-play-services-auth:1.5.0")
    implementation("com.google.android.libraries.identity.googleid:googleid:1.1.1")
}
