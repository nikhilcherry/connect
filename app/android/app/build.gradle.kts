import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// OpenRouter key for the optional AI second opinion. Never committed: it lives in the git-ignored
// android/local.properties (roadguard.openrouter.key=...) or the OPENROUTER_API_KEY environment variable.
val roadguardAiKey: String = run {
    val props = Properties()
    val f = rootProject.file("local.properties")
    if (f.exists()) f.inputStream().use { props.load(it) }
    props.getProperty("roadguard.openrouter.key") ?: System.getenv("OPENROUTER_API_KEY") ?: ""
}

// Google Maps key: maps.key in the git-ignored android/local.properties, or MAPS_API_KEY. It ends up
// in the APK, so in Google Cloud it has to be limited to this app (package name + signing certificate).
val mapsKey: String = Properties().run {
    val f = rootProject.file("local.properties")
    if (f.exists()) f.inputStream().use { load(it) }
    getProperty("maps.key") ?: System.getenv("MAPS_API_KEY") ?: ""
}

// CONNECT_LABS=true builds in the experiments (road scan models and native code). Pair it with
// --dart-define=LABS=true, which shows them in the app.
val labs = System.getenv("CONNECT_LABS") == "true"

// Upload key: android/key.properties (git-ignored), written by scripts/make-upload-key.sh.
val keyProps = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

android {
    namespace = "app.connectcar.connect"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    // RoadGuard: on-device road scan (ncnn + Vulkan). Prebuilt ncnn lives in android/third_party,
    // fetched by tool/get_ncnn.sh.
    if (labs) externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }
    sourceSets {
        if (labs) getByName("main").assets.srcDir("src/labs/assets")
        else getByName("release").manifest.srcFile("src/public/AndroidManifest.xml")
    }
    // Model files must stay uncompressed so ncnn can read them straight from the APK.
    androidResources { noCompress += listOf("bin", "param") }
    buildFeatures { buildConfig = true }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // flutter_local_notifications uses java.time on older Android versions.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "tech.drivelink.connect"
        // A lab build (tool/sound_lab.dart) sets CONNECT_ID_SUFFIX=.lab so it installs beside
        // the real app instead of over it; the real app's account lives only on the phone.
        System.getenv("CONNECT_ID_SUFFIX")?.takeIf { it.isNotBlank() }?.let { applicationIdSuffix = it }
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["mapsKey"] = mapsKey
        buildConfigField("String", "OPENROUTER_API_KEY", "\"${if (labs) roadguardAiKey else ""}\"")
        if (labs) externalNativeBuild {
            cmake {
                cppFlags += "-std=c++17"
                abiFilters += listOf("arm64-v8a", "x86_64")
                arguments += listOf(
                    "-DANDROID_STL=c++_shared",
                    "-DNCNN_ROOT=" + file("../third_party/ncnn-20260526-android-vulkan").absolutePath.replace("\\", "/"),
                )
            }
        }
    }

    signingConfigs {
        if (keyProps.isNotEmpty()) create("upload") {
            storeFile = file(keyProps.getProperty("storeFile"))
            storePassword = keyProps.getProperty("storePassword")
            keyAlias = keyProps.getProperty("keyAlias")
            keyPassword = keyProps.getProperty("keyPassword")
        }
    }

    buildTypes {
        release {
            // Without the upload key this falls back to the debug key so `flutter run --release`
            // works; scripts/release.sh refuses to publish such a build.
            signingConfig = signingConfigs.findByName("upload") ?: signingConfigs.getByName("debug")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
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

// The ML Kit image-labelling plugin drags in the legacy firebase-iid, whose
// classes firebase-messaging already contains.
configurations.all {
    exclude(group = "com.google.firebase", module = "firebase-iid")
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")

    testImplementation("junit:junit:4.13.2")

    // RoadGuard road scan
    val camerax = "1.4.2"
    implementation("androidx.camera:camera-core:$camerax")
    implementation("androidx.camera:camera-camera2:$camerax")
    implementation("androidx.camera:camera-lifecycle:$camerax")
    implementation("androidx.camera:camera-view:$camerax")
    implementation("androidx.lifecycle:lifecycle-service:2.8.7")
    implementation("com.google.mlkit:text-recognition:16.0.1")
    implementation("com.google.android.gms:play-services-tasks:18.4.1")
}
