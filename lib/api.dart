import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_log.dart';
import 'base_url_guard.dart';
import 'app_settings.dart';
import 'gen_logic.dart';
import 'official_presets.dart';
import 'refs.dart';
import 'characters.dart';

class Subscription {
  final int tier;
  final bool active;
  final int anlas;
  final double usagePercent; // V5 常规剩余额度 %
  final double purchasedPercent; // V5 额外额度 %
  final int timeUntilNextPercent; // 秒
  const Subscription({
    required this.tier,
    required this.active,
    required this.anlas,
    required this.usagePercent,
    required this.purchasedPercent,
    required this.timeUntilNextPercent,
  });
  String get tierName {
    switch (tier) {
      case 3:
        return 'Opus';
      case 2:
        return 'Scroll';
      case 1:
        return 'Tablet';
      default:
        return 'Free';
    }
  }
}

/// 带 HTTP 状态码的接口异常，UI 按状态码给出具体原因。
class ApiException implements Exception {
  final int? statusCode;
  final String message;

  /// 请求根本没发出去（参考文件缺失等本地预检失败）：确定未扣费，
  /// 错误条不该按「扣费不确定」吓用户，也不给冷却。
  final bool notSent;
  const ApiException(this.message, {this.statusCode, this.notSent = false});
  String get friendly {
    switch (statusCode) {
      case 401:
      case 403:
        return 'Token 无效或已过期，请重新生成 Persistent API Token';
      case 402:
        return 'Anlas 不足或订阅未生效';
      case 429:
        return '请求过于频繁（限流），稍后再试';
      default:
        return message;
    }
  }

  @override
  String toString() => friendly;
}

String friendlyError(Object e) {
  if (e is ApiException) return e.friendly;
  if (e is SocketException) return '网络连接失败，请检查网络/代理';
  if (e is TimeoutException) return '请求超时，请检查网络后重试';
  return '$e';
}

/// 生成失败时是否扣费的说明（错误条直给，不让用户猜）：
/// 服务端明确拒绝（4xx）通常未生成未扣费；断连/超时/5xx 时服务端
/// 可能已生成并扣费，必须提醒先查余额再重试，防重复扣费。
String chargeNoteForError(Object e) {
  if (e is ApiException && e.notSent) {
    return '请求未发送，未扣费；按提示处理后可直接重试';
  }
  if (e is ApiException) {
    final code = e.statusCode ?? 0;
    if (code >= 400 && code < 500) {
      return '服务端已拒绝本次请求，通常未扣费（以账户余额为准）';
    }
    if (code == 504) {
      return '服务端排队超时（504），是否扣费不确定：先看账户余额变化，确认没扣再等冷却倒计时结束重试（连续 504 冷却会递增）';
    }
    if (code >= 500) {
      return '服务端异常，是否扣费不确定：先看账户余额变化，再决定是否重试';
    }
    return '是否扣费不确定：先看账户余额变化，再决定是否重试';
  }
  if (e is SocketException || e is TimeoutException || e is HttpException) {
    return '连接中断，服务端可能已生成并扣费：先查余额/画廊，确认没出图再重试，避免重复扣费';
  }
  return '图片未保存，是否扣费不确定：先看账户余额变化，再决定是否重试';
}

/// 流式失败后是否允许自动降级非流式重发（防双扣铁律）：
/// 只认明确的「端点不支持」信号 404/405/415，且必须零帧、非 V5。
/// 断连/超时/400/422 都不能证明服务端未受理未扣费，绝不自动重发，
/// 交错误条让用户查余额后手动重试。
bool shouldDegradeStreamToZip({
  required bool isV5,
  required int frames,
  required int? statusCode,
}) =>
    !isV5 && frames == 0 && const [404, 405, 415].contains(statusCode);

/// 图片魔数校验（PNG/JPEG/WebP）：代理/网关返回的 HTML/JSON 错误页
/// 绝不能当图片落盘进画廊。
bool hasImageMagic(Uint8List b) {
  if (b.length >= 8 &&
      b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 &&
      b[4] == 0x0D && b[5] == 0x0A && b[6] == 0x1A && b[7] == 0x0A) {
    return true; // PNG
  }
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
    return true; // JPEG
  }
  if (b.length >= 12 &&
      b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
      b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) {
    return true; // WebP RIFF....WEBP
  }
  return false;
}

Uint8List requireImageMagic(Uint8List b, String what) {
  if (!hasImageMagic(b)) {
    throw ApiException(
        '$what 返回内容不是有效图片（${b.length} 字节，可能是网关错误页），未保存；是否扣费不确定，先看账户余额再决定是否重试');
  }
  return b;
}

/// API 站点解析：官方与第三方反代共用 NovelAI 原生路径
/// （/ai/generate-image、/ai/generate-image-stream、/user/subscription），
/// 仅 Base 不同。第三方站无公开文档，按原生 API 反代形态适配；
/// 不支持的接口（如额度查询）由调用方优雅降级。
class ApiSite {
  static const officialBase = 'https://image.novelai.net';
  static const pkppkqBase = 'https://nai.pkppkq.bond';
  static const pkppkqDirectBase = 'https://nai-direct.pkppkq.bond';

  static String get site => SettingsStore.instance.settings.apiSite;
  static bool get isOfficial => site == 'official';

