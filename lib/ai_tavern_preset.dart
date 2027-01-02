import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';
import 'json_file_store.dart';
import 'theme.dart';

/// SillyTavern 风格预设在水苍玉里的适配层。
///
/// 这里管理的是“条目 + 顺序 + 角色 + 资料槽位 + 采样参数”，不是酒馆
/// 前端本身：导入时只读取 prompts / prompt_order 与采样字段，扩展里的
/// JavaScript、正则替换、酒馆助手脚本一律不执行、不保存。内置版是按
/// 水苍玉“对话产出 NovelAI 提示词卡片”的工作流重新设计的适配版，
/// 不把原预设的脚本、噪声块和酒馆专用传输层塞进客户端。
String _ts(Object? v) => v is String ? v : (v == null ? '' : '$v');
double _td(Object? v, double fallback) {
  final n = v is num ? v.toDouble() : double.tryParse(_ts(v));
  return (n == null || n.isNaN || n.isInfinite) ? fallback : n;
}

int _ti(Object? v, int fallback) {
  final n = v is num ? v.toInt() : int.tryParse(_ts(v));
  return n ?? fallback;
}

String _newPresetId(String prefix) =>
    '$prefix-${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(99999)}';

class AiTavernEntry {
  String id;
  String name;
  String content;
  String role; // system / user / assistant
  String group;
  bool enabled;
  String marker; // personaDescription / charDescription / chatHistory 等
  bool builtin;
  // SillyTavern injection 语义（P1-7）：position 0=相对顺序，
  // 1=in-chat 按 depth 注入历史。导入保留、导出写回，不再丢弃。
  int injectionPosition;
  int injectionDepth;
  int injectionOrder;
  bool forbidOverrides;

  AiTavernEntry({
    required this.id,
    required this.name,
    this.content = '',
    this.role = 'system',
    this.group = '未分组',
    this.enabled = true,
    this.marker = '',
    this.builtin = false,
    this.injectionPosition = 0,
    this.injectionDepth = 4,
    this.injectionOrder = 100,
    this.forbidOverrides = false,
  });

  bool get isMarker => marker.isNotEmpty;

  AiTavernEntry copy({String? id, bool? builtin}) => AiTavernEntry(
        id: id ?? this.id,
        name: name,
        content: content,
        role: role,
        group: group,
        enabled: enabled,
        marker: marker,
        builtin: builtin ?? this.builtin,
        injectionPosition: injectionPosition,
        injectionDepth: injectionDepth,
        injectionOrder: injectionOrder,
        forbidOverrides: forbidOverrides,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'content': content,
        'role': role,
        'group': group,
        'enabled': enabled,
        'marker': marker,
        'builtin': builtin,
        'injectionPosition': injectionPosition,
        'injectionDepth': injectionDepth,
        'injectionOrder': injectionOrder,
        'forbidOverrides': forbidOverrides,
      };

  factory AiTavernEntry.fromJson(Map<dynamic, dynamic> j) => AiTavernEntry(
        id: _ts(j['id']),
        name: _ts(j['name']).isEmpty ? '未命名条目' : _ts(j['name']),
        content: _ts(j['content']),
        role: const ['system', 'user', 'assistant'].contains(j['role'])
            ? _ts(j['role'])
            : 'system',
        group: _ts(j['group']).isEmpty ? '未分组' : _ts(j['group']),
        enabled: j['enabled'] != false,
        marker: _ts(j['marker']),
        builtin: j['builtin'] == true,
        injectionPosition: _ti(j['injectionPosition'], 0),
        injectionDepth: _ti(j['injectionDepth'], 4),
        injectionOrder: _ti(j['injectionOrder'], 100),
        forbidOverrides: j['forbidOverrides'] == true,
      );
}

class AiTavernPreset {
  String id;
  String name;
  String description;
  bool builtin;
  String source;
  List<AiTavernEntry> entries;

  // 资料槽位：对应 SillyTavern 的 persona / character / scenario 等 marker。
  String userName;
  String charName;
  String persona;
  String character;
  String personality;
  String scenario;
  String worldInfoBefore;
  String worldInfoAfter;
  String dialogueExamples;

  // 采样参数。useSampling 关闭时完全沿用 AI 助手原有接口设置。
  bool useSampling;
  double temperature;
  double topP;
  double frequencyPenalty;
  double presencePenalty;
  int maxTokens; // 0 = 不发送
  String reasoningEffort; // off / low / medium / high
  bool stream;
  int updatedAt;

  AiTavernPreset({
    required this.id,
    required this.name,
    this.description = '',
    this.builtin = false,
    this.source = '',
    List<AiTavernEntry>? entries,
    this.userName = '用户',
    this.charName = '角色',
    this.persona = '',
    this.character = '',
    this.personality = '',
    this.scenario = '',
    this.worldInfoBefore = '',
    this.worldInfoAfter = '',
    this.dialogueExamples = '',
    this.useSampling = true,
    this.temperature = 0.9,
    this.topP = 0.95,
    this.frequencyPenalty = 0,
    this.presencePenalty = 0,
    this.maxTokens = 0,
    this.reasoningEffort = 'high',
    this.stream = true,
    int? updatedAt,
  })  : entries = entries ?? [],
        updatedAt = updatedAt ?? DateTime.now().millisecondsSinceEpoch;

  int get enabledCount => entries.where((e) => e.enabled).length;
  int get enabledChars => entries
      .where((e) => e.enabled)
      .fold(0, (sum, e) => sum + e.content.length);

