plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.melo.mobile"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.melo.mobile"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        ndk {
            abiFilters.clear()
            abiFilters.add("arm64-v8a")
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    androidResources {
        noCompress += "onnx"
    }

    signingConfigs {
        create("release") {
            storeFile = file("melo-release.jks")
            storePassword = System.getenv("MELO_KEYSTORE_PASSWORD") ?: "melo_release_2026"
            keyAlias = System.getenv("MELO_KEY_ALIAS") ?: "melo"
            keyPassword = System.getenv("MELO_KEY_PASSWORD") ?: "melo_release_2026"
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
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

androidComponents {
    onVariants(selector().withBuildType("debug")) { variant ->
        variant.packaging.jniLibs.keepDebugSymbols.add("**/libsqlite3.so")
    }
}

tasks.matching { it.name == "assembleRelease" || it.name == "assembleDebug" }.configureEach {
    doLast {
        val isRelease = name == "assembleRelease"
        val variantDir = if (isRelease) "release" else "debug"
        val apkName = if (isRelease) "app-release.apk" else "app-debug.apk"
        val builtApk = layout.buildDirectory.file("outputs/apk/$variantDir/$apkName").get().asFile
        if (builtApk.exists()) {
            val mobileBuildDir = rootProject.projectDir.parentFile.resolve("build/app/outputs")
            val apkOutDir = mobileBuildDir.resolve("apk/$variantDir")
            val flutterOutDir = mobileBuildDir.resolve("flutter-apk")
            apkOutDir.mkdirs()
            flutterOutDir.mkdirs()
            builtApk.copyTo(apkOutDir.resolve(apkName), overwrite = true)
            builtApk.copyTo(flutterOutDir.resolve(apkName), overwrite = true)
        }
    }
}