  static String get label {
    switch (site) {
      case 'pkppkq':
        return 'nai.pkppkq.bond';
      case 'pkppkq-direct':
        return 'nai-direct.pkppkq.bond';
      case 'custom':
        return '自定义站点';
      default:
        return 'NovelAI 官方';
    }
  }

  /// 当前 Base（无尾斜杠）；自定义地址无效时回落官方并记日志。
  static String get base {
    switch (site) {
      case 'pkppkq':
        return pkppkqBase;
      case 'pkppkq-direct':
        return pkppkqDirectBase;
      case 'custom':
        // 审计 P1-1：只 https（http 仅 localhost/局域网，保存时已二次
        // 确认）；剥 userinfo/query；日志只记 host，绝不记原文。
        final check =
            checkBaseUrl(SettingsStore.instance.settings.customApiBase);
        if (check.ok) return check.sanitized!;
        AppLog.instance
            .warn('API站点', '自定义 Base 无效（host=${check.hostForLog}），回落官方');
        return officialBase;
      default:
        return officialBase;
    }
  }

  static Uri uri(String path) => Uri.parse('$base$path');
}

class NovelAiApi {
  // 只跟踪生成请求的 client：订阅查询用独立 client，
  // 避免取消生成误杀订阅查询、或订阅查询覆盖生成 client。
  HttpClient? _client;
  // 取消代次：cancel() 关连接会让流式请求以 HttpException 结束，
  // 与真断连无法区分；靠代次识别「用户取消」，绝不触发断连降级重试
  // （日志实证：取消后 0.9s 零帧断连被当真断连，自动非流式又生了一张）。
  int _genEpoch = 0;
  // 流式熔断（审计 P1-11）：按站点隔离，连续 2 次响应头前零帧断连后
  // 直接走非流式（预先选路，不重发已发请求）；10 分钟后半开放行
  // 一次探活，流式成功清零。切站点/账号不互相污染。
  final StreamCircuitBreaker _streamBreaker = StreamCircuitBreaker();
  // V5 连续 504 计数（审计 P1-11）：冷却随之递增，成功一次清零。
  int _consecutive504 = 0;
  int get consecutive504 => _consecutive504;

  /// 记录一次 504 并返回连续次数（主页/重绘失败时调用，算递增冷却）。
  int note504() => ++_consecutive504;

  /// 生成成功清零连续 504。
  void noteGenSuccess() => _consecutive504 = 0;

  final Map<String, Future<Subscription>> _subInFlight = {};

  // 参考图编码缓存（审计 P1-6）：批量每张不再整文件重读+base64，
  // 以 路径|大小|修改时间 为键，文件变了自动失效；上限 24 条防内存涨。
  static final Map<String, String> _encodedCache = {};

  /// 预检 + 编码一张本地图：文件缺失时定位到具体哪张并明确未发送
  /// 未扣费（旧版抛原始 FileSystemException，重试必再失败）。
  Future<String> _encodeLocalImage(String path, String what) async {
    final file = File(path);
    final stat = await file.stat();
    if (stat.type == FileSystemEntityType.notFound) {
      final name = path.split('/').last;
      throw ApiException(
          '$what文件已不存在（$name），请移除或重新选择这张图后重试',
          notSent: true);
    }
    final key =
        '$path|${stat.size}|${stat.modified.millisecondsSinceEpoch}';
    final cached = _encodedCache.remove(key);
    if (cached != null) {
      _encodedCache[key] = cached; // LRU 续命
      return cached;
    }
    final encoded = base64Encode(await file.readAsBytes());
    _encodedCache[key] = encoded;
    while (_encodedCache.length > 24) {
      _encodedCache.remove(_encodedCache.keys.first);
    }
    return encoded;
  }

  void cancel() {
    _genEpoch++;
    _client?.close(force: true);
    _client = null;
  }

  Future<Subscription> subscription(String token) {
    // 同账号同站点并发查询合并为一个请求（生成完成/取消/开面板常同秒触发，
    // 日志里多次双查；慢网时还各自等 30s 超时）。
    final key = '${ApiSite.base}|$token';
    final running = _subInFlight[key];
    if (running != null) return running;
    late final Future<Subscription> fut;
    fut = _subscriptionOnce(token).whenComplete(() {
      if (identical(_subInFlight[key], fut)) _subInFlight.remove(key);
    });
    _subInFlight[key] = fut;
    return fut;
  }

