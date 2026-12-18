import 'package:flutter/services.dart';

/// 高刷新率：经平台通道把窗口切到设备同分辨率下最高刷新率模式
/// （如 120Hz）。失败静默，不影响使用。
const MethodChannel _channel = MethodChannel('novelai_client/display');

Future<double?> applyHighRefreshRate(bool enabled) async {
  try {
    return await _channel.invokeMethod<double>(
        'setHighRefreshRate', {'enabled': enabled});
  } catch (_) {
    return null;
  }
}
