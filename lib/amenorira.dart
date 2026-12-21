import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'app_log.dart';
import 'pinyin_data.dart';
import 'tags.dart';

/// amenorira/danbooru-tags-data-zh 标签库管理：
/// 设置里下载 5 个分类 CSV（共约 10MB，10 万+ 标签，含中文译名、
/// 别名与注释）解析入本地 SQLite，补全可单独或与 ffdkj 对照表合并使用。
/// 数据离线可用；检查更新对比各文件 ETag。
class AmenoriraManager {
  AmenoriraManager._();
  static final AmenoriraManager instance = AmenoriraManager._();

  static const String kBase =
      'https://raw.githubusercontent.com/amenorira/danbooru-tags-data-zh/main/tags';
  static const List<String> kFiles = [
    'artist.csv',
    'character.csv',
    'copyright.csv',
    'general.csv',
    'meta.csv',
  ];

  Database? _db;
  Map<String, String> _etags = {};
  DateTime? _downloadedAt;
  int _count = 0;
  int _sizeBytes = 0;
  bool _ready = false;
  bool _pinyinReady = false;
  bool _pinyinBuilding = false;

  bool get downloaded => _db != null;
  int get count => _count;
  int get sizeBytes => _sizeBytes;
  DateTime? get downloadedAt => _downloadedAt;