  Future<Subscription> _subscriptionOnce(String token) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 15);
    final sw = Stopwatch()..start();
    final tail = token.length > 4 ? token.substring(token.length - 4) : '••••';
    AppLog.instance.info('账户', '查询订阅状态 Token ••••$tail');
    try {
      final req = await client
          .getUrl(ApiSite.uri('/user/subscription'))
          .timeout(const Duration(seconds: 15));
      req.headers.set('Authorization', 'Bearer $token');
      req.headers.set('Accept', 'application/json');
      req.headers.set('User-Agent',
          'NovelAI-Client-Flutter/${AppLog.appVersion.isEmpty ? 'unknown' : AppLog.appVersion}');
      final resp = await req.close().timeout(const Duration(seconds: 15));
      final body = await resp
          .timeout(const Duration(seconds: 10))
          .transform(utf8.decoder)
          .join();
      if (resp.statusCode != 200) {
        AppLog.instance.error('账户',
            '订阅查询失败 HTTP ${resp.statusCode} 站点=${ApiSite.label} 耗时 ${sw.elapsedMilliseconds}ms body=${body.length > 160 ? body.substring(0, 160) : body}');
        // 第三方站点可能不放行额度接口：优雅降级，不误报 Token 失效
        if (!ApiSite.isOfficial &&
            const [404, 405, 501].contains(resp.statusCode)) {
          throw ApiException(
              '当前第三方站点不支持额度查询（HTTP ${resp.statusCode}），生成不受影响；切回官方可查额度');
        }
        throw ApiException('订阅查询失败 HTTP ${resp.statusCode}',
            statusCode: resp.statusCode);
      }
      final data = jsonDecode(body) as Map<String, dynamic>;
      final steps = (data['trainingStepsLeft'] as Map?) ?? const {};
      final fixed = (steps['fixedTrainingStepsLeft'] as num?)?.toInt() ?? 0;
      final purchased = (steps['purchasedTrainingSteps'] as num?)?.toInt() ?? 0;
      final usage = (data['usage'] as Map?) ?? const {};
      final sub = Subscription(
        tier: (data['tier'] as num?)?.toInt() ?? 0,
        active: data['active'] == true,
        anlas: fixed + purchased,
        usagePercent: (usage['percent'] as num?)?.toDouble() ?? 0,
        purchasedPercent: (usage['purchasedPercent'] as num?)?.toDouble() ?? 0,
        timeUntilNextPercent:
            (usage['timeUntilNextPercent'] as num?)?.toInt() ?? 0,
      );
      AppLog.instance.info('账户',
          '订阅查询成功 ${sub.tierName} active=${sub.active} Anlas=${sub.anlas} V5常规=${sub.usagePercent}% 额外=${sub.purchasedPercent}% 耗时 ${sw.elapsedMilliseconds}ms');
      return sub;
    } catch (e) {
      if (e is! ApiException) {
        AppLog.instance.error('账户',
            '订阅查询异常 ${friendlyError(e)} [${e.runtimeType}] $e 耗时 ${sw.elapsedMilliseconds}ms');
      }
      rethrow;
    } finally {
      client.close(force: true); // 强制回收 socket，不留半开连接进池
    }
  }

  /// 生成一张图，返回 PNG 字节。严格单图请求。
  Future<Uint8List> generate({
    required String token,
    required String model,
    required String prompt,
    required String negativePrompt,
    String characterPrompt = '',
    List<CharSlotData> characters = const [],
    bool charAutoPosition = true,
    required int width,
    required int height,
    required int steps,
    required double scale,
    required String sampler,
    required int seed,
    required String qualityTags, // 官方正面预设 off / light / standard
    String ucPreset = 'none', // 官方负面 UC 预设 none/heavy/light/human/furry
    Img2ImgConfig? img2img,
    InpaintConfig? inpaint,
    List<PreciseRef> preciseRefs = const [],
    bool streamPreview = false,
    void Function(Uint8List frame, int? stepIx)? onStreamFrame,
    // 真实进展回调（响应头/每一帧到达）：与预览开关解耦无条件触发，
    // 主页看门狗只按它计时；预览关时也必须有，否则正常生成被误杀。
    void Function()? onProgress,
  }) async {
    // 取消代次必须在入口第一行捕获：读参考/图生图文件期间用户取消时，
    // 若读完才捕获新代次，取消就失效、请求照发扣费（审计 P0-3）。
    final epoch = _genEpoch;
    bool cancelled() => epoch != _genEpoch;
    void throwIfCancelled() {
      if (cancelled()) throw const ApiException('已取消生成');
    }

    final isV5 = model.contains('diffusion-5');
    var fullPrompt = prompt.trim();
    // 官方正面质量预设：拼到末尾，不改写用户提示词/固定标签
    final quality = officialQualitySuffix(model, qualityTags);
    if (quality.isNotEmpty && fullPrompt.isNotEmpty) {
      fullPrompt = '${fullPrompt.replaceAll(RegExp(r'[,\s]+$'), '')}, $quality';
    } else if (quality.isNotEmpty) {
      fullPrompt = quality;
    }
    // 官方负面 UC 预设：拼到用户 UC 之前，用户负面文本原样保留
    final fullNegative = mergeUcPreset(model, ucPreset, negativePrompt);
    final effectiveChars =
        characters.isNotEmpty ? characters : migrateLegacyChar(characterPrompt);
    final captions =
        charCaptions(effectiveChars, autoPosition: charAutoPosition);
    final negCaptions =
        charNegativeCaptions(effectiveChars, autoPosition: charAutoPosition);
    final coords =
        useCharCoords(effectiveChars, autoPosition: charAutoPosition);
    // 精确参考：五组平行数组（字段形状按 NovelAI 文档，V5 细节待实机验证）
    // api 层硬截断（审计 P1-5）：超模型上限/V4.5 服装参考不再全发或
    // 静默改类型，截断情况记日志，面板/切模型时另有用户提示。
    final truncation = truncatePreciseRefs(preciseRefs, isV5);
    final activeRefs = truncation.kept;
    if (truncation.droppedOverLimit > 0 ||
        truncation.droppedCostume > 0 ||
        truncation.strengthClamped > 0) {
      AppLog.instance.warn('生成',
          '精确参考硬截断：发送 ${activeRefs.length} 张，超上限剔除 ${truncation.droppedOverLimit} 张，V4.5 服装剔除 ${truncation.droppedCostume} 张，强度钳制 ${truncation.strengthClamped} 张');
    }
    final refImages = <String>[];
    for (var i = 0; i < activeRefs.length; i++) {
      final r = activeRefs[i];
      refImages.add(
          await _encodeLocalImage(r.path, '精确参考第 ${i + 1} 张（${r.typeLabel}）'));
      throwIfCancelled();
    }
    final parameters = <String, dynamic>{
      'params_version': isV5 ? 4 : 3,
      'width': width,
      'height': height,
      'scale': scale,
      'sampler': sampler,
      'steps': steps,
      'seed': seed,
      'n_samples': 1,
      // 预设文本已由客户端按官方内容拼接，服务端开关保持关闭防重复添加
      'ucPreset': 3,
      'qualityToggle': false,
      'sm': false,
      'sm_dyn': false,
      'dynamic_thresholding': false,
      'controlnet_strength': 1,
      'legacy': false,
      'add_original_image': false,
      'cfg_rescale': 0,
      'noise_schedule': 'karras',
      'legacy_v3_extend': false,
      'uncond_scale': 1,
      'negative_prompt': fullNegative,
      'uc': fullNegative,
      'prompt': fullPrompt,
      'reference_image_multiple': <dynamic>[],
      'reference_information_extracted_multiple': <dynamic>[],
      'reference_strength_multiple': <dynamic>[],
      'extra_noise_seed': seed,
      'v4_prompt': {
        'use_coords': coords,
        'use_order': false,
        'caption': {'base_caption': fullPrompt, 'char_captions': captions},
      },
      'v4_negative_prompt': {
        'use_coords': false,
        'use_order': false,
        'caption': {'base_caption': fullNegative, 'char_captions': negCaptions},
      },
    };
    if (inpaint != null) {
      // 局部重绘：action=infill，image 原图 + mask 蒙版（白=重绘区）。
      // 字段形状按 NovelAI 公开 infill 形状，add_original_image=true 保留未涂区，
      // strength/noise 沿用图生图语义，待实机验证。
      // 缩放副本字节优先（与蒙版同尺寸）；无副本才读原图文件。
      parameters['image'] = inpaint.imageBytes != null
          ? base64Encode(inpaint.imageBytes!)
          : await _encodeLocalImage(inpaint.path, '局部重绘原图');
      parameters['mask'] = base64Encode(inpaint.maskPng);
      parameters['add_original_image'] = true;
      parameters['strength'] = 1;
      parameters['noise'] = 0;
      parameters['extra_noise_seed'] = seed;
    }
    if (img2img != null) {
      // 图生图：action=img2img，image 为 base64 原图（预检+缓存编码）
      parameters['image'] =
          await _encodeLocalImage(img2img.path, '图生图参考图');
      parameters['strength'] = img2img.strength;
      parameters['noise'] = img2img.noise;
      parameters['extra_noise_seed'] = seed;
    }
    throwIfCancelled(); // 读文件阶段取消在此拦截，绝不发出请求
    if (activeRefs.isNotEmpty) {
      parameters['director_reference_images'] = refImages;
      parameters['director_reference_descriptions'] = [
        for (final r in activeRefs)
          {
            'caption': {
              'base_caption': r.captionFor(isV5),
              'char_captions': <dynamic>[],
            },
            'legacy_uc': false,
          }
      ];
      parameters['director_reference_strength_values'] = [
        for (final r in activeRefs)
          isV5
              ? r.strength.clamp(0, 5).toDouble()
              : r.strength.clamp(0, 1).toDouble()
      ];
      // V5 必须为 0；V4.5 为 1 - fidelity
      parameters['director_reference_secondary_strength_values'] = [
        for (final r in activeRefs)
          isV5 ? 0 : (1 - r.fidelity).clamp(0, 1).toDouble()
      ];
      parameters['director_reference_information_extracted'] = [
        for (final _ in activeRefs) 1
      ];
    }
    final body = {
      'input': fullPrompt,
      'model': model,
      'action': inpaint != null
          ? 'infill'
          : img2img != null
              ? 'img2img'
              : 'generate',
      'parameters': parameters,
    };

    final kind = inpaint != null
        ? '局部重绘'
        : img2img != null
            ? '图生图'
            : activeRefs.isNotEmpty
                ? '精确参考x${activeRefs.length}'
                : '文生图';
    AppLog.instance.info('生成',
        '开始 $kind 站点=${ApiSite.label} model=$model ${width}x$height steps=$steps cfg=$scale seed=$seed');
    AppLog.instance.breadcrumb('发起$kind ${width}x$height $steps步 seed=$seed');
    final sw = Stopwatch()..start();
    throwIfCancelled();
    // V5 只能走流式端点：社区实测 /ai/generate-image ZIP 对 V4/V4.5/V5
    // 返回 500，beta.6 的零帧降级非流式对 V5 是降到必失败的端点。
    // 故 V5 强制流式（预览关时只不用中间帧），失败绝不降级 ZIP，
    // 改走错误条延迟重试；非 V5 仅 404/405/415 降级，断连不重发。
    final siteKey = ApiSite.base;
    final streamAllowed = _streamBreaker.allowsStream(siteKey, DateTime.now());
    final useStream = isV5 || (streamPreview && streamAllowed);
    if (!isV5 && streamPreview && !streamAllowed) {
      AppLog.instance.warn('生成',
          '流式熔断中（本站连续 ${_streamBreaker.dropsFor(siteKey)} 次响应头前断连），本次直接非流式生成（10 分钟后自动探活一次流式）');
    }
    if (useStream) {
      // 流式生成：POST /ai/generate-image-stream，parameters.stream='msgpack'。
      // 社区 SDK 实证帧格式：4 字节大端长度 + msgpack map
      // {event_type: intermediate/final, samp_ix, step_ix, image: bytes}；
      // SSE 模式多只有最终 newImage 帧，故用 msgpack 拿真实中间帧。
      // 仅端点不支持（404/405/415）且零帧时降级；断连/已收帧绝不重试。
      parameters['stream'] = 'msgpack';
      var frames = 0;
      var headersReceived = false;
      try {
        final img = await _postStream(token, body, kind, sw, (frame, stepIx) {
          frames++;
          onProgress?.call(); // 无条件：预览开关只控制是否显示帧
          if (streamPreview) onStreamFrame?.call(frame, stepIx);
        }, onHeaders: () {
          headersReceived = true;
          onProgress?.call();
        }, isCancelled: cancelled, onProgress: onProgress);
        _streamBreaker.recordSuccess(siteKey);
        return img;
      } catch (e) {
        if (cancelled()) throw ApiException('已取消生成');
        final code = e is ApiException ? e.statusCode : null;
        // 降级重发只认端点不支持信号；断连类一律不自动重发防双扣。
        final connDropped =
            e is HttpException || e is SocketException || e is TimeoutException;
        if (isV5) {
          // V5 无可用非流式端点：不降级、不自动重试（防双扣），
          // 原样抛给错误条，靠冷却倒计时延迟手动重试。
          AppLog.instance.warn('生成',
              'V5 流式失败（HTTP ${code ?? '-'}，零帧=$frames 响应头=${headersReceived ? '已收' : '未收'}），不降级非流式，等冷却后手动重试');
          rethrow;
        } else if (shouldDegradeStreamToZip(
            isV5: isV5, frames: frames, statusCode: code)) {
          // 只有明确的端点不支持（404/405/415）才自动降级重发：
          // 服务端明确拒绝、未受理，降级不会双扣。
          AppLog.instance.warn('生成', '流式接口不支持 HTTP $code，自动降级非流式生成');
          parameters.remove('stream');
        } else if (frames == 0 && connDropped && !headersReceived) {
          // 响应头前零帧断连：请求体已发出，服务端可能已受理/已生成，
          // 无响应头不能证明未扣费。绝不自动重发（旧版 3s 后降级重发
          // 可双扣，审计 P0-1）；只记熔断计数，下次直接走非流式，
          // 本次交错误条查余额后手动重试。
          final drops =
              _streamBreaker.recordDrop(siteKey, DateTime.now());
          AppLog.instance.warn('生成',
              '流式响应头前断连（零帧，${sw.elapsedMilliseconds}ms，本站连续第 $drops 次），不自动重发防双扣，等查余额后手动重试');
          rethrow;
        } else {
          rethrow;
        }
      }
    }
    throwIfCancelled();
    return _postZip(token, body, kind, sw,
        onHeaders: onProgress, isCancelled: cancelled);
  }

  static String _detailForLog(String detail) {
    final t = detail.trimLeft();
    if (t.startsWith('<')) return '(HTML 错误页 ${detail.length} 字节，已省略)';
    return detail.length > 200 ? detail.substring(0, 200) : detail;
  }

  static String _httpGenMessage(int code, String detail) {
    if (code == 504) {
      // 文案与实际冷却对齐（审计 P1-1）：只报错误条倒计时，
      // 不写死秒数（连续 504 冷却递增，写死必对不上）。
      return '服务端排队超时（HTTP 504）：NovelAI 算力繁忙，额度内生成排队更久。等错误条冷却倒计时结束再重试；重试前先看 Anlas 有没有扣，避免重复扣费';
    }
    if (code == 502 || code == 503) {
      return 'NovelAI 服务暂时不可用（HTTP $code），稍后重试；重试前先看 Anlas 有没有扣，避免重复扣费';
    }
    final t = detail.trimLeft();
    if (t.startsWith('<') || t.isEmpty) return '生成失败 HTTP $code';
    return '生成失败 HTTP $code ${detail.length > 200 ? detail.substring(0, 200) : detail}';
  }

  Future<Uint8List> _postZip(String token, Map<String, dynamic> body,
      String kind, Stopwatch sw,
      {void Function()? onHeaders, bool Function()? isCancelled}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      // idleTimeout 绝不能设 30s：日志实证流式请求恰在 30133ms 被
      // 「Connection closed before full header」断开，与 30s 空闲上限
      // 完全吻合（排队等响应头期间连接被判空闲回收）。生成排队可达
      // 数十秒，空闲上限须远大于排队+生成时长，防卡死靠看门狗/空闲
      // 响应超时，不靠连接池回收。
      ..idleTimeout = const Duration(seconds: 300);
    _client = client;
    try {
      // 连接/发送阶段必须有界：半开连接（切网/VPN/后台冻结后）下
      // postUrl 无超时会永远挂着，界面一直「生成中」且取消后状态错乱。
      final req = await client
          .postUrl(ApiSite.uri('/ai/generate-image'))
          .timeout(const Duration(seconds: 25));
      if (isCancelled?.call() ?? false) {
        throw const ApiException('已取消生成');
      }
      req.headers.set('Authorization', 'Bearer $token');
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('Accept', 'application/zip');
      // 单请求连接不复用：keepalive 池里的半开坏连接（代理/VPN/服务端
      // 静默回收后）会被下一张图复用，表现为偶尔响应头前断连、重进
      // 客户端好一阵又复发。明确关连接，每张图全新连接。
      req.headers.set('Connection', 'close');
      req.headers.set('User-Agent',
          'NovelAI-Client-Flutter/${AppLog.appVersion.isEmpty ? 'unknown' : AppLog.appVersion}');
      req.add(utf8.encode(jsonEncode(body)));
      final resp = await req.close().timeout(const Duration(seconds: 180));
      onHeaders?.call();
      // 响应体同样要有空闲超时：只给响应头设超时时，服务端发完头
      // 中途停流会让 fold 永远等下去（一直卡生成中的主因之一）。
      final bytes = await resp
          .timeout(const Duration(seconds: 60))
          .fold<BytesBuilder>(BytesBuilder(), (b, chunk) => b..add(chunk))
          .then((b) => b.takeBytes());
      if (resp.statusCode != 200) {
        final detail = utf8.decode(bytes, allowMalformed: true);
        AppLog.instance.error('生成',
            '$kind 失败 endpoint=/ai/generate-image HTTP ${resp.statusCode} 耗时 ${sw.elapsedMilliseconds}ms ${_detailForLog(detail)}');
        throw ApiException(_httpGenMessage(resp.statusCode, detail),
            statusCode: resp.statusCode);
      }
      AppLog.instance.info('生成',
          '$kind 成功 耗时 ${sw.elapsedMilliseconds}ms 返回 ${bytes.length} 字节');
      return extractFirstFromZip(bytes);
    } catch (e) {
      if (e is! ApiException) {
        AppLog.instance.error('生成',
            '$kind 异常 ${friendlyError(e)} [${e.runtimeType}] $e 耗时 ${sw.elapsedMilliseconds}ms');
      }
      rethrow;
    } finally {
      client.close(force: true); // 强制回收 socket，不留半开连接进池
      if (identical(_client, client)) _client = null;
    }
  }

  Future<Uint8List> _postStream(
      String token,
      Map<String, dynamic> body,
      String kind,
      Stopwatch sw,
      void Function(Uint8List frame, int? stepIx) onFrame,
      {void Function()? onHeaders,
      bool Function()? isCancelled,
      void Function()? onProgress}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      // idleTimeout 绝不能设 30s：日志实证流式请求恰在 30133ms 被
      // 「Connection closed before full header」断开，与 30s 空闲上限
      // 完全吻合（排队等响应头期间连接被判空闲回收）。生成排队可达
      // 数十秒，空闲上限须远大于排队+生成时长，防卡死靠看门狗/空闲
      // 响应超时，不靠连接池回收。
      ..idleTimeout = const Duration(seconds: 300);
    _client = client;
    try {
      final req = await client
          .postUrl(ApiSite.uri('/ai/generate-image-stream'))
          .timeout(const Duration(seconds: 25));
      if (isCancelled?.call() ?? false) {
        throw const ApiException('已取消生成');
      }
      req.headers.set('Authorization', 'Bearer $token');
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('Accept', 'application/x-msgpack');
      req.headers.set('Connection', 'close'); // 同上，不复用 keepalive 坏连接
      req.headers.set('User-Agent',
          'NovelAI-Client-Flutter/${AppLog.appVersion.isEmpty ? 'unknown' : AppLog.appVersion}');
      req.add(utf8.encode(jsonEncode(body)));
      final resp = await req.close().timeout(const Duration(seconds: 180));
      onHeaders?.call();
      AppLog.instance.info('生成',
          '$kind 流式响应头到达 HTTP ${resp.statusCode} 耗时 ${sw.elapsedMilliseconds}ms');
      if (resp.statusCode != 200) {
        final bytes = await resp
            .timeout(const Duration(seconds: 30))
            .fold<BytesBuilder>(BytesBuilder(), (b, chunk) => b..add(chunk))
            .then((b) => b.takeBytes());
        final detail = utf8.decode(bytes, allowMalformed: true);
        AppLog.instance.error('生成',
            '$kind 流式失败 endpoint=/ai/generate-image-stream HTTP ${resp.statusCode} 耗时 ${sw.elapsedMilliseconds}ms ${_detailForLog(detail)}');
        throw ApiException(_httpGenMessage(resp.statusCode, detail),
            statusCode: resp.statusCode);
      }
      final frames = GenFrameBuffer();
      Uint8List? finalImage; // 只认终帧携带的图片，中间帧绝不充成品
      var frameCount = 0;
      var sawFinal = false;
      // 空闲超时 75s（旧版 180s 且终帧后还要等服务端关连接，
      // 代理/服务端不关连接时图已出完仍卡生成中数分钟）；
      // 另设整请求 300s 上限防细流滴漏无限拖延。
      await for (final chunk in resp.timeout(const Duration(seconds: 75))) {
        if (sw.elapsedMilliseconds > 300000) {
          throw TimeoutException('流式生成超过 300 秒未完成');
        }
        for (final frameBytes in frames.add(chunk)) {
          final obj = MsgpackDecoder(frameBytes).decode();
          if (obj is! Map) continue;
          final eventType = '${obj['event_type'] ?? obj['event'] ?? ''}';
          final stepIx = (obj['step_ix'] as num?)?.toInt();
          final raw = obj['image'] ?? obj['data'];
          Uint8List? image;
          if (raw is Uint8List) {
            image = raw;
          } else if (raw is List<int>) {
            image = Uint8List.fromList(raw);
          } else if (raw is String && raw.isNotEmpty) {
            image = base64Decode(raw);
          }
          frameCount++;
          onProgress?.call(); // 任意帧到达都算进展，与预览开关无关
          AppLog.instance.info('生成',
              '流式帧 #$frameCount event=$eventType step=$stepIx bytes=${image?.length ?? 0}');
          final isFinal = eventType == 'final' || eventType == 'newImage';
          if (image != null && image.isNotEmpty) {
            onFrame(image, stepIx);
            if (isFinal) finalImage = image;
          }
          if (isFinal) sawFinal = true;
        }
        // 收到终帧立即结束，不等连接关闭
        if (sawFinal && finalImage != null) break;
      }
      if (!sawFinal || finalImage == null) {
        // 中途断开/终帧无图：中间帧是低清预览，绝不当成品保存；
        // 服务端可能已生成扣费，按扣费不确定交错误条。
        throw ApiException(sawFinal
            ? '流式生成终帧未携带图片，未保存；是否扣费不确定，先看账户余额再决定是否重试'
            : '流式生成未收到终帧（已收 $frameCount 帧），未保存；是否扣费不确定，先看账户余额再决定是否重试');
      }
      AppLog.instance.info('生成',
          '$kind 流式成功 帧数=$frameCount 耗时 ${sw.elapsedMilliseconds}ms 最终 ${finalImage.length} 字节');
      return requireImageMagic(finalImage, '$kind 流式生成');
    } catch (e) {
      if (e is! ApiException) {
        AppLog.instance.error('生成',
            '$kind 流式异常 ${friendlyError(e)} [${e.runtimeType}] $e 耗时 ${sw.elapsedMilliseconds}ms');
      }
      rethrow;
    } finally {
      client.close(force: true); // 强制回收 socket，不留半开连接进池
      if (identical(_client, client)) _client = null;
    }
  }
}


