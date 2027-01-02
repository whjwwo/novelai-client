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

// 强制 APK 只含 arm64-v8a 原生库。
// workflow 的 --target-platform android-arm64 只决定 Flutter 引擎/AOT 库，
// app/build.gradle.kts 里 patch 注入的 ndk.abiFilters += 也只过滤 NDK
// 编译产物，插件 AAR 里预编译的 armeabi-v7a/x86_64 .so 仍会被打包
// （beta.8 CI arm64-only 断言即因此失败）。这里在 :app 评估后用反射
// （根脚本 classpath 无 AGP 类型）三重收口：abiFilters 清空只留 arm64、
// 关 splits.abi、packaging.jniLibs.excludes 排除其它 ABI 的 lib 目录。
// excludes 是打包期硬排除，对 AAR 预编译 .so 同样生效。
subprojects {
    if (name == "app") {
        afterEvaluate {
            val android = extensions.findByName("android")
                ?: return@afterEvaluate
            fun call(target: Any, method: String): Any? =
                target.javaClass.methods
                    .firstOrNull { it.name == method && it.parameterCount == 0 }
                    ?.invoke(target)
            // defaultConfig.ndk.abiFilters：清空后只留 arm64-v8a
            val defaultConfig = call(android, "getDefaultConfig")
            val ndk = defaultConfig?.let { call(it, "getNdk") }
            @Suppress("UNCHECKED_CAST")
            val abiFilters = ndk?.let { call(it, "getAbiFilters") }
                as? MutableSet<String>
            abiFilters?.apply {
                clear()
                add("arm64-v8a")
            }
            // splits.abi 关闭，避免分包逻辑再引入其它 ABI
            val splits = call(android, "getSplits")
            val abiSplit = splits?.let { call(it, "getAbi") }
            abiSplit?.javaClass?.methods
                ?.firstOrNull {
                    it.name == "setEnable" && it.parameterCount == 1
                }
                ?.invoke(abiSplit, false)
            // packaging.jniLibs.excludes：打包期硬排除非 arm64 原生库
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
            println(
                "arm64-only 强制: abiFilters=$abiFilters excludes=$excludes"
            )
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
