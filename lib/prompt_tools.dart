import 'characters.dart';

/// 提示词面板工具（v0.9.1-beta.1 提示词审计 P0+P1）：
/// 费用短文案、字数/标签/token 估算、重复与未闭合检查、
/// 一键格式化（预览后应用）、查找替换计数、撤销栈、历史快照与差异。
/// 纯逻辑可单测；不改写原文语义，格式化只统一分隔与去重。

/// 底部/参数页单行费用短文案（审计 P0：长文案折行压叠）。
/// 例：额度内 · 参考−5 / 额度内 · 约−0.06% / 约 −18 Anlas。
String promptCostLabel({
  required bool inQuota,
  required int refCount,
  required int costAnlas,
}) {
  if (inQuota && refCount > 0) return '额度内 · 参考−${refCount * 5}';
  if (inQuota) return '额度内 · 约−0.06%';
  return '约 −$costAnlas Anlas';
}

/// 补全首屏可见行数（beta.4 修遮挡）：补全在编辑区顶部流式占位，
/// 行数按面板高度预算封顶，保证编辑区至少留 [editorMinHeight]
/// （约 6 行）露在补全下方，光标所在行不被盖住。
/// [chromeHeight] 为面板内补全/编辑区之外的固定高度估算
/// （页签头+生成行+工具行+模式/角色卡），[panelChromeHeight]
/// 为补全自身分类行等固定高度；每行卡片高 62。
/// 提示词面板实际高度（beta.8 修键盘遮挡）：键盘弹出时面板只能占
/// 键盘上方空间。旧版按整屏 55%–85% 定高再用 bottom padding 顶起，
/// 总高超过屏幕，面板顶部被裁、补全+生成行把编辑区挤出可视区，
/// 看不到正在编辑的标签。键盘时取 min(期望高, 屏高-键盘-顶部安全区)，
/// 面板完整落在键盘上方；无键盘时保持原自适应高度。
double promptSheetHeight({
  required double screenHeight,
  required double keyboardHeight,
  required double topPadding,
  required double factor,
}) {
  final desired = screenHeight * factor;
  if (keyboardHeight <= 0) return desired;
  final available = screenHeight - keyboardHeight - topPadding - 12;
  if (available >= desired) return desired;
  // 极端小屏/大键盘也至少留 300 给页签+补全1行+编辑行，不再顶出屏幕
  return available < 300 ? 300 : available;
}

int completionVisibleRows({
  required double sheetHeight,
  required double chromeHeight,
  required int suggestionCount,
  required int suggestionTotal,
  double editorMinHeight = 132,
  double panelChromeHeight = 52,
  bool keyboardOpen = false,
}) {
  if (suggestionTotal <= 0) return 0;
  final desired = suggestionCount.clamp(4, 8);
  final byTotal = (suggestionTotal + 1) ~/ 2;
  final budget =
      ((sheetHeight - chromeHeight - editorMinHeight - panelChromeHeight) /
              62)
          .floor();
  // 键盘时补全最多 2 行（4 张卡，下滑分页），高度优先还给编辑区，
  // 保证光标所在标签行+上下文始终露在补全下方；空间实在不够只出 1 行，
  // 不再像旧版保底 2 行反过来挤没编辑区。无键盘保持保底 2 行。
  final capped = keyboardOpen
      ? (budget < 1 ? 1 : (budget > 2 ? 2 : budget))
      : (budget < 2 ? 2 : budget);
  var rows = desired;
  if (rows > byTotal) rows = byTotal;
  if (rows > capped) rows = capped;
  return rows < 1 ? 1 : rows;
}