/// 流式帧重组缓冲：4 字节大端长度 + msgpack 帧体。
/// 按 chunk 队列保存，只在帧完整时拼装该帧；旧实现每到一个 chunk
/// 就把全部已收字节 toBytes() 复制一遍再 sublist，大帧多 chunk 时
/// 是 O(n²) 复制，生图久了主线程被复制占满、界面发卡。
class GenFrameBuffer {
  final List<Uint8List> _chunks = [];
  int _headOffset = 0; // 首 chunk 已消费字节数
  int _total = 0; // 未消费总字节数

  int get pendingBytes => _total;

  /// 喂入一个 chunk，返回本次凑齐的完整帧体列表（不含长度头）。
  List<Uint8List> add(List<int> chunk) {
    if (chunk.isNotEmpty) {
      final c = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
      _chunks.add(c);
      _total += c.length;
    }
    final out = <Uint8List>[];
    while (_total >= 4) {
      final len = _peekUint32();
      if (len <= 0 || len > 64 * 1024 * 1024) {
        throw Exception('流式帧长度异常 $len');
      }
      if (_total < 4 + len) break;
      _consume(4);
      out.add(_take(len));
    }
    return out;
  }

  int _peekUint32() {
    var v = 0;
    var need = 4;
    var first = true;
    for (final c in _chunks) {
      var i = first ? _headOffset : 0;
      first = false;
      while (i < c.length && need > 0) {
        v = (v << 8) | c[i++];
        need--;
      }
      if (need == 0) break;
    }
    return v;
  }