  AiTavernPreset copy({String? id, String? name, bool? builtin}) {
    return AiTavernPreset(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description,
      builtin: builtin ?? this.builtin,
      source: source,
      entries: [
        for (final e in entries)
          e.copy(
              id: id == null ? e.id : _newPresetId('entry'),
              builtin: builtin ?? e.builtin)
      ],
      userName: userName,
      charName: charName,
      persona: persona,
      character: character,
      personality: personality,
      scenario: scenario,
      worldInfoBefore: worldInfoBefore,
      worldInfoAfter: worldInfoAfter,
      dialogueExamples: dialogueExamples,
      useSampling: useSampling,
      temperature: temperature,
      topP: topP,
      frequencyPenalty: frequencyPenalty,
      presencePenalty: presencePenalty,
      maxTokens: maxTokens,
      reasoningEffort: reasoningEffort,
      stream: stream,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'builtin': builtin,
        'source': source,
        'entries': [for (final e in entries) e.toJson()],
        'userName': userName,
        'charName': charName,
        'persona': persona,
        'character': character,
        'personality': personality,
        'scenario': scenario,
        'worldInfoBefore': worldInfoBefore,
        'worldInfoAfter': worldInfoAfter,
        'dialogueExamples': dialogueExamples,
        'useSampling': useSampling,
        'temperature': temperature,
        'topP': topP,
        'frequencyPenalty': frequencyPenalty,
        'presencePenalty': presencePenalty,
        'maxTokens': maxTokens,
        'reasoningEffort': reasoningEffort,
        'stream': stream,
        'updatedAt': updatedAt,
      };

  factory AiTavernPreset.fromJson(Map<dynamic, dynamic> j) {
    return AiTavernPreset(
      id: _ts(j['id']),
      name: _ts(j['name']).isEmpty ? '未命名预设' : _ts(j['name']),
      description: _ts(j['description']),
      builtin: j['builtin'] == true,
      source: _ts(j['source']),
      entries: [
        for (final e
            in (j['entries'] is List ? j['entries'] as List : const []))
          if (e is Map && _ts(e['id']).isNotEmpty) AiTavernEntry.fromJson(e)
      ],
      userName: _ts(j['userName']).isEmpty ? '用户' : _ts(j['userName']),
      charName: _ts(j['charName']).isEmpty ? '角色' : _ts(j['charName']),
      persona: _ts(j['persona']),
      character: _ts(j['character']),
      personality: _ts(j['personality']),
      scenario: _ts(j['scenario']),
      worldInfoBefore: _ts(j['worldInfoBefore']),
      worldInfoAfter: _ts(j['worldInfoAfter']),
      dialogueExamples: _ts(j['dialogueExamples']),
      useSampling: j['useSampling'] != false,
      temperature: _td(j['temperature'], 0.9).clamp(0, 2).toDouble(),
      topP: _td(j['topP'], 0.95).clamp(0, 1).toDouble(),
      frequencyPenalty: _td(j['frequencyPenalty'], 0).clamp(-2, 2).toDouble(),
      presencePenalty: _td(j['presencePenalty'], 0).clamp(-2, 2).toDouble(),
      maxTokens: _ti(j['maxTokens'], 0).clamp(0, 200000).toInt(),
      reasoningEffort:
          const ['off', 'low', 'medium', 'high'].contains(j['reasoningEffort'])
              ? _ts(j['reasoningEffort'])
              : 'high',
      stream: j['stream'] != false,
      updatedAt: _ti(j['updatedAt'], 0),
    );
  }

  /// 导出成 SillyTavern 能认的预设 JSON。只导出条目、顺序与采样，
  /// 不导出任何脚本/正则扩展。
  Map<String, dynamic> toSillyTavernJson() => {
        'temperature': temperature,
        'frequency_penalty': frequencyPenalty,
        'presence_penalty': presencePenalty,
        'top_p': topP,
        'top_k': 0,
        'openai_max_tokens': maxTokens,
        'stream_openai': stream,
        'reasoning_effort': reasoningEffort == 'off' ? 'auto' : reasoningEffort,
        'prompts': [
          for (final e in entries)
            {
              'identifier': e.id,
              'name': e.name,
              'role': e.role,
              'content': e.content,
              'enabled': e.enabled,
              'marker': e.isMarker,
              'system_prompt': e.role == 'system',
              'injection_position': e.injectionPosition,
              'injection_depth': e.injectionDepth,
              'injection_order': e.injectionOrder,
              'forbid_overrides': e.forbidOverrides,
            }
        ],
        'prompt_order': [
          {
            'character_id': 100001,
            'order': [
              for (final e in entries)
                {'identifier': e.id, 'enabled': e.enabled}
            ],
          }
        ],
        'extensions': <String, dynamic>{},
      };
}

AiTavernEntry _be(String id, String name, String group, String content,
        {bool enabled = true, String role = 'system', String marker = ''}) =>
    AiTavernEntry(
      id: id,
      name: name,
      group: group,
      content: content,
      enabled: enabled,
      role: role,
      marker: marker,
      builtin: true,
    );

/// 内置适配版：保留 SillyTavern 预设最有用的“模块化条目”骨架，
/// 把酒馆续写目标改成水苍玉的单帧画面设计：先定事实、人物、局势、
/// 视角与文风，再落到 Base / 角色分栏卡片。互斥选项默认只开一组，
/// 其余在管理页一键切换。
AiTavernPreset builtinAiTavernPreset() {
  return AiTavernPreset(
    id: 'builtin-tavern-adapted',
    name: 'SillyTavern 场景预设（水苍玉适配版）',
    description: '模块化场景设计预设：人物、局势、视角、文风、修辞、亲密与规划检查分条管理，'
        '最后服从水苍玉的 NovelAI 卡片输出合同。酒馆脚本、正则与传输层不内置。',
    builtin: true,
    source: '水苍玉内置适配',
    temperature: 0.9,
    topP: 0.95,
    reasoningEffort: 'high',
    stream: true,
    entries: [
      _be(
          'adapted-contract',
          '适配总则',
          '总则',
          '你先把用户要求理解成一个可拍下来的瞬间，再写 NovelAI 提示词卡片。'
              '场景设计服务于画面：谁在场、在哪里、正在发生什么、镜头从哪看、'
              '情绪停在哪一秒，都要能落到构图、动作、表情、服装状态与光影上。'
              '不要把整段剧情塞进一张图；只选最有张力的一帧。'),
      _be(
          'fact-ledger',
          '事实账本',
          '总则',
          '分开记录永久事实、当前状态与单帧反应。身份、体型、发色瞳色、'
              '妆容、标志性服饰属于永久事实，不因换构图而漂移；汗、泪、衣物凌乱、'
              '伤痕、液体与姿势属于当前状态，只能按事件进程推进，不能无故恢复默认，'
              '也不能凭空跳到终局。'),
      _be(
          'character-agency',
          '人物独立性',
          '人物',
          '角色不是迎合用户的道具。她有自己的目标、羞耻心、判断与拒绝方式；'
              '亲近或失态必须有前因与过程。不要把所有角色写成同一种顺从、'
              '发情或霸总模板，也不要让角色无条件崇拜用户。'),
      _be(
          'knowledge-boundary',
          '知识边界',
          '人物',
          '角色只知道她在设定与当前场景里能知道的事。不要全知，不要提前说破'
              '用户没给出的秘密；同人角色只用其作品中稳定的身份与性格锚点，'
              '不编造关键经历。'),
      _be(
          'grounded-emotion',
          '情绪有因',
          '人物',
          '表情强度跟着事件走：先有刺激、误解、靠近、失衡或决断，再有脸红、'
              '喘息、泪光、躲闪或失神。不要一开场就把生理反应拉满，也不要在高强度'
              '时刻突然恢复平静。'),
      _be(
          'anti-stereotype',
          '反刻板',
          '人物',
          '同一职业、年龄或体型不等于同一性格。用具体动作、视线、手部小动作、'
              '衣物细节与环境互动区分人物，少贴空泛标签。成熟、清冷、温柔、强势'
              '都要写成看得见的行为。'),
      _be(
          'fortune-balanced',
          '局势 · 平衡阻力',
          '局势',
          '画面里保留一点真实阻力：距离、误会、身份压力、环境干扰或未说出口的话，'
              '让亲近与冲突都有来由；同时给一个可抓住的助力，如共同目标、'
              '偶然靠近、物件或光线变化。不要全程顺风，也不要无意义虐待。'),
      _be(
          'fortune-hostile',
          '局势 · 高阻力',
          '局势',
          '把外部压力抬高：围观、追赶、身份暴露、时间限制或关系对立压到画面里，'
              '角色的动作与表情必须回应这份压力。',
          enabled: false),
      _be(
          'fortune-favored',
          '局势 · 顺风',
          '局势',
          '环境与关系都站在角色这边，重点放在放松、默契、被照顾与情绪落点，'
              '不要硬加冲突。',
          enabled: false),
      _be(
          'pace-slow',
          '推进 · 慢',
          '局势',
          '只推进一小步：一次对视、一次靠近、一次衣料摩擦或一句话没说完。'
              '把细节写足，不急着跳到结果。'),
      _be('pace-normal', '推进 · 中', '局势', '推进一个完整动作节拍：起因、动作、反应在同一帧里互相咬合。',
          enabled: false),
      _be('pace-fast', '推进 · 快', '局势', '直接落在冲突或亲密的高点，但仍保留能看懂前因的道具、姿势与表情线索。',
          enabled: false),
      _be(
          'ending-still',
          '结尾停点',
          '局势',
          'reply 不要用空泛反问收尾。用一句具体说明点明选了哪一帧、'
              '为什么这样构图即可；除非用户要选项，不要替用户决定下一步。'),
      _be(
          'interaction-boundary',
          '互动边界',
          '互动',
          '默认不替用户写台词、心理和决定。用户以 POV 出现时，只写镜头、'
              '手部或局部互动，不画用户全身，不把用户写成另一个角色。'),
      _be('interaction-write-user', '互动 · 可代写用户', '互动',
          '允许补写用户的动作与台词，但要与用户已给出的语气和立场一致。',
          enabled: false),
      _be(
          'pov-third',
          '视角 · 第三人称画面',
          '视角',
          '以第三人称画面组织构图：先定景别与机位，再定人物站位、视线方向、'
              '前景遮挡与背景层次。视线、头部朝向与镜头关系必须一致。'),
      _be(
          'pov-first',
          '视角 · 第一人称 POV',
          '视角',
          '以用户第一人称镜头组织画面，强调近距离、透视与手部互动；'
              '角色视线朝向镜头，景别包含核心接触点。',
          enabled: false),
      _be(
          'pov-omniscient',
          '视角 · 全景叙事',
          '视角',
          '用更远的机位交代空间关系与多人站位，人物表情仍要可读，'
              '不要把画面写成没有焦点的群像。',
          enabled: false),
      _be(
          'inner-expression',
          '心声落到表情',
          '心声',
          '内心活动不直接写进 tag，而要翻译成眼神、嘴唇、眉毛、呼吸、'
              '手部紧张与身体朝向。矛盾感来自表情与动作不一致，而不是堆形容词。'),
      _be(
          'length-card',
          '篇幅与说明',
          '篇幅',
          'reply 简短说明构图与取舍；真正的细节放进卡片的 Base、角色栏与 nl。'
              '用户要多组时，每组换镜头、动作节拍或情绪落点，不只换同义词。'),
      _be(
          'style-light-novel',
          '文风 · 日系轻小说',
          '文风',
          '画面说明轻盈、具体、带一点日常感；nl 用清楚的动作与环境细节，'
              '不堆华丽辞藻。tag 仍以真实 Danbooru 标签为准。'),
      _be('style-xianxia', '文风 · 仙侠', '文风',
          '强调衣袂、云气、山门、法器与清冷距离感；亲密或失态与身份体面形成反差。',
          enabled: false),
      _be('style-urban', '文风 · 都市', '文风', '强调现代服装、室内光、城市背景与生活化道具，动作自然，不舞台化。',
          enabled: false),
      _be('style-classical', '文风 · 古白话', '文风', '说明文字克制含蓄，画面细节落在发饰、衣纹、器物与礼制距离上。',
          enabled: false),
      _be('style-essay', '文风 · 散文随笔', '文风', '以光线、天气、物件与停顿感组织画面，情绪留白多于直说。',
          enabled: false),
      _be(
          'prose-discipline',
          '修辞纪律',
          '修辞',
          '剪掉陈套比喻和空泛赞美。每个细节都要么交代身份，要么推进动作，'
              '要么改变情绪；不能只为“好看”堆词。'),
      _be(
          'adjective-discipline',
          '形容词纪律',
          '修辞',
          '形容词少而准，优先名词与动词：湿发贴颈、指节发白、裙摆被风掀起，'
              '胜过一串美丽、动人、迷人。nl 里的比喻最多一个，且必须贴合场景。'),
      _be(
          'body-physics',
          '身体与服装物理',
          '亲密',
          '身体有重量：坐压、挤压、衣料勒痕、头发垂落、汗水路径、呼吸起伏'
              '都要符合姿势与重力。服装状态按时间线推进，湿、皱、滑落与凌乱'
              '不能互相矛盾。'),
      _be(
          'intimacy-progression',
          '亲密强度递进',
          '亲密',
          '亲密描写按距离、触碰、呼吸、表情与生理反应逐级递进；强度越高，'
              '细节越具体，但身份锁与体型锁不放松。只写成年角色。'),
      _be(
          'mature-lock',
          '成熟与年龄锁',
          '亲密',
          '成熟角色保持成熟面部、妆容、体态与气质，不幼化、不少女化；'
              '年轻成年角色也不要写成儿童。年龄感来自骨相、妆发、服装与行为，'
              '不是只加一个标签。'),
      _be(
          'grooming',
          '妆容与形貌',
          '亲密',
          '唇色、眼妆、睫毛、发饰、耳饰与服装剪裁是身份的一部分，'
              '换场景时保留；特殊颜色或材质 tag 表达不了时写进 nl。'),
      _be('focus-chest', '凝视 · 胸部', '亲密', '构图与服装细节向胸部倾斜，但仍保留脸与情绪。',
          enabled: false),
      _be('focus-hip', '凝视 · 臀腿', '亲密', '构图与服装细节向臀腿倾斜，姿势要能解释镜头位置。',
          enabled: false),
      _be('focus-stocking', '凝视 · 丝袜', '亲密', '丝袜的透度、勒痕、破损与反光写具体，并与腿部姿势一致。',
          enabled: false),
      _be(
          'weather-time',
          '时间与天气',
          '附页',
          '给画面一个明确的时间与天气：光线方向、色温、阴影、雨雪或雾气'
              '要与皮肤、衣物和背景一致。不要无故堆满所有氛围词。'),
      _be(
          'physiology-note',
          '生理状态记录',
          '附页',
          '在 reply 里用一句话交代当前生理与情绪状态，方便下一组延续；'
              '不要把记录写进 tag。',
          enabled: false),
      _be('action-options', '下一步选项', '附页',
          'reply 末尾给 3 个不同的下一帧方向：换镜头、推进动作、换情绪落点。',
          enabled: false),
      _be('marker-world-before', '世界书前', '资料槽位', '', marker: 'worldInfoBefore'),
      _be('marker-persona', 'User 设定', '资料槽位', '',
          marker: 'personaDescription'),
      _be('marker-character', '角色描述', '资料槽位', '', marker: 'charDescription'),
      _be('marker-personality', '角色性格', '资料槽位', '', marker: 'charPersonality'),
      _be('marker-scenario', '场景', '资料槽位', '', marker: 'scenario'),
      _be('marker-world-after', '世界书后', '资料槽位', '', marker: 'worldInfoAfter'),
      _be('marker-examples', '对话示例', '资料槽位', '', marker: 'dialogueExamples'),
      _be('marker-history', '聊天记录', '资料槽位', '', marker: 'chatHistory'),
      _be(
          'plan-check',
          '规划检查',
          '规划',
          '输出前默查：人物是否还是本人；局势与推进是否只选了一档；'
              '视角、视线与站位是否一致；文风是否只选了一组；亲密强度与表情、'
              '服装状态是否同级；Base 与角色栏是否分工清楚。发现冲突先改再输出。'),
      _be(
          'final-self-check',
          '输出前自检',
          '规划',
          '最后确认输出仍是水苍玉要求的 JSON 卡片合同。预设只决定内容取舍，'
              '不能改变 JSON 结构，不能在 JSON 外加正文、状态栏或解释。'),
    ],
  );
}

class AiTavernImportResult {
  final AiTavernPreset preset;
  final List<String> warnings;
  const AiTavernImportResult(this.preset, this.warnings);
}

const _knownMarkers = {
  'worldInfoBefore',
  'personaDescription',
  'charDescription',
  'charPersonality',
  'scenario',
  'enhanceDefinitions',
  'worldInfoAfter',
  'dialogueExamples',
  'chatHistory',
  'agentSystemPrompt',
  'agentTask',
  'agentResults',
};

/// 解析 SillyTavern 预设 JSON。只读数据，不执行其中任何脚本/正则。
AiTavernImportResult parseSillyTavernPreset(
  Map<dynamic, dynamic> data, {
  String name = '导入的 SillyTavern 预设',
}) {
  final rawPrompts = data['prompts'];
  if (rawPrompts is! List || rawPrompts.isEmpty) {
    throw const FormatException('这不是 SillyTavern 预设：缺少 prompts 条目');
  }
  final warnings = <String>[];
  final byId = <String, Map<dynamic, dynamic>>{};
  var dupPromptIds = 0;
  for (final p in rawPrompts) {
    if (p is Map && _ts(p['identifier']).isNotEmpty) {
      final id = _ts(p['identifier']);
      // 重复 identifier：保留先出现的一条并警告（P1-7），
      // 不再后覆盖先、悄悄换内容。
      if (byId.containsKey(id)) {
        dupPromptIds++;
      } else {
        byId[id] = p;
      }
    }
  }
  if (dupPromptIds > 0) {
    warnings.add('$dupPromptIds 条 identifier 重复，已保留先出现的一条');
  }
  if (byId.isEmpty) {
    throw const FormatException('预设里没有可识别的条目');
  }

  // prompt_order 选组（P1-7）：优先 character_id=100001（酒馆默认
  // 角色组），否则选有效条目最多的一组，不再盲取第一组。
  final order = <({String id, bool enabled})>[];
  final rawOrder = data['prompt_order'];
  if (rawOrder is List && rawOrder.isNotEmpty) {
    final groups = <({Object? characterId, List<dynamic> list, int valid})>[];
    for (final g in rawOrder) {
      if (g is! Map) continue;
      final list = g['order'];
      if (list is! List) continue;
      final valid = list
          .where((o) => o is Map && byId.containsKey(_ts(o['identifier'])))
          .length;
      groups.add((characterId: g['character_id'], list: list, valid: valid));
    }
    if (groups.isNotEmpty) {
      var chosen = groups.first;
      for (final g in groups) {
        if ('${g.characterId}' == '100001') {
          chosen = g;
          break;
        }
        if (g.valid > chosen.valid) chosen = g;
      }
      if (groups.length > 1) {
        warnings.add('prompt_order 有 ${groups.length} 组，已选用 '
            'character_id=${chosen.characterId} 的一组（${chosen.valid} 条）');
      }
      final seenOrder = <String>{};
      var dupOrderIds = 0;
      for (final o in chosen.list) {
        if (o is Map && byId.containsKey(_ts(o['identifier']))) {
          final id = _ts(o['identifier']);
          if (!seenOrder.add(id)) {
            dupOrderIds++;
            continue;
          }
          order.add((id: id, enabled: o['enabled'] != false));
        }
      }
      if (dupOrderIds > 0) {
        warnings.add('prompt_order 里 $dupOrderIds 条重复，已去重');
      }
    }
  }
  final orderedIds = order.map((e) => e.id).toSet();
  final sequence = <({String id, bool enabled})>[
    ...order,
    for (final id in byId.keys)
      if (!orderedIds.contains(id)) (id: id, enabled: false),
  ];
  if (orderedIds.length < byId.length) {
    warnings.add('${byId.length - orderedIds.length} 条未排进 prompt_order，'
        '已保留并默认关闭');
  }

  var currentGroup = '未分组';
  var truncated = 0;
  final entries = <AiTavernEntry>[];
  for (final item in sequence) {
    final p = byId[item.id]!;
    final entryName = _ts(p['name']).isEmpty ? item.id : _ts(p['name']);
    final isSectionStart =
        entryName.contains('开始') && _ts(p['content']).trim().isEmpty;
    final isSectionEnd =
        entryName.contains('结束') && _ts(p['content']).trim().isEmpty;
    if (isSectionStart) {
      currentGroup = entryName
          .replaceAll(RegExp(r'^[^\u4e00-\u9fffA-Za-z]+'), '')
          .replaceAll('开始', '')
          .trim();
      if (currentGroup.isEmpty) currentGroup = '未分组';
    }
    var content = _ts(p['content']);
    const maxEntryChars = 60000;
    if (content.length > maxEntryChars) {
      content = content.substring(0, maxEntryChars);
      truncated++;
    }
    final marker =
        (p['marker'] == true || _knownMarkers.contains(item.id)) ? item.id : '';
    entries.add(AiTavernEntry(
      id: item.id,
      name: entryName,
      content: content,
      role: const ['system', 'user', 'assistant'].contains(p['role'])
          ? _ts(p['role'])
          : 'system',
      group: marker.isNotEmpty
          ? '资料槽位'
          : (isSectionStart || isSectionEnd ? '分组标题' : currentGroup),
      enabled: item.enabled,
      marker: marker,
      injectionPosition: _ti(p['injection_position'], 0),
      injectionDepth: _ti(p['injection_depth'], 4),
      injectionOrder: _ti(p['injection_order'], 100),
      forbidOverrides: p['forbid_overrides'] == true,
    ));
    if (isSectionEnd) currentGroup = '未分组';
  }
  if (truncated > 0) {
    warnings.add('$truncated 条超长条目已截到 60000 字，避免拖垮手机编辑器');
  }
  // injection 语义（P1-7）：字段已保留并可导出写回；组装时
  // in-chat 条目按历史后条目处理（depth/order 排序），明示差异。
  final inChat = entries.where((e) => e.injectionPosition == 1).length;
  if (inChat > 0) {
    warnings.add('$inChat 条 in-chat 注入条目（injection_position=1）'
        '已保留注入设置，组装时按历史后条目处理，不按 depth 插入历史中间');
  }
  final forbid = entries.where((e) => e.forbidOverrides).length;
  if (forbid > 0) {
    warnings.add('$forbid 条 forbid_overrides 已保留记录，水苍玉组装不执行覆盖保护');
  }
  // 不支持的采样字段明示丢弃，不再静默（P1-7）。
  final droppedSampling = <String>[
    if (_td(data['top_k'], 0) > 0) 'top_k',
    if (_td(data['min_p'], 0) > 0) 'min_p',
    if (_td(data['repetition_penalty'], 0) != 0) 'repetition_penalty',
    if (data['openai_max_context'] != null) 'openai_max_context',
  ];
  if (droppedSampling.isNotEmpty) {
    warnings.add('以下采样字段水苍玉不支持、未导入：${droppedSampling.join('、')}');
  }

  final extensions = data['extensions'];
  if (extensions is Map && extensions.isNotEmpty) {
    var scripts = 0;
    var regexes = 0;
    void scan(Object? v) {
      if (v is Map) {
        for (final e in v.entries) {
          final k = '${e.key}'.toLowerCase();
          if (k.contains('script')) scripts++;
          if (k.contains('regex')) regexes++;
          scan(e.value);
        }
      } else if (v is List) {
        for (final e in v) {
          scan(e);
        }
      }
    }

    scan(extensions);
    warnings.add('扩展未导入：酒馆脚本/正则不会在水苍玉里执行'
        '${scripts + regexes > 0 ? '（检测到相关配置 $scripts/$regexes 处）' : ''}');
  }

  final reasoning = _ts(data['reasoning_effort']);
  final preset = AiTavernPreset(
    id: _newPresetId('tavern'),
    name: name,
    description: '从 SillyTavern 预设导入；条目、顺序、开关与采样已保留，'
        '脚本与正则扩展未导入。',
    source: 'SillyTavern 导入',
    entries: entries,
    temperature: _td(data['temperature'], 0.9).clamp(0, 2).toDouble(),
    topP: _td(data['top_p'], 0).clamp(0, 1).toDouble(),
    frequencyPenalty: _td(data['frequency_penalty'], 0).clamp(-2, 2).toDouble(),
    presencePenalty: _td(data['presence_penalty'], 0).clamp(-2, 2).toDouble(),
    maxTokens: _ti(data['openai_max_tokens'], 0).clamp(0, 200000).toInt(),
    reasoningEffort: const ['low', 'medium', 'high'].contains(reasoning)
        ? reasoning
        : 'high',
    stream: data['stream_openai'] != false,
  );
  return AiTavernImportResult(preset, warnings);
}

/// v0.8.71 瘦身时从内置预设移除、v0.8.72 按要求改回上一版的条目 id。
const kRestoredBuiltinEntryIds = <String>{
  'knowledge-boundary',
  'fortune-hostile',
  'fortune-favored',
  'pace-normal',
  'pace-fast',
  'ending-still',
  'interaction-write-user',
  'inner-expression',
  'length-card',
  'style-light-novel',
  'style-xianxia',
  'style-urban',
  'style-classical',
  'style-essay',
  'prose-discipline',
  'adjective-discipline',
  'weather-time',
  'physiology-note',
  'action-options',
};

/// 把 v0.8.71 瘦身删掉的内置条目按 v0.8.70 原顺序补回已保存的内置预设。
/// 只补缺失的这 19 条：用户对其它条目的改动、开关、顺序、槽位与采样
/// 全部保留；用户自己删掉的其它条目不复活，导入的预设一律不动。
void restoreBuiltinPresetEntries(AiTavernPreset preset) {
  if (preset.id != 'builtin-tavern-adapted') return;
  final template = builtinAiTavernPreset();
  if (preset.description.contains('生图瘦身版')) {
    preset.description = template.description;
  }
  final existing = preset.entries.map((e) => e.id).toSet();
  for (var i = 0; i < template.entries.length; i++) {
    final entry = template.entries[i];
    if (!kRestoredBuiltinEntryIds.contains(entry.id)) continue;
    if (existing.contains(entry.id)) continue;
    // 插到模板里它后面第一个已存在条目之前，保持 v0.8.70 相对顺序。
    var insertAt = preset.entries.length;
    for (var j = i + 1; j < template.entries.length; j++) {
      final at =
          preset.entries.indexWhere((e) => e.id == template.entries[j].id);
      if (at >= 0) {
        insertAt = at;
        break;
      }
    }
    preset.entries.insert(insertAt, entry.copy());
    existing.add(entry.id);
  }
}

class AiTavernPresetStore {
  AiTavernPresetStore._();
  static final AiTavernPresetStore instance = AiTavernPresetStore._();

