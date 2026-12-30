plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}
android {
    namespace = "io.github.liu770172149.watchflash"
    compileSdk = 36
    defaultConfig {
        applicationId = "io.github.liu770172149.watchflash"
        minSdk = 28
        targetSdk = 36
        versionCode = 6
        versionName = "0.1.5-dev"
        val gitSha = (System.getenv("WATCHFLASH_GIT_SHA") ?: "local")
            .trim()
            .replace(Regex("[^0-9a-fA-F]"), "")
            .ifEmpty { "local" }
            .take(40)
        buildConfigField("String", "GIT_SHA", "\"$gitSha\"")
    }
    signingConfigs {
        getByName("debug") {
            val ksPath = System.getenv("WATCHFLASH_KEYSTORE_PATH")?.trim().orEmpty()
            val ksPass = System.getenv("WATCHFLASH_STORE_PASSWORD").orEmpty()
            val alias = System.getenv("WATCHFLASH_KEY_ALIAS")?.trim().orEmpty()
            val keyPass = System.getenv("WATCHFLASH_KEY_PASSWORD").orEmpty()
            if (ksPath.isNotEmpty() && ksPass.isNotEmpty() && alias.isNotEmpty() && keyPass.isNotEmpty() && file(ksPath).isFile) {
                storeFile = file(ksPath)
                storePassword = ksPass
                keyAlias = alias
                keyPassword = keyPass
            }
        }
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
kotlin { jvmToolchain(17) }
dependencies {
    implementation("androidx.core:core:1.15.0")
    implementation("androidx.work:work-runtime:2.10.1")
    implementation(platform("androidx.compose:compose-bom:2025.10.00"))
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
