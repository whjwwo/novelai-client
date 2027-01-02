import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'ai_rules_builtin.dart';
import 'amenorira.dart';
import 'ai_tavern_preset.dart';
import 'app_log.dart';
import 'base_url_guard.dart';
import 'app_settings.dart';
import 'characters.dart';
import 'json_file_store.dart';
import 'refs.dart';
import 'tags.dart';
import 'theme.dart';

/// AI 助手：对话产出 NovelAI 提示词卡片，填入现有生成流程。
/// 接口为 OpenAI 兼容 /chat/completions，用户在助手设置里自配
/// Base URL / 模型 / 密钥（密钥只进安全存储，不硬编码、不落设置文件）。
/// 规则采用 Xie 的两套：NAI 规范改进版（规则 1–32）+ 思维链改进版，
/// 提炼为系统提示词（原文 85KB 全量发送每轮 token 过大，取其可执行核心）。
/// v0.8.67 打磨：流式输出、历史带卡片上下文、取消状态机、容错解析、
/// 接口兼容回退（思考参数/流式不支持自动降级）、人话错误、草稿与搜索。
/// v0.8.68 参考哈基米提示词助手与 Aaalice_Pocket 的设计想法（不抄代码/
/// 内置提示词）：顶栏模型/思考/token 胶囊、钉住展开条、本窗口提示词
/// 清单与导出、下一组/随机灵感快捷动作、清空上下文保留卡片、接口预设
/// 切换、流式阶段显示。
/// v0.8.69 提示词规则管理页：两套规则原文内置（ai_rules_builtin.dart），
/// 可查看/启用停用/编辑/新增/复制/删除/恢复原文，持久化在
/// ai_assistant.json 的 rules 字段（旧数据无此字段时种子内置两条，
/// 之后以用户保存为准，删光也不回退重种）。启用的规则全文拼进
/// 系统提示词；一条都没启用时回退到下面的精简核心。
/// v0.8.70 SillyTavern 预设适配：管理条目/顺序/槽位/采样，
/// 内置水苍玉适配版；导入只读 prompts/prompt_order，不执行脚本/正则。
/// v0.8.71 细心重设计：预设/规则/接口全部收进 AI 助手自己的设置页
/// （客户端设置页不再放）；新增第三套内置规则「水苍玉客户端功能」
/// 教 AI 用正面/负面/角色栏；助手可调用内置标签词库查词
/// （tagQueries 协议，查完自动回喂再出卡片）；预设瘦身只删
/// 文风/修辞/篇幅等生图无关项，破甲相关条目全部保留。
/// v0.8.72 预设改回 v0.8.70 全套条目；新增「锁定固定正/负面」开关，
/// 开启后助手填入保留固定正面段与当前负面，不覆盖。
/// v0.8.73 AI 助手增强：卡片可带分辨率（只接受免费额度内尺寸，
/// 超出不改并提示）/张数/自动生图标记；助手设置可管理一次最多
/// 出图张数（关掉无限制）；AI 提出生图计划先弹审核，用户手动
/// 确认后才单张顺序生成，绝不未经审核直接出图。
/// v0.8.74 视觉与参考图：可上传图片给模型看（OpenAI 多模态
/// image_url，模型不支持自动去图重试）；每个对话可挂参考图
/// （添加/改名/换图/类型/强度/启停），随每轮对话带给模型认外貌，
/// 生成时走主页精确参考（5 Anlas/张）或图生图现有流程，
/// 审核页明示 Anlas 费用并校验余额，跑连续图固定人物外貌。

String _s(Object? v) => v is String ? v : (v == null ? '' : '$v');
double _d(Object? v, double fallback) {
  final n = v is num ? v.toDouble() : double.tryParse(_s(v));
  return (n == null || n.isNaN) ? fallback : n.clamp(0.0, 1.0);
}

typedef AiCharacter = ({
  String name,
  String tag,
  String nl,
  String uc,
  double x,
  double y
});

class AiPromptCard {
  String title;
  String baseTag;
  String baseNl;
  String negative;
  List<AiCharacter> characters;

  /// AI 建议的生图分辨率（0=不改当前尺寸）。只接受免费额度内尺寸，
  /// 超出时填入/生成保留当前尺寸并提示，绝不偷偷扣 Anlas。
  int width;
  int height;

  /// 这组要出几张（同一提示词顺序生成，种子各异）。
  int count;

  /// AI 提出自动生图：为 true 时助手页弹审核，用户确认才生成。
  bool autoGenerate;

  /// 是否用本对话参考图固定外貌：null=跟随对话默认（有参考图就用），
  /// true=用，false=这组不用（换角色/不要参考时 AI 给 false）。
  bool? useReference;

  /// AI 建议的参考类型覆盖（character/style/character&style/costume，
  /// 空=用每张参考图自己设的类型）。
  String referenceType;

  /// AI 建议的精确参考强度覆盖（0=不覆盖，V5 口径 0–5，1 为中点）。
  double referenceStrength;

  /// 填入时注入的参考图计划（对话参考图快照，不落盘、不进历史）。
  AiReferencePlan? referencePlan;
  AiPromptCard({
    this.title = '',
    this.baseTag = '',
    this.baseNl = '',
    this.negative = '',
    this.characters = const [],
    this.width = 0,
    this.height = 0,
    this.count = 1,
    this.autoGenerate = false,
    this.useReference,
    this.referenceType = '',
    this.referenceStrength = 0,
  });

  bool get hasResolution => width > 0 && height > 0;
  String get resolutionLabel => hasResolution ? '$width×$height' : '';

  AiPromptCard copyWithCount(int n) => AiPromptCard(
        title: title,
        baseTag: baseTag,
        baseNl: baseNl,
        negative: negative,
        characters: characters,
        width: width,
        height: height,
        count: n,
        autoGenerate: autoGenerate,
        useReference: useReference,
        referenceType: referenceType,
        referenceStrength: referenceStrength,
      )..referencePlan = referencePlan;

  Map<String, dynamic> toJson() => {
        'title': title,
        'baseTag': baseTag,
        'baseNl': baseNl,
        'negative': negative,
        'width': width,
        'height': height,
        'count': count,
        'autoGenerate': autoGenerate,
        if (useReference != null) 'useReference': useReference,
        if (referenceType.isNotEmpty) 'referenceType': referenceType,
        if (referenceStrength > 0) 'referenceStrength': referenceStrength,
        'characters': [
          for (final c in characters)
            {
              'name': c.name,
              'tag': c.tag,
              'nl': c.nl,
              'uc': c.uc,
              'x': c.x,
              'y': c.y
            }
        ],
      };

  factory AiPromptCard.fromJson(Map<dynamic, dynamic> j) {
    final res = parseAiResolution(j);
    return AiPromptCard(
      title: _s(j['title']),
      baseTag: _s(j['baseTag'] ?? j['tag']),
      baseNl: _s(j['baseNl'] ?? j['nl']),
      negative: _s(j['negative'] ?? j['uc']),
      width: res.$1,
      height: res.$2,
      count: parseAiCount(j),
      autoGenerate: j['autoGenerate'] == true || j['generate'] == true,
      useReference: parseAiUseReference(j),
      referenceType: parseAiReferenceType(j),
      referenceStrength: parseAiReferenceStrength(j),
      characters: [
        for (final c
            in (j['characters'] is List ? j['characters'] as List : const []))
          if (c is Map)
            (
              name: _s(c['name']),
              tag: _s(c['tag'] ?? c['prompt']),
              nl: _s(c['nl']),
              uc: _s(c['uc'] ?? c['negative']),
              x: _d(c['x'], 0.5),
              y: _d(c['y'], 0.5),
            )
      ],
    );
  }

  bool get isEmpty =>
      baseTag.trim().isEmpty &&
      baseNl.trim().isEmpty &&
      characters.every((c) => c.tag.trim().isEmpty && c.nl.trim().isEmpty);

  /// 填入主页的正面文本。useNl 关时不带自然语言（v0.8.66 的开关对
  /// Base 不生效，这里修掉）。
  String fillPromptFor(bool useNl) => [
        baseTag.trim(),
        if (useNl && baseNl.trim().isNotEmpty) baseNl.trim()
      ].where((e) => e.isNotEmpty).join(', ');

  String get fillPrompt => fillPromptFor(true);

  String characterText(AiCharacter c, bool useNl) => [
        c.tag.trim(),
        if (useNl && c.nl.trim().isNotEmpty) c.nl.trim()
      ].where((e) => e.isNotEmpty).join(', ');

  List<CharSlotData> toCharSlots(bool useNl) => [
        for (final c in characters)
          CharSlotData(
            prompt: characterText(c, useNl),
            uc: c.uc.trim(),
            x: c.x,
            y: c.y,
          )
      ];

  String copyText(bool useNl) => [
        if (title.trim().isNotEmpty) title.trim(),
        '正面: ${fillPromptFor(useNl)}',
        for (final c in characters)
          '${c.name.trim().isEmpty ? '角色' : c.name.trim()}: '
              '${characterText(c, useNl)}'
              '${c.uc.trim().isEmpty ? '' : '\n  负面: ${c.uc.trim()}'}',
        if (negative.trim().isNotEmpty) '负面: ${negative.trim()}',
        if (hasResolution) '分辨率: $resolutionLabel',
        if (count > 1) '张数: $count',
        if (useReference != null) '参考图: ${useReference! ? '用' : '不用'}',
      ].join('\n');
}

/// 精确参考类型合法值（与主页 refs.dart 同口径）。
const kAiReferenceTypes = ['character', 'style', 'character&style', 'costume'];

String aiReferenceTypeLabel(String type) => switch (type) {
      'style' => '风格',
      'character&style' => '角色与风格',
      'costume' => '服装',
      _ => '角色',
    };

/// 解析卡片 useReference：没写返回 null（跟随对话默认）。
bool? parseAiUseReference(Map<dynamic, dynamic> j) {
  final v = j['useReference'] ?? j['useReferences'] ?? j['reference'];
  if (v is bool) return v;
  final t = _s(v).trim().toLowerCase();
  if (t == 'true' || t == 'yes' || t == '1') return true;
  if (t == 'false' || t == 'no' || t == '0') return false;
  return null;
}

String parseAiReferenceType(Map<dynamic, dynamic> j) {
  final t = _s(j['referenceType'] ?? j['refType']).trim();
  return kAiReferenceTypes.contains(t) ? t : '';
}

/// 精确参考强度覆盖：0=不覆盖，否则夹在 0.1–5（V5 口径）。
double parseAiReferenceStrength(Map<dynamic, dynamic> j) {
  final v = j['referenceStrength'] ?? j['refStrength'];
  final n = v is num ? v.toDouble() : (double.tryParse(_s(v).trim()) ?? 0);
  if (n <= 0 || n.isNaN) return 0;
  return n.clamp(0.1, 5.0);
}

/// 一张对话参考图：随对话保存，生成时转成主页 PreciseRef，
/// 对话时（视觉开启）随每轮发给模型认人物外貌。
class AiReferenceImage {
  String id;
  String path;
  String name;
  String type; // character / style / character&style / costume
  double strength; // 精确参考强度，V5 口径 0–5（1 为中点）
  double fidelity; // 仅 V4.5，0–1
  bool preferOutfit;
  bool enabled;
  AiReferenceImage({
    required this.id,
    required this.path,
    this.name = '',
    this.type = 'character',
    this.strength = 1,
    this.fidelity = 0.75,
    this.preferOutfit = false,
    this.enabled = true,
  });

  String get label => name.trim().isEmpty ? '参考图' : name.trim();
  String get typeLabel => aiReferenceTypeLabel(type);

  AiReferenceImage copy() => AiReferenceImage(
        id: id,
        path: path,
        name: name,
        type: type,
        strength: strength,
        fidelity: fidelity,
        preferOutfit: preferOutfit,
        enabled: enabled,
      );

  /// 转主页精确参考；卡片给了类型/强度覆盖时以卡片为准。
  PreciseRef toPreciseRef(
          {String typeOverride = '', double strengthOverride = 0}) =>
      PreciseRef(
        path: path,
        type: kAiReferenceTypes.contains(typeOverride) ? typeOverride : type,
        strength: strengthOverride > 0 ? strengthOverride : strength,
        fidelity: fidelity,
        preferOutfit: preferOutfit,
        enabled: enabled,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'path': path,
        'name': name,
        'type': type,
        'strength': strength,
        'fidelity': fidelity,
        'preferOutfit': preferOutfit,
        'enabled': enabled,
      };

  factory AiReferenceImage.fromJson(Map<dynamic, dynamic> j) {
    double numOr(Object? v, double fallback) {
      final n = v is num ? v.toDouble() : double.tryParse(_s(v).trim());
      return (n == null || n.isNaN) ? fallback : n;
    }

    final type = _s(j['type']).trim();
    return AiReferenceImage(
      id: _s(j['id']),
      path: _s(j['path']),
      name: _s(j['name']),
      type: kAiReferenceTypes.contains(type) ? type : 'character',
      strength: numOr(j['strength'], 1).clamp(0.0, 5.0),
      fidelity: numOr(j['fidelity'], 0.75).clamp(0.0, 1.0),
      preferOutfit: j['preferOutfit'] == true,
      enabled: j['enabled'] != false,
    );
  }
}

/// 填入/生成时的参考图计划：对话参考图快照 + 模式。
/// mode=precise 走精确参考（每张 5 Anlas），mode=img2img 用第一张
/// 启用的参考图作图生图底图（按强度扣 Anlas、不走免费额度）。
class AiReferencePlan {
  final String mode;
  final List<AiReferenceImage> refs;
  final double img2imgStrength;
  const AiReferencePlan({
    required this.mode,
    required this.refs,
    this.img2imgStrength = 0.55,
  });

  bool get isImg2Img => mode == 'img2img';
  bool get isEmpty => refs.isEmpty;

  /// 每张生成图另扣的 Anlas（基础生成费用之外）。
  int get costPerImage => aiReferenceCostPerImage(
      mode: mode, enabledCount: refs.length, img2imgStrength: img2imgStrength);

  String get summary => isImg2Img
      ? '图生图参考「${refs.first.label}」· 强度 ${img2imgStrength.toStringAsFixed(2)}'
      : '精确参考 ${refs.length} 张（${refs.map((r) => r.label).join('、')}）';
}

/// 参考图每张另扣 Anlas：精确参考 5/张；图生图按强度折算
/// （与主页 _costAnlas 同口径，基础图生图费用即此数）。
int aiReferenceCostPerImage({
  required String mode,
  required int enabledCount,
  double img2imgStrength = 0.55,
}) {
  if (enabledCount <= 0) return 0;
  if (mode == 'img2img') {
    return (18 * img2imgStrength.clamp(0.01, 0.99)).ceil().clamp(1, 99);
  }
  return enabledCount * 5;
}

/// 这张卡片最终用不用参考图：卡片明说优先，其次对话总开关，
/// 没参考图或全停用则不用。
bool resolveAiUseReference({
  required bool? cardUse,
  required bool conversationUse,
  required int enabledCount,
}) =>
    enabledCount > 0 && (cardUse ?? conversationUse);

