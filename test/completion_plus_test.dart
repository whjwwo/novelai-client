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
      expect(parseWeightShell('1.2::long hair::'),
          ('long hair', '1.2::', '::'));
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
      expect(parseWeightShell('(long hair:1.2)'),
          ('long hair', '(', ':1.2)'));
      expect(parseWeightShell('(long hair)'), ('long hair', '(', ')'));
      expect(parseWeightShell('(long hair'), ('long hair', '(', ''));
    });

    test('外壳内空格被修剪', () {
      expect(parseWeightShell('1.2:: long hair ::'),
          ('long hair', '1.2::', '::'));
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
      expect(parseCompletionSegment('Artist: wlop'),
          ('wlop', 'artist:', '', 1));
    });

    test('其他分类前缀', () {
      expect(parseCompletionSegment('character:sakuya').$4, 4);
      expect(parseCompletionSegment('copyright:touhou').$4, 3);
      expect(parseCompletionSegment('general:smile').$4, 0);
      expect(parseCompletionSegment('meta:highres').$4, 5);
    });

    test('无前缀/未知前缀不强制分类', () {
      expect(parseCompletionSegment('long hair'),
          ('long hair', '', '', null));
      expect(parseCompletionSegment('rating:safe'),
          ('rating:safe', '', '', null));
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
      final out =
          associationSuggestions(const ['maid'], '', const {'apron'});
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
}
