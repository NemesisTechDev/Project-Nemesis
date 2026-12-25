import com.android.build.api.variant.LibraryAndroidComponentsExtension
import java.util.Properties

// Release signing: reads android/key.properties (never committed - see
// key.properties.example). When that file is missing the release build
// falls back to the debug key so `flutter run --release` still works;
// such a build is rejected by Google Play, which is the safe outcome.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.nemesis"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Required by flutter_local_notifications (used for download
        // notifications) - it relies on java.time APIs backported via
        // desugaring rather than requiring a higher minSdk for them.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // Google Play rejects the "com.example" prefix, and the ID can never
        // be changed after the first upload - CHOOSE IT NOW. Only the
        // applicationId changes; `namespace` (and MainActivity's package)
        // stay com.example.nemesis on purpose so no source files move.
        applicationId = "com.projectnemesis.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            // Keep rules for the plugins that use reflection / JNI
            // (FFmpeg, Cast, audio_service, media_kit ...). Without them a
            // shrunk release build can crash where the debug build works.
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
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
    // Pulls in the java.time/java.util.stream etc. backport that
    // isCoreLibraryDesugaringEnabled above switches on - the flag alone
    // doesn't work without this artifact actually present on the
    // classpath.
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

// Workaround: some older plugins (e.g. on_audio_query_android) hardcode a
// stale compileSdk (e.g. 33) that's now too low for their own transitively
// pulled AndroidX dependencies (fragment, activity, lifecycle, etc. all now
// require compileSdk 34+). Raising compileSdk is always safe - the Android
// platform API surface is strictly additive - so every android-library
// module is bumped to match this app's own compileSdk here.
//
// This must use AGP's variant-API finalizeDsl hook, not afterEvaluate:
// afterEvaluate is too late (AGP has already read/locked compileSdk to
// configure the project by then, for every module - confirmed by an
// "It is too late to set compileSdk" failure on an unrelated module,
// :audio_service, when afterEvaluate was tried). finalizeDsl is the hook
// AGP itself points to for adjusting DSL values like this at the one
// correct moment: after the module's own script has set it, but before
// AGP reads it.
rootProject.subprojects {
    plugins.withId("com.android.library") {
        extensions.findByType(LibraryAndroidComponentsExtension::class.java)?.finalizeDsl { extension ->
            extension.compileSdk = 37
        }
    }
}