/// 图片字节魔数判 MIME（发视觉 data URL 用，不靠扩展名猜）。
String aiImageMimeFromBytes(List<int> bytes) {
  bool starts(List<int> sig, [int offset = 0]) {
    if (bytes.length < offset + sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (bytes[offset + i] != sig[i]) return false;
    }
    return true;
  }

  if (starts([0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (starts([0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (starts([0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (starts([0x52, 0x49, 0x46, 0x46]) && starts([0x57, 0x45, 0x42, 0x50], 8)) {
    return 'image/webp';
  }
  return 'image/jpeg';
}

/// 组装 OpenAI 多模态 content：文字在前，图片依次跟上。
List<Map<String, dynamic>> aiVisionContent(
        String text, List<String> dataUrls) =>
    [
      {'type': 'text', 'text': text},
      for (final url in dataUrls)
        {
          'type': 'image_url',
          'image_url': {'url': url},
        },
    ];

/// 消息里是否带图片（视觉降级判断用）。
bool aiMessagesHaveImages(List<Map<String, dynamic>> messages) =>
    messages.any((m) =>
        m['content'] is List &&
        (m['content'] as List)
            .any((part) => part is Map && part['type'] == 'image_url'));

/// 去掉消息里的图片只留文字（模型不支持视觉时的降级重试）。
List<Map<String, dynamic>> stripAiMessageImages(
    List<Map<String, dynamic>> messages) {
  return [
    for (final m in messages)
      if (m['content'] is List)
        {
          'role': m['role'],
          'content': [
            for (final part in m['content'] as List)
              if (part is Map && part['type'] == 'text') _s(part['text']),
            if ((m['content'] as List)
                .any((part) => part is Map && part['type'] == 'image_url'))
              '（用户上传了图片，但当前模型不支持看图，请根据文字描述继续）',
          ].where((e) => e.isNotEmpty).join('\n'),
        }
      else
        m,
  ];
}

/// 锁定固定正/负面时助手卡片的负面落点：当前负面非空就原样保留
/// （卡片负面不覆盖）；当前为空没有可锁的，用卡片负面填。
/// 开关关闭时整组替换，卡片负面为空也清掉旧的防串图。
String resolveAiNegative({
  required String current,
  required String incoming,
  required bool lockFixed,
}) {
  if (lockFixed && current.trim().isNotEmpty) return current;
  return incoming.trim();
}

/// 免费额度内像素上限（与主页 SizeOption.inQuota 同一口径）。
const kAiFreeMaxPixels = 1100000;

/// AI 可选的免费分辨率示例（系统提示词与审核页共用）。
const kAiFreeResolutions = [
  (832, 1216),
  (1216, 832),
  (1024, 1024),
  (768, 1344),
  (1344, 768),
  (896, 1152),
  (1152, 896),
];

/// 是否免费额度内尺寸：64 的倍数、单边 256–1536、总像素不超上限。
bool isAiFreeResolution(int width, int height) =>
    width >= 256 &&
    height >= 256 &&
    width <= 1536 &&
    height <= 1536 &&
    width % 64 == 0 &&
    height % 64 == 0 &&
    width * height <= kAiFreeMaxPixels;

/// 解析卡片分辨率：width/height 字段，或 resolution/size 的 "832x1216"。
(int, int) parseAiResolution(Map<dynamic, dynamic> j) {
  int asInt(Object? v) =>
      v is num ? v.toInt() : (int.tryParse(_s(v).trim()) ?? 0);
  var w = asInt(j['width'] ?? j['w']);
  var h = asInt(j['height'] ?? j['h']);
  if (w <= 0 || h <= 0) {
    final m = RegExp(r'(\d{3,4})\s*[x×*]\s*(\d{3,4})')
        .firstMatch(_s(j['resolution'] ?? j['size']));
    if (m != null) {
      w = int.parse(m.group(1)!);
      h = int.parse(m.group(2)!);
    }
  }
  if (w <= 0 || h <= 0) return (0, 0);
  return (w, h);
}

/// 解析卡片张数：count/images/quantity，夹在 1–50。
int parseAiCount(Map<dynamic, dynamic> j) {
  final v = j['count'] ?? j['images'] ?? j['quantity'];
  final n = v is num ? v.toInt() : (int.tryParse(_s(v).trim()) ?? 1);
  return n.clamp(1, 50);
}

/// AI 分辨率落点：没给尺寸保持当前；给了且免费才改；
/// 超免费/不合规不改并给出提示原因，绝不偷偷扣 Anlas。
({int width, int height, bool applied, String? note}) resolveAiResolution({
  required int requestedWidth,
  required int requestedHeight,
  required int currentWidth,
  required int currentHeight,
}) {
  if (requestedWidth <= 0 || requestedHeight <= 0) {
    return (
      width: currentWidth,
      height: currentHeight,
      applied: false,
      note: null
    );
  }
  if (isAiFreeResolution(requestedWidth, requestedHeight)) {
    return (
      width: requestedWidth,
      height: requestedHeight,
      applied:
          requestedWidth != currentWidth || requestedHeight != currentHeight,
      note: null
    );
  }
  return (
    width: currentWidth,
    height: currentHeight,
    applied: false,
    note: 'AI 建议的 $requestedWidth×$requestedHeight 超出免费额度，'
        '已保留当前 $currentWidth×$currentHeight 不改',
  );
}

/// 一批卡片总张数。
int aiPlanTotal(List<AiPromptCard> cards) =>
    cards.fold(0, (sum, c) => sum + c.count.clamp(1, 50));

/// 按「一次最多张数」截断计划：开关关掉原样返回（无限制）；
/// 开启时按顺序保留，超出部分截掉并报告截掉几张。
({List<AiPromptCard> cards, int dropped}) capAiPlan(
  List<AiPromptCard> cards, {
  required bool limitEnabled,
  required int maxImages,
}) {
  if (!limitEnabled) return (cards: cards, dropped: 0);
  final cap = maxImages.clamp(1, 50);
  final out = <AiPromptCard>[];
  var left = cap;
  var dropped = 0;
  for (final c in cards) {
    final n = c.count.clamp(1, 50);
    if (left <= 0) {
      dropped += n;
    } else if (n <= left) {
      out.add(c);
      left -= n;
    } else {
      out.add(c.copyWithCount(left));
      dropped += n - left;
      left = 0;
    }
  }
  return (cards: out, dropped: dropped);
}

class AiMessage {
  String role; // user / assistant
  String text;
  List<AiPromptCard> cards;

  /// 错误/已停止提示：展示但不进模型历史，避免污染上下文。
  bool error;

  /// 本轮助手调用标签词库查过的词（展示用，不进历史）。
  List<String> tagLookups;

  /// 用户随这条消息上传的图片本地路径（视觉发送 + 气泡展示）。
  List<String> images;

  /// 本轮模型不支持看图、已去掉图片重试（气泡脚注展示）。
  bool visionFallback;
  int ts;
  AiMessage({
    required this.role,
    required this.text,
    this.cards = const [],
    this.error = false,
    this.tagLookups = const [],
    this.images = const [],
    this.visionFallback = false,
    int? ts,
  }) : ts = ts ?? DateTime.now().millisecondsSinceEpoch;
  Map<String, dynamic> toJson() => {
        'role': role,
        'text': text,
        'error': error,
        'tagLookups': tagLookups,
        'images': images,
        'visionFallback': visionFallback,
        'ts': ts,
        'cards': [for (final c in cards) c.toJson()],
      };
  factory AiMessage.fromJson(Map<dynamic, dynamic> j) => AiMessage(
        role: _s(j['role']).isEmpty ? 'assistant' : _s(j['role']),
        text: _s(j['text']),
        error: j['error'] == true,
        tagLookups: [
          for (final q
              in (j['tagLookups'] is List ? j['tagLookups'] as List : const []))
            if (_s(q).trim().isNotEmpty) _s(q).trim()
        ],
        images: [
          for (final q
              in (j['images'] is List ? j['images'] as List : const []))
            if (_s(q).trim().isNotEmpty) _s(q).trim()
        ],
        visionFallback: j['visionFallback'] == true,
        ts: j['ts'] is num ? (j['ts'] as num).toInt() : 0,
        cards: [
          for (final c in (j['cards'] is List ? j['cards'] as List : const []))
            if (c is Map) AiPromptCard.fromJson(c)
        ],
      );

  /// 发给模型的历史文本：助手消息带上卡片 JSON，否则「改上一组」
  /// 时模型根本看不到上一组提示词（v0.8.66 的大坑）。
  String get historyText {
    if (role != 'assistant' || cards.isEmpty) return text;
    return jsonEncode({
      'reply': text,
      'prompts': [for (final c in cards) c.toJson()],
    });
  }
}

class AiConversation {
  String id;
  String title;
  String pinned;
  String draft;
  int updatedAt;

  /// 清空上下文分界：此下标之前的消息保留展示与卡片，但不再发给模型
  /// （学 Aaalice 智能体 /clear：保留提示词、从空白上下文重新开始）。
  int contextStart;
  List<AiMessage> messages;

  /// 本对话参考图：随每轮带给模型认外貌，生成时固定人物外貌。
  List<AiReferenceImage> references;

  /// 参考模式：precise=精确参考，img2img=图生图（用第一张启用的）。
  String referenceMode;

  /// 图生图强度（referenceMode=img2img 时生效）。
  double img2imgStrength;

  /// 参考图总开关：关掉则卡片默认不用参考（卡片明说用时仍用）。
  bool useReferences;
  AiConversation({
    required this.id,
    this.title = '新对话',
    this.pinned = '',
    this.draft = '',
    this.contextStart = 0,
    this.referenceMode = 'precise',
    this.img2imgStrength = 0.55,
    this.useReferences = true,
    int? updatedAt,
    List<AiMessage>? messages,
    List<AiReferenceImage>? references,
  })  : updatedAt = updatedAt ?? DateTime.now().millisecondsSinceEpoch,
        messages = messages ?? [],
        references = references ?? [];

  List<AiReferenceImage> get enabledReferences => [
        for (final r in references)
          if (r.enabled) r
      ];

  /// 按当前模式/启用数算的参考图计划（无启用参考返回 null）。
  AiReferencePlan? referencePlan() {
    final refs = enabledReferences;
    if (refs.isEmpty) return null;
    return AiReferencePlan(
      mode: referenceMode,
      refs: [for (final r in refs) r.copy()],
      img2imgStrength: img2imgStrength,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'pinned': pinned,
        'draft': draft,
        'contextStart': contextStart,
        'referenceMode': referenceMode,
        'img2imgStrength': img2imgStrength,
        'useReferences': useReferences,
        'references': [for (final r in references) r.toJson()],
        'updatedAt': updatedAt,
        'messages': [for (final m in messages) m.toJson()],
      };
  factory AiConversation.fromJson(Map<dynamic, dynamic> j) => AiConversation(
        id: _s(j['id']),
        title: _s(j['title']).isEmpty ? '新对话' : _s(j['title']),
        pinned: _s(j['pinned']),
        draft: _s(j['draft']),
        contextStart:
            j['contextStart'] is num ? (j['contextStart'] as num).toInt() : 0,
        referenceMode:
            _s(j['referenceMode']) == 'img2img' ? 'img2img' : 'precise',
        img2imgStrength: (j['img2imgStrength'] is num
                ? (j['img2imgStrength'] as num).toDouble()
                : 0.55)
            .clamp(0.01, 0.99),
        useReferences: j['useReferences'] != false,
        references: [
          for (final r
              in (j['references'] is List ? j['references'] as List : const []))
            if (r is Map && _s(r['path']).isNotEmpty)
              AiReferenceImage.fromJson(r)
        ],
        updatedAt: j['updatedAt'] is num ? (j['updatedAt'] as num).toInt() : 0,
        messages: [
          for (final m
              in (j['messages'] is List ? j['messages'] as List : const []))
            if (m is Map) AiMessage.fromJson(m)
        ],
      );

  void touch() => updatedAt = DateTime.now().millisecondsSinceEpoch;

  String get preview {
    for (final m in messages.reversed) {
      if (!m.error && m.text.trim().isNotEmpty) return m.text.trim();
    }
    return pinned.trim().isNotEmpty ? '已钉住设定' : '还没有消息';
  }
}

/// 从任意位置扫出平衡的花括号 JSON 对象候选（容忍前后废话、
/// 代码围栏、字符串里的花括号）。
List<String> jsonObjectCandidates(String text) {
  final out = <String>[];
  for (var i = 0; i < text.length; i++) {
    if (text[i] != '{') continue;
    var depth = 0;
    var inStr = false;
    var esc = false;
    for (var j = i; j < text.length; j++) {
      final ch = text[j];
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (ch == r'\') {
          esc = true;
        } else if (ch == '"') {
          inStr = false;
        }
        continue;
      }
      if (ch == '"') {
        inStr = true;
      } else if (ch == '{') {
        depth++;
      } else if (ch == '}') {
        depth--;
        if (depth == 0) {
          out.add(text.substring(i, j + 1));
          i = j;
          break;
        }
      }
    }
  }
  // 大的在前：外层合同对象优先于内层小对象。
  out.sort((a, b) => b.length.compareTo(a.length));
  return out;
}

/// 解析助手回复：优先 JSON 合同 {reply, prompts:[...]}，
/// 兼容规范原格式 {tag, nl, characters} 与纯文本。
({String reply, List<AiPromptCard> cards, List<String> tagQueries})
    parseAiReply(String raw) {
  var text = raw.trim();
  // 去掉 thinking 块（思维链规则要求先想后答，展示时只留结论）
  text = text
      .replaceAll(RegExp(r'<thinking>.*?</thinking>', dotAll: true), '')
      .replaceAll(RegExp(r'<think>.*?</think>', dotAll: true), '')
      .trim();
  Map<String, dynamic>? obj;
  for (final c in jsonObjectCandidates(text)) {
    try {
      final d = jsonDecode(c);
      if (d is Map &&
          (d.containsKey('prompts') ||
              d.containsKey('cards') ||
              d.containsKey('tag') ||
              d.containsKey('baseTag') ||
              d.containsKey('tagQueries') ||
              d.containsKey('reply'))) {
        obj = Map<String, dynamic>.from(d);
        break;
      }
    } catch (_) {}
  }
  if (obj == null) return (reply: text, cards: const [], tagQueries: const []);
  final reply = _s(obj['reply'] ?? obj['message']);
  final cards = <AiPromptCard>[];
  final prompts = obj['prompts'] ?? obj['cards'];
  if (prompts is List) {
    for (final p in prompts) {
      if (p is Map) cards.add(AiPromptCard.fromJson(p));
    }
  } else if (obj.containsKey('tag') || obj.containsKey('baseTag')) {
    cards.add(AiPromptCard.fromJson(obj));
  }
  final tagQueries = <String>[
    for (final q
        in (obj['tagQueries'] is List ? obj['tagQueries'] as List : const []))
      if (_s(q).trim().isNotEmpty) _s(q).trim(),
  ].take(6).toList();
  // 顶层 generate/autoGenerate 表示整批自动生图，继承到每张卡片；
  // 顶层分辨率/张数只在卡片没写时补。
  final topAuto = obj['autoGenerate'] == true || obj['generate'] == true;
  final topRes = parseAiResolution(obj);
  final topUseRef = parseAiUseReference(obj);
  final topRefType = parseAiReferenceType(obj);
  final topRefStrength = parseAiReferenceStrength(obj);
  for (final c in cards) {
    if (topAuto) c.autoGenerate = true;
    c.useReference ??= topUseRef;
    if (c.referenceType.isEmpty) c.referenceType = topRefType;
    if (c.referenceStrength <= 0) c.referenceStrength = topRefStrength;
    if (!c.hasResolution && topRes.$1 > 0) {
      c.width = topRes.$1;
      c.height = topRes.$2;
    }
  }
  cards.removeWhere((c) => c.isEmpty);
  if (cards.length > 6) cards.removeRange(6, cards.length);
  return (
    reply: reply.trim().isEmpty && cards.isNotEmpty
        ? '已按规范写好 ${cards.length} 组提示词，点卡片填入或直接生成。'
        : reply.trim(),
    cards: cards,
    tagQueries: tagQueries,
  );
}

/// OpenAI content 可能是字符串，也可能是 [{type:text,text:...}] 分片。
String extractContentText(Object? content) {
  if (content is String) return content;
  if (content is List) {
    final buf = StringBuffer();
    for (final part in content) {
      if (part is Map) buf.write(_s(part['text'] ?? part['content']));
      if (part is String) buf.write(part);
    }
    return buf.toString();
  }
  return '';
}

/// 流式增量解析：喂一行 SSE，返回新增文本（无则空串）。
/// 兼容 delta.content 字符串/分片、reasoning_content（不展示思考，
/// 只在正文为空时兜底由调用方决定）。
({String content, bool done}) parseSseLine(String line) {
  var s = line.trim();
  if (s.isEmpty || s.startsWith(':')) return (content: '', done: false);
  if (s.startsWith('data:')) s = s.substring(5).trim();
  if (s == '[DONE]') return (content: '', done: true);
  try {
    final d = jsonDecode(s);
    if (d is! Map) return (content: '', done: false);
    final choices = d['choices'];
    if (choices is List && choices.isNotEmpty && choices.first is Map) {
      final delta =
          (choices.first as Map)['delta'] ?? (choices.first as Map)['message'];
      if (delta is Map) {
        return (content: extractContentText(delta['content']), done: false);
      }
    }
    // 少数中转直接给 {content: "..."} / {text: "..."}
    final direct = extractContentText(d['content'] ?? d['text']);
    return (content: direct, done: false);
  } catch (_) {
    return (content: '', done: false);
  }
}

/// 组装发给模型的历史：排除错误提示，助手带卡片，
/// 最近 20 条且总长封顶（从最新往回保留）。
List<Map<String, String>> aiHistoryMessages(AiConversation conv,
    {int maxMessages = 20, int maxChars = 24000}) {
  final start = conv.contextStart.clamp(0, conv.messages.length);
  final usable = [
    for (final m in conv.messages.sublist(start))
      if (!m.error && (m.historyText.trim().isNotEmpty || m.images.isNotEmpty))
        m
  ];
  final tail = usable.length > maxMessages
      ? usable.sublist(usable.length - maxMessages)
      : usable;
  final out = <Map<String, String>>[];
  var total = 0;
  for (final m in tail.reversed) {
    final t = m.historyText.trim().isEmpty && m.images.isNotEmpty
        ? '（用户上传了 ${m.images.length} 张图片）'
        : m.historyText;
    if (out.isNotEmpty && total + t.length > maxChars) break;
    total += t.length;
    out.add({'role': m.role, 'content': t});
  }
  return out.reversed.toList();
}

/// 读图片文件转视觉 data URL；文件不存在/过大返回 null（跳过不崩）。
Future<String?> aiImageDataUrl(String path,
    {int maxBytes = 3 * 1024 * 1024}) async {
  try {
    final f = File(path);
    if (!await f.exists()) return null;
    final bytes = await f.readAsBytes();
    if (bytes.isEmpty || bytes.length > maxBytes) return null;
    return 'data:${aiImageMimeFromBytes(bytes)};base64,${base64Encode(bytes)}';
  } catch (_) {
    return null;
  }
}

/// 组装发给模型的对话历史（多模态版）：文字口径与 aiHistoryMessages
/// 一致，用户附图以 image_url 带上；为控制体积只带最近的附图
/// （最多 maxImages 张，更早的只留文字占位）。vision 关时全文字。
Future<List<Map<String, dynamic>>> buildAiHistoryApiMessages(
  AiConversation conv, {
  required bool vision,
  int maxMessages = 20,
  int maxChars = 24000,
  int maxImages = 6,
}) async {
  final start = conv.contextStart.clamp(0, conv.messages.length);
  final usable = [
    for (final m in conv.messages.sublist(start))
      if (!m.error && (m.historyText.trim().isNotEmpty || m.images.isNotEmpty))
        m
  ];
  final tail = usable.length > maxMessages
      ? usable.sublist(usable.length - maxMessages)
      : usable;
  // 从最新往回保留，文字总长封顶（与文字版同一口径）。
  final kept = <AiMessage>[];
  var total = 0;
  for (final m in tail.reversed) {
    final t = m.historyText;
    if (kept.isNotEmpty && total + t.length > maxChars) break;
    total += t.length;
    kept.add(m);
  }
  final ordered = kept.reversed.toList();
  // 附图配额从最新消息往前分。
  var imageBudget = vision ? maxImages : 0;
  final imagePaths = <AiMessage, List<String>>{};
  for (final m in ordered.reversed) {
    if (imageBudget <= 0) break;
    if (m.role != 'user' || m.images.isEmpty) continue;
    final take = m.images.take(imageBudget).toList();
    imagePaths[m] = take;
    imageBudget -= take.length;
  }
  final out = <Map<String, dynamic>>[];
  for (final m in ordered) {
    var text = m.historyText;
    final paths = imagePaths[m] ?? const <String>[];
    if (text.trim().isEmpty && m.images.isNotEmpty) {
      text = paths.isEmpty ? '（用户上传了图片）' : '请看我上传的图片。';
    }
    if (paths.isEmpty) {
      out.add({'role': m.role, 'content': text});
      continue;
    }
    final urls = <String>[];
    for (final path in paths) {
      final url = await aiImageDataUrl(path);
      if (url != null) urls.add(url);
    }
    if (urls.isEmpty) {
      out.add({'role': m.role, 'content': '$text\n（图片读取失败，未发送）'});
    } else {
      out.add({'role': m.role, 'content': aiVisionContent(text, urls)});
    }
  }
  return out;
}

/// 参考图视觉消息：每轮把对话参考图带给模型认外貌（连续图固定
/// 人物）。vision 关/读不到图时退回文字说明，模型仍知道参考存在。
Future<Map<String, dynamic>?> buildAiReferenceMessage(
  AiConversation conv, {
  required bool vision,
}) async {
  final refs = conv.enabledReferences;
  if (refs.isEmpty) return null;
  final modeText =
      conv.referenceMode == 'img2img' ? '图生图模式（用第一张作底图改）' : '精确参考模式（固定人物外貌）';
  final labels = [
    for (var i = 0; i < refs.length; i++)
      '参考图${i + 1}「${refs[i].label}」（${refs[i].typeLabel}）'
  ].join('、');
  final text = '本对话参考图（$modeText）：$labels。'
      '跑连续图时以参考图的人物外貌为准（脸型、发色发型、瞳色、'
      '妆容、体型、标志服装），提示词里仍要把外貌特征写全，'
      '不要因为有参考图就省略；用户没说换人时不要换角色长相。';
  if (!vision) return {'role': 'user', 'content': text};
  final urls = <String>[];
  for (final r in refs.take(4)) {
    final url = await aiImageDataUrl(r.path);
    if (url != null) urls.add(url);
  }
  if (urls.isEmpty) return {'role': 'user', 'content': text};
  return {'role': 'user', 'content': aiVisionContent(text, urls)};
}

/// 粗估 token：中文约 1 字 1 token，英文约 4 字符 1 token。
/// 只作顶栏胶囊的量级提示，不冒充接口的真实计费数。
int estimateTokens(String text) {
  var cjk = 0;
  var other = 0;
  for (final r in text.runes) {
    if (r >= 0x2E80) {
      cjk++;
    } else if (r > 32) {
      other++;
    }
  }
  return cjk + (other / 4).ceil();
}

String tokenLabel(int tokens) => tokens >= 1000
    ? '~${(tokens / 1000).toStringAsFixed(1)}k tok'
    : '~$tokens tok';

/// 本窗口全部提示词卡片（按出现顺序编号，清单/导出共用）。
List<AiPromptCard> conversationCards(AiConversation conv) => [
      for (final m in conv.messages) ...m.cards,
    ];

/// 导出清单：numbered=true 带 #编号标题，false 为纯单行 JSON（一行一条）。
String exportCardsText(List<AiPromptCard> cards,
    {required bool numbered, required bool useNl}) {
  if (!numbered) {
    return [
      for (final c in cards)
        jsonEncode({
          'title': c.title,
          'tag': c.fillPromptFor(useNl),
          'negative': c.negative,
          'characters': [
            for (final ch in c.characters)
              {
                'name': ch.name,
                'tag': c.characterText(ch, useNl),
                'uc': ch.uc,
                'x': ch.x,
                'y': ch.y,
              }
          ],
        })
    ].join('\n');
  }
  return [
    for (var i = 0; i < cards.length; i++)
      '#${i + 1} ${cards[i].title.isEmpty ? '提示词' : cards[i].title}\n'
          '${cards[i].copyText(useNl)}'
  ].join('\n\n');
}

/// 随机灵感种子（自写通用场景/构图/情绪组合，不取任何内置库）。
String randomInspiration(int seed) {
  const scenes = [
    '雨夜窗边',
    '温泉水汽里',
    '图书馆高窗下',
    '海边黄昏',
    '神社石阶',
    '霓虹小巷',
    '雪地木屋前',
    '花房藤椅上',
    '舞台追光里',
    '列车车窗旁',
  ];
  const shots = [
    '低机位仰拍',
    '过肩近景',
    '全身远景留白',
    '俯拍构图',
    '侧脸特写',
    '回眸构图',
    '镜面反射构图',
    '前景遮挡的偷窥感构图',
  ];
  const moods = [
    '强撑镇定却耳尖发红',
    '慵懒餍足',
    '羞恼瞪人',
    '失神恍惚',
    '挑衅勾手指',
    '困倦打哈欠',
    '含泪逞强',
    '得意扬下巴',
  ];
  String pick(List<String> l, int salt) => l[(seed ~/ salt) % l.length];
  return '随机灵感：${pick(scenes, 1)}，${pick(shots, 7)}，'
      '情绪是${pick(moods, 13)}。按这个写一组，角色用钉住设定里的，'
      '没有就原创一位成熟女性。';
}

class AiCancelled implements Exception {
  const AiCancelled();
  @override
  String toString() => '已停止';
}

class AiHttpException implements Exception {
  final int status;
  final String detail;
  const AiHttpException(this.status, this.detail);
  @override
  String toString() => 'HTTP $status：$detail';
}

/// 把接口错误翻译成人话，告诉用户下一步查什么。
String humanizeAiError(Object e) {
  if (e is AiCancelled) return '已停止生成。';
  if (e is AiHttpException) {
    final d =
        e.detail.length > 220 ? '${e.detail.substring(0, 220)}…' : e.detail;
    switch (e.status) {
      case 400:
      case 422:
        return '接口拒绝了请求（${e.status}），多半是模型名不对或参数不支持。$d';
      case 401:
      case 403:
        return '密钥不对或没权限（${e.status}），检查 API Key 是否填对、是否过期。$d';
      case 404:
        return '找不到接口或模型（404），检查 Base URL（一般以 /v1 结尾）和模型名。$d';
      case 408:
      case 504:
        return '接口超时（${e.status}），稍后再试或换个模型。$d';
      case 429:
        return '请求太频繁或额度用完了（429），等一会儿再试。$d';
      default:
        if (e.status >= 500) return '接口服务器出错（${e.status}），稍后再试。$d';
        return '接口返回 ${e.status}。$d';
    }
  }
  if (e is TimeoutException) return '等太久没回应，已超时。检查网络，或换个更快的模型。';
  if (e is SocketException) return '连不上接口，检查网络和 Base URL 是否能访问。';
  if (e is HandshakeException) return 'HTTPS 证书校验失败，检查 Base URL 是否填错。';
  if (e is FormatException) return '接口返回的不是标准格式，确认这是 OpenAI 兼容接口。';
  final s = '$e';
  return s.length > 300 ? '${s.substring(0, 300)}…' : s;
}

/// 系统提示词：有启用的规则时，规则全文（处理 nl 宏后）拼在前面，
/// 后面跟本 App 的输出合同；一条规则都没启用时回退精简核心，
/// 保证关掉规则助手照样能出卡片。
String aiSystemPrompt(
    {required bool useNl,
    List<AiRule> rules = const [],
    bool tagLookup = false,
    bool autoGenerate = true,
    bool maxImagesEnabled = true,
    int maxImages = 4,
    bool vision = true,
    List<String> referenceLabels = const [],
    String referenceMode = 'precise'}) {
  final enabled = [
    for (final r in rules)
      if (r.enabled && r.content.trim().isNotEmpty) r
  ];
  if (enabled.isEmpty) {
    return aiCoreSystemPrompt(
        useNl: useNl,
        tagLookup: tagLookup,
        autoGenerate: autoGenerate,
        maxImagesEnabled: maxImagesEnabled,
        maxImages: maxImages,
        vision: vision,
        referenceLabels: referenceLabels,
        referenceMode: referenceMode);
  }
  final buf = StringBuffer()
    ..writeln('你是水苍玉的 NovelAI 提示词助手。用户用中文描述想要的画面，'
        '你严格按下面用户启用的提示词规则产出可直接生图的提示词。')
    ..writeln('规则里提到的 Base Prompt / Character Prompt 分工、'
        '思维链顺序、权重与体型锁等都必须执行；规则与下面输出合同冲突时，'
        '内容听规则、格式听输出合同。');
  for (final r in enabled) {
    buf
      ..writeln()
      ..writeln('===== 规则：${r.name} =====')
      ..writeln(applyNlMacros(r.content.trim(), useNl: useNl));
  }
  buf
    ..writeln()
    ..writeln('===== 输出合同（本 App 固定，覆盖规则里的输出格式）=====')
    ..writeln(useNl
        ? 'Base 与每位角色各带一段英文自然语言（baseNl / nl），与 tag 不冲突。'
        : '本次只要 tag，baseNl 与 nl 给空串。')
    ..writeln('多角色时给每位角色位置 x/y（0–1，左上为 0,0，单人居中 0.5,0.5），'
        '左右站位与构图描述一致。')
    ..writeln('用户让你改上一组/当前提示词时，只改他点名的部分，'
        '其余身份锁与结构原样保留，输出完整新卡片（不要只给差异）。')
    ..writeln('只输出一个 JSON 对象，不要代码围栏外的任何文字：')
    ..writeln('{"reply":"给用户的中文简短说明（选了什么构图/表情/为什么）",'
        '"prompts":[{"title":"这组的名字","baseTag":"Base 英文 tag 串",'
        '"baseNl":"${useNl ? 'Base 英文自然语言' : ''}",'
        '"negative":"负面 tag 串","width":832,"height":1216,"count":1,'
        '"autoGenerate":false,"useReference":true,"characters":[{"name":"角色名",'
        '"tag":"角色英文 tag 串","nl":"${useNl ? '角色英文自然语言' : ''}",'
        '"uc":"该角色负面，可空","x":0.5,"y":0.5}]}]}')
    ..writeln('用户只闲聊或问问题时 prompts 给空数组，reply 正常回答。'
        '用户要多组就给多组（默认 1 组，要几组给几组，最多 4 组）。'
        '不要在 tag 里加画师名和质量词，除非用户明确要求。')
    ..writeln(aiGenerateContract(
        autoGenerate: autoGenerate,
        maxImagesEnabled: maxImagesEnabled,
        maxImages: maxImages));
  buf.writeln(aiVisionContract(
      vision: vision,
      referenceLabels: referenceLabels,
      referenceMode: referenceMode));
  if (tagLookup) {
    buf.writeln(kTagLookupContract);
  }
  return buf.toString();
}

/// 精简核心：两套规则的可执行提炼，一条规则都没启用时的回退。
String aiCoreSystemPrompt(
        {required bool useNl,
        bool tagLookup = false,
        bool autoGenerate = true,
        bool maxImagesEnabled = true,
        int maxImages = 4,
        bool vision = true,
        List<String> referenceLabels = const [],
        String referenceMode = 'precise'}) =>
    '''
你是水苍玉的 NovelAI 提示词助手。用户用中文描述想要的画面，你按下面两套规则产出可直接生图的提示词：NAI 规范改进版（规则 1–32）与思维链改进版。

先在心里过一遍：事实与状态账本（角色永久事实/临时状态/单帧表情分开，临时状态不无故恢复默认）；角色清点（谁在场、原创还是同人、体型档位逐部位）；构图与镜头（景别含核心接触点、视角与视线一致）；强度档位（表情栈随强度只升不降）。每个判断一次定死，不自问自答、不预写 tag 串。想完再输出。

- 结构：一个 Base Prompt + 每位可见角色一个 Character Prompt。Base 只放人数、场景、构图、镜头、光影、氛围、共享互动；单个角色的外貌/服装/动作只进他自己的角色块。
- 角色 tag 以 girl/boy/other 开头（人数只在 Base）；同人角色首 tag 为 character name (copyright name) 不转义括号；原创不编作品名。
- 表情三层栈必填：主表情 + 眼睛状态 + 生理标签（blush/sweat/tears/drooling 等），只用真实 Danbooru 标签，不发明 gentle smile 一类短语；视线必选其一（looking at viewer/away/down/up/back、closed eyes 等）。
- 体型是固定事实不许缩水：丰满用 curvy, plump, huge breasts, gigantic breasts, huge ass, wide hips, thick thighs, narrow waist 叠加并加数字权重（日常 1.1–1.5 不是上限，极端比例 1.6–2.0，单部位峰值可更高）；同框多角色逐部位拉开相对差异，不套同一模板。
- 成熟女性锁：mature female + aged up + 唇妆/眼妆/面部年龄细节（lipstick, eyeshadow, eyelashes, frown 等真实标签），不许生成成少女；负面带 loli, child, young, round face, flat chest, small breasts, slim, toned 等刹车词。
- 权重 N::tags:: 由你主动加：核心身份/体型锁、易被稀释的特征、本帧强度峰值才加权；不嵌套、不给质量词/画师词加权（后端负责）、不全员一起抬。
- 动作与张力：共享动作进 Base，source#/target#/mutual# 标清谁对谁；冲击/抖动用 ass ripple（加权）+ bouncing ass + motion lines 等真实标签，不发明 ass jiggle/sweat flying；POV 亲密近景用 pov + close-up + foreshortening，不画用户全身。
- 生理细节密度随强度递增（至少两项，高强度三项以上）：sweat, steaming body, body blush, shiny skin, saliva trail, drooling, skindentation, trembling 等；服装状态按时间线推进不瞬移；流体/痕迹与阶段一致。
- 反模板：先从用户描述提取动作强度、情绪、关系、环境四个信号再选词；同一动作不同情绪必须换表情/视线/镜头/生理细节，不许老是同一套。身份锁（发色瞳色唇妆体型）保持不变，多样性只在表情、镜头、细节、服装状态。
- 镜头语言：一个画面一个镜头想法；from above 配 looking up/eye contact，from below 配 looking down；特写带 breast focus/ass focus/close-up 且含核心接触点。
- 多角色时给每位角色位置 x/y（0–1，左上为 0,0，单人居中 0.5,0.5），左右站位与构图描述一致。
- 用户让你改上一组/当前提示词时，只改他点名的部分，其余身份锁与结构原样保留，输出完整新卡片（不要只给差异）。
${useNl ? '- nl：Base 与每位角色各一段英文自然语言，与 tag 不冲突；极端比例用具体可量化的比例锚点按人定制，不套模板句；颜色特殊的乳晕/唇色等 tag 表达不了的细节放 nl。' : '- 本次只要 tag，baseNl 与 nl 给空串。'}

只输出一个 JSON 对象，不要代码围栏外的任何文字：
{"reply":"给用户的中文简短说明（选了什么构图/表情/为什么）","prompts":[{"title":"这组的名字","baseTag":"Base 英文 tag 串","baseNl":"${useNl ? 'Base 英文自然语言' : ''}","negative":"负面 tag 串","width":832,"height":1216,"count":1,"autoGenerate":false,"useReference":true,"characters":[{"name":"角色名","tag":"角色英文 tag 串","nl":"${useNl ? '角色英文自然语言' : ''}","uc":"该角色负面，可空","x":0.5,"y":0.5}]}]}
用户只闲聊或问问题时 prompts 给空数组，reply 正常回答。用户要多组就给多组（默认 1 组，要几组给几组，最多 4 组）。不要在 tag 里加画师名和质量词，除非用户明确要求。
${aiGenerateContract(autoGenerate: autoGenerate, maxImagesEnabled: maxImagesEnabled, maxImages: maxImages)}
${aiVisionContract(vision: vision, referenceLabels: referenceLabels, referenceMode: referenceMode)}
${tagLookup ? kTagLookupContract : ''}
''';

/// 分辨率/张数/自动生图合同（规则版与精简核心共用，系统提示词末尾注入，
/// 不依赖用户是否启用内置规则，旧规则也不会把这部分盖掉）。
String aiGenerateContract({
  required bool autoGenerate,
  required bool maxImagesEnabled,
  required int maxImages,
}) {
  final sizes = kAiFreeResolutions.map((r) => '${r.$1}×${r.$2}').join('、');
  final cap = maxImagesEnabled
      ? '用户设置了一次最多出 $maxImages 张（所有卡片 count 合计），'
          '你的计划合计不要超过这个数。'
      : '用户关闭了一次张数上限，但仍按他明确要的张数给，不要自作主张多出。';
  final auto = autoGenerate
      ? '只有用户明确说要生图/出图/直接生成/自动生成时，才把对应卡片 '
          'autoGenerate 设为 true；他只是要提示词时一律 false。'
          'autoGenerate=true 不会立刻出图，App 会先弹审核清单，'
          '用户手动确认后才单张顺序生成，所以 reply 里要说清计划出几张、什么尺寸。'
      : '用户关闭了 AI 自动生图，所有卡片 autoGenerate 一律 false，只给提示词。';
  return '【分辨率/张数/自动生图】每张卡片可带 width/height/count/autoGenerate。'
      '分辨率只能用免费额度内尺寸（64 的倍数、总像素 ≤110 万），推荐：$sizes；'
      '竖构图默认 832×1216、横构图 1216×832、方图 1024×1024。'
      '禁止给 832×1536、1024×1536 等超免费尺寸，App 会拒绝改尺寸并提示用户。'
      '用户没提尺寸且构图方向没变时可省略 width/height（保持当前尺寸）。'
      'count 是这组出几张（默认 1，用户要几张给几张）。$cap$auto';
}

/// 视觉与参考图合同：上传图怎么看、参考图怎么固定外貌、
/// 卡片 useReference/referenceType/referenceStrength 怎么给。
String aiVisionContract({
  required bool vision,
  List<String> referenceLabels = const [],
  String referenceMode = 'precise',
}) {
  final buf = StringBuffer('【视觉与参考图】');
  if (vision) {
    buf.write('用户可能随消息上传图片，你要真的看图：先认清人物外貌'
        '（发色发型、瞳色、妆容、体型、服装标志）、构图镜头与动作，'
        '再按规则写卡片；看不清的细节不要编造，在 reply 里说明。'
        '用户让你照图写/改图/续图时，身份锁以图片为准。');
  } else {
    buf.write('当前视觉已关闭，你看不到用户上传的图片内容，'
        '只能根据文字描述写；不要假装看过图。');
  }
  if (referenceLabels.isEmpty) {
    buf.write('本对话还没有参考图，卡片 useReference 省略即可；'
        '用户想固定人物外貌时可提醒他点输入框旁的图片按钮添加参考图。');
  } else {
    final mode = referenceMode == 'img2img'
        ? '图生图（用第一张参考图作底图改，构图大体跟随底图，'
            '提示词写要改成什么样）'
        : '精确参考（固定人物外貌，每张另扣 5 Anlas）';
    buf.write('本对话已挂参考图：${referenceLabels.join('、')}，模式为$mode，'
        '参考图会随每轮发给你。跑连续图时人物外貌以参考图为准、'
        '跨组保持一致，提示词里仍把外貌特征写全不省略。'
        '卡片默认 useReference=true；只有用户明确说换人/不要参考/'
        '这组不用参考图时才给 false。需要时可给 referenceType'
        '（character/style/character&style/costume）与 '
        'referenceStrength（0.5–2，1 为中点，外貌跑偏时调高、'
        '太僵时调低），不确定就省略用用户在参考图管理里的设置。');
  }
  return buf.toString();
}

/// 标签词库调用合同：模型不确定某个 tag 是否真实存在/怎么写时，
/// 先输出 tagQueries 查词，App 查本地词库后把结果回喂，模型再出卡片。
const kTagLookupContract = '''
【标签词库】你可以调用水苍玉内置标签词库（Danbooru 标签，含中文译名与热度）。
当你对某个关键标签是否真实存在、准确拼写、角色/版权/画师名写法不确定时，
不要编造：先只输出 {"reply":"查一下标签","prompts":[],"tagQueries":["关键词1","关键词2"]}
（最多 6 个词，中英文都可，一次查全本轮不确定的词）。
App 会把词库命中结果发回给你，你再按结果写最终卡片（prompts 非空、tagQueries 给空数组或省略）。
确定的常用标签不用查；查不到的词不要硬用，改用查到的近义真实标签或写进 nl。
''';

/// 把词库命中压成回喂给模型的紧凑文本。
String formatTagLookupResults(Map<String, List<TagItem>> results) {
  final buf = StringBuffer('标签词库查询结果（en=可直接用的 tag，括号内中文/分类/热度）：');
  results.forEach((query, items) {
    buf.writeln();
    if (items.isEmpty) {
      buf.write('- 「$query」：无命中，不要编造这个标签。');
    } else {
      buf.write('- 「$query」：${items.map((t) => '${t.en}'
          '${t.cn.isEmpty ? '' : '（${t.cn}）'}'
          '[${categoryName(t.category)} ${t.count}]').join('；')}');
    }
  });
  buf.writeln();
  buf.write('现在按以上真实标签写最终卡片，只输出 JSON 合同，不要再查词。');
  return buf.toString();
}

/// 查内置标签词库：优先 amenorira 全量库（已下载时），
/// 再合并内置精简词库，去重后按热度取前 8。
Future<Map<String, List<TagItem>>> lookupAiTags(List<String> queries) async {
  final out = <String, List<TagItem>>{};
  for (final q in queries.take(6)) {
    final seen = <String>{};
    final items = <TagItem>[];
    try {
      await AmenoriraManager.instance.init();
      for (final t
          in await AmenoriraManager.instance.search(q, null, limit: 12)) {
        if (seen.add(t.en.toLowerCase())) items.add(t);
      }
    } catch (_) {}
    for (final t in searchTags(q, null)) {
      if (seen.add(t.en.toLowerCase())) items.add(t);
    }
    items.sort((a, b) => b.count.compareTo(a.count));
    out[q] = items.take(8).toList();
  }
  return out;
}

/// http 局域网 Base 二次确认（审计 P1-1）：明示 API Key 明文风险。
Future<bool> confirmInsecureAiBase(
    BuildContext context, BaseUrlCheck check) async {
  if (!check.needsInsecureConfirm) return true;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('使用 http 明文地址？'),
      content: Text('「${check.host}」是局域网/本机地址。http 不加密，'
          '你的 API Key 与对话会在局域网内明文传输，同一网络下的人可能截获。'
          '只在你自己的可信网络里用。'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消')),
        FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.blue),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('我已知晓，保存')),
      ],
    ),
  );
  return ok == true;
}

class AiAssistantClient {
  HttpClient? _client;
  int _generation = 0;

  /// 停止当前请求。代次递增，迟到的结果会被丢弃，不会误报错误、
  /// 也不会和下一轮请求串话。
  void cancel() {
    _generation++;
    _client?.close(force: true);
    _client = null;
  }

  /// 校验 Base（审计 P1-1）：剥接口后缀后走 base_url_guard——
  /// 只 https，http 仅 localhost/局域网（需二次确认），剥 userinfo/query。
  static BaseUrlCheck checkBase(String raw) {
    var b = raw.trim().replaceAll(RegExp(r'/+$'), '');
    // 用户常把完整接口地址粘进来，剥掉后缀只留 Base。
    for (final suffix in ['/chat/completions', '/completions', '/models']) {
      if (b.toLowerCase().endsWith(suffix)) {
        b = b.substring(0, b.length - suffix.length);
        break;
      }
    }
    return checkBaseUrl(b.replaceAll(RegExp(r'/+$'), ''));
  }

  /// 清洗后的 Base；无效/公网 http 返回空串，请求侧据此明确报错，
  /// 绝不把 API Key 明文发往公网 http。
  static String normalizeBase(String raw) => checkBase(raw).sanitized ?? '';

  static String requireBase(String raw) {
    final check = checkBase(raw);
    if (!check.ok) {
      throw Exception(check.error == 'empty'
          ? '先填 Base URL。'
          : 'Base URL 不合规：${check.error}');
    }
    return check.sanitized!;
  }

  static String _errorDetail(String body) {
    try {
      final d = jsonDecode(body);
      if (d is Map) {
        final err = d['error'];
        if (err is Map && _s(err['message']).isNotEmpty) {
          return _s(err['message']);
        }
        if (_s(err).isNotEmpty) return _s(err);
        if (_s(d['message']).isNotEmpty) return _s(d['message']);
      }
    } catch (_) {}
    return body.trim();
  }

  Future<List<String>> fetchModels(String base, String key) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final req =
          await client.getUrl(Uri.parse('${requireBase(base)}/models'));
      if (key.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      }
      final resp = await req.close().timeout(const Duration(seconds: 30));
      final body = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        throw AiHttpException(resp.statusCode, _errorDetail(body));
      }
      final data = jsonDecode(body);
      final ids = <String>{
        if (data is Map && data['data'] is List)
          for (final m in data['data'] as List)
            if (m is Map && _s(m['id']).isNotEmpty) _s(m['id'])
      }.toList()
        ..sort();
      if (ids.isEmpty) throw Exception('接口没返回模型列表，手动填模型名也可以。');
      return ids.take(500).toList();
    } finally {
      client.close(force: true);
    }
  }

  /// 对话请求。stream 开时逐段回调 onDelta；接口不支持流式或思考
  /// 参数时自动降级重试（只在还没收到任何正文时降级，避免重复计费
  /// 式地把半截结果推翻重来）。
  Future<String> chat({
    required String base,
    required String key,
    required String model,
    required String thinking,
    required double temperature,
    required bool stream,
    double topP = 0,
    double frequencyPenalty = 0,
    double presencePenalty = 0,
    int maxTokens = 0,
    required List<Map<String, dynamic>> messages,
    void Function(String partial)? onDelta,
    void Function()? onVisionFallback,
  }) async {
    final gen = ++_generation;
    final hasImages = aiMessagesHaveImages(messages);
    // 尝试序列：完整参数 → 去思考 → 去扩展采样 → 去流式 →
    // 去图片（模型不支持视觉时最后降级，文字照常答）。
    final attempts =
        <({bool stream, bool thinking, bool sampling, bool images})>[
      (
        stream: stream,
        thinking: thinking != 'off',
        sampling: true,
        images: true
      ),
      if (thinking != 'off')
        (stream: stream, thinking: false, sampling: true, images: true),
      (stream: stream, thinking: false, sampling: false, images: true),
      if (stream)
        (stream: false, thinking: false, sampling: false, images: true),
      if (hasImages)
        (stream: false, thinking: false, sampling: false, images: false),
    ];
    Object? lastError;
    for (var i = 0; i < attempts.length; i++) {
      if (gen != _generation) throw const AiCancelled();
      final a = attempts[i];
      try {
        final result = await _chatOnce(
          gen: gen,
          base: base,
          key: key,
          model: model,
          thinking: a.thinking ? thinking : 'off',
          temperature: temperature,
          stream: a.stream,
          topP: a.sampling ? topP : 0,
          frequencyPenalty: a.sampling ? frequencyPenalty : 0,
          presencePenalty: a.sampling ? presencePenalty : 0,
          maxTokens: a.sampling ? maxTokens : 0,
          messages: a.images ? messages : stripAiMessageImages(messages),
          onDelta: onDelta,
        );
        if (!a.images && hasImages) onVisionFallback?.call();
        return result;
      } on AiCancelled {
        rethrow;
      } catch (e) {
        lastError = e;
        final retryable = e is AiHttpException &&
            (e.status == 400 || e.status == 404 || e.status == 422);
        if (!retryable || i == attempts.length - 1) rethrow;
        AppLog.instance
            .info('AI助手', '接口不接受当前参数（$e），降级重试 ${i + 1}/${attempts.length - 1}');
      }
    }
    throw lastError ?? Exception('请求失败');
  }

  Future<String> _chatOnce({
    required int gen,
    required String base,
    required String key,
    required String model,
    required String thinking,
    required double temperature,
    required bool stream,
    double topP = 0,
    double frequencyPenalty = 0,
    double presencePenalty = 0,
    int maxTokens = 0,
    required List<Map<String, dynamic>> messages,
    void Function(String partial)? onDelta,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    _client = client;
    try {
      final req = await client
          .postUrl(Uri.parse('${requireBase(base)}/chat/completions'));
      req.headers.contentType = ContentType.json;
      if (stream)
        req.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      if (key.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      }
      req.write(jsonEncode(<String, dynamic>{
        'model': model,
        'messages': messages,
        'temperature': temperature,
        if (topP > 0) 'top_p': topP,
        if (frequencyPenalty != 0) 'frequency_penalty': frequencyPenalty,
        if (presencePenalty != 0) 'presence_penalty': presencePenalty,
        if (maxTokens > 0) 'max_tokens': maxTokens,
        if (stream) 'stream': true,
        if (thinking != 'off') 'reasoning_effort': thinking,
      }));
      final resp = await req.close().timeout(const Duration(minutes: 2));
      if (gen != _generation) throw const AiCancelled();
      final isSse = (resp.headers.contentType?.mimeType ?? '')
          .contains('text/event-stream');
      if (resp.statusCode != 200) {
        final body = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 30));
        throw AiHttpException(resp.statusCode, _errorDetail(body));
      }
      if (stream && isSse) {
        final buf = StringBuffer();
        // 空闲超时：90 秒没新数据判定挂死；总时长由调用方停止按钮兜底。
        await for (final line in resp
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .timeout(const Duration(seconds: 90))) {
          if (gen != _generation) throw const AiCancelled();
          final r = parseSseLine(line);
          if (r.done) break;
          if (r.content.isNotEmpty) {
            buf.write(r.content);
            onDelta?.call(buf.toString());
          }
        }
        final text = buf.toString().trim();
        if (text.isEmpty) throw Exception('接口流式返回为空，关掉流式再试。');
        return text;
      }
      final body = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(minutes: 5));
      if (gen != _generation) throw const AiCancelled();
      // 有的中转 stream=true 却回整包 JSON，或直接回 SSE 文本。
      if (body.trimLeft().startsWith('data:')) {
        final buf = StringBuffer();
        for (final line in body.split('\n')) {
          buf.write(parseSseLine(line).content);
        }
        if (buf.toString().trim().isNotEmpty) return buf.toString().trim();
      }
      final data = jsonDecode(body);
      if (data is! Map) throw Exception('接口返回格式不对。');
      final choices = data['choices'];
      if (choices is! List || choices.isEmpty) {
        throw Exception('接口没有返回内容，换个模型试试。');
      }
      final first = choices.first;
      final msg = first is Map ? (first['message'] ?? first['delta']) : null;
      var content = msg is Map ? extractContentText(msg['content']) : '';
      if (content.trim().isEmpty && msg is Map) {
        // 思考型模型偶尔把正文放 reasoning_content 里。
        content = extractContentText(msg['reasoning_content']);
      }
      if (content.trim().isEmpty) throw Exception('接口返回为空，换个模型或关掉思考再试。');
      return content;
    } on AiCancelled {
      rethrow;
    } catch (e) {
      if (gen != _generation) throw const AiCancelled();
      rethrow;
    } finally {
      client.close(force: true);
      if (identical(_client, client)) _client = null;
    }
  }
}

