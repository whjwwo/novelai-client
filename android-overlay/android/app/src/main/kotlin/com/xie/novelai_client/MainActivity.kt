package com.xie.novelai_client

import android.os.Build
import android.view.Display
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
}
