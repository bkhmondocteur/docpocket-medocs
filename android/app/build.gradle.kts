import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Clé de signature de version DocPocket (fichiers exclus de git : android/key.properties + android/docpocket-release.jks)
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.docpocket.medocs.docpocket_medocs"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.docpocket.medocs.docpocket_medocs"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String?
            keyPassword = keystoreProperties["keyPassword"] as String?
            storeFile = keystoreProperties["storeFile"]?.let { file(it as String) }
            storePassword = keystoreProperties["storePassword"] as String?
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }

    lint {
        checkReleaseBuilds = false
        abortOnError = false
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

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

// Nettoie automatiquement desktop.ini (Google Drive), Thumbs.db et .DS_Store avant le merge Android res/assets
tasks.register("cleanOsJunkRes") {
    doLast {
        val junkNames = setOf("desktop.ini", "Thumbs.db", ".DS_Store")
        listOf(file("src/main/res"), file("src/main/assets")).forEach { dir ->
            if (dir.exists()) {
                dir.walkTopDown()
                    .filter { it.isFile && it.name in junkNames }
                    .forEach { it.delete() }
            }
        }
    }
}

// Garde-fou : vérifie dès preBuild que versionCode >= dernière version publiée dans Release Final
tasks.register("verifyReleaseVersion") {
    doLast {
        val currentCode = android.defaultConfig.versionCode ?: 0
        val currentName = android.defaultConfig.versionName ?: "?"
        val releaseDir = file("../../Release Final")
        var maxExisting = 0
        var maxName = ""
        if (releaseDir.exists()) {
            val pattern = Regex("""DocPocket-Medocs-v(\d+\.\d+\.(\d+))\.apk""")
            releaseDir.listFiles()?.forEach { f ->
                val m = pattern.matchEntire(f.name)
                if (m != null) {
                    val patchNum = m.groupValues[2].toIntOrNull() ?: 0
                    if (patchNum > maxExisting) {
                        maxExisting = patchNum
                        maxName = m.groupValues[1]
                    }
                }
            }
        }
        println("[DocPocket Version Check] Build actuelle: v$currentName (versionCode=$currentCode) | Derniere dans Release Final: v$maxName ($maxExisting)")
        if (maxExisting > 0 && currentCode < maxExisting) {
            throw GradleException(
                "Blocage preventif: versionCode=$currentCode (< $maxExisting de v$maxName dans Release Final). " +
                "Mettez a jour pubspec.yaml, lib/core/services/app_update_service.dart et version.json (ou passez --build-name/--build-number >= ${maxExisting + 1})."
            )
        }
    }
}

tasks.named("preBuild") {
    dependsOn("cleanOsJunkRes")
    dependsOn("verifyReleaseVersion")
}

// Copie l'APK produit hors Google Drive vers build/app/outputs/... attendu par `flutter build apk`
tasks.matching { it.name == "assembleRelease" }.configureEach {
    doLast {
        val srcApk = layout.buildDirectory.file("outputs/apk/release/app-release.apk").get().asFile
        if (srcApk.exists()) {
            listOf(
                file("../../build/app/outputs/flutter-apk/app-release.apk"),
                file("../../build/app/outputs/apk/release/app-release.apk")
            ).forEach { dest ->
                dest.parentFile.mkdirs()
                srcApk.copyTo(dest, overwrite = true)
            }
        }
    }
}