/// 一条提示词规则。builtin=true 的是内置规则（两套原文+客户端功能），
/// 编辑后以用户版本为准，可在管理页恢复原文。
class AiRule {
  String id;
  String name;
  String content;
  bool enabled;
  bool builtin;
  int updatedAt;

  /// 内置原文哈希（P1-5）：种子/恢复/更新到新版时记下当时内置
  /// 原文的哈希。App 升级带来新版原文时，靠它区分「原文已更新」
  /// 与「用户自己改过」；旧存档无此字段为空串。
  String builtinHash;
  AiRule({
    required this.id,
    required this.name,
    required this.content,
    this.enabled = true,
    this.builtin = false,
    int? updatedAt,
    this.builtinHash = '',
  }) : updatedAt = updatedAt ?? DateTime.now().millisecondsSinceEpoch;
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'content': content,
        'enabled': enabled,
        'builtin': builtin,
        'updatedAt': updatedAt,
        if (builtinHash.isNotEmpty) 'builtinHash': builtinHash,
      };
  factory AiRule.fromJson(Map<dynamic, dynamic> j) => AiRule(
        id: _s(j['id']),
        name: _s(j['name']).isEmpty ? '未命名规则' : _s(j['name']),
        content: _s(j['content']),
        enabled: j['enabled'] != false,
        builtin: j['builtin'] == true,
        updatedAt: j['updatedAt'] is num ? (j['updatedAt'] as num).toInt() : 0,
        builtinHash: _s(j['builtinHash']),
      );
  AiRule copy() => AiRule(
        id: id,
        name: name,
        content: content,
        enabled: enabled,
        builtin: builtin,
        updatedAt: updatedAt,
        builtinHash: builtinHash,
      );
}

