import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import 'tags.dart';

/// 补全增强（自研）：个人使用/配对历史本机学习、共现联想、
/// 意图压制、中文容错（同音/首字母/错字）、双拼解码、权重外壳解析。
/// 历史只存本机 documents，不同步、不上传。

class CompletionHistory {
  CompletionHistory._();
  static final CompletionHistory instance = CompletionHistory._();

  final Map<String, int> _use = {};
  final Map<String, Map<String, int>> _pair = {};
  bool _loaded = false;

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/completion_history.json');
  }

  Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        (j['use'] as Map?)?.forEach((k, v) => _use['$k'] = (v as num).toInt());
        (j['pair'] as Map?)?.forEach((k, v) {
          _pair['$k'] =
              (v as Map).map((a, b) => MapEntry('$a', (b as num).toInt()));
        });
      }
    } catch (_) {}
  }

  void record(String tag, List<String> contextTags) {
    final t = tag.toLowerCase();
    _use[t] = (_use[t] ?? 0) + 1;
    for (final c in contextTags) {
      final key = c.toLowerCase();
      if (key == t || key.isEmpty) continue;
      final m = _pair.putIfAbsent(key, () => {});
      m[t] = (m[t] ?? 0) + 1;
    }
    _save();
  }

  Future<void> _save() async {
    try {
      // 防无限膨胀：只保留使用次数前 800 与配对前 400 锚点
      if (_use.length > 800) {
        final sorted = _use.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        _use
          ..clear()
          ..addEntries(sorted.take(800));
      }
      final f = await _file();
      await f.writeAsString(jsonEncode({'use': _use, 'pair': _pair}));
    } catch (_) {}
  }

  /// 最近/常用词（空结果引导用），按使用次数降序。
  List<String> recentTags({int limit = 12}) {
    final sorted = _use.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted.take(limit).map((e) => e.key).toList();
  }

  double score(String tag, List<String> contextTags) {
    final t = tag.toLowerCase();
    var s = log(1 + (_use[t] ?? 0)) * 2.2;
    for (var i = 0; i < contextTags.length; i++) {
      final c = _pair[contextTags[i].toLowerCase()]?[t] ?? 0;
      // 越靠近光标（列表尾部）权重越高
      s += log(1 + c) * (1.2 + i / max(1, contextTags.length));
    }
    return s;
  }

  /// 预计算上下文配对分（v0.8.60 性能）：排序前一次性聚合，
  /// 避免每个候选 × 每个上下文重复查表+log。结果与逐个 score() 等价。
  Map<String, double> contextScores(List<String> contextTags) {
    final out = <String, double>{};
    for (var i = 0; i < contextTags.length; i++) {
      final w = 1.2 + i / max(1, contextTags.length);
      _pair[contextTags[i].toLowerCase()]?.forEach((t, c) {
        out[t] = (out[t] ?? 0) + log(1 + c) * w;
      });
    }
    return out;
  }

  double useScore(String tag) => log(1 + (_use[tag.toLowerCase()] ?? 0)) * 2.2;

  /// 历史里与上下文配对过的标签（联想候选）。
  List<String> pairedWith(List<String> contextTags) {
    final out = <String, int>{};
    for (final c in contextTags) {
      _pair[c.toLowerCase()]?.forEach((t, n) {
        out[t] = (out[t] ?? 0) + n;
      });
    }
    final list = out.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return list.take(12).map((e) => e.key).toList();
  }
}