  Future<File> _dbFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/amenorira.sqlite');
  }

  Future<File> _metaFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/amenorira_meta.json');
  }

  /// 启动时调用：已有词库则打开。
  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    try {
      final meta = await _metaFile();
      if (await meta.exists()) {
        final j = jsonDecode(await meta.readAsString()) as Map<String, dynamic>;
        final et = j['etags'];
        if (et is Map) {
          _etags = et.map((k, v) => MapEntry('$k', '$v'));
        }
        final ts = (j['downloadedAt'] as num?)?.toInt();
        if (ts != null) {
          _downloadedAt = DateTime.fromMillisecondsSinceEpoch(ts);
        }
        _sizeBytes = (j['sizeBytes'] as num?)?.toInt() ?? 0;
      }
      final f = await _dbFile();
      if (await f.exists() && await f.length() > 1024 * 100) {
        await _open(f.path);
      }
    } catch (e) {
      _db = null;
      AppLog.instance.error('amenorira', '词库打开失败：$e');
    }
  }

  Future<void> _open(String path) async {
    await _db?.close();
    _db = await openDatabase(path); // 可写：拼音索引列迁移需要
    final rows = await _db!.rawQuery('SELECT COUNT(*) AS c FROM tags');
    _count = (rows.first['c'] as num?)?.toInt() ?? 0;
    _pinyinReady = false; // 新库需重建/复核拼音索引
    // v0.8.60 性能：页缓存/内存临时表 + 补齐排序索引（后台建，不阻塞打开）。
    // count 降序索引让 ORDER BY count DESC LIMIT 800 可边扫边停，
    // 不必把全部命中行排序；category+count 服务 artist: 等强制分类。
    try {
      await _db!.execute('PRAGMA cache_size = -16000');
      await _db!.execute('PRAGMA temp_store = MEMORY');
      await _db!.execute('PRAGMA mmap_size = 268435456');
    } catch (_) {}
    _ensureIndexes(_db!);
  }

  Future<void> _ensureIndexes(Database db) async {
    try {
      await db.execute('CREATE INDEX IF NOT EXISTS idx_name ON tags(name)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_zh ON tags(zh)');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_count ON tags(count DESC)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_cat_count '
          'ON tags(category, count DESC)');
    } catch (e) {
      AppLog.instance.warn('amenorira', '索引补齐失败：$e');
    }
  }

  /// 检查更新：HEAD 五个文件对比 ETag，任一变化即有新版。
  Future<bool> checkUpdate() async {
    final client = HttpClient();
    try {
      for (final name in kFiles) {
        final req = await client.headUrl(Uri.parse('$kBase/$name'));
        req.headers.set('User-Agent', 'NovelAI-Client-Flutter/0.8');
        final resp = await req.close().timeout(const Duration(seconds: 20));
        final remote = resp.headers.value('etag');
        await resp.drain<void>();
        if (resp.statusCode != 200) {
          throw Exception('检查失败 HTTP ${resp.statusCode}（$name）');
        }
        if (remote != null && remote != _etags[name]) return true;
      }
      return false;
    } finally {
      client.close();
    }
  }

  /// 下载五分类 CSV 并解析入库。onProgress 0-1（下载占 0-0.8，解析入库 0.8-1）。
  /// 任一文件失败抛异常，旧词库保留不动。
  Future<void> download(void Function(double) onProgress) async {
    final client = HttpClient();
    final texts = <String, String>{};
    final etags = <String, String>{};
    var totalBytes = 0;
    try {
      for (var i = 0; i < kFiles.length; i++) {
        final name = kFiles[i];
        final req = await client.getUrl(Uri.parse('$kBase/$name'));
        req.headers.set('User-Agent', 'NovelAI-Client-Flutter/0.8');
        final resp = await req.close().timeout(const Duration(seconds: 60));
        if (resp.statusCode != 200) {
          AppLog.instance.error('amenorira', '下载失败 $name HTTP ${resp.statusCode}');
          throw Exception('下载失败 HTTP ${resp.statusCode}（$name），请检查网络后重试');
        }
        final total = resp.contentLength;
        final bytes = <int>[];
        await for (final chunk in resp) {
          bytes.addAll(chunk);
          if (total > 0) {
            onProgress((i + bytes.length / total) / kFiles.length * 0.8);
          }
        }
        totalBytes += bytes.length;
        texts[name] = utf8.decode(bytes);
        final et = resp.headers.value('etag');
        if (et != null) etags[name] = et;
      }
    } finally {
      client.close();
    }

    // 解析放隔离线程，10 万行不卡 UI
    onProgress(0.82);
    final rows = await compute(_parseAllCsv, texts);
    onProgress(0.9);
    if (rows.length < 10000) {
      throw Exception('解析结果异常（${rows.length} 条），已保留旧词库');
    }

    final target = await _dbFile();
    final tmpPath = '${target.path}.tmp';
    final tmpFile = File(tmpPath);
    if (await tmpFile.exists()) await tmpFile.delete();
    final db = await openDatabase(tmpPath, version: 1,
        onCreate: (db, v) async {
      await db.execute(
          'CREATE TABLE tags(name TEXT, category INTEGER, zh TEXT, aliases TEXT, count INTEGER, notes TEXT)');
      await db.execute('CREATE INDEX idx_name ON tags(name)');
      await db.execute('CREATE INDEX idx_zh ON tags(zh)');
    });
    try {
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final r in rows) {
          batch.insert('tags', {
            'name': r[0],
            'category': r[1],
            'zh': r[2],
            'aliases': r[3],
            'count': r[4],
            'notes': r[5],
          });
        }
        await batch.commit(noResult: true);
      });
    } finally {
      await db.close();
    }
    await _db?.close();
    _db = null;
    if (await target.exists()) await target.delete();
    await tmpFile.rename(target.path);
    _etags = etags;
    _downloadedAt = DateTime.now();
    _sizeBytes = totalBytes;
    await (await _metaFile()).writeAsString(jsonEncode({
      'etags': _etags,
      'downloadedAt': _downloadedAt!.millisecondsSinceEpoch,
      'sizeBytes': _sizeBytes,
    }));
    await _open(target.path);
    AppLog.instance
        .info('amenorira', '词库就绪 $_count 条 下载 ${(totalBytes / 1048576).toStringAsFixed(1)}MB');
    onProgress(1);
  }

  /// 用 pinyin-data 给中文译名建全拼/首字母索引列（多音字变体）。
  Future<void> ensurePinyinIndex() async {
    final db = _db;
    final py = PinyinDataManager.instance;
    if (db == null || !py.downloaded || _pinyinBuilding) return;
    _pinyinBuilding = true;
    try {
      final cols = await db.rawQuery('PRAGMA table_info(tags)');
      final names = cols.map((r) => '${r['name']}').toSet();
      await db.execute(
          'CREATE TABLE IF NOT EXISTS _pinyin_meta(k TEXT PRIMARY KEY, v TEXT)');
      final meta = await db.query('_pinyin_meta',
          where: 'k = ?', whereArgs: ['etag']);
      final builtFor = meta.isEmpty ? null : meta.first['v'];
      if (names.contains('py') && builtFor == (py.etag ?? py.version)) {
        _pinyinReady = true;
        return;
      }
      if (!names.contains('py')) {
        await db.execute('ALTER TABLE tags ADD COLUMN py TEXT');
        await db.execute('ALTER TABLE tags ADD COLUMN pyi TEXT');
      }
      final rows = await db.rawQuery('SELECT name, zh FROM tags');
      final fields = await compute(computePinyinFields, <Object?>[
        rows.map((r) => (r['zh'] ?? '') as String).toList(),
        py.readings,
      ]);
      for (var start = 0; start < rows.length; start += 20000) {
        final end =
            start + 20000 > rows.length ? rows.length : start + 20000;
        await db.transaction((txn) async {
          final batch = txn.batch();
          for (var i = start; i < end; i++) {
            batch.update('tags', {'py': fields[i][0], 'pyi': fields[i][1]},
                where: 'name = ?', whereArgs: [rows[i]['name']]);
          }
          await batch.commit(noResult: true);
        });
      }
      await db.execute('CREATE INDEX IF NOT EXISTS idx_py ON tags(py)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_pyi ON tags(pyi)');
      await db.insert(
          '_pinyin_meta', {'k': 'etag', 'v': py.etag ?? py.version},
          conflictAlgorithm: ConflictAlgorithm.replace);
      _pinyinReady = true;
      AppLog.instance.info('拼音', 'amenorira 拼音索引就绪 ${rows.length} 条');
    } catch (e) {
      AppLog.instance.error('拼音', 'amenorira 拼音索引构建失败：$e');
    } finally {
      _pinyinBuilding = false;
    }
  }

  /// LIKE 转义：查询里的 _ % 是字面量（如画师名 trn_8），
  /// 不转义会当通配符误匹配且让前缀索引失效（v0.8.60）。
  static String _esc(String s) =>
      s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  (String, List<Object?>) _where(String q, int? category) {
    final like = _esc(q.replaceAll(' ', '_'));
    final eq = _esc(q);
    const e = " ESCAPE '\\'";
    final where = StringBuffer(
        '(name LIKE ?$e OR name LIKE ?$e OR zh LIKE ?$e OR aliases LIKE ?$e)');
    // 词中匹配的分隔下划线是通配位（不转义），查询内部下划线已转义
    final args = <Object?>['$like%', '%_$like%', '%$eq%', '%$eq%'];
    final isAscii = q.runes.every((r) => r < 128);
    if (_pinyinReady && isAscii && q.length >= 2) {
      final pq = _esc(q.replaceAll(' ', '').replaceAll('ü', 'v'));
      where.write(
          ' OR py LIKE ?$e OR py LIKE ?$e OR pyi LIKE ?$e OR pyi LIKE ?$e');
      args.addAll(['$pq%', '% $pq%', '$pq%', '% $pq%']);
      final w = '($where)';
      where.clear();
      where.write(w);
    }
    if (category != null) {
      where.write(' AND category = ?');
      args.add(category);
    }
    return (where.toString(), args);
  }

  /// 多变体合并一条 SQL（v0.8.60）：原词+同音拼音+双拼解码 OR 在一起
  /// 只扫一遍表，旧实现三条查询各扫一遍 10 万行。
  (String, List<Object?>) _whereMulti(List<String> queries, int? category) {
    final seen = <String>{};
    final parts = <String>[];
    final args = <Object?>[];
    for (final raw in queries) {
      final q = raw.trim().toLowerCase();
      if (q.isEmpty || !seen.add(q)) continue;
      final (w, a) = _where(q, null);
      parts.add(w);
      args.addAll(a);
    }
    if (parts.isEmpty) return ('0', args);
    var where = parts.length == 1 ? parts.first : '(${parts.join(' OR ')})';
    if (category != null) {
      where = '$where AND category = ?';
      args.add(category);
    }
    return (where, args);
  }

  /// 全量分类计数（补全顶部分类数字用，不受候选池上限影响）。
  Future<Map<int, int>> categoryCounts(String query) =>
      categoryCountsMulti([query]);

  Future<Map<int, int>> categoryCountsMulti(List<String> queries) async {
    final db = _db;
    if (db == null || queries.isEmpty) return const {};
    final (where, args) = _whereMulti(queries, null);
    final rows = await db.rawQuery(
        'SELECT category, COUNT(*) AS c FROM tags WHERE $where GROUP BY category',
        args);
    return {
      for (final r in rows)
        ((r['category'] as num?)?.toInt() ?? 0):
            ((r['c'] as num?)?.toInt() ?? 0)
    };
  }

  /// 查词库；未下载返回空。英文前缀/词中、中文、别名（中日英）均可匹配。
  Future<List<TagItem>> search(String query, int? category,
          {int limit = 30}) =>
      searchMulti([query], category, limit: limit);

  /// 多变体一次查（原词/同音/双拼），结果按热度统一排序取 limit。
  Future<List<TagItem>> searchMulti(List<String> queries, int? category,
      {int limit = 30}) async {
    final db = _db;
    if (db == null || queries.isEmpty) return const [];
    final (where, args) = _whereMulti(queries, category);
    final rows = await db.rawQuery(
      'SELECT name, category, zh, count, notes FROM tags '
      'WHERE $where ORDER BY count DESC LIMIT $limit',
      args,
    );
    return rows
        .map((r) => TagItem(
              (r['name'] as String).replaceAll('_', ' '),
              (r['zh'] ?? '') as String,
              '',
              (r['category'] as num?)?.toInt() ?? 0,
              (r['count'] as num?)?.toInt() ?? 0,
              source: 'amenorira',
              note: (r['notes'] ?? '') as String,
            ))
        .toList();
  }

  /// 批量翻译（灵感图库详情用）：返回 en(空格版) -> 中文。
  Future<Map<String, String>> translate(List<String> tags) async {
    final result = <String, String>{};
    final db = _db;
    if (db == null || tags.isEmpty) return result;
    final names = tags.map((t) => t.replaceAll(' ', '_')).toList();
    final placeholders = List.filled(names.length, '?').join(',');
    try {
      final rows = await db.rawQuery(
        'SELECT name, zh FROM tags WHERE name IN ($placeholders)',
        names,
      );
      for (final r in rows) {
        final zh = (r['zh'] ?? '') as String;
        if (zh.isNotEmpty) {
          result[(r['name'] as String).replaceAll('_', ' ')] = zh;
        }
      }
    } catch (_) {}
    return result;
  }
}