  List<AiTavernPreset> presets = [builtinAiTavernPreset()];
  String activeId = 'builtin-tavern-adapted';

  /// 内置预设迁移版本（沿用 v0.8.71 的存档键名）：
  /// 1 = 已被 v0.8.71 瘦身删过条目，加载时补回 v0.8.70 全套后置 2；
  /// 无此键（v0.8.70 及更早）条目本就完整，不补、不复活用户删的条目。
  int builtinSlimVersion = 2;
  bool _loaded = false;
  // P1-6：共用 JsonFileStore（串行+原子写+损坏留档回退 bak）。
  late final JsonFileStore _store = JsonFileStore.provider(() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/ai_tavern_presets.json');
  });

  AiTavernPreset? get active {
    for (final p in presets) {
      if (p.id == activeId) return p;
    }
    return null;
  }

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    try {
      final data = (await _store.read()).data;
      if (data != null) {
        if (data is Map) {
          // 文件存在就以用户保存为准：删掉内置也不会在升级后偷偷回来。
          presets = [
            for (final p in (data['presets'] is List
                ? data['presets'] as List
                : const []))
              if (p is Map && _ts(p['id']).isNotEmpty)
                AiTavernPreset.fromJson(p)
          ];
          activeId = _ts(data['activeId']);
          if (!presets.any((p) => p.id == activeId)) activeId = '';
          builtinSlimVersion = data['builtinSlimVersion'] is num
              ? (data['builtinSlimVersion'] as num).toInt()
              : 0;
          if (builtinSlimVersion == 1) {
            for (final p in presets) {
              restoreBuiltinPresetEntries(p);
            }
          }
          builtinSlimVersion = 2;
        }
      }
    } catch (e) {
      AppLog.instance.error('AI预设', '预设读取失败：$e');
    }
    _loaded = true;
  }

  Future<void> save() async {
    final ok = await _store.write({
      'activeId': activeId,
      'builtinSlimVersion': builtinSlimVersion,
      'presets': [for (final p in presets) p.toJson()],
    });
    if (!ok) AppLog.instance.error('AI预设', '预设保存失败（写被拦或 IO 错误）');
  }

  void restoreBuiltin() {
    final builtin = builtinAiTavernPreset();
    final i = presets.indexWhere((p) => p.id == builtin.id);
    if (i >= 0) {
      presets[i] = builtin;
    } else {
      presets.insert(0, builtin);
    }
    if (activeId.isEmpty) activeId = builtin.id;
    save();
  }
}

