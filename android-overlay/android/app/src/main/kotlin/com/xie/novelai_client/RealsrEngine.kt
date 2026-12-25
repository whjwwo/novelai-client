package com.xie.novelai_client

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min
import kotlin.random.Random

/**
 * RealSR 超分原生层。
 *
 * 引擎二进制来自 Xie 独立分支 APK 的 assets/realsr（realsr-ncnn / magick），
 * 接入时改名为 lib*.so 放进 jniLibs/arm64-v8a，靠 extractNativeLibs=true +
 * useLegacyPackaging=true 在安装时解压到 nativeLibraryDir，再从该目录 exec。
 * 这是高 targetSdk 下唯一允许执行自带 ELF 的位置（可写目录 exec 会被 W^X 拦截）。
 * libncnn.so / libc++_shared.so / libomp.so 与引擎同目录，靠 LD_LIBRARY_PATH 定位。
 * 模型（.param/.bin）与 magick 的 colors.xml/delegates.xml 不需要执行权限，
 * 以 Flutter assets 形式打包，首次使用时释放到 filesDir/realsr/。
 *
 * 通道协议见 docs/realsr-native.md。
 */
class RealsrEngine(private val context: Context) {

    companion object {
        const val METHOD_CHANNEL = "novelai_client/realsr"
        const val EVENT_CHANNEL = "novelai_client/realsr_progress"

        private const val ENGINE_SO = "librealsr.so"   // 原 realsr-ncnn
        private const val MAGICK_SO = "libmagick.so"   // 原 magick
        private const val ASSETS_VERSION = "v1"

        /** PNG 中一律剔除的元数据块（文本/EXIF/时间/伽马等非像素信息）。 */
        private val FORBIDDEN_PNG_CHUNKS = setOf(
            "tEXt", "iTXt", "zTXt", "eXIf", "tIME", "iCCP", "sRGB", "gAMA",
            "cHRM", "sBIT", "bKGD", "hIST", "pHYs", "sPLT", "oFFs",
            "pCAL", "sCAL", "fRAc", "gIFg", "gIFt", "gIFx"
        )
        // 注意：tRNS 是透明度数据而非元数据，不在禁用之列，以免破坏真透明图；
        // 像素级擦洗已处理 alpha 通道本身。

        /** NovelAI Stealth 隐写头候选（alpha 通道 LSB 隐写）。 */
        private val STEALTH_MAGICS = listOf(
            "novelai/stealth", "stealth_pnginfo", "stealth_pngcomp", "novelai"
        )

        private val PERCENT_REGEX = Regex("""(\d+(?:\.\d+)?)\s*%""")
        private val MODEL_DIR_REGEX = Regex("""models-[A-Za-z0-9._-]+""")
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "realsr-engine").apply { isDaemon = true }
    }
    private val busy = AtomicBoolean(false)

    @Volatile private var eventSink: EventChannel.EventSink? = null
    @Volatile private var currentProcess: Process? = null
    @Volatile private var cancelled: Boolean = false

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isSupported" -> result.success(isSupported())
                "cancel" -> result.success(cancelCurrent())
                "upscale" -> {
                    val args = call.arguments as? Map<*, *>
                    if (args == null) {
                        result.error("BAD_ARGS", "upscale 参数必须是 Map", null)
                    } else {
                        upscale(args, result)
                    }
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }
                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            }
        )
    }

    // ------------------------------------------------------------------ 基础

    private fun nativeLibDir(): File = File(context.applicationInfo.nativeLibraryDir)

    fun isSupported(): Boolean {
        val arm64 = Build.SUPPORTED_ABIS?.any { it == "arm64-v8a" } == true
        val engine = File(nativeLibDir(), ENGINE_SO)
        val magick = File(nativeLibDir(), MAGICK_SO)
        // 引擎与 magick 都要在且可执行，避免假阳性到运行才失败
        return arm64 && engine.exists() && engine.canExecute() &&
            magick.exists() && magick.canExecute()
    }

    private fun cancelCurrent(): Boolean {
        cancelled = true
        val p = currentProcess
        if (p != null) {
            p.destroy()
            // 宽限后强杀，避免引擎忽略 SIGTERM 一直占 busy
            mainHandler.postDelayed({
                try { if (p.isAlive) p.destroyForcibly() } catch (_: Exception) {}
            }, 3000)
        }
        return p != null
    }

    private fun emitProgress(stage: String, percent: Double, message: String) {
        val payload = mapOf<String, Any>(
            "stage" to stage,
            "percent" to percent,
            "message" to message
        )
        mainHandler.post { eventSink?.success(payload) }
    }

    private fun fail(result: MethodChannel.Result, code: String, message: String) {
        mainHandler.post { result.error(code, message, null) }
    }

    private fun checkCancelled() {
        if (cancelled) throw EngineException("CANCELLED", "任务已取消")
    }

    private class EngineException(val code: String, message: String) : Exception(message)

    // ------------------------------------------------------------ assets 释放

    /**
     * 把打包的模型与 magick 配置释放到 filesDir/realsr/。
     * Flutter assets 在 APK 内的真实路径是 flutter_assets/assets/realsr/…，
     * 同时兼容直接放在 android assets 下的两种布局，逐个探测。
     */
    private fun ensureAssetsReleased(): File {
        val root = File(context.filesDir, "realsr")
        val marker = File(root, ".released_$ASSETS_VERSION")
        // 校验关键模型文件齐全且非空，损坏/被删自动重新释放（自愈）
        val expected = listOf(
            "models-Real-ESRGANv3-anime/x2.param", "models-Real-ESRGANv3-anime/x2.bin",
            "models-Real-ESRGANv3-anime/x3.param", "models-Real-ESRGANv3-anime/x3.bin",
            "models-Real-ESRGANv3-anime/x4.param", "models-Real-ESRGANv3-anime/x4.bin",
            "models-Real-ESRGAN-anime/x4.param", "models-Real-ESRGAN-anime/x4.bin",
            "models-RealeSR-general-v3/x4.param", "models-RealeSR-general-v3/x4.bin",
            "colors.xml", "delegates.xml"
        )
        if (marker.exists() && expected.all { val f = File(root, it); f.exists() && f.length() > 0 }) {
            return root
        }

        val assetRoot = listOf(
            "flutter_assets/assets/realsr", "assets/realsr", "realsr"
        ).firstOrNull { path ->
            try {
                !context.assets.list(path).isNullOrEmpty()
            } catch (e: IOException) {
                false
            }
        } ?: throw EngineException(
            "ASSETS_MISSING",
            "APK 内找不到 realsr assets（检查 pubspec.yaml 是否声明 assets/realsr/ 各子目录）"
        )

        root.mkdirs()
        copyAssetTree(assetRoot, root)
        marker.writeText(ASSETS_VERSION)
        return root
    }

    private fun copyAssetTree(assetPath: String, destDir: File) {
        val children = context.assets.list(assetPath) ?: return
        if (children.isEmpty()) {
            // 叶子文件
            destDir.parentFile?.mkdirs()
            context.assets.open(assetPath).use { input ->
                FileOutputStream(destDir).use { output -> input.copyTo(output) }
            }
            return
        }
        destDir.mkdirs()
        for (child in children) {
            copyAssetTree("$assetPath/$child", File(destDir, child))
        }
    }

    // ------------------------------------------------------------------ 主流程

    private fun upscale(args: Map<*, *>, result: MethodChannel.Result) {
        val inputPath = args["inputPath"] as? String
        val outputPath = args["outputPath"] as? String
        val modelDirName = args["modelDirName"] as? String
        val modelDirPath = args["modelDirPath"] as? String
        val scale = (args["scale"] as? Number)?.toInt()
        val stripMetadata = args["stripMetadata"] as? Boolean ?: true
        val deepAntiWatermark = args["deepAntiWatermark"] as? Boolean ?: false

        if (inputPath.isNullOrEmpty() || outputPath.isNullOrEmpty() ||
            modelDirName.isNullOrEmpty() || scale == null
        ) {
            result.error(
                "BAD_ARGS",
                "必填参数：inputPath, outputPath, modelDirName, scale", null
            )
            return
        }
        if (!MODEL_DIR_REGEX.matches(modelDirName)) {
            result.error("BAD_ARGS", "非法 modelDirName: $modelDirName", null)
            return
        }
        if (scale !in 2..4) {
            result.error("BAD_ARGS", "scale 只支持 2/3/4，收到 $scale", null)
            return
        }
        if (!busy.compareAndSet(false, true)) {
            result.error("BUSY", "已有超分任务在运行，先 cancel 或等它完成", null)
            return
        }
        cancelled = false

        executor.execute {
            try {
                val out = runUpscale(
                    File(inputPath), File(outputPath), modelDirName, scale,
                    stripMetadata, deepAntiWatermark, modelDirPath
                )
                mainHandler.post { result.success(out) }
            } catch (e: EngineException) {
                fail(result, e.code, e.message ?: e.code)
            } catch (e: OutOfMemoryError) {
                fail(result, "OOM", "内存不足：图片过大，擦除管线解码失败")
            } catch (e: Exception) {
                fail(result, "INTERNAL", "${e.javaClass.simpleName}: ${e.message}")
            } finally {
                busy.set(false)
                currentProcess = null
            }
        }
    }

    private fun runUpscale(
        input: File, output: File, modelDirName: String, scale: Int,
        stripMetadata: Boolean, deepAntiWatermark: Boolean,
        modelDirPath: String? = null
    ): Map<String, Any> {
        if (!isSupported()) {
            throw EngineException(
                "UNSUPPORTED",
                "设备非 arm64-v8a 或 nativeLibraryDir 下没有 $ENGINE_SO" +
                    "（检查 extractNativeLibs/useLegacyPackaging 是否生效）"
            )
        }
        if (!input.exists()) throw EngineException("BAD_ARGS", "输入文件不存在: ${input.path}")
        // 输入格式与输出尺寸上限（与 Dart 层双重拦截）
        val (inW, inH) = imageSize(input)
        if (inW <= 0 || inH <= 0) {
            throw EngineException("BAD_ARGS", "无法解码输入图片（仅支持 PNG/JPEG/WebP）")
        }
        val outW = inW.toLong() * scale
        val outH = inH.toLong() * scale
        if (outW > 8192 || outH > 8192 || outW * outH > 50000000L) {
            throw EngineException("TOO_LARGE", "输出 ${outW}x$outH 超过上限，请降低倍数")
        }

        emitProgress("准备", 0.0, "释放模型并准备引擎")
        val realsrHome = ensureAssetsReleased()
        // 可选下载模型在文档目录（app_flutter，与 filesDir 同级）：
        // 只允许 filesDir 或 app_flutter 内的绝对路径
        val modelDir = if (!modelDirPath.isNullOrEmpty()) {
            val dir = File(modelDirPath).canonicalFile
            val filesHome = context.filesDir.canonicalFile
            val docsHome = File(filesHome.parentFile, "app_flutter").canonicalFile
            val allowed = listOf(filesHome, docsHome).any {
                dir.path.startsWith(it.path + File.separator)
            }
            if (!allowed) {
                throw EngineException("BAD_ARGS", "非法 modelDirPath: $modelDirPath")
            }
            dir
        } else {
            File(realsrHome, modelDirName)
        }
        val param = File(modelDir, "x$scale.param")
        val bin = File(modelDir, "x$scale.bin")
        if (!param.exists() || !bin.exists()) {
            throw EngineException(
                "MODEL_MISSING",
                "模型 $modelDirName 不提供 x$scale（缺 ${param.name}/${bin.name}）"
            )
        }

        val tmpDir = File(context.cacheDir, "realsr_tmp").apply { mkdirs() }
        val tmpOutput = File(tmpDir, "upscaled_${System.nanoTime()}.png")
        output.parentFile?.mkdirs()

        var success = false
        try {
            // ---------------- 推理 ----------------
            emitProgress("放大", -1.0, "放大中（$modelDirName x$scale）")
            runEngineChecked(input, tmpOutput, modelDir, scale, outW * outH)
            checkCancelled()

            val report = StringBuilder()
            var stripped = false

            if (stripMetadata) {
                emitProgress("擦除", -1.0, "擦除元数据与隐写")
                stripped = stripPipeline(tmpOutput, output, realsrHome, deepAntiWatermark, report)
            } else {
                tmpOutput.copyTo(output, overwrite = true)
                report.appendLine("stripMetadata=false：直接拷贝推理结果，未做任何擦除")
            }
            checkCancelled()

            // ---------------- 验证 ----------------
            emitProgress("检测", -1.0, "回读检测输出文件")
            val verify = verifyOutput(output, stripMetadata)
            report.append(verify.text)
            if (stripMetadata) stripped = stripped && verify.clean

            val (w, h) = imageSize(output)
            success = true
            emitProgress("完成", 1.0, "完成 ${w}x$h")
            return mapOf(
                "outputPath" to output.absolutePath,
                "width" to w,
                "height" to h,
                "stripped" to stripped,
                "verifyReport" to report.toString().trim()
            )
        } finally {
            tmpOutput.delete()
            // 失败/取消清理半成品输出，避免孤儿文件
            if (!success) {
                try { if (output.exists()) output.delete() } catch (_: Exception) {}
                try { File(output.parentFile, output.name + ".magick.png").delete() } catch (_: Exception) {}
            }
        }
    }

    /**
     * 执行 librealsr.so（realsr-ncnn）并校验产出完整性。
     *
     * beta.16 实机：x4plus x4（3328x4864）对比图右侧底部约 1/5 空白，
     * 引擎退出码 0、尺寸正确，但底部行带未写出（透明）。大输出时
     * Vulkan 自动 tile 过大是首要嫌疑：先以 -t 128 小 tile 跑，产出
     * 不完整或引擎报错再退回自动 tile；小输出顺序相反。-t 若不被
     * 分支二进制支持会直接报错退出，退回路径保证不比旧版更差。
     * 两次都不完整则报错，绝不把带空白的图存进画廊。
     */
    private fun runEngineChecked(
        input: File, tmpOutput: File, modelDir: File, scale: Int, outPixels: Long
    ) {
        // x4plus（23 块 RRDB）tile128 切太碎、极慢：256 优先，
        // 产出不完整再退 128、自动 tile，完整性校验兜底不存空白图。
        val heavy = modelDir.name.contains("x4plus", ignoreCase = true)
        val attempts: List<Int?> = when {
            heavy && outPixels > 6_000_000L -> listOf(256, 128, null)
            outPixels > 6_000_000L -> listOf(128, null)
            else -> listOf(null, 128)
        }
        var lastError: EngineException? = null
        for ((i, tile) in attempts.withIndex()) {
            if (i > 0) {
                emitProgress("放大", -1.0, "产出不完整，换 tile 重试")
                tmpOutput.delete()
            }
            try {
                runEngine(input, tmpOutput, modelDir, scale, tile)
            } catch (e: EngineException) {
                if (e.code == "CANCELLED" || e.code == "TIMEOUT") throw e
                lastError = e
                continue
            }
            if (!tmpOutput.exists() || tmpOutput.length() == 0L) {
                lastError = EngineException("ENGINE_FAILED", "引擎退出正常但没有产出文件")
                continue
            }
            if (outputComplete(input, tmpOutput)) return
            lastError = EngineException(
                "ENGINE_INCOMPLETE",
                "超分产出底部/右侧为空白（引擎未写完），已重试仍不完整，请换模型或降低倍数"
            )
        }
        throw lastError ?: EngineException("ENGINE_FAILED", "引擎失败")
    }

    /** 抽查产出底部与右侧行带：整带透明/纯黑而原图对应带不空 = 未写完。 */
    private fun outputComplete(input: File, output: File): Boolean {
        return try {
            val (ow, oh) = imageSize(output)
            if (ow <= 0 || oh <= 0) return false
            val bandH = max(4, oh / 50)
            val bandW = max(4, ow / 50)
            val outBottom = blankFraction(output, Rect(0, oh - bandH, ow, oh))
            val outRight = blankFraction(output, Rect(ow - bandW, 0, ow, oh))
            if (outBottom < 0.95 && outRight < 0.95) return true
            val (iw, ih) = imageSize(input)
            if (iw <= 0 || ih <= 0) return false
            val inBandH = max(2, ih / 50)
            val inBandW = max(2, iw / 50)
            val inBottom = blankFraction(input, Rect(0, ih - inBandH, iw, ih))
            val inRight = blankFraction(input, Rect(iw - inBandW, 0, iw, ih))
            // 原图对应带本身就空（真透明/纯黑边）不算产出残缺
            (outBottom < 0.95 || inBottom >= 0.95) &&
                (outRight < 0.95 || inRight >= 0.95)
        } catch (_: Exception) {
            true // 校验本身失败不阻断正常产出
        }
    }

    /** 区域内透明或纯黑像素占比（降采样抽查，避免全图解码）。 */
    private fun blankFraction(file: File, rect: Rect): Double {
        val decoder = BitmapRegionDecoder.newInstance(file.absolutePath, false)
            ?: return 0.0
        try {
            val opts = BitmapFactory.Options().apply { inSampleSize = 8 }
            val bmp = decoder.decodeRegion(rect, opts) ?: return 0.0
            try {
                val px = IntArray(bmp.width * bmp.height)
                bmp.getPixels(px, 0, bmp.width, 0, 0, bmp.width, bmp.height)
                if (px.isEmpty()) return 0.0
                var blank = 0
                for (p in px) {
                    val a = (p ushr 24) and 0xFF
                    if (a < 16 || (p and 0xFFFFFF) == 0) blank++
                }
                return blank.toDouble() / px.size
            } finally {
                bmp.recycle()
            }
        } finally {
            decoder.recycle()
        }
    }

    private fun runEngine(
        input: File, tmpOutput: File, modelDir: File, scale: Int, tile: Int?
    ) {
        val engine = File(nativeLibDir(), ENGINE_SO)
        val cmd = mutableListOf(
            engine.absolutePath,
            "-i", input.absolutePath,
            "-o", tmpOutput.absolutePath,
            "-m", modelDir.absolutePath,
            "-s", scale.toString()
        )
        if (tile != null) {
            cmd.add("-t")
            cmd.add(tile.toString())
        }
        val logTail = java.util.ArrayDeque<String>()
        val exit = runProcess(cmd, timeoutMs = 600_000L) { line ->
            if (logTail.size >= 40) logTail.removeFirst()
            logTail.addLast(line)
            PERCENT_REGEX.find(line)?.groupValues?.get(1)?.toDoubleOrNull()?.let { pct ->
                emitProgress("放大", (pct / 100.0).coerceIn(0.0, 1.0), line.trim())
            }
        }
        if (cancelled) throw EngineException("CANCELLED", "任务已取消")
        if (exit == -1) throw EngineException("TIMEOUT", "推理超时（10 分钟），已终止引擎")
        if (exit != 0) {
            throw EngineException(
                "ENGINE_FAILED",
                "realsr-ncnn 退出码 $exit，日志尾部：\n" + logTail.joinToString("\n")
            )
        }
    }

    /**
     * 通用进程执行：LD_LIBRARY_PATH 指向 nativeLibraryDir（libncnn/libc++_shared/
     * libomp 都在那里），合并 stderr，逐行回调。timeoutMs>0 时超时销毁进程。
     * 返回退出码；超时返回 -1。
     */
    private fun runProcess(
        cmd: List<String>,
        timeoutMs: Long,
        extraEnv: Map<String, String> = emptyMap(),
        onLine: (String) -> Unit
    ): Int {
        val pb = ProcessBuilder(cmd)
        pb.redirectErrorStream(true)
        val env = pb.environment()
        env["LD_LIBRARY_PATH"] = nativeLibDir().absolutePath
        env["HOME"] = context.filesDir.absolutePath
        env["TMPDIR"] = context.cacheDir.absolutePath
        env.putAll(extraEnv)

        val process = try {
            pb.start()
        } catch (e: IOException) {
            throw EngineException(
                "EXEC_FAILED",
                "无法执行 ${cmd.firstOrNull()}：${e.message}" +
                    "（nativeLibraryDir exec 受 extractNativeLibs/useLegacyPackaging 影响）"
            )
        }
        currentProcess = process
        val finished = AtomicBoolean(false)
        val timedOut = AtomicBoolean(false)
        if (timeoutMs > 0) {
            mainHandler.postDelayed({
                if (!finished.get()) {
                    timedOut.set(true)
                    process.destroy()
                    mainHandler.postDelayed({
                        try { if (process.isAlive) process.destroyForcibly() } catch (_: Exception) {}
                    }, 3000)
                }
            }, timeoutMs)
        }
        try {
            process.inputStream.bufferedReader().useLines { lines ->
                lines.forEach { onLine(it) }
            }
            val exit = process.waitFor()
            finished.set(true)
            return if (timedOut.get()) -1 else exit
        } finally {
            finished.set(true)
            if (currentProcess === process) currentProcess = null
        }
    }

    // ------------------------------------------------------------ 擦除管线
    // 移植 Xie 的 MetadataStripper 设计：PNG 禁用块剔除 → Stealth 检测 →
    // 像素擦洗 →（可选）深度去水印 → magick 第二道 → 回读验证。
    // 原生部分不依赖 magick，magick 失败只记录报告、不阻断。

    private fun stripPipeline(
        tmpOutput: File, output: File, realsrHome: File,
        deepAntiWatermark: Boolean, report: StringBuilder
    ): Boolean {
        // a) PNG 禁用块剔除（纯字节解析，先作用于推理中间文件）
        val removed = stripPngChunksInPlace(tmpOutput)
        report.appendLine(
            if (removed.isEmpty()) "PNG 块剔除：无禁用块"
            else "PNG 块剔除：移除 ${removed.joinToString(",")}"
        )
        checkCancelled()

        // 解码像素。内存注意：超分后可能是 4K 级图片，ARGB_8888 全图约
        // 宽*高*4 字节（4096x4096≈64MB）。这里必须全图解码才能逐像素擦洗；
        // 后续扫描/擦洗按行带（256 行）分块 getPixels/setPixels，避免再分配
        // 一整幅 IntArray。若实机 OOM，应改 BitmapRegionDecoder 分块解码+
        // 流式 PNG 编码，当前先靠行带分块把额外内存压到一带大小。
        val decodeOpts = BitmapFactory.Options().apply {
            inMutable = true
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeFile(tmpOutput.absolutePath, decodeOpts)
            ?: throw EngineException("STRIP_FAILED", "无法解码推理输出 PNG")
        var bitmap: Bitmap = if (decoded.config == Bitmap.Config.ARGB_8888 && decoded.isMutable) {
            decoded
        } else {
            val copy = decoded.copy(Bitmap.Config.ARGB_8888, true)
            if (copy !== decoded) decoded.recycle()
            copy ?: throw EngineException("STRIP_FAILED", "Bitmap 转 ARGB_8888 失败")
        }

        try {
            // b) Stealth 检测 + 真透明判断（同一遍行带扫描）
            val scan = scanAlpha(bitmap)
            report.appendLine(
                "Stealth 检测（擦除前）：${if (scan.stealthFound) "发现隐写头 ${scan.stealthMagic}" else "未发现"}"
            )
            report.appendLine(
                "透明判断：minAlpha=${scan.minAlpha}，" +
                    if (scan.realTransparency) "真透明，保留 alpha 仅擦洗 LSB"
                    else "无真透明，alpha 全部置 255"
            )
            checkCancelled()

            // c) 像素擦洗：alpha 置 255（或擦 LSB）+ RGB 最低位随机化，破坏 LSB 隐写
            val rng = Random(System.nanoTime())
            scrubPixels(bitmap, forceOpaque = !scan.realTransparency, dither = false, rng = rng)
            report.appendLine("像素擦洗：alpha ${if (scan.realTransparency) "LSB 随机化" else "置 255"}，RGB 最低位随机化")
            checkCancelled()

            // d) 深度去水印：微裁剪 1px 后缩放回原尺寸 + 每通道 ±1 感知抖动，
            //    破坏 DWT/DCT 频域水印的对齐与统计特征
            if (deepAntiWatermark && bitmap.width > 4 && bitmap.height > 4) {
                val w = bitmap.width
                val h = bitmap.height
                val cropped = Bitmap.createBitmap(bitmap, 1, 1, w - 2, h - 2)
                val rescaled = Bitmap.createScaledBitmap(cropped, w, h, true)
                if (cropped !== bitmap && cropped !== rescaled) cropped.recycle()
                if (rescaled !== bitmap) bitmap.recycle()
                bitmap = if (rescaled.isMutable && rescaled.config == Bitmap.Config.ARGB_8888) {
                    rescaled
                } else {
                    val copy = rescaled.copy(Bitmap.Config.ARGB_8888, true)
                    if (copy !== rescaled) rescaled.recycle()
                    copy ?: throw EngineException("STRIP_FAILED", "微裁剪后 Bitmap 转换失败")
                }
                scrubPixels(bitmap, forceOpaque = !scan.realTransparency, dither = true, rng = rng)
                report.appendLine("深度去水印：微裁剪 1px 重采样 + ±1 感知抖动")
                checkCancelled()
            }

            // 重新编码 PNG 写入 outputPath（Bitmap 编码不写任何文本/EXIF 块）
            BufferedOutputStream(FileOutputStream(output)).use { out ->
                if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)) {
                    throw EngineException("STRIP_FAILED", "PNG 重新编码失败")
                }
            }
        } finally {
            bitmap.recycle()
        }
        checkCancelled()

        // e) magick 第二道：-strip 再清一遍；失败不阻断，原生结果保留
        val magickNote = runMagickStrip(output, realsrHome)
        report.appendLine(magickNote)
        // magick 写 PNG 可能带 tIME 等块，再过一遍字节级剔除兜底
        val removed2 = stripPngChunksInPlace(output)
        if (removed2.isNotEmpty()) {
            report.appendLine("magick 后块剔除：移除 ${removed2.joinToString(",")}")
        }
        return true
    }

    private data class AlphaScan(
        val minAlpha: Int,
        val realTransparency: Boolean,
        val stealthFound: Boolean,
        val stealthMagic: String?
    )

    /** 行带扫描 alpha：最小 alpha + 前部像素 alpha LSB 拼字节查 Stealth 头。 */
    private fun scanAlpha(bitmap: Bitmap): AlphaScan {
        val w = bitmap.width
        val h = bitmap.height
        var minAlpha = 255
        // Stealth 头在前部像素即可判定，取前 8192 个像素的 alpha LSB（1024 字节）
        val stealthBits = ArrayList<Int>(8192)
        val bandRows = 256
        val row = IntArray(w * min(bandRows, h))
        var y = 0
        while (y < h) {
            checkCancelled()
            val rows = min(bandRows, h - y)
            bitmap.getPixels(row, 0, w, 0, y, w, rows)
            val count = w * rows
            for (i in 0 until count) {
                val a = (row[i] ushr 24) and 0xFF
                if (a < minAlpha) minAlpha = a
                if (stealthBits.size < 8192) stealthBits.add(a and 1)
            }
            y += rows
        }
        val magic = findStealthMagic(stealthBits)
        // Stealth 隐写只会让 alpha 在 254/255 间跳；minAlpha 明显低于 250 才算真透明
        return AlphaScan(minAlpha, minAlpha < 250, magic != null, magic)
    }

    /** alpha LSB 按 MSB-first 与 LSB-first 两种拼法都查一遍隐写头字符串。 */
    private fun findStealthMagic(bits: List<Int>): String? {
        if (bits.size < 64) return null
        for (msbFirst in listOf(true, false)) {
            val bytes = ByteArray(bits.size / 8)
            for (i in bytes.indices) {
                var v = 0
                for (j in 0 until 8) {
                    val bit = bits[i * 8 + j]
                    v = if (msbFirst) (v shl 1) or bit else v or (bit shl j)
                }
                bytes[i] = v.toByte()
            }
            val text = String(bytes, Charsets.ISO_8859_1).lowercase()
            for (magic in STEALTH_MAGICS) {
                if (text.contains(magic)) return magic
            }
        }
        return null
    }

    /**
     * 行带像素擦洗。dither=false：RGB 最低位随机化；
     * dither=true（深度去水印）：每通道 ±1 伪随机抖动（同样破坏 LSB）。
     */
    private fun scrubPixels(bitmap: Bitmap, forceOpaque: Boolean, dither: Boolean, rng: Random) {
        val w = bitmap.width
        val h = bitmap.height
        val bandRows = 256
        val row = IntArray(w * min(bandRows, h))
        var y = 0
        while (y < h) {
            checkCancelled()
            val rows = min(bandRows, h - y)
            bitmap.getPixels(row, 0, w, 0, y, w, rows)
            val count = w * rows
            for (i in 0 until count) {
                val px = row[i]
                var a = (px ushr 24) and 0xFF
                var r = (px ushr 16) and 0xFF
                var g = (px ushr 8) and 0xFF
                var b = px and 0xFF
                a = if (forceOpaque) 255 else (a and 0xFE) or rng.nextInt(2)
                if (dither) {
                    r = (r + rng.nextInt(-1, 2)).coerceIn(0, 255)
                    g = (g + rng.nextInt(-1, 2)).coerceIn(0, 255)
                    b = (b + rng.nextInt(-1, 2)).coerceIn(0, 255)
                } else {
                    r = (r and 0xFE) or rng.nextInt(2)
                    g = (g and 0xFE) or rng.nextInt(2)
                    b = (b and 0xFE) or rng.nextInt(2)
                }
                row[i] = (a shl 24) or (r shl 16) or (g shl 8) or b
            }
            bitmap.setPixels(row, 0, w, 0, y, w, rows)
            y += rows
        }
    }

    /**
     * magick -strip 第二道工序。magick 依赖 libc++_shared.so/libomp.so，
     * 与 libmagick.so 同在 nativeLibraryDir；colors.xml/delegates.xml 在
     * filesDir/realsr，靠 MAGICK_CONFIGURE_PATH 定位。任何失败只返回说明。
     */
    private fun runMagickStrip(output: File, realsrHome: File): String {
        val magick = File(nativeLibDir(), MAGICK_SO)
        if (!magick.exists()) return "magick 第二道：跳过（nativeLibraryDir 无 $MAGICK_SO）"
        val tmp = File(output.parentFile, output.name + ".magick.png")
        return try {
            val log = StringBuilder()
            val exit = runProcess(
                cmd = listOf(magick.absolutePath, output.absolutePath, "-strip", tmp.absolutePath),
                timeoutMs = 180_000L,
                extraEnv = mapOf(
                    "MAGICK_CONFIGURE_PATH" to realsrHome.absolutePath,
                    "MAGICK_HOME" to realsrHome.absolutePath
                )
            ) { line -> if (log.length < 2000) log.appendLine(line) }
            when {
                cancelled -> "magick 第二道：已取消，保留原生擦除结果"
                exit == 0 && tmp.exists() && tmp.length() > 0 -> {
                    val before = imageSize(output)
                    val after = imageSize(tmp)
                    if (before == after && after.first > 0) {
                        tmp.copyTo(output, overwrite = true)
                        "magick 第二道：-strip 成功"
                    } else {
                        "magick 第二道：尺寸变化 $before->$after，保留原生擦除结果"
                    }
                }
                else -> "magick 第二道：失败（退出码 $exit），保留原生擦除结果。日志：${log.toString().trim().take(500)}"
            }
        } catch (e: Exception) {
            "magick 第二道：异常 ${e.message}，保留原生擦除结果"
        } finally {
            tmp.delete()
        }
    }

    // ------------------------------------------------------------ PNG 块与验证

    /** 列出 PNG 全部块类型；非 PNG 返回空表。 */
    private fun listPngChunks(file: File): List<String> {
        val bytes = file.readBytes()
        return parsePngChunks(bytes).map { it.first }
    }

    /** 返回 (块类型, 起始偏移含长度字段, 总长含长度+类型+数据+CRC) 列表。 */
    private fun parsePngChunks(bytes: ByteArray): List<Triple<String, Int, Int>> {
        val signature = byteArrayOf(
            0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A
        )
        if (bytes.size < 8 || !bytes.copyOfRange(0, 8).contentEquals(signature)) {
            return emptyList()
        }
        val chunks = ArrayList<Triple<String, Int, Int>>()
        var offset = 8
        while (offset + 12 <= bytes.size) {
            val length = ((bytes[offset].toInt() and 0xFF) shl 24) or
                ((bytes[offset + 1].toInt() and 0xFF) shl 16) or
                ((bytes[offset + 2].toInt() and 0xFF) shl 8) or
                (bytes[offset + 3].toInt() and 0xFF)
            if (length < 0 || offset + 12 + length > bytes.size) break
            val type = String(bytes, offset + 4, 4, Charsets.US_ASCII)
            chunks.add(Triple(type, offset, 12 + length))
            offset += 12 + length
            if (type == "IEND") break
        }
        return chunks
    }

    /** 纯字节重写 PNG，剔除禁用块；返回被移除的块类型（去重）。非 PNG 不动。 */
    private fun stripPngChunksInPlace(file: File): List<String> {
        val bytes = file.readBytes()
        val chunks = parsePngChunks(bytes)
        if (chunks.isEmpty()) return emptyList()
        val removed = chunks.map { it.first }.filter { it in FORBIDDEN_PNG_CHUNKS }.distinct()
        if (removed.isEmpty()) return emptyList()
        FileOutputStream(file).use { out ->
            out.write(bytes, 0, 8)
            for ((type, start, total) in chunks) {
                if (type !in FORBIDDEN_PNG_CHUNKS) out.write(bytes, start, total)
            }
        }
        return removed
    }

    private data class VerifyResult(val clean: Boolean, val text: String)

    /** 回读验证：禁用块 + Stealth 头（区域解码只读顶部条带，省内存）。 */
    private fun verifyOutput(output: File, expectStripped: Boolean): VerifyResult {
        val sb = StringBuilder()
        val chunks = listPngChunks(output)
        val forbiddenLeft = chunks.filter { it in FORBIDDEN_PNG_CHUNKS }.distinct()
        sb.appendLine("验证 PNG 块：${if (chunks.isEmpty()) "非 PNG" else chunks.joinToString(",")}")
        sb.appendLine(
            "验证禁用块：${if (forbiddenLeft.isEmpty()) "无" else "残留 " + forbiddenLeft.joinToString(",")}"
        )

        var stealthLeft: String? = null
        try {
            val (w, h) = imageSize(output)
            if (w > 0 && h > 0) {
                @Suppress("DEPRECATION")
                val decoder = BitmapRegionDecoder.newInstance(output.absolutePath, false)
                if (decoder != null) {
                    val strip = decoder.decodeRegion(
                        Rect(0, 0, w, min(h, 64)),
                        BitmapFactory.Options().apply {
                            inPreferredConfig = Bitmap.Config.ARGB_8888
                        }
                    )
                    if (strip != null) {
                        stealthLeft = findStealthMagic(alphaLsbBits(strip, 8192))
                        strip.recycle()
                    }
                    decoder.recycle()
                }
            }
        } catch (e: Exception) {
            sb.appendLine("验证 Stealth：区域解码失败 ${e.message}")
        }
        sb.appendLine("验证 Stealth 头：${if (stealthLeft == null) "无" else "残留 $stealthLeft"}")

        val clean = forbiddenLeft.isEmpty() && stealthLeft == null
        sb.appendLine(
            "验证结论：" + when {
                !expectStripped -> "未启用擦除，仅记录状态"
                clean -> "干净（无禁用块、无 Stealth 头）"
                else -> "未完全干净，见上"
            }
        )
        return VerifyResult(clean, sb.toString())
    }

    private fun alphaLsbBits(bitmap: Bitmap, maxBits: Int): List<Int> {
        val bits = ArrayList<Int>(maxBits)
        val w = bitmap.width
        val row = IntArray(w)
        var y = 0
        while (y < bitmap.height && bits.size < maxBits) {
            bitmap.getPixels(row, 0, w, 0, y, w, 1)
            for (px in row) {
                if (bits.size >= maxBits) break
                bits.add(((px ushr 24) and 0xFF) and 1)
            }
            y++
        }
        return bits
    }

    private fun imageSize(file: File): Pair<Int, Int> {
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, opts)
        return max(opts.outWidth, 0) to max(opts.outHeight, 0)
    }
}