/// 规则内容稳定哈希（FNV-1a，String.hashCode 跨运行不保证一致）。
String ruleContentHash(String content) {
  var h = 0x811c9dc5;
  for (final c in content.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

/// 内置规则原文更新状态（P1-5）。
enum BuiltinRuleUpdate {
  /// 与当前内置原文一致，或用户改过但原文没变。
  none,

  /// 原文已更新，用户没改过，可直接更新。
  updated,

  /// 原文已更新且用户也改过，更新会覆盖自己的编辑。
  conflict,

  /// 旧存档无哈希且内容与内置不同：分不清是用户改过还是原文已更新。
  legacyDiff,
}

BuiltinRuleUpdate builtinRuleUpdateState(AiRule rule, AiRule? builtin) {
  if (!rule.builtin || builtin == null) return BuiltinRuleUpdate.none;
  if (rule.content == builtin.content && rule.name == builtin.name) {
    return BuiltinRuleUpdate.none;
  }
  if (rule.builtinHash.isEmpty) return BuiltinRuleUpdate.legacyDiff;
  if (rule.builtinHash == ruleContentHash(builtin.content)) {
    return BuiltinRuleUpdate.none; // 原文没变，只是用户改过
  }
  final userEdited = ruleContentHash(rule.content) != rule.builtinHash;
  return userEdited
      ? BuiltinRuleUpdate.conflict
      : BuiltinRuleUpdate.updated;
}

/// 第三套内置规则：教 AI 使用水苍玉客户端本身的功能分工。
/// 前两套管「怎么写提示词」，这一套管「写进客户端的哪个栏」。
const kBuiltinClientGuideName = '水苍玉客户端功能规则';
const kBuiltinClientGuide = '''
你产出的卡片会被填进水苍玉的提示词面板直接生图，面板分四处，内容必须各归其位，不要串栏、不要重复：

1. 正面（Base，baseTag/baseNl）：全图共享的东西才放这里——人数（1girl/2girls/solo）、场景与背景、构图与景别（cowboy shot/close-up/from above 等）、镜头视角（pov/from side/looking back）、光影氛围（rim light/night/rain）、共享互动与站位关系、画风质感词。单个角色的长相、身材、服装、表情、动作不要写进 Base。
2. 角色栏（characters，最多 6 栏）：每位可见角色一栏，栏内只写这个人——身份/同人角色名、外貌（发色瞳色妆容）、体型、服装状态、表情栈、视线、她自己的动作与生理细节。客户端会自动给每栏补 girl/boy/other 前缀，你不要自己再写人数；同人角色第一词写 character name (copyright name)。多角色时每栏给位置 x/y（0–1，左上 0,0；左人 x≈0.3、右人 x≈0.7、单人 0.5,0.5），与 Base 的站位描述一致；位置只表达站位，不要用 tag 再重复一遍左右。
3. 负面（negative）：全图刹车词放这里——画质（lowres, bad anatomy, bad hands, blurry, watermark, text）、年龄与体型刹车（loli, child, young, round face, flat chest, small breasts, slim, toned，按角色需要）、不想出现的元素。负面只写要排除的，不要把正面词反着再写一遍。
4. 角色负面（每栏 uc）：只针对这一位角色的刹车，如某人不能变瘦、不能换发色、不能幼化；没有就给空串，不要把全图负面复制进每栏。

客户端已有、你不要重复负责的：
- 画师串与质量词由用户在固定标签/画师托盘里管理，卡片里不要加 artist: 和 masterpiece 等质量词，除非用户明确点名要。
- 步数、CFG、采样器、种子是面板参数，不写进任何 tag。分辨率例外：卡片可带 width/height 改生图尺寸，但只能用免费额度内尺寸（832×1216、1216×832、1024×1024 等总像素≤110万），超免费会被 App 拒绝；count 写这组出几张。
- 填入方式：「填入提示词」只填不生成，「填入并生成」填完直接单张生成；用户明确要你自动生图时卡片 autoGenerate=true，App 先弹审核清单，用户手动确认后才单张顺序生成，未经审核绝不出图。卡片填入是完整替换正面/负面/角色栏，所以每组卡片必须自包含完整，不要写「同上」或只给改动部分；改上一组时也输出完整新卡片。
- nl 开关由用户控制：给了 nl 就与 tag 分工（tag 管可枚举特征，nl 管空间关系、特殊颜色、比例锚点），关了就只给 tag。
- 用户主页当前提示词会随消息附带，他说「改当前这组」时以它为底，只改点名部分，身份锁原样保留。
- 钉住设定每轮都会带上，里面的角色档案/固定串是长期事实，不要每轮重新发明，也不要把钉住内容整段抄进卡片，只取本帧需要的。

输出前自查：人数在 Base 且与角色栏数一致；每栏只有一个人；表情与视线在角色栏不在 Base；负面没有和正面打架的词；x/y 与站位一致；没有画师/质量词乱入。
''';

/// 内置规则：前两条原文逐字，第三条客户端功能规则。id 固定，恢复原文/判重都靠它。
List<AiRule> builtinAiRules() => [
      AiRule(
        id: 'builtin-nai-spec',
        name: kBuiltinRuleSpecName,
        content: kBuiltinRuleSpec,
        builtin: true,
        builtinHash: ruleContentHash(kBuiltinRuleSpec),
      ),
      AiRule(
        id: 'builtin-nai-chain',
        name: kBuiltinRuleChainName,
        content: kBuiltinRuleChain,
        builtin: true,
        builtinHash: ruleContentHash(kBuiltinRuleChain),
      ),
      AiRule(
        id: 'builtin-client-guide',
        name: kBuiltinClientGuideName,
        content: kBuiltinClientGuide,
        builtin: true,
        builtinHash: ruleContentHash(kBuiltinClientGuide),
      ),
    ];

/// 处理规则原文里的 nl 宏：{{#nl}}…{{/nl}} 只在附带自然语言时保留，
/// {{^nl}}…{{/nl}} 相反。原文是给 SillyTavern 插件的模板，
/// 不处理的话宏标记会原样发给模型。
String applyNlMacros(String text, {required bool useNl}) {
  var out = text;
  final keep = RegExp(r'\{\{#nl\}\}([\s\S]*?)\{\{/nl\}\}');
  final drop = RegExp(r'\{\{\^nl\}\}([\s\S]*?)\{\{/nl\}\}');
  // 迭代到稳定，容忍宏嵌套。
  for (var i = 0; i < 8; i++) {
    final before = out;
    out = out.replaceAllMapped(keep, (m) => useNl ? m.group(1)! : '');
    out = out.replaceAllMapped(drop, (m) => useNl ? '' : m.group(1)!);
    if (out == before) break;
  }
  return out;
}

/// 接口预设（学哈基米「切换接口预设/模型」）：一组 Base/模型/思考档，
/// 密钥按预设 id 单独进安全存储，不落 JSON。
class AiPreset {
  String id;
  String name;
  String baseUrl;
  String model;
  String thinking;
  AiPreset({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.model,
    required this.thinking,
  });
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'model': model,
        'thinking': thinking,
      };
  factory AiPreset.fromJson(Map<dynamic, dynamic> j) => AiPreset(
        id: _s(j['id']),
        name: _s(j['name']).isEmpty ? '预设' : _s(j['name']),
        baseUrl: sanitizeBaseUrlOrEmpty(_s(j['baseUrl'])),
        model: _s(j['model']),
        thinking: const ['off', 'low', 'medium', 'high'].contains(j['thinking'])
            ? _s(j['thinking'])
            : 'medium',
      );
}

class AiChatStore {
  static const _keyName = 'ai_assistant_api_key';
  static const maxConversations = 60;
  static const maxMessagesPerConversation = 300;
  final _secure = const FlutterSecureStorage();
  List<AiConversation> conversations = [];
  List<AiPreset> presets = [];

  /// 提示词规则（管理页维护）。旧数据没有 rules 字段时种子内置两条；
  /// 一旦保存过就以保存为准（删光也不重种，设置不回退）。
  List<AiRule> rules = builtinAiRules();

  /// 内置规则种子版本：v1=两套原文，v2=加客户端功能规则。
  /// 旧数据升级时只补一次新内置，之后删掉也不重种。
  int rulesSeedVersion = 2;
  String activeId = '';
  // P1-6：共用 JsonFileStore（串行+原子写+损坏留档回退 bak），
  // 不再损坏回默认三条规则+空对话后被下次 save 覆盖。
  late final JsonFileStore _store = JsonFileStore.provider(() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/ai_assistant.json');
  });

  AiConversation get active => conversations.firstWhere(
        (c) => c.id == activeId,
        orElse: () => conversations.first,
      );

  Future<void> load() async {
    try {
      final data = (await _store.read()).data;
      if (data != null) {
        if (data is Map) {
          conversations = [
            for (final c in (data['conversations'] is List
                ? data['conversations'] as List
                : const []))
              if (c is Map && _s(c['id']).isNotEmpty) AiConversation.fromJson(c)
          ];
          activeId = _s(data['activeId']);
          presets = [
            for (final p in (data['presets'] is List
                ? data['presets'] as List
                : const []))
              if (p is Map && _s(p['id']).isNotEmpty) AiPreset.fromJson(p)
          ];
          // rules 字段存在（哪怕空数组）就以保存为准；不存在才是
          // 旧版本数据，种子内置两条。
          if (data.containsKey('rules')) {
            rules = [
              for (final r
                  in (data['rules'] is List ? data['rules'] as List : const []))
                if (r is Map && _s(r['id']).isNotEmpty) AiRule.fromJson(r)
            ];
            rulesSeedVersion = data['rulesSeedVersion'] is num
                ? (data['rulesSeedVersion'] as num).toInt()
                : 1;
            if (rulesSeedVersion < 2) {
              if (!rules.any((r) => r.id == 'builtin-client-guide')) {
                rules = [...rules, builtinAiRules().last];
              }
              rulesSeedVersion = 2;
            }
            // 旧存档无 builtinHash（P1-5）：内容与当前内置原文一致
            // 的直接补哈希；不一致的留空，规则页标「与内置原文不同」。
            final builtinsById = {for (final b in builtinAiRules()) b.id: b};
            for (final r in rules) {
              final b = builtinsById[r.id];
              if (r.builtin &&
                  r.builtinHash.isEmpty &&
                  b != null &&
                  r.content == b.content) {
                r.builtinHash = b.builtinHash;
              }
            }
          }
        }
      }
    } catch (e) {
      AppLog.instance.error('AI助手', '对话记录读取失败：$e');
    }
    if (conversations.isEmpty) {
      conversations = [AiConversation(id: _newId())];
    }
    conversations.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (!conversations.any((c) => c.id == activeId)) {
      activeId = conversations.first.id;
    }
  }

  String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${conversations.length}';

  AiConversation newConversation() {
    final c = AiConversation(id: _newId());
    conversations.insert(0, c);
    activeId = c.id;
    save();
    return c;
  }

  /// 串行化保存（JsonFileStore 串行链）：连发消息多次 save 不互踩。
  Future<void> save() async {
    // 封顶防无限膨胀：对话数与单对话消息数都截尾（保留最新）。
    if (conversations.length > maxConversations) {
      final keepActive =
          conversations.where((c) => c.id == activeId).toList();
      conversations = conversations.take(maxConversations).toList();
      if (!conversations.any((c) => c.id == activeId) &&
          keepActive.isNotEmpty) {
        conversations[conversations.length - 1] = keepActive.first;
      }
    }
    for (final c in conversations) {
      if (c.messages.length > maxMessagesPerConversation) {
        final drop = c.messages.length - maxMessagesPerConversation;
        c.messages = c.messages.sublist(drop);
        c.contextStart =
            (c.contextStart - drop).clamp(0, c.messages.length);
      }
    }
    final ok = await _store.write({
      'activeId': activeId,
      'presets': [for (final p in presets) p.toJson()],
      'rules': [for (final r in rules) r.toJson()],
      'rulesSeedVersion': rulesSeedVersion,
      'conversations': [for (final c in conversations) c.toJson()],
    });
    if (!ok) AppLog.instance.error('AI助手', '对话记录保存失败（写被拦或 IO 错误）');
  }

  Future<String> readPresetKey(String presetId) async =>
      (await _secure.read(key: 'ai_preset_key_$presetId')) ?? '';
  Future<void> writePresetKey(String presetId, String key) async {
    if (key.trim().isEmpty) {
      await _secure.delete(key: 'ai_preset_key_$presetId');
    } else {
      await _secure.write(key: 'ai_preset_key_$presetId', value: key.trim());
    }
  }

  Future<String> readKey() async => (await _secure.read(key: _keyName)) ?? '';
  Future<void> writeKey(String key) async {
    if (key.trim().isEmpty) {
      await _secure.delete(key: _keyName);
    } else {
      await _secure.write(key: _keyName, value: key.trim());
    }
  }
}

typedef AiApplyCallback = void Function(AiPromptCard card, bool generate);

/// 审核通过后的整批生成：主页逐卡填入、单张顺序生成。
typedef AiBatchApplyCallback = void Function(List<AiPromptCard> cards);

/// 提示词规则管理页：查看/启用停用/编辑/新增/复制/删除/恢复原文。
/// 改动直接写回 store 并持久化，返回时助手页刷新 token 胶囊。
class AiRulesPage extends StatefulWidget {
  final AiChatStore store;
  const AiRulesPage({super.key, required this.store});
  @override
  State<AiRulesPage> createState() => _AiRulesPageState();
}

class _AiRulesPageState extends State<AiRulesPage> {
  final _search = TextEditingController();

  AiChatStore get _store => widget.store;
  int get _enabledCount => _store.rules.where((r) => r.enabled).length;

  void _persist() {
    _store.save();
    if (mounted) setState(() {});
  }

  Future<void> _editRule(AiRule? rule) async {
    final isNew = rule == null;
    final nameC = TextEditingController(text: rule?.name ?? '');
    final contentC = TextEditingController(text: rule?.content ?? '');
    var enabled = rule?.enabled ?? true;
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setPage) => Scaffold(
            backgroundColor: AppColors.bg,
            appBar: AppBar(
              backgroundColor: AppColors.bg,
              foregroundColor: AppColors.ink,
              elevation: 0,
              title: Text(isNew ? '新增规则' : '查看 / 编辑规则'),
              actions: [
                TextButton(
                  onPressed: () {
                    if (nameC.text.trim().isEmpty ||
                        contentC.text.trim().isEmpty) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                          const SnackBar(content: Text('名字和内容都不能为空')));
                      return;
                    }
                    Navigator.pop(ctx, true);
                  },
                  child: const Text('保存'),
                ),
              ],
            ),
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: nameC,
                        decoration: const InputDecoration(
                            labelText: '规则名字', border: OutlineInputBorder()),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('启用这条规则'),
                        subtitle: const Text('启用后每轮对话都会把全文发给模型'),
                        value: enabled,
                        onChanged: (v) => setPage(() => enabled = v),
                      ),
                      Row(children: [
                        Text(
                            '${contentC.text.length} 字 · 约 ${tokenLabel(estimateTokens(contentC.text))}',
                            style:
                                TextStyle(fontSize: 12, color: AppColors.ink3)),
                        const Spacer(),
                        TextButton.icon(
                          icon: const Icon(Icons.content_paste_outlined,
                              size: 16),
                          label: const Text('粘贴替换'),
                          onPressed: () async {
                            final data =
                                await Clipboard.getData(Clipboard.kTextPlain);
                            final text = data?.text ?? '';
                            if (text.trim().isEmpty) return;
                            setPage(() => contentC.text = text);
                          },
                        ),
                        TextButton.icon(
                          icon: const Icon(Icons.copy_outlined, size: 16),
                          label: const Text('复制全文'),
                          onPressed: () => Clipboard.setData(
                              ClipboardData(text: contentC.text)),
                        ),
                      ]),
                      Expanded(
                        child: TextField(
                          controller: contentC,
                          expands: true,
                          maxLines: null,
                          minLines: null,
                          textAlignVertical: TextAlignVertical.top,
                          style: const TextStyle(fontSize: 13, height: 1.5),
                          decoration: const InputDecoration(
                            hintText: '规则全文……支持 {{#nl}}…{{/nl}} 宏，'
                                '附带自然语言时保留、关掉时剔除',
                            border: OutlineInputBorder(),
                            alignLabelWithHint: true,
                          ),
                          onChanged: (_) => setPage(() {}),
                        ),
                      ),
                    ]),
              ),
            ),
          ),
        ),
      ),
    );
    if (saved != true) return;
    if (isNew) {
      _store.rules = [
        ..._store.rules,
        AiRule(
          id: 'rule-${DateTime.now().microsecondsSinceEpoch}',
          name: nameC.text.trim(),
          content: contentC.text,
          enabled: enabled,
        ),
      ];
    } else {
      rule.name = nameC.text.trim();
      rule.content = contentC.text;
      rule.enabled = enabled;
      rule.updatedAt = DateTime.now().millisecondsSinceEpoch;
    }
    _persist();
  }

  Future<void> _confirmDelete(AiRule rule) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这条规则？'),
        content: Text(rule.builtin
            ? '「${rule.name}」是内置规则，删掉后可在本页底部恢复内置规则。'
            : '「${rule.name}」会被删掉，不能恢复。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _store.rules = [
      for (final r in _store.rules)
        if (r.id != rule.id) r
    ];
    _persist();
  }

  /// 恢复内置：缺失的补回、被改过的还原原文（保留启用状态）。
  /// 加确认（P1-4）：明示将覆盖哪些改动，误触不丢编辑。
  Future<void> _restoreBuiltins() async {
    final builtins = builtinAiRules();
    final byId = {for (final r in _store.rules) r.id: r};
    final changed = [
      for (final b in builtins)
        if (byId.containsKey(b.id) &&
            (byId[b.id]!.content != b.content || byId[b.id]!.name != b.name))
          byId[b.id]!.name,
    ];
    final missing = [
      for (final b in builtins)
        if (!byId.containsKey(b.id)) b.name,
    ];
    if (changed.isNotEmpty || missing.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('恢复内置规则原文？'),
          content: Text([
            if (changed.isNotEmpty)
              '将覆盖你对以下内置规则的编辑（不能恢复）：${changed.join('、')}',
            if (missing.isNotEmpty) '将补回缺失的：${missing.join('、')}',
            '启用状态保留，你自己新增的规则不受影响。',
          ].join('\n')),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('覆盖并恢复')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    _store.rules = [
      for (final b in builtins)
        if (byId.containsKey(b.id))
          (byId[b.id]!
            ..name = b.name
            ..content = b.content
            ..builtin = true
            ..builtinHash = b.builtinHash
            ..updatedAt = DateTime.now().millisecondsSinceEpoch)
        else
          b,
      for (final r in _store.rules)
        if (!builtins.any((b) => b.id == r.id)) r,
    ];
    _persist();
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('内置规则已恢复原文')));
    }
  }

  /// 逐条更新到新版内置原文（P1-5），保留启用状态；
  /// 自己也改过时先确认覆盖。
  Future<void> _updateRuleToBuiltin(AiRule rule, AiRule builtin) async {
    final state = builtinRuleUpdateState(rule, builtin);
    if (state == BuiltinRuleUpdate.conflict ||
        state == BuiltinRuleUpdate.legacyDiff) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('更新到新版原文？'),
          content: Text('「${rule.name}」与内置原文不同，更新将覆盖你现在的'
              '内容（不能恢复），启用状态保留。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('覆盖并更新')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    rule
      ..name = builtin.name
      ..content = builtin.content
      ..builtinHash = builtin.builtinHash
      ..updatedAt = DateTime.now().millisecondsSinceEpoch;
    _persist();
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已更新到新版原文')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim();
    final list = [
      for (final r in _store.rules)
        if (q.isEmpty || r.name.contains(q) || r.content.contains(q)) r
    ];
    final enabledTokens = _store.rules
        .where((r) => r.enabled)
        .fold(0, (sum, r) => sum + estimateTokens(r.content));
    final builtinsById = {for (final b in builtinAiRules()) b.id: b};
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        foregroundColor: AppColors.ink,
        elevation: 0,
        title: const Text('提示词规则'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '新增规则',
            onPressed: () => _editRule(null),
          ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              '已启用 $_enabledCount / ${_store.rules.length} 条 · '
              '每轮约多发 ${tokenLabel(enabledTokens)}',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink),
            ),
            const SizedBox(height: 4),
            Text(
              '启用的规则全文会拼进系统提示词发给模型。内置三条：'
              'NAI 规范+思维链原文（管怎么写）与客户端功能规则'
              '（管正面/负面/角色栏怎么分）。前两条全开 token 消耗大，'
              '额度紧时可只开一条或全关（全关自动用精简核心）；'
              '客户端功能规则很短，建议常开。',
              style: TextStyle(fontSize: 12, color: AppColors.ink2),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _search,
              decoration: const InputDecoration(
                  hintText: '搜索规则',
                  prefixIcon: Icon(Icons.search, size: 18),
                  isDense: true,
                  border: OutlineInputBorder()),
              onChanged: (_) => setState(() {}),
            ),
          ]),
        ),
        Expanded(
          child: list.isEmpty
              ? AppEmptyState(
                  icon: Icons.rule_outlined,
                  title: _store.rules.isEmpty ? '还没有规则' : '没有匹配的规则',
                  message:
                      _store.rules.isEmpty ? '点右上角新增，或恢复内置规则。' : '换个关键词再搜搜。',
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  itemCount: list.length,
                  itemBuilder: (ctx, i) {
                    final r = list[i];
                    final updateState =
                        builtinRuleUpdateState(r, builtinsById[r.id]);
                    final preview =
                        r.content.trim().replaceAll(RegExp(r'\s+'), ' ');
                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: AppColors.cardSolid,
                        borderRadius: BorderRadius.circular(AppRadius.xl),
                        border: Border.all(color: AppColors.line),
                      ),
                      child: ListTile(
                        contentPadding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                        title: Row(children: [
                          Flexible(
                            child: Text(r.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600)),
                          ),
                          if (r.builtin)
                            Container(
                              margin: const EdgeInsets.only(left: 6),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 1),
                              decoration: BoxDecoration(
                                color: AppColors.blue.withOpacity(0.12),
                                borderRadius:
                                    BorderRadius.circular(AppRadius.pill),
                              ),
                              child: Text('内置',
                                  style: TextStyle(
                                      fontSize: 12, color: AppColors.blue)),
                            ),
                          if (updateState != BuiltinRuleUpdate.none)
                            Container(
                              margin: const EdgeInsets.only(left: 6),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 1),
                              decoration: BoxDecoration(
                                color: AppColors.orange.withOpacity(0.14),
                                borderRadius:
                                    BorderRadius.circular(AppRadius.pill),
                              ),
                              child: Text(
                                  switch (updateState) {
                                    BuiltinRuleUpdate.updated => '原文已更新',
                                    BuiltinRuleUpdate.conflict =>
                                      '原文已更新·你也改过',
                                    BuiltinRuleUpdate.legacyDiff =>
                                      '与内置原文不同',
                                    BuiltinRuleUpdate.none => '',
                                  },
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: AppColors.orange)),
                            ),
                        ]),
                        subtitle: Text(
                          '${r.content.length} 字 · 约 '
                          '${tokenLabel(estimateTokens(r.content))}\n$preview',
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing:
                            Row(mainAxisSize: MainAxisSize.min, children: [
                          Switch(
                            value: r.enabled,
                            activeThumbColor: AppColors.blue,
                            onChanged: (v) {
                              r.enabled = v;
                              r.updatedAt =
                                  DateTime.now().millisecondsSinceEpoch;
                              _persist();
                            },
                          ),
                          PopupMenuButton<String>(
                            icon: const Icon(Icons.more_horiz),
                            onSelected: (v) async {
                              if (v == 'updateBuiltin') {
                                final b = builtinsById[r.id];
                                if (b != null) _updateRuleToBuiltin(r, b);
                              } else if (v == 'edit') {
                                _editRule(r);
                              } else if (v == 'copy') {
                                await Clipboard.setData(
                                    ClipboardData(text: r.content));
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(content: Text('规则全文已复制')));
                                }
                              } else if (v == 'duplicate') {
                                _store.rules = [
                                  ..._store.rules,
                                  AiRule(
                                    id: 'rule-${DateTime.now().microsecondsSinceEpoch}',
                                    name: '${r.name}（副本）',
                                    content: r.content,
                                    enabled: false,
                                  ),
                                ];
                                _persist();
                              } else if (v == 'delete') {
                                _confirmDelete(r);
                              }
                            },
                            itemBuilder: (_) => [
                              if (updateState != BuiltinRuleUpdate.none)
                                const PopupMenuItem(
                                    value: 'updateBuiltin',
                                    child: Text('更新到新版原文')),
                              const PopupMenuItem(
                                  value: 'edit', child: Text('查看 / 编辑')),
                              const PopupMenuItem(
                                  value: 'copy', child: Text('复制全文')),
                              const PopupMenuItem(
                                  value: 'duplicate', child: Text('复制为新规则')),
                              const PopupMenuItem(
                                  value: 'delete', child: Text('删除')),
                            ],
                          ),
                        ]),
                        onTap: () => _editRule(r),
                      ),
                    );
                  },
                ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.restore_outlined, size: 18),
                  label: const Text('恢复内置规则原文'),
                  onPressed: _restoreBuiltins,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  style:
                      FilledButton.styleFrom(backgroundColor: AppColors.blue),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('新增规则'),
                  onPressed: () => _editRule(null),
                ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// AI 助手自己的设置页：接口与模型、提示词规则、SillyTavern 预设、
