import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/ai_assistant.dart';
import 'package:novelai_client/ai_tavern_preset.dart';
import 'package:novelai_client/characters.dart';
import 'package:novelai_client/completion_plus.dart';
import 'package:novelai_client/explore_logic.dart';
import 'package:novelai_client/json_file_store.dart';
import 'package:novelai_client/presets.dart';
import 'package:novelai_client/prompt_tools.dart';

void main() {
  group('P1-1/P1-2 补全中段插入与壳内分段', () {
    test('词中间插入吞词尾，不残留碎片', () {
      final (text, cursor) = applyCompletionInsert('blush, smile', 3, 'blush');
      expect(text, 'blush, smile');
      expect(cursor, 7);
    });

    test('词尾插入与文首插入无前导空格', () {
      expect(
          applyCompletionInsert('smile, bl', 9, 'blush').$1, 'smile, blush, ');
      expect(applyCompletionInsert('bl', 2, 'blush').$1, 'blush, ');
    });

    test('权重组内子段：段提取与插入保留组壳', () {
      const src = '1.2::pale skin, blush, smile::';
      final cursor = src.indexOf('blush') + 2;
      expect(completionSegmentAt(src, cursor), 'bl');
      final (text, _) = applyCompletionInsert(src, cursor, 'blush');
      expect(text, src);
    });

    test('权重组首/末子段插入', () {
      expect(applyCompletionInsert('1.2::bl, smile::', 6, 'blush').$1,
          '1.2::blush, smile::');
      const src = '1.2::pale skin, bl::';
      expect(applyCompletionInsert(src, src.indexOf('bl') + 2, 'blush').$1,
          '1.2::pale skin, blush::, ');
    });

    test('花括号与圆括号权重组', () {
      const brace = '{{pale skin, bl}}';
      expect(applyCompletionInsert(brace, brace.indexOf('bl') + 2, 'blush').$1,
          '{{pale skin, blush}}, ');
      const paren = '(pale skin, bl:1.2)';
      expect(completionSegmentAt(paren, paren.indexOf('bl') + 2), 'bl');
      expect(applyCompletionInsert(paren, paren.indexOf('bl') + 2, 'blush').$1,
          '(pale skin, blush:1.2), ');
    });

    test('artist 外壳保留且不重复', () {
      const src = '1::artist:tr::';
      expect(applyCompletionInsert(src, 12, 'artist:trn_8').$1,
          '1::artist:trn_8::, ');
      expect(completionContextAt(src, 12).forcedCategory, 1);
    });

    test('已写标签展开权重组并剥壳', () {
      expect(
          writtenCompletionTags('1.2::pale skin, blush::, smile, {{wet skin}}'),
          ['pale skin', 'blush', 'smile', 'wet skin']);
      expect(writtenCompletionTags('smile, bl', exclude: 'bl'), ['smile']);
    });
  });

  group('P1-3 固定串整段合并与防重叠', () {
    test('整段相等去重，子串不误删', () {
      final (merged, kept) =
          mergeFixedSegments(['blush'], 'body blush, blushing, blush, smile');
      expect(merged, 'blush, body blush, blushing, smile');
      expect(kept, ['blush']);
    });

    test('固定组内子标签整段去重，固定彼此去重', () {
      final (merged, kept) =
          mergeFixedSegments(['1.2::blush, smile::', 'blush'], 'smile, wink');
      expect(merged, '1.2::blush, smile::, wink');
      expect(kept.length, 1);
    });

    test('重叠判断：子标签与词界子串', () {
      expect(fixedSegmentsOverlap(['blush, smile'], 'smile'), isTrue);
      expect(fixedSegmentsOverlap(['body blush'], 'blush'), isTrue);
      expect(fixedSegmentsOverlap(['blush'], 'body blush'), isTrue);
      expect(fixedSegmentsOverlap(['blush'], 'smile'), isFalse);
      expect(fixedSegmentsOverlap(['long hair'], 'hair ribbon'), isFalse);
    });
  });

  group('P1-6 JsonFileStore', () {
    late Directory dir;
    late File file;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('json_store_test');
      file = File('${dir.path}/data.json');
    });
    tearDown(() async => dir.delete(recursive: true));

    test('写读往返 + 并发串行不踩', () async {
      final store = JsonFileStore(file);
      await Future.wait([
        for (var i = 0; i < 10; i++) store.write({'v': i}),
      ]);
      final result = await store.read();
      expect((result.data as Map)['v'], 9);
      expect(await File('${file.path}.bak').exists(), isTrue);
    });

    test('损坏留档并回退 bak', () async {
      final store = JsonFileStore(file);
      await store.write({'v': 1});
      await store.write({'v': 2});
      await file.writeAsString('{broken');
      final result = await store.read();
      expect(result.corrupt, isTrue);
      expect(result.recoveredFromBackup, isTrue);
      expect((result.data as Map)['v'], 1);
      expect(result.archivedCorruptPath, isNotNull);
      expect(await File(result.archivedCorruptPath!).readAsString(), '{broken');
    });

    test('损坏无 bak：留档保留，之后保存不覆盖留档', () async {
      final store = JsonFileStore(file);
      await file.writeAsString('not json');
      final result = await store.read();
      expect(result.corrupt, isTrue);
      expect(result.data, isNull);
      await store.write({'fresh': true});
      expect(jsonDecode(await file.readAsString()), {'fresh': true});
      expect(
          await File(result.archivedCorruptPath!).readAsString(), 'not json');
    });

    test('delete 清主文件与 bak', () async {
      final store = JsonFileStore(file);
      await store.write({'v': 1});
      await store.write({'v': 2});
      await store.delete();
      expect(await file.exists(), isFalse);
      expect(await File('${file.path}.bak').exists(), isFalse);
      expect((await store.read()).data, isNull);
    });
  });

  group('P1-7/P1-8 酒馆导入与宏', () {
    test('injection 保留+警告、prompt_order 选 100001 组、重复 id 去重', () {
      final result = parseSillyTavernPreset({
        'top_k': 40,
        'prompts': [
          {
            'identifier': 'a',
            'name': 'A',
            'content': 'first',
            'injection_position': 1,
            'injection_depth': 2,
            'injection_order': 50,
            'forbid_overrides': true,
          },
          {'identifier': 'a', 'name': 'A2', 'content': 'dup'},
          {'identifier': 'b', 'name': 'B', 'content': 'bee'},
        ],
        'prompt_order': [
          {
            'character_id': 999,
            'order': [
              {'identifier': 'b', 'enabled': true},
            ],
          },
          {
            'character_id': 100001,
            'order': [
              {'identifier': 'a', 'enabled': true},
              {'identifier': 'a', 'enabled': true},
              {'identifier': 'b', 'enabled': false},
            ],
          },
        ],
      });
      expect(result.preset.entries.map((e) => e.id), ['a', 'b']);
      final a = result.preset.entries.first;
      expect(a.content, 'first');
      expect(a.injectionPosition, 1);
      expect(a.injectionDepth, 2);
      expect(result.warnings.join('\n'), contains('in-chat'));
      expect(result.warnings.join('\n'), contains('identifier 重复'));
      expect(result.warnings.join('\n'), contains('prompt_order'));
      expect(result.warnings.join('\n'), contains('top_k'));
      // 导出写回 injection，往返不丢
      final exported = result.preset.toSillyTavernJson();
      final prompts = exported['prompts'] as List;
      expect((prompts.first as Map)['injection_position'], 1);
      expect((prompts.first as Map)['injection_depth'], 2);
      // in-chat 条目组装进 post
      final built = buildAiTavernMessages(result.preset);
      expect(built.post.map((m) => m['content']), contains('first'));
    });

    test('未知宏保留原文，不吃 NAI {{权重}}', () {
      final preset = builtinAiTavernPreset()..userName = '谢';
      final out = expandTavernMacros(
        '{{user}} {{blush}} {{unknown_macro}} [[smile]]',
        preset: preset,
        variables: {},
      );
      expect(out, '谢 {{blush}} {{unknown_macro}} [[smile]]');
    });
  });

  group('P1-5 内置规则原文更新状态', () {
    AiRule builtin(String content) => AiRule(
        id: 'builtin-x',
        name: 'X',
        content: content,
        builtin: true,
        builtinHash: ruleContentHash(content));

    test('四种状态', () {
      final current = builtin('new text');
      // 一致
      expect(builtinRuleUpdateState(builtin('new text'), current),
          BuiltinRuleUpdate.none);
      // 原文更新、用户没改（存档是旧原文+旧哈希）
      expect(builtinRuleUpdateState(builtin('old text'), current),
          BuiltinRuleUpdate.updated);
      // 原文更新且用户改过
      final edited = builtin('old text')..content = 'my edit';
      expect(
          builtinRuleUpdateState(edited, current), BuiltinRuleUpdate.conflict);
      // 用户改过但原文没变
      final editedOnly = builtin('new text')..content = 'my edit';
      expect(
          builtinRuleUpdateState(editedOnly, current), BuiltinRuleUpdate.none);
      // 旧存档无哈希
      final legacy = AiRule(
          id: 'builtin-x', name: 'X', content: 'whatever', builtin: true);
      expect(builtinRuleUpdateState(legacy, current),
          BuiltinRuleUpdate.legacyDiff);
    });

    test('builtinHash 往返', () {
      final r = builtin('abc');
      expect(AiRule.fromJson(r.toJson()).builtinHash, r.builtinHash);
    });
  });

  group('P1-9 双站排序', () {
    test('Gel 隐藏 fav 且存量回落，Dan 保留', () {
      expect(exploreSortOptions('gelbooru'), isNot(contains('fav')));
      expect(exploreSortOptions('danbooru'), contains('fav'));
      expect(effectiveExploreSort('gelbooru', 'fav'), 'new');
      expect(effectiveExploreSort('danbooru', 'fav'), 'fav');
      expect(effectiveExploreSort('gelbooru', 'score'), 'score');
      expect(effectiveExploreSort('danbooru', 'bogus'), 'new');
    });

    test('双站搜索标签分开验：Dan fav 真排序，Gel 无假标签', () {
      expect(
          booruSearchTags(
              source: 'danbooru', query: '1girl', ratingMax: 'g', sort: 'fav'),
          contains('order:favcount'));
      expect(
          booruSearchTags(
              source: 'gelbooru', query: '1girl', ratingMax: 'g', sort: 'fav'),
          isNot(contains('sort:favcount')));
    });
  });

  group('P1-10 预设参数校验与确认扩围', () {
    test('clamp + 白名单', () {
      final preset = PromptPreset(
        id: 'p',
        name: '坏参数',
        prompt: 'x',
        width: 99999,
        height: 10,
        steps: 999,
        cfg: -5,
        sampler: 'bogus',
        quality: 'ultra',
        ucPreset: 'bogus',
        model: 'unknown-model',
      );
      final (fixed, notes) =
          sanitizePresetParams(preset, modelIds: ['nai-diffusion-5-full']);
      expect(fixed.width, 4096);
      expect(fixed.height, 64);
      expect(fixed.steps, 50);
      expect(fixed.cfg, 1);
      expect(fixed.sampler, isNull);
      expect(fixed.quality, isNull);
      expect(fixed.ucPreset, isNull);
      expect(fixed.model, isNull);
      expect(notes.length, greaterThanOrEqualTo(7));
    });

    test('合法参数原样保留', () {
      final preset = PromptPreset(
          id: 'p',
          name: '好',
          prompt: 'x',
          width: 832,
          steps: 23,
          cfg: 5,
          sampler: 'k_euler_ancestral',
          quality: 'light');
      final (fixed, notes) = sanitizePresetParams(preset);
      expect(notes, isEmpty);
      expect(fixed.width, 832);
      expect(fixed.sampler, 'k_euler_ancestral');
    });

    test('确认扩到 uc/char/params', () {
      final preset = PromptPreset(
        id: 'p',
        name: '预设',
        prompt: 'same',
        uc: 'new uc',
        characters: [CharSlotData(prompt: 'girl, red hair')],
        steps: 28,
      );
      final diffs = presetApplyDiffs(
        preset,
        currentPrompt: 'same',
        currentUc: 'old uc',
        currentChar: '',
        currentCharacters: [CharSlotData(prompt: 'girl, blue hair')],
        currentParams: {'steps': 23},
      );
      expect(diffs, containsAll(['负面提示词', '角色栏', '生成参数']));
      expect(diffs, isNot(contains('正面提示词')));
    });
  });
}
