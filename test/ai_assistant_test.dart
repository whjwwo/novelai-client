import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/ai_assistant.dart';
import 'package:novelai_client/ai_tavern_preset.dart';
import 'package:novelai_client/app_settings.dart';
import 'package:novelai_client/tags.dart';

void main() {
  test('解析 JSON 合同', () {
    final r = parseAiReply(
        '{"reply":"好","prompts":[{"title":"A","baseTag":"1girl, solo","baseNl":"A girl.","negative":"lowres","characters":[{"name":"凌霜","tag":"girl, grey hair","nl":"She stands.","uc":"","x":0.3,"y":0.6}]}]}');
    expect(r.reply, '好');
    expect(r.cards.length, 1);
    expect(r.cards.first.fillPrompt, '1girl, solo, A girl.');
    expect(r.cards.first.fillPromptFor(false), '1girl, solo');
    expect(r.cards.first.toCharSlots(true).first.prompt,
        'girl, grey hair, She stands.');
    expect(r.cards.first.toCharSlots(false).first.prompt, 'girl, grey hair');
    expect(r.cards.first.toCharSlots(true).first.x, 0.3);
    expect(r.cards.first.toCharSlots(true).first.y, 0.6);
  });

  test('兼容规范原格式与 thinking 块', () {
    final r = parseAiReply(
        '<thinking>想一想</thinking>{"tag":"1girl","nl":"x","characters":[]}');
    expect(r.cards.length, 1);
    expect(r.cards.first.baseTag, '1girl');
  });

  test('纯文本闲聊无卡片', () {
    final r = parseAiReply('你好，想画什么？');
    expect(r.cards, isEmpty);
    expect(r.reply, contains('你好'));
  });

  test('容忍围栏、前后废话与字符串里的花括号', () {
    final r = parseAiReply(
        '好的，这是你要的：\n```json\n{"reply":"用了 {构图} 哦","prompts":[{"title":"B","baseTag":"1girl","characters":[]}]}\n```\n需要再改吗？');
    expect(r.cards.length, 1);
    expect(r.cards.first.title, 'B');
    expect(r.reply, contains('{构图}'));
  });

  test('字段类型不对不崩', () {
    final r = parseAiReply(
        '{"reply":123,"prompts":[{"title":null,"baseTag":"1girl","characters":[{"name":7,"tag":"girl","x":"0.25"}]}]}');
    expect(r.cards.length, 1);
    expect(r.cards.first.characters.first.name, '7');
    expect(r.cards.first.characters.first.x, 0.25);
  });

  test('Base URL 规范化', () {
    expect(AiAssistantClient.normalizeBase('example.com/v1/'),
        'https://example.com/v1');
    expect(AiAssistantClient.normalizeBase('https://a.b/v1'), 'https://a.b/v1');
    expect(AiAssistantClient.normalizeBase('https://a.b/v1/chat/completions'),
        'https://a.b/v1');
    expect(AiAssistantClient.normalizeBase('https://a.b/v1/models/'),
        'https://a.b/v1');
  });

  test('历史带卡片且排除错误', () {
    final conv = AiConversation(id: '1', messages: [
      AiMessage(role: 'user', text: '画凌霜'),
      AiMessage(
          role: 'assistant',
          text: '好',
          cards: [AiPromptCard(title: 'A', baseTag: '1girl')]),
      AiMessage(role: 'assistant', text: '出错', error: true),
      AiMessage(role: 'user', text: '改上一组'),
    ]);
    final h = aiHistoryMessages(conv);
    expect(h.length, 3);
    expect(h[1]['content'], contains('1girl'));
    expect(h.last['content'], '改上一组');
  });

  test('SSE 增量解析', () {
    expect(
        parseSseLine('data: {"choices":[{"delta":{"content":"你"}}]}').content,
        '你');
    expect(parseSseLine('data: [DONE]').done, isTrue);
    expect(parseSseLine(': keep-alive').content, '');
    expect(
        parseSseLine(
                'data: {"choices":[{"delta":{"content":[{"type":"text","text":"好"}]}}]}')
            .content,
        '好');
  });

  test('错误人话化', () {
    expect(
        humanizeAiError(const AiHttpException(401, 'bad key')), contains('密钥'));
    expect(humanizeAiError(const AiHttpException(429, '')), contains('429'));
    expect(humanizeAiError(const AiCancelled()), contains('停止'));
  });

  test('token 粗估与标签', () {
    expect(estimateTokens('凌霜'), 2);
    expect(estimateTokens('girl, solo'), greaterThan(0));
    expect(tokenLabel(500), '~500 tok');
    expect(tokenLabel(2500), '~2.5k tok');
  });

  test('清空上下文后历史只剩分界之后', () {
    final conv = AiConversation(id: '1', contextStart: 2, messages: [
      AiMessage(role: 'user', text: '旧问题'),
      AiMessage(role: 'assistant', text: '旧回答'),
      AiMessage(role: 'user', text: '新问题'),
    ]);
    final h = aiHistoryMessages(conv);
    expect(h.length, 1);
    expect(h.first['content'], '新问题');
    final back = AiConversation.fromJson(conv.toJson());
    expect(back.contextStart, 2);
  });

  test('清单导出编号与单行 JSON', () {
    final cards = [
      AiPromptCard(title: 'A', baseTag: '1girl', negative: 'lowres'),
      AiPromptCard(title: 'B', baseTag: '2girls'),
    ];
    final numbered = exportCardsText(cards, numbered: true, useNl: true);
    expect(numbered, contains('#1 A'));
    expect(numbered, contains('#2 B'));
    final json = exportCardsText(cards, numbered: false, useNl: true);
    expect(json.split('\n').length, 2);
    expect(json, contains('"tag":"1girl"'));
  });

  test('随机灵感可复现且非空', () {
    expect(randomInspiration(42), randomInspiration(42));
    expect(randomInspiration(42), contains('随机灵感'));
  });

  test('接口预设往返', () {
    final p = AiPreset(
        id: '1',
        name: '网关',
        baseUrl: 'https://a.b/v1',
        model: 'm',
        thinking: 'high');
    final back = AiPreset.fromJson(p.toJson());
    expect(back.name, '网关');
    expect(back.thinking, 'high');
  });

  test('内置三条规则：两套原文+客户端功能', () {
    final rules = builtinAiRules();
    expect(rules.length, 3);
    expect(rules.every((r) => r.builtin && r.enabled), isTrue);
    expect(rules[0].content, contains('NovelAI 4.5/V5 Prompt Specification'));
    expect(rules[1].content, contains('事实与状态账本'));
    expect(rules[2].id, 'builtin-client-guide');
    expect(rules[2].content, contains('角色栏'));
    expect(rules[2].content, contains('负面'));
    expect(rules[2].content, contains('最多 6 栏'));
  });

  test('标签查词协议解析与回喂格式', () {
    final parsed = parseAiReply(
        '{"reply":"查一下","prompts":[],"tagQueries":["丝袜","maid",""]}');
    expect(parsed.cards, isEmpty);
    expect(parsed.tagQueries, ['丝袜', 'maid']);
    final text = formatTagLookupResults({
      '丝袜': [const TagItem('thighhighs', '过膝袜', '', 0, 1500000)],
      '不存在的词': const [],
    });
    expect(text, contains('thighhighs'));
    expect(text, contains('无命中'));
    final prompt = aiSystemPrompt(useNl: true, tagLookup: true);
    expect(prompt, contains('tagQueries'));
  });

  test('规则往返与启用状态', () {
    final r = AiRule(id: 'x', name: '我的规则', content: '内容', enabled: false);
    final back = AiRule.fromJson(r.toJson());
    expect(back.name, '我的规则');
    expect(back.enabled, isFalse);
    expect(back.builtin, isFalse);
  });

  test('nl 宏处理', () {
    const text = 'A{{#nl}}带nl{{/nl}}B{{^nl}}不带{{/nl}}C';
    expect(applyNlMacros(text, useNl: true), 'A带nlBC');
    expect(applyNlMacros(text, useNl: false), 'AB不带C');
  });

  test('系统提示词拼启用规则、全关回退精简核心', () {
    final rules = [
      AiRule(id: '1', name: '开着的', content: '规则甲内容'),
      AiRule(id: '2', name: '关着的', content: '规则乙内容', enabled: false),
    ];
    final prompt = aiSystemPrompt(useNl: true, rules: rules);
    expect(prompt, contains('规则甲内容'));
    expect(prompt, isNot(contains('规则乙内容')));
    expect(prompt, contains('"prompts"'));
    final fallback = aiSystemPrompt(useNl: true, rules: [
      AiRule(id: '3', name: '关', content: 'x', enabled: false),
    ]);
    expect(fallback, aiCoreSystemPrompt(useNl: true));
  });

  test('对话往返保留草稿与错误标记', () {
    final conv = AiConversation(id: '9', title: 'T', draft: '没发完', messages: [
      AiMessage(role: 'assistant', text: '坏了', error: true),
    ]);
    final back = AiConversation.fromJson(conv.toJson());
    expect(back.draft, '没发完');
    expect(back.messages.first.error, isTrue);
  });

  test('锁定固定正/负面：负面保留不覆盖', () {
    // 锁定开 + 当前负面非空：原样保留，卡片负面不覆盖。
    expect(
        resolveAiNegative(
            current: 'my fixed uc', incoming: 'card uc', lockFixed: true),
        'my fixed uc');
    // 锁定开 + 当前为空：没可锁的，用卡片负面。
    expect(
        resolveAiNegative(current: '  ', incoming: 'card uc', lockFixed: true),
        'card uc');
    // 锁定关：整组替换，卡片为空清掉旧的。
    expect(
        resolveAiNegative(
            current: 'old uc', incoming: 'card uc', lockFixed: false),
        'card uc');
    expect(resolveAiNegative(current: 'old uc', incoming: '', lockFixed: false),
        '');
  });

  test('内置 SillyTavern 适配预设条目与槽位', () {
    final preset = builtinAiTavernPreset();
    expect(preset.builtin, isTrue);
    expect(preset.entries.length, greaterThan(20));
    // v0.8.72 改回 v0.8.70 预设：文风/修辞/篇幅等全套条目都在，
    // 破甲相关同样保留。
    final ids = preset.entries.map((e) => e.id).toSet();
    expect(ids, containsAll(kRestoredBuiltinEntryIds));
    expect(
        ids,
        containsAll([
          'intimacy-progression',
          'mature-lock',
          'body-physics',
          'interaction-boundary'
        ]));
    // v0.8.71 瘦身过的已保存预设：补回缺失条目且恢复原顺序，
    // 用户改动与自己删掉的其它条目不受影响。
    final slimmed = builtinAiTavernPreset();
    slimmed.entries.removeWhere(
        (e) => kRestoredBuiltinEntryIds.contains(e.id) || e.id == 'grooming');
    slimmed.entries.first.content = '用户改过的内容';
    restoreBuiltinPresetEntries(slimmed);
    expect(slimmed.entries.map((e) => e.id).toSet(),
        containsAll(kRestoredBuiltinEntryIds));
    expect(slimmed.entries.any((e) => e.id == 'grooming'), isFalse);
    expect(slimmed.entries.first.content, '用户改过的内容');
    expect(
        slimmed.entries.map((e) => e.id).toList(),
        builtinAiTavernPreset()
            .entries
            .map((e) => e.id)
            .where((id) => id != 'grooming')
            .toList());
    expect(preset.entries.any((e) => e.marker == 'chatHistory'), isTrue);
    final built = buildAiTavernMessages(preset);
    expect(built.pre, isNotEmpty);
    expect(built.post.map((m) => m['content']).join(), contains('JSON'));
  });

  test('导入 SillyTavern 预设保留顺序开关且忽略扩展', () {
    final result = parseSillyTavernPreset({
      'temperature': 1,
      'top_p': 0.9,
      'reasoning_effort': 'high',
      'prompts': [
        {'identifier': 'b', 'name': '后', 'role': 'system', 'content': 'B'},
        {
          'identifier': 'chatHistory',
          'name': '聊天记录',
          'role': 'system',
          'marker': true
        },
        {
          'identifier': 'a',
          'name': '前',
          'role': 'system',
          'content': 'A {{user}}'
        },
        {'identifier': 'off', 'name': '关', 'role': 'system', 'content': 'OFF'},
      ],
      'prompt_order': [
        {
          'character_id': 100001,
          'order': [
            {'identifier': 'a', 'enabled': true},
            {'identifier': 'chatHistory', 'enabled': true},
            {'identifier': 'b', 'enabled': true},
            {'identifier': 'off', 'enabled': false},
          ],
        }
      ],
      'extensions': {
        'regex_scripts': [],
        'tavern_helper': {'scripts': []},
      },
    }, name: '测试预设');
    expect(result.preset.entries.map((e) => e.id),
        ['a', 'chatHistory', 'b', 'off']);
    expect(result.warnings.join(), contains('扩展未导入'));
    final built = buildAiTavernMessages(result.preset);
    expect(built.pre.single['content'], 'A 用户');
    expect(built.post.single['content'], 'B');
    expect(result.preset.toSillyTavernJson()['extensions'], isEmpty);
  });

  test('酒馆纯文本宏与变量', () {
    final preset = builtinAiTavernPreset()
      ..userName = '谢'
      ..charName = '凌霜';
    final vars = <String, String>{};
    final out = expandTavernMacros(
      '{{setvar::mood::冷}}{{user}}对{{char}}：{{getvar::mood}} {{unknown}}',
      preset: preset,
      variables: vars,
    );
    // P1-8：未知宏保留原文，不吃 NAI {{权重}} 语法
    expect(out, '谢对凌霜：冷 {{unknown}}');
    expect(vars['mood'], '冷');
  });

  test('预设往返保留采样与条目', () {
    final preset = builtinAiTavernPreset()
      ..temperature = 1.1
      ..topP = 0.8
      ..maxTokens = 4096;
    final back = AiTavernPreset.fromJson(preset.toJson());
    expect(back.temperature, 1.1);
    expect(back.topP, 0.8);
    expect(back.maxTokens, 4096);
    expect(back.entries.length, preset.entries.length);
  });

  test('AI 分辨率只接受免费尺寸，超免费不改', () {
    expect(isAiFreeResolution(832, 1216), isTrue);
    expect(isAiFreeResolution(1216, 832), isTrue);
    expect(isAiFreeResolution(1024, 1024), isTrue);
    expect(isAiFreeResolution(832, 1536), isFalse);
    expect(isAiFreeResolution(1024, 1536), isFalse);
    expect(isAiFreeResolution(800, 1200), isFalse); // 非 64 倍数
    final ok = resolveAiResolution(
        requestedWidth: 1216,
        requestedHeight: 832,
        currentWidth: 832,
        currentHeight: 1216);
    expect(ok.applied, isTrue);
    expect((ok.width, ok.height), (1216, 832));
    final over = resolveAiResolution(
        requestedWidth: 1024,
        requestedHeight: 1536,
        currentWidth: 832,
        currentHeight: 1216);
    expect(over.applied, isFalse);
    expect((over.width, over.height), (832, 1216));
    expect(over.note, contains('超出免费额度'));
    final none = resolveAiResolution(
        requestedWidth: 0,
        requestedHeight: 0,
        currentWidth: 832,
        currentHeight: 1216);
    expect(none.applied, isFalse);
    expect(none.note, isNull);
  });

  test('卡片解析分辨率/张数/自动生图与顶层继承', () {
    final r = parseAiReply(
        '{"reply":"好","autoGenerate":true,"prompts":['
        '{"title":"A","baseTag":"1girl","resolution":"1216x832","count":3},'
        '{"title":"B","baseTag":"1girl","width":832,"height":1216,"images":2}]}');
    expect(r.cards.length, 2);
    expect(r.cards[0].width, 1216);
    expect(r.cards[0].height, 832);
    expect(r.cards[0].count, 3);
    expect(r.cards.every((c) => c.autoGenerate), isTrue);
    expect(aiPlanTotal(r.cards), 5);
    final back = AiPromptCard.fromJson(r.cards[0].toJson());
    expect(back.count, 3);
    expect(back.autoGenerate, isTrue);
    expect(back.width, 1216);
  });

  test('一次最多张数截断，关闭无限制', () {
    final cards = [
      AiPromptCard(title: 'A', baseTag: '1girl', count: 3),
      AiPromptCard(title: 'B', baseTag: '1girl', count: 3),
    ];
    final capped = capAiPlan(cards, limitEnabled: true, maxImages: 4);
    expect(aiPlanTotal(capped.cards), 4);
    expect(capped.dropped, 2);
    expect(capped.cards.last.count, 1);
    final unlimited = capAiPlan(cards, limitEnabled: false, maxImages: 4);
    expect(aiPlanTotal(unlimited.cards), 6);
    expect(unlimited.dropped, 0);
  });

  test('生图设置默认值与往返不回退', () {
    final d = AppSettings();
    expect(d.aiAutoGenerate, isTrue);
    expect(d.aiMaxImagesEnabled, isTrue);
    expect(d.aiMaxImages, 4);
    final back = AppSettings.fromJson(
        AppSettings(aiAutoGenerate: false, aiMaxImagesEnabled: false, aiMaxImages: 9)
            .toJson());
    expect(back.aiAutoGenerate, isFalse);
    expect(back.aiMaxImagesEnabled, isFalse);
    expect(back.aiMaxImages, 9);
    // 旧数据缺字段回落默认，不回退其它设置。
    final old = AppSettings.fromJson({'aiModel': 'm'});
    expect(old.aiMaxImages, 4);
    expect(old.aiModel, 'm');
  });

  test('系统提示词带免费分辨率与审核合同', () {
    final prompt = aiSystemPrompt(
        useNl: true, autoGenerate: true, maxImagesEnabled: true, maxImages: 4);
    expect(prompt, contains('832×1216'));
    expect(prompt, contains('一次最多出 4 张'));
    expect(prompt, contains('审核'));
    final off = aiSystemPrompt(
        useNl: true,
        autoGenerate: false,
        maxImagesEnabled: false,
        maxImages: 4);
    expect(off, contains('关闭了 AI 自动生图'));
    expect(off, contains('关闭了一次张数上限'));
  });

  test('参考图对话往返与旧数据兼容', () {
    final conv = AiConversation(
      id: '1',
      referenceMode: 'img2img',
      img2imgStrength: 0.7,
      useReferences: false,
      references: [
        AiReferenceImage(
            id: 'r1',
            path: '/tmp/a.jpg',
            name: '凌霜正脸',
            type: 'character&style',
            strength: 1.4,
            preferOutfit: true),
        AiReferenceImage(id: 'r2', path: '/tmp/b.jpg', enabled: false),
      ],
      messages: [
        AiMessage(role: 'user', text: '照这张续图', images: ['/tmp/a.jpg']),
      ],
    );
    final back = AiConversation.fromJson(conv.toJson());
    expect(back.referenceMode, 'img2img');
    expect(back.img2imgStrength, 0.7);
    expect(back.useReferences, isFalse);
    expect(back.references.length, 2);
    expect(back.references.first.name, '凌霜正脸');
    expect(back.references.first.type, 'character&style');
    expect(back.references.first.strength, 1.4);
    expect(back.enabledReferences.length, 1);
    expect(back.messages.first.images, ['/tmp/a.jpg']);
    // 旧数据没有参考图字段：默认精确参考、总开关开、无参考图。
    final old = AiConversation.fromJson({'id': 'x', 'messages': []});
    expect(old.referenceMode, 'precise');
    expect(old.useReferences, isTrue);
    expect(old.references, isEmpty);
    expect(old.referencePlan(), isNull);
  });

  test('参考图费用与用不用判定', () {
    expect(
        aiReferenceCostPerImage(mode: 'precise', enabledCount: 2), 10);
    expect(aiReferenceCostPerImage(mode: 'precise', enabledCount: 0), 0);
    expect(
        aiReferenceCostPerImage(
            mode: 'img2img', enabledCount: 1, img2imgStrength: 0.55),
        10);
    expect(
        resolveAiUseReference(
            cardUse: null, conversationUse: true, enabledCount: 1),
        isTrue);
    expect(
        resolveAiUseReference(
            cardUse: false, conversationUse: true, enabledCount: 1),
        isFalse);
    expect(
        resolveAiUseReference(
            cardUse: true, conversationUse: false, enabledCount: 1),
        isTrue);
    expect(
        resolveAiUseReference(
            cardUse: true, conversationUse: true, enabledCount: 0),
        isFalse);
    final plan = AiReferencePlan(mode: 'precise', refs: [
      AiReferenceImage(id: '1', path: '/a.jpg', name: '甲'),
      AiReferenceImage(id: '2', path: '/b.jpg', name: '乙'),
    ]);
    expect(plan.costPerImage, 10);
    expect(plan.summary, contains('精确参考 2 张'));
    // 卡片类型/强度覆盖转精确参考。
    final ref = plan.refs.first
        .toPreciseRef(typeOverride: 'costume', strengthOverride: 2);
    expect(ref.type, 'costume');
    expect(ref.strength, 2);
    expect(ref.captionFor(true), 'costume');
  });

  test('卡片解析 useReference 与顶层继承', () {
    final r = parseAiReply(
        '{"reply":"续图","useReference":true,"referenceType":"character",'
        '"prompts":[{"title":"A","baseTag":"1girl","characters":[]},'
        '{"title":"B","baseTag":"1girl","useReference":false,'
        '"referenceStrength":1.6,"characters":[]}]}');
    expect(r.cards.length, 2);
    expect(r.cards[0].useReference, isTrue);
    expect(r.cards[0].referenceType, 'character');
    expect(r.cards[1].useReference, isFalse);
    expect(r.cards[1].referenceStrength, 1.6);
    // 没写就是 null，跟随对话默认；乱写类型不采纳。
    final plain = parseAiReply(
        '{"reply":"x","prompts":[{"baseTag":"1girl","referenceType":"bogus","characters":[]}]}');
    expect(plain.cards.first.useReference, isNull);
    expect(plain.cards.first.referenceType, '');
  });

  test('视觉 content 组装与去图降级', () {
    final content = aiVisionContent('看图', ['data:image/jpeg;base64,AA==']);
    expect(content.length, 2);
    expect(content[1]['type'], 'image_url');
    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': '规则'},
      {'role': 'user', 'content': content},
    ];
    expect(aiMessagesHaveImages(messages), isTrue);
    final stripped = stripAiMessageImages(messages);
    expect(aiMessagesHaveImages(stripped), isFalse);
    expect(stripped[1]['content'], contains('看图'));
    expect(stripped[1]['content'], contains('不支持看图'));
    expect(aiImageMimeFromBytes([0xFF, 0xD8, 0xFF, 0]), 'image/jpeg');
    expect(aiImageMimeFromBytes([0x89, 0x50, 0x4E, 0x47]), 'image/png');
    expect(
        aiImageMimeFromBytes(
            [0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]),
        'image/webp');
  });

  test('视觉设置默认开且往返不回退', () {
    expect(AppSettings().aiVision, isTrue);
    final back =
        AppSettings.fromJson(AppSettings(aiVision: false).toJson());
    expect(back.aiVision, isFalse);
    expect(AppSettings.fromJson({'aiModel': 'm'}).aiVision, isTrue);
  });

  test('系统提示词带视觉与参考图合同', () {
    final withRefs = aiSystemPrompt(
        useNl: true,
        vision: true,
        referenceLabels: ['「凌霜正脸」（角色）'],
        referenceMode: 'precise');
    expect(withRefs, contains('凌霜正脸'));
    expect(withRefs, contains('useReference'));
    expect(withRefs, contains('每张另扣 5 Anlas'));
    final noVision = aiSystemPrompt(useNl: true, vision: false);
    expect(noVision, contains('视觉已关闭'));
    expect(noVision, contains('还没有参考图'));
  });
}
