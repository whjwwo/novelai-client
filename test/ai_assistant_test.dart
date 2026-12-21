import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/ai_assistant.dart';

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

  test('对话往返保留草稿与错误标记', () {
    final conv = AiConversation(id: '9', title: 'T', draft: '没发完', messages: [
      AiMessage(role: 'assistant', text: '坏了', error: true),
    ]);
    final back = AiConversation.fromJson(conv.toJson());
    expect(back.draft, '没发完');
    expect(back.messages.first.error, isTrue);
  });
}
