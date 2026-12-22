import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'theme.dart';

/// 界面感知图片：从主图提取克制的主色调，驱动氛围呼吸。
/// 降采样到 24px 宽再取饱和度加权平均，本地计算几乎无开销；
/// 结果压低饱和度、抬高明度，只留色温，不抢图片本身。
class AmbientTone {
  AmbientTone._();

  static const Color neutral = Color(0xFFF5F5F7);
  static final Map<String, Color> _cache = {};

  /// 提取图片色调（已克制处理）。失败返回中性色。
  static Future<Color> extract(String path) async {
    final cached = _cache[path];
    if (cached != null) return cached;
    try {
      final bytes = await File(path).readAsBytes();
      if (bytes.length < 1024) return neutral;
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 24);
      final frame = await codec.getNextFrame();
      final data =
          await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      frame.image.dispose();
      codec.dispose();
      if (data == null) return neutral;
      double r = 0, g = 0, b = 0, wSum = 0;
      final px = data.buffer.asUint8List();
      for (var i = 0; i + 3 < px.length; i += 4) {
        final pr = px[i].toDouble();
        final pg = px[i + 1].toDouble();
        final pb = px[i + 2].toDouble();
        final mx = [pr, pg, pb].reduce((a, c) => a > c ? a : c);
        final mn = [pr, pg, pb].reduce((a, c) => a < c ? a : c);
        // 饱和像素权重高，灰白像素几乎不参与，避免色调被冲淡
        final w = 0.15 + (mx - mn) / 255.0;
        r += pr * w;
        g += pg * w;
        b += pb * w;
        wSum += w;
      }
      if (wSum == 0) return neutral;
      final raw = Color.fromARGB(
          255, (r / wSum).round(), (g / wSum).round(), (b / wSum).round());
      final hsl = HSLColor.fromColor(raw);
      // 克制：饱和度封顶 0.32，明度收进浅色区间
      final tone = hsl
          .withSaturation(hsl.saturation.clamp(0.0, 0.32))
          .withLightness(0.82)
          .toColor();
      _cache[path] = tone;
      return tone;
    } catch (_) {
      return neutral;
    }
  }

  /// 深色下把浅色调压暗再混，避免氛围层变白块刺眼。
  static Color _toneForMode(Color tone) {
    if (!AppColors.isDark) return tone;
    final hsl = HSLColor.fromColor(tone);
    return hsl
        .withSaturation(hsl.saturation.clamp(0.0, 0.38))
        .withLightness(0.24)
        .toColor();
  }

  /// 氛围罩色：色调与底色混合，作背景呼吸层（深色走深灰蓝基底）。
  static Color wash(Color tone) => Color.lerp(
        AppColors.isDark ? AppColors.bg : Colors.white,
        _toneForMode(tone),
        0.55,
      )!.withOpacity(0.52);

  /// 胶囊底色：底色里透一点图片色温（深色为深灰蓝胶囊）。
  static Color capsule(Color tone) => Color.lerp(
        AppColors.capsule,
        _toneForMode(tone).withValues(alpha: 0.88),
        0.16,
      )!;

  /// 操作台底色：比胶囊多透一档色温。
  static Color dock(Color tone) => Color.lerp(
        AppColors.capsule,
        _toneForMode(tone).withValues(alpha: 0.90),
        0.22,
      )!;
}
