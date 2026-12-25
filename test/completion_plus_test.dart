import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/completion_plus.dart';
import 'package:novelai_client/tags.dart';

void main() {
  group('parseWeightShell 权重外壳解析', () {
    test('无外壳原样返回', () {
      expect(parseWeightShell('long hair'), ('long hair', '', ''));
      expect(parseWeightShell('  smile  '), ('smile', '', ''));
      expect(parseWeightShell(''), ('', '', ''));
    });

    test('数字权重 1.2::tag（带/不带结尾 ::）', () {
      expect(parseWeightShell('1.2::long hair'), ('long hair', '1.2::', ''));
      expect(
          parseWeightShell('1.2::long hair::'), ('long hair', '1.2::', '::'));
      expect(parseWeightShell('2::smile::'), ('smile', '2::', '::'));
    });

    test('负权重 -0.5::tag', () {
      expect(parseWeightShell('-0.5::blurry'), ('blurry', '-0.5::', ''));
    });

    test('括号外壳 {{}} / [[]] / (())', () {
      expect(parseWeightShell('{{long hair}}'), ('long hair', '{{', '}}'));
      expect(parseWeightShell('[[long hair]]'), ('long hair', '[[', ']]'));
      expect(parseWeightShell('((long hair))'), ('long hair', '((', '))'));
    });

    test('未闭合括号外壳只剥前缀', () {
      expect(parseWeightShell('{{long hair'), ('long hair', '{{', ''));
      expect(parseWeightShell('[[long hair'), ('long hair', '[[', ''));
    });

    test('单括号 (tag:1.2) 与 (tag)', () {
      expect(parseWeightShell('(long hair:1.2)'), ('long hair', '(', ':1.2)'));
      expect(parseWeightShell('(long hair)'), ('long hair', '(', ')'));
      expect(parseWeightShell('(long hair'), ('long hair', '(', ''));
    });

    test('外壳内空格被修剪', () {
      expect(
          parseWeightShell('1.2:: long hair ::'), ('long hair', '1.2::', '::'));
      expect(parseWeightShell('{{ long hair }}'), ('long hair', '{{', '}}'));
    });
  });

  group('parseCompletionSegment 分类前缀解析', () {
    test('1::artist:trn_8 只查名字、强制画师分类、保留外壳', () {
      expect(parseCompletionSegment('1::artist:trn_8'),
          ('trn_8', '1::artist:', '', 1));
    });

    test('裸 artist: 与大小写/空格容忍', () {
      expect(parseCompletionSegment('artist:wlop'), ('wlop', 'artist:', '', 1));
      expect(
          parseCompletionSegment('Artist: wlop'), ('wlop', 'artist:', '', 1));
    });

    test('其他分类前缀', () {
      expect(parseCompletionSegment('character:sakuya').$4, 4);
      expect(parseCompletionSegment('copyright:touhou').$4, 3);
      expect(parseCompletionSegment('general:smile').$4, 0);
      expect(parseCompletionSegment('meta:highres').$4, 5);
    });

    test('无前缀/未知前缀不强制分类', () {
      expect(parseCompletionSegment('long hair'), ('long hair', '', '', null));
      expect(
          parseCompletionSegment('rating:safe'), ('rating:safe', '', '', null));
    });

    test('括号外壳内 artist:', () {
      expect(parseCompletionSegment('{{artist:wlop}}'),
          ('wlop', '{{artist:', '}}', 1));
    });
  });

  group('buildCompletionInsert 外壳保留插入', () {
    test('光标在 :: 前：吞闭合符与逗号，不重复 artist:', () {
      expect(
          buildCompletionInsert('1::artist:', 'artist:trn_8', '', '::, smile'),
          ('1::artist:trn_8::', 'smile'));
    });

    test('无闭合符时原样保留外壳', () {
      expect(buildCompletionInsert('1::artist:', 'artist:trn_8', '', ''),
          ('1::artist:trn_8', ''));
    });

    test('普通权重换词', () {
      expect(buildCompletionInsert('1.2::', 'smile', '', '::, blush'),
          ('1.2::smile::', 'blush'));
    });
  });

  group('editDistance 编辑距离', () {
    test('相同为 0', () {
      expect(editDistance('smile', 'smile'), 0);
      expect(editDistance('', ''), 0);
    });

    test('替换/插入/删除各计 1', () {
      expect(editDistance('smile', 'smila'), 1); // 替换
      expect(editDistance('smile', 'smiles'), 1); // 插入
      expect(editDistance('smiles', 'smile'), 1); // 删除
      expect(editDistance('cat', 'cut'), 1);
    });

    test('多处差异累加', () {
      expect(editDistance('kitten', 'sitting'), 3);
    });

    test('长度差超过 2 直接返回 99（容错搜索的快速剪枝）', () {
      expect(editDistance('a', 'abcd'), 99);
      expect(editDistance('long hair', 'smile'), 99);
    });
  });

  group('decodeShuangpin 小鹤双拼解码', () {
    test('声母特殊键 v/i/u = zh/ch/sh', () {
      expect(decodeShuangpin('vs'), 'zhong'); // zh + ong
      expect(decodeShuangpin('ui'), 'shi'); // sh + i
      expect(decodeShuangpin('ih'), 'chang'); // ch + ang
    });

    test('普通声母 + 韵母键', () {
      expect(decodeShuangpin('aa'), 'aa'); // a + a
      expect(decodeShuangpin('mf'), 'men'); // m + en
    });

    test('多音节拼接', () {
      expect(decodeShuangpin('vsvs'), 'zhongzhong');
    });

    test('大写与空格容忍', () {
      expect(decodeShuangpin('VS'), 'zhong');
      expect(decodeShuangpin('v s'), 'zhong');
    });

    test('非法输入返回 null', () {
      expect(decodeShuangpin(''), isNull);
      expect(decodeShuangpin('v'), isNull); // 太短
      expect(decodeShuangpin('vsv'), isNull); // 奇数长度
      expect(decodeShuangpin('v1'), isNull); // 非字母
    });
  });

  group('rankSuggestions 排序', () {
    TagItem tag(String en, {int count = 1000, String source = ''}) =>
        TagItem(en, '', '', 0, count, source: source);

    test('已写标签置顶', () {
      final ranked = rankSuggestions(
        [tag('smile', count: 999999), tag('blush')],
        'sm',
        const [],
        {'blush'},
      );
      expect(ranked.first.en, 'blush');
    });

    test('精确匹配压过前缀/包含匹配', () {
      final ranked = rankSuggestions(
        [tag('smiling'), tag('smile'), tag('big smile')],
        'smile',
        const [],
        const {},
      );
      expect(ranked.first.en, 'smile');
    });

    test('意图压制：上下文闭眼时 open eyes 降权', () {
      final ranked = rankSuggestions(
        [tag('open eyes'), tag('smile')],
        '',
        const ['closed eyes'],
        const {},
      );
      expect(ranked.first.en, 'smile');
      expect(ranked.last.en, 'open eyes');
    });

    test('共现联想加分：上下文 maid 时 apron 靠前', () {
      final ranked = rankSuggestions(
        [tag('smile'), tag('apron')],
        '',
        const ['maid'],
        const {},
      );
      expect(ranked.first.en, 'apron');
    });
  });

  group('associationSuggestions 共现联想', () {
    test('maid 联想出围裙等搭配', () {
      final out = associationSuggestions(const ['maid'], '', const {});
      final names = out.map((t) => t.en).toList();
      expect(names, contains('apron'));
      expect(names, contains('maid headdress'));
      expect(out.every((t) => t.source == '联想'), isTrue);
    });

    test('已写标签不再联想', () {
      final out = associationSuggestions(const ['maid'], '', const {'apron'});
      expect(out.map((t) => t.en), isNot(contains('apron')));
    });

    test('按当前输入过滤', () {
      final out = associationSuggestions(const ['maid'], 'apr', const {});
      expect(out.map((t) => t.en), ['apron']);
    });

    test('无上下文无联想', () {
      expect(associationSuggestions(const [], '', const {}), isEmpty);
    });
  });

  group('v0.8.60 性能优化', () {
    test('CompletionCache LRU：命中刷新、超容淘汰最旧', () {
      final c = CompletionCache<int>(3);
      c.put('a', 1);
      c.put('b', 2);
      c.put('c', 3);
      expect(c.get('a'), 1); // a 变最近使用
      c.put('d', 4); // 淘汰最旧的 b
      expect(c.get('b'), isNull);
      expect(c.get('a'), 1);
      expect(c.get('d'), 4);
      expect(c.length, 3);
      c.put('a', 10); // 同键更新不增容
      expect(c.length, 3);
      expect(c.get('a'), 10);
    });

    test('rankSuggestions 1600 候选排序基准（预计算分数）', () {
      // 基准说明：旧实现 sort 比较器内反复 score()，1600 候选约
      // 上万次 toLowerCase/log/历史查表；新实现每候选只算一次。
      // 阈值放宽防 CI 抖动，只拦数量级退化。
      final items = [
        for (var i = 0; i < 1600; i++)
          TagItem('tag_$i hair', '发$i', '', i % 6, 1600 - i)
      ];
      final sw = Stopwatch()..start();
      late List<TagItem> ranked;
      for (var r = 0; r < 20; r++) {
        ranked = rankSuggestions(
            items, 'hair', const ['maid', 'smile', 'night'], const {});
      }
      sw.stop();
      expect(ranked.length, 1600);
      // ignore: avoid_print
      print('rank 1600x20: ${sw.elapsedMilliseconds}ms');
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });

    test('rankSuggestions 同分保持原序（稳定排序）', () {
      TagItem t(String en) => TagItem(en, '', '', 0, 100);
      final ranked =
          rankSuggestions([t('aa'), t('ab'), t('ac')], 'a', const [], const {});
      expect(ranked.map((e) => e.en).toList(), ['aa', 'ab', 'ac']);
    });

    test('fuzzyLiteSearch 容错仍命中且长度剪枝不误杀', () {
      final out = fuzzyLiteSearch('smila');
      expect(out.map((e) => e.en), contains('smile'));
      expect(fuzzyLiteSearch('zzzzzz'), isEmpty);
    });

    test('searchTags 预计算索引结果不变', () {
      expect(searchTags('silver', null).first.en, 'silver hair');
      expect(
          searchTags('yinfa', null).map((e) => e.en), contains('silver hair'));
      expect(searchTags('yf', null).map((e) => e.en), contains('silver hair'));
    });
  });

  group('补全抑制（P1-2：只实际输入触发，固定/画师模式抑制）', () {
    bool show({
      bool enabled = true,
      int tab = 0,
      int charSub = 0,
      bool fixed = false,
      bool artistTest = false,
      bool armed = true,
      bool dismissed = false,
      String segment = 'sm',
    }) =>
        shouldShowCompletion(
          completionEnabled: enabled,
          tab: tab,
          charSub: charSub,
          fixedMode: fixed,
          artistTestMode: artistTest,
          armed: armed,
          dismissed: dismissed,
          segment: segment,
        );

    test('当前段提取：逗号后为空段（刚打逗号/空段）段为空', () {
      expect(completionSegmentAt('1girl,', 6), '');
      expect(completionSegmentAt('1girl, ', 7), '');
      expect(completionSegmentAt('1girl, ,', 8), '');
      expect(completionSegmentAt('', 0), '');
      expect(completionSegmentAt('   ', 3), '');
      expect(completionSegmentAt(',', 1), '');
    });

    test('当前段提取：实际输入字符才有段，光标位置决定段', () {
      expect(completionSegmentAt('1girl, sm', 9), 'sm');
      expect(completionSegmentAt('smile, blush', 3), 'smi');
      expect(completionSegmentAt('smile', 5), 'smile');
      // 只剩外壳不算实际输入
      expect(completionSegmentAt('1girl, 1.2::', 12), '');
      expect(completionSegmentAt('artist:', 7), '');
      expect(completionSegmentAt('artist:w', 8), 'w');
    });

    test('逗号/空段抑制：armed 也抑制，输入字符后才显示', () {
      expect(show(segment: completionSegmentAt('1girl, ', 7)), isFalse);
      expect(show(segment: completionSegmentAt('1girl, s', 8)), isTrue);
      expect(show(segment: ''), isFalse);
    });

    test('固定标签 / 画师测试模式抑制，关掉恢复', () {
      expect(show(fixed: true), isFalse);
      expect(show(artistTest: true), isFalse);
      expect(show(fixed: true, artistTest: true), isFalse);
      expect(show(), isTrue);
    });

    test('未实际输入（未 armed）/ 已关闭 / 总开关关均抑制', () {
      expect(show(armed: false), isFalse);
      expect(show(dismissed: true), isFalse);
      expect(show(enabled: false), isFalse);
    });

    test('页签抑制：tab>=3 与角色位置页不显示，正/负/角色正负显示', () {
      expect(show(tab: 3), isFalse);
      expect(show(tab: 2, charSub: 2), isFalse);
      expect(show(tab: 0), isTrue);
      expect(show(tab: 1), isTrue);
      expect(show(tab: 2, charSub: 0), isTrue);
      expect(show(tab: 2, charSub: 1), isTrue);
    });
  });
}
