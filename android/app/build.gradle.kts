import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
}

val localProperties = Properties().apply {
    rootProject.file("local.properties").takeIf { it.exists() }?.inputStream()?.use { load(it) }
}

val mStoreFile = file("keystore.jks")
val mStorePassword: String? = localProperties.getProperty("storePassword")
val mKeyAlias: String? = localProperties.getProperty("keyAlias")
val mKeyPassword: String? = localProperties.getProperty("keyPassword")
val isRelease = mStoreFile.exists() && mStorePassword != null && mKeyAlias != null && mKeyPassword != null

// 将本次构建的手机源码放入 APK，运行时资源直接复用 Flutter 已打包的副本。
val clientSourceAssets = layout.buildDirectory.dir("generated/clientSource/assets")
val packageClientSource = tasks.register<Exec>("packageClientSource") {
    workingDir(rootProject.projectDir.parentFile)
    commandLine("python3", "scripts/android_source.py", "prepare", clientSourceAssets.get().asFile.absolutePath,
        flutter.versionName + "+" + flutter.versionCode)
    outputs.dir(clientSourceAssets)
    outputs.upToDateWhen { false }
}
tasks.matching { it.name == "mergeReleaseAssets" }.configureEach {
    dependsOn(packageClientSource)
}

android {
    sourceSets.getByName("release").assets.srcDir(clientSourceAssets)
    namespace = "com.miaomiaowux.app.rust"
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    sourceSets.getByName("main").java.srcDir("src/rustTun")

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.miaomiaowux.app.rust"
        minSdk = 28
        ndk.abiFilters.add("arm64-v8a")
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (isRelease) {
            create("release") {
                storeFile = mStoreFile
                storePassword = mStorePassword
                keyAlias = mKeyAlias
                keyPassword = mKeyPassword
                // MeowX：v1（JAR）签名也带上。minSdk >= 24 时 AGP 默认只签 v2，包里没有 META-INF/*.SF、*.RSA；
                // OPPO / realme / 一加（ColorOS）的安装器自己先找这些文件，找不到就报
                // 「解析失败：安装包没有签名文件」，根本不交给系统去验 v2。
                enableV1Signing = true
                enableV2Signing = true
            }
        }
    }

    buildTypes {
        debug {
            isMinifyEnabled = false
            applicationIdSuffix = ".debug"
        }
        release {
            isMinifyEnabled = true
            isDebuggable = false
            signingConfig = signingConfigs.getByName(if (isRelease) "release" else "debug")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
            // Cargo already strips this library and build.sh checks its exported symbols.
            keepDebugSymbols.add("**/libmeow_rust_tunnel.so")
            // Flutter also adds debug-engine ABIs after defaultConfig is evaluated.
            excludes.addAll(listOf("**/armeabi-v7a/**", "**/x86/**", "**/x86_64/**"))
        }
    }

    applicationVariants.all {
        outputs.all {
            (this as? com.android.build.gradle.internal.api.ApkVariantOutputImpl)?.versionCodeOverride = flutter.versionCode
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    // 内核在子模块 core/（mmwx-group/meowX-rust-core），scripts/build-android.sh 先跑它的 build.sh 出 aar
    val rustCore = rootProject.file("../core/build/MeowRustTunnel-arm64.aar")
    require(rustCore.isFile) { "请先执行 git submodule update --init 与 bash core/build.sh 构建 Rust 内核" }
    implementation(files(rustCore))
    implementation("com.google.code.gson:gson:2.10.1")
    implementation("com.android.tools.smali:smali-dexlib2:3.0.9") {
        exclude(group = "com.google.guava", module = "guava")
    }
    implementation("androidx.core:core-splashscreen:1.0.1")
}

configurations.all {
    resolutionStrategy {
        eachDependency {
            if (requested.group == "androidx.datastore") useVersion("1.1.2")
        }
    }
}
