plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Use the previous Android app’s version and signing properties for upgrades.
val versionParts = rootProject.file("../../internal/util/util.go").readLines()
    .single { it.startsWith("const Version = ") }.substringAfter('"').substringBefore('"')
    .split('.').map(String::toInt)
val releaseKeystore = providers.gradleProperty("rymesh.keystore").orNull

android {
    namespace = "dev.rymesh.rymesh_app"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.rymesh.app"
        minSdk = 26
        targetSdk = 36
        versionCode = versionParts[0] * 10000 + versionParts[1] * 100 + versionParts[2]
        versionName = versionParts.joinToString(".")
        ndk { abiFilters += listOf("arm64-v8a") }
    }

    sourceSets["main"].jniLibs.srcDir("libs")

    // Phones only: plugins (the barcode scanner) also ship x86 and 32-bit
    // ARM libraries that abiFilters does not remove from their AARs.
    packaging {
        jniLibs {
            excludes += listOf("lib/x86/**", "lib/x86_64/**", "lib/armeabi-v7a/**", "lib/armeabi/**")
        }
    }

    signingConfigs {
        if (releaseKeystore != null) {
            create("release") {
                storeFile = file(releaseKeystore)
                keyAlias = providers.gradleProperty("rymesh.keyAlias").orNull
                storePassword = providers.gradleProperty("rymesh.storePassword").orNull
                keyPassword = providers.gradleProperty("rymesh.keyPassword").orNull
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug").also {
                logger.warn("rymesh: no release key configured, signing with the debug key")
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
    implementation(files("libs/rymesh.aar"))
}
