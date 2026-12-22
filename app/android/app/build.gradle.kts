plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "app.tailphone.direct"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "app.tailphone.direct"
        minSdk = 31
        targetSdk = 36
        // versionName / versionCode come from app/pubspec.yaml via the Flutter Gradle plugin.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // TailPhone Direct 首版先锁定 arm64-v8a；其它 ABI 的产物另行验证后再放开。
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    buildFeatures {
        aidl = true
        buildConfig = true
    }

    packaging {
        jniLibs {
    // Targets Android 12+ arm64-v8a only; strip transitive plugin ABIs so the APK matches the supported ABI.
            excludes += listOf("lib/armeabi-v7a/**", "lib/x86/**", "lib/x86_64/**")
        }
    }

    sourceSets {
        getByName("main") {
            // 复用的 Java 电话核心；文件内已带 package app.tailphone.direct.telephony。
            java.srcDir("../../../bridge/telephony")
        }
    }

    buildTypes {
        release {
            // TODO: 发布前替换为正式签名；当前仅为本地调试使用 debug 签名。
            signingConfig = signingConfigs.getByName("debug")
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }

    testOptions {
        unitTests.all {
            it.useJUnit()
            it.outputs.upToDateWhen { false }
            it.testLogging {
                events("passed", "skipped", "failed")
                showStandardStreams = true
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // 仅特权 Instrumentation 进程用于解除 Android 12+ 的 non-SDK 反射限制；不改变系统权限模型。
    implementation("org.lsposed.hiddenapibypass:hiddenapibypass:5.1")
    // Shizuku：以 shell(uid 2000) 身份代发系统服务 binder 调用，替代 adb am instrument 的激活方式。
    // 版本取自 Maven Central maven-metadata.xml 的 <release>（13.1.5，与官方 README 的 maven-central 徽章一致）；
    // api = 运行时 API（rikka.shizuku.Shizuku / ShizukuBinderWrapper），provider = 接收 Shizuku 服务端 binder 的 ContentProvider。
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
    // Shared Go tsnet + Direct v3 + loopback TURN adapter, built by gomobile from mobile/tailbridge/gomobile.
    implementation(files("libs/tailbridge.aar"))
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}

flutter {
    source = "../.."
}
