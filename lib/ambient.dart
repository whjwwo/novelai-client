import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'theme.dart';
import 'thumb_cache.dart';

/// 界面感知图片：从主图提取克制的主色调，驱动氛围呼吸。
/// 降采样到 24px 宽再取饱和度加权平均，本地计算几乎无开销；
/// 结果压低饱和度、抬高明度，只留色温，不抢图片本身。
///
/// 审计 Phase3（附录2 P1-5 + UI P1）：
/// - 读 540px 缩略图而非整张原图（数 MB PNG 全文件读）；缩略图未就绪
///   时等它生成（上限 1.2s），超时才回退原图；
/// - 缓存 LRU 上限 64，旧实现按路径无界增长、删图不清理；
/// - 色相钳制到蓝灰扇区：绿色/金色系直接回退中性，饱和度封顶 0.15，
///   操作台/胶囊不再被图片染绿染金（禁绿黑金、浅色苹果风）。
class AmbientTone {
  AmbientTone._();

  static const Color neutral = Color(0xFFF5F5F7);
  static const int cacheCap = 64;
  // 封顶 0.14：HSL→RGB 取整后回读饱和度会略涨，留余量保证 ≤0.15
  static const double maxSaturation = 0.14;

  /// LRU：Dart Map 保持插入序，命中时删后重插移到队尾，超限淘汰队首。
  static final Map<String, Color> _cache = {};

  @visibleForTesting
  static int get debugCacheSize => _cache.length;
  @visibleForTesting
  static void debugClearCache() => _cache.clear();
  @visibleForTesting
  static void debugPutCache(String path, Color tone) => _putCache(path, tone);
  @visibleForTesting
  static Color? debugPeekCache(String path) => _cache[path];

  static void _putCache(String path, Color tone) {
    _cache.remove(path);
    _cache[path] = tone;
    while (_cache.length > cacheCap) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// 色调克制（纯函数，可单测）：饱和度封顶 0.15、明度收进浅色区间；
  /// 色相钳制蓝灰扇区（195°–265°）——绿色/黄绿/金色系（45°–185°）
  /// 直接回退中性，暖色（红/粉/紫）钳到扇区边缘的雾紫蓝，
  /// 青蓝钳到扇区下限。低饱和灰调不参与色相判定，原样保留灰度。
  static Color clampTone(Color raw) {
    final hsl = HSLColor.fromColor(raw);
    if (hsl.saturation < 0.08) {
      return hsl
          .withSaturation(hsl.saturation.clamp(0.0, maxSaturation))
          .withLightness(0.82)
          .toColor();
    }
    final hue = hsl.hue;
    if (hue >= 45 && hue <= 185) return neutral; // 绿/金/黄绿/青绿回退中性
    final clampedHue = hue < 195 ? 265.0 : hue.clamp(195.0, 265.0);
    return hsl
        .withHue(clampedHue)
        .withSaturation(hsl.saturation.clamp(0.0, maxSaturation))
        .withLightness(0.82)
        .toColor();
  }

  /// 提取图片色调（已克制处理）。失败返回中性色。
  /// 优先读缩略图文件；调用方另有 150ms 防抖，快速 scrub 不并发读。
  static Future<Color> extract(String path) async {
    final cached = _cache.remove(path);
    if (cached != null) {
      _cache[path] = cached; // LRU 触摸
      return cached;
    }
    try {
      final thumb = await ThumbCache.instance.ensureThumb(path);
      final bytes = await File(thumb ?? path).readAsBytes();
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
      final tone = clampTone(raw);
      _putCache(path, tone);
      return tone;
    } catch (_) {
      return neutral;
    }
  }

  /// 深色下把浅色调压暗再混，避免氛围层变白块刺眼。
  /// 饱和度同样封顶 0.15，深色下也不染绿染金。
  static Color _toneForMode(Color tone) {
    if (!AppColors.isDark) return tone;
    final hsl = HSLColor.fromColor(tone);
    return hsl
        .withSaturation(hsl.saturation.clamp(0.0, maxSaturation))
        .withLightness(0.24)
        .toColor();
  }

  /// 氛围罩色：色调与底色混合，作背景呼吸层（深色走深灰蓝基底）。
  static Color wash(Color tone) => Color.lerp(
        AppColors.isDark ? AppColors.bg : Colors.white,
        _toneForMode(tone),
        0.55,
      )!
          .withOpacity(0.52);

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
