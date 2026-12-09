import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import java.util.Properties

val localProperties = Properties().apply {
    val file = rootProject.file("local.properties")
    if (file.isFile) {
        file.inputStream().use { load(it) }
    }
}

fun buildConfigOption(key: String, altKey: String? = null): String {
    val raw = providers.gradleProperty(key).orNull
        ?: altKey?.let { providers.gradleProperty(it).orNull }
        ?: localProperties.getProperty(key)
        ?: altKey?.let { localProperties.getProperty(it) }
        ?: providers.environmentVariable(key).orNull
        ?: ""
    val escaped = raw.trim()
        .replace("\\", "\\\\")
        .replace("\"", "\\\"")
    return "\"$escaped\""
}

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

android {
    namespace = "com.kmai.hkcardash"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.kmai.hkcardash"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        buildConfigField("String", "BUS_ALERTS_BASE_URL", buildConfigOption("BUS_ALERTS_BASE_URL", "busAlertsBaseUrl"))
        buildConfigField("String", "FIREBASE_PROJECT_ID", buildConfigOption("FIREBASE_PROJECT_ID", "firebaseProjectId"))
        buildConfigField("String", "FIREBASE_SENDER_ID", buildConfigOption("FIREBASE_SENDER_ID", "firebaseSenderId"))
        buildConfigField("String", "FIREBASE_APP_ID", buildConfigOption("FIREBASE_APP_ID", "firebaseAppId"))
        buildConfigField("String", "FIREBASE_API_KEY", buildConfigOption("FIREBASE_API_KEY", "firebaseApiKey"))
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)

    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.core)

    implementation(libs.androidx.datastore.preferences)
    implementation(libs.androidx.glance.appwidget)
    implementation(libs.androidx.glance.material3)

    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.maplibre.android)
    implementation(libs.firebase.messaging)

    debugImplementation(libs.androidx.compose.ui.tooling)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
}
