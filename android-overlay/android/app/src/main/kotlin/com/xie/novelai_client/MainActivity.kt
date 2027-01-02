package com.xie.novelai_client

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import android.view.Display
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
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
    // 通知权限运行时申请的挂起结果（v0.8.36 后台生成）
    private var pendingNotifyPerm: MethodChannel.Result? = null
    private var pendingStartupPerm: MethodChannel.Result? = null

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
        registerThumbChannel(flutterEngine)
        registerBackgroundChannel(flutterEngine)
        registerUpdateChannel(flutterEngine)
        // 启动默认开启高刷新率；Dart 设置加载后会按用户开关再校准一次。
        applyRefreshRate(true)
    }

    /**
     * 后台生成通道（v0.8.36）：前台服务保活 + 进度/完成通知 + 权限检测与跳转。
     * 通知权限 POST_NOTIFICATIONS 在 Android 13+ 需运行时申请，Dart 侧在
     * 首次开启后台生成/首次生成时调用 requestNotificationPermission 主动申请；
     * 被拒绝后设置页可经 openNotificationSettings 跳系统设置开启。
     */

    /**
     * 版本更新通道（v0.8.51）：把下载好的 APK 交给系统安装器。
     * Android 8+ 未授权「安装未知应用」时跳系统设置页，返回 need_permission，
     * Dart 侧提示用户授权后回来再点检查更新（APK 已下载不重下）。
     */
    private fun registerUpdateChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "novelai_client/update")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "installApk" -> {
                        val path = call.argument<String>("path") ?: ""
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                !packageManager.canRequestPackageInstalls()
                            ) {
                                startActivity(
                                    Intent(
                                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                        Uri.parse("package:$packageName")
                                    )
                                )
                                result.success("need_permission")
                            } else {
                                val uri = FileProvider.getUriForFile(
                                    this, "$packageName.fileprovider", File(path)
                                )
                                startActivity(
                                    Intent(Intent.ACTION_VIEW).apply {
                                        setDataAndType(
                                            uri,
                                            "application/vnd.android.package-archive"
                                        )
                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    }
                                )
                                result.success("ok")
                            }
                        } catch (e: Exception) {
                            result.error("INSTALL_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun registerBackgroundChannel(flutterEngine: FlutterEngine) {
        GenerationService.ensureChannels(applicationContext)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "novelai_client/background")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startService" -> {
                        val intent = Intent(this, GenerationService::class.java).apply {
                            putExtra(GenerationService.EXTRA_TITLE,
                                call.argument<String>("title") ?: "正在生成")
                            putExtra(GenerationService.EXTRA_TEXT,
                                call.argument<String>("text") ?: "生成进行中，可切到后台等待")
                            putExtra(GenerationService.EXTRA_PROGRESS,
                                call.argument<Int>("progress") ?: -1)
                        }
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "updateProgress" -> {
                        GenerationService.updateProgress(
                            applicationContext,
                            call.argument<String>("title") ?: "正在生成",
                            call.argument<String>("text") ?: "生成进行中",
                            call.argument<Int>("progress") ?: -1
                        )
                        result.success(true)
                    }
                    "stopService" -> {
                        stopService(Intent(this, GenerationService::class.java))
                        result.success(true)
                    }
                    "notifyResult" -> {
                        GenerationService.notifyResult(
                            applicationContext,
                            call.argument<String>("title") ?: "生成完成",
                            call.argument<String>("text") ?: "点按回到应用看图",
                            call.argument<String>("imagePath")
                        )
                        result.success(true)
                    }
                    "checkPermissions" -> result.success(permissionState())
                    "requestNotificationPermission" -> {
                        if (notificationsGranted()) {
                            result.success(true)
                        } else if (Build.VERSION.SDK_INT >= 33) {
                            pendingNotifyPerm = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                REQ_NOTIFY
                            )
                        } else {
                            result.success(notificationsGranted())
                        }
                    }
                    // 审计 P1-10：相册权限用到再申请（设置页点按），
                    // 启动不再索取通知/相册；通知在首次生成/开启后台时申请。
                    "requestMediaPermission" -> {
                        val wanted = mutableListOf<String>()
                        if (Build.VERSION.SDK_INT >= 33) {
                            wanted += Manifest.permission.READ_MEDIA_IMAGES
                        } else {
                            wanted += Manifest.permission.READ_EXTERNAL_STORAGE
                            if (Build.VERSION.SDK_INT <= 28) {
                                wanted += Manifest.permission.WRITE_EXTERNAL_STORAGE
                            }
                        }
                        val missing = wanted.filter {
                            ContextCompat.checkSelfPermission(this, it) !=
                                PackageManager.PERMISSION_GRANTED
                        }
                        if (missing.isEmpty()) {
                            result.success(startupPermState())
                        } else {
                            pendingStartupPerm = result
                            ActivityCompat.requestPermissions(
                                this, missing.toTypedArray(), REQ_STARTUP
                            )
                        }
                    }
                    "openNotificationSettings" -> {
                        result.success(openNotificationSettings())
                    }
                    "openBatterySettings" -> result.success(openBatterySettings())
                    "openAutostartSettings" -> result.success(openAutostartSettings())
                    "openAppSettings" -> result.success(openAppDetailsSettings())
                    else -> result.notImplemented()
                }
            }
    }

    private fun notificationsGranted(): Boolean {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(
                this, Manifest.permission.POST_NOTIFICATIONS
            ) != PackageManager.PERMISSION_GRANTED
        ) return false
        // 权限给了但用户在系统里关了通知总开关/渠道，同样视为未启用
        if (!NotificationManagerCompat.from(this).areNotificationsEnabled()) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager =
                getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val done = manager.getNotificationChannel(GenerationService.CHANNEL_DONE)
            if (done != null && done.importance == NotificationManager.IMPORTANCE_NONE) {
                return false
            }
        }
        return true
    }

    private fun startupPermState(): Map<String, Any> {
        val mediaPerm = if (Build.VERSION.SDK_INT >= 33) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
        return mapOf(
            "notifications" to notificationsGranted(),
            "media" to (ContextCompat.checkSelfPermission(this, mediaPerm) ==
                PackageManager.PERMISSION_GRANTED)
        )
    }

    private fun batteryWhitelisted(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        return pm.isIgnoringBatteryOptimizations(packageName)
    }

    private fun permissionState(): Map<String, Any> = mapOf(
        "notifications" to notificationsGranted(),
        "batteryWhitelist" to batteryWhitelisted(),
        // 相册权限真检测（beta.9 设置审计 P0-2：不再假「检测中」）
        "media" to (startupPermState()["media"] == true),
        "sdk" to Build.VERSION.SDK_INT,
        "manufacturer" to (Build.MANUFACTURER ?: "")
    )

    private fun openNotificationSettings(): Boolean {
        return try {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.parse("package:$packageName"))
            }
            startActivity(intent)
            true
        } catch (e: Exception) {
            openAppDetailsSettings()
        }
    }

    private fun openBatterySettings(): Boolean {
        // 先直达本应用的电池优化白名单申请弹窗；个别 ROM 拦截时退到列表页
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                startActivity(
                    Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                        .setData(Uri.parse("package:$packageName"))
                )
                return true
            } catch (e: Exception) {
                // 继续走下方兜底
            }
            try {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                return true
            } catch (e: Exception) {
                // 继续走下方兜底
            }
        }
        return openAppDetailsSettings()
    }

    private fun openAutostartSettings(): Boolean {
        // HyperOS/MIUI 自启动管理页；非小米或页面不存在时退到应用详情
        val candidates = listOf(
            ComponentName(
                "com.miui.securitycenter",
                "com.miui.permcenter.autostart.AutoStartManagementActivity"
            ),
            ComponentName(
                "com.miui.securitycenter",
                "com.miui.powercenter.PowerSettings"
            )
        )
        for (component in candidates) {
            try {
                startActivity(Intent().setComponent(component))
                return true
            } catch (e: Exception) {
                // 试下一个
            }
        }
        return openAppDetailsSettings()
    }

    private fun openAppDetailsSettings(): Boolean {
        return try {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.parse("package:$packageName"))
            )
            true
        } catch (e: Exception) {
            false
        }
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
    /**
     * 画廊缩略图通道（v0.10.1-beta.3）：原生采样解码+缩放+JPEG 编码。
     * Dart 侧 PNG 缩略图单张数百 KB，五千张远超缓存上限导致反复
     * 清理重生、画廊永远在解码原图；JPEG 单张约 50–90KB。
     */
    private fun registerThumbChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "novelai_client/thumb")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "makeThumb" -> {
                        val src = call.argument<String>("src") ?: ""
                        val dst = call.argument<String>("dst") ?: ""
                        val width = call.argument<Int>("width") ?: 540
                        val quality = call.argument<Int>("quality") ?: 80
                        Thread {
                            val ok = try {
                                makeThumb(src, dst, width, quality)
                            } catch (e: Exception) {
                                false
                            }
                            runOnUiThread { result.success(ok) }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun makeThumb(src: String, dst: String, targetWidth: Int, quality: Int): Boolean {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(src, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return false
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= targetWidth) sample *= 2
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        val decoded = BitmapFactory.decodeFile(src, opts) ?: return false
        val scaled = if (decoded.width > targetWidth) {
            val h = (decoded.height.toLong() * targetWidth / decoded.width)
                .toInt().coerceAtLeast(1)
            Bitmap.createScaledBitmap(decoded, targetWidth, h, true)
        } else {
            decoded
        }
        val outFile = File(dst)
        outFile.parentFile?.mkdirs()
        val tmp = File("$dst.tmp")
        val ok = tmp.outputStream().use { os ->
            scaled.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(50, 95), os)
        }
        if (scaled !== decoded) scaled.recycle()
        decoded.recycle()
        if (!ok) {
            tmp.delete()
            return false
        }
        if (outFile.exists()) outFile.delete()
        return tmp.renameTo(outFile)
    }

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
        if (requestCode == REQ_STARTUP) {
            val r = pendingStartupPerm
            pendingStartupPerm = null
            r?.success(startupPermState())
            return
        }
        if (requestCode == REQ_NOTIFY) {
            val r = pendingNotifyPerm
            pendingNotifyPerm = null
            r?.success(notificationsGranted())
            return
        }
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
        private const val REQ_NOTIFY = 4103
        private const val REQ_STARTUP = 4104
    }
}