/// 标签词库、输出选项全在这里管（客户端设置页不再放助手的东西）。
class AiAssistantSettingsPage extends StatefulWidget {
  final AiChatStore store;
  final VoidCallback onOpenConfig;
  const AiAssistantSettingsPage(
      {super.key, required this.store, required this.onOpenConfig});
  @override
  State<AiAssistantSettingsPage> createState() =>
      _AiAssistantSettingsPageState();
}

class _AiAssistantSettingsPageState extends State<AiAssistantSettingsPage> {
  final _tavern = AiTavernPresetStore.instance;
  final _tagQuery = TextEditingController();
  List<TagItem> _tagResults = const [];
  bool _tagSearched = false;
  bool _tagBusy = false;

  AppSettings get _settings => SettingsStore.instance.settings;

  @override
  void initState() {
    super.initState();
    _tavern.load().then((_) {
      if (mounted) setState(() {});
    });
    AmenoriraManager.instance.init().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tagQuery.dispose();
    super.dispose();
  }

  Future<void> _saveSettings() async {
    await SettingsStore.instance.save();
    if (mounted) setState(() {});
  }

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
        child: Text(text,
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.ink2)),
      );

  Widget _card(List<Widget> children) => Container(
        decoration: BoxDecoration(
          color: AppColors.cardSolid,
          borderRadius: BorderRadius.circular(AppRadius.cardXl),
          border: Border.all(color: AppColors.line),
        ),
        child: Column(children: children),
      );

  Widget _tile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) =>
      ListTile(
        leading: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: AppColors.blue.withOpacity(0.10),
            borderRadius: BorderRadius.circular(AppRadius.chip),
          ),
          child: Icon(icon, size: 19, color: AppColors.blue),
        ),
        title:
            Text(title, style: TextStyle(fontSize: 15, color: AppColors.ink)),
        subtitle: Text(subtitle,
            style: TextStyle(fontSize: 12, height: 1.4, color: AppColors.ink2)),
        trailing: Icon(Icons.chevron_right, color: AppColors.ink3),
        onTap: onTap,
      );

  Future<void> _searchTags() async {
    final q = _tagQuery.text.trim();
    if (q.isEmpty || _tagBusy) return;
    setState(() => _tagBusy = true);
    final results = await lookupAiTags([q]);
    if (!mounted) return;
    setState(() {
      _tagBusy = false;
      _tagSearched = true;
      _tagResults = results[q] ?? const [];
    });
  }

  @override
  Widget build(BuildContext context) {
    final rulesOn = widget.store.rules.where((r) => r.enabled).length;
    final preset = _tavern.active;
    final lexicon = AmenoriraManager.instance;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        foregroundColor: AppColors.ink,
        elevation: 0,
        title: const Text('AI 助手设置'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: [
          _sectionTitle('接口'),
          _card([
            _tile(
              icon: Icons.cable_outlined,
              title: '接口与模型',
              subtitle: _settings.aiModel.isEmpty
                  ? '还没配置：填网关 Base URL、Key 和模型'
                  : '${_settings.aiModel} · 思考${const {
                      'off': '关',
                      'low': '低',
                      'medium': '中',
                      'high': '高'
                    }[_settings.aiThinking]} · 发散度 ${_settings.aiTemperature.toStringAsFixed(1)}',
              onTap: widget.onOpenConfig,
            ),
          ]),
          _sectionTitle('提示词'),
          _card([
            _tile(
              icon: Icons.menu_book_outlined,
              title: '提示词规则',
              subtitle:
                  '已启用 $rulesOn/${widget.store.rules.length} 条 · NAI 规范+思维链+客户端功能规则',
              onTap: () async {
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                      builder: (_) => AiRulesPage(store: widget.store)),
                );
                if (mounted) setState(() {});
              },
            ),
            Divider(height: 1, indent: 68, color: AppColors.separator),
            _tile(
              icon: Icons.tune_outlined,
              title: 'SillyTavern 预设管理',
              subtitle: preset == null
                  ? '当前未启用预设 · 点按导入或启用'
                  : '当前：${preset.name} · ${preset.enabledCount}/${preset.entries.length} 条启用 · 可导入酒馆 JSON',
              onTap: () async {
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const AiTavernPresetsPage()),
                );
                if (mounted) setState(() {});
              },
            ),
            Divider(height: 1, indent: 68, color: AppColors.separator),
            SwitchListTile(
              secondary: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppColors.blue.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(AppRadius.chip),
                ),
                child:
                    Icon(Icons.lock_outline, size: 19, color: AppColors.blue),
              ),
              title: Text('锁定固定正/负面',
                  style: TextStyle(fontSize: 15, color: AppColors.ink)),
              subtitle: Text(
                '开启后助手填入保留你固定的正面段和当前负面，不覆盖；'
                '关掉则卡片整组替换正/负面。',
                style:
                    TextStyle(fontSize: 12, height: 1.4, color: AppColors.ink2),
              ),
              value: _settings.aiLockFixedPrompt,
              activeThumbColor: AppColors.blue,
              onChanged: (v) {
                _settings.aiLockFixedPrompt = v;
                _saveSettings();
              },
            ),
          ]),
          _sectionTitle('生图'),
          _card([
            SwitchListTile(
              secondary: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppColors.blue.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(AppRadius.chip),
                ),
                child: Icon(Icons.auto_awesome_outlined,
                    size: 19, color: AppColors.blue),
              ),
              title: Text('AI 自动帮忙生图',
                  style: TextStyle(fontSize: 15, color: AppColors.ink)),
              subtitle: Text(
                '你明确让助手生图时，他给出计划后先弹审核清单，'
                '你手动确认才单张顺序生成；关掉则助手只给提示词。'
                '分辨率只改免费额度内尺寸，超免费不改并提示。',
                style:
                    TextStyle(fontSize: 12, height: 1.4, color: AppColors.ink2),
              ),
              value: _settings.aiAutoGenerate,
              activeThumbColor: AppColors.blue,
              onChanged: (v) {
                _settings.aiAutoGenerate = v;
                _saveSettings();
              },
            ),
            Divider(height: 1, indent: 68, color: AppColors.separator),
            SwitchListTile(
              secondary: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppColors.blue.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(AppRadius.chip),
                ),
                child: Icon(Icons.filter_none_outlined,
                    size: 19, color: AppColors.blue),
              ),
              title: Text('限制 AI 一次最多出图',
                  style: TextStyle(fontSize: 15, color: AppColors.ink)),
              subtitle: Text(
                _settings.aiMaxImagesEnabled
                    ? '一次最多 ${_settings.aiMaxImages} 张（所有卡片合计），超出截断并在审核时提示。'
                    : '已关闭上限，AI 一次出多少张不限制（仍要你审核确认）。',
                style:
                    TextStyle(fontSize: 12, height: 1.4, color: AppColors.ink2),
              ),
              value: _settings.aiMaxImagesEnabled,
              activeThumbColor: AppColors.blue,
              onChanged: (v) {
                _settings.aiMaxImagesEnabled = v;
                _saveSettings();
              },
            ),
            if (_settings.aiMaxImagesEnabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
                child: Row(children: [
                  Text('最多张数',
                      style: TextStyle(fontSize: 13, color: AppColors.ink2)),
                  Expanded(
                    child: Slider(
                      value: _settings.aiMaxImages.toDouble(),
                      min: 1,
                      max: 20,
                      divisions: 19,
                      label: '${_settings.aiMaxImages} 张',
                      activeColor: AppColors.blue,
                      onChanged: (v) {
                        _settings.aiMaxImages = v.round();
                        _saveSettings();
                      },
                    ),
                  ),
                  SizedBox(
                    width: 52,
                    child: Text('${_settings.aiMaxImages} 张',
                        textAlign: TextAlign.end,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink)),
                  ),
                ]),
              ),
          ]),
          _sectionTitle('视觉与参考图'),
          _card([
            SwitchListTile(
              secondary: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppColors.blue.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(AppRadius.chip),
                ),
                child: Icon(Icons.visibility_outlined,
                    size: 19, color: AppColors.blue),
              ),
              title: Text('把图片发给 AI 看（视觉）',
                  style: TextStyle(fontSize: 15, color: AppColors.ink)),
              subtitle: Text(
                '上传图与对话参考图随每轮发给模型认外貌；模型不支持看图时'
                '自动去掉图片重试。关掉则只发文字，参考图仍可用于生图'
                '固定外貌（精确参考每张另扣 5 Anlas，审核时会明示）。'
                '在对话输入框旁的图片按钮上传/添加参考图。',
                style:
                    TextStyle(fontSize: 12, height: 1.4, color: AppColors.ink2),
              ),
              value: _settings.aiVision,
              activeThumbColor: AppColors.blue,
              onChanged: (v) {
                _settings.aiVision = v;
                _saveSettings();
              },
            ),
          ]),
          _sectionTitle('标签词库'),
          _card([
            SwitchListTile(
              secondary: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppColors.blue.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(AppRadius.chip),
                ),
                child:
                    Icon(Icons.sell_outlined, size: 19, color: AppColors.blue),
              ),
              title: Text('助手可调用标签词库',
                  style: TextStyle(fontSize: 15, color: AppColors.ink)),
              subtitle: Text(
                '不确定标签时助手先查词再写卡片，不编造。'
                '${lexicon.downloaded ? '全量词库 ${lexicon.count} 条已就绪。' : '当前用内置精简词库，下载全量词库后更准。'}',
                style:
                    TextStyle(fontSize: 12, height: 1.4, color: AppColors.ink2),
              ),
              value: _settings.aiTagLookup,
              activeThumbColor: AppColors.blue,
              onChanged: (v) {
                _settings.aiTagLookup = v;
                _saveSettings();
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    controller: _tagQuery,
                    decoration: const InputDecoration(
                      hintText: '试查一个标签，如 丝袜 / maid / 卡芙卡',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _searchTags(),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  style:
                      FilledButton.styleFrom(backgroundColor: AppColors.blue),
                  onPressed: _tagBusy ? null : _searchTags,
                  child: Text(_tagBusy ? '查中…' : '查标签'),
                ),
              ]),
            ),
            if (_tagSearched)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: _tagResults.isEmpty
                    ? Text('词库里没有这个词，助手不会硬用它。',
                        style: TextStyle(fontSize: 12.5, color: AppColors.ink2))
                    : Wrap(spacing: 8, runSpacing: 8, children: [
                        for (final t in _tagResults)
                          ActionChip(
                            label: Text(
                                '${t.en}${t.cn.isEmpty ? '' : ' · ${t.cn}'}',
                                style: const TextStyle(fontSize: 12)),
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: t.en));
                              ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('已复制 ${t.en}')));
                            },
                          ),
                      ]),
              ),
          ]),
          _sectionTitle('输出'),
          _card([
            SwitchListTile(
              title: Text('附带自然语言（nl）',
                  style: TextStyle(fontSize: 15, color: AppColors.ink)),
              subtitle: Text('关掉则只要 tag，卡片填入也不带 nl',
                  style: TextStyle(fontSize: 12, color: AppColors.ink2)),
              value: _settings.aiUseNl,
              activeThumbColor: AppColors.blue,
              onChanged: (v) {
                _settings.aiUseNl = v;
                _saveSettings();
              },
            ),
            Divider(height: 1, indent: 16, color: AppColors.separator),
            SwitchListTile(
              title: Text('流式输出',
                  style: TextStyle(fontSize: 15, color: AppColors.ink)),
              subtitle: Text('边写边显示；接口不支持会自动降级整包',
                  style: TextStyle(fontSize: 12, color: AppColors.ink2)),
              value: _settings.aiStream,
              activeThumbColor: AppColors.blue,
              onChanged: (v) {
                _settings.aiStream = v;
                _saveSettings();
              },
            ),
          ]),
          const SizedBox(height: 16),
          Text(
            '规则管怎么写、预设管场景取舍、客户端功能规则管正面/负面/角色栏分工，'
            '三者都在助手里，不占客户端设置页。',
            style: TextStyle(fontSize: 12, height: 1.5, color: AppColors.ink3),
          ),
        ],
      ),
    );
  }
}

class AiAssistantPage extends StatefulWidget {
  final AiApplyCallback onApply;

  /// 审核通过整批生成（为空时退回逐卡 onApply 生成）。
  final AiBatchApplyCallback? onApplyBatch;

  /// 主页当前提示词/参数摘要，让助手能「改当前这组」。
  final String homeContext;

  /// 主页当前生图尺寸（审核页判断 AI 分辨率是否免费/是否改动）。
  final int currentWidth;
  final int currentHeight;

  /// 基础生成拦截原因（非 V5/步数超免费上限），非空时审核禁止确认。
  final String baseBlockReason;

  /// V5 免费额度是否还有（图生图计划不走额度，不受此限）。
  final bool quotaAvailable;

  /// 当前 Anlas 余额（-1=还没读到，参考图计划无法校验时禁止确认）。
  final int anlasBalance;

  /// 主页已开的收费功能（图生图/精确参考）说明：卡片不用对话
  /// 参考图时生成会沿用主页的，审核页明示并按此校验余额。
  final String homeCostlyReason;
  final int homeCostPerImage;

  /// 「填入提示词」后自动定位到主页提示词面板（P1-7）。
  /// 主页配合方式：_openAiAssistant 里传 onLocatePrompt: _openPromptSheet；
  /// 未传时只填入返回主页，不定位（旧行为）。
  final VoidCallback? onLocatePrompt;
  const AiAssistantPage(
      {super.key,
      required this.onApply,
      this.onApplyBatch,
      this.homeContext = '',
      this.currentWidth = 832,
      this.currentHeight = 1216,
      this.baseBlockReason = '',
      this.quotaAvailable = true,
      this.anlasBalance = -1,
      this.homeCostlyReason = '',
      this.homeCostPerImage = 0,
      this.onLocatePrompt});
  @override
  State<AiAssistantPage> createState() => _AiAssistantPageState();
}

class _AiAssistantPageState extends State<AiAssistantPage> {
  final _store = AiChatStore();
  final _tavern = AiTavernPresetStore.instance;
  final _client = AiAssistantClient();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _inputFocus = FocusNode();
  bool _loading = true;
  bool _busy = false;
  String _streaming = '';
  int _elapsed = 0;
  Timer? _timer;
  bool _stickBottom = true;

  /// 输入框待发送的上传图（本地副本路径，发送后进消息气泡）。
  final List<String> _pendingImages = [];

  AppSettings get _settings => SettingsStore.instance.settings;
  bool get _configured =>
      _settings.aiBaseUrl.trim().isNotEmpty &&
      _settings.aiModel.trim().isNotEmpty;

  static const _quickPrompts = [
    '凌霜在宗门大殿，冷脸被弄到失神，给我两组不同构图',
    '双人同框，体型差异拉开，左右站位写清楚',
    '成熟御姐 POV 近景，表情强度拉满',
    '把当前这组换成夜景雨天，其余不动',
  ];

