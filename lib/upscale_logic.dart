/// 超分纯逻辑（可单测）：尺寸上限、格式校验、进度归一化、耗时预估。
library;

/// 输出像素上限（约 5000 万）：832×1216 x4 ≈ 1618 万，留足余量；
/// 再超分已超分图 / 导入大图 x4 会在此被拦，避免 OOM 与磁盘爆。
const int kMaxUpscaleOutputPixels = 50000000;

/// 输出单边上限。
const int kMaxUpscaleOutputSide = 8192;

class UpscaleSizeCheck {
  final int outWidth;
  final int outHeight;
  final bool ok;
  final String? reason;
  const UpscaleSizeCheck(this.outWidth, this.outHeight, this.ok, this.reason);
}

UpscaleSizeCheck checkUpscaleSize(int inW, int inH, int scale) {
  final outW = inW * scale;
  final outH = inH * scale;
  if (inW <= 0 || inH <= 0) {
    return UpscaleSizeCheck(outW, outH, false, '无法读取图片尺寸');
  }
  if (outW > kMaxUpscaleOutputSide || outH > kMaxUpscaleOutputSide) {
    return UpscaleSizeCheck(outW, outH, false,
        '输出 $outW×$outH 单边超过 $kMaxUpscaleOutputSide，请降低倍数');
  }
  if (outW * outH > kMaxUpscaleOutputPixels) {
    return UpscaleSizeCheck(outW, outH, false,
        '输出 $outW×$outH 像素过多（上限约 ${kMaxUpscaleOutputPixels ~/ 10000000} 千万），请降低倍数');
  }
  return UpscaleSizeCheck(outW, outH, true, null);
}

/// 输入格式魔数校验：只接受 PNG / JPEG / WebP（引擎可解码）；
/// GIF（动图首帧语义不清）与未知格式拒绝。
String? detectImageFormat(List<int> head) {
  if (head.length >= 8 &&
      head[0] == 0x89 && head[1] == 0x50 && head[2] == 0x4E && head[3] == 0x47) {
    return 'png';
  }
  if (head.length >= 3 && head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF) {
    return 'jpeg';
  }
  if (head.length >= 12 &&
      String.fromCharCodes(head.sublist(0, 4)) == 'RIFF' &&
      String.fromCharCodes(head.sublist(8, 12)) == 'WEBP') {
    return 'webp';
  }
  if (head.length >= 6 &&
      String.fromCharCodes(head.sublist(0, 6)).startsWith('GIF8')) {
    return 'gif';
  }
  return null;
}

bool isUpscaleInputSupported(List<int> head) {
  final f = detectImageFormat(head);
  return f == 'png' || f == 'jpeg' || f == 'webp';
}

/// 原生 percent 实际为 0–1（-1 未知）；兼容旧 0–100，统一归一化到 0–1。
double normalizePercent(num? raw) {
  if (raw == null) return -1;
  final v = raw.toDouble();
  if (v < 0) return -1;
  return (v > 1 ? v / 100 : v).clamp(0.0, 1.0);
}

/// 粗略耗时预估（秒）：按输出像素线性估，擦除再加固定开销。仅供 UI 提示。
int estimateUpscaleSeconds(int inW, int inH, int scale,
    {bool strip = false, bool deep = false}) {
  final outMp = inW * inH * scale * scale / 1000000.0;
  var sec = 4 + outMp * 2.2;
  if (strip) sec += 3 + outMp * 0.5;
  if (deep) sec += outMp * 0.4;
  return sec.round().clamp(3, 900);
}

/// 唯一输出文件名：微秒 + 随机后缀，避免毫秒撞名覆盖。
String upscaleOutputName(String prefix, int micros, int randomSuffix) =>
    '${prefix}_${micros}_${randomSuffix.toRadixString(36)}.png';

/// 从文件头解析 PNG/JPEG/WebP 尺寸（不全图解码）。失败返回 null。
(int, int)? parseImageSizeHeader(List<int> b) {
  // PNG IHDR
  if (b.length >= 24 && detectImageFormat(b) == 'png') {
    int be32(int o) =>
        (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
    return (be32(16), be32(20));
  }
  // WebP VP8X
  if (b.length >= 30 && detectImageFormat(b) == 'webp') {
    if (String.fromCharCodes(b.sublist(12, 16)) == 'VP8X') {
      int le24(int o) => b[o] | (b[o + 1] << 8) | (b[o + 2] << 16);
      return (le24(24) + 1, le24(27) + 1);
    }
    return null;
  }
  // JPEG SOF0/1/2
  if (detectImageFormat(b) == 'jpeg') {
    var i = 2;
    while (i + 9 < b.length) {
      if (b[i] != 0xFF) {
        i++;
        continue;
      }
      final marker = b[i + 1];
      if (marker == 0xC0 || marker == 0xC1 || marker == 0xC2) {
        final h = (b[i + 5] << 8) | b[i + 6];
        final w = (b[i + 7] << 8) | b[i + 8];
        return (w, h);
      }
      if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        i += 2;
        continue;
      }
      final len = (b[i + 2] << 8) | b[i + 3];
      if (len < 2) return null;
      i += 2 + len;
    }
  }
  return null;
}