  void _consume(int n) {
    _total -= n;
    while (n > 0) {
      final avail = _chunks.first.length - _headOffset;
      if (avail <= n) {
        n -= avail;
        _chunks.removeAt(0);
        _headOffset = 0;
      } else {
        _headOffset += n;
        n = 0;
      }
    }
  }

  Uint8List _take(int n) {
    final out = Uint8List(n);
    var written = 0;
    while (written < n) {
      final c = _chunks.first;
      final avail = c.length - _headOffset;
      final take = avail < n - written ? avail : n - written;
      out.setRange(written, written + take, c, _headOffset);
      written += take;
      _consume(take);
    }
    return out;
  }
}

/// 从 NovelAI 返回的 zip 里取出第一张图（stored / deflate）。
/// 必须走中央目录：流式 zip 的本地头带 data descriptor 时
/// compSize=0，按本地头读会解出 0 字节空图（主页空白的根因）。
Uint8List extractFirstFromZip(Uint8List zip) {
  final data = ByteData.sublistView(zip);
  // 找 EOCD（PK\x05\x06），从尾部向前扫
  var eocd = -1;
  for (var i = zip.length - 22; i >= 0 && i >= zip.length - 22 - 65536; i--) {
    if (data.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd >= 0) {
    final count = data.getUint16(eocd + 10, Endian.little);
    var off = data.getUint32(eocd + 16, Endian.little);
    for (var n = 0; n < count && off + 46 <= zip.length; n++) {
      if (data.getUint32(off, Endian.little) != 0x02014b50) break;
      final method = data.getUint16(off + 10, Endian.little);
      final compSize = data.getUint32(off + 20, Endian.little);
      final nameLen = data.getUint16(off + 28, Endian.little);
      final extraLen = data.getUint16(off + 30, Endian.little);
      final commentLen = data.getUint16(off + 32, Endian.little);
      final localOff = data.getUint32(off + 42, Endian.little);
      final name = utf8.decode(zip.sublist(off + 46, off + 46 + nameLen),
          allowMalformed: true);
      if (!name.endsWith('/') && compSize > 0) {
        if (localOff + 30 > zip.length) {
          throw const ApiException('生成返回的 ZIP 已损坏，未保存；是否扣费不确定，先看账户余额再决定是否重试');
        }
        final lNameLen = data.getUint16(localOff + 26, Endian.little);
        final lExtraLen = data.getUint16(localOff + 28, Endian.little);
        final contentStart = localOff + 30 + lNameLen + lExtraLen;
        if (contentStart + compSize > zip.length) {
          throw const ApiException('生成返回的 ZIP 已损坏，未保存；是否扣费不确定，先看账户余额再决定是否重试');
        }
        final content = zip.sublist(contentStart, contentStart + compSize);
        final out = method == 0
            ? Uint8List.fromList(content)
            : method == 8
                ? Uint8List.fromList(ZLibDecoder(raw: true).convert(content))
                : throw Exception('不支持的 zip 压缩方式 $method');
        AppLog.instance.info(
            '生成', 'zip 解包 $name 方法=$method 压缩=$compSize 解出=${out.length} 字节');
        return requireImageMagic(out, '生成 ZIP 解包');
      }
      off += 46 + nameLen + extraLen + commentLen;
    }
  }
  // 无中央目录：只有魔数确认为图片才按原始字节处理，
  // 否则是网关 HTML/JSON 错误页，报错未保存，绝不存成 .png。
  if (hasImageMagic(zip)) {
    AppLog.instance.warn(
        '生成', '返回内容无 zip 中央目录但为有效图片，按原始字节处理 ${zip.length} 字节');
    return zip;
  }
  throw ApiException(
      '生成返回内容不是有效 ZIP/图片（${zip.length} 字节，可能是网关错误页），未保存；是否扣费不确定，先看账户余额再决定是否重试');
}

/// 极简 MessagePack 解码（只覆盖流式帧用到的 map/str/bin/int/bool/nil/array）。
class MsgpackDecoder {
  final Uint8List _b;
  int _i = 0;
  MsgpackDecoder(this._b);

  Object? decode() => _read();

  int _u8() => _b[_i++];
  int _uint(int n) {
    var v = 0;
    for (var k = 0; k < n; k++) {
      v = (v << 8) | _u8();
    }
    return v;
  }

  Object? _read() {
    final t = _u8();
    if (t <= 0x7f) return t;
    if (t >= 0xe0) return t - 256;
    if (t >= 0x80 && t <= 0x8f) return _map(t & 0x0f);
    if (t >= 0x90 && t <= 0x9f) return _array(t & 0x0f);
    if (t >= 0xa0 && t <= 0xbf) return _str(t & 0x1f);
    switch (t) {
      case 0xc0:
        return null;
      case 0xc2:
        return false;
      case 0xc3:
        return true;
      case 0xc4:
        return _bin(_u8());
      case 0xc5:
        return _bin(_uint(2));
      case 0xc6:
        return _bin(_uint(4));
      case 0xca:
        final v =
            ByteData.sublistView(_b, _i, _i + 4).getFloat32(0, Endian.big);
        _i += 4;
        return v;
      case 0xcb:
        final v =
            ByteData.sublistView(_b, _i, _i + 8).getFloat64(0, Endian.big);
        _i += 8;
        return v;
      case 0xcc:
        return _u8();
      case 0xcd:
        return _uint(2);
      case 0xce:
        return _uint(4);
      case 0xcf:
        return _uint(8);
      case 0xd0:
        final v = _u8();
        return v > 127 ? v - 256 : v;
      case 0xd1:
        final v = _uint(2);
        return v > 32767 ? v - 65536 : v;
      case 0xd2:
        final v = _uint(4);
        return v > 2147483647 ? v - 4294967296 : v;
      case 0xd3:
        return _uint(8);
      case 0xd9:
        return _str(_u8());
      case 0xda:
        return _str(_uint(2));
      case 0xdb:
        return _str(_uint(4));
      case 0xdc:
        return _array(_uint(2));
      case 0xdd:
        return _array(_uint(4));
      case 0xde:
        return _map(_uint(2));
      case 0xdf:
        return _map(_uint(4));
      default:
        throw FormatException('不支持的 msgpack 类型 0x${t.toRadixString(16)}');
    }
  }

  Map<String, Object?> _map(int n) {
    final m = <String, Object?>{};
    for (var k = 0; k < n; k++) {
      final key = '${_read()}';
      m[key] = _read();
    }
    return m;
  }

  List<Object?> _array(int n) => [for (var k = 0; k < n; k++) _read()];

  String _str(int n) {
    final v = utf8.decode(_b.sublist(_i, _i + n), allowMalformed: true);
    _i += n;
    return v;
  }

  Uint8List _bin(int n) {
    final v = Uint8List.sublistView(_b, _i, _i + n);
    _i += n;
    return Uint8List.fromList(v);
  }
}