/// 顶层逗号分段：权重组 `1.2::a, b::`、`{{a, b}}`、`[[a, b]]`、
/// 括号内的逗号不切分，保证格式化/查重不拆权重组。
List<String> splitPromptSegments(String text) {
  final out = <String>[];
  final buf = StringBuffer();
  var brace = 0; // {{ }}
  var bracket = 0; // [[ ]]
  var paren = 0;
  var weight = false; // 数字权重 :: 开关
  var i = 0;
  while (i < text.length) {
    final two = i + 1 < text.length ? text.substring(i, i + 2) : '';
    if (two == '::') {
      weight = !weight;
      buf.write(two);
      i += 2;
      continue;
    }
    if (two == '{{') brace++;
    if (two == '}}' && brace > 0) brace--;
    if (two == '[[') bracket++;
    if (two == ']]' && bracket > 0) bracket--;
    final ch = text[i];
    if (ch == '(') paren++;
    if (ch == ')' && paren > 0) paren--;
    if (ch == ',' && !weight && brace == 0 && bracket == 0 && paren == 0) {
      out.add(buf.toString());
      buf.clear();
      i++;
      continue;
    }
    buf.write(ch);
    i++;
  }
  out.add(buf.toString());
  return out;
}

/// 标签归一化（查重/已写比对）：剥权重外壳与分类前缀、去多余空格、小写。
String normalizePromptTag(String segment) {
  var s = segment.trim();
  s = s.replaceFirst(RegExp(r'^-?\d+(?:\.\d+)?::'), '');
  if (s.endsWith('::')) s = s.substring(0, s.length - 2);
  for (final pair in [('{{', '}}'), ('[[', ']]'), ('((', '))')]) {
    if (s.startsWith(pair.$1) && s.endsWith(pair.$2) && s.length >= 4) {
      s = s.substring(2, s.length - 2);
    }
  }
  s = s.trim();
  s = s.replaceFirst(
      RegExp(r'^(artist|character|copyright|general|meta|metadata):\s*',
          caseSensitive: false),
      '');
  return s.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
}

/// 固定段的子标签归一化集合：顶层分段后逐段剥壳归一，
/// 权重组整段展开为组内子标签。固定串去重/重叠判断共用。
Set<String> fixedSubTagKeys(String fixed) {
  final out = <String>{};
  void add(String segment) {
    final s = segment.trim();
    if (s.isEmpty) return;
    // 剥一层外壳后若含顶层逗号，展开组内子标签递归。
    var inner = s.replaceFirst(RegExp(r'^-?\d+(?:\.\d+)?::'), '');
    if (inner.endsWith('::')) inner = inner.substring(0, inner.length - 2);
    for (final pair in [('{{', '}}'), ('[[', ']]'), ('((', '))')]) {
      if (inner.startsWith(pair.$1) &&
          inner.endsWith(pair.$2) &&
          inner.length >= 4) {
        inner = inner.substring(2, inner.length - 2);
      }
    }
    final parts = splitPromptSegments(inner);
    if (parts.length > 1) {
      for (final p in parts) {
        add(p);
      }
      return;
    }
    final key = normalizePromptTag(s);
    if (key.isNotEmpty) out.add(key);
  }

  for (final seg in splitPromptSegments(fixed)) {
    add(seg);
  }
  return out;
}

/// 候选固定段是否与现有固定段重叠（审计附录3 P1-3）：
/// 子标签集合相交（先固定整串再固定其子串），或归一化整串
/// 互为词界子串（固定 body blush 后再固定 blush）。
bool fixedSegmentsOverlap(List<String> existing, String candidate) {
  final candKeys = fixedSubTagKeys(candidate);
  if (candKeys.isEmpty) return false;
  final candWhole = normalizePromptTag(candidate);
  for (final e in existing) {
    if (fixedSubTagKeys(e).intersection(candKeys).isNotEmpty) return true;
    final whole = normalizePromptTag(e);
    bool wordContains(String hay, String needle) =>
        needle.isNotEmpty &&
        RegExp('(^| )${RegExp.escape(needle)}( |\$)').hasMatch(hay);
    if (wordContains(whole, candWhole) || wordContains(candWhole, whole)) {
      return true;
    }
  }
  return false;
}

