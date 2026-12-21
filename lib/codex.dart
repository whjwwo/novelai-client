import 'dart:convert';
import 'dart:io';
import 'app_log.dart';

import 'package:path_provider/path_provider.dart';

import 'tags.dart';

/// 法典词条。法典数据不内置，仅由用户导入（URL / 文件 / JSON 字符串），
/// 导入后持久化到文档目录 codex.json。
class CodexEntry {
  final String id;
  final String title;
  final String category;
  final String prompt;
  final String negativePrompt;
  final String charPrompt;

  const CodexEntry({
    required this.id,
    required this.title,
    this.category = '',
    required this.prompt,
    this.negativePrompt = '',
    this.charPrompt = '',
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'category': category,
        'prompt': prompt,
        'negativePrompt': negativePrompt,
        'charPrompt': charPrompt,
      };

  /// 容错解析，字段别名：
  /// title/name、category/group/path、prompt/positive/positivePrompt/tags、
  /// negativePrompt/negative/uc、charPrompt/character。
  /// 无 prompt 时 prompt 为空串，调用方应跳过该条目。
  factory CodexEntry.fromJson(Map<String, dynamic> json) {
    final title = _pick(json, const ['title', 'name']);
    final prompt =
        _pick(json, const ['prompt', 'positive', 'positivePrompt', 'tags']);
    var id = _pick(json, const ['id']);
    if (id.isEmpty) id = 'codex_${_stableHash('$title\n$prompt')}';
    return CodexEntry(
      id: id,
      title: title.isEmpty ? '未命名' : title,
      category: _pick(json, const ['category', 'group', 'path'], joiner: '/'),
      prompt: prompt,
      negativePrompt: _pick(json, const ['negativePrompt', 'negative', 'uc']),
      charPrompt:
          _pick(json, const ['charPrompt', 'character', 'characterPrompt']),
    );
  }
}

/// 法典管理单例（用法与 DictManager 一致）：
/// 启动时 [init] 读回已导入的法典；导入为整体替换。
class CodexManager {
  CodexManager._();
  static final CodexManager instance = CodexManager._();

  List<CodexEntry> _entries = <CodexEntry>[];
  DateTime? _importedAt;
  bool _ready = false;

  List<CodexEntry> get entries => List<CodexEntry>.unmodifiable(_entries);
  int get count => _entries.length;
  DateTime? get importedAt => _importedAt;
  bool get imported => _entries.isNotEmpty;

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/codex.json');
  }

  /// 启动时调用：读回文档目录 codex.json（不存在或损坏则为空）。
  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final text = await f.readAsString();
      if (text.trim().isEmpty) return;
      final root = jsonDecode(text);
      if (root is Map) {
        final ts = root['importedAt'];
        if (ts is num) {
          _importedAt = DateTime.fromMillisecondsSinceEpoch(ts.toInt());
        } else if (ts is String) {
          _importedAt = DateTime.tryParse(ts);
        }
      }
      _entries = _parseCodex(root);
    } catch (_) {
      _entries = <CodexEntry>[];
      _importedAt = null;
    }
  }

  Future<void> _persist() async {
    final f = await _file();
    await f.writeAsString(jsonEncode(<String, dynamic>{
      'importedAt': _importedAt?.millisecondsSinceEpoch,
      'entries': _entries.map((e) => e.toJson()).toList(),
    }));
  }

  /// 从 URL 下载法典 JSON 并导入（整体替换现有法典）。返回导入条数。
  Future<int> importFromUrl(String url) async {
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(url.trim()));
      req.headers.set('User-Agent', 'NovelAI-Client-Flutter/0.3');
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) {
        AppLog.instance.error('法典', '下载失败 HTTP ${resp.statusCode}');
        throw Exception('下载失败 HTTP ${resp.statusCode}');
      }
      final text = await resp.transform(utf8.decoder).join();
      return await importFromJsonString(text);
    } finally {
      client.close();
    }
  }

  /// 从本地文件导入（整体替换）。返回导入条数。
  Future<int> importFromFile(File file) async {
    return importFromJsonString(await file.readAsString());
  }

  /// 解析 JSON 字符串并导入（整体替换），持久化到 codex.json。
  /// JSON 不合法或解析不到条目时抛 [FormatException]。返回导入条数。
  Future<int> importFromJsonString(String source) async {
    final dynamic root;
    try {
      root = jsonDecode(source);
    } on FormatException {
      throw const FormatException('JSON 格式不正确，无法导入法典');
    }
    final parsed = _parseCodex(root);
    if (parsed.isEmpty) {
      throw const FormatException('未解析到法典条目（条目需包含 prompt 字段）');
    }
    _entries = parsed;
    _importedAt = DateTime.now();
    _ready = true;
    await _persist();
    return _entries.length;
  }

  /// 清空已导入法典并删除 codex.json。
  Future<void> clear() async {
    _entries = <CodexEntry>[];
    _importedAt = null;
    final f = await _file();
    if (await f.exists()) await f.delete();
  }

  /// 按标题 / 分类 / 提示词包含匹配（不区分大小写）。空查询返回空。
  // 小写字段缓存（v0.8.60）：条目列表换新才重建，补全每键不再
  // 对全部条目逐字段 toLowerCase。
  List<CodexEntry>? _lowerFor;
  List<(String, String, String)> _lower = const [];

  List<CodexEntry> search(String query, {int limit = 100}) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const <CodexEntry>[];
    if (!identical(_lowerFor, _entries)) {
      _lowerFor = _entries;
      _lower = [
        for (final e in _entries)
          (e.title.toLowerCase(), e.category.toLowerCase(),
              e.prompt.toLowerCase())
      ];
    }
    final out = <CodexEntry>[];
    for (var i = 0; i < _entries.length; i++) {
      final l = _lower[i];
      if (l.$1.contains(q) || l.$2.contains(q) || l.$3.contains(q)) {
        out.add(_entries[i]);
        if (out.length >= limit) break;
      }
    }
    return out;
  }

  /// 把搜索结果转成补全用的 TagItem：en 为 prompt 全文，cn 为标题，
  /// source 标「法典」以便 UI 区分来源。
  List<TagItem> searchAsTags(String query, {int limit = 30}) {
    return search(query, limit: limit)
        .map((e) => TagItem(e.prompt, e.title, '', 0, 0, source: '法典'))
        .toList();
  }
}

