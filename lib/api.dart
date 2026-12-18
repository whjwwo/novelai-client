import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_log.dart';
import 'refs.dart';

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
  const ApiException(this.message, {this.statusCode});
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

class NovelAiApi {
  // 只跟踪生成请求的 client：订阅查询用独立 client，
  // 避免取消生成误杀订阅查询、或订阅查询覆盖生成 client。
  HttpClient? _client;
  static const String _host = 'image.novelai.net';

  void cancel() {
    _client?.close(force: true);
    _client = null;
  }

  Future<Subscription> subscription(String token) async {
    final client = HttpClient();
    final sw = Stopwatch()..start();
    final tail = token.length > 4 ? token.substring(token.length - 4) : '••••';
    AppLog.instance.info('账户', '查询订阅状态 Token ••••$tail');
    try {
      final req = await client.getUrl(Uri.https(_host, '/user/subscription'));
      req.headers.set('Authorization', 'Bearer $token');
      req.headers.set('Accept', 'application/json');
      req.headers.set('User-Agent', 'NovelAI-Client-Flutter/0.3');
      final resp = await req.close().timeout(const Duration(seconds: 30));
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode != 200) {
        AppLog.instance.error('账户',
            '订阅查询失败 HTTP ${resp.statusCode} 耗时 ${sw.elapsedMilliseconds}ms body=${body.length > 160 ? body.substring(0, 160) : body}');
        throw ApiException('订阅查询失败 HTTP ${resp.statusCode}',
            statusCode: resp.statusCode);
      }
      final data = jsonDecode(body) as Map<String, dynamic>;
      final steps = (data['trainingStepsLeft'] as Map?) ?? const {};
      final fixed = (steps['fixedTrainingStepsLeft'] as num?)?.toInt() ?? 0;
      final purchased =
          (steps['purchasedTrainingSteps'] as num?)?.toInt() ?? 0;
      final usage = (data['usage'] as Map?) ?? const {};
      final sub = Subscription(
        tier: (data['tier'] as num?)?.toInt() ?? 0,
        active: data['active'] == true,
        anlas: fixed + purchased,
        usagePercent: (usage['percent'] as num?)?.toDouble() ?? 0,
        purchasedPercent:
            (usage['purchasedPercent'] as num?)?.toDouble() ?? 0,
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
      client.close();
    }
  }