/// 隔离线程解析：tag,category,aliases,zh,count,notes（带 BOM 与引号字段）。
List<List<Object?>> _parseAllCsv(Map<String, String> texts) {
  final out = <List<Object?>>[];
  for (final text in texts.values) {
    final rows = _parseCsv(text);
    for (var i = 1; i < rows.length; i++) {
      final r = rows[i];
      if (r.length < 6 || r[0].isEmpty) continue;
      out.add([
        r[0],
        int.tryParse(r[1]) ?? 0,
        r[3],
        r[2].toLowerCase(),
        int.tryParse(r[4]) ?? 0,
        r[5],
      ]);
    }
  }
  return out;
}

List<List<String>> _parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var i = text.startsWith('\uFEFF') ? 1 : 0;
  final n = text.length;
  while (i < n) {
    final c = text[i];
    if (inQuotes) {
      if (c == '"') {
        if (i + 1 < n && text[i + 1] == '"') {
          field.write('"');
          i += 2;
        } else {
          inQuotes = false;
          i++;
        }
      } else {
        field.write(c);
        i++;
      }
    } else if (c == '"') {
      inQuotes = true;
      i++;
    } else if (c == ',') {
      row.add(field.toString());
      field.clear();
      i++;
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < n && text[i + 1] == '\n') i++;
      row.add(field.toString());
      field.clear();
      if (row.length > 1 || row.first.isNotEmpty) rows.add(row);
      row = <String>[];
      i++;
    } else {
      field.write(c);
      i++;
    }
  }
  if (field.isNotEmpty || row.isNotEmpty) {
    row.add(field.toString());
    rows.add(row);
  }
  return rows;
}
