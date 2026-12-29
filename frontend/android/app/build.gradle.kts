import java.net.URI
import java.security.MessageDigest

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "pk.edu.pu.fcit.physioai"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "pk.edu.pu.fcit.physioai"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            // The pose tracker finds its own classes by name while running;
            // shrinking would remove them and only release builds would fail.
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }

    // The pose model is read straight out of the app, so it stays as it is.
    androidResources {
        noCompress += "task"
    }
}

// The pose model (Apache-2.0, 5.5 MB) is the very file the web app uses. It
// is kept out of the repository and fetched the first time the app is built.
val poseModel = file("src/main/assets/pose_landmarker_lite.task")
val poseModelUrl =
    "https://storage.googleapis.com/mediapipe-models/pose_landmarker/" +
        "pose_landmarker_lite/float16/1/pose_landmarker_lite.task"
val poseModelSha256 = "59929e1d1ee95287735ddd833b19cf4ac46d29bc7afddbbf6753c459690d574a"

val fetchPoseModel by tasks.registering {
    description = "Downloads the pose model the first time the app is built."
    outputs.file(poseModel)
    onlyIf { !poseModel.exists() }
    doLast {
        poseModel.parentFile.mkdirs()
        val bytes = URI(poseModelUrl).toURL().openConnection().run {
            connectTimeout = 30_000
            readTimeout = 60_000
            getInputStream().use { it.readBytes() }
        }
        val sha256 = MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it) }
        // A half download, or anything but the expected file, is never kept.
        check(sha256 == poseModelSha256) { "The pose model did not arrive whole. Build again." }
        poseModel.writeBytes(bytes)
    }
}

tasks.matching { it.name == "preBuild" }.configureEach { dependsOn(fetchPoseModel) }

dependencies {
    // The camera.
    val camera = "1.4.2"
    implementation("androidx.camera:camera-camera2:$camera")
    implementation("androidx.camera:camera-lifecycle:$camera")
    implementation("androidx.camera:camera-view:$camera")
    implementation("androidx.concurrent:concurrent-futures:1.2.0")
    implementation("androidx.core:core:1.16.0")
    // Pose tracking on the phone: the native twin of web/pose_bridge.js.
    implementation("com.google.mediapipe:tasks-vision:0.10.29")
}

flutter {
    source = "../.."
}