/// 安全宏展开：只支持纯文本宏与变量，不执行脚本、不跑正则替换。
String expandTavernMacros(
  String text, {
  required AiTavernPreset preset,
  required Map<String, String> variables,
  String lastUserMessage = '',
  bool useNl = true,
  Random? random,
}) {
  var out = text;
  // nl 宏与规则页共用语义。
  for (var i = 0; i < 8; i++) {
    final before = out;
    out = out.replaceAllMapped(
      RegExp(r'\{\{#nl\}\}([\s\S]*?)\{\{/nl\}\}'),
      (m) => useNl ? m.group(1)! : '',
    );
    out = out.replaceAllMapped(
      RegExp(r'\{\{\^nl\}\}([\s\S]*?)\{\{/nl\}\}'),
      (m) => useNl ? '' : m.group(1)!,
    );
    if (out == before) break;
  }

  final rng = random ?? Random();
  out = out.replaceAllMapped(
    RegExp(r'\{\{\s*([^{}]+?)\s*\}\}'),
    (m) {
      final raw = m.group(1)!.trim();
      final lower = raw.toLowerCase();
      String valueOf(String key) => variables[key] ?? '';
      if (lower.startsWith('setvar::')) {
        final parts = raw.split('::');
        if (parts.length < 3) return m.group(0)!;
        variables[parts[1].trim()] = parts.sublist(2).join('::');
        return '';
      }
      if (lower.startsWith('getvar::')) {
        return valueOf(raw.split('::').skip(1).join('::').trim());
      }
      if (lower.startsWith('addvar::')) {
        final parts = raw.split('::');
        if (parts.length < 3) return m.group(0)!;
        final key = parts[1].trim();
        variables[key] = valueOf(key) + parts.sublist(2).join('::');
        return '';
      }
      if (lower.startsWith('incvar::') || lower.startsWith('decvar::')) {
        final key = raw.split('::').skip(1).join('::').trim();
        final n = int.tryParse(valueOf(key)) ?? 0;
        variables[key] = '${n + (lower.startsWith('incvar') ? 1 : -1)}';
        return '';
      }
      if (lower.startsWith('random::')) {
        final choices = raw.split('::').skip(1).toList();
        return choices.isEmpty ? '' : choices[rng.nextInt(choices.length)];
      }
      if (lower.startsWith('roll:')) {
        final spec = raw.substring(5).trim().toLowerCase();
        final match = RegExp(r'^(\d*)d(\d+)([+-]\d+)?$').firstMatch(spec);
        if (match == null) return m.group(0)!;
        final count = int.tryParse(match.group(1) ?? '') ?? 1;
        final sides = int.tryParse(match.group(2) ?? '') ?? 6;
        final mod = int.tryParse(match.group(3) ?? '') ?? 0;
        var total = mod;
        for (var i = 0; i < count.clamp(1, 100); i++) {
          total += rng.nextInt(sides.clamp(1, 10000)) + 1;
        }
        return '$total';
      }
      switch (lower) {
        case 'user':
          return preset.userName;
        case 'char':
          return preset.charName;
        case 'persona':
          return preset.persona;
        case 'description':
        case 'chardescription':
          return preset.character;
        case 'personality':
        case 'charpersonality':
          return preset.personality;
        case 'scenario':
          return preset.scenario;
        case 'worldinfobefore':
          return preset.worldInfoBefore;
        case 'worldinfoafter':
          return preset.worldInfoAfter;
        case 'dialogueexamples':
          return preset.dialogueExamples;
        case 'lastusermessage':
        case 'input':
          return lastUserMessage;
        case 'newline':
          return '\n';
        case 'trim':
          return '';
        case 'date':
          final now = DateTime.now();
          return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
        case 'time':
          final now = DateTime.now();
          return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
        default:
          // 未知宏保留原文（P1-8）：固定串里的 NovelAI {{tag}}
          // 强调语法不能被当酒馆宏静默吃掉；与规则页 applyNlMacros
          // 只处理 nl 宏、不吃其它 {{}} 的口径一致。
          return m.group(0)!;
      }
    },
  );
  return out.trim();
}

