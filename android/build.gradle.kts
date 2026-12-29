allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

// Redirige build/ vers %LOCALAPPDATA%\GradleBuilds\DocPocketMedoc hors synchronisation Google Drive (evite verrous + 4000+ desktop.ini)
val localCacheBase: String = System.getenv("LOCALAPPDATA") ?: System.getProperty("java.io.tmpdir")
val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir(File(localCacheBase, "GradleBuilds/DocPocketMedoc").absolutePath)
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// Nettoie automatiquement desktop.ini (Google Drive) dans res/assets/build de chaque module avant compilation
subprojects {
    tasks.configureEach {
        if (name.contains("Resources", ignoreCase = true) || name == "preBuild") {
            doFirst {
                val junkNames = setOf("desktop.ini", "Thumbs.db", ".DS_Store")
                val buildDirFile = project.layout.buildDirectory.get().asFile
                val targets = listOf(
                    project.file("src/main/res"),
                    project.file("src/main/assets"),
                    File(buildDirFile, "intermediates/packaged_res"),
                    File(buildDirFile, "intermediates/local_only_symbol_list"),
                    File(buildDirFile, "intermediates/merged_res")
                )
                targets.forEach { dir ->
                    if (dir.exists()) {
                        dir.walkTopDown()
                            .filter { it.isFile && it.name in junkNames }
                            .forEach { it.delete() }
                    }
                }
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