/// 内置共现联想（人工整理的常见搭配，写完一个推下一个）。
const Map<String, List<String>> kCooccur = {
  'maid': ['maid headdress', 'apron', 'white thighhighs', 'frilled dress'],
  'school uniform': ['pleated skirt', 'serafuku', 'loafers', 'kneehighs'],
  'white dress': ['sun hat', 'summer', 'straw hat', 'sandals'],
  'kimono': ['obi', 'hair ornament', 'sandals', 'wide sleeves'],
  'swimsuit': ['beach', 'ocean', 'wet hair', 'sunglasses'],
  'bikini': ['beach', 'navel', 'wet skin', 'sunlight'],
  'cat ears': ['cat tail', 'animal ears', 'bell collar'],
  'wings': ['halo', 'feathers', 'angel', 'white dress'],
  'halo': ['wings', 'angel', 'white dress'],
  'night': ['moon', 'stars', 'dark sky', 'city lights'],
  'rain': ['umbrella', 'wet hair', 'puddle', 'cloudy sky'],
  'snow': ['winter', 'scarf', 'breath', 'white background'],
  'bed': ['lying', 'pillow', 'blanket', 'indoors'],
  'classroom': ['school uniform', 'desk', 'window', 'indoors'],
  'cafe': ['maid', 'apron', 'coffee', 'indoors'],
  'forest': ['trees', 'sunlight', 'nature', 'outdoors'],
  'beach': ['ocean', 'swimsuit', 'summer', 'blue sky'],
  'long hair': ['hair ribbon', 'braid', 'hair ornament'],
  'silver hair': ['red eyes', 'purple eyes', 'blue eyes'],
  'blonde hair': ['blue eyes', 'green eyes'],
  'red eyes': ['silver hair', 'white hair', 'black hair'],
  'smile': ['blush', 'looking at viewer', 'open mouth'],
  'blush': ['smile', 'embarrassed', 'looking away'],
  'thighhighs': ['skirt', 'zettai ryouiki', 'high heels'],
  'high heels': ['thighhighs', 'dress', 'standing'],
  'cowboy shot': ['standing', 'looking at viewer'],
  'full body': ['standing', 'shoes', 'looking at viewer'],
  'upper body': ['looking at viewer', 'smile'],
  'close-up': ['face', 'looking at viewer', 'detailed face'],
  'from above': ['looking up', 'lying', 'bed'],
  'looking back': ['from behind', 'looking at viewer', 'smile'],
  'sitting': ['chair', 'crossed legs', 'indoors'],
  'standing': ['full body', 'looking at viewer', 'shoes'],
  'lying': ['bed', 'pillow', 'from above'],
  'dress': ['high heels', 'hair ribbon', 'standing'],
  'izayoi sakuya': ['maid', 'maid headdress', 'touhou', 'knife'],
  'hatsune miku': ['vocaloid', 'twintails', 'headphones', 'necktie'],
  'hakurei reimu': ['touhou', 'hair ribbon', 'detached sleeves'],
  'kafka (honkai: star rail)': ['honkai: star rail', 'sunglasses on head'],
};

/// 意图压制：上下文出现否定/状态词时，反义标签降权。
const Map<String, List<String>> kAntonyms = {
  '闭眼': ['open eyes', 'looking at viewer', 'wide eyes'],
  '闭着眼': ['open eyes', 'looking at viewer'],
  '睁眼': ['closed eyes', 'sleeping'],
  '没穿': ['dress', 'school uniform', 'kimono', 'swimsuit'],
  '裸': ['dress', 'school uniform', 'kimono'],
  '夜晚': ['day', 'blue sky', 'sunlight'],
  '白天': ['night', 'moon', 'dark sky'],
  '室内': ['outdoors', 'blue sky', 'beach'],
  '室外': ['indoors', 'bedroom', 'classroom'],
  '站着': ['sitting', 'lying'],
  '坐着': ['standing', 'lying'],
  '躺着': ['standing', 'sitting'],
  '短发': ['long hair', 'very long hair'],
  '长发': ['short hair'],
  '微笑': ['frown', 'angry', 'crying'],
  '哭': ['smile', 'laughing'],
  'closed eyes': ['looking at viewer', 'open eyes'],
  'night': ['day', 'blue sky', 'sunlight'],
  'indoors': ['outdoors', 'blue sky'],
  'outdoors': ['indoors'],
  'standing': ['sitting', 'lying'],
  'sitting': ['standing', 'lying'],
  'long hair': ['short hair'],
  'short hair': ['long hair', 'very long hair'],
};

