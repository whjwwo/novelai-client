/// 生成/账户 P1 纯逻辑（可单测）：冷却、额度判定、精确参考截断、
/// 重绘尺寸/费用、批量费用护栏、流式熔断半开。
/// 与 UI/网络解耦，主页与 api 层共用同一口径，防文案与实际不一致。
library;

import 'dart:math' as math;

import 'refs.dart';

/// 失败冷却秒数（审计 P1-1/P1-11）：冷却下沉生成入口统一拦截，
/// 错误条文案只报倒计时，不再写死与实际不符的秒数。
/// - 504：基础 30s，V5 连续 504 递增 +15s/次，上限 90s；
/// - 429 限流：30s；500/502/503：20s；
/// - 看门狗/断连/超时（扣费不确定）：30s；
/// - 其余（4xx 明确拒绝等）：0。
int cooldownSecsFor({
  int? statusCode,
  bool uncertain = false,
  int consecutive504 = 0,
}) {
  if (statusCode == 504) {
    final n = math.max(1, consecutive504);
    return math.min(90, 30 + 15 * (n - 1));
  }
  if (statusCode == 429) return 30;
  if (statusCode == 500 || statusCode == 502 || statusCode == 503) {
    return 20;
  }
  if (uncertain) return 30;
  return 0;
}

/// 单张 V5 额度消耗 %（832×1216·23步 ≈0.06%，随像素与步数缩放）。
double quotaPerImageFor(int width, int height, int steps) =>
    0.06 * (width * height / 1011712) * (steps / 23);

/// 额度参数资格（不看余额）：V5、步数≤28、像素≤110万、非图生图。
bool quotaParamsEligible({
  required bool isV5,
  required int width,
  required int height,
  required int steps,
  required bool hasImg2img,
}) =>
    isV5 && steps <= 28 && width * height <= 1100000 && !hasImg2img;

/// 是否真在额度内（审计 P1-10）：订阅必须有效，且可用百分比
/// 必须 ≥ 本张消耗，剩 0.01% 不再误报「额度内」实际扣 Anlas。
bool inQuotaFor({
  required bool isV5,
  required bool subActive,
  required double usagePercent,
  required double purchasedPercent,
  required int width,
  required int height,
  required int steps,
  required bool hasImg2img,
}) {
  if (!subActive) return false;
  if (!quotaParamsEligible(
      isV5: isV5,
      width: width,
      height: height,
      steps: steps,
      hasImg2img: hasImg2img)) {
    return false;
  }
  final per = quotaPerImageFor(width, height, steps);
  return usagePercent + purchasedPercent >= per * (1 - 1e-9);
}

/// 精确参考上限：V5 8 张，V4.5 4 张。
int preciseRefLimit(bool isV5) => isV5 ? 8 : 4;

class PreciseRefTruncation {
  final List<PreciseRef> kept;
  final int droppedOverLimit;
  final int droppedCostume; // V4.5 的服装参考（V5 专属，不再静默改角色发送）
  final int strengthClamped; // 强度超出模型范围、发送时被钳制的张数
  const PreciseRefTruncation(this.kept, this.droppedOverLimit,
      this.droppedCostume, this.strengthClamped);
}

/// api 层硬截断（审计 P1-5）：只发送启用项，按模型上限截断；
/// V4.5 服装参考直接剔除（调用方须提示用户），强度钳制计数回告。
PreciseRefTruncation truncatePreciseRefs(List<PreciseRef> refs, bool isV5) {
  final limit = preciseRefLimit(isV5);
  final kept = <PreciseRef>[];
  var over = 0, costume = 0, clamped = 0;
  for (final r in refs.where((r) => r.enabled)) {
    if (!isV5 && r.type == 'costume') {
      costume++;
      continue;
    }
    if (kept.length >= limit) {
      over++;
      continue;
    }
    final maxStrength = isV5 ? 5.0 : 1.0;
    if (r.strength > maxStrength || r.strength < 0) clamped++;
    kept.add(r);
  }
  return PreciseRefTruncation(kept, over, costume, clamped);
}

