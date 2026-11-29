import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

android {
    namespace = "com.niyatway.biblecompanion"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.niyatway.biblecompanion"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                val alias = keystoreProperties.getProperty("keyAlias")?.trim()
                val keyPass = keystoreProperties.getProperty("keyPassword")
                val storePath = keystoreProperties.getProperty("storeFile")?.trim()
                val storePass = keystoreProperties.getProperty("storePassword")
                require(
                    !alias.isNullOrEmpty() &&
                        !keyPass.isNullOrEmpty() &&
                        !storePath.isNullOrEmpty() &&
                        !storePass.isNullOrEmpty(),
                ) {
                    "android/key.properties must define storeFile, storePassword, keyAlias, and keyPassword."
                }
                val resolvedStoreFile = rootProject.file(storePath).let {
                    if (it.exists()) it else file(storePath)
                }
                require(resolvedStoreFile.exists()) {
                    "Release keystore file not found at ${resolvedStoreFile.path}."
                }
                keyAlias = alias
                keyPassword = keyPass
                storeFile = resolvedStoreFile
                storePassword = storePass
            }
        }
    }

    buildTypes {
        release {
            // Uses android/key.properties when present; falls back to debug keys when absent
            // so local unsigned verification builds work without creating a keystore.
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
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
    // JVM unit tests for the pure playback bookkeeping (ReplyStartTracker).
    testImplementation("junit:junit:4.13.2")
}
