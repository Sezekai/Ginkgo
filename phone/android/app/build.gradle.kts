plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.sezekai.ginkgo"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.sezekai.ginkgo"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 29
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // the release key comes from the repo's secrets in CI (so each new build installs over the last); without it, a debug key
    val keyFile = System.getenv("GINKGO_KEYSTORE")
    signingConfigs {
        if (keyFile != null && file(keyFile).exists()) {
            create("release") {
                storeFile = file(keyFile)
                storePassword = System.getenv("GINKGO_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("GINKGO_KEY_ALIAS") ?: "ginkgo"
                keyPassword = System.getenv("GINKGO_KEY_PASSWORD") ?: System.getenv("GINKGO_KEYSTORE_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keyFile != null && file(keyFile).exists()) signingConfigs.getByName("release") else signingConfigs.getByName("debug")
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
    // the updates kit: FileProvider for the downloaded APK
    implementation("androidx.core:core-ktx:1.13.1")
}
