import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/characters.dart';

void main() {
  test('旧单角色迁移', () {
    final l = decodeCharacters(null, 'red eyes');
    expect(l.length, 1);
    expect(l.first.prompt, 'red eyes');
  });
  test('多角色 captions 与负面对齐', () {
    final all = [
      CharSlotData(prompt: 'red eyes', uc: 'blue eyes', x: 0.25, y: 0.5),
      CharSlotData(prompt: 'boy, black hair', x: 0.75, y: 0.5),
      CharSlotData(prompt: 'disabled', enabled: false),
      CharSlotData(prompt: ''),
    ];
    final caps = charCaptions(all);
    expect(caps.length, 2);
    expect(caps[0]['char_caption'], 'girl, red eyes');
    expect(caps[1]['char_caption'], 'boy, black hair');
    expect(charNegativeCaptions(all).length, 2);
    expect(useCharCoords(all), isTrue);
    expect(joinedCharPrompt(all), 'red eyes | boy, black hair');
  });
  test('位置由 AI 决定：不发送手动坐标', () {
    final all = [
      CharSlotData(prompt: 'red eyes', x: 0.25, y: 0.25),
      CharSlotData(prompt: 'boy', x: 0.75, y: 0.75),
    ];
    expect(useCharCoords(all, autoPosition: true), isFalse);
    expect(charCaptions(all, autoPosition: true)[0]['centers'],
        [
          {'x': 0.5, 'y': 0.5}
        ]);
    expect(useCharCoords(all), isTrue);
  });
  test('删光角色后空列表不复活', () {
    expect(decodeCharacters([], 'red eyes'), isEmpty);
  });
  test('json 往返', () {
    final c = CharSlotData(prompt: 'a', uc: 'b', x: 0.1, y: 0.9, enabled: false);
    final d = CharSlotData.fromJson(c.toJson());
    expect(d.prompt, 'a');
    expect(d.enabled, isFalse);
    expect(d.x, 0.1);
  });
}