String _markerContent(AiTavernPreset preset, String marker) {
  switch (marker) {
    case 'worldInfoBefore':
      return preset.worldInfoBefore;
    case 'personaDescription':
      return preset.persona;
    case 'charDescription':
      return preset.character;
    case 'charPersonality':
      return preset.personality;
    case 'scenario':
      return preset.scenario;
    case 'worldInfoAfter':
      return preset.worldInfoAfter;
    case 'dialogueExamples':
      return preset.dialogueExamples;
    default:
      return '';
  }
}

/// 组装预设消息。chatHistory 槽位之前进 pre、之后进 post，
/// 这样“规划/自检”类条目能像酒馆里一样压在历史之后。
({List<Map<String, String>> pre, List<Map<String, String>> post})
    buildAiTavernMessages(
  AiTavernPreset? preset, {
  String lastUserMessage = '',
  bool useNl = true,
}) {
  if (preset == null) return (pre: const [], post: const []);
  final pre = <Map<String, String>>[];
  final post = <Map<String, String>>[];
  // in-chat 注入条目（P1-7）：按历史后条目处理，depth/order 排序，
  // 不再混在普通条目里按原顺序拼。
  final injected = <(int, int, Map<String, String>)>[];
  final variables = <String, String>{};
  var afterHistory = false;
  for (final e in preset.entries) {
    if (!e.enabled) continue;
    if (e.marker == 'chatHistory') {
      afterHistory = true;
      continue;
    }
    final raw = e.isMarker ? _markerContent(preset, e.marker) : e.content;
    if (raw.trim().isEmpty) continue;
    final content = expandTavernMacros(
      raw,
      preset: preset,
      variables: variables,
      lastUserMessage: lastUserMessage,
      useNl: useNl,
    );
    if (content.isEmpty) continue;
    final msg = {'role': e.role, 'content': content};
    if (e.injectionPosition == 1) {
      injected.add((e.injectionDepth, e.injectionOrder, msg));
    } else {
      (afterHistory ? post : pre).add(msg);
    }
  }
  injected.sort((a, b) {
    final d = a.$1.compareTo(b.$1);
    return d != 0 ? d : a.$2.compareTo(b.$2);
  });
  post.addAll(injected.map((e) => e.$3));
  return (pre: pre, post: post);
}

