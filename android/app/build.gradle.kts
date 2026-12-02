plugins {
    id("com.android.application")
}

android {
    namespace = "com.example.httpbox"
    compileSdk = 37
    compileSdkMinor = 0

    defaultConfig {
        applicationId = "com.example.httpbox"
        minSdk = 24
        targetSdk = 37
        versionCode = 1
        versionName = "1.0"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    implementation("androidx.activity:activity:1.8.2")
    implementation("com.google.zxing:core:3.5.3")
}
