package com.xie.novelai_client

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.view.Display
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import java.io.File
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 完整替换 flutter create 脚手架生成的 MainActivity（同包名、同路径覆盖）。
 * 1) 注册 RealSR 超分原生通道，协议见 docs/realsr-native.md。
 * 2) 高刷新率：启动即把窗口切到同分辨率下设备最高刷新率模式（如 120Hz），
 *    Dart 侧经 novelai_client/display 通道可开关（设置「高刷新率」）。
 */
class MainActivity : FlutterActivity() {

    private var realsrEngine: RealsrEngine? = null

    // 文件保存/导出通道的挂起结果（SAF 选位置 / 旧系统相册权限申请）。
    private var pendingExport: MethodChannel.Result? = null
    private var pendingExportPath: String? = null
    private var pendingGallery: MethodChannel.Result? = null
    private var pendingGalleryArgs: Triple<String, String, String>? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val engine = RealsrEngine(applicationContext)
        engine.register(flutterEngine.dartExecutor.binaryMessenger)
        realsrEngine = engine
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "novelai_client/display")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setHighRefreshRate" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: true
                        result.success(applyRefreshRate(enabled))
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "novelai_client/files")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveToGallery" -> {
                        val path = call.argument<String>("path") ?: ""
                        val name = call.argument<String>("name") ?: File(path).name
                        val mime = call.argument<String>("mime") ?: "image/png"
                        val format = call.argument<String>("format")
                        val quality = call.argument<Int>("quality") ?: 92
                        Thread {
                            try {
                                val src = convertIfNeeded(path, format, quality)
                                runOnUiThread { saveToGallery(src, name, mime, result) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("CONVERT_FAILED", e.message, null) }
                            }
                        }.start()
                    }
                    "convert" -> {
                        val path = call.argument<String>("path") ?: ""
                        val format = call.argument<String>("format")
                        val quality = call.argument<Int>("quality") ?: 92
                        Thread {
                            try {
                                val out = convertIfNeeded(path, format, quality)
                                runOnUiThread { result.success(out) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("CONVERT_FAILED", e.message, null) }
                            }
                        }.start()
                    }
                    "exportFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        val name = call.argument<String>("name") ?: File(path).name
                        val mime = call.argument<String>("mime") ?: "image/png"
                        val format = call.argument<String>("format")
                        val quality = call.argument<Int>("quality") ?: 92
                        Thread {
                            try {
                                val src = convertIfNeeded(path, format, quality)
                                runOnUiThread { exportFile(src, name, mime, result) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("CONVERT_FAILED", e.message, null) }
                            }
                        }.start()
                    }
                    "openUrl" -> {
                        // 系统浏览器打开原作页（只放行 http/https）。
                        val url = call.argument<String>("url") ?: ""
                        val uri = Uri.parse(url)
                        if (uri.scheme != "http" && uri.scheme != "https") {
                            result.error("BAD_URL", "链接不合法", null)
                        } else {
                            try {
                                startActivity(Intent(Intent.ACTION_VIEW, uri))
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("NO_BROWSER", "没有可用的浏览器", null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // 启动默认开启高刷新率；Dart 设置加载后会按用户开关再校准一次。
        applyRefreshRate(true)
    }

    /** 返回实际请求的刷新率（Hz）；关闭时恢复系统默认并返回 0。 */
    private fun applyRefreshRate(enabled: Boolean): Double {
        val lp = window.attributes
        if (!enabled) {
            lp.preferredDisplayModeId = 0
            lp.preferredRefreshRate = 0f
            window.attributes = lp
            return 0.0
        }
        @Suppress("DEPRECATION")
        val display: Display? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display
        } else {
            @Suppress("DEPRECATION") windowManager.defaultDisplay
        }
        val modes = display?.supportedModes ?: return 0.0
        val current = display.mode
        // 同分辨率下取最高刷新率，避免切到低分辨率高刷模式糊掉画面。
        val best = modes
            .filter { it.physicalWidth == current.physicalWidth && it.physicalHeight == current.physicalHeight }
            .maxByOrNull { it.refreshRate }
            ?: modes.maxByOrNull { it.refreshRate }
            ?: return 0.0
        lp.preferredDisplayModeId = best.modeId
        lp.preferredRefreshRate = best.refreshRate
        window.attributes = lp
        return best.refreshRate.toDouble()
    }

    /** 按所选格式转码到缓存临时文件；format 为空或与原格式相同则原样返回。
     *  转码只重编码像素，不携带任何元数据（超分擦除效果保持）。 */
    private fun convertIfNeeded(path: String, format: String?, quality: Int): String {
        if (format.isNullOrEmpty()) return path
        val lower = path.lowercase()
        val same = (format == "png" && lower.endsWith(".png")) ||
            (format == "jpg" && (lower.endsWith(".jpg") || lower.endsWith(".jpeg"))) ||
            (format == "webp" && lower.endsWith(".webp"))
        if (same) return path
        val bitmap = BitmapFactory.decodeFile(path)
            ?: throw IllegalStateException("图片解码失败，无法转码: $path")
        val out = File(cacheDir, "export_${System.currentTimeMillis()}.$format")
        val compressFormat = when (format) {
            "jpg" -> Bitmap.CompressFormat.JPEG
            "webp" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Bitmap.CompressFormat.WEBP_LOSSY
            } else {
                @Suppress("DEPRECATION") Bitmap.CompressFormat.WEBP
            }
            else -> Bitmap.CompressFormat.PNG
        }
        out.outputStream().use { os ->
            if (!bitmap.compress(compressFormat, quality.coerceIn(50, 100), os)) {
                throw IllegalStateException("图片转码失败: $format")
            }
        }
        bitmap.recycle()
        return out.absolutePath
    }

    /** 保存到系统相册 Pictures/NovelAI。Android 10+ MediaStore 免权限；
     *  更低版本运行时申请 WRITE_EXTERNAL_STORAGE。 */
    private fun saveToGallery(path: String, name: String, mime: String, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            pendingGallery = result
            pendingGalleryArgs = Triple(path, name, mime)
            ActivityCompat.requestPermissions(
                this, arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), REQ_GALLERY
            )
            return
        }
        doSaveToGallery(path, name, mime, result)
    }

    private fun doSaveToGallery(path: String, name: String, mime: String, result: MethodChannel.Result) {
        Thread {
            try {
                val src = File(path)
                if (!src.exists()) throw IllegalStateException("文件不存在: $path")
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, name)
                    put(MediaStore.Images.Media.MIME_TYPE, mime)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        put(
                            MediaStore.Images.Media.RELATIVE_PATH,
                            Environment.DIRECTORY_PICTURES + "/NovelAI"
                        )
                        put(MediaStore.Images.Media.IS_PENDING, 1)
                    }
                }
                val uri = contentResolver.insert(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values
                ) ?: throw IllegalStateException("相册写入失败（MediaStore insert 返回空）")
                contentResolver.openOutputStream(uri)?.use { out ->
                    src.inputStream().use { it.copyTo(out) }
                } ?: throw IllegalStateException("相册写入失败（无法打开输出流）")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    values.clear()
                    values.put(MediaStore.Images.Media.IS_PENDING, 0)
                    contentResolver.update(uri, values, null, null)
                }
                runOnUiThread { result.success(name) }
            } catch (e: Exception) {
                runOnUiThread { result.error("SAVE_FAILED", e.message, null) }
            }
        }.start()
    }

    /** 导出到用户在系统文件管理器（SAF）选择的位置。 */
    private fun exportFile(path: String, name: String, mime: String, result: MethodChannel.Result) {
        if (pendingExport != null) {
            result.error("BUSY", "已有导出进行中", null)
            return
        }
        pendingExport = result
        pendingExportPath = path
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mime
            putExtra(Intent.EXTRA_TITLE, name)
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_EXPORT)
        } catch (e: Exception) {
            pendingExport = null
            pendingExportPath = null
            result.error("EXPORT_FAILED", "无法打开文件管理器：${e.message}", null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_EXPORT) return
        val result = pendingExport ?: return
        val path = pendingExportPath
        pendingExport = null
        pendingExportPath = null
        val uri: Uri? = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || path == null) {
            result.success(false) // 用户取消
            return
        }
        Thread {
            try {
                contentResolver.openOutputStream(uri)?.use { out ->
                    File(path).inputStream().use { it.copyTo(out) }
                } ?: throw IllegalStateException("无法打开目标位置")
                runOnUiThread { result.success(true) }
            } catch (e: Exception) {
                runOnUiThread { result.error("EXPORT_FAILED", e.message, null) }
            }
        }.start()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_GALLERY) return
        val result = pendingGallery ?: return
        val args = pendingGalleryArgs
        pendingGallery = null
        pendingGalleryArgs = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED && args != null) {
            doSaveToGallery(args.first, args.second, args.third, result)
        } else {
            result.error("PERMISSION_DENIED", "未授予相册写入权限", null)
        }
    }

    companion object {
        private const val REQ_EXPORT = 4101
        private const val REQ_GALLERY = 4102
    }
}
