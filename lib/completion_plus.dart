import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import 'json_file_store.dart';
import 'prompt_tools.dart';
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

  // P1-6：共用 JsonFileStore（串行+tmp+rename+损坏留档+禁覆盖）。
  late final JsonFileStore _store = JsonFileStore.provider(() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/completion_history.json');
  });

  Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final result = await _store.read();
      final j = result.data;
      if (j is Map) {
        (j['use'] as Map?)?.forEach((k, v) {
          if (v is num) _use['$k'] = v.toInt();
        });
        (j['pair'] as Map?)?.forEach((k, v) {
          if (v is Map) {
            _pair['$k'] = {
              for (final e in v.entries)
                if (e.value is num) '${e.key}': (e.value as num).toInt(),
            };
          }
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

  bool _saving = false;
  bool _saveDirty = false;

  /// record 高频触发：合并并发保存，写完若又有新记录再补写一轮，
  /// 不在 JsonFileStore 串行链上排一长串全量写。
  Future<void> _save() async {
    if (_saving) {
      _saveDirty = true;
      return;
    }
    _saving = true;
    try {
      do {
        _saveDirty = false;
        // 防无限膨胀：只保留使用次数前 800 与配对前 400 锚点
        if (_use.length > 800) {
          final sorted = _use.entries.toList()
            ..sort((a, b) => b.value.compareTo(a.value));
          _use
            ..clear()
            ..addEntries(sorted.take(800));
        }
        await _store.write({'use': _use, 'pair': _pair});
      } while (_saveDirty);
    } catch (_) {
    } finally {
      _saving = false;
    }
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

/// 光标所在当前段的补全上下文（审计附录3 P1-1/P1-2）。
///
/// 段提取走壳感知扫描，不再裸 `lastIndexOf(',')`：光标在权重组
/// `1.2::pale skin, bl|ush, smile::` 内时，当前段是组内子段 `bl`，
/// 插入只替换该子段（吞掉光标后词尾 `ush`），组壳与组内其它词
/// 原样保留，不再拼出 `1.2::pale skin, blush, ::` 或残留碎片。
/// `{{a, b}}`、`[[a, b]]`、`(a, b:1.2)` 同理。
class CompletionContext {
  /// 内层查询词（已剥权重外壳与分类前缀）。
  final String query;

  /// 插入时保留的前缀外壳（如 `1.2::`、`1::artist:`、`{{`）。
  /// 组内非首子段为空（壳在组首，不重复拼）。
  final String prefix;

  /// 插入时保留的后缀外壳（如 `::`、`}}`、`:1.2)`）；光标后原有
  /// 的闭合符已被 [replaceEnd] 吞掉，靠这里拼回。
  final String suffix;

  /// 分类前缀强制的候选分类（artist: 等），无则 null。
  final int? forcedCategory;

  /// 原文中当前段的可替换区间 [replaceStart, replaceEnd)：
  /// 含段首外壳（首子段时）与光标后词尾、闭合符。
  final int replaceStart;
  final int replaceEnd;

  const CompletionContext({
    required this.query,
    required this.prefix,
    required this.suffix,
    required this.forcedCategory,
    required this.replaceStart,
    required this.replaceEnd,
  });
}

typedef _ShellFrame = ({String kind, int openStart, int openEnd, bool group});

/// 扫描 text[0..end) 的外壳栈与各深度最后一个段界逗号位置。
/// 段界逗号：不在圆括号内的逗号（角色名 `(honkai: star rail)`
/// 内的逗号不切段，与 splitPromptSegments 口径一致）。
({List<_ShellFrame> stack, Map<int, int> lastCommaAtDepth}) _scanShells(
    String text, int end) {
  final stack = <_ShellFrame>[];
  final lastComma = <int, int>{};
  var i = 0;
  while (i < end) {
    final two = i + 1 < text.length ? text.substring(i, i + 2) : '';
    if (two == '{{' || two == '[[' || two == '((') {
      stack.add((
        kind: two == '{{' ? 'brace' : (two == '[[' ? 'bracket' : 'dparen'),
        openStart: i,
        openEnd: i + 2, group: true,
      ));
      i += 2;
      continue;
    }
    if (two == '}}' || two == ']]' || two == '))') {
      final kind = two == '}}' ? 'brace' : (two == ']]' ? 'bracket' : 'dparen');
      if (stack.isNotEmpty && stack.last.kind == kind) stack.removeLast();
      i += 2;
      continue;
    }
    if (two == '::') {
      if (stack.isNotEmpty && stack.last.kind == 'weight') {
        stack.removeLast();
      } else {
        // 数字权重开壳：:: 前紧贴数字（1.2:: / -0.8::）。
        final m = RegExp(r'-?\d+(?:\.\d+)?$')
            .firstMatch(text.substring(0, i));
        if (m != null) {
          stack.add((kind: 'weight', openStart: m.start, openEnd: i + 2, group: true));
        }
      }
      i += 2;
      continue;
    }
    final ch = text[i];
    if (ch == '(') {
      // 段首圆括号是权重组 (a, b:1.2)，组内逗号切段；标签后圆括号是
      // 角色名限定 kafka (honkai: star rail)，组内逗号不切段。
      var j = i - 1;
      while (j >= 0 && text[j] == ' ') j--;
      final groupParen = j < 0 ||
          ',{[('.contains(text[j]) ||
          (j >= 1 && text.substring(j - 1, j + 1) == '::');
      stack.add(
          (kind: 'paren', openStart: i, openEnd: i + 1, group: groupParen));
    } else if (ch == ')') {
      if (stack.isNotEmpty && stack.last.kind == 'paren') stack.removeLast();
    } else if (ch == ',' && (stack.isEmpty || stack.last.group)) {
      lastComma[stack.length] = i;
    }
    i++;
  }
  return (stack: stack, lastCommaAtDepth: lastComma);
}

/// 光标处当前段上下文。光标刚打完逗号 / 段为空 / 只剩外壳
/// （如 `1.2::`、`artist:`）时 query 为空串，补全据此抑制——
/// 补全只由实际输入字符触发。
CompletionContext completionContextAt(String text, int cursor) {
  final cur = cursor.clamp(0, text.length);
  final scan = _scanShells(text, cur);
  final stack = scan.stack;
  final depth = stack.length;
  final frame = stack.isEmpty ? null : stack.last;
  final comma = scan.lastCommaAtDepth[depth];
  final int replaceStart;
  if (comma != null && comma >= (frame?.openEnd ?? 0)) {
    // 组内/顶层非首子段：从逗号后（跳过空格）起替换，壳不重复拼。
    var s = comma + 1;
    while (s < cur && text[s] == ' ') s++;
    replaceStart = s;
  } else if (frame != null) {
    // 壳内首子段：替换区间含壳首，插入时把壳拼回。
    replaceStart = frame.openStart;
  } else {
    var s = 0;
    while (s < cur && text[s] == ' ') s++;
    replaceStart = s;
  }
  final raw = text.substring(replaceStart, cur);
  final parsed = parseCompletionSegment(raw.trim());
  // 非首子段 raw 不含壳，parsed 前缀只有分类前缀，正确；
  // 首子段 raw 含壳，parsed 前缀即壳+分类。
  final prefix = parsed.$2;
  var suffix = parsed.$3;

  // 向前扫光标后：吞当前段词尾，直到同深度段界逗号或本壳闭合符。
  var replaceEnd = text.length;
  final fwd = List<_ShellFrame>.of(stack);
  var i = cur;
  while (i < text.length) {
    final two = i + 1 < text.length ? text.substring(i, i + 2) : '';
    // 本壳闭合符（深度恰为光标深度时）：吞掉并记为 suffix 拼回。
    if (fwd.length == depth && frame != null) {
      String? closing;
      if (frame.kind == 'weight' && two == '::') closing = '::';
      if (frame.kind == 'brace' && two == '}}') closing = '}}';
      if (frame.kind == 'bracket' && two == ']]') closing = ']]';
      if (frame.kind == 'dparen' && two == '))') closing = '))';
      if (frame.kind == 'paren') {
        final m = RegExp(r'^:\d+(?:\.\d+)?\)').firstMatch(text.substring(i)) ??
            (text[i] == ')' ? RegExp(r'^\)').firstMatch(text.substring(i)) : null);
        if (m != null) closing = m.group(0);
      }
      if (closing != null) {
        suffix = closing;
        replaceEnd = i + closing.length;
        break;
      }
    }
    if (two == '{{' || two == '[[' || two == '((') {
      fwd.add((
        kind: two == '{{' ? 'brace' : (two == '[[' ? 'bracket' : 'dparen'),
        openStart: i,
        openEnd: i + 2, group: true,
      ));
      i += 2;
      continue;
    }
    if (two == '}}' || two == ']]' || two == '))') {
      final kind = two == '}}' ? 'brace' : (two == ']]' ? 'bracket' : 'dparen');
      if (fwd.length > depth && fwd.last.kind == kind) {
        fwd.removeLast();
        i += 2;
        continue;
      }
      // 外层壳闭合：当前段到此为止，不吞外层闭合符。
      replaceEnd = i;
      break;
    }
    if (two == '::') {
      if (fwd.length > depth && fwd.last.kind == 'weight') {
        fwd.removeLast();
      } else if (fwd.length == depth && frame?.kind != 'weight') {
        final m =
            RegExp(r'-?\d+(?:\.\d+)?$').firstMatch(text.substring(0, i));
        if (m != null && m.start >= cur) {
          fwd.add((kind: 'weight', openStart: m.start, openEnd: i + 2, group: true));
        }
      }
      i += 2;
      continue;
    }
    final ch = text[i];
    if (ch == '(') {
      fwd.add((kind: 'paren', openStart: i, openEnd: i + 1, group: true));
    } else if (ch == ')') {
      if (fwd.length > depth && fwd.last.kind == 'paren') {
        fwd.removeLast();
      } else {
        replaceEnd = i; // 外层圆括号闭合，不吞
        break;
      }
    } else if (ch == ',' &&
        fwd.length == depth &&
        (frame == null || frame.group)) {
      replaceEnd = i;
      break;
    }
    i++;
  }
  // 段尾空格一并吞掉（闭合符前的空格已含在区间内时不回退过光标）。
  if (suffix.isEmpty) {
    while (replaceEnd > cur && text[replaceEnd - 1] == ' ') {
      replaceEnd--;
    }
  }
  return CompletionContext(
    query: parsed.$1,
    prefix: prefix,
    suffix: suffix,
    forcedCategory: parsed.$4,
    replaceStart: replaceStart,
    replaceEnd: replaceEnd,
  );
}

/// 光标所在当前段的内层查询词（completionContextAt 的简版）。
String completionSegmentAt(String text, int cursor) =>
    completionContextAt(text, cursor).query;

/// 把补全词插入光标处当前段：替换整段（含光标后词尾，P1-1），
/// 保留权重/分类外壳（P1-2），artist: 不重复。返回 (新文本, 新光标)。
/// 段后已有逗号时不另加分隔符，光标落到逗号后；段后为空时补
/// `, ` 并把光标放其后，方便接着打下一个标签（既有手感）。
(String, int) applyCompletionInsert(String text, int cursor, String base) {
  final ctx = completionContextAt(text, cursor);
  var b = base;
  if (ctx.prefix.toLowerCase().endsWith('artist:') &&
      b.toLowerCase().startsWith('artist:')) {
    b = b.substring('artist:'.length);
  }
  final insert = '${ctx.prefix}$b${ctx.suffix}';
  var head = text.substring(0, ctx.replaceStart);
  final tail = text.substring(ctx.replaceEnd);
  if (head.endsWith(',')) head = '$head ';
  if (tail.startsWith(',')) {
    final sep = RegExp(r'^,\s*').firstMatch(tail)!.group(0)!;
    return ('$head$insert$tail', head.length + insert.length + sep.length);
  }
  if (tail.isEmpty) {
    final newText = '$head$insert, ';
    return (newText, newText.length);
  }
  return ('$head$insert$tail', head.length + insert.length);
}

/// 已写标签（联想/历史/已写置顶用，P1-2）：顶层分段后逐段剥壳，
/// 权重组内子标签逐个展开并剥壳——`1.2::pale skin, blush::` 给出
/// pale skin 与 blush，不再漏出 `blush::` 半截。保持出现顺序，
/// 排除当前查询词本身。
List<String> writtenCompletionTags(String text, {String exclude = ''}) {
  final out = <String>[];
  void addSegment(String segment) {
    final s = segment.trim();
    if (s.isEmpty) return;
    final shell = parseWeightShell(s);
    if (shell.$2.isNotEmpty) {
      // 有外壳：内层再顶层分段递归（组内多词逐个展开）。
      for (final inner in splitPromptSegments(shell.$1)) {
        addSegment(inner);
      }
      return;
    }
    final parts = splitPromptSegments(s);
    if (parts.length > 1) {
      for (final p in parts) {
        addSegment(p);
      }
      return;
    }
    final tag = parseCompletionSegment(s).$1.trim().toLowerCase();
    if (tag.isNotEmpty) out.add(tag);
  }

  for (final seg in splitPromptSegments(text)) {
    addSegment(seg);
  }
  final ex = exclude.trim().toLowerCase();
  if (ex.isNotEmpty) out.removeWhere((e) => e == ex);
  return out;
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