  /// 生成一张图，返回 PNG 字节。严格单图请求。
  Future<Uint8List> generate({
    required String token,
    required String model,
    required String prompt,
    required String negativePrompt,
    required String characterPrompt,
    required int width,
    required int height,
    required int steps,
    required double scale,
    required String sampler,
    required int seed,
    required String qualityTags, // off / light / standard
    Img2ImgConfig? img2img,
    InpaintConfig? inpaint,
    List<PreciseRef> preciseRefs = const [],
  }) async {
    final isV5 = model.contains('diffusion-5');
    var fullPrompt = prompt.trim();
    final quality = qualityTags == 'light'
        ? 'very aesthetic, amazing quality, no text'
        : qualityTags == 'standard'
            ? 'very aesthetic, masterpiece, no text'
            : '';
    if (quality.isNotEmpty) {
      fullPrompt = '${fullPrompt.replaceAll(RegExp(r'[,\s]+$'), '')}, $quality';
    }
    final charCaptions = characterPrompt.trim().isEmpty
        ? <Map<String, dynamic>>[]
        : [
            {
              'char_caption': 'girl, ${characterPrompt.trim()}',
              'centers': [
                {'x': 0.5, 'y': 0.5}
              ],
            }
          ];
    // 精确参考：五组平行数组（字段形状按 NovelAI 文档，V5 细节待实机验证）
    final activeRefs = preciseRefs.where((r) => r.enabled).toList();
    final refImages = <String>[];
    for (final r in activeRefs) {
      refImages.add(base64Encode(await File(r.path).readAsBytes()));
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
        'negative_prompt': negativePrompt,
        'uc': negativePrompt,
        'prompt': fullPrompt,
        'reference_image_multiple': <dynamic>[],
        'reference_information_extracted_multiple': <dynamic>[],
        'reference_strength_multiple': <dynamic>[],
        'extra_noise_seed': seed,
        'v4_prompt': {
          'use_coords': false,
          'use_order': false,
          'caption': {'base_caption': fullPrompt, 'char_captions': charCaptions},
        },
        'v4_negative_prompt': {
          'use_coords': false,
          'use_order': false,
          'caption': {'base_caption': negativePrompt, 'char_captions': <dynamic>[]},
        },
    };
    if (inpaint != null) {
      // 局部重绘：action=infill，image 原图 + mask 蒙版（白=重绘区）。
      // 字段形状按 NovelAI 公开 infill 形状，add_original_image=true 保留未涂区，
      // strength/noise 沿用图生图语义，待实机验证。
      parameters['image'] =
          base64Encode(await File(inpaint.path).readAsBytes());
      parameters['mask'] = base64Encode(inpaint.maskPng);
      parameters['add_original_image'] = true;
      parameters['strength'] = 1;
      parameters['noise'] = 0;
      parameters['extra_noise_seed'] = seed;
    }
    if (img2img != null) {
      // 图生图：action=img2img，image 为 base64 原图
      parameters['image'] =
          base64Encode(await File(img2img.path).readAsBytes());
      parameters['strength'] = img2img.strength;
      parameters['noise'] = img2img.noise;
      parameters['extra_noise_seed'] = seed;
    }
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
          isV5 ? r.strength.clamp(0, 5).toDouble() : r.strength.clamp(0, 1).toDouble()
      ];
      // V5 必须为 0；V4.5 为 1 - fidelity
      parameters['director_reference_secondary_strength_values'] = [
        for (final r in activeRefs) isV5 ? 0 : (1 - r.fidelity).clamp(0, 1).toDouble()
      ];
      parameters['director_reference_information_extracted'] = [
        for (final _ in activeRefs) 1
      ];
    }
    final body = {
      'input': fullPrompt,
      'model': model,
      'action': inpaint != null ? 'infill' : img2img != null ? 'img2img' : 'generate',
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
        '开始 $kind model=$model ${width}x$height steps=$steps cfg=$scale seed=$seed');
    final sw = Stopwatch()..start();
    final client = HttpClient();
    _client = client;
    try {
      final req =
          await client.postUrl(Uri.https(_host, '/ai/generate-image'));
      req.headers.set('Authorization', 'Bearer $token');
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('Accept', 'application/zip');
      req.headers.set('User-Agent', 'NovelAI-Client-Flutter/0.3');
      req.add(utf8.encode(jsonEncode(body)));
      final resp = await req.close().timeout(const Duration(seconds: 180));
      final bytes = await resp
          .fold<BytesBuilder>(BytesBuilder(), (b, chunk) => b..add(chunk))
          .then((b) => b.takeBytes());
      if (resp.statusCode != 200) {
        final detail = utf8.decode(bytes, allowMalformed: true);
        AppLog.instance.error('生成',
            '$kind 失败 HTTP ${resp.statusCode} 耗时 ${sw.elapsedMilliseconds}ms ${detail.length > 200 ? detail.substring(0, 200) : detail}');
        throw ApiException(
            '生成失败 HTTP ${resp.statusCode} ${detail.length > 200 ? detail.substring(0, 200) : detail}',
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
      client.close();
      if (identical(_client, client)) _client = null;
    }
  }
}

/// 从 NovelAI 返回的 zip 里取出第一张图（stored / deflate）。
Uint8List extractFirstFromZip(Uint8List zip) {
  final data = ByteData.sublistView(zip);
  var offset = 0;
  while (offset + 30 <= zip.length) {
    final sig = data.getUint32(offset, Endian.little);
    if (sig != 0x04034b50) break; // PK\x03\x04
    final method = data.getUint16(offset + 8, Endian.little);
    final compSize = data.getUint32(offset + 18, Endian.little);
    final nameLen = data.getUint16(offset + 26, Endian.little);
    final extraLen = data.getUint16(offset + 28, Endian.little);
    final nameStart = offset + 30;
    final name = utf8.decode(
        zip.sublist(nameStart, nameStart + nameLen),
        allowMalformed: true);
    final contentStart = nameStart + nameLen + extraLen;
    final content = zip.sublist(contentStart, contentStart + compSize);
    if (!name.endsWith('/')) {
      if (method == 0) return Uint8List.fromList(content);
      if (method == 8) {
        final decoded = ZLibDecoder(raw: true).convert(content);
        return Uint8List.fromList(decoded);
      }
      throw Exception('不支持的 zip 压缩方式 $method');
    }
    offset = contentStart + compSize;
  }
  // 不是 zip 时按原始图片字节处理
  return zip;
}
