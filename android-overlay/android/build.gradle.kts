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
// Flutter 模板默认行，不能删：插件子项目（如 android_file_picker）
// 在自己的 build.gradle.kts 里引用 flutter 扩展，靠它在评估前先
// 强制评估 :app 创建该扩展。删掉后插件评估时 flutter 扩展不存在，
// Build APK 直接失败（CI run193）。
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

// 强制 APK 只含 arm64-v8a 原生库。
// workflow 的 --target-platform android-arm64 只决定 Flutter 引擎/AOT 库，
// 插件 AAR 里预编译的 armeabi-v7a/x86_64 .so 仍会被打包
// （beta.8 CI arm64-only 断言即因此失败）。packaging.jniLibs.excludes
// 是打包期硬排除，对 AAR 预编译 .so 同样生效。
// 只在 plugins.withId（AGP 应用、android 扩展已建、:app 评估中）时
// 用反射设置（根脚本 classpath 无 AGP 类型）。不要在
// gradle.projectsEvaluated 阶段改配置：Gradle 禁止在该阶段修改
// 已评估项目的配置，反射调用会抛 BuildOperationInvocationException
// （CI run191）。excludes 一层曾不够（run192 仍含非 arm64 .so），
// 故再加 defaultConfig.ndk.abiFilters 只留 arm64-v8a 双保险：
// abiFilters 对依赖 AAR 的预编译 .so 同样生效。
fun configureArm64Only(appProject: Project) {
    val android = appProject.extensions.findByName("android") ?: return
    fun call(target: Any, method: String): Any? =
        target.javaClass.methods
            .firstOrNull { it.name == method && it.parameterCount == 0 }
            ?.invoke(target)
    val packaging = call(android, "getPackaging")
    val jniLibs = packaging?.let { call(it, "getJniLibs") }
    @Suppress("UNCHECKED_CAST")
    val excludes = jniLibs?.let { call(it, "getExcludes") }
        as? MutableSet<String>
    excludes?.addAll(
        listOf(
            "lib/armeabi/**",
            "lib/armeabi-v7a/**",
            "lib/x86/**",
            "lib/x86_64/**",
            "lib/mips/**",
            "lib/mips64/**",
        )
    )
    val defaultConfig = call(android, "getDefaultConfig")
    val ndk = defaultConfig?.let { call(it, "getNdk") }
    @Suppress("UNCHECKED_CAST")
    val abiFilters = ndk?.let { call(it, "getAbiFilters") }
        as? MutableSet<String>
    abiFilters?.clear()
    abiFilters?.add("arm64-v8a")
    println("arm64-only abiFilters=$abiFilters packaging excludes=$excludes")
}

subprojects {
    if (name == "app") {
        plugins.withId("com.android.application") {
            configureArm64Only(project)
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
