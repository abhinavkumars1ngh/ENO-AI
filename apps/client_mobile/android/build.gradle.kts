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
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}

// CameraX 1.6.0 exposes this type to javac but declares it only at runtime.
project(":camera_android_camerax") {
    plugins.withId("com.android.library") {
        dependencies.add("compileOnly", "androidx.concurrent:concurrent-futures:1.1.0")
    }
}

// Legacy plugins (e.g. flutter_pcm_sound) hardcode compileSdk 33, which fails AGP 9 AAR metadata checks.
subprojects {
    if (name != "app") {
        val fixCompileSdk: () -> Unit = {
            plugins.withId("com.android.library") {
                extensions.configure<com.android.build.api.dsl.LibraryExtension>("android") {
                    if ((compileSdk ?: 0) < 35) {
                        compileSdk = 35
                    }
                }
            }
        }
        if (state.executed) fixCompileSdk() else afterEvaluate { fixCompileSdk() }
    }
}