/// 外部填入与固定段合并（P1-3）：固定段保留在最前，incoming 里
/// 与固定子标签**整段相等**（归一化后）的段去掉，避免重复拼入；
/// 不做子串删除——固定 blush 不会把 body blush 删成 body、
/// blushing 删成 ing。固定段彼此也按归一化整段去重（保留首次）。
/// 返回 (合并文本, 实际保留的固定段列表)。
(String, List<String>) mergeFixedSegments(
    List<String> fixed, String incoming) {
  final keptFixed = <String>[];
  for (final f in fixed) {
    final t = f.trim();
    if (t.isEmpty) continue;
    // 子标签已被已保留固定段全覆盖的后者丢弃（整段重复/组内子串）；
    // 只是词面相交但带新内容的保留，不丢用户固定。
    final keptKeys = <String>{
      for (final k in keptFixed) ...fixedSubTagKeys(k),
    };
    final keys = fixedSubTagKeys(t);
    if (keys.isNotEmpty && keys.every(keptKeys.contains)) continue;
    keptFixed.add(t);
  }
  if (keptFixed.isEmpty) return (incoming, keptFixed);
  final fixedKeys = <String>{
    for (final f in keptFixed) ...fixedSubTagKeys(f),
  };
  final rest = <String>[];
  for (final seg in splitPromptSegments(incoming)) {
    final t = seg.trim();
    if (t.isEmpty) continue;
    // 整段相等才去重：段归一化后恰为某个固定子标签。
    if (fixedKeys.contains(normalizePromptTag(t))) continue;
    rest.add(t);
  }
  return ([...keptFixed, ...rest].join(', '), keptFixed);
}

class PromptStats {
  final int chars;
  final int tags;
  final int approxTokens;
  const PromptStats(this.chars, this.tags, this.approxTokens);
  String get label => '$chars字 · $tags标签 · 约$approxTokens token';
}

/// 字数/标签数/token 估算。token 为粗估（英文约 4 字符 1 个、
/// 中文约 1 字 1 个、每标签至少 1），只作长文本导航参考，
/// 不冒充官方 tokenizer 计数。
PromptStats promptStats(String text) {
  final segments =
      splitPromptSegments(text).map((e) => e.trim()).where((e) => e.isNotEmpty);
  var tokens = 0;
  for (final seg in segments) {
    final cjk = RegExp(r'[\u4e00-\u9fff\u3040-\u30ff]').allMatches(seg).length;
    final rest = seg.length - cjk;
    final t = cjk + (rest / 4).ceil();
    tokens += t < 1 ? 1 : t;
  }
  return PromptStats(text.runes.length, segments.length, tokens);
}

/// 重复标签（归一化后出现 ≥2 次），按首次出现顺序返回展示名。
List<String> duplicatePromptTags(String text) {
  final seen = <String, String>{};
  final dups = <String>[];
  for (final seg in splitPromptSegments(text)) {
    final key = normalizePromptTag(seg);
    if (key.isEmpty) continue;
    // 权重组整段含逗号时内部是多标签，不把整组当单标签查重
    if (seg.contains(',')) continue;
    if (seen.containsKey(key)) {
      if (!dups.contains(seen[key])) dups.add(seen[key]!);
    } else {
      seen[key] = seg.trim();
    }
  }
  return dups;
}

class PromptIssue {
  final String kind; // duplicate / unclosed / glued
  final String message;
  const PromptIssue(this.kind, this.message);
}

/// 未闭合检查：{{ }}、[[ ]]、数字权重 ::、圆括号。
List<PromptIssue> unclosedPromptIssues(String text) {
  final issues = <PromptIssue>[];
  int count(String s) => s.allMatches(text).length;
  if (count('{{') != count('}}')) {
    issues.add(PromptIssue(
        'unclosed', '权重括号 {{ }} 未配对（开 ${count('{{')} / 闭 ${count('}}')}）'));
  }
  if (count('[[') != count(']]')) {
    issues.add(PromptIssue(
        'unclosed', '权重括号 [[ ]] 未配对（开 ${count('[[')} / 闭 ${count(']]')}）'));
  }
  final colons = count('::');
  if (colons.isOdd) {
    issues.add(PromptIssue('unclosed', '数字权重 :: 未闭合（共 $colons 处，应为偶数）'));
  }
  var depth = 0;
  var bad = false;
  for (final ch in text.split('')) {
    if (ch == '(') depth++;
    if (ch == ')') {
      depth--;
      if (depth < 0) bad = true;
    }
  }
  if (depth != 0 || bad) {
    issues.add(const PromptIssue('unclosed', '圆括号 ( ) 未配对'));
  }
  return issues;
}

