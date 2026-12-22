plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "app.openm.openm"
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
        applicationId = "app.openm.openm"
        // OpenM supports Android 7.0 and newer.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // CI may inject signing credentials. Without them release builds stay unsigned.
    val releaseKeys = listOf("STORE_FILE", "STORE_PASSWORD", "KEY_ALIAS", "KEY_PASSWORD")
        .associateWith { providers.environmentVariable("OPENM_ANDROID_$it").orNull }
    if (releaseKeys.values.any { it != null }) {
        require(releaseKeys.values.all { !it.isNullOrBlank() }) {
            "Incomplete OPENM_ANDROID release signing configuration"
        }
        val releaseStore = file(releaseKeys.getValue("STORE_FILE")!!).canonicalFile
        require(releaseStore.isFile && releaseStore.name != "debug.keystore" &&
            !releaseStore.toPath().startsWith(rootDir.parentFile.canonicalFile.toPath())) {
            "Use a dedicated release keystore outside the project"
        }
        signingConfigs.create("openmRelease") {
            storeFile = releaseStore
            storePassword = releaseKeys["STORE_PASSWORD"]
            keyAlias = releaseKeys["KEY_ALIAS"]
            keyPassword = releaseKeys["KEY_PASSWORD"]
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("openmRelease")
        }
    }

}
flutter {
    source = "../.."
}

dependencies {
    implementation("com.google.android.gms:play-services-cast-framework:22.1.0")
}
