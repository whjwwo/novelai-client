package com.xie.novelai_client

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * 完整替换 flutter create 脚手架生成的 MainActivity（同包名、同路径覆盖）。
 * 只多做一件事：注册 RealSR 超分原生通道，协议见 docs/realsr-native.md。
 */
class MainActivity : FlutterActivity() {

    private var realsrEngine: RealsrEngine? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val engine = RealsrEngine(applicationContext)
        engine.register(flutterEngine.dartExecutor.binaryMessenger)
        realsrEngine = engine
    }
}
