import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val keyProps = Properties().apply {
    rootProject.file("key.properties").takeIf { it.exists() }?.inputStream()?.use { load(it) }
}

val hasWholeReleaseKey = listOf("storeFile", "keyAlias").all { !keyProps.getProperty(it).isNullOrBlank() } &&
    listOf("storePassword", "keyPassword").all { !keyProps.getProperty(it).isNullOrEmpty() } &&
    file(keyProps.getProperty("storeFile")).exists()

// Version codes are single-sourced in tooling/build_number.py and
// passed via --build-number by tooling/build-apk.sh. No second
// formula here: a direct `gradle assemble` without --build-number
// falls back to flutter.versionCode (pubspec +N).

android {
    namespace = "io.github.dwicao.antigravity_go"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.dwicao.antigravity_go"
        minSdk = 26
        // Target 28 so binaries downloaded into app-private filesDir can be executed directly.
        targetSdk = 28
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    flavorDimensions += "abi"
    productFlavors {
        create("arm64") {
            dimension = "abi"
            ndk { abiFilters += "arm64-v8a" }
        }
        create("x64") {
            dimension = "abi"
            ndk { abiFilters += "x86_64" }
        }
    }

    lint {
        disable += "ExpiredTargetSdkVersion"
    }

    packaging {
        jniLibs {
            // Legacy packaging: bundled shell tools are executed from
            // the extracted native lib dir, which requires stored
            // (uncompressed) .so entries. All bundled binaries are
            // stripped at build time (tooling/build-shell-tools.sh),
            // so no keepDebugSymbols is needed.
            useLegacyPackaging = true
        }
    }

    signingConfigs {
        if (!keyProps.isEmpty) {
            create("release") {
                storeFile = keyProps.getProperty("storeFile")?.let { file(it) }
                storePassword = keyProps.getProperty("storePassword")
                keyAlias = keyProps.getProperty("keyAlias")
                keyPassword = keyProps.getProperty("keyPassword")
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        debug {
            if (hasWholeReleaseKey) signingConfig = signingConfigs.getByName("release")
        }
        release {
            // Fail closed: never silently sign release builds with the
            // debug key (a different identity than CI releases). Local
            // unsigned release builds require the explicit opt-in
            // `-PallowUnsignedRelease=true` (or in gradle.properties).
            // Only throw when a Release task was actually requested —
            // buildTypes blocks evaluate at configuration time for
            // every invocation (incl. debug unit tests).
            if (keyProps.isEmpty) {
                val allowUnsigned =
                    providers.gradleProperty("allowUnsignedRelease").orNull == "true"
                val requestedTasks = gradle.startParameter.taskNames.joinToString(" ")
                if (!allowUnsigned && requestedTasks.contains("Release")) {
                    throw GradleException(
                        "Release build requires android/key.properties with a signing " +
                            "key (CI provides one). For a local unsigned-signed build " +
                            "set allowUnsignedRelease=true in gradle.properties.",
                    )
                }
                signingConfig = signingConfigs.getByName("debug")
            } else {
                signingConfig = signingConfigs.getByName("release")
            }
            // R8 shrink+obfuscate (previously configured but never
            // enabled: no isMinifyEnabled anywhere and proguard kept
            // every app class). Narrow keeps live in proguard-rules.pro.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles("proguard-rules.pro")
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
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
