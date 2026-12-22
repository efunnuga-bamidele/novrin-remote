plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

// One VERSION for the whole repo (../VERSION). versionCode = MAJOR*10000 + MINOR*100 + PATCH.
// -Pnovrin.versionName / -Pnovrin.versionCode override both, as in Novrin VPN.
val repoVersion = providers.fileContents(rootProject.layout.projectDirectory.file("../VERSION")).asText.get().trim()
val repoVersionParts = Regex("""(\d+)\.(\d+)\.(\d+)""").matchEntire(repoVersion)?.groupValues?.drop(1)?.map { it.toInt() }
    ?: error("VERSION must be MAJOR.MINOR.PATCH, found \"$repoVersion\"")
val repoVersionCode = repoVersionParts[0] * 10000 + repoVersionParts[1] * 100 + repoVersionParts[2]

android {
    namespace = "org.novrin.remote"
    compileSdk = 35

    defaultConfig {
        applicationId = "org.novrin.remote"
        minSdk = 29
        targetSdk = 35
        versionCode = providers.gradleProperty("novrin.versionCode").map { it.toInt() }.getOrElse(repoVersionCode)
        versionName = providers.gradleProperty("novrin.versionName").getOrElse(repoVersion)
    }

    // Release signing reads only environment variables (README.md), as in
    // Novrin VPN. CI decodes the ANDROID_KEYSTORE_BASE64 secret to a file and points
    // ANDROID_KEYSTORE_PATH at it. Without ANDROID_KEYSTORE_PATH, assembleRelease still builds,
    // unsigned (app-release-unsigned.apk), which the release workflow rejects.
    val releaseKeystore = providers.environmentVariable("ANDROID_KEYSTORE_PATH").orNull
    signingConfigs {
        create("release") {
            if (releaseKeystore != null) {
                storeFile = file(releaseKeystore)
                storePassword = providers.environmentVariable("ANDROID_KEYSTORE_PASSWORD").orNull
                keyAlias = providers.environmentVariable("ANDROID_KEY_ALIAS").orNull
                keyPassword = providers.environmentVariable("ANDROID_KEY_PASSWORD").orNull
            }
        }
    }

    buildTypes {
        release {
            if (releaseKeystore != null) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    buildFeatures {
        compose = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions {
        // Robolectric (the kit's screenshot tests) needs the merged resources.
        unitTests.isIncludeAndroidResources = true
        unitTests.all { test ->
            test.useJUnitPlatform()
            // Screenshot tests (JUnit 4 + Robolectric, run by the vintage engine) render with native
            // graphics and always record: PNGs go to build/outputs/roborazzi. Nothing is compared yet.
            test.systemProperty("robolectric.graphicsMode", "NATIVE")
            test.systemProperty("robolectric.pixelCopyRenderMode", "hardware")
            test.systemProperty("roborazzi.test.record", "true")
            test.systemProperty("roborazzi.outputDir", layout.buildDirectory.dir("outputs/roborazzi").get().asFile.absolutePath)
            // The shared sample messages, and the core's sources for the test that keeps them free of Android types.
            val fixtures = rootProject.layout.projectDirectory.dir("../fixtures")
            val coreSources = layout.projectDirectory.dir("src/main/kotlin/org/novrin/remote/core")
            test.systemProperty("novrin.fixtures", fixtures.asFile.absolutePath)
            test.systemProperty("novrin.coreSources", coreSources.asFile.absolutePath)
            test.inputs.dir(fixtures).withPropertyName("fixtures").withPathSensitivity(PathSensitivity.RELATIVE)
            test.inputs.dir(coreSources).withPropertyName("coreSources").withPathSensitivity(PathSensitivity.RELATIVE)
            test.testLogging {
                events("skipped", "failed")
                exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
            }
            test.afterSuite(KotlinClosure2<TestDescriptor, TestResult, Unit>({ desc, result ->
                if (desc.parent == null) {
                    println("APP TESTS: ${result.testCount} run, ${result.successfulTestCount} passed, ${result.failedTestCount} failed, ${result.skippedTestCount} skipped")
                }
            }))
        }
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.material3)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.zxing.embedded)
    implementation(libs.zxing.core)

    testImplementation(platform(libs.junit.bom))
    testImplementation(libs.junit.jupiter)
    testRuntimeOnly(libs.junit.platform.launcher)
    testRuntimeOnly(libs.junit.vintage.engine)
    testImplementation(libs.okhttp.tls)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.junit4)
    testImplementation(libs.robolectric)
    testImplementation(libs.roborazzi)
    testImplementation(libs.roborazzi.compose)
    testImplementation(libs.compose.ui.test.junit4)
    debugImplementation(libs.compose.ui.test.manifest)
}