/// 已知容器键：其值（List 或 Map）里继续找条目。
const List<String> _kContainerKeys = <String>[
  'entries',
  'items',
  'data',
  'codexes',
  'list',
  'children',
];

/// 容错解析多种法典 JSON 形状：
/// - 顶层 List，元素为条目；
/// - Map 含 entries/items/data/codexes/list 任一 List；
/// - 嵌套分类树：children 递归，父级 name/title 作为子级 category
///   （多层用 '/' 拼路径）；
/// - 分类名作键的 Map：{"画风": [...], "构图": [...]}。
/// 跳过无 prompt 的条目，按「标题 + prompt」去重。
List<CodexEntry> _parseCodex(dynamic root) {
  final out = <CodexEntry>[];
  final seen = <String>{};

  void walk(dynamic node, String inheritedCategory) {
    if (node is List) {
      for (final item in node) {
        walk(item, inheritedCategory);
      }
      return;
    }
    if (node is! Map) return;
    final map = <String, dynamic>{};
    node.forEach((k, v) => map['$k'] = v);

    final prompt =
        _pick(map, const ['prompt', 'positive', 'positivePrompt', 'tags']);
    final ownCategory =
        _pick(map, const ['category', 'group', 'path'], joiner: '/');
    final name = _pick(map, const ['title', 'name']);

    if (prompt.isNotEmpty) {
      final entry = CodexEntry.fromJson(map);
      final category =
          ownCategory.isNotEmpty ? ownCategory : inheritedCategory;
      if (seen.add('${entry.title}\n${entry.prompt}')) {
        out.add(category == entry.category
            ? entry
            : CodexEntry(
                id: entry.id,
                title: entry.title,
                category: category,
                prompt: entry.prompt,
                negativePrompt: entry.negativePrompt,
                charPrompt: entry.charPrompt,
              ));
      }
    }

    // children 是分类树：父级名称作子级分类；其余容器键只继承已有分类，
    // 避免把文档标题（如 {"title":"我的法典","entries":[...]}）误作分类。
    final flatCategory =
        ownCategory.isNotEmpty ? ownCategory : inheritedCategory;
    String treeCategory;
    if (ownCategory.isNotEmpty) {
      treeCategory = ownCategory;
    } else if (name.isNotEmpty && prompt.isEmpty) {
      treeCategory =
          inheritedCategory.isEmpty ? name : '$inheritedCategory/$name';
    } else {
      treeCategory = inheritedCategory;
    }

    var foundContainer = false;
    for (final key in _kContainerKeys) {
      final v = map[key];
      if (v is List || v is Map) {
        foundContainer = true;
        walk(v, key == 'children' ? treeCategory : flatCategory);
      }
    }
    if (!foundContainer && prompt.isEmpty) {
      // 分类名作键的 Map 形状，键名即分类。
      for (final e in map.entries) {
        final v = e.value;
        if (v is List || v is Map) {
          walk(v, e.key);
        }
      }
    }
  }

  walk(root, '');
  return out;
}

/// 按别名顺序取第一个非空文本值。
String _pick(Map<String, dynamic> map, List<String> keys,
    {String joiner = ', '}) {
  for (final k in keys) {
    final s = _asText(map[k], joiner: joiner);
    if (s.isNotEmpty) return s;
  }
  return '';
}

String _asText(dynamic v, {String joiner = ', '}) {
  if (v == null) return '';
  if (v is String) return v.trim();
  if (v is num || v is bool) return '$v';
  if (v is List) {
    return v
        .map((e) => _asText(e, joiner: joiner))
        .where((s) => s.isNotEmpty)
        .join(joiner);
  }
  return '';
}

/// FNV-1a 稳定哈希（String.hashCode 跨运行不保证一致，故自备）。
String _stableHash(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h.toRadixString(16).padLeft(8, '0');
}
