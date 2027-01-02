import 'package:flutter/services.dart';

/// 高刷新率：经平台通道把窗口切到设备同分辨率下最高刷新率模式
/// （如 120Hz）。失败静默，不影响使用。
const MethodChannel _channel = MethodChannel('novelai_client/display');

/// 图片解码缓存分档（审计 P1-9）：按屏幕物理短边估设备档位——
/// 高分屏多半内存也大，给 192MB/384 张；主流 1080p 给 160MB/320 张；
/// 低分屏收紧到 128MB/256 张，减少 GC/被杀压力。
/// 返回 (maximumSizeBytes, maximumSize)。
(int, int) imageCacheTierFor(double physicalShortestSide) {
  if (physicalShortestSide >= 1440) return (192 << 20, 384);
  if (physicalShortestSide >= 1080) return (160 << 20, 320);
  return (128 << 20, 256);
}

Future<double?> applyHighRefreshRate(bool enabled) async {
  try {
    return await _channel
        .invokeMethod<double>('setHighRefreshRate', {'enabled': enabled});
  } catch (_) {
    return null;
  }
}
