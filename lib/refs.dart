/// 图生图、精确参考与局部重绘的配置模型。
class Img2ImgConfig {
  String path; // 本地参考图路径
  double strength; // 0.01 - 0.99
  double noise; // 0 - 1
  Img2ImgConfig({required this.path, this.strength = 0.55, this.noise = 0});
}

/// 精确参考类型：character / style / character&style / costume（服装，V5 专属）
class PreciseRef {
  String path;
  String type;
  double strength; // V5: 0-5（1 为中点）；V4.5: 0-1
  double fidelity; // 仅 V4.5，0-1
  bool preferOutfit; // V5 角色/角色与风格：优先同款服装
  bool enabled;
  PreciseRef({
    required this.path,
    this.type = 'character',
    this.strength = 1,
    this.fidelity = 0.75,
    this.preferOutfit = false,
    this.enabled = true,
  });

  String get typeLabel {
    switch (type) {
      case 'style':
        return '风格';
      case 'character&style':
        return '角色与风格';
      case 'costume':
        return '服装';
      default:
        return '角色';
    }
  }

  /// 映射到 director_reference_descriptions 的 base_caption。
  /// V5 优先同款服装用 *_mainoutfit，关闭用 *_anyoutfit（待实机验证）。
  String captionFor(bool isV5) {
    if (!isV5) return type == 'costume' ? 'character' : type;
    if (type == 'character' || type == 'character&style') {
      return preferOutfit ? '${type}_mainoutfit' : '${type}_anyoutfit';
    }
    return type;
  }
}

/// 局部重绘配置：原图路径 + 蒙版 PNG 字节（白=重绘区）。
class InpaintConfig {
  String path;
  List<int> maskPng;
  String prompt;
  InpaintConfig({required this.path, required this.maskPng, required this.prompt});
}
