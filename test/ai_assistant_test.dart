import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/ai_assistant.dart';

void main() {
  test('解析 JSON 合同', () {
    final r = parseAiReply(
        '{"reply":"好","prompts":[{"title":"A","baseTag":"1girl, solo","baseNl":"A girl.","negative":"lowres","characters":[{"name":"凌霜","tag":"girl, grey hair","nl":"She stands.","uc":""}]}]}');
    expect(r.reply, '好');
    expect(r.cards.length, 1);
    expect(r.cards.first.fillPrompt, '1girl, solo, A girl.');
    expect(r.cards.first.toCharSlots(true).first.prompt,
        'girl, grey hair, She stands.');
    expect(r.cards.first.toCharSlots(false).first.prompt, 'girl, grey hair');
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

  test('Base URL 规范化', () {
    expect(AiAssistantClient.normalizeBase('example.com/v1/'),
        'https://example.com/v1');
    expect(AiAssistantClient.normalizeBase('https://a.b/v1'),
        'https://a.b/v1');
  });
}