int aiTavernPresetChars(AiTavernPreset? preset) {
  if (preset == null) return 0;
  final built = buildAiTavernMessages(preset);
  return [...built.pre, ...built.post]
      .fold(0, (sum, m) => sum + (m['content']?.length ?? 0));
}

class AiTavernPresetsPage extends StatefulWidget {
  const AiTavernPresetsPage({super.key});
  @override
  State<AiTavernPresetsPage> createState() => _AiTavernPresetsPageState();
}

class _AiTavernPresetsPageState extends State<AiTavernPresetsPage> {
  final _store = AiTavernPresetStore.instance;
  final _search = TextEditingController();
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _store.load().then((_) {
      if (mounted) setState(() => _loading = false);
    });
  }

  void _persist() {
    _store.save();
    if (mounted) setState(() {});
  }

  void _snack(String text) {
    showTopToast(context, text);
  }

  void _snackError(String text) {
    showErrorToast(context, text);
  }

  Future<void> _importText(String text, String name) async {
    try {
      final data = jsonDecode(text);
      if (data is! Map) throw const FormatException('JSON 顶层不是对象');
      final result = parseSillyTavernPreset(data, name: name);
      _store.presets = [..._store.presets, result.preset];
      _store.activeId = result.preset.id;
      _persist();
      _snack('已导入并启用「${result.preset.name}」'
          '${result.warnings.isEmpty ? '' : '\n${result.warnings.join('\n')}'}');
    } catch (e) {
      _snackError('导入失败：$e，确认是酒馆预设 JSON 后重试');
    }
  }

  Future<void> _importFile() async {
    final result = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    final path = result?.path;
    if (path == null) return;
    final name =
        result!.name.replaceAll(RegExp(r'\.json$', caseSensitive: false), '');
    await _importText(await File(path).readAsString(), name);
  }

  Future<void> _importPaste() async {
    final nameC = TextEditingController(text: '导入的 SillyTavern 预设');
    final textC = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('粘贴 SillyTavern 预设 JSON'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: nameC,
              decoration: const InputDecoration(labelText: '预设名字'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: textC,
              minLines: 6,
              maxLines: 10,
              decoration: const InputDecoration(
                labelText: 'JSON 全文',
                hintText: '粘贴 prompts / prompt_order 预设',
                border: OutlineInputBorder(),
              ),
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('导入')),
        ],
      ),
    );
    if (ok == true) await _importText(textC.text, nameC.text.trim());
  }

  Future<void> _openDetail(AiTavernPreset preset) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
          builder: (_) => AiTavernPresetDetailPage(preset: preset)),
    );
    _persist();
  }

  Future<void> _delete(AiTavernPreset preset) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这套预设？'),
        content: Text(preset.builtin
            ? '「${preset.name}」是内置适配版，删掉后可从本页恢复。'
            : '「${preset.name}」会被删掉，不能恢复。'),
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
    _store.presets = [
      for (final p in _store.presets)
        if (p.id != preset.id) p
    ];
    if (_store.activeId == preset.id) _store.activeId = '';
    _persist();
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim();
    final list = [
      for (final p in _store.presets)
        if (q.isEmpty || p.name.contains(q) || p.description.contains(q)) p
    ];
    final active = _store.active;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        foregroundColor: AppColors.ink,
        elevation: 0,
        title: const Text('AI 助手预设'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.add),
            tooltip: '新增或导入',
            onSelected: (v) async {
              if (v == 'file') await _importFile();
              if (v == 'paste') await _importPaste();
              if (v == 'blank') {
                final p = AiTavernPreset(
                  id: _newPresetId('preset'),
                  name: '我的预设',
                  description: '从空白开始添加条目',
                  source: '手动创建',
                );
                _store.presets = [..._store.presets, p];
                _persist();
                await _openDetail(p);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                  value: 'file', child: Text('导入 SillyTavern JSON 文件')),
              PopupMenuItem(value: 'paste', child: Text('粘贴 JSON 导入')),
              PopupMenuItem(value: 'blank', child: Text('新建空白预设')),
            ],
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        active == null
                            ? '当前未启用预设，助手只用提示词规则'
                            : '当前启用：${active.name}',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '条目按顺序拼进助手上下文，聊天记录槽位之后的条目会压在历史后面。'
                        '导入酒馆预设时只读条目与采样，脚本和正则不会执行。',
                        style: TextStyle(fontSize: 12, color: AppColors.ink2),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _search,
                        decoration: const InputDecoration(
                          hintText: '搜索预设',
                          prefixIcon: Icon(Icons.search, size: 18),
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ]),
              ),
              Expanded(
                child: list.isEmpty
                    ? Center(
                        child: Text('还没有预设，点右上角导入或恢复内置适配版',
                            style: TextStyle(color: AppColors.ink2)))
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        itemCount: list.length,
                        itemBuilder: (ctx, i) {
                          final p = list[i];
                          final isActive = p.id == _store.activeId;
                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: AppColors.cardSolid,
                              borderRadius: BorderRadius.circular(AppRadius.xl),
                              border: Border.all(
                                  color: isActive
                                      ? AppColors.blue
                                      : AppColors.line,
                                  width: isActive ? 1.4 : 1),
                            ),
                            child: ListTile(
                              contentPadding:
                                  const EdgeInsets.fromLTRB(14, 8, 6, 8),
                              leading: Icon(
                                isActive
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_unchecked,
                                color:
                                    isActive ? AppColors.blue : AppColors.ink3,
                              ),
                              title: Row(children: [
                                Flexible(
                                  child: Text(p.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w600)),
                                ),
                                if (p.builtin)
                                  Container(
                                    margin: const EdgeInsets.only(left: 6),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: AppColors.blue.withOpacity(0.12),
                                      borderRadius: BorderRadius.circular(AppRadius.pill),
                                    ),
                                    child: Text('内置适配',
                                        style: TextStyle(
                                            fontSize: 12,
                                            color: AppColors.blue)),
                                  ),
                              ]),
                              subtitle: Text(
                                '${p.enabledCount}/${p.entries.length} 条启用 · '
                                '约 ${p.enabledChars} 字\n${p.description}',
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: PopupMenuButton<String>(
                                icon: const Icon(Icons.more_horiz),
                                onSelected: (v) async {
                                  if (v == 'activate') {
                                    _store.activeId = isActive ? '' : p.id;
                                    _persist();
                                  } else if (v == 'edit') {
                                    await _openDetail(p);
                                  } else if (v == 'duplicate') {
                                    final copy = p.copy(
                                      id: _newPresetId('preset'),
                                      name: '${p.name}（副本）',
                                      builtin: false,
                                    );
                                    _store.presets = [..._store.presets, copy];
                                    _persist();
                                  } else if (v == 'export') {
                                    await Clipboard.setData(ClipboardData(
                                        text: const JsonEncoder.withIndent('  ')
                                            .convert(p.toSillyTavernJson())));
                                    _snack('已复制 SillyTavern JSON');
                                  } else if (v == 'delete') {
                                    await _delete(p);
                                  }
                                },
                                itemBuilder: (_) => [
                                  PopupMenuItem(
                                      value: 'activate',
                                      child: Text(isActive ? '停用这套' : '启用这套')),
                                  const PopupMenuItem(
                                      value: 'edit', child: Text('管理条目')),
                                  const PopupMenuItem(
                                      value: 'duplicate',
                                      child: Text('复制为新预设')),
                                  const PopupMenuItem(
                                      value: 'export',
                                      child: Text('复制导出 JSON')),
                                  const PopupMenuItem(
                                      value: 'delete', child: Text('删除')),
                                ],
                              ),
                              onTap: () => _openDetail(p),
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
                        label: const Text('恢复内置适配版'),
                        onPressed: () async {
                          // 恢复加确认（P1-4）：整套覆盖用户对内置
                          // 适配版的条目改动/开关/顺序/槽位/采样。
                          final exists = _store.presets
                              .any((p) => p.id == 'builtin-tavern-adapted');
                          if (exists) {
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('恢复内置适配版？'),
                                content: const Text(
                                    '将整套覆盖你对内置适配版的条目改动、开关、'
                                    '顺序、资料槽位与采样参数，不能恢复。'
                                    '你自己导入/复制的预设不受影响。'),
                                actions: [
                                  TextButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, false),
                                      child: const Text('取消')),
                                  FilledButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, true),
                                      child: const Text('覆盖并恢复')),
                                ],
                              ),
                            );
                            if (ok != true || !mounted) return;
                          }
                          _store.restoreBuiltin();
                          _persist();
                          _snack('内置适配版已恢复');
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                            backgroundColor: AppColors.blue),
                        icon: const Icon(Icons.file_upload_outlined, size: 18),
                        label: const Text('导入酒馆预设'),
                        onPressed: _importFile,
                      ),
                    ),
                  ]),
                ),
              ),
            ]),
    );
  }
}

