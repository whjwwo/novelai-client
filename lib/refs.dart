/// 图生图、精确参考与局部重绘的配置模型。
class Img2ImgConfig {
  String path; // 本地参考图路径
  double strength; // 0.01 - 0.99
  double noise; // 0 - 1
  Img2ImgConfig({required this.path, this.strength = 0.55, this.noise = 0});

  /// 参数快照深拷贝（审计 P1-3）：生成中改面板不影响本批。
  Img2ImgConfig copy() =>
      Img2ImgConfig(path: path, strength: strength, noise: noise);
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

  /// 类型适用说明（面板切换类型时显示一句，避免靠猜）。
  String get typeHint {
    switch (type) {
      case 'style':
        return '借画风、配色与质感，不锁定图中人物长相。';
      case 'character&style':
        return '同时参考角色长相与整体画风，约束最强，提示词冲突时更易锁构图。';
      case 'costume':
        return '参考服装款式与配饰，不锁定人物长相（V5 专属）。';
      default:
        return '锁同一角色的长相、发型与标志特征，服装可随提示词变化。';
    }
  }

  /// 参数快照深拷贝（审计 P1-3）：生成中改面板不影响本批。
  PreciseRef copy() => PreciseRef(
        path: path,
        type: type,
        strength: strength,
        fidelity: fidelity,
        preferOutfit: preferOutfit,
        enabled: enabled,
      );

  /// 把另一张的配置（类型/强度/保真度/优先同款服装）复制过来；
  /// 不动本张的路径与启用开关（复制配置到全部时逐张启用状态保留）。
  void copyConfigFrom(PreciseRef other) {
    type = other.type;
    strength = other.strength;
    fidelity = other.fidelity;
    preferOutfit = other.preferOutfit;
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
/// [imageBytes] 非空时发送缩放副本字节（与蒙版同尺寸，审计 P1-2），
/// 为空时按 [path] 读原图文件。
class InpaintConfig {
  String path;
  List<int> maskPng;
  String prompt;
  List<int>? imageBytes;
  InpaintConfig(
      {required this.path,
      required this.maskPng,
      required this.prompt,
      this.imageBytes});
}
