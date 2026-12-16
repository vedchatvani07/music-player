allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val isWindows = System.getProperty("os.name").lowercase().contains("win")
    if (isWindows && (project.name == "jni" || project.name == "app")) {
        val tempBuildDir = file("${System.getProperty("java.io.tmpdir")}/melo_android_build/${project.name}")
        project.layout.buildDirectory.set(tempBuildDir)
    } else {
        val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
        project.layout.buildDirectory.value(newSubprojectBuildDir)
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
