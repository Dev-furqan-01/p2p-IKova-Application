plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    // Processes google-services.json produced by `flutterfire configure`.
    id("com.google.gms.google-services")
}

android {
    namespace = "com.devtrisoft.ikova"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.devtrisoft.ikova"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    lint {
        // AGP's lintVitalRelease crashes on this toolchain
        // (NoSuchMethodError in JavaDocParser) — not a code issue.
        // Flutter apps don't ship AGP lint reports; disable it.
        checkReleaseBuilds = false
        abortOnError = false
    }
}

// play-services-ads-api pins androidx.work:work-runtime:2.7.0 +
// androidx.room:room-runtime:2.2.5, which crashes on startup in minified
// builds ("Failed to create an instance of androidx.work.impl.WorkDatabase").
// Force newer, compatible versions.
configurations.all {
    resolutionStrategy {
        force(
            "androidx.work:work-runtime:2.9.1",
            "androidx.work:work-runtime-ktx:2.9.1",
            "androidx.room:room-runtime:2.6.1",
            "androidx.room:room-ktx:2.6.1",
            "androidx.room:room-common:2.6.1"
        )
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
