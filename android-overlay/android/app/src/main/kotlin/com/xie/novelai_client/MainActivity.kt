package com.xie.novelai_client

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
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
                        saveToGallery(path, name, mime, result)
                    }
                    "exportFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        val name = call.argument<String>("name") ?: File(path).name
                        val mime = call.argument<String>("mime") ?: "image/png"
                        exportFile(path, name, mime, result)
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