/// 全部问题（重复 + 未闭合）；画师粘连由 main 的 findGluedArtists 另报，
/// 这里不重复实现，避免两套口径。
List<PromptIssue> promptIssues(String text) => [
      for (final d in duplicatePromptTags(text))
        PromptIssue('duplicate', '重复标签：$d'),
      ...unclosedPromptIssues(text),
    ];

class FormatResult {
  final String text;
  final int removedDuplicates;
  final int removedEmpty;
  const FormatResult(this.text, this.removedDuplicates, this.removedEmpty);
  bool get changed => removedDuplicates > 0 || removedEmpty > 0;
}

/// 一键格式化：逗号+空格统一、去空段、去重复标签（保留首次，
/// 含其权重外壳）、段内多空格压一。权重组内部逗号不动；
/// 画师名粘连不自动补空格（Xie 规则：只警告、手动修）。
/// 调用方必须预览确认后才应用，不静默改原文。
FormatResult formatPrompt(String text) {
  final raw = splitPromptSegments(text);
  final seen = <String>{};
  final kept = <String>[];
  var dup = 0;
  var empty = 0;
  for (final seg in raw) {
    final t = seg.trim().replaceAll(RegExp(r'[ \t]+'), ' ');
    if (t.isEmpty) {
      empty++;
      continue;
    }
    // 含逗号的权重组整段保留、不参与去重（内部多标签语义不同）
    if (!t.contains(',')) {
      final key = normalizePromptTag(t);
      if (key.isNotEmpty && !seen.add(key)) {
        dup++;
        continue;
      }
    }
    kept.add(t);
  }
  // 末尾逗号产生的空段不算「删除」噪音：原文以逗号结尾时少报一个
  if (empty > 0 && text.trimRight().endsWith(',')) empty--;
  return FormatResult(kept.join(', '), dup, empty);
}

/// 查找出现次数（大小写不敏感，可选整词不做——标签含空格/下划线，
/// 子串查找更符合提示词场景）。
int countOccurrences(String text, String query) {
  if (query.isEmpty) return 0;
  final hay = text.toLowerCase();
  final needle = query.toLowerCase();
  var n = 0;
  var i = 0;
  while (true) {
    final at = hay.indexOf(needle, i);
    if (at < 0) return n;
    n++;
    i = at + needle.length;
  }
}

/// 全部替换（大小写不敏感匹配，替换文案原样写入）。返回 (新文本, 次数)。
(String, int) replaceAllInsensitive(String text, String query, String repl) {
  if (query.isEmpty) return (text, 0);
  final hay = text.toLowerCase();
  final needle = query.toLowerCase();
  final buf = StringBuffer();
  var n = 0;
  var i = 0;
  while (true) {
    final at = hay.indexOf(needle, i);
    if (at < 0) {
      buf.write(text.substring(i));
      break;
    }
    buf.write(text.substring(i, at));
    buf.write(repl);
    n++;
    i = at + needle.length;
  }
  return (buf.toString(), n);
}

/// 下一个匹配位置（从 from 起，绕回开头）；无匹配返回 -1。
int nextOccurrence(String text, String query, int from) {
  if (query.isEmpty) return -1;
  final hay = text.toLowerCase();
  final needle = query.toLowerCase();
  final at = hay.indexOf(needle, from.clamp(0, text.length));
  if (at >= 0) return at;
  return hay.indexOf(needle);
}

