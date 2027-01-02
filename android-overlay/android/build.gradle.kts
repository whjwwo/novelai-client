// 根 build.gradle.kts overlay：CI 脚手架（flutter create）后由
// android-overlay/android/. 合并覆盖 build_app/android/，故此文件
// 必须完整复刻 Flutter 脚手架模板，仅额外禁用 lintVital 任务。
//
// 禁用原因：钉 Flutter 3.50.3 后，release 构建在
// :image_picker_android:lintVitalAnalyzeRelease 崩溃
// （NoSuchMethodError: List.removeLast，lint 与 JDK 不兼容），
// 与业务代码无关。等效于 app 层 lint { checkReleaseBuilds = false }，
// 且覆盖所有子项目（含插件库模块的 lintVitalAnalyzeRelease）。
// lint/JDK 兼容修复后可删掉下方 subprojects 块恢复检查。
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

// 禁用全部子项目的 lintVital* 任务（Analyze/Report/Release），
// 避免 lint 引擎崩溃阻断 assembleRelease。
subprojects {
    tasks.configureEach {
        if (name.startsWith("lintVital")) {
            enabled = false
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
