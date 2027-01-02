/// 超分纯逻辑（可单测）：尺寸上限、格式校验、进度归一化、耗时预估。
library;

/// 超分整体超时（审计 P1-7）：原生卡死时不能无限拖住整批生成，
/// 超时取消自己持有的任务并报错，原图保留。
const Duration kUpscaleTimeout = Duration(minutes: 20);

/// 超分统一任务锁（审计 P1-7）：手动与自动超分共用一把，
/// 后到者拿不到锁直接明示跳过/提示，不再撞原生 BUSY 误报失败；
/// 取消只认自己持有的令牌，绝不误杀对方正在跑的任务。
class UpscaleTaskLock {
  UpscaleTaskLock._();
  static final UpscaleTaskLock instance = UpscaleTaskLock._();

  int _nextToken = 0;
  int? _token;
  String? _owner;

  bool get busy => _token != null;
  String? get owner => _owner;

  /// 抢锁成功返回令牌，忙碌返回 null（[owner] 为当前持有者名）。
  int? acquire(String owner) {
    if (_token != null) return null;
    _owner = owner;
    return _token = ++_nextToken;
  }

  bool isOwner(int? token) => token != null && token == _token;

  /// 只释放自己的令牌；别人的/已释放的令牌调用无副作用。
  void release(int? token) {
    if (!isOwner(token)) return;
    _token = null;
    _owner = null;
  }
}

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
    {bool strip = false, bool deep = false, double speedFactor = 1}) {
  final outMp = inW * inH * scale * scale / 1000000.0;
  var sec = 4 + outMp * 2.2 * speedFactor;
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

/// 耗时区间（秒）：单点预估是假精确，UI 报区间。设备差异大，上下浮动约 ±35%。
(int, int) estimateUpscaleRange(int inW, int inH, int scale,
    {bool strip = false, bool deep = false, double speedFactor = 1}) {
  final mid = estimateUpscaleSeconds(inW, inH, scale,
      strip: strip, deep: deep, speedFactor: speedFactor);
  final lo = (mid * 0.65).round().clamp(2, 900);
  final hi = (mid * 1.45).round().clamp(lo + 1, 1200);
  return (lo, hi);
}

/// 输出 PNG 体积粗估（MB）：插画 PNG 约每百万像素 1.2–2.2MB，取中值。
double estimateOutputMb(int inW, int inH, int scale) =>
    inW * inH * scale * scale / 1000000.0 * 1.7;

/// 引擎阶段名换人话（推理 -> 放大）。
String upscaleStageLabel(String stage) => switch (stage) {
      '推理' => '放大',
      '验证' => '检测',
      _ => stage,
    };

/// 错误码 -> 针对性建议（存储不足别再让用户换模型）。
String upscaleErrorHint(String code, String message) {
  final m = message.toLowerCase();
  if (code == 'BUSY') return '已有超分任务在跑，等它完成再试';
  if (code == 'OOM' || code == 'TOO_LARGE') return '降低倍数或换小图再试';
  if (code == 'MODEL_MISSING') return '模型文件缺失，重新下载该模型';
  if (code == 'UNSUPPORTED') return '当前设备不支持本地超分';
  if (m.contains('no space') || m.contains('storage') || m.contains('空间')) {
    return '清理存储空间后重试';
  }
  if (code == 'TIMEOUT') return '耗时过长已终止，降低倍数再试';
  return '换个模型或倍率再试';
}

/// SPAN 系 ncnn param 的 blob 名是 in0/out0，RealSR 引擎固定读 data/output，
/// 下载后把 param 文本里的 blob 名改齐（只改整词，避免误伤层名）。
String renameSpanParamBlobs(String param) => param
    .replaceAll(RegExp(r'\bin0\b'), 'data')
    .replaceAll(RegExp(r'\bout0\b'), 'output');