/// 局部重绘发送尺寸（审计 P1-2）：原图与蒙版统一到同一尺寸，
/// 像素 ≤110万（额度上限）且长边 ≤1536，向下取整到 64 的倍数；
/// 本来就在限内的尺寸原样保留（如 832×1216）。
(int, int) inpaintTargetSize(int width, int height) {
  if (width <= 0 || height <= 0) return (width, height);
  var scale = 1.0;
  final pixels = width * height;
  if (pixels > 1100000) scale = math.min(scale, math.sqrt(1100000 / pixels));
  final longSide = math.max(width, height);
  if (longSide > 1536) scale = math.min(scale, 1536 / longSide);
  if (scale >= 1) return (width, height);
  int floor64(double v) => math.max(64, (v / 64).floor() * 64);
  return (floor64(width * scale), floor64(height * scale));
}

/// 重绘费用估算（Anlas，审计 P1-2）：以 832×1216·23步 ≈18 为基准
/// 随像素与步数缩放，不再固定 18 与尺寸无关。额度内时调用方记 0。
int inpaintCostAnlas(int width, int height, int steps) {
  final raw = 18 * (width * height / 1011712) * (steps / 23);
  return math.max(1, raw.ceil());
}

class BatchQuotaPlan {
  final int quotaImages; // 本批中预计走额度的张数
  final int anlasImages; // 本批中预计扣 Anlas 的张数
  final int anlasCost; // 本批预计 Anlas 总耗（含精确参考费）
  const BatchQuotaPlan(this.quotaImages, this.anlasImages, this.anlasCost);
  bool get crossesQuota => quotaImages > 0 && anlasImages > 0;
}

/// 批量费用护栏估算（审计 P1-4）：额度先行，耗尽后转 Anlas，
/// 明示跨界点，防预览写「额度内」后半批静默扣费。
BatchQuotaPlan planBatch({
  required int batch,
  required bool quotaEligible,
  required bool subActive,
  required double quotaPercentLeft,
  required double perImagePercent,
  required int baseAnlasPerImage,
  required int refAnlasPerImage,
}) {
  var quotaImages = 0;
  if (quotaEligible && subActive && perImagePercent > 0) {
    quotaImages = math.min(batch, (quotaPercentLeft / perImagePercent).floor());
    if (quotaImages < 0) quotaImages = 0;
  }
  final anlasImages = batch - quotaImages;
  final anlasCost = quotaImages * refAnlasPerImage +
      anlasImages * (baseAnlasPerImage + refAnlasPerImage);
  return BatchQuotaPlan(quotaImages, anlasImages, anlasCost);
}

/// 流式熔断（审计 P1-11）：按站点隔离计数，连续 2 次响应头前
/// 零帧断连后熔断；10 分钟后半开放行一次探活，成功清零，
/// 探活再断则重新计时。切站点不互相污染。
class StreamCircuitBreaker {
  static const int dropThreshold = 2;
  static const Duration halfOpenAfter = Duration(minutes: 10);

  final Map<String, int> _drops = {};
  final Map<String, DateTime> _openedAt = {};

  int dropsFor(String site) => _drops[site] ?? 0;

  bool allowsStream(String site, DateTime now) {
    if (dropsFor(site) < dropThreshold) return true;
    final opened = _openedAt[site];
    if (opened == null) return true;
    return now.difference(opened) >= halfOpenAfter;
  }

  /// 记录一次响应头前零帧断连，返回该站点连续断连次数。
  int recordDrop(String site, DateTime now) {
    final n = dropsFor(site) + 1;
    _drops[site] = n;
    if (n >= dropThreshold) _openedAt[site] = now;
    return n;
  }

  void recordSuccess(String site) {
    _drops.remove(site);
    _openedAt.remove(site);
  }
}
