/// NovelAI 官方质量预设（正面 Quality Tags / 负面 UC Preset）。
///
/// 内容按官方文档核实（docs.novelai.net qualitytags / undesiredcontent，
/// 2026-08-27 V5 版与 2026-08-02 V4.5 版归档）：
/// - 正面：生成时拼到提示词末尾，不改写用户提示词与固定标签。
/// - 负面：生成时拼到用户 UC 之前，不改写用户负面文本。
/// 两者独立选择、独立记忆（AppSettings.genQuality / genUcPreset）。
library;

/// 正面质量预设选项（按模型可用性过滤）。
/// V5 Full/Curated：off / light / standard；
/// V4.5 Full/Curated：官方只有 standard（无 Light）。
List<String> qualityOptionsFor(String model) =>
    model.contains('diffusion-5')
        ? const ['off', 'light', 'standard']
        : const ['off', 'standard'];

/// 负面 UC 预设选项（按模型可用性过滤）。
/// V5 与 V4.5 Full：none / heavy / light / human / furry；
/// V4.5 Curated：官方无 Furry Focus。
List<String> ucPresetOptionsFor(String model) =>
    model == 'nai-diffusion-4-5-curated'
        ? const ['none', 'heavy', 'light', 'human']
        : const ['none', 'heavy', 'light', 'human', 'furry'];

String qualityLabel(String q) => switch (q) {
      'off' => '关',
      'light' => 'Light 轻量',
      'standard' => 'Standard 标准',
      _ => q,
    };

String ucPresetLabel(String u) => switch (u) {
      'none' => '无',
      'heavy' => 'Heavy 重度',
      'light' => 'Light 轻度',
      'human' => '人类聚焦',
      'furry' => '兽人聚焦',
      _ => u,
    };

/// 官方正面质量词（拼到提示词末尾）。off 或该模型不支持时返回空串。
/// 存储值在当前模型不可用时（如 V4.5 选了 Light）按 Standard 处理，
/// 与参数页展示的实际生效档位一致。
String officialQualitySuffix(String model, String quality) {
  if (quality == 'off') return '';
  final isV5 = model.contains('diffusion-5');
  if (isV5) {
    return quality == 'light'
        ? 'very aesthetic, amazing quality, no text'
        : 'very aesthetic, masterpiece, no text';
  }
  if (model == 'nai-diffusion-4-5-curated') {
    return 'location, masterpiece, no text, -0.8::feet::, rating:general';
  }
  // V4.5 Full
  return 'location, very aesthetic, masterpiece, no text';
}

/// 当前模型下实际生效的正面档位（存储值不可用时回落展示用）。
String effectiveQuality(String model, String quality) {
  if (qualityOptionsFor(model).contains(quality)) return quality;
  return 'standard';
}

/// 当前模型下实际生效的负面档位（存储值不可用时回落为无）。
String effectiveUcPreset(String model, String preset) {
  if (ucPresetOptionsFor(model).contains(preset)) return preset;
  return 'none';
}

const String _heavyV5 =
    'lowres, artistic error, film grain, scan artifacts, worst quality, '
    'bad quality, jpeg artifacts, very displeasing, chromatic aberration, '
    'dithering, halftone, screentone, multiple views, logo, '
    'too many watermarks, negative space, blank page';

const String _furryV5 =
    '{worst quality}, distracting watermark, unfinished, bad quality, '
    '{widescreen}, upscale, {sequence}, {{grandfathered content}}, '
    'blurred foreground, chromatic aberration, sketch, everyone, '
    '[sketch background], simple, [flat colors], ych (character), outline, '
    'multiple scenes, [[horror (theme)]], comic';

const String _furryV45 =
    '{worst quality}, distracting watermark, unfinished, bad quality, '
    '{widescreen}, upscale, {sequence}, {{grandfathered content}}, '
    'blurred foreground, chromatic aberration, sketch, everyone, '
    '[sketch background], simple, [flat colors], ych (character), outline, '
    'multiple scenes, horror (theme), comic';

/// 官方负面 UC 预设词（拼到用户 UC 之前）。none 或不支持时返回空串。
String officialUcPrefix(String model, String preset) {
  final p = effectiveUcPreset(model, preset);
  if (p == 'none') return '';
  final isV5 = model.contains('diffusion-5');
  if (model == 'nai-diffusion-4-5-curated') {
    return switch (p) {
      'heavy' =>
        'blurry, lowres, upscaled, artistic error, film grain, scan artifacts, '
            'worst quality, bad quality, jpeg artifacts, very displeasing, '
            'chromatic aberration, halftone, multiple views, logo, '
            'too many watermarks, negative space, blank page',
      'light' =>
        'blurry, lowres, upscaled, artistic error, scan artifacts, '
            'jpeg artifacts, logo, too many watermarks, negative space, blank page',
      'human' =>
        'blurry, lowres, upscaled, artistic error, film grain, scan artifacts, '
            'bad anatomy, bad hands, worst quality, bad quality, jpeg artifacts, '
            'very displeasing, chromatic aberration, halftone, multiple views, '
            'logo, too many watermarks, @_@, mismatched pupils, glowing eyes, '
            'negative space, blank page',
      _ => '',
    };
  }
  // V5 Full/Curated 与 V4.5 Full 共用 Heavy / Human Focus 主体
  return switch (p) {
    'heavy' => _heavyV5,
    'human' =>
      '$_heavyV5, @_@, mismatched pupils, glowing eyes, bad anatomy',
    'furry' => isV5 ? _furryV5 : _furryV45,
    'light' => isV5
        ? 'lowres, bad hands, bad anatomy, artistic error, sepia, white haze, '
            'worst quality, very displeasing, jpeg artifacts, 0::ai-generated::'
        : 'lowres, artistic error, scan artifacts, worst quality, bad quality, '
            'jpeg artifacts, multiple views, very displeasing, '
            'too many watermarks, negative space, blank page',
    _ => '',
  };
}

/// 把官方负面预设拼到用户 UC 前：用户文本原样保留在后；
/// 用户 UC 已以同一预设开头时不重复拼。
String mergeUcPreset(String model, String preset, String userUc) {
  final prefix = officialUcPrefix(model, preset);
  final uc = userUc.trim();
  if (prefix.isEmpty) return uc;
  if (uc.isEmpty) return prefix;
  if (uc.startsWith(prefix)) return uc;
  return '$prefix, $uc';
}