/// 解析当前段的权重外壳：1.2::tag / {{tag / [[tag / (tag:1.2
/// 返回 (内层查询, 前缀, 后缀)。
(String, String, String) parseWeightShell(String segment) {
  var s = segment.trim();
  var prefix = '';
  var suffix = '';
  final numWeight = RegExp(r'^(-?\d+(?:\.\d+)?::)(.*)$').firstMatch(s);
  if (numWeight != null) {
    prefix = numWeight.group(1)!;
    s = numWeight.group(2)!.trim();
    if (s.endsWith('::')) {
      suffix = '::';
      s = s.substring(0, s.length - 2).trim();
    }
    return (s, prefix, suffix);
  }
  for (final pair in [('{{', '}}'), ('[[', ']]'), ('((', '))')]) {
    if (s.startsWith(pair.$1)) {
      prefix = pair.$1;
      s = s.substring(2).trim();
      if (s.endsWith(pair.$2)) {
        suffix = pair.$2;
        s = s.substring(0, s.length - 2).trim();
      }
      return (s, prefix, suffix);
    }
  }
  if (s.startsWith('(')) {
    prefix = '(';
    s = s.substring(1).trim();
    final m = RegExp(r'^(.*?)(:\d+(?:\.\d+)?\))$').firstMatch(s);
    if (m != null) {
      suffix = m.group(2)!;
      s = m.group(1)!.trim();
    } else if (s.endsWith(')')) {
      suffix = ')';
      s = s.substring(0, s.length - 1).trim();
    }
    return (s, prefix, suffix);
  }
  return (s, '', '');
}

/// 标签分类前缀：artist:/character:/copyright:/general:/meta: 等。
/// 输入 `1::artist:trn_8` 时只拿 `trn_8` 查画师分类，替换时保留
/// `1::artist:` 外壳；整串拿去查词库必然无结果（v0.8.59 修复）。
const Map<String, int> kTagPrefixes = {
  'artist': 1,
  'character': 4,
  'copyright': 3,
  'general': 0,
  'meta': 5,
  'metadata': 5,
};

/// 解析当前段：权重外壳 + 分类前缀。
/// 返回 (查询词, 前缀外壳, 后缀外壳, 强制分类或 null)。
(String, String, String, int?) parseCompletionSegment(String segment) {
  final shell = parseWeightShell(segment);
  var inner = shell.$1;
  var prefix = shell.$2;
  final m = RegExp(r'^([A-Za-z]+):\s*(.*)$').firstMatch(inner);
  if (m != null) {
    final category = kTagPrefixes[m.group(1)!.toLowerCase()];
    if (category != null) {
      prefix = '$prefix${m.group(1)!.toLowerCase()}:';
      inner = m.group(2)!.trim();
      return (inner, prefix, shell.$3, category);
    }
  }
  return (inner, prefix, shell.$3, null);
}

/// 补全插入文本组装：保留外壳、避免 artist: 重复、
/// 光标在闭合符之前时吞掉光标后的闭合符与紧随的逗号，
/// 避免 `1::artist:x, ::,` 之类残留。
/// 返回 (插入文本, 光标后剩余文本)。
(String, String) buildCompletionInsert(
    String prefix, String base, String suffix, String after) {
  var b = base;
  if (prefix.toLowerCase().endsWith('artist:') &&
      b.toLowerCase().startsWith('artist:')) {
    b = b.substring('artist:'.length);
  }
  var rest = after;
  var suf = suffix;
  if (suf.isEmpty) {
    String? closing;
    if (RegExp(r'^-?\d+(?:\.\d+)?::').hasMatch(prefix)) {
      closing = '::';
    } else if (prefix.startsWith('{{')) {
      closing = '}}';
    } else if (prefix.startsWith('[[')) {
      closing = ']]';
    } else if (prefix.startsWith('((')) {
      closing = '))';
    } else if (prefix.startsWith('(')) {
      final m = RegExp(r'^:\d+(?:\.\d+)?\)').firstMatch(rest) ??
          RegExp(r'^\)').firstMatch(rest);
      if (m != null) closing = m.group(0);
    }
    if (closing != null && rest.startsWith(closing)) {
      suf = closing;
      rest = rest.substring(closing.length);
    }
  }
  // 闭合符后紧跟的逗号由插入分隔符代替，避免双逗号
  final trimmed = rest.trimLeft();
  if (trimmed.startsWith(',')) {
    rest = trimmed.substring(1).trimLeft();
  }
  return ('$prefix$b$suf', rest);
}

/// 编辑距离（错字容错）。v0.8.60：两行 DP 代替整表分配，
/// 容错搜索每键对精简词库逐条调用，少分配一个数量级。
int editDistance(String a, String b) {
  if ((a.length - b.length).abs() > 2) return 99;
  var prev = List.generate(b.length + 1, (j) => j);
  var cur = List.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    cur[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      cur[j] = min(min(prev[j] + 1, cur[j - 1] + 1), prev[j - 1] + cost);
    }
    final tmp = prev;
    prev = cur;
    cur = tmp;
  }
  return prev[b.length];
}

