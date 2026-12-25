pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.0.1" apply false
    id("org.jetbrains.kotlin.android") version "2.3.20" apply false
}

include(":app")

// Workaround: some older plugins (e.g. on_audio_query_android) haven't been
// updated for AGP 8+'s mandatory namespace requirement. Backfill it from
// the plugin's own Gradle group, which Flutter's plugin loader derives
// from that plugin's AndroidManifest.xml package.
gradle.allprojects {
    plugins.withId("com.android.library") {
        val android = extensions.getByName("android")
        val getNamespace = android.javaClass.getMethod("getNamespace")
        if (getNamespace.invoke(android) == null) {
            val setNamespace = android.javaClass.getMethod("setNamespace", String::class.java)
            setNamespace.invoke(android, group.toString())
        }
    }
}

// Workaround: some older plugins (e.g. on_audio_query_android) leave their
// Kotlin compile tasks on a default JVM target (e.g. 17/21) that doesn't
// match their own module's Java compileOptions target (e.g. 11), which
// AGP 8+/Kotlin 2+ now reject as "inconsistent JVM target compatibility".
//
// IMPORTANT: this only adjusts Kotlin tasks, never Java tasks. Forcing a
// module's Java target upward breaks AGP's android.jar classpath wiring for
// that module (observed: bumping Java to 17 broke media_kit_libs_android_video,
// which compiles fine at its own original, lower Java target). So instead,
// each module's existing android.compileOptions.targetCompatibility (set by
// its own plugin, left untouched) is read and the Kotlin task in that same
// module is aligned DOWN or UP to match it - never the other way around.
//
// NB: inside settings.gradle.kts the bare name "allprojects" resolves to
// Settings.allprojects(Action), not Gradle.allprojects, so it must be
// qualified via gradle.rootProject.allprojects, and every lambda parameter
// given an explicit type to avoid the same ambiguity.
gradle.projectsEvaluated {
    gradle.rootProject.allprojects.forEach { proj: Project ->
        val android = try {
            proj.extensions.findByName("android")
        } catch (e: Exception) {
            null
        }
        if (android != null) {
            // NB: compileSdk backfilling for android-library modules is
            // handled in app/build.gradle.kts instead, using AGP's typed
            // LibraryExtension API - a reflection-based attempt here failed
            // silently because AGP's compileSdk setter isn't a plain
            // JavaBean method on the decorated extension proxy.
            try {
                val compileOptions = android.javaClass.getMethod("getCompileOptions").invoke(android)
                val targetCompatibility = compileOptions.javaClass.getMethod("getTargetCompatibility").invoke(compileOptions)
                // JavaVersion.toString() yields "1.8", "11", "17" etc. - the same
                // string format Kotlin's JvmTarget.fromTarget(...) accepts.
                val targetVersionString = targetCompatibility.toString()

                proj.tasks.matching { task: Task -> task.name.contains("Kotlin") }.configureEach {
                    try {
                        // Newer Kotlin Gradle plugin (2.x) DSL: task.compilerOptions.jvmTarget
                        val compilerOptions = this.javaClass.getMethod("getCompilerOptions").invoke(this)
                        val jvmTargetProperty = compilerOptions.javaClass.getMethod("getJvmTarget").invoke(compilerOptions)
                        val jvmTargetClass = Class.forName("org.jetbrains.kotlin.gradle.dsl.JvmTarget")
                        val jvmTargetValue = jvmTargetClass.getMethod("fromTarget", String::class.java).invoke(null, targetVersionString)
                        jvmTargetProperty.javaClass.getMethod("set", Any::class.java).invoke(jvmTargetProperty, jvmTargetValue)
                    } catch (e: Exception) {
                        try {
                            // Older Kotlin Gradle plugin DSL: task.kotlinOptions.jvmTarget
                            val kotlinOptions = this.javaClass.getMethod("getKotlinOptions").invoke(this)
                            kotlinOptions.javaClass.getMethod("setJvmTarget", String::class.java).invoke(kotlinOptions, targetVersionString)
                        } catch (e2: Exception) {
                            // Neither DSL matched; leave this task alone rather than fail the build.
                        }
                    }
                }
            } catch (e: Exception) {
                // This module's android extension doesn't expose compileOptions
                // the way we expect; leave it alone rather than guess.
            }
        }
    }
}
