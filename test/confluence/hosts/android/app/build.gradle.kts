plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "org.haskell.confluence"
    compileSdk = 35

    defaultConfig {
        applicationId = "org.haskell.confluence"
        // libconfluence.so is linked against the API 35 NDK libraries.
        minSdk = 35
        targetSdk = 35
        versionCode = 1
        versionName = "0.1"
        // Only the ABIs haskell.nix builds libconfluence.so for.
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a") }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}