/// 补全结果 LRU 缓存（v0.8.60）：退格/重打同一查询直接命中，
/// 不再重跑多源 SQL。容量小、只存本机内存。
class CompletionCache<V> {
  CompletionCache(this.capacity);
  final int capacity;
  final Map<String, V> _map = {};

  V? get(String key) {
    final v = _map.remove(key);
    if (v != null) _map[key] = v; // 命中刷新为最近使用
    return v;
  }

  void put(String key, V value) {
    _map.remove(key);
    _map[key] = value;
    while (_map.length > capacity) {
      _map.remove(_map.keys.first);
    }
  }

  int get length => _map.length;
  void clear() => _map.clear();
}

/// 小鹤双拼解码：两键一音节 → 全拼前缀（用于拼音索引搜索）。
const Map<String, String> _shuangpinFinal = {
  'q': 'iu',
  'w': 'ia',
  'e': 'e',
  'r': 'uan',
  't': 'ue',
  'y': 'un',
  'u': 'u',
  'i': 'i',
  'o': 'uo',
  'p': 'ie',
  'a': 'a',
  's': 'ong',
  'd': 'ai',
  'f': 'en',
  'g': 'eng',
  'h': 'ang',
  'j': 'an',
  'k': 'ao',
  'l': 'iang',
  'z': 'ei',
  'x': 'ie',
  'c': 'iao',
  'v': 'ui',
  'b': 'ou',
  'n': 'in',
  'm': 'ian',
};
const Map<String, String> _shuangpinInitial = {
  'v': 'zh',
  'i': 'ch',
  'u': 'sh',
};

String? decodeShuangpin(String q) {
  final s = q.toLowerCase().replaceAll(' ', '');
  if (s.length < 2 || s.length.isOdd) return null;
  if (!RegExp(r'^[a-z]+$').hasMatch(s)) return null;
  final out = StringBuffer();
  for (var i = 0; i < s.length; i += 2) {
    final ini = _shuangpinInitial[s[i]] ?? s[i];
    final fin = _shuangpinFinal[s[i + 1]];
    if (fin == null) return null;
    out.write('$ini$fin');
  }
  return out.toString();
}

/// 综合排序：匹配强度 + 热度 + 个人历史/配对 + 共现 - 意图压制；
/// 已写标签置顶（UI 标「已写」）。
List<TagItem> rankSuggestions(
  List<TagItem> items,
  String query,
  List<String> contextTags,
  Set<String> written,
) {
  final q = query.trim().toLowerCase();
  final hist = CompletionHistory.instance;
  final suppressed = <String>{};
  final ctxText = '${contextTags.join(' ')} $q'.toLowerCase();
  kAntonyms.forEach((trigger, ants) {
    if (ctxText.contains(trigger.toLowerCase())) suppressed.addAll(ants);
  });
  final cooccur = <String>{};
  for (final c in contextTags) {
    cooccur.addAll(kCooccur[c.toLowerCase()] ?? const []);
  }
  // v0.8.60 性能：分数只算一遍（decorate-sort），旧实现 sort 比较器里
  // 反复调用 score()，1600 候选要算上万次 toLowerCase/log/历史查表，
  // 且每次 build 重排。现在每候选算一次，同分保持原序（稳定）。
  final pairScores = hist.contextScores(contextTags);
  final scored = <(double, int, TagItem)>[];
  for (var i = 0; i < items.length; i++) {
    final t = items[i];
    final en = t.en.toLowerCase();
    var s = log(1 + t.count) * 0.55;
    if (en == q || t.cn == q) {
      s += 30;
    } else if (en.startsWith(q) || t.cn.startsWith(q)) {
      s += 18;
    } else if (en.contains(q) || t.cn.contains(q)) {
      s += 8;
    }
    s += hist.useScore(en) + (pairScores[en] ?? 0);
    if (cooccur.contains(en)) s += 6;
    if (t.source == '联想') s += 4;
    if (suppressed.contains(en)) s -= 25;
    if (written.contains(en)) s += 1000; // 已写置顶
    scored.add((s, i, t));
  }
  scored.sort((a, b) {
    final c = b.$1.compareTo(a.$1);
    return c != 0 ? c : a.$2.compareTo(b.$2);
  });
  return [for (final e in scored) e.$3];
}