  @override
  void initState() {
    super.initState();
    _input.addListener(() {
      if (mounted) setState(() {});
      if (!_loading) {
        _store.active.draft = _input.text;
      }
    });
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      final pos = _scroll.position;
      _stickBottom = pos.maxScrollExtent - pos.pixels < 120;
    });
    Future.wait([_store.load(), _tavern.load()]).then((_) {
      if (!mounted) return;
      setState(() => _loading = false);
      _input.text = _store.active.draft;
      _jumpBottom();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _client.cancel();
    if (!_loading) {
      _store.active.draft = _input.text;
      _store.save();
    }
    _input.dispose();
    _scroll.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _jumpBottom({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients && (force || _stickBottom)) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  void _switchTo(AiConversation c) {
    _store.active.draft = _input.text;
    setState(() {
      _store.activeId = c.id;
      _input.text = c.draft;
      _pendingImages.clear();
    });
    _store.save();
    _jumpBottom(force: true);
  }

  Future<void> _send([String? preset, List<String>? attachedImages]) async {
    final text = (preset ?? _input.text).trim();
    final images = attachedImages ??
        (preset == null ? List<String>.of(_pendingImages) : const <String>[]);
    if ((text.isEmpty && images.isEmpty) || _busy) return;
    if (text == '/clear' || text == '清空上下文') {
      _clearContext();
      return;
    }
    if (!_configured) {
      _openSettings();
      return;
    }
    final conv = _store.active;
    setState(() {
      conv.messages.add(AiMessage(role: 'user', text: text, images: images));
      if (conv.title == '新对话') {
        final seed = text.isEmpty ? '看图写提示词' : text;
        conv.title = seed.length > 18 ? '${seed.substring(0, 18)}…' : seed;
      }
      conv.draft = '';
      conv.touch();
      _input.clear();
      _pendingImages.clear();
      _busy = true;
      _streaming = '';
      _elapsed = 0;
    });
    _store.save();
    _jumpBottom(force: true);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _busy) setState(() => _elapsed++);
    });
    try {
      final key = await _store.readKey();
      final preset = _tavern.active;
      final sampling = preset != null && preset.useSampling;
      final presetMessages = buildAiTavernMessages(
        preset,
        lastUserMessage: text,
        useNl: _settings.aiUseNl,
      );
      final refMessage =
          await buildAiReferenceMessage(conv, vision: _settings.aiVision);
      final history =
          await buildAiHistoryApiMessages(conv, vision: _settings.aiVision);
      final messages = <Map<String, dynamic>>[
        {
          'role': 'system',
          'content': aiSystemPrompt(
              useNl: _settings.aiUseNl,
              rules: _store.rules,
              tagLookup: _settings.aiTagLookup,
              autoGenerate: _settings.aiAutoGenerate,
              maxImagesEnabled: _settings.aiMaxImagesEnabled,
              maxImages: _settings.aiMaxImages,
              vision: _settings.aiVision,
              referenceLabels: [
                for (final r in conv.enabledReferences)
                  '「${r.label}」（${r.typeLabel}）'
              ],
              referenceMode: conv.referenceMode)
        },
        ...presetMessages.pre,
        if (conv.pinned.trim().isNotEmpty)
          {'role': 'system', 'content': '用户钉住的长期设定（每轮都遵守）：\n${conv.pinned}'},
        if (widget.homeContext.trim().isNotEmpty)
          {
            'role': 'system',
            'content': '用户主页当前提示词与参数（他说改当前这组时以此为底）：\n'
                '${widget.homeContext}'
          },
        if (refMessage != null) refMessage,
        ...history,
        ...presetMessages.post,
      ];
      var visionFallback = false;
      Future<String> ask() => _client.chat(
            base: _settings.aiBaseUrl,
            key: key,
            model: _settings.aiModel,
            thinking: sampling ? preset.reasoningEffort : _settings.aiThinking,
            temperature:
                sampling ? preset.temperature : _settings.aiTemperature,
            stream: sampling ? preset.stream : _settings.aiStream,
            topP: sampling ? preset.topP : 0,
            frequencyPenalty: sampling ? preset.frequencyPenalty : 0,
            presencePenalty: sampling ? preset.presencePenalty : 0,
            maxTokens: sampling ? preset.maxTokens : 0,
            messages: messages,
            onDelta: (partial) {
              if (!mounted) return;
              setState(() => _streaming = partial);
              _jumpBottom();
            },
            onVisionFallback: () => visionFallback = true,
          );
      var raw = await ask();
      var parsed = parseAiReply(raw);
      // 标签词库调用：模型给出 tagQueries 时查本地词库回喂再问，
      // 最多两轮查词，防止模型无限查下去。
      final lookedUp = <String>[];
      for (var round = 0;
          round < 2 &&
              _settings.aiTagLookup &&
              parsed.tagQueries.isNotEmpty &&
              parsed.cards.isEmpty;
          round++) {
        lookedUp.addAll(parsed.tagQueries);
        if (mounted) {
          setState(() => _streaming = '正在查标签词库：${parsed.tagQueries.join('、')}');
        }
        final results = await lookupAiTags(parsed.tagQueries);
        messages.add({'role': 'assistant', 'content': raw});
        messages
            .add({'role': 'user', 'content': formatTagLookupResults(results)});
        if (mounted) setState(() => _streaming = '');
        raw = await ask();
        parsed = parseAiReply(raw);
      }
      if (!mounted) return;
      setState(() {
        conv.messages.add(AiMessage(
            role: 'assistant',
            text: parsed.reply,
            cards: parsed.cards,
            tagLookups: lookedUp,
            visionFallback: visionFallback));
        conv.touch();
        _busy = false;
        _streaming = '';
      });
      _store.save();
      // AI 提出自动生图：先弹审核，用户手动确认才生成，绝不直接出图。
      final autoCards = [
        for (final c in parsed.cards)
          if (c.autoGenerate) c
      ];
      if (_settings.aiAutoGenerate && autoCards.isNotEmpty && mounted) {
        await _reviewAutoGenerate(autoCards);
      }
    } on AiCancelled {
      if (!mounted) return;
      setState(() {
        conv.messages.add(AiMessage(
            role: 'assistant', text: '已停止。点下方重试可重新发送上一句。', error: true));
        _busy = false;
        _streaming = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        conv.messages.add(AiMessage(
            role: 'assistant', text: humanizeAiError(e), error: true));
        _busy = false;
        _streaming = '';
      });
    } finally {
      _timer?.cancel();
    }
    _store.save();
    _jumpBottom();
  }

  /// 填入并定位提示词面板：填入→关助手页→下一帧回调主页打开
  /// 提示词面板（等返回转场起步，避免面板被助手页盖住）。
  void _fillAndLocate(AiPromptCard card) {
    _prepareCard(card);
    widget.onApply(card, false);
    final locate = widget.onLocatePrompt;
    Navigator.pop(context);
    if (locate != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => locate());
    }
  }

  /// 失败卡片重试（任意位置，不只最后一条）：去掉这条错误提示，
  /// 把它前面最近一条用户消息作为新一轮重发（原消息保留在历史里）。
  Future<void> _retryError(AiMessage m) async {
    if (_busy) return;
    final conv = _store.active;
    final idx = conv.messages.indexOf(m);
    if (idx < 0) return;
    AiMessage? lastUser;
    for (var i = idx - 1; i >= 0; i--) {
      if (conv.messages[i].role == 'user') {
        lastUser = conv.messages[i];
        break;
      }
    }
    if (lastUser == null ||
        (lastUser.text.trim().isEmpty && lastUser.images.isEmpty)) {
      return;
    }
    // 错误在末尾时走原重试（不重复添加用户消息）；中间位置则
    // 移除错误气泡后把上一句作为新消息重发，历史顺序不乱。
    final isTail = idx == conv.messages.length - 1;
    if (isTail) {
      await _retryLast();
      return;
    }
    setState(() => conv.messages.remove(m));
    _store.save();
    await _send(lastUser.text, lastUser.images);
  }

  /// 填入前注入参考图计划：卡片/对话开关决定用不用本对话参考图，
  /// 用则把参考图快照挂到卡片上，主页据此走精确参考/图生图。
  void _prepareCard(AiPromptCard card, {bool? forceUseReference}) {
    final conv = _store.active;
    final use = forceUseReference ??
        resolveAiUseReference(
          cardUse: card.useReference,
          conversationUse: conv.useReferences,
          enabledCount: conv.enabledReferences.length,
        );
    card.referencePlan = use ? conv.referencePlan() : null;
  }

  /// 自动生图审核：逐组列出标题/分辨率（免费校验）/张数/参考图，
  /// 可勾选、改张数、开关参考图；超一次上限截断提示；基础生成
  /// 不免费或参考图 Anlas 余额不够时禁止确认。
  /// 用户点「审核通过」才回调主页单张顺序生成，取消则只留卡片。
  Future<void> _reviewAutoGenerate(List<AiPromptCard> proposed) async {
    final capped = capAiPlan(proposed,
        limitEnabled: _settings.aiMaxImagesEnabled,
        maxImages: _settings.aiMaxImages);
    final plan = [for (final c in capped.cards) c.copyWithCount(c.count)];
    final selected = [for (final _ in plan) true];
    final conv = _store.active;
    final hasRefs = conv.enabledReferences.isNotEmpty;
    var useRefs = hasRefs &&
        plan.any((c) => resolveAiUseReference(
              cardUse: c.useReference,
              conversationUse: conv.useReferences,
              enabledCount: conv.enabledReferences.length,
            ));
    final approved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final chosen = [
            for (var i = 0; i < plan.length; i++)
              if (selected[i]) plan[i]
          ];
          final total = aiPlanTotal(chosen);
          final overCap =
              _settings.aiMaxImagesEnabled && total > _settings.aiMaxImages;
          // 参考图计划与费用：用参考图按对话模式算，不用则沿用
          // 主页已开的收费功能（图生图/精确参考）一并明示。
          final refPlan = useRefs ? conv.referencePlan() : null;
          final perImageCost = refPlan?.costPerImage ?? widget.homeCostPerImage;
          final totalCost = perImageCost * total;
          final usesImg2Img = refPlan?.isImg2Img ?? false;
          final blockReason = widget.baseBlockReason.isNotEmpty
              ? widget.baseBlockReason
              : (!usesImg2Img && !widget.quotaAvailable)
                  ? 'V5 免费额度已用完，继续生成会扣 Anlas。'
                  : (totalCost > 0 && widget.anlasBalance < 0)
                      ? '还没读到 Anlas 余额，无法校验参考图费用。'
                      : (totalCost > widget.anlasBalance && totalCost > 0)
                          ? 'Anlas 余额 ${widget.anlasBalance} 不够参考图费用 '
                              '$totalCost，先充值或关掉参考图。'
                          : '';
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.92),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('审核 AI 生图计划',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink)),
                    const SizedBox(height: 3),
                    Text(
                      '单张顺序生成（不并发）· 只用免费尺寸，超免费保持 '
                      '${widget.currentWidth}×${widget.currentHeight}',
                      style: TextStyle(fontSize: 12, color: AppColors.ink2),
                    ),
                    if (capped.dropped > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          'AI 原计划 ${aiPlanTotal(proposed)} 张，超过一次上限 '
                          '${_settings.aiMaxImages} 张，已截掉 ${capped.dropped} 张'
                          '（上限在助手设置里改，关掉则无限制）。',
                          style: TextStyle(
                              fontSize: 12.5, color: AppColors.orange),
                        ),
                      ),
                    if (blockReason.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          '不能按计划生成：$blockReason'
                          '先回主页调整，或只填入提示词手动生成。',
                          style:
                              TextStyle(fontSize: 12.5, color: AppColors.red),
                        ),
                      ),
                    if (hasRefs)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Row(children: [
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                      '用参考图固定外貌（${conv.referenceMode == 'img2img' ? '图生图' : '精确参考 ${conv.enabledReferences.length} 张'}）',
                                      style: TextStyle(
                                          fontSize: 13.5,
                                          color: AppColors.ink)),
                                  Text(
                                    conv.referenceMode == 'img2img'
                                        ? '图生图不走免费额度，每张约扣 '
                                            '${aiReferenceCostPerImage(mode: 'img2img', enabledCount: 1, img2imgStrength: conv.img2imgStrength)} Anlas'
                                        : '精确参考每张另扣 '
                                            '${conv.enabledReferences.length * 5} Anlas',
                                    style: TextStyle(
                                        fontSize: 12, color: AppColors.ink2),
                                  ),
                                ]),
                          ),
                          Switch(
                            value: useRefs,
                            activeThumbColor: AppColors.blue,
                            onChanged: (v) => setSheet(() => useRefs = v),
                          ),
                        ]),
                      )
                    else if (widget.homeCostlyReason.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          '主页已开${widget.homeCostlyReason}，生成会沿用，'
                          '每张另扣 ${widget.homeCostPerImage} Anlas。',
                          style: TextStyle(
                              fontSize: 12.5, color: AppColors.orange),
                        ),
                      ),
                    const SizedBox(height: 8),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: plan.length,
                        itemBuilder: (_, i) {
                          final c = plan[i];
                          final res = resolveAiResolution(
                            requestedWidth: c.width,
                            requestedHeight: c.height,
                            currentWidth: widget.currentWidth,
                            currentHeight: widget.currentHeight,
                          );
                          return Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.fromLTRB(4, 6, 8, 6),
                            decoration: BoxDecoration(
                              color: AppColors.fill,
                              borderRadius: BorderRadius.circular(AppRadius.lg),
                              border: Border.all(color: AppColors.line),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Checkbox(
                                  value: selected[i],
                                  activeColor: AppColors.blue,
                                  onChanged: (v) =>
                                      setSheet(() => selected[i] = v ?? false),
                                ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                          c.title.isEmpty
                                              ? '提示词 ${i + 1}'
                                              : c.title,
                                          style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: AppColors.ink)),
                                      const SizedBox(height: 3),
                                      Text(
                                        '${res.width}×${res.height}'
                                        '${c.hasResolution && res.note == null ? '（AI 改尺寸 · 免费额度内）' : '（当前尺寸）'}'
                                        '${c.characters.isEmpty ? '' : ' · 角色 ${c.characters.length} 栏'}',
                                        style: TextStyle(
                                            fontSize: 12,
                                            color: AppColors.ink2),
                                      ),
                                      if (res.note != null)
                                        Text(res.note!,
                                            style: TextStyle(
                                                fontSize: 12,
                                                color: AppColors.orange)),
                                      Text(c.fillPromptFor(_settings.aiUseNl),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              fontSize: 12,
                                              color: AppColors.ink3)),
                                    ],
                                  ),
                                ),
                                Row(mainAxisSize: MainAxisSize.min, children: [
                                  IconButton(
                                    tooltip: '减少张数',
                                    icon: const Icon(Icons.remove, size: 18),
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                        minWidth: 32, minHeight: 32),
                                    onPressed: c.count <= 1
                                        ? null
                                        : () => setSheet(() => c.count--),
                                  ),
                                  Text('${c.count} 张',
                                      style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.ink)),
                                  IconButton(
                                    tooltip: '增加张数',
                                    icon: const Icon(Icons.add, size: 18),
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                        minWidth: 32, minHeight: 32),
                                    onPressed: c.count >= 50
                                        ? null
                                        : () => setSheet(() => c.count++),
                                  ),
                                ]),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '合计 $total 张'
                      '${_settings.aiMaxImagesEnabled ? ' / 一次上限 ${_settings.aiMaxImages} 张' : '（无上限）'}'
                      '${totalCost > 0 ? ' · 另扣 $totalCost Anlas（余额 ${widget.anlasBalance < 0 ? '未知' : widget.anlasBalance}）' : ' · 免费额度内'}'
                      '${overCap ? ' · 超过上限，请减少张数或取消勾选' : ''}',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: overCap ? AppColors.red : AppColors.ink),
                    ),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(44)),
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('取消，只留卡片'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                              backgroundColor: AppColors.blue,
                              minimumSize: const Size.fromHeight(44)),
                          onPressed:
                              (total == 0 || overCap || blockReason.isNotEmpty)
                                  ? null
                                  : () {
                                      // 把审核后的勾选/张数/参考图写回 plan。
                                      for (var i = 0; i < plan.length; i++) {
                                        if (!selected[i]) plan[i].count = 0;
                                        _prepareCard(plan[i],
                                            forceUseReference:
                                                hasRefs ? useRefs : null);
                                      }
                                      Navigator.pop(ctx, true);
                                    },
                          child: Text(totalCost > 0
                              ? '审核通过，扣 $totalCost Anlas 生成 $total 张'
                              : '审核通过，顺序生成 $total 张'),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    if (approved != true || !mounted) return;
    final chosen = [
      for (final c in plan)
        if (c.count > 0) c
    ];
    if (chosen.isEmpty) return;
    if (widget.onApplyBatch != null) {
      widget.onApplyBatch!(chosen);
    } else {
      for (final c in chosen) {
        widget.onApply(c, true);
      }
    }
    if (mounted) Navigator.pop(context);
  }

  /// 重试/重新生成：去掉尾部错误提示，用最后一条用户消息再发一轮
  /// （不重复添加用户消息，历史组装时它已在末尾）。
  Future<void> _retryLast() async {
    if (_busy) return;
    final conv = _store.active;
    while (conv.messages.isNotEmpty && conv.messages.last.error) {
      conv.messages.removeLast();
    }
    // 重新生成时也去掉上一条助手回复，避免新旧两版都进历史。
    if (conv.messages.isNotEmpty && conv.messages.last.role == 'assistant') {
      conv.messages.removeLast();
    }
    final lastUser = conv.messages.lastWhere((m) => m.role == 'user',
        orElse: () => AiMessage(role: 'user', text: ''));
    if (lastUser.text.trim().isEmpty && lastUser.images.isEmpty) return;
    conv.messages.remove(lastUser);
    setState(() {});
    await _send(lastUser.text, lastUser.images);
  }

  void _stop() => _client.cancel();

  Future<void> _openTavernPresets() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => const AiTavernPresetsPage()),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openSettings() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
          builder: (_) => AiAssistantSettingsPage(
              store: _store, onOpenConfig: _openConfig)),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openRules() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => AiRulesPage(store: _store)),
    );
    if (mounted) setState(() {});
  }

  /// 清空上下文：卡片与记录保留，之后的历史从分界处重新算。
  void _clearContext() {
    final conv = _store.active;
    setState(() {
      conv.contextStart = conv.messages.length;
      conv.draft = '';
      _input.clear();
    });
    _store.save();
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('上下文已清空，提示词卡片都保留')));
  }

  bool _pinnedExpanded = false;

  /// 下一轮预计发送的 token 明细（顶栏胶囊与明细弹窗共用）。
  ({
    int system,
    int preset,
    int pinned,
    int home,
    int history,
    int draft,
    int images,
    int total
  }) get _tokenBreakdown {
    final conv = _store.active;
    final system = estimateTokens(aiSystemPrompt(
        useNl: _settings.aiUseNl,
        rules: _store.rules,
        tagLookup: _settings.aiTagLookup,
        autoGenerate: _settings.aiAutoGenerate,
        maxImagesEnabled: _settings.aiMaxImagesEnabled,
        maxImages: _settings.aiMaxImages,
        vision: _settings.aiVision,
        referenceLabels: [
          for (final r in conv.enabledReferences) '「${r.label}」（${r.typeLabel}）'
        ],
        referenceMode: conv.referenceMode));
    final preset = estimateTokens(
        buildAiTavernMessages(_tavern.active, useNl: _settings.aiUseNl)
            .pre
            .map((m) => m['content'] ?? '')
            .join('\n'));
    final presetPost = estimateTokens(
        buildAiTavernMessages(_tavern.active, useNl: _settings.aiUseNl)
            .post
            .map((m) => m['content'] ?? '')
            .join('\n'));
    final pinned = estimateTokens(conv.pinned);
    final home = estimateTokens(widget.homeContext);
    final history = aiHistoryMessages(conv)
        .fold(0, (sum, m) => sum + estimateTokens(m['content'] ?? ''));
    final draft = estimateTokens(_input.text);
    // 图片粗估：每张约 1000 tok（参考图每轮带、附图带最近的）。
    final imageCount = _settings.aiVision
        ? conv.enabledReferences.length.clamp(0, 4) + _pendingImages.length
        : 0;
    final images = imageCount * 1000;
    return (
      system: system,
      preset: preset + presetPost,
      pinned: pinned,
      home: home,
      history: history,
      draft: draft,
      images: images,
      total: system +
          preset +
          presetPost +
          pinned +
          home +
          history +
          draft +
          images,
    );
  }

  void _openTokenDetail() {
    final b = _tokenBreakdown;
    Widget row(String label, int v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Expanded(child: Text(label)),
            Text(tokenLabel(v).replaceAll(' tok', ''),
                style: TextStyle(color: AppColors.ink2)),
          ]),
        );
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('下一轮预计发送（粗估）',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink)),
            const SizedBox(height: 10),
            row('系统规则（启用 ${_store.rules.where((r) => r.enabled).length} 条）',
                b.system),
            row('SillyTavern 预设（${_tavern.active?.name ?? '未启用'}）', b.preset),
            row('钉住设定', b.pinned),
            row('主页当前提示词', b.home),
            row('对话历史（最近 20 条）', b.history),
            row('输入框草稿', b.draft),
            row('图片（参考图+待发附图，视觉粗估）', b.images),
            const Divider(),
            row('合计', b.total),
            const SizedBox(height: 6),
            Text('历史太长时可用「清空上下文」只保留卡片，钉住设定不受影响。',
                style: TextStyle(fontSize: 12, color: AppColors.ink3)),
          ]),
        ),
      ),
    );
  }

  /// 本窗口提示词清单：编号列出全部卡片，可填入/生成/导出。
  void _openCardList() {
    final cards = conversationCards(_store.active);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              title: Text('本窗口提示词清单（${cards.length} 组）',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('每个窗口清单严格隔离'),
              trailing: PopupMenuButton<String>(
                icon: const Icon(Icons.ios_share_outlined),
                tooltip: '导出清单',
                enabled: cards.isNotEmpty,
                onSelected: (v) async {
                  await Clipboard.setData(ClipboardData(
                      text: exportCardsText(cards,
                          numbered: v == 'numbered',
                          useNl: _settings.aiUseNl)));
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('清单已复制，可粘贴存成 TXT')));
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'numbered', child: Text('复制：带 #编号标题')),
                  PopupMenuItem(value: 'json', child: Text('复制：纯单行 JSON')),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: cards.isEmpty
                  ? const AppEmptyState(
                      icon: Icons.style_outlined,
                      title: '这个窗口还没有提示词卡片',
                      message: '让助手写一段提示词，卡片会出现在这里。',
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: cards.length,
                      itemBuilder: (_, i) {
                        final c = cards[i];
                        return ListTile(
                          leading: CircleAvatar(
                            radius: 14,
                            backgroundColor: AppColors.blue.withOpacity(0.12),
                            child: Text('${i + 1}',
                                style: TextStyle(
                                    fontSize: 12, color: AppColors.blue)),
                          ),
                          title: Text(
                              c.title.isEmpty ? '提示词 ${i + 1}' : c.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                          subtitle: Text(c.fillPromptFor(_settings.aiUseNl),
                              maxLines: 2, overflow: TextOverflow.ellipsis),
                          trailing:
                              Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                              icon: const Icon(Icons.copy_outlined, size: 18),
                              tooltip: '复制这组',
                              onPressed: () => Clipboard.setData(ClipboardData(
                                  text: c.copyText(_settings.aiUseNl))),
                            ),
                            IconButton(
                              icon: const Icon(Icons.play_arrow_outlined,
                                  size: 20),
                              tooltip: '填入并生成',
                              onPressed: () {
                                Navigator.pop(ctx);
                                _prepareCard(c);
                                widget.onApply(c, true);
                                Navigator.pop(context);
                              },
                            ),
                          ]),
                          onTap: () {
                            Navigator.pop(ctx);
                            _fillAndLocate(c);
                          },
                        );
                      },
                    ),
            ),
          ]),
        ),
      ),
    );
  }

  /// 流式阶段（学 Aaalice 智能体按阶段显示在做什么）。
  String get _streamStage {
    if (_streaming.startsWith('正在查标签词库')) return '查标签词库';
    if (_streaming.isEmpty) return '思考中';
    if (_streaming.contains('"prompts"') || _streaming.contains('"baseTag"')) {
      return '正在写提示词卡片';
    }
    if (_streaming.contains('"reply"')) return '正在组织说明';
    return '生成中';
  }

  String get _streamPreview {
    if (_streaming.startsWith('正在查标签词库')) return _streaming;
    if (_streaming.isEmpty) return '思考中…';
    // 流式中途是半截 JSON，只把 reply 字段已收到的部分露出来。
    final m =
        RegExp(r'"reply"\s*:\s*"((?:[^"\\]|\\.)*)').firstMatch(_streaming);
    if (m != null && m.group(1)!.isNotEmpty) {
      try {
        return jsonDecode('"${m.group(1)}"') as String;
      } catch (_) {
        return m.group(1)!;
      }
    }
    return '正在写提示词…（已收到 ${_streaming.length} 字）';
  }

  void _openConfig() {
    final baseC = TextEditingController(text: _settings.aiBaseUrl);
    final modelC = TextEditingController(text: _settings.aiModel);
    final keyC = TextEditingController();
    final searchC = TextEditingController();
    var thinking = _settings.aiThinking;
    var useNl = _settings.aiUseNl;
    var stream = _settings.aiStream;
    var temperature = _settings.aiTemperature;
    var models = <String>[];
    var fetching = false;
    var showKey = false;
    var status = '';
    var statusBad = false;
    _store.readKey().then((k) => keyC.text = k);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final shown = models
              .where((m) =>
                  searchC.text.trim().isEmpty ||
                  m.toLowerCase().contains(searchC.text.trim().toLowerCase()))
              .take(60)
              .toList();
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                  20, 16, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('AI 助手接口',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink)),
                    const SizedBox(height: 6),
                    Text('OpenAI 兼容接口（你的网关或任意中转）。密钥只存本机安全存储，不进设置文件。',
                        style:
                            TextStyle(fontSize: 12.5, color: AppColors.ink2)),
                    const SizedBox(height: 14),
                    TextField(
                      controller: baseC,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: const InputDecoration(
                          labelText: 'Base URL',
                          hintText: 'https://…/v1（粘完整接口地址也行）',
                          border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: keyC,
                      obscureText: !showKey,
                      autocorrect: false,
                      decoration: InputDecoration(
                          labelText: 'API Key',
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip: showKey ? '隐藏密钥' : '显示密钥',
                            icon: Icon(showKey
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined),
                            onPressed: () => setSheet(() => showKey = !showKey),
                          )),
                    ),
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(
                        child: TextField(
                          controller: modelC,
                          autocorrect: false,
                          decoration: const InputDecoration(
                              labelText: '模型名', border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor: AppColors.blue),
                        onPressed: fetching
                            ? null
                            : () async {
                                if (baseC.text.trim().isEmpty) {
                                  setSheet(() {
                                    status = '先填 Base URL。';
                                    statusBad = true;
                                  });
                                  return;
                                }
                                setSheet(() {
                                  fetching = true;
                                  status = '正在连接…';
                                  statusBad = false;
                                });
                                try {
                                  models = await _client.fetchModels(
                                      baseC.text, keyC.text.trim());
                                  status = '连接成功，共 ${models.length} 个模型，点一个填入。';
                                  statusBad = false;
                                } catch (e) {
                                  status = humanizeAiError(e);
                                  statusBad = true;
                                }
                                if (ctx.mounted) {
                                  setSheet(() => fetching = false);
                                }
                              },
                        child: Text(fetching ? '连接中…' : '测试/拉模型'),
                      ),
                    ]),
                    if (status.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(status,
                          style: TextStyle(
                              fontSize: 12.5,
                              color:
                                  statusBad ? AppColors.red : AppColors.blue)),
                    ],
                    if (models.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: searchC,
                        decoration: const InputDecoration(
                            hintText: '搜索模型',
                            prefixIcon: Icon(Icons.search, size: 18),
                            isDense: true,
                            border: OutlineInputBorder()),
                        onChanged: (_) => setSheet(() {}),
                      ),
                      const SizedBox(height: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 180),
                        child: SingleChildScrollView(
                          child: Wrap(spacing: 8, runSpacing: 8, children: [
                            for (final m in shown)
                              ChoiceChip(
                                label: Text(m,
                                    style: const TextStyle(fontSize: 12)),
                                selected: modelC.text == m,
                                onSelected: (_) =>
                                    setSheet(() => modelC.text = m),
                              ),
                            if (shown.isEmpty)
                              Text('没有匹配的模型',
                                  style: TextStyle(color: AppColors.ink2)),
                          ]),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Row(children: [
                      Text('接口预设',
                          style:
                              TextStyle(fontSize: 13, color: AppColors.ink2)),
                      const Spacer(),
                      TextButton.icon(
                        icon: const Icon(Icons.bookmark_add_outlined, size: 16),
                        label: const Text('存为预设'),
                        onPressed: () async {
                          final nameC = TextEditingController(
                              text: modelC.text.trim().isEmpty
                                  ? '我的接口'
                                  : modelC.text.trim());
                          final name = await showDialog<String>(
                            context: ctx,
                            builder: (dctx) => AlertDialog(
                              title: const Text('预设名字'),
                              content:
                                  TextField(controller: nameC, autofocus: true),
                              actions: [
                                TextButton(
                                    onPressed: () => Navigator.pop(dctx),
                                    child: const Text('取消')),
                                FilledButton(
                                    style: FilledButton.styleFrom(
                                        backgroundColor: AppColors.blue),
                                    onPressed: () =>
                                        Navigator.pop(dctx, nameC.text.trim()),
                                    child: const Text('保存')),
                              ],
                            ),
                          );
                          if (name == null || name.isEmpty) return;
                          final check =
                              AiAssistantClient.checkBase(baseC.text);
                          if (!check.ok) {
                            setSheet(() {
                              status = 'Base URL 不合规：${check.error}';
                              statusBad = true;
                            });
                            return;
                          }
                          if (!ctx.mounted ||
                              !await confirmInsecureAiBase(ctx, check)) {
                            return;
                          }
                          final preset = AiPreset(
                            id: '${DateTime.now().microsecondsSinceEpoch}',
                            name: name,
                            baseUrl: check.sanitized!,
                            model: modelC.text.trim(),
                            thinking: thinking,
                          );
                          _store.presets = [..._store.presets, preset];
                          await _store.writePresetKey(preset.id, keyC.text);
                          await _store.save();
                          if (ctx.mounted) setSheet(() {});
                        },
                      ),
                    ]),
                    if (_store.presets.isEmpty)
                      Text('把当前接口存成预设，之后一键切换（密钥单独安全存储）。',
                          style: TextStyle(fontSize: 12, color: AppColors.ink3))
                    else
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        for (final p in _store.presets)
                          InputChip(
                            label: Text(p.name,
                                style: const TextStyle(fontSize: 12)),
                            selected: baseC.text.trim() == p.baseUrl &&
                                modelC.text.trim() == p.model,
                            onPressed: () async {
                              baseC.text = p.baseUrl;
                              modelC.text = p.model;
                              thinking = p.thinking;
                              keyC.text = await _store.readPresetKey(p.id);
                              status = '已切到预设「${p.name}」，点保存生效。';
                              statusBad = false;
                              if (ctx.mounted) setSheet(() {});
                            },
                            onDeleted: () async {
                              _store.presets = [
                                for (final e in _store.presets)
                                  if (e.id != p.id) e
                              ];
                              await _store.writePresetKey(p.id, '');
                              await _store.save();
                              if (ctx.mounted) setSheet(() {});
                            },
                          ),
                      ]),
                    const SizedBox(height: 14),
                    Text('思考强度（接口不支持时自动降级）',
                        style: TextStyle(fontSize: 13, color: AppColors.ink2)),
                    const SizedBox(height: 6),
                    Wrap(spacing: 8, children: [
                      for (final t in const [
                        ('off', '关'),
                        ('low', '低'),
                        ('medium', '中'),
                        ('high', '高'),
                      ])
                        ChoiceChip(
                          label: Text(t.$2),
                          selected: thinking == t.$1,
                          onSelected: (_) => setSheet(() => thinking = t.$1),
                        ),
                    ]),
                    const SizedBox(height: 6),
                    Row(children: [
                      Text('发散度 ${temperature.toStringAsFixed(1)}',
                          style:
                              TextStyle(fontSize: 13, color: AppColors.ink2)),
                      Expanded(
                        child: Slider(
                          value: temperature,
                          min: 0,
                          max: 1.5,
                          divisions: 15,
                          activeColor: AppColors.blue,
                          onChanged: (v) => setSheet(() => temperature = v),
                        ),
                      ),
                    ]),
                    Text('低=更听话稳定，高=构图表情更多变。日常 0.7–0.9。',
                        style: TextStyle(fontSize: 12, color: AppColors.ink3)),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('流式输出'),
                      subtitle: const Text('边写边显示；接口不支持会自动降级整包'),
                      value: stream,
                      onChanged: (v) => setSheet(() => stream = v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('附带自然语言（nl）'),
                      subtitle: const Text('关掉则只要 tag，卡片填入也不带 nl'),
                      value: useNl,
                      onChanged: (v) => setSheet(() => useNl = v),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor: AppColors.blue),
                        onPressed: () async {
                          final check =
                              AiAssistantClient.checkBase(baseC.text);
                          if (baseC.text.trim().isNotEmpty && !check.ok) {
                            setSheet(() {
                              status = 'Base URL 不合规：${check.error}';
                              statusBad = true;
                            });
                            return;
                          }
                          if (!await confirmInsecureAiBase(ctx, check)) {
                            return;
                          }
                          if (!ctx.mounted) return;
                          _settings.aiBaseUrl = check.sanitized ?? '';
                          _settings.aiModel = modelC.text.trim();
                          _settings.aiThinking = thinking;
                          _settings.aiUseNl = useNl;
                          _settings.aiStream = stream;
                          _settings.aiTemperature = temperature;
                          await SettingsStore.instance.save();
                          await _store.writeKey(keyC.text);
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (mounted) setState(() {});
                        },
                        child: const Text('保存'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  String _timeLabel(int ts) {
    if (ts <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ts);
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    if (d.year == now.year && d.month == now.month && d.day == now.day) {
      return '${two(d.hour)}:${two(d.minute)}';
    }
    return '${d.month}/${d.day}';
  }

  void _openConversations() {
    final searchC = TextEditingController();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final q = searchC.text.trim();
          final list = [
            for (final c in _store.conversations)
              if (q.isEmpty ||
                  c.title.contains(q) ||
                  c.messages.any((m) => m.text.contains(q)))
                c
          ];
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.78),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                ListTile(
                  leading: Icon(Icons.add, color: AppColors.blue),
                  title: const Text('新建对话'),
                  subtitle: const Text('每个窗口上下文严格隔离'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _store.active.draft = _input.text;
                    setState(() {
                      _store.newConversation();
                      _input.clear();
                      _pendingImages.clear();
                    });
                  },
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: TextField(
                    controller: searchC,
                    decoration: const InputDecoration(
                        hintText: '搜索对话',
                        prefixIcon: Icon(Icons.search, size: 18),
                        isDense: true,
                        border: OutlineInputBorder()),
                    onChanged: (_) => setSheet(() {}),
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      if (list.isEmpty) const ListTile(title: Text('没有匹配的对话')),
                      for (final c in list)
                        ListTile(
                          leading: Icon(
                              c.id == _store.activeId
                                  ? Icons.chat_bubble
                                  : Icons.chat_bubble_outline,
                              color: AppColors.blue),
                          title: Row(children: [
                            Flexible(
                              child: Text(c.title,
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                            if (c.pinned.trim().isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: Icon(Icons.push_pin,
                                    size: 14, color: AppColors.orange),
                              ),
                          ]),
                          subtitle: Text(
                              '${c.messages.length} 条 · ${_timeLabel(c.updatedAt)} · ${c.preview}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                          trailing: PopupMenuButton<String>(
                            icon: const Icon(Icons.more_horiz),
                            onSelected: (v) async {
                              if (v == 'rename') {
                                Navigator.pop(ctx);
                                _renameConversation(c);
                              } else if (v == 'export') {
                                await Clipboard.setData(
                                    ClipboardData(text: _exportText(c)));
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(content: Text('对话已复制')));
                                }
                              } else if (v == 'delete') {
                                final ok = await showDialog<bool>(
                                  context: ctx,
                                  builder: (dctx) => AlertDialog(
                                    title: const Text('删除这个对话？'),
                                    content: Text('「${c.title}」的记录会被删掉。'),
                                    actions: [
                                      TextButton(
                                          onPressed: () =>
                                              Navigator.pop(dctx, false),
                                          child: const Text('取消')),
                                      FilledButton(
                                          style: FilledButton.styleFrom(
                                              backgroundColor: AppColors.red),
                                          onPressed: () =>
                                              Navigator.pop(dctx, true),
                                          child: const Text('删除')),
                                    ],
                                  ),
                                );
                                if (ok != true) return;
                                setState(() {
                                  _store.conversations.remove(c);
                                  if (_store.conversations.isEmpty) {
                                    _store.conversations.add(
                                        AiConversation(id: _store._newId()));
                                  }
                                  if (!_store.conversations
                                      .any((e) => e.id == _store.activeId)) {
                                    _store.activeId =
                                        _store.conversations.first.id;
                                    _input.text = _store.active.draft;
                                  }
                                });
                                _store.save();
                                if (ctx.mounted) setSheet(() {});
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                  value: 'rename', child: Text('重命名')),
                              PopupMenuItem(
                                  value: 'export', child: Text('复制全部')),
                              PopupMenuItem(value: 'delete', child: Text('删除')),
                            ],
                          ),
                          onTap: () {
                            Navigator.pop(ctx);
                            _switchTo(c);
                          },
                        ),
                    ],
                  ),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  String _exportText(AiConversation c) => [
        '# ${c.title}',
        if (c.pinned.trim().isNotEmpty) '钉住设定：${c.pinned}',
        for (final m in c.messages)
          '${m.role == 'user' ? '我' : '助手'}：${m.text}'
              '${m.cards.isEmpty ? '' : '\n${m.cards.map((e) => e.copyText(_settings.aiUseNl)).join('\n---\n')}'}',
      ].join('\n\n');

  void _renameConversation(AiConversation c) {
    final tc = TextEditingController(text: c.title);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名对话'),
        content: TextField(controller: tc, autofocus: true),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.blue),
            onPressed: () {
              if (tc.text.trim().isNotEmpty) {
                setState(() => c.title = tc.text.trim());
                _store.save();
              }
              Navigator.pop(ctx);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  void _openPinned() {
    final c = TextEditingController(text: _store.active.pinned);
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('钉住的设定'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: c,
              maxLines: 7,
              decoration: const InputDecoration(
                  hintText: '角色档案、固定画师串、偏好……每轮对话都会带上',
                  border: OutlineInputBorder()),
              onChanged: (_) => setDlg(() {}),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: Text('${c.text.length} 字',
                  style: TextStyle(fontSize: 12, color: AppColors.ink3)),
            ),
          ]),
          actions: [
            if (c.text.isNotEmpty)
              TextButton(
                  onPressed: () => setDlg(() => c.clear()),
                  child: const Text('清空')),
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.blue),
              onPressed: () {
                setState(() => _store.active.pinned = c.text.trim());
                _store.save();
                Navigator.pop(ctx);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(String label, String text, Color color) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: color.withOpacity(0.10),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Text(label,
                style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w700, color: color)),
          ),
          const Spacer(),
          InkWell(
            onTap: () {
              Clipboard.setData(ClipboardData(text: text));
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text('已复制$label')));
            },
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(Icons.copy_outlined, size: 15, color: AppColors.ink3),
            ),
          ),
        ]),
        SelectableText(text,
            style:
                TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.ink)),
      ]),
    );
  }

  /// 选图并拷贝进 App 文档目录（上传会压缩到 1536px，视觉与
  /// 精确参考都够用，也避免原图几 MB 撑爆请求）。返回副本路径。
  Future<List<String>> _pickAndCopyImages(String folder,
      {required int limit}) async {
    try {
      final picked = await ImagePicker().pickMultiImage(
        maxWidth: 1536,
        maxHeight: 1536,
        imageQuality: 88,
        limit: limit,
      );
      if (picked.isEmpty) return const [];
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/$folder');
      await dir.create(recursive: true);
      final out = <String>[];
      for (final x in picked.take(limit)) {
        final ext = x.path.contains('.')
            ? x.path.substring(x.path.lastIndexOf('.'))
            : '.jpg';
        final file = File(
            '${dir.path}/${DateTime.now().microsecondsSinceEpoch}_${out.length}$ext');
        await File(x.path).copy(file.path);
        out.add(file.path);
      }
      return out;
    } catch (e) {
      if (mounted) {
        showErrorToast(context, '选图失败：$e', next: '换一张图片再试');
      }
      return const [];
    }
  }

  /// 输入框旁图片按钮菜单：上传看图 / 添加参考图 / 管理参考图。
  Future<void> _openAttachMenu() async {
    final conv = _store.active;
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Icon(Icons.image_outlined, color: AppColors.blue),
            title: const Text('上传图片给 AI 看'),
            subtitle: Text(_settings.aiVision
                ? '随这条消息发送，AI 看图写/改提示词（最多 4 张）'
                : '视觉已关闭：图片只展示不发给模型，去助手设置可开启'),
            onTap: () => Navigator.pop(ctx, 'attach'),
          ),
          ListTile(
            leading: Icon(Icons.face_outlined, color: AppColors.blue),
            title: const Text('添加为参考图（固定外貌）'),
            subtitle: Text(conv.references.isEmpty
                ? '挂在本对话，跑连续图固定人物外貌'
                : '本对话已有 ${conv.references.length} 张，启用 ${conv.enabledReferences.length} 张'),
            onTap: () => Navigator.pop(ctx, 'reference'),
          ),
          ListTile(
            leading: Icon(Icons.tune_outlined, color: AppColors.blue),
            title: const Text('管理参考图'),
            subtitle: const Text('模式/类型/强度/启停/换图/改名'),
            onTap: () => Navigator.pop(ctx, 'manage'),
          ),
          const SizedBox(height: 10),
        ]),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'attach') {
      final paths = await _pickAndCopyImages('ai_uploads',
          limit: (4 - _pendingImages.length).clamp(1, 4));
      if (paths.isNotEmpty && mounted) {
        setState(() => _pendingImages.addAll(paths));
        _inputFocus.requestFocus();
      }
    } else if (choice == 'reference') {
      await _addReferences();
    } else if (choice == 'manage') {
      _openReferenceManager();
    }
  }

  Future<void> _addReferences() async {
    final conv = _store.active;
    final room = 8 - conv.references.length;
    if (room <= 0) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('参考图最多 8 张，先删掉不用的')));
      return;
    }
    final paths = await _pickAndCopyImages('ai_refs', limit: room);
    if (paths.isEmpty || !mounted) return;
    setState(() {
      for (final path in paths) {
        conv.references.add(AiReferenceImage(
          id: '${DateTime.now().microsecondsSinceEpoch}-${conv.references.length}',
          path: path,
          name: '参考图 ${conv.references.length + 1}',
        ));
      }
      conv.touch();
    });
    _store.save();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('已添加 ${paths.length} 张参考图，生成时固定外貌'
            '（精确参考每张另扣 5 Anlas，审核时会明示）')));
  }

  /// 把消息里的上传图设为参考图（拷贝一份，删消息不影响参考）。
  Future<void> _promoteToReference(String path) async {
    final conv = _store.active;
    if (conv.references.length >= 8) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('参考图最多 8 张，先删掉不用的')));
      return;
    }
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/ai_refs');
      await dir.create(recursive: true);
      final ext =
          path.contains('.') ? path.substring(path.lastIndexOf('.')) : '.jpg';
      final file =
          File('${dir.path}/${DateTime.now().microsecondsSinceEpoch}$ext');
      await File(path).copy(file.path);
      if (!mounted) return;
      setState(() {
        conv.references.add(AiReferenceImage(
          id: '${DateTime.now().microsecondsSinceEpoch}-${conv.references.length}',
          path: file.path,
          name: '参考图 ${conv.references.length + 1}',
        ));
        conv.touch();
      });
      _store.save();
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已设为参考图')));
    } catch (e) {
      if (mounted) {
        showErrorToast(context, '设置参考图失败：$e', next: '换一张图片再试');
      }
    }
  }

  /// 参考图管理：模式（精确参考/图生图）、总开关、每张的
  /// 启停/改名/换图/类型/强度/优先同款服装/删除。改动即存。
  void _openReferenceManager() {
    final conv = _store.active;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void changed() {
            conv.touch();
            _store.save();
            setSheet(() {});
            if (mounted) setState(() {});
          }

          final plan = conv.referencePlan();
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.88),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('参考图 · 固定人物外貌',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink)),
                    const SizedBox(height: 6),
                    Text(
                      '挂在本对话：每轮随对话带给 AI 认外貌，生成时走主页'
                      '精确参考/图生图。跑连续图时人物长相以参考图为准。',
                      style: TextStyle(fontSize: 12.5, color: AppColors.ink2),
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(
                            value: 'precise',
                            icon: Icon(Icons.face_outlined, size: 16),
                            label: Text('精确参考')),
                        ButtonSegment(
                            value: 'img2img',
                            icon: Icon(Icons.image_outlined, size: 16),
                            label: Text('图生图')),
                      ],
                      selected: {conv.referenceMode},
                      onSelectionChanged: (v) {
                        conv.referenceMode = v.first;
                        changed();
                      },
                    ),
                    const SizedBox(height: 6),
                    Text(
                      conv.referenceMode == 'img2img'
                          ? '图生图：用第一张启用的参考图作底图改，不走免费额度，'
                              '每张约扣 ${aiReferenceCostPerImage(mode: 'img2img', enabledCount: 1, img2imgStrength: conv.img2imgStrength)} Anlas。'
                          : '精确参考：基础生成走免费额度，每张参考图另扣 5 Anlas'
                              '（当前启用 ${conv.enabledReferences.length} 张，'
                              '每张图另扣 ${(plan?.costPerImage ?? 0)} Anlas）。',
                      style: TextStyle(fontSize: 12, color: AppColors.orange),
                    ),
                    if (conv.referenceMode == 'img2img')
                      Row(children: [
                        Text('图生图强度',
                            style:
                                TextStyle(fontSize: 13, color: AppColors.ink2)),
                        Expanded(
                          child: Slider(
                            value: conv.img2imgStrength,
                            min: 0.05,
                            max: 0.95,
                            divisions: 18,
                            label: conv.img2imgStrength.toStringAsFixed(2),
                            activeColor: AppColors.blue,
                            onChanged: (v) {
                              conv.img2imgStrength = v;
                              changed();
                            },
                          ),
                        ),
                        Text(conv.img2imgStrength.toStringAsFixed(2),
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.ink)),
                      ]),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('生成时默认用参考图',
                          style: TextStyle(fontSize: 14, color: AppColors.ink)),
                      subtitle: Text('关掉则卡片默认不用（AI 明说用时仍用，审核页也可改）',
                          style:
                              TextStyle(fontSize: 12, color: AppColors.ink2)),
                      value: conv.useReferences,
                      activeThumbColor: AppColors.blue,
                      onChanged: (v) {
                        conv.useReferences = v;
                        changed();
                      },
                    ),
                    Flexible(
                      child: conv.references.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 18),
                              child: Text(
                                  '还没有参考图，点下面添加人物图，'
                                  '之后每组连续图都按这张脸固定外貌。',
                                  style: TextStyle(
                                      fontSize: 13, color: AppColors.ink2)),
                            )
                          : ListView.builder(
                              shrinkWrap: true,
                              itemCount: conv.references.length,
                              itemBuilder: (_, i) =>
                                  _referenceTile(conv.references[i], changed),
                            ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                            backgroundColor: AppColors.blue),
                        onPressed: conv.references.length >= 8
                            ? null
                            : () async {
                                Navigator.pop(ctx);
                                await _addReferences();
                                if (mounted) _openReferenceManager();
                              },
                        icon: const Icon(Icons.add_photo_alternate_outlined,
                            size: 18),
                        label: Text(conv.references.length >= 8
                            ? '参考图已满 8 张'
                            : '添加参考图'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _referenceTile(AiReferenceImage r, VoidCallback changed) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      decoration: BoxDecoration(
        color: AppColors.fill,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          GestureDetector(
            onTap: () => _viewImage(r.path),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.chip),
              child: Image.file(File(r.path),
                  width: 44,
                  height: 56,
                  fit: BoxFit.cover,
                  cacheWidth: 132,
                  errorBuilder: (_, __, ___) => Container(
                      width: 44,
                      height: 56,
                      color: AppColors.fill2,
                      child: Icon(Icons.broken_image_outlined,
                          color: AppColors.ink3))),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(r.label,
                    style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink)),
                Text(
                    r.enabled
                        ? '${r.typeLabel} · 已启用'
                        : '${r.typeLabel} · 已停用（不发送不收费）',
                    style: TextStyle(fontSize: 12, color: AppColors.ink2)),
              ],
            ),
          ),
          Switch(
            value: r.enabled,
            activeThumbColor: AppColors.blue,
            onChanged: (v) {
              r.enabled = v;
              changed();
            },
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert, color: AppColors.ink2),
            onSelected: (v) async {
              final conv = _store.active;
              if (v == 'rename') {
                final c = TextEditingController(text: r.name);
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (dctx) => AlertDialog(
                    title: const Text('参考图名字'),
                    content: TextField(
                        controller: c,
                        autofocus: true,
                        decoration:
                            const InputDecoration(hintText: '如 凌霜正脸 / 服装参考')),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(dctx, false),
                          child: const Text('取消')),
                      FilledButton(
                          onPressed: () => Navigator.pop(dctx, true),
                          child: const Text('保存')),
                    ],
                  ),
                );
                if (ok == true) {
                  r.name = c.text.trim();
                  changed();
                }
              } else if (v == 'replace') {
                final paths = await _pickAndCopyImages('ai_refs', limit: 1);
                if (paths.isNotEmpty) {
                  r.path = paths.first;
                  changed();
                }
              } else if (v == 'delete') {
                conv.references.remove(r);
                changed();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'rename', child: Text('改名')),
              PopupMenuItem(value: 'replace', child: Text('换图')),
              PopupMenuItem(value: 'delete', child: Text('删除')),
            ],
          ),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 6, children: [
          for (final t in kAiReferenceTypes)
            ChoiceChip(
              label: Text(aiReferenceTypeLabel(t),
                  style: const TextStyle(fontSize: 12)),
              selected: r.type == t,
              onSelected: (_) {
                r.type = t;
                changed();
              },
            ),
        ]),
        Row(children: [
          Text('强度', style: TextStyle(fontSize: 13, color: AppColors.ink2)),
          Expanded(
            child: Slider(
              // 非线性：滑杆中点对应强度 1（与主页精确参考一致）。
              value:
                  r.strength <= 1 ? r.strength / 2 : 0.5 + (r.strength - 1) / 8,
              min: 0,
              max: 1,
              label: r.strength.toStringAsFixed(2),
              activeColor: AppColors.blue,
              onChanged: (v) {
                r.strength = v <= 0.5 ? v * 2 : 1 + (v - 0.5) * 8;
                changed();
              },
            ),
          ),
          Text(r.strength.toStringAsFixed(2),
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink)),
        ]),
        if (r.type == 'character' || r.type == 'character&style')
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text('优先同款服装',
                style: TextStyle(fontSize: 13, color: AppColors.ink)),
            value: r.preferOutfit,
            activeThumbColor: AppColors.blue,
            onChanged: (v) {
              r.preferOutfit = v;
              changed();
            },
          ),
      ]),
    );
  }

  void _viewImage(String path) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(AppSpace.edge),
        child: GestureDetector(
          onTap: () => Navigator.pop(ctx),
          child: Image.file(File(path), fit: BoxFit.contain),
        ),
      ),
    );
  }

  void _editCard(AiPromptCard card) {
    final titleC = TextEditingController(text: card.title);
    final baseC = TextEditingController(text: card.baseTag);
    final baseNlC = TextEditingController(text: card.baseNl);
    final negC = TextEditingController(text: card.negative);
    final widthC =
        TextEditingController(text: card.width > 0 ? '${card.width}' : '');
    final heightC =
        TextEditingController(text: card.height > 0 ? '${card.height}' : '');
    final countC = TextEditingController(text: '${card.count}');
    var useRef = resolveAiUseReference(
      cardUse: card.useReference,
      conversationUse: _store.active.useReferences,
      enabledCount: _store.active.enabledReferences.length,
    );
    final charCs = [
      for (final c in card.characters)
        (
          name: TextEditingController(text: c.name),
          tag: TextEditingController(text: c.tag),
          nl: TextEditingController(text: c.nl),
          uc: TextEditingController(text: c.uc),
          x: c.x,
          y: c.y,
        )
    ];
    Widget field(TextEditingController c, String label, {int lines = 3}) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: TextField(
            controller: c,
            maxLines: lines,
            decoration: InputDecoration(
                labelText: label, border: const OutlineInputBorder()),
          ),
        );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                20, 16, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
            child: SingleChildScrollView(
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('编辑提示词卡片',
                        style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink)),
                    const SizedBox(height: 12),
                    field(titleC, '标题', lines: 1),
                    field(baseC, 'Base 正面 tag'),
                    if (_settings.aiUseNl) field(baseNlC, 'Base 自然语言'),
                    field(negC, '负面'),
                    Row(children: [
                      Expanded(child: field(widthC, '宽（空=不改）', lines: 1)),
                      const SizedBox(width: 10),
                      Expanded(child: field(heightC, '高（空=不改）', lines: 1)),
                      const SizedBox(width: 10),
                      Expanded(child: field(countC, '张数', lines: 1)),
                    ]),
                    Text('分辨率只接受免费额度内尺寸（如 832×1216），超免费填入时不改并提示。',
                        style: TextStyle(fontSize: 12, color: AppColors.ink3)),
                    if (_store.active.enabledReferences.isNotEmpty)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('用参考图固定外貌',
                            style:
                                TextStyle(fontSize: 14, color: AppColors.ink)),
                        subtitle: Text(
                            _store.active.referenceMode == 'img2img'
                                ? '图生图模式，每张约扣 ${aiReferenceCostPerImage(mode: 'img2img', enabledCount: 1, img2imgStrength: _store.active.img2imgStrength)} Anlas'
                                : '精确参考 ${_store.active.enabledReferences.length} 张，每张另扣 ${_store.active.enabledReferences.length * 5} Anlas',
                            style:
                                TextStyle(fontSize: 12, color: AppColors.ink2)),
                        value: useRef,
                        activeThumbColor: AppColors.blue,
                        onChanged: (v) => setSheet(() => useRef = v),
                      ),
                    const SizedBox(height: 10),
                    for (var i = 0; i < charCs.length; i++) ...[
                      Text('角色 ${i + 1}',
                          style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: AppColors.blue)),
                      const SizedBox(height: 8),
                      field(charCs[i].name, '角色名', lines: 1),
                      field(charCs[i].tag, '角色 tag'),
                      if (_settings.aiUseNl) field(charCs[i].nl, '角色自然语言'),
                      field(charCs[i].uc, '角色负面', lines: 2),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor: AppColors.blue),
                        onPressed: () {
                          setState(() {
                            card.title = titleC.text.trim();
                            card.baseTag = baseC.text.trim();
                            card.baseNl = baseNlC.text.trim();
                            card.negative = negC.text.trim();
                            card.width = int.tryParse(widthC.text.trim()) ?? 0;
                            card.height =
                                int.tryParse(heightC.text.trim()) ?? 0;
                            if (card.width <= 0 || card.height <= 0) {
                              card.width = 0;
                              card.height = 0;
                            }
                            card.count = (int.tryParse(countC.text.trim()) ?? 1)
                                .clamp(1, 50);
                            card.useReference = useRef;
                            card.characters = [
                              for (final c in charCs)
                                (
                                  name: c.name.text.trim(),
                                  tag: c.tag.text.trim(),
                                  nl: c.nl.text.trim(),
                                  uc: c.uc.text.trim(),
                                  x: c.x,
                                  y: c.y,
                                )
                            ];
                          });
                          _store.save();
                          Navigator.pop(ctx);
                        },
                        child: const Text('保存修改'),
                      ),
                    ),
                  ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _card(AiPromptCard card) {
    final useNl = _settings.aiUseNl;
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(AppSpace.cardPad),
      decoration: BoxDecoration(
        color: AppColors.fill,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(card.title.isEmpty ? '提示词' : card.title,
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink)),
          ),
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 18),
            tooltip: '编辑卡片',
            visualDensity: VisualDensity.compact,
            onPressed: () => _editCard(card),
          ),
          IconButton(
            icon: const Icon(Icons.copy_outlined, size: 18),
            tooltip: '复制整组',
            visualDensity: VisualDensity.compact,
            onPressed: () {
              Clipboard.setData(ClipboardData(text: card.copyText(useNl)));
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('已复制整组')));
            },
          ),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(spacing: 6, children: [
            _capsule('Base 分区', () {}),
            if (card.characters.isNotEmpty)
              _capsule('角色 ${card.characters.length} 栏', () {}),
            if (card.negative.trim().isNotEmpty) _capsule('负面', () {}),
            if (useNl &&
                (card.baseNl.trim().isNotEmpty ||
                    card.characters.any((c) => c.nl.trim().isNotEmpty)))
              _capsule('含 nl', () {}),
            if (card.hasResolution)
              _capsule(
                  '${card.resolutionLabel}'
                  '${isAiFreeResolution(card.width, card.height) ? ' · 免费' : ' · 超免费不改'}',
                  () {}),
            if (card.count > 1) _capsule('${card.count} 张', () {}),
            if (_store.active.enabledReferences.isNotEmpty)
              _capsule(
                  resolveAiUseReference(
                          cardUse: card.useReference,
                          conversationUse: _store.active.useReferences,
                          enabledCount: _store.active.enabledReferences.length)
                      ? '参考图 · 固定外貌'
                      : '不用参考图',
                  _openReferenceManager),
            if (card.autoGenerate) _capsule('AI 生图 · 需审核', () {}),
          ]),
        ),
        _section('正面 · Base', card.fillPromptFor(useNl), AppColors.blue),
        for (final ch in card.characters) ...[
          _section(
              '${ch.name.isEmpty ? '角色' : ch.name}'
              '${(ch.x != 0.5 || ch.y != 0.5) ? ' · 位置 ${ch.x.toStringAsFixed(2)},${ch.y.toStringAsFixed(2)}' : ''}',
              card.characterText(ch, useNl),
              AppColors.blue),
          _section('角色负面 · uc', ch.uc, AppColors.red),
        ],
        _section('负面 · 全图', card.negative, AppColors.red),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: () => _fillAndLocate(card),
              child: const Text('填入提示词'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.blue),
              onPressed: () {
                if (card.autoGenerate && _settings.aiAutoGenerate) {
                  _reviewAutoGenerate([card]);
                } else {
                  _prepareCard(card);
                  widget.onApply(card, true);
                  Navigator.pop(context);
                }
              },
              child: Text(card.autoGenerate && _settings.aiAutoGenerate
                  ? '审核后生成'
                  : '填入并生成'),
            ),
          ),
        ]),
      ]),
    );
  }

  void _messageMenu(AiMessage m) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.copy_outlined),
            title: const Text('复制这条'),
            onTap: () {
              Clipboard.setData(ClipboardData(
                  text: m.cards.isEmpty
                      ? m.text
                      : '${m.text}\n${m.cards.map((c) => c.copyText(_settings.aiUseNl)).join('\n---\n')}'));
              Navigator.pop(ctx);
            },
          ),
          if (m.role == 'user')
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('改这句重发'),
              onTap: () {
                Navigator.pop(ctx);
                setState(() {
                  _input.text = m.text;
                  _pendingImages
                    ..clear()
                    ..addAll(m.images);
                });
                _input.selection =
                    TextSelection.collapsed(offset: _input.text.length);
                _inputFocus.requestFocus();
              },
            ),
          if (m.images.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.face_outlined),
              title: const Text('把上传图设为参考图'),
              subtitle: const Text('固定人物外貌，跑连续图用'),
              onTap: () async {
                Navigator.pop(ctx);
                for (final path in m.images) {
                  await _promoteToReference(path);
                }
              },
            ),
          if (m.role == 'assistant' && !m.error)
            ListTile(
              leading: const Icon(Icons.refresh),
              title: const Text('重新生成这条'),
              onTap: () {
                Navigator.pop(ctx);
                _retryLast();
              },
            ),
          ListTile(
            leading: Icon(Icons.delete_outline, color: AppColors.red),
            title: const Text('删除这条'),
            onTap: () {
              Navigator.pop(ctx);
              setState(() => _store.active.messages.remove(m));
              _store.save();
            },
          ),
        ]),
      ),
    );
  }

  Widget _capsule(String label, VoidCallback onTap) => Pressable(
        onTap: onTap,
        semanticLabel: label,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: AppColors.fill,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: AppColors.line),
          ),
          child: Text(label,
              style: TextStyle(fontSize: 12, color: AppColors.ink2)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final conv = _loading ? null : _store.active;
    final canSend =
        !_busy && (_input.text.trim().isNotEmpty || _pendingImages.isNotEmpty);
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        foregroundColor: AppColors.ink,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(conv?.title ?? 'AI 助手',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            if (_configured && conv != null)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                // 胶囊一行横滑 + 边缘渐隐，不再换行挤压标题；
                // token 低频放最后，滑到才看。
                child: FadeScrollRow(children: [
                  _capsule(_settings.aiModel, _openSettings),
                  _capsule(
                      '思考${const {
                        'off': '关',
                        'low': '低',
                        'medium': '中',
                        'high': '高'
                      }[_settings.aiThinking]}',
                      _openSettings),
                  _capsule(
                      '规则 ${_store.rules.where((r) => r.enabled).length}'
                      '/${_store.rules.length}',
                      _openRules),
                  _capsule(
                      _tavern.active == null
                          ? '预设 关'
                          : '预设 ${_tavern.active!.enabledCount}条',
                      _openTavernPresets),
                  _capsule(
                      conv.references.isEmpty
                          ? '参考图 无'
                          : '参考图 ${conv.enabledReferences.length}/${conv.references.length}',
                      _openReferenceManager),
                  _capsule(tokenLabel(_tokenBreakdown.total), _openTokenDetail),
                ]),
              ),
          ],
        ),
        actions: [
          IconButton(
              icon: Icon(
                  (conv?.pinned.trim().isNotEmpty ?? false)
                      ? Icons.push_pin
                      : Icons.push_pin_outlined,
                  color: (conv?.pinned.trim().isNotEmpty ?? false)
                      ? AppColors.orange
                      : null),
              tooltip: '钉住的设定',
              onPressed: _loading ? null : _openPinned),
          IconButton(
              icon: const Icon(Icons.list_alt_outlined),
              tooltip: '本窗口提示词清单',
              onPressed: _loading ? null : _openCardList),
          IconButton(
              icon: const Icon(Icons.forum_outlined),
              tooltip: '对话列表',
              onPressed: _loading ? null : _openConversations),
          IconButton(
              icon: const Icon(Icons.settings_outlined),
              tooltip: 'AI 助手设置',
              onPressed: _loading ? null : _openSettings),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              if (!_configured)
                MaterialBanner(
                  content: const Text('还没配置接口：填你的网关 Base URL、Key 和模型就能对话写提示词。'),
                  actions: [
                    TextButton(
                        onPressed: _openSettings, child: const Text('去配置')),
                  ],
                ),
              if (conv!.references.isNotEmpty)
                InkWell(
                  onTap: _openReferenceManager,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(16, 7, 16, 7),
                    color: AppColors.blue.withOpacity(0.08),
                    child: Row(children: [
                      Icon(Icons.face_outlined,
                          size: 15, color: AppColors.blue),
                      const SizedBox(width: 6),
                      for (final r in conv.references.take(4))
                        Padding(
                          padding: const EdgeInsets.only(right: 5),
                          child: Opacity(
                            opacity: r.enabled ? 1 : 0.35,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(AppRadius.xs),
                              child: Image.file(File(r.path),
                                  width: 24,
                                  height: 30,
                                  fit: BoxFit.cover,
                                  cacheWidth: 72,
                                  errorBuilder: (_, __, ___) =>
                                      const SizedBox(width: 24, height: 30)),
                            ),
                          ),
                        ),
                      Expanded(
                        child: Text(
                          '${conv.referenceMode == 'img2img' ? '图生图' : '精确参考'}'
                          ' · 启用 ${conv.enabledReferences.length} 张'
                          '${conv.useReferences ? ' · 生成固定外貌' : ' · 默认不用'}'
                          '，点按管理',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              TextStyle(fontSize: 12.5, color: AppColors.ink2),
                        ),
                      ),
                      Icon(Icons.chevron_right,
                          size: 16, color: AppColors.ink3),
                    ]),
                  ),
                ),
              if (conv.pinned.trim().isNotEmpty)
                InkWell(
                  onTap: () =>
                      setState(() => _pinnedExpanded = !_pinnedExpanded),
                  onLongPress: _openPinned,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    color: AppColors.orange.withOpacity(0.10),
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.push_pin,
                              size: 15, color: AppColors.orange),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _pinnedExpanded
                                  ? conv.pinned
                                  : '已钉住（${conv.pinned.length} 字）· 每轮永久带上，长按编辑',
                              maxLines: _pinnedExpanded ? null : 1,
                              overflow: _pinnedExpanded
                                  ? null
                                  : TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 12.5, color: AppColors.ink2),
                            ),
                          ),
                          Icon(
                              _pinnedExpanded
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              size: 16,
                              color: AppColors.ink3),
                        ]),
                  ),
                ),
              Expanded(
                child: conv.messages.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 52,
                                height: 52,
                                decoration: BoxDecoration(
                                  color: AppColors.blue.withOpacity(0.10),
                                  borderRadius:
                                      BorderRadius.circular(AppRadius.xl),
                                ),
                                child: Icon(Icons.auto_awesome_outlined,
                                    size: 26, color: AppColors.blue),
                              ),
                              const SizedBox(height: 14),
                              Text(
                                '描述你想要的画面，或上传图片让我看图写；添加参考图后跑连续图能固定人物外貌。',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 14,
                                    height: 1.6,
                                    color: AppColors.ink2),
                              ),
                              const SizedBox(height: 16),
                              Wrap(
                                alignment: WrapAlignment.center,
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final q in _quickPrompts)
                                    ActionChip(
                                      label: Text(q,
                                          style: const TextStyle(fontSize: 12)),
                                      onPressed: _busy ? null : () => _send(q),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        itemCount: conv.messages.length + (_busy ? 1 : 0),
                        itemBuilder: (ctx, i) {
                          if (i == conv.messages.length) {
                            return Align(
                              alignment: Alignment.centerLeft,
                              child: Container(
                                constraints: BoxConstraints(
                                    maxWidth:
                                        MediaQuery.of(ctx).size.width * 0.92),
                                margin: const EdgeInsets.only(bottom: 12),
                                padding:
                                    const EdgeInsets.fromLTRB(14, 10, 14, 10),
                                decoration: BoxDecoration(
                                  color: AppColors.cardSolid,
                                  borderRadius:
                                      BorderRadius.circular(AppRadius.cardXl),
                                  border: Border.all(color: AppColors.line),
                                ),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(children: [
                                        SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: AppColors.blue),
                                        ),
                                        const SizedBox(width: 10),
                                        Text(
                                            _elapsed > 2
                                                ? '$_streamStage · ${_elapsed}s'
                                                : '$_streamStage…',
                                            style: TextStyle(
                                                color: AppColors.ink2)),
                                        const Spacer(),
                                        TextButton(
                                          onPressed: _stop,
                                          child: const Text('停止'),
                                        ),
                                      ]),
                                      const SizedBox(height: 4),
                                      Text(_streamPreview,
                                          style: TextStyle(
                                              fontSize: 14,
                                              height: 1.5,
                                              color: AppColors.ink)),
                                    ]),
                              ),
                            );
                          }
                          final m = conv.messages[i];
                          final mine = m.role == 'user';
                          final isLast = i == conv.messages.length - 1;
                          final bubble = Align(
                            alignment: mine
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: GestureDetector(
                              onLongPress: () => _messageMenu(m),
                              child: Container(
                                constraints: BoxConstraints(
                                    maxWidth:
                                        MediaQuery.of(ctx).size.width * 0.92),
                                margin: const EdgeInsets.only(bottom: 12),
                                padding:
                                    const EdgeInsets.fromLTRB(14, 10, 14, 10),
                                decoration: BoxDecoration(
                                  color: mine
                                      ? AppColors.blue.withOpacity(0.12)
                                      : AppColors.cardSolid,
                                  borderRadius:
                                      BorderRadius.circular(AppRadius.cardXl),
                                  border: Border.all(
                                      color: m.error
                                          ? AppColors.red.withOpacity(0.45)
                                          : AppColors.line),
                                ),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (m.images.isNotEmpty)
                                        Padding(
                                          padding: EdgeInsets.only(
                                              bottom: m.text.isEmpty ? 0 : 8),
                                          child: Wrap(
                                              spacing: 8,
                                              runSpacing: 8,
                                              children: [
                                                for (final path in m.images)
                                                  GestureDetector(
                                                    onTap: () =>
                                                        _viewImage(path),
                                                    child: ClipRRect(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              12),
                                                      child: Image.file(
                                                          File(path),
                                                          width: 110,
                                                          height: 140,
                                                          fit: BoxFit.cover,
                                                          cacheWidth: 330,
                                                          errorBuilder: (_, __,
                                                                  ___) =>
                                                              Container(
                                                                  width: 110,
                                                                  height: 140,
                                                                  color:
                                                                      AppColors
                                                                          .fill2,
                                                                  child: Icon(
                                                                      Icons
                                                                          .broken_image_outlined,
                                                                      color: AppColors
                                                                          .ink3))),
                                                    ),
                                                  ),
                                              ]),
                                        ),
                                      if (m.text.isNotEmpty)
                                        SelectableText(m.text,
                                            style: TextStyle(
                                                fontSize: 14,
                                                height: 1.5,
                                                color: m.error
                                                    ? AppColors.red
                                                    : AppColors.ink)),
                                      if (m.tagLookups.isNotEmpty)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(top: 6),
                                          child: Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Icon(Icons.sell_outlined,
                                                    size: 13,
                                                    color: AppColors.ink3),
                                                const SizedBox(width: 4),
                                                Expanded(
                                                  child: Text(
                                                      '已查标签词库：${m.tagLookups.join('、')}',
                                                      style: TextStyle(
                                                          fontSize: 12,
                                                          color:
                                                              AppColors.ink3)),
                                                ),
                                              ]),
                                        ),
                                      if (m.visionFallback)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(top: 6),
                                          child: Text(
                                              '当前模型不支持看图，本轮已去掉图片用文字回答；换视觉模型可看图。',
                                              style: TextStyle(
                                                  fontSize: 12,
                                                  color: AppColors.orange)),
                                        ),
                                      for (final card in m.cards) _card(card),
                                      // 失败卡片任意位置可重试（P1-7）；
                                      // 重新生成只给最后一条助手回复。
                                      if (!_busy &&
                                          (m.error ||
                                              (isLast &&
                                                  m.role == 'assistant')) &&
                                          conv.messages
                                              .any((e) => e.role == 'user'))
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(top: 6),
                                          child: TextButton.icon(
                                            onPressed: m.error
                                                ? () => _retryError(m)
                                                : _retryLast,
                                            icon: const Icon(Icons.refresh,
                                                size: 16),
                                            label: Text(
                                                m.error ? '重试上一句' : '重新生成'),
                                          ),
                                        ),
                                    ]),
                              ),
                            ),
                          );
                          if (i == conv.contextStart && conv.contextStart > 0) {
                            return Column(children: [
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 10),
                                child: Row(children: [
                                  const Expanded(child: Divider()),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10),
                                    child: Text('上下文已清空 · 以上不发给模型',
                                        style: TextStyle(
                                            fontSize: 12,
                                            color: AppColors.ink3)),
                                  ),
                                  const Expanded(child: Divider()),
                                ]),
                              ),
                              bubble,
                            ]);
                          }
                          return bubble;
                        },
                      ),
              ),
              if (_configured && conv.messages.isNotEmpty)
                SizedBox(
                  height: 40,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    children: [
                      for (final a in <(String, IconData, String)>[
                        (
                          '下一组',
                          Icons.skip_next_outlined,
                          '下一组：同一角色与设定，换构图、镜头和表情再写一组，不要和上一组雷同。'
                        ),
                        (
                          '换构图',
                          Icons.crop_rotate_outlined,
                          '把上一组换个构图和镜头角度重写，其余身份锁与服装状态不变。'
                        ),
                        (
                          '加强表情',
                          Icons.face_outlined,
                          '把上一组的表情强度升一档：表情栈、生理细节和视线都加强，其余不动。'
                        ),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ActionChip(
                            avatar: Icon(a.$2, size: 15),
                            label: Text(a.$1,
                                style: const TextStyle(fontSize: 12)),
                            onPressed: _busy ? null : () => _send(a.$3),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ActionChip(
                          avatar: const Icon(Icons.casino_outlined, size: 15),
                          label: const Text('随机灵感',
                              style: TextStyle(fontSize: 12)),
                          onPressed: _busy
                              ? null
                              : () => _send(randomInspiration(
                                  DateTime.now().microsecondsSinceEpoch)),
                        ),
                      ),
                      ActionChip(
                        avatar:
                            const Icon(Icons.layers_clear_outlined, size: 15),
                        label:
                            const Text('清空上下文', style: TextStyle(fontSize: 12)),
                        onPressed: _busy ? null : _clearContext,
                      ),
                    ],
                  ),
                ),
              if (_pendingImages.isNotEmpty)
                SizedBox(
                  height: 76,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
                    children: [
                      for (var i = 0; i < _pendingImages.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Stack(children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(AppRadius.md),
                              child: Image.file(File(_pendingImages[i]),
                                  width: 54,
                                  height: 68,
                                  fit: BoxFit.cover,
                                  cacheWidth: 162),
                            ),
                            Positioned(
                              top: 2,
                              right: 2,
                              child: GestureDetector(
                                onTap: () =>
                                    setState(() => _pendingImages.removeAt(i)),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: Colors.black.withOpacity(0.55),
                                    shape: BoxShape.circle,
                                  ),
                                  padding: const EdgeInsets.all(3),
                                  child: const Icon(Icons.close,
                                      size: 13, color: Colors.white),
                                ),
                              ),
                            ),
                          ]),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(top: 22),
                        child: Text(
                            _settings.aiVision ? '随这条消息发给 AI 看' : '视觉已关闭，不发给模型',
                            style:
                                TextStyle(fontSize: 12, color: AppColors.ink3)),
                      ),
                    ],
                  ),
                ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        IconButton(
                          icon: Icon(Icons.add_photo_alternate_outlined,
                              color: AppColors.blue),
                          tooltip: '上传图片 / 参考图',
                          onPressed: _busy ? null : _openAttachMenu,
                        ),
                        Expanded(
                          child: TextField(
                            controller: _input,
                            focusNode: _inputFocus,
                            minLines: 1,
                            maxLines: 5,
                            textInputAction: TextInputAction.newline,
                            decoration: InputDecoration(
                              hintText: _configured
                                  ? '描述画面、上传图片，或让它改上一组…'
                                  : '先配置接口再开始',
                              filled: true,
                              fillColor: AppColors.fill,
                              border: OutlineInputBorder(
                                borderRadius:
                                    BorderRadius.circular(AppRadius.float),
                                borderSide: BorderSide.none,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 12),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor:
                                _busy ? AppColors.red : AppColors.blue,
                            disabledBackgroundColor: AppColors.fill2,
                            shape: const CircleBorder(),
                            padding: const EdgeInsets.all(AppSpace.cardPad),
                          ),
                          onPressed: _busy
                              ? _stop
                              : (canSend || !_configured
                                  ? () => _send()
                                  : null),
                          child: Icon(_busy ? Icons.stop : Icons.arrow_upward,
                              size: 20),
                        ),
                      ]),
                ),
              ),
            ]),
    );
  }
}