/// 九宫格最近格下标（0–8，行优先；格心 0.25/0.5/0.75）。
/// 自由坐标（如 x=0.4 y=0.48）也要能看出落在哪个格。
int nearestGridIndex(double x, double y) {
  const pts = [0.25, 0.5, 0.75];
  int nearest(double v) {
    var best = 0;
    var dist = double.infinity;
    for (var i = 0; i < pts.length; i++) {
      final d = (v - pts[i]).abs();
      if (d < dist) {
        dist = d;
        best = i;
      }
    }
    return best;
  }

  return nearest(y) * 3 + nearest(x);
}

const List<String> kGridLabels = [
  '左上',
  '中上',
  '右上',
  '左中',
  '中心',
  '右中',
  '左下',
  '中下',
  '右下',
];

/// 单字段撤销/重做栈：连续打字（900ms 内的小改动）合并为一步，
/// 大改动（粘贴/格式化/替换/补全插入）单独成步。
class PromptUndoStack {
  final List<String> _undo = [];
  final List<String> _redo = [];
  int _lastRecordMs = -100000;
  static const int maxDepth = 60;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// 记录一次变更：[before] 为变更前全文。
  /// [force] 为格式化/替换等整段操作，必成步。
  void record(String before, {required int nowMs, bool force = false}) {
    if (!force && nowMs - _lastRecordMs < 900 && _undo.isNotEmpty) {
      // 同一串连续输入：保留串首的 before，一次撤销回到串前
      _lastRecordMs = nowMs;
      _redo.clear();
      return;
    }
    if (_undo.isEmpty || _undo.last != before) {
      _undo.add(before);
      if (_undo.length > maxDepth) _undo.removeAt(0);
    }
    _redo.clear();
    _lastRecordMs = nowMs;
  }

  /// 撤销：传入当前全文，返回应恢复的全文（无可撤销返回 null）。
  String? undo(String current) {
    if (_undo.isEmpty) return null;
    _redo.add(current);
    return _undo.removeLast();
  }

  String? redo(String current) {
    if (_redo.isEmpty) return null;
    _undo.add(current);
    return _redo.removeLast();
  }
}

/// 提示词历史快照：正面/负面/角色（含名字/位置/启停）整组，
/// 自动快照 + 操作前快照 + 手动存，落盘 index.json，上限 20。
class PromptSnapshot {
  final int createdAt; // ms
  final String label;
  final String prompt;
  final String uc;
  final List<CharSlotData> characters;
  const PromptSnapshot({
    required this.createdAt,
    required this.label,
    required this.prompt,
    required this.uc,
    required this.characters,
  });

  /// 内容指纹（连续相同快照去重用）。
  String get fingerprint =>
      '$prompt\u0000$uc\u0000${characters.map((c) => '${c.name}|${c.prompt}|${c.uc}|${c.x}|${c.y}|${c.enabled}').join('\u0001')}';

  Map<String, dynamic> toJson() => {
        'createdAt': createdAt,
        'label': label,
        'prompt': prompt,
        'uc': uc,
        'characters': characters.map((c) => c.toJson()).toList(),
      };

  factory PromptSnapshot.fromJson(Map<dynamic, dynamic> j) => PromptSnapshot(
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        label: j['label'] is String ? j['label'] as String : '快照',
        prompt: j['prompt'] is String ? j['prompt'] as String : '',
        uc: j['uc'] is String ? j['uc'] as String : '',
        characters: decodeCharacters(j['characters'], null),
      );
}

/// 快照与当前整组的标签差异：(当前新增, 当前已移除)，正面+负面合并比。
(List<String>, List<String>) snapshotTagDiff(
    PromptSnapshot snap, String prompt, String uc) {
  Set<String> tagsOf(String a, String b) => {
        for (final t in [...splitPromptSegments(a), ...splitPromptSegments(b)])
          if (normalizePromptTag(t).isNotEmpty) normalizePromptTag(t),
      };
  final before = tagsOf(snap.prompt, snap.uc);
  final now = tagsOf(prompt, uc);
  final added = now.difference(before).toList()..sort();
  final removed = before.difference(now).toList()..sort();
  return (added, removed);
}