/// 联想候选（共现 + 个人配对），按当前输入过滤。
List<TagItem> associationSuggestions(
    List<String> contextTags, String query, Set<String> written) {
  final q = query.trim().toLowerCase();
  final names = <String>{};
  for (final c in contextTags) {
    names.addAll(kCooccur[c.toLowerCase()] ?? const []);
  }
  names.addAll(CompletionHistory.instance.pairedWith(contextTags));
  final out = <TagItem>[];
  for (final n in names) {
    if (written.contains(n)) continue;
    if (q.isNotEmpty && !n.startsWith(q) && !n.contains(q)) continue;
    final known = _liteByEn[n];
    out.add(known != null
        ? TagItem(n, known.cn, '', known.category, known.count, source: '联想')
        : TagItem(n, '', '', 0, 0, source: '联想'));
  }
  return out.take(8).toList();
}

/// 精简词库预计算索引（v0.8.60）：小写名/首词/去空格名/按名查表，
/// 容错与联想每键调用不再重复 split/replaceAll/线性 where。
final Map<String, TagItem> _liteByEn = {for (final t in kTags) t.en: t};
final List<(String, String, String)> _liteForms = [
  for (final t in kTags)
    (
      t.en.toLowerCase(),
      t.en.toLowerCase().split(' ').first,
      t.en.toLowerCase().replaceAll(' ', ''),
    )
];

/// 精简词库容错搜索：错字（编辑距离）、同音/首字母已由拼音字段覆盖，
/// 这里补英文拼写纠错与中文错字。长度差先剪枝再算编辑距离。
List<TagItem> fuzzyLiteSearch(String query) {
  final q = query.trim().toLowerCase();
  if (q.length < 3) return const [];
  final out = <TagItem>[];
  for (var i = 0; i < kTags.length; i++) {
    final t = kTags[i];
    final forms = _liteForms[i];
    final hit = ((q.length - forms.$2.length).abs() <= 1 &&
            editDistance(q, forms.$2) <= 1) ||
        ((q.length - forms.$3.length).abs() <= 2 &&
            editDistance(q, forms.$3) <= 2) ||
        (t.cn.length >= 2 &&
            (q.length - t.cn.length).abs() <= 1 &&
            editDistance(q, t.cn) <= 1);
    if (hit) {
      out.add(TagItem(t.en, t.cn, t.pinyin, t.category, t.count, source: '容错'));
    }
  }
  out.sort((a, b) => b.count.compareTo(a.count));
  return out.take(8).toList();
}

/// 光标所在当前段的内层查询词（P1-2 抽取，逐行镜像 main.dart
/// 提示词面板的段提取：取光标前文本、最后一个逗号之后为当前段，
/// 再剥权重外壳与分类前缀。main.dart 尚未接线，见交付报告）。
/// 光标刚打完逗号 / 段为空 / 只剩外壳（如 `1.2::`、`artist:`）时
/// 返回空串，补全据此抑制——补全只由实际输入字符触发。
String completionSegmentAt(String text, int cursor) {
  final before = text.substring(0, cursor.clamp(0, text.length));
  final segStart = before.lastIndexOf(',') + 1;
  final rawSegment = before.substring(segStart).trim();
  return parseCompletionSegment(rawSegment).$1;
}

/// 是否显示补全（P1-2 抽取，逐行镜像 main.dart 的 showCompletion
/// 条件；main.dart 尚未接线）。抑制情形：总开关关、非提示词页签
/// （tab>=3 或角色位置页）、固定标签模式、画师测试模式、尚未实际
/// 输入（armed 为假，如刚打开面板）、已点 × 关闭、当前段为空
/// （刚打逗号 / 空段）。
bool shouldShowCompletion({
  required bool completionEnabled,
  required int tab,
  required int charSub,
  required bool fixedMode,
  required bool artistTestMode,
  required bool armed,
  required bool dismissed,
  required String segment,
}) {
  final modeSuppress = fixedMode || artistTestMode;
  return completionEnabled &&
      tab < 3 &&
      !(tab == 2 && charSub == 2) &&
      !modeSuppress &&
      armed &&
      !dismissed &&
      segment.isNotEmpty;
}