class AiTavernPresetDetailPage extends StatefulWidget {
  final AiTavernPreset preset;
  const AiTavernPresetDetailPage({super.key, required this.preset});
  @override
  State<AiTavernPresetDetailPage> createState() =>
      _AiTavernPresetDetailPageState();
}

class _AiTavernPresetDetailPageState extends State<AiTavernPresetDetailPage> {
  final _store = AiTavernPresetStore.instance;
  final _search = TextEditingController();
  String _group = '全部';

  AiTavernPreset get p => widget.preset;

  void _persist() {
    p.updatedAt = DateTime.now().millisecondsSinceEpoch;
    _store.save();
    if (mounted) setState(() {});
  }

  Future<void> _editText({
    required String title,
    required String initial,
    required void Function(String) onSave,
    int minLines = 1,
    int maxLines = 1,
  }) async {
    final c = TextEditingController(text: initial);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          minLines: minLines,
          maxLines: maxLines,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存')),
        ],
      ),
    );
    if (ok == true) {
      onSave(c.text);
      _persist();
    }
  }

  Future<void> _editEntry(AiTavernEntry? entry) async {
    final isNew = entry == null;
    final nameC = TextEditingController(text: entry?.name ?? '');
    final groupC = TextEditingController(text: entry?.group ?? '未分组');
    final contentC = TextEditingController(text: entry?.content ?? '');
    var role = entry?.role ?? 'system';
    var enabled = entry?.enabled ?? true;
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
              title: Text(isNew ? '新增条目' : '编辑条目'),
              actions: [
                TextButton(
                  onPressed: () {
                    if (nameC.text.trim().isEmpty) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                          const SnackBar(content: Text('条目名字不能为空')));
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
                child: Column(children: [
                  TextField(
                    controller: nameC,
                    decoration: const InputDecoration(
                        labelText: '条目名字', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: groupC,
                        decoration: const InputDecoration(
                            labelText: '分组', border: OutlineInputBorder()),
                      ),
                    ),
                    const SizedBox(width: 10),
                    DropdownButton<String>(
                      value: role,
                      items: const [
                        DropdownMenuItem(
                            value: 'system', child: Text('system')),
                        DropdownMenuItem(value: 'user', child: Text('user')),
                        DropdownMenuItem(
                            value: 'assistant', child: Text('assistant')),
                      ],
                      onChanged: (v) => setPage(() => role = v ?? 'system'),
                    ),
                  ]),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('启用条目'),
                    value: enabled,
                    onChanged: (v) => setPage(() => enabled = v),
                  ),
                  if (entry?.isMarker == true)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text('这是资料槽位：${entry!.marker}，内容在预设详情的资料区填写。',
                          style: TextStyle(color: AppColors.ink2)),
                    )
                  else
                    Expanded(
                      child: TextField(
                        controller: contentC,
                        expands: true,
                        maxLines: null,
                        minLines: null,
                        textAlignVertical: TextAlignVertical.top,
                        decoration: const InputDecoration(
                          labelText: '条目内容',
                          hintText: '支持 {{user}}、{{char}}、{{random::A::B}}、'
                              '{{setvar::x::值}}、{{getvar::x}} 等纯文本宏',
                          border: OutlineInputBorder(),
                          alignLabelWithHint: true,
                        ),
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
      p.entries.add(AiTavernEntry(
        id: _newPresetId('entry'),
        name: nameC.text.trim(),
        group: groupC.text.trim().isEmpty ? '未分组' : groupC.text.trim(),
        content: contentC.text,
        role: role,
        enabled: enabled,
      ));
    } else {
      entry.name = nameC.text.trim();
      entry.group = groupC.text.trim().isEmpty ? '未分组' : groupC.text.trim();
      if (!entry.isMarker) entry.content = contentC.text;
      entry.role = role;
      entry.enabled = enabled;
    }
    _persist();
  }

  Widget _sliderRow(
    String label,
    double value,
    double min,
    double max,
    int divisions,
    void Function(double) onChanged,
  ) {
    return Column(children: [
      Row(children: [
        Expanded(child: Text(label)),
        Text(value.toStringAsFixed(2), style: TextStyle(color: AppColors.blue)),
      ]),
      Slider(
        value: value.clamp(min, max).toDouble(),
        min: min,
        max: max,
        divisions: divisions,
        activeColor: AppColors.blue,
        onChanged: (v) {
          onChanged(v);
          setState(() {});
        },
        onChangeEnd: (_) => _persist(),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final groups = <String>[
      '全部',
      ...{for (final e in p.entries) e.group},
    ];
    if (!groups.contains(_group)) _group = '全部';
    final q = _search.text.trim();
    final visible = [
      for (final e in p.entries)
        if ((_group == '全部' || e.group == _group) &&
            (q.isEmpty || e.name.contains(q) || e.content.contains(q)))
          e
    ];
    final canReorder = _group == '全部' && q.isEmpty;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        foregroundColor: AppColors.ink,
        elevation: 0,
        title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '新增条目',
            onPressed: () => _editEntry(null),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          Container(
            padding: const EdgeInsets.all(AppSpace.cardPad),
            decoration: BoxDecoration(
              color: AppColors.cardSolid,
              borderRadius: BorderRadius.circular(AppRadius.xl),
              border: Border.all(color: AppColors.line),
            ),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(p.description,
                  style: TextStyle(color: AppColors.ink2, height: 1.45)),
              const SizedBox(height: 8),
              Text(
                  '${p.enabledCount}/${p.entries.length} 条启用 · 约 ${p.enabledChars} 字 · 来源：${p.source}',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink)),
              Wrap(spacing: 8, children: [
                TextButton(
                  onPressed: () => _editText(
                    title: '预设名字',
                    initial: p.name,
                    onSave: (v) => p.name = v.trim(),
                  ),
                  child: const Text('改名字'),
                ),
                TextButton(
                  onPressed: () => _editText(
                    title: '预设说明',
                    initial: p.description,
                    minLines: 3,
                    maxLines: 6,
                    onSave: (v) => p.description = v,
                  ),
                  child: const Text('改说明'),
                ),
                TextButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(
                        text: const JsonEncoder.withIndent('  ')
                            .convert(p.toSillyTavernJson())));
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text('已复制 SillyTavern JSON')));
                    }
                  },
                  child: const Text('导出 JSON'),
                ),
              ]),
            ]),
          ),
          const SizedBox(height: 14),
          Text('采样参数',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink)),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('应用这套采样参数'),
            subtitle: const Text('关闭后沿用 AI 助手接口设置里的温度、思考与流式'),
            value: p.useSampling,
            onChanged: (v) {
              p.useSampling = v;
              _persist();
            },
          ),
          if (p.useSampling) ...[
            _sliderRow('温度 temperature', p.temperature, 0, 2, 40,
                (v) => p.temperature = v),
            _sliderRow('Top P（0 表示不发送）', p.topP, 0, 1, 20, (v) => p.topP = v),
            _sliderRow('频率惩罚', p.frequencyPenalty, -2, 2, 40,
                (v) => p.frequencyPenalty = v),
            _sliderRow('存在惩罚', p.presencePenalty, -2, 2, 40,
                (v) => p.presencePenalty = v),
            Row(children: [
              const Expanded(child: Text('思考强度')),
              DropdownButton<String>(
                value: p.reasoningEffort,
                items: const [
                  DropdownMenuItem(value: 'off', child: Text('关')),
                  DropdownMenuItem(value: 'low', child: Text('低')),
                  DropdownMenuItem(value: 'medium', child: Text('中')),
                  DropdownMenuItem(value: 'high', child: Text('高')),
                ],
                onChanged: (v) {
                  p.reasoningEffort = v ?? 'high';
                  _persist();
                },
              ),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('流式输出'),
              value: p.stream,
              onChanged: (v) {
                p.stream = v;
                _persist();
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('最大输出 token'),
              subtitle: Text(p.maxTokens == 0 ? '不限制（不发送）' : '${p.maxTokens}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _editText(
                title: '最大输出 token（0=不发送）',
                initial: '${p.maxTokens}',
                onSave: (v) => p.maxTokens =
                    (int.tryParse(v.trim()) ?? 0).clamp(0, 200000),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Text('资料槽位',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink)),
          for (final item in <(String, String, void Function(String))>[
            ('用户名字 {{user}}', p.userName, (v) => p.userName = v),
            ('角色名字 {{char}}', p.charName, (v) => p.charName = v),
            ('User 设定', p.persona, (v) => p.persona = v),
            ('角色描述', p.character, (v) => p.character = v),
            ('角色性格', p.personality, (v) => p.personality = v),
            ('场景', p.scenario, (v) => p.scenario = v),
            ('世界书前', p.worldInfoBefore, (v) => p.worldInfoBefore = v),
            ('世界书后', p.worldInfoAfter, (v) => p.worldInfoAfter = v),
            ('对话示例', p.dialogueExamples, (v) => p.dialogueExamples = v),
          ])
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(item.$1),
              subtitle: Text(item.$2.isEmpty ? '未填写' : item.$2,
                  maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _editText(
                title: item.$1,
                initial: item.$2,
                minLines: item.$1.contains('名字') ? 1 : 4,
                maxLines: item.$1.contains('名字') ? 1 : 10,
                onSave: item.$3,
              ),
            ),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(
              child: Text('条目顺序',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink)),
            ),
            Text(canReorder ? '长按拖动排序' : '清除筛选后可排序',
                style: TextStyle(fontSize: 12, color: AppColors.ink3)),
          ]),
          const SizedBox(height: 8),
          TextField(
            controller: _search,
            decoration: const InputDecoration(
              hintText: '搜索条目',
              prefixIcon: Icon(Icons.search, size: 18),
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final g in groups)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(g),
                    selected: _group == g,
                    onSelected: (_) => setState(() => _group = g),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 8),
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                  child:
                      Text('没有匹配的条目', style: TextStyle(color: AppColors.ink2))),
            )
          else if (canReorder)
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: visible.length,
              onReorder: (oldIndex, newIndex) {
                if (newIndex > oldIndex) newIndex--;
                final entry = p.entries.removeAt(oldIndex);
                p.entries.insert(newIndex, entry);
                _persist();
              },
              itemBuilder: (ctx, i) =>
                  _entryTile(visible[i], key: ValueKey(visible[i].id)),
            )
          else
            Column(children: [
              for (final e in visible) _entryTile(e, key: ValueKey(e.id)),
            ]),
          const SizedBox(height: 12),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: AppColors.blue),
            icon: const Icon(Icons.add),
            label: const Text('新增条目'),
            onPressed: () => _editEntry(null),
          ),
        ],
      ),
    );
  }

  Widget _entryTile(AiTavernEntry e, {required Key key}) {
    final preview = e.isMarker
        ? '资料槽位 · ${e.marker}'
        : e.content.trim().replaceAll(RegExp(r'\s+'), ' ');
    return Container(
      key: key,
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppColors.cardSolid,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.line),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        title: Text(e.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
            '${e.group} · ${e.role} · ${e.content.length} 字\n$preview',
            maxLines: 3,
            overflow: TextOverflow.ellipsis),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          Switch(
            value: e.enabled,
            activeThumbColor: AppColors.blue,
            onChanged: (v) {
              e.enabled = v;
              _persist();
            },
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_horiz),
            onSelected: (v) async {
              if (v == 'edit') {
                await _editEntry(e);
              } else if (v == 'duplicate') {
                final copy = e.copy(id: _newPresetId('entry'), builtin: false);
                copy.name = '${e.name}（副本）';
                copy.enabled = false;
                p.entries.insert(p.entries.indexOf(e) + 1, copy);
                _persist();
              } else if (v == 'copy') {
                await Clipboard.setData(ClipboardData(text: e.content));
              } else if (v == 'delete') {
                p.entries.remove(e);
                _persist();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: Text('查看 / 编辑')),
              PopupMenuItem(value: 'duplicate', child: Text('复制条目')),
              PopupMenuItem(value: 'copy', child: Text('复制内容')),
              PopupMenuItem(value: 'delete', child: Text('删除')),
            ],
          ),
        ]),
        onTap: () => _editEntry(e),
      ),
    );
  }
}
